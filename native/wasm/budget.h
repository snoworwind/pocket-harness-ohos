#ifndef POCKET_WASM_BUDGET_H
#define POCKET_WASM_BUDGET_H

#include <stdbool.h>
#include <stdint.h>
#include <pthread.h>

typedef struct {
    uint32_t memory_pages, stack_bytes, module_bytes, timeout_ms;
    uint64_t fuel, output;
    bool stats, trace;
} Budget;

typedef struct {
    pthread_t thread;
    pthread_mutex_t mutex;
    pthread_cond_t cond;
    struct timespec start, deadline;
    bool armed, done;
} Deadline;

int budget_option(Budget *b, const char *arg);
bool budget_start(const Budget *b, Deadline *timer);
void budget_finish(const Budget *b, Deadline *timer);

#endif
