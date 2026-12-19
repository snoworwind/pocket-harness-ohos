#include <errno.h>
#include <pthread.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>

enum { THREADS = 4, ITERATIONS = 1000 };
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_barrier_t ready;
static pthread_barrier_t resume;
static int count;
static _Thread_local int local;

static void *worker(void *arg)
{
    local = *(int *)arg;
    pthread_barrier_wait(&ready);
    pthread_barrier_wait(&resume);
    for (int i = 0; i < ITERATIONS; ++i) {
        pthread_mutex_lock(&lock);
        ++count;
        pthread_mutex_unlock(&lock);
    }
    return local == *(int *)arg ? arg : NULL;
}

static int child_status(pid_t pid, int expected)
{
    int status;
    pid_t result;
    do result = waitpid(pid, &status, 0); while (result < 0 && errno == EINTR);
    return result == pid && WIFEXITED(status) && WEXITSTATUS(status) == expected;
}

int main(int argc, char **argv)
{
    if (argc == 2 && !strcmp(argv[1], "linger")) {
        const char *job = getenv("IEC_JOB");
        if (!job || !strcmp(job, "unrelated")) return 83;
        printf("ready %d\n", (int)getpid());
        fflush(stdout);
        sleep(15);
        return 84;
    }
    if (argc == 2 && !strcmp(argv[1], "cancel")) {
        pid_t child = fork();
        if (child < 0) return 85;
        if (!child) {
            char *args[] = {"worker-alias", "linger", NULL};
            char *env[] = {"IEC_JOB=unrelated", "IEC_SYSROOT=/invalid", NULL};
            execve("/proc/self/exe", args, env);
            _exit(86);
        }
        return child_status(child, 0) ? 0 : 87;
    }
    if (argc == 3 && !strcmp(argv[1], "child")) {
        const char *marker = getenv("CHILD_MARKER");
        if (strcmp(argv[0], "worker-alias") || strcmp(argv[2], "a b") ||
            !marker || strcmp(marker, "inherited")) return 70;
        return write(1, "ok", 2) == 2 ? 42 : 71;
    }
    int nested = argc == 2 && !strcmp(argv[1], "exec");
    pthread_t threads[THREADS];
    int ids[THREADS];
    if (pthread_barrier_init(&ready, NULL, THREADS + 1) ||
        pthread_barrier_init(&resume, NULL, THREADS + 1)) return 72;
    for (int i = 0; i < THREADS; ++i) {
        ids[i] = i + 1;
        if (pthread_create(&threads[i], NULL, worker, &ids[i])) return 73;
    }
    pthread_barrier_wait(&ready);
    pid_t concurrent = fork();
    if (concurrent < 0) return 88;
    if (!concurrent) _exit(24);
    if (!child_status(concurrent, 24)) return 89;
    pthread_barrier_wait(&resume);
    for (int i = 0; i < THREADS; ++i) {
        void *value;
        if (pthread_join(threads[i], &value) || value != &ids[i]) return 74;
    }
    if (count != THREADS * ITERATIONS || local) return 75;
    pthread_barrier_destroy(&ready);
    pthread_barrier_destroy(&resume);
    pid_t pid = fork();
    if (pid < 0) { perror("fork"); return 76; }
    if (!pid) { count = 0; _exit(23); }
    if (!child_status(pid, 23) || count != THREADS * ITERATIONS) return 77;
    if (nested) {
        int fds[2];
        if (pipe(fds)) return 78;
        pid = fork();
        if (pid < 0) return 79;
        if (!pid) {
            close(fds[0]);
            if (dup2(fds[1], 1) < 0) _exit(80);
            close(fds[1]);
            char *args[] = {"worker-alias", "child", "a b", NULL};
            char *env[] = {"CHILD_MARKER=inherited", NULL};
            execve("/proc/self/exe", args, env);
            perror("execve");
            _exit(81);
        }
        close(fds[1]);
        char msg[2];
        ssize_t n;
        do n = read(fds[0], msg, 2); while (n < 0 && errno == EINTR);
        close(fds[0]);
        if (!child_status(pid, 42) || n != 2 || memcmp(msg, "ok", 2)) return 82;
        char *spawn_args[] = {"hello", NULL};
        char *spawn_env[] = {NULL};
        int rc = posix_spawn(&pid, "./hello", NULL, NULL, spawn_args, spawn_env);
        if (rc || !child_status(pid, 37)) return 90;
    }
    printf("threads=4 count=%d fork=23%s\n", count, nested ? " exec=42" : "");
    return 0;
}
