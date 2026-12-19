/* Shared by the IEC command child and QEMU's Linux User signal handler.
 * The kernel has already denied the syscall. Report it as unsupported,
 * without retrying it or changing the system's policy. */
#pragma once

#include <errno.h>
#include <signal.h>
#include <ucontext.h>
#include <unistd.h>

static inline int iec_handle_seccomp(const siginfo_t *info, void *context, int trace)
{
    /* Linux SYS_SECCOMP is 1, including on SDKs without the symbolic name. */
    if (!info || info->si_code != 1 || !context) return 0;
    ucontext_t *uc = (ucontext_t *)context;
    /* The return register after SECCOMP_RET_TRAP is architecture-dependent. */
#if defined(__aarch64__)
    uc->uc_mcontext.regs[0] = (unsigned long)-ENOSYS;
#elif defined(__x86_64__)
    uc->uc_mcontext.gregs[REG_RAX] = -ENOSYS;
#else
    (void)uc;
    return 0;
#endif
    if (trace) {
        /* Keep the handler async-signal-safe, including decimal formatting. */
        int saved = errno;
        static const char prefix[] = "[exec] SIGSYS syscall=";
        char line[sizeof(prefix) + 12];
        char *p = line + sizeof(line);
        unsigned nr = (unsigned)info->si_syscall;
        *--p = '\n';
        do {
            *--p = (char)('0' + nr % 10);
            nr /= 10;
        } while (nr);
        for (unsigned i = sizeof(prefix) - 1; i; --i) *--p = prefix[i - 1];
        ssize_t written = write(STDERR_FILENO, p, line + sizeof(line) - p);
        (void)written;
        errno = saved;
    }
    return 1;
}
