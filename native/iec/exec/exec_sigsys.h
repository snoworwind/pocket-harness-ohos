// Install only in a disposable command child, after the signal reset and
// before loading any code (including shared-library constructors).
#pragma once

#include "../common/sigsys_compat.h"
#include <cstdlib>
#include <cstring>

namespace {
volatile sig_atomic_t sigsys_trace;

void SigSysToEnosys(int signo, siginfo_t* info, void* context) {
    if (iec_handle_seccomp(info, context, sigsys_trace)) return;

    // A signal sent by a process is not a syscall error. Preserve its default
    // termination and signal status, including for raise(SIGSYS).
    struct sigaction dfl {};
    dfl.sa_handler = SIG_DFL;
    sigemptyset(&dfl.sa_mask);
    if (sigaction(signo, &dfl, nullptr) != 0 || raise(signo) != 0)
        _exit(128 + signo);
}

void InstallSigSysDowngrade() {
    const char* trace = std::getenv("IEC_SIGSYS_TRACE");
    sigsys_trace = trace && std::strcmp(trace, "1") == 0;
    struct sigaction action {};
    action.sa_sigaction = SigSysToEnosys;
    action.sa_flags = SA_SIGINFO;
    sigemptyset(&action.sa_mask);
    if (sigaction(SIGSYS, &action, nullptr) != 0) {
        static const char msg[] = "[exec] cannot install SIGSYS handler\n";
        if (write(STDERR_FILENO, msg, sizeof(msg) - 1)) {}
        _exit(125);
    }
}
}  // namespace
