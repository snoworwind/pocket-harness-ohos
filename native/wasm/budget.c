/* Each IEC command has its own process. These limits are set once before
 * loading anything, including linked modules and the Wasm start section.
 * Python embedding uses the defaults and never starts a CLI watchdog. */
#include "budget.h"
#include <errno.h>
#include <inttypes.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

uint32_t pocket_max_pages = IEC_WASM_MAX_PAGES;
bool pocket_metering;
bool pocket_trace;
static _Atomic uint64_t remaining, written;
static uint64_t output_limit;

bool pocket_step(void)
{
    uint64_t n = atomic_load_explicit(&remaining, memory_order_relaxed);
    while (n && !atomic_compare_exchange_weak_explicit(&remaining, &n, n - 1,
                                                      memory_order_relaxed, memory_order_relaxed)) {}
    return n != 0;
}

/* Charge attempted WASI writes, not just fd 1/2: fd_renumber and duped
 * descriptors must not allow bypass. Failed writes are not refunded. */
bool pocket_charge_write(uint64_t bytes)
{
    if (!output_limit) return true;
    uint64_t n = atomic_load(&written);
    do {
        if (bytes > output_limit - n) return false;
    } while (!atomic_compare_exchange_weak(&written, &n, n + bytes));
    return true;
}

enum Unit { COUNT, SIZE, TIME };

static uint64_t quantity(const char *s, enum Unit unit, uint64_t max)
{
    if (*s < '0' || *s > '9') return 0;
    char *end;
    errno = 0;
    uint64_t n = strtoull(s, &end, 10), scale = 1;
    if (errno) return 0;
    if (unit == TIME && (!*end || !strcmp(end, "s"))) scale = 1000;
    else if (unit == TIME && !strcmp(end, "ms")) scale = 1;
    else if (unit == SIZE && !strcmp(end, "K")) scale = 1024;
    else if (unit == SIZE && !strcmp(end, "M")) scale = 1024 * 1024;
    else if (*end) return 0;
    return n > max / scale ? 0 : n * scale;
}

int budget_option(Budget *b, const char *arg)
{
    if (!strcmp(arg, "--stats")) b->stats = true;
    else if (!strcmp(arg, "--trace")) b->trace = true;
    else if (!strncmp(arg, "--max-memory=", 13)) {
        uint64_t size = quantity(arg + 13, SIZE, IEC_WASM_MAX_PAGES * 65536ULL);
        if (!size || size % 65536) return -1;
        b->memory_pages = size / 65536;
    } else if (!strncmp(arg, "--stack-size=", 13)) {
        b->stack_bytes = quantity(arg + 13, SIZE, 16 * 1024 * 1024);
        if (b->stack_bytes < 64 * 1024 || b->stack_bytes % 16) return -1;
    } else if (!strncmp(arg, "--max-module=", 13)) {
        b->module_bytes = quantity(arg + 13, SIZE, 80 * 1024 * 1024);
        if (b->module_bytes < 8) return -1;
    } else if (!strncmp(arg, "--timeout=", 10)) {
        b->timeout_ms = quantity(arg + 10, TIME, 86400000);
        if (!b->timeout_ms) return -1;
    } else if (!strncmp(arg, "--fuel=", 7)) {
        b->fuel = quantity(arg + 7, COUNT, INT64_MAX);
        if (!b->fuel) return -1;
    } else if (!strncmp(arg, "--max-output=", 13)) {
        b->output = quantity(arg + 13, SIZE, INT64_MAX);
        if (!b->output) return -1;
    } else return 0;
    return 1;
}

static void *watchdog(void *arg)
{
    Deadline *t = arg;
    pthread_mutex_lock(&t->mutex);
    while (!t->done) {
        int err = pthread_cond_timedwait(&t->cond, &t->mutex, &t->deadline);
        /* Avoid locks, stdio and even a potentially blocking write here:
         * a guest can be stuck in a pipe write or an imported function. */
        if (err && !t->done) _exit(err == ETIMEDOUT ? 124 : 125);
    }
    pthread_mutex_unlock(&t->mutex);
    return NULL;
}

bool budget_start(const Budget *b, Deadline *t)
{
    pocket_max_pages = b->memory_pages;
    pocket_metering = b->fuel != 0;
    pocket_trace = b->trace;
    remaining = b->fuel;
    output_limit = b->output;
    written = 0;
    if (clock_gettime(CLOCK_MONOTONIC, &t->start)) return false;
    if (!b->timeout_ms) return true;
    t->deadline = t->start;
    t->deadline.tv_nsec += (long)(b->timeout_ms % 1000) * 1000000;
    t->deadline.tv_sec += b->timeout_ms / 1000 + t->deadline.tv_nsec / 1000000000;
    t->deadline.tv_nsec %= 1000000000;
    pthread_condattr_t attr;
    if (pthread_condattr_init(&attr)) return false;
    int err = pthread_condattr_setclock(&attr, CLOCK_MONOTONIC);
    if (!err) err = pthread_cond_init(&t->cond, &attr);
    pthread_condattr_destroy(&attr);
    if (err) return false;
    if (!pthread_mutex_init(&t->mutex, NULL)) {
        if (!pthread_create(&t->thread, NULL, watchdog, t)) {
            t->armed = true;
            return true;
        }
        pthread_mutex_destroy(&t->mutex);
    }
    pthread_cond_destroy(&t->cond);
    return false;
}

void budget_finish(const Budget *b, Deadline *t)
{
    if (b->stats) {
        struct timespec now;
        clock_gettime(CLOCK_MONOTONIC, &now);
        fprintf(stderr, "wasm: elapsed=%.3fms", (now.tv_sec - t->start.tv_sec) * 1000.0
                + (now.tv_nsec - t->start.tv_nsec) / 1e6);
        if (b->fuel) fprintf(stderr, " fuel-used=%" PRIu64, b->fuel - atomic_load(&remaining));
        if (b->output) fprintf(stderr, " write-requested=%" PRIu64, atomic_load(&written));
        fputc('\n', stderr);
    }
    if (t->armed) {
        fflush(stdout);
        fflush(stderr);
        pthread_mutex_lock(&t->mutex);
        t->done = true;
        pthread_cond_signal(&t->cond);
        pthread_mutex_unlock(&t->mutex);
        pthread_join(t->thread, NULL);
        pthread_cond_destroy(&t->cond);
        pthread_mutex_destroy(&t->mutex);
    }
}
