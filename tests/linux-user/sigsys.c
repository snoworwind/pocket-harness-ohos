/* A real guest signal must still arrive. A denied host operation must
 * report ENOSYS even after the guest changes the disposition of SIGSYS. */
#include <errno.h>
#include <signal.h>
#include <stdio.h>
#include <unistd.h>

static volatile sig_atomic_t received;

static void on_sigsys(int signo)
{
    received = signo;
}

int main(void)
{
    if (signal(SIGSYS, on_sigsys) == SIG_ERR || raise(SIGSYS) || received != SIGSYS)
        return 93;
    received = 0;
    if (getpgid(0) != -1 || errno != ENOSYS || received) return 94;
    if (signal(SIGSYS, SIG_IGN) == SIG_ERR) return 95;
    if (getpgid(0) != -1 || errno != ENOSYS) return 96;
    sigset_t blocked;
    sigemptyset(&blocked);
    sigaddset(&blocked, SIGSYS);
    if (sigprocmask(SIG_BLOCK, &blocked, NULL)) return 97;
    if (getpgid(0) != -1 || errno != ENOSYS) return 98;
    puts("SIGSYS OK");
    return 0;
}
