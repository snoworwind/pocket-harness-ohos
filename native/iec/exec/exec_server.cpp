// exec/exec_server.cpp — ExecServer implementation
#include "exec_server.h"

#include <fcntl.h>
#include <dirent.h>
#include <poll.h>
#include <signal.h>
#include <sys/ioctl.h>
#include <sys/prctl.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <termios.h>
#include <unistd.h>

#include <cerrno>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <ctime>
#include <functional>
#include <atomic>
#include <thread>
#include <unordered_map>
#include <unordered_set>
#include <vector>

#include "caps.h"
#include "constant.h"
#include "elf.h"
#include "exec_loader.h"
#include "exec_ncp.h"
#include "exec_ncp_refusal.h"
#include "exec_qemu.h"
#include "exec_route.h"
#include "exec_shebang.h"
#include "exec_so.h"
#include "exec_types.h"
#include "logger/logger.h"
#include "proc.h"

struct SpawnResult {
    pid_t      pid = -1;
    int        error_code = ENOENT;
    LaunchKind kind = LaunchKind::kAuto;    // what the child was actually started as
    int        exit_code = -1;
    std::string error;
};

struct ProcessInfo {
    pid_t       pid = 0;
    pid_t       parent_pid = 0;
    pid_t       standin_pid = 0;
    unsigned long long standin_ticks = 0;
    int64_t     check_owner_ms = 0;
    int         launch_fd = -1;
    PrimaryLaunchKind prikind = PrimaryLaunchKind::kAuto;
    LaunchKind  kind = LaunchKind::kAuto; // todo: seckind
    std::string cmd;
    std::string job;      // IEC_JOB at creation time; empty when the caller did not set one
    int64_t     start_time_ms = 0;
    bool        alive = true;
    bool        terminal_root = false;
    // The raw status word waitpid() returned, which is what OP_WAIT answers with:
    // it is the only form that still carries _how_ the child ended, so the client
    // can tell an ordinary exit from a signal death. Meaningful once alive is
    // false; both fields are filled at the same moment, from the same call.
    int         status = 0;
    // The same ending rendered for a human -- an exit code, or 128 + signal for a
    // signal death. Kept beside the raw word rather than instead of it because the
    // raw word alone cannot be read at a glance in a log; nothing branches on it.
    int         exit_code = -1;
    // When the exit was recorded. Finished entries stay long enough for the
    // client's OP_WAIT to read the status, then leave the table.
    int64_t     ended_ms = 0;
};

// Every child this server started, keyed by pid. The spawn path writes it, and the
// request handlers (onWait, onSignal) read it alongside the reaper in onTick().
// All of them run on the thread that executes run(), so there is no second thread
// to race with and this deliberately has no lock; anything added here has to stay
// on that thread, or the first thing it needs is a mutex.
static std::unordered_map<pid_t, ProcessInfo> procmap;

// A finished entry is needed until the client has collected its status, then it
// is only a leak. Expire it after a few minutes, and cap the table so a session
// that starts thousands of commands cannot grow it without bound either.
constexpr size_t kMaxProcEntries = 1024;
constexpr int64_t kDeadProcTtlMs = 5 * 60 * 1000;

static int64_t NowMillis();

static void PruneProcMap(size_t limit = kMaxProcEntries) {
    const int64_t now = NowMillis();
    for (auto it = procmap.begin(); it != procmap.end();) {
        if (!it->second.alive && it->second.ended_ms > 0 &&
            now - it->second.ended_ms > kDeadProcTtlMs) {
            it = procmap.erase(it);
        } else {
            ++it;
        }
    }

    // Capacity fallback: drop the oldest finished entries first.
    while (procmap.size() > limit) {
        auto oldest = procmap.end();
        for (auto it = procmap.begin(); it != procmap.end(); ++it) {
            if (it->second.alive) continue;
            if (oldest == procmap.end() ||
                it->second.ended_ms < oldest->second.ended_ms) {
                oldest = it;
            }
        }
        if (oldest == procmap.end()) break;
        procmap.erase(oldest);
    }
}

// The caller runs in a child forked from this server, so /proc/self/exe in it
// names the server rather than the program the caller really is. 
static const std::string& ServerExePath() {
    static const std::string path = [] {
        char buf[4096];
        ssize_t n = readlink("/proc/self/exe", buf, sizeof buf - 1);
        if (n <= 0) return std::string();
        buf[n] = '\0';
        return std::string(buf);
    }();
    return path;
}

static bool IsServerSelfPath(const std::string& path) {
    if (path == "/proc/self/exe") return true;
    const std::string& self = ServerExePath();
    return !self.empty() && path == self;
}

static bool ResolveSelfPath(std::string* path, pid_t caller) {
    if (!IsServerSelfPath(*path)) return false;

    const ProcessInfo* best = nullptr;
    for (const auto& kv : procmap) {
        const ProcessInfo& info = kv.second;
        if (info.standin_pid != caller || info.cmd.empty()) continue;
        if (best == nullptr ||
            (info.alive && !best->alive) ||
            (info.alive == best->alive && info.start_time_ms > best->start_time_ms))
            best = &info;
    }

    if (best == nullptr) {
        auto it = procmap.find(caller);
        if (it != procmap.end() && !it->second.cmd.empty()) best = &it->second;
    }

    if (best == nullptr || best->cmd == *path) return false;
    *path = best->cmd;
    return true;
}

/* ------------------------------------------------------------------ */
/* Resolver                                                           */
/* ------------------------------------------------------------------ */
/* ResolveKind() itself lives in exec_route.cpp: it is a pure question about a path
 * and the capability word, and keeping it in a file of its own is what lets a host
 * test link it without dragging in the whole server. */

static bool SearchesPath(CallMethod method) {
    switch (method) {
        case CALL_EXECVP:
        case CALL_EXECVPE:
        case CALL_EXECLP:
            return true;
        default:
            break;
    }
    return false;
}

/* ------------------------------------------------------------------ */
/* Common Helpers                                                     */
/* ------------------------------------------------------------------ */

// CLOCK_MONOTONIC rather than the wall clock: these stamps are only ever compared
// with each other, and a clock step must not make one process look older than the
// parent that started it.
static int64_t NowMillis() {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return static_cast<int64_t>(ts.tv_sec) * 1000 + ts.tv_nsec / 1000000;
}

static bool ReplacesCaller(CallMethod method) {
    switch (method) {
        case CALL_EXECVE:
        case CALL_EXECV:
        case CALL_EXECVP:
        case CALL_EXECVPE:
        case CALL_EXECL:
        case CALL_EXECLP:
        case CALL_EXECLE:
            return true;
        case CALL_METHOD_END:
            break;
    }
    return false;
}

// The pid to record as the parent of the program a request asks for.
//
// An exec replaces the caller, so the program belongs where the caller was: under
// the caller's parent, not under the caller. Recording the caller instead would
// put the program one level too deep -- as a child of a process that is only
// standing in for it -- and the tree would then say the caller still exists and
// owns a child, which is exactly what an exec has just undone.
static pid_t ParentPidFor(const SpawnRequest& req) {
    pid_t ppid = 0;

    if (!ReplacesCaller(req.call_method)) return req.caller_pid;

    ppid = iec_parent_pid(req.caller_pid);
    if (ppid > 0) return ppid;

    // The caller can be gone by now: a stand-in that was killed outright, or one
    // whose exec raced its own exit. There is no parent to name in that case, and
    // refusing the request would turn a vanished client into a failure to start a
    // program that is perfectly startable. The caller's own pid is the fallback --
    // it is at least the process the request came from -- and it is reported, so
    // that a table full of entries filed under a dead pid is not a silent thing.
    Logger::GetInstance()->LogW(
        "[exec] no parent for caller %d; recording the caller as the parent",
        (int)req.caller_pid);
    return req.caller_pid;
}

/* ------------------------------------------------------------------ */
/* Routers for All Spawn Kind                                         */
/* ------------------------------------------------------------------ */

pid_t SpawnExec(const SpawnRequest& req, char* const* prebuilt_argv,
                char* const* prebuilt_envp) {
    // Runs in the child after fork() of a multithreaded server: argv and envp
    // are pre-built in the parent on the direct kExec route so no malloc()
    // occurs here. The shebang route calls StartByKind(kind, next) after
    // rewriting argv in the child, so fall back to req.argv/req.env when
    // prebuilt pointers are not supplied.
    if (!req.cwd.empty() && chdir(req.cwd.c_str()) != 0) {
        static const char msg[] = "[exec] chdir failed, started in default path.\n";
        if (write(STDERR_FILENO, msg, sizeof msg - 1)) {}
    }

    std::vector<char*> argv_buf;
    if (!prebuilt_argv) {
        argv_buf.reserve(req.argv.size() + 1);
        for (const std::string& a : req.argv) argv_buf.push_back(const_cast<char*>(a.c_str()));
        argv_buf.push_back(nullptr);
        prebuilt_argv = argv_buf.data();
    }

    std::vector<char*> envp_buf;
    if (!prebuilt_envp) {
        envp_buf.reserve(req.env.size() + 1);
        for (const std::string& e : req.env) envp_buf.push_back(const_cast<char*>(e.c_str()));
        envp_buf.push_back(nullptr);
        prebuilt_envp = envp_buf.data();
    }

    execve(req.path.c_str(), prebuilt_argv, prebuilt_envp);
    return -1;   // reached only when execve failed
}

/* ------------------------------------------------------------------ */
/* Inherited fds                                                      */
/* ------------------------------------------------------------------ */

// A temporary copy of a source fd is taken at or above this number. It only has
// to sit above every target the request may name (0, 1 and 2), so that taking
// the copy cannot itself overwrite a descriptor that is still to be filled in.
constexpr int kTempFdFloor = 10;

// Moves the fds the request carried into the descriptors the request named.
// Reports whether that worked; a false is fatal for the child.
//
// This runs in the child of fork(), before execve(), where only async-signal-safe
// calls are allowed: dup2(), close() and fcntl() are on that list, printf() and
// malloc() are not. That is why a failure comes back as a return value instead of
// a message, and why the caller reports it with write(2).
//
// The fds that arrived with the request but were not named as targets need no
// closing. The server's poll loop receives them with MSG_CMSG_CLOEXEC, so every
// one of them is close-on-exec and the execve() below drops it; the descriptors
// dup2() creates in their place do not carry that flag -- dup2() clears
// FD_CLOEXEC on the new fd, which is POSIX behaviour -- and that is exactly what
// the child wants, so nothing has to clear or set it by hand here.
bool InstallInheritedFds(const SpawnRequest& req) {
    InheritedFd all[kMaxFds];
    size_t n = 0;
    for (const InheritedFd& fd : req.stdio_fds) {
        if (n >= static_cast<size_t>(kMaxFds)) return false;
        all[n++] = fd;
    }
    for (const InheritedFd& fd : req.extra_fds) {
        if (n >= static_cast<size_t>(kMaxFds)) return false;
        all[n++] = fd;
    }

    int temp[kMaxFds];
    int temp_floor = kTempFdFloor;
    size_t i, j;

    for (i = 0; i < n; i++) {
        temp[i] = -1;
        if (all[i].target_fd >= temp_floor) temp_floor = all[i].target_fd + 1;
    }

    // dup2(src, tgt) closes tgt before it duplicates onto it, so an entry whose
    // source is also the target of another entry would lose that source before it
    // is used: with {5 -> 0, 0 -> 1}, the first dup2 destroys the fd the second
    // one is supposed to read. Move any conflicting source above every target
    // first, then fill all targets from the copies.
    for (i = 0; i < n; i++) {
        for (j = 0; j < n; j++)
            if (j != i && all[j].target_fd == all[i].source_fd) break;
        if (j == n) continue;
        temp[i] = fcntl(all[i].source_fd, F_DUPFD, temp_floor);
        if (temp[i] < 0) return false;
    }

    for (i = 0; i < n; i++) {
        int source = temp[i] >= 0 ? temp[i] : all[i].source_fd;
        if (source == all[i].target_fd) {
            // recvmsg() installed source with MSG_CMSG_CLOEXEC, and dup2(fd, fd)
            // is a POSIX no-op that leaves FD_CLOEXEC set. Clear it explicitly.
            if (fcntl(source, F_SETFD, 0) < 0) return false;
        } else {
            if (dup2(source, all[i].target_fd) < 0) return false;
        }
    }

    // Each target holds its own copy of the descriptor now, so the temporary
    // names can go; leaving them would be a leak into the exec'd program.
    for (i = 0; i < n; i++)
        if (temp[i] >= 0) close(temp[i]);
    return true;
}

/* ------------------------------------------------------------------ */
/* Overall Spawn and Terimate Function                                */
/* ------------------------------------------------------------------ */

// Exit code of a child that never got to run the program at all. 127 is the
// shell's "command not found", so it cannot be confused with a status the program
// produced itself.
constexpr int kExecFailedExit = 127;

// Puts the child's signal mask back the way a program is entitled to start: empty.
//
// The child is forked from an event loop thread, and those run with SIGINT and
// SIGTERM blocked -- main.cpp blocks them so that a second signal cannot cut the
// server's own shutdown short (see the sigsuspend there). A mask is inherited
// across fork() and survives execve(), so without this every program started here
// would begin life unable to take those two at all: a ^C forwarded to it (see
// onSignal) would sit pending in the kernel until something unblocked it, which
// for most programs is never, and the signal would look like it had been ignored.
//
// Only the mask needs this. execve() gives every caught signal its default
// disposition on its own, and the server ignores none of them. A disposition of
// SIG_IGN such as nohup leaves behind is inherited by design, and is not the
// server's to override.
//
// sigprocmask() is on the list of calls a child of fork() may make.
void ClearInheritedSignalMask() {
    sigset_t empty;
    sigemptyset(&empty);
    sigprocmask(SIG_SETMASK, &empty, nullptr);
}

// execve resets every caught signal to its default disposition; an ignored
// signal stays ignored. kExec gets that from the kernel, but the routes that do
// not exec (kSo, kLoader) run in a child of this process and would otherwise
// keep the app's handlers -- including the runtime's shutdown handler, which
// asserts that it runs in the main process and aborts with SIGTRAP when it is
// not. Do what execve would have done before entering the program.
void ResetSignalDispositions() {
    struct sigaction old, dfl;

    for (int sig = 1; sig < NSIG; sig++) {
        if (sigaction(sig, nullptr, &old) != 0) continue;
        // SIGPIPE 是例外：会话的 stdin feeder 在应用进程里把 SIGPIPE 设成
        // SIG_IGN（写无读者管道时不要让整个应用被杀）。execve 不会复位被忽略
        // 的信号，若不在这里显式恢复，所有 shell 命令都会继承“忽略 SIGPIPE”，
        // `yes | head -1` 这类管道的语义就变了。命令进程必须拿回默认处置。
        if (sig != SIGPIPE &&
            (old.sa_handler == SIG_IGN || old.sa_handler == SIG_DFL)) {
            continue;
        }
        memset(&dfl, 0, sizeof dfl);
        dfl.sa_handler = SIG_DFL;
        sigemptyset(&dfl.sa_mask);
        sigaction(sig, &dfl, nullptr);
    }
}

extern char** environ;

// Builds the environment for a route that does not exec (kSo/kLoader/kQemu/
// kShebang). It used to be installed with setenv() in the forked child, where
// that call is not async-signal-safe and can deadlock on a lock held by another
// thread at fork time. The vector is built here, in the parent; the child only
// assigns the pre-built pointer array to environ.
void BuildInheritedEnvironment(const SpawnRequest& req,
                               std::vector<std::string>* storage,
                               std::vector<char*>* ptrs) {
    for (char** e = environ; e != nullptr && *e != nullptr; ++e)
        storage->push_back(*e);

    for (const std::string& entry : req.env) {
        const size_t eq = entry.find('=');
        if (eq == std::string::npos || eq == 0) continue;
        const std::string prefix = entry.substr(0, eq + 1);
        bool replaced = false;
        for (std::string& existing : *storage) {
            if (existing.compare(0, prefix.size(), prefix) == 0) {
                existing = entry;
                replaced = true;
                break;
            }
        }
        if (!replaced) storage->push_back(entry);
    }

    ptrs->reserve(storage->size() + 1);
    for (std::string& entry : *storage) ptrs->push_back(entry.data());
    ptrs->push_back(nullptr);
}

[[noreturn]] void StartByKind(LaunchKind kind, const SpawnRequest& req,
                              char* const* exec_argv, char* const* exec_envp) {
    switch (kind) {
        case LaunchKind::kExec:
            SpawnExec(req, exec_argv, exec_envp);   /* returns when execve failed */
            {
                static const char msg[] = "[exec] exec failed\n";
                if (write(STDERR_FILENO, msg, sizeof msg - 1)) {}
            }
            _exit(kExecFailedExit);
        case LaunchKind::kSo:
            SpawnSo(req);
            {
                static const char msg[] = "[exec] so failed\n";
                if (write(STDERR_FILENO, msg, sizeof msg - 1)) {}
            }
            _exit(kExecFailedExit);
        case LaunchKind::kQemu_x86_64:
        case LaunchKind::kQemu_aarch64:
            SpawnQemu(req);
            {
                static const char msg[] = "[exec] qemu failed\n";
                if (write(STDERR_FILENO, msg, sizeof msg - 1)) {}
            }
            _exit(kExecFailedExit);
        case LaunchKind::kLoader:
            SpawnLoader(req);
            {
                static const char msg[] = "[exec] loader failed\n";
                if (write(STDERR_FILENO, msg, sizeof msg - 1)) {}
            }
            _exit(kExecFailedExit);
        case LaunchKind::kShebang:
            SpawnShebang(req);   /* returns for a script that cannot be followed */
            {
                static const char msg[] = "[exec] shebang failed\n";
                if (write(STDERR_FILENO, msg, sizeof msg - 1)) {}
            }
            _exit(kExecFailedExit);
        default:
            // kAuto is settled before this is reached, and kUnexecutable has no
            // router.
            {
                static const char msg[] = "[exec] launch kind unsupported\n";
                if (write(STDERR_FILENO, msg, sizeof msg - 1)) {}
            }
            _exit(kExecFailedExit);
    }
}

[[noreturn]] void StartByKind(LaunchKind kind, const SpawnRequest& req) {
    StartByKind(kind, req, nullptr, nullptr);
}

/* Set once the platform has refused a native child process on this device.
 *
 * The probe only proves the API is present; an application can still be told
 * "not allowed" (a code like 16010004) on every attempt. Remembering that turns
 * a per-command delay and a per-command warning into one line at startup, and it
 * is what makes the fork fallback cheap rather than merely correct.
 *
 * It is latched only for failures that say something about the device. A request
 * the NCP route cannot carry (a non-.so launch kind, a malformed launcher) must
 * not be remembered, or the next perfectly startable command pays for it. */
static std::atomic<bool> g_ncp_refused{false};

/* ------------------------------------------------------------------ */
/* Janitor                                                            */
/* ------------------------------------------------------------------ */
/* A process the application's death cannot take with it, and the only thing
 * that can end a job after that death.
 *
 * A SIGKILLed process runs no cleanup. Its children are reparented to init and
 * keep running -- a terminal shell, the commands it started, whatever those
 * started -- with nobody left to ask about them. The death signal below ends
 * each direct child, but a shell's job is a tree: the shell's own children are
 * in groups of their own, and a program that forked is still there when its
 * parent is gone.
 *
 * So one extra process is forked here, once, with a socket to the application.
 * Every program's process-group id is written to it as it starts. It buffers
 * them -- a write arrives while the application is alive, and killing a group
 * then would end a job that is still running. When the application dies the
 * peer end of the socket closes, the read returns end-of-file, and each group is
 * killed. It then exits; it holds nothing else open, so it cannot keep a service
 * socket or a pty alive on its own.
 *
 * The janitor's own parent is the thread that forked it, but it must not take a
 * death signal from it, and it leaves the application's process group so that a
 * group-wide kill aimed at the app does not reach it either. */
static int g_janitor = -1;

static void StartJanitor() {
    if (g_janitor >= 0) return;
    int fds[2];
    // SOCK_SEQPACKET preserves message boundaries so partial reads cannot
    // misalign pid_t words or falsely trigger shutdown, and SOCK_CLOEXEC keeps
    // the descriptor out of unrelated children.
    if (socketpair(AF_UNIX, SOCK_SEQPACKET | SOCK_CLOEXEC, 0, fds) != 0) {
        if (socketpair(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0, fds) != 0) return;
    }

    const pid_t pid = fork();
    if (pid < 0) {
        close(fds[0]);
        close(fds[1]);
        return;
    }
    if (pid == 0) {
        close(fds[1]);
        setpgid(0, 0);
        prctl(PR_SET_PDEATHSIG, 0);
        const int keep = fds[0];
        // Only the socket is kept. The descriptors above are closed by number
        // rather than through /proc/self/fd because this runs in a forked child
        // of a multi-threaded process: opendir() allocates, and an allocator
        // lock held by another thread at fork time would leave the janitor
        // waiting forever for the application to die.
        for (int fd = STDERR_FILENO + 1; fd < 4096; fd++)
            if (fd != keep) close(fd);

        enum { kMaxGroups = 4096 };
        static pid_t groups[kMaxGroups];
        size_t count = 0;
        for (;;) {
            pid_t word = 0;
            size_t got = 0;
            bool eof = false;
            while (got < sizeof word) {
                const ssize_t n =
                    read(keep, reinterpret_cast<char*>(&word) + got, sizeof word - got);
                if (n < 0) {
                    if (errno == EINTR) continue;
                    eof = true;
                    break;
                }
                if (n == 0) {
                    eof = true;
                    break;
                }
                got += static_cast<size_t>(n);
            }
            if (eof) break;  // end-of-file: the application is gone
            if (word < 0) {
                const pid_t rem = -word;
                for (size_t i = 0; i < count; i++) {
                    if (groups[i] == rem) {
                        groups[i] = groups[--count];
                        break;
                    }
                }
            } else if (word > 1) {
                if (count >= kMaxGroups) {
                    // Recycle slots whose process groups have already exited.
                    for (size_t i = 0; i < count; ) {
                        if (kill(-groups[i], 0) < 0 && errno == ESRCH) {
                            groups[i] = groups[--count];
                        } else {
                            ++i;
                        }
                    }
                }
                bool dup = false;
                for (size_t i = 0; i < count; i++) {
                    if (groups[i] == word) { dup = true; break; }
                }
                if (!dup && count < kMaxGroups) groups[count++] = word;
            }
        }
        for (size_t i = 0; i < count; i++)
            if (groups[i] > 1) kill(-groups[i], SIGKILL);
        _exit(0);
    }
    close(fds[0]);
    g_janitor = fds[1];
}

/* Names one program's process group to the janitor. Recorded for every spawn,
 * including a native-child-process launch whose pid may not lead a group: a pid
 * that is not a leader has no group of that number, so the cleanup kill is a
 * harmless no-op rather than a wrong signal. */
static void RecordJobGroup(pid_t pid) {
    if (g_janitor < 0 || pid <= 0) return;
    const pid_t word = pid;
    (void)!send(g_janitor, &word, sizeof word, MSG_NOSIGNAL);
}

static void UnrecordJobGroup(pid_t pid) {
    if (g_janitor < 0 || pid <= 0) return;
    const pid_t word = -pid;
    (void)!send(g_janitor, &word, sizeof word, MSG_NOSIGNAL);
}

static std::unordered_map<pid_t, unsigned long long> g_proc_start_ticks;

static unsigned long long ReadProcStartTime(pid_t pid, char* state = nullptr,
                                            pid_t* parent = nullptr) {
    if (pid <= 0) return 0;
    char path[64];
    snprintf(path, sizeof path, "/proc/%d/stat", (int)pid);
    int fd;
    do { fd = open(path, O_RDONLY | O_CLOEXEC); } while (fd < 0 && errno == EINTR);
    if (fd < 0) return 0;
    char buf[1024];
    ssize_t n;
    do { n = read(fd, buf, sizeof buf - 1); } while (n < 0 && errno == EINTR);
    close(fd);
    if (n <= 0) return 0;
    buf[n] = '\0';
    const char* rparen = strrchr(buf, ')');
    if (!rparen) return 0;
    const char* p = rparen + 1;
    for (int field = 3; field <= 22; ++field) {
        while (*p == ' ' || *p == '\t') p++;
        if (!*p) return 0;
        if (field == 3 && state) *state = *p;
        if (field == 4 && parent) *parent = static_cast<pid_t>(strtol(p, nullptr, 10));
        if (field == 22) return strtoull(p, nullptr, 10);
        while (*p && *p != ' ' && *p != '\t') p++;
    }
    return 0;
}

// A zombie still answers kill(pid, 0). Do not treat transient procfs errors
// as proof of death, or a busy device could lose unrelated live commands.
static bool OwnerGone(pid_t pid, unsigned long long start) {
    char state = 0;
    const auto current = ReadProcStartTime(pid, &state);
    if (!current) return kill(pid, 0) < 0 && errno == ESRCH;
    return state == 'Z' || state == 'X' || (start && start != current);
}

static pid_t StartChild(SpawnRequest* req, LaunchKind kind, std::string* why, int* launch_fd) {
    // The launcher may name the relationship it needs; 0 leaves the choice here.
    if (kind == LaunchKind::kSo) {
        SoLauncher launcher;
        if (ResolveSoLauncher(req->path, launcher, nullptr)) {
            req->prikind = launcher.primary;
            ApplyLauncherDefaults(launcher.entry, req->env);
        }
    }
    const PrimaryLaunchKind requested = req->prikind;
    
    if (requested == PrimaryLaunchKind::kNcp ||
        (requested == PrimaryLaunchKind::kAuto && Caps().ncp == 1 &&
         req->extra_fds.empty() && !g_ncp_refused.load())) {
        req->prikind = PrimaryLaunchKind::kNcp;
        std::string ncp_error;
        const pid_t pid = SpawnNcp(*req, kind, &ncp_error);
        if (pid > 0) {
            Logger::GetInstance()->LogI("[exec] started pid %d as a native child process",
                                        (int)pid);
            return pid;
        }
        Logger::GetInstance()->LogW("[exec] native child process refused: %s",
                                    ncp_error.c_str());
        // Only a refusal by the platform itself is worth remembering. A message
        // such as "only so file for now!" or "bad launcher ..." describes *this
        // request* rather than the device, and latching on it would disable a
        // working NCP route for every later launcher -- on a device without fork,
        // for every command after the first non-.so one. The prefix list lives in
        // exec_ncp_refusal.h so a host test can pin it.
        if (IsNcpPlatformRefusal(ncp_error)) g_ncp_refused.store(true);
        // A launcher that asked for "auto" must not lose the route that works:
        // the probe only proves the library exports the entry point, not that this
        // application is allowed to start a child with it. Fall through to fork --
        // which is what auto would have chosen had the probe answered 0. An
        // explicit kNcp still fails, because that is what it asked for.
        if (requested == PrimaryLaunchKind::kNcp) {
            if (why) *why = "native child process refused: " + ncp_error;
            return -1;
        }
    }

    if (requested == PrimaryLaunchKind::kFork ||
        (requested == PrimaryLaunchKind::kAuto && Caps().fork == 1)) {
        req->prikind = PrimaryLaunchKind::kFork;

        // Everything the child needs is prepared in the parent: only the
        // routes that do not exec need the merged environment, and building it
        // here keeps malloc()/getenv() out of the child. The loading routes
        // still dlopen() there, which cannot be moved without replacing the
        // whole launcher model; that boundary is documented in the report.
        std::vector<std::string> child_env_storage;
        std::vector<char*> child_env_ptrs;
        std::vector<char*> exec_argv_ptrs;
        std::vector<char*> exec_envp_ptrs;
        if (kind != LaunchKind::kExec) {
            BuildInheritedEnvironment(*req, &child_env_storage, &child_env_ptrs);
        } else {
            exec_argv_ptrs.reserve(req->argv.size() + 1);
            for (const std::string& s : req->argv)
                exec_argv_ptrs.push_back(const_cast<char*>(s.c_str()));
            exec_argv_ptrs.push_back(nullptr);
            exec_envp_ptrs.reserve(req->env.size() + 1);
            for (const std::string& s : req->env)
                exec_envp_ptrs.push_back(const_cast<char*>(s.c_str()));
            exec_envp_ptrs.push_back(nullptr);
        }

        // Older shims close the Popen error pipe before installing handlers.
        // Their first OP_WAIT is the first positive proof that they survived
        // that window. Block only synchronous exec children, never sessions.
        int gate[2] = {-1, -1};
        if (launch_fd && socketpair(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0, gate) < 0) {
            if (why) *why = "cannot create exec startup gate";
            return -1;
        }
        const pid_t parent_pid = getpid();
        pid_t pid = fork();
        if (pid < 0) {
            const int err = errno;
            if (launch_fd) { close(gate[0]); close(gate[1]); }
            Logger::GetInstance()->LogE("[exec] fork failed: %s", strerror(err));
            if (why) *why = "fork failed: " + std::string(strerror(err));
            return -1;
        }
        if (pid != 0) {
            if (launch_fd) { close(gate[0]); *launch_fd = gate[1]; }
            return pid;
        }

        // The application dying must end this program, whether it is the shell or
        // one command in it. The death signal is the immediate answer; the janitor
        // is the one that also reaches the process group and the jobs started
        // after this one. The descriptor to the janitor is closed first: a child
        // holding it would keep the janitor waiting for an end-of-file that never
        // comes, and no cleanup would ever run.
        prctl(PR_SET_PDEATHSIG, SIGKILL);
        if (g_janitor >= 0) close(g_janitor);
        if (getppid() != parent_pid) _exit(kExecFailedExit);

        ClearInheritedSignalMask();
        ResetSignalDispositions();

        if (req->controlling_tty) setsid();
        else setpgid(0, 0);

        if (launch_fd) {
            close(gate[1]);
            char go;
            ssize_t n;
            do { n = read(gate[0], &go, 1); } while (n < 0 && errno == EINTR);
            close(gate[0]);
            if (n != 1) _exit(kExecFailedExit);
        }
        if (!InstallInheritedFds(*req)) {
            static const char msg[] = "[exec] inherited fd setup failed\n";
            if (write(STDERR_FILENO, msg, sizeof msg - 1)) {}
            _exit(kExecFailedExit);
        }
        // A single pointer assignment: no setenv(), no allocation, in the child.
        if (kind != LaunchKind::kExec) environ = child_env_ptrs.data();
        // A real PTY needs a controlling terminal. IEC's virtual slave is a
        // socket; its tty shim supplies the equivalent session operations.
        if (req->controlling_tty) {
            ioctl(STDIN_FILENO, TIOCSCTTY, 0);
        }
        // dlopen does not close CLOEXEC descriptors: every non-exec child would
        // otherwise inherit hundreds of host/app fds (HAP, ArkWeb DBs, eventpoll,
        // timerfd, server sockets). Meanwhile, HarmonyOS libraries (libffrt,
        // HiTrace) keep hardcoded fd numbers in globals and close/write to them
        // on subsequent fork()s (e.g. fd 3 -> /dev/ffts or 66-byte ffrt_hcs
        // records). Replace every open parent fd in [3, 1024) with an O_CLOEXEC
        // /dev/null placeholder (and close [1024, 4096)) so leaked host objects
        // are closed, libffrt writes go harmlessly to /dev/null, pipe()/open()
        // skip those slots, and exec/shim.c ignores them due to FD_CLOEXEC.
        int devnull = -1;
        if (kind != LaunchKind::kExec) {
            devnull = open("/dev/null", O_RDWR | O_CLOEXEC);
            if (devnull >= 0 && devnull < 1024) {
                int hi = fcntl(devnull, F_DUPFD_CLOEXEC, 1024);
                if (hi >= 0) {
                    close(devnull);
                    devnull = hi;
                }
            }
        }
        for (int fd = STDERR_FILENO + 1; fd < 4096; fd++) {
            if (fd == devnull) continue;
            bool keep = false;
            for (const InheritedFd& extra : req->extra_fds) {
                if (extra.target_fd == fd) { keep = true; break; }
            }
            if (keep) continue;
            if (devnull >= 0 && fd < 1024 && fcntl(fd, F_GETFD) >= 0) {
                if (dup2(devnull, fd) >= 0) {
                    fcntl(fd, F_SETFD, FD_CLOEXEC);
                } else {
                    close(fd);
                }
            } else {
                close(fd);
            }
        }
        if (devnull >= 0) close(devnull);
        StartByKind(kind, *req, exec_argv_ptrs.data(), exec_envp_ptrs.data());
    }

    if (requested == PrimaryLaunchKind::kInProc) {
        // Running a program in this process is not implemented.
        if (why) *why = "in-process launch is not implemented";
        return -1;
    }

    req->prikind = PrimaryLaunchKind::kInProc;
    if (why) {
        *why = "no launch route (fork=" + std::to_string(Caps().fork) +
               ", ncp=" + std::to_string(Caps().ncp) + ")";
    }
    return -1;
}

// Relative paths are relative to the **caller's** cwd, which travels in req.cwd;
// the server's own cwd is unrelated. Classify against the caller's directory, or
// `./script.sh` becomes "no such file" in ReadShebang()/ElfMachine() and resolves
// to kUnexecutable ("[exec] launch kind unsupported"). The child still chdir()s to
// req.cwd, so an absolute path changes nothing for it.
static std::string ResolveAgainstCwd(const std::string& path, const std::string& cwd) {
    if (path.empty() || path[0] == '/' || cwd.empty()) return path;
    if (cwd.back() == '/') return cwd + path;
    return cwd + "/" + path;
}

SpawnResult Spawn(SpawnRequest req) {
    SpawnResult res;
    if (req.path.empty()) { res.error = "path is empty"; return res; }
    req.path = ResolveAgainstCwd(req.path, req.cwd);
    // The same link resolution onExecute() does; kept here too because Spawn() is
    // also reached from sessions that never went through that handler.
    req.path = ResolveLaunchPath(req.path, req.cwd);

    // kAuto means the caller left the decision to us. It is settled before the
    // fork so that both sides agree on what is being started.
    res.kind = req.kind_hint == LaunchKind::kAuto ? ResolveKind(req.path) : req.kind_hint;

    // Capacity is enforced before the fork so a full table cannot leak a child
    // nobody can look up. Only finished entries are evicted here.
    // Reserve one slot only on admission, not on every reaper tick.
    PruneProcMap(kMaxProcEntries - 1);
    if (procmap.size() >= kMaxProcEntries) {
        res.error_code = EAGAIN;
        res.error = "process table is full";
        return res;
    }

    // Only a synchronous exec shim is a stand-in. A session client can
    // legitimately leave after dispatch and must not own the task lifetime.
    const bool watch = req.sync_wait && req.caller_pid > 1 && req.caller_pid != getpid();
    const auto owner_ticks = watch ? ReadProcStartTime(req.caller_pid) : 0;
    if (watch && OwnerGone(req.caller_pid, owner_ticks)) {
        res.error_code = ESRCH;
        res.error = "exec caller exited before launch";
        return res;
    }
    std::string start_error;
    int launch_fd = -1;
    // The host's plain execve route also serves fire-and-forget RPC users
    // that never collect OP_WAIT. Only IEC-loaded images need this barrier.
    const bool gate = watch && res.kind != LaunchKind::kExec;
    const pid_t pid = StartChild(&req, res.kind, &start_error, gate ? &launch_fd : nullptr);
    if (pid < 0) {
        res.error = start_error.empty() ? ("cannot start " + req.path) : start_error;
        return res;
    }

    // parent
    ProcessInfo info;
    info.pid = pid;
    // Where the program belongs in the process tree, which the call method decides;
    // see ParentPidFor. Deliberately not getpid(): that is the kernel's answer to
    // "who forked this", and nothing here asks that question.
    info.parent_pid = ParentPidFor(req);
    info.standin_pid = req.caller_pid;
    info.standin_ticks = owner_ticks;
    info.launch_fd = launch_fd;
    info.check_owner_ms = watch ? NowMillis() : 0;
    info.kind = res.kind;
    info.prikind = req.prikind;
    info.cmd = req.path;
    info.job = req.job;
    info.start_time_ms = NowMillis();
    info.alive = true;
    info.terminal_root = req.controlling_tty;
    procmap[info.pid] = info;
    g_proc_start_ticks[info.pid] = ReadProcStartTime(info.pid);
    // The janitor keeps the list of groups to end if the application dies; see
    // StartJanitor(). Recorded for every route, including one whose pid may not
    // lead a group: the group form then answers ESRCH and nothing is killed.
    RecordJobGroup(info.pid);

    // The synchronous shim polls OP_WAIT after dispatch.
    res.pid = pid;
    return res;
}

// Native fork/setsid children are invisible to procmap. Snapshot ancestry
// before TERM can orphan them. An IEC exec is a kernel sibling, so use its
// live stand-in as the parent edge. Never select by cwd, user or job prefix.
struct ProcessStamp {
    pid_t pid;
    unsigned long long ticks;
};

struct CancelDeadline {
    unsigned long long ticks = 0;
    int64_t due = 0;
};
static std::unordered_map<pid_t, CancelDeadline> orphan_deadlines;

static void CancelDescendants(const std::vector<pid_t>& roots, int sig, int64_t due) {
    std::vector<ProcessStamp> tree;
    std::unordered_set<pid_t> seen;
    for (pid_t root : roots) {
        const auto stamp = g_proc_start_ticks.find(root);
        if (root <= 1 || root == getpid() || stamp == g_proc_start_ticks.end() ||
            !stamp->second || ReadProcStartTime(root) != stamp->second) continue;
        if (seen.insert(root).second) tree.push_back({root, stamp->second});
    }
    const size_t root_count = tree.size();
    if (!root_count) return;
    const auto groups = seen;
    DIR* dir = opendir("/proc");
    if (!dir) return;
    std::unordered_multimap<pid_t, ProcessStamp> children;
    while (auto* entry = readdir(dir)) {
        char* end = nullptr;
        const long value = strtol(entry->d_name, &end, 10);
        if (*end || value <= 1 || value == getpid() || groups.count(value)) continue;
        const pid_t pid = static_cast<pid_t>(value);
        pid_t parent = 0;
        const auto ticks = ReadProcStartTime(pid, nullptr, &parent);
        if (!ticks || parent <= 0) continue;
        if (parent == getpid()) {
            const auto it = procmap.find(pid);
            if (it == procmap.end() || !it->second.alive || !it->second.check_owner_ms ||
                !it->second.standin_ticks ||
                ReadProcStartTime(it->second.standin_pid) != it->second.standin_ticks) continue;
            parent = it->second.standin_pid;
        }
        children.emplace(parent, ProcessStamp{pid, ticks});
    }
    closedir(dir);
    for (size_t i = 0; i < tree.size(); ++i) {
        const auto node = tree[i];
        if (ReadProcStartTime(node.pid) != node.ticks) continue;
        const auto range = children.equal_range(node.pid);
        for (auto it = range.first; it != range.second; ++it)
            if (it->second.ticks >= node.ticks && seen.insert(it->second.pid).second)
                tree.push_back(it->second);
    }
    // Children in the original group receive its signal below. Keep the
    // identities of descendants even if the parent exits during the grace.
    for (size_t i = root_count; i < tree.size(); ++i) {
        const auto child = tree[i];
        if (ReadProcStartTime(child.pid) != child.ticks) continue;
        if (sig == SIGTERM && due) {
            auto& pending = orphan_deadlines[child.pid];
            if (pending.ticks != child.ticks || pending.due > due)
                pending = {child.ticks, due};
        }
        // A synchronous IEC worker gets TERM through its stand-in. Sending
        // it here too can run a shell's cleanup trap twice. SIGKILL cannot
        // be forwarded, so it must always reach the worker directly.
        const auto it = procmap.find(child.pid);
        if (sig == SIGTERM && it != procmap.end() && it->second.alive &&
            it->second.check_owner_ms && seen.count(it->second.standin_pid)) continue;
        if (!groups.count(getpgid(child.pid))) kill(child.pid, sig);
    }
}

/* ------------------------------------------------------------------ */
/* Jobs                                                                */
/* ------------------------------------------------------------------ */

// The job id carried by an environment, or an empty string.
//
// The value is whatever followed "IEC_JOB=" in the request, which is the same
// value the child will see. Only the first entry counts: an environment cannot
// hold two values for one name, and a request that does is malformed rather
// than ambiguous.
static std::string JobOfEnv(const std::vector<std::string>& env) {
    static const char kPrefix[] = "IEC_JOB=";

    for (const std::string& entry : env)
        if (entry.compare(0, sizeof kPrefix - 1, kPrefix) == 0)
            return entry.substr(sizeof kPrefix - 1);
    return std::string();
}

// Every live process of one job. Only called on the server thread, which is the
// only place procmap is touched.
// A job owns its sub-jobs: "<parent>/t<pid>" is what toybox timeout puts in its
// child's IEC_JOB, so that its deadline can reach only that command's tree. The
// prefix match keeps tool-level cancellation working -- the outer job must still
// reach everything a sub-job started, or a cancel would leave the very processes
// timeout was meant to bound.
static bool JobOwns(const std::string& candidate, const std::string& job) {
    if (candidate == job) return true;
    return candidate.size() > job.size() &&
           candidate.compare(0, job.size(), job) == 0 &&
           candidate[job.size()] == '/';
}

static std::vector<pid_t> JobPids(const std::string& job) {
    std::vector<pid_t> pids;

    if (job.empty()) return pids;
    for (const auto& kv : procmap)
        if (kv.second.alive && JobOwns(kv.second.job, job)) pids.push_back(kv.first);
    return pids;
}

// Sends a signal to each process, and to its process group when it leads one.
//
// The group is what makes a single SIGTERM reach a pipeline or a build: the
// routes that fork put each program in a group of its own (setpgid(0, 0) in
// StartChild), and the programs a shell starts stay in that group. A pid that
// does not lead a group answers ESRCH for the group form, which is not a
// failure -- the pid form above still reaches it.
static void SignalPids(const std::vector<pid_t>& pids, int sig) {
    for (pid_t pid : pids) {
        if (pid <= 0) continue;
        if (getpgid(pid) == pid) kill(-pid, sig);
        kill(pid, sig);
    }
}


/* ------------------------------------------------------------------ */
/* Exec Server                                                        */
/* ------------------------------------------------------------------ */

ExecServer::ExecServer(const std::string& path) : SockServer(path) {
    using namespace std::placeholders;
    // Before the first fork: the janitor has to be an only child of the
    // application, not a child of something this server starts.
    StartJanitor();
    registerHandler(OP_PING,       std::bind(&ExecServer::onPing,       this, _1, _2));
    registerHandler(OP_PONG,       std::bind(&ExecServer::onPong,       this, _1, _2));
    registerHandler(OP_EXECUTE,    std::bind(&ExecServer::onExecute,    this, _1, _2));
    registerHandler(OP_WAIT,       std::bind(&ExecServer::onWait,       this, _1, _2));
    registerHandler(OP_SIGNAL,     std::bind(&ExecServer::onSignal,     this, _1, _2));
    registerHandler(OP_KILL_STANDIN, std::bind(&ExecServer::onKillStandin, this, _1, _2));
    registerHandler(OP_PTY_SIGNAL, std::bind(&ExecServer::onPtySignal, this, _1, _2));
    registerHandler(OP_PTY_PGRP,   std::bind(&ExecServer::onPtyPgrp,   this, _1, _2));
    registerHandler(OP_TERMINATE_JOB,
                    std::bind(&ExecServer::onTerminateJob, this, _1, _2));
    registerHandler(OP_SIGNAL_JOB,
                    std::bind(&ExecServer::onSignalJob, this, _1, _2));
    registerHandler(OP_LIST,       std::bind(&ExecServer::onList,       this, _1, _2));
}

// Notes how a child ended. This is one function rather than two copies because
// the same waitpid() result reaches procmap from two directions: onTick() reaps a
// child before anybody asked about it, and onWait() reaps one on demand because a
// client is waiting for it. Both have to leave the entry saying the same thing.
static void RecordExit(ProcessInfo& info, int status) {
    if (info.launch_fd >= 0) { close(info.launch_fd); info.launch_fd = -1; }
    info.alive = false;
    // The raw word, which is what OP_WAIT hands back: it is the only form that
    // still says whether the child exited or was killed by a signal.
    info.status = status;
    // The same ending made readable for a log. A signal death has no exit code of
    // its own, so it is rendered the way a shell renders it -- 128 + the signal
    // number -- which stops "killed by SIGTERM" from looking like an ordinary exit.
    // With WNOHANG and no WUNTRACED/WCONTINUED, waitpid() only ever returns exits
    // and signal deaths, so the last arm is unreachable and only there to leave the
    // field defined.
    info.exit_code = WIFEXITED(status)   ? WEXITSTATUS(status)
                   : WIFSIGNALED(status) ? 128 + WTERMSIG(status)
                                         : -1;
    info.ended_ms = NowMillis();
    g_proc_start_ticks.erase(info.pid);
    UnrecordJobGroup(info.pid);
}

// Folds the endings of native child processes into the table. They are not this
// process's children, so waitpid() never reports them; the platform's callback queues
// them and this is the only place that touches the table.
static void DrainNativeExits() {
    DrainNcpExits([](pid_t pid, int status) {
        auto it = procmap.find(pid);
        if (it != procmap.end()) RecordExit(it->second, status);
    });
}

// Runs once per pass of the poll loop, whether or not anything arrived, which is
// what makes it the right place to notice children that exited while the server
// was idle: a request-driven handler would only run again on the next request,
// and by then a pile of zombies is already sitting there.
//
// Reaping here rather than in a SIGCHLD handler is deliberate. waitpid() is itself
// async-signal-safe, but the bookkeeping that has to follow it is not: updating
// procmap can allocate, and the allocator is not reentrant. The signal can also be
// delivered to any thread, including one that is in the middle of touching that
// map. Neither problem exists here -- this runs on the thread that runs run(), the
// same one that runs onExecute, so procmap needs no lock.
//
// waitpid(-1, ...) collects any child of this process, whoever started it, so this
// rests on exec being the only service that forks: the tty service forks nothing
// (forkpty() is done on the client side). If that ever changes, the new forker has
// to reap its own children, or its exit statuses would be consumed here. A pid
// that is not in procmap is skipped for the same reason rather than treated as an
// error.
//
// SIGKILL cannot be forwarded. Watch the kernel identity of each exec
// stand-in even if it died before the first OP_WAIT.
void ExecServer::onTick() {
    // Native child processes are not this process's children, so waitpid() below
    // never reports them; their endings arrive through the platform's callback and
    // are folded into the same table here.
    DrainNativeExits();
    PruneProcMap();

    const int64_t tick = NowMillis();
    poll_timeout_ms_ = 500;
    std::vector<pid_t> abandoned;
    for (auto& item : procmap) {
        auto& process = item.second;
        if (!process.alive || !process.check_owner_ms) continue;
        // Stand-ins poll every 50 ms. If polling stops, don't sleep for
        // the ordinary 500 ms idle interval before checking for SIGKILL.
        poll_timeout_ms_ = 60;
        if (tick < process.check_owner_ms) continue;
        process.check_owner_ms = tick + 60;
        if (!OwnerGone(process.standin_pid, process.standin_ticks)) continue;
        const auto stamp = g_proc_start_ticks.find(process.pid);
        if (stamp == g_proc_start_ticks.end() || !stamp->second ||
            ReadProcStartTime(process.pid) != stamp->second) continue;
        abandoned.push_back(process.pid);
    }
    if (!abandoned.empty()) {
        CancelDescendants(abandoned, SIGKILL, 0);
        SignalPids(abandoned, SIGKILL);
    }
    for (auto it = orphan_deadlines.begin(); it != orphan_deadlines.end();) {
        const auto& pending = it->second;
        if (tick < pending.due) { ++it; continue; }
        if (ReadProcStartTime(it->first) == pending.ticks)
            kill(it->first, SIGKILL);
        it = orphan_deadlines.erase(it);
    }

    // Escalate the SIGTERMs whose grace period has run out. Checked against the
    // table rather than fired blindly: by the time this passes, an entry that is
    // gone may have been replaced by a different process with the same pid, and
    // signing that one would be killing a stranger. The start time is what tells
    // the two apart.
    if (!pending_kills_.empty()) {
        const int64_t now = NowMillis();
        for (auto it = pending_kills_.begin(); it != pending_kills_.end();) {
            if (it->due_ms > now) { ++it; continue; }

            const auto found = procmap.find(it->pid);
            if (found != procmap.end() && found->second.alive &&
                JobOwns(found->second.job, it->job) &&
                found->second.start_time_ms == it->start_ms) {
                // A group of its own if it leads one; the pid form covers the
                // routes that do not (a native child process, for one).
                if (getpgid(it->pid) == it->pid) kill(-it->pid, SIGKILL);
                kill(it->pid, SIGKILL);
            }
            it = pending_kills_.erase(it);
        }
    }

    // In a loop, because several children can have exited since the previous pass
    // and waitpid() reports them one at a time. WNOHANG so this can never stall
    // the loop on a child that is still running.
    for (;;) {
        int status = 0;
        pid_t pid = waitpid(-1, &status, WNOHANG);
        // 0 means children exist but none has exited yet, -1 that there are none
        // left or the call failed; both end the loop.
        if (pid <= 0) break;

        auto it = procmap.find(pid);
        if (it == procmap.end()) continue;
        RecordExit(it->second, status);
    }
    // Reaping is where entries stop being needed by the loop; the expiry and
    // the hard cap live in one place so every exit path gets the same cleanup.
    PruneProcMap();
}

bool ExecServer::onPing(const Packet& req, Reply& reply) {
    reply.body = req.body;
    return true;
}

bool ExecServer::onPong(const Packet& req, Reply& reply) {
    // The client never sends a pong; this only occupies the op number.
    (void)req;
    (void)reply;
    return true;
}

bool ExecServer::onExecute(const Packet& req, Reply& reply) {
    // The request is decoded into a SpawnRequest and goes no further; see the note
    // in front of the reply at the end of this function.
    SpawnRequest sr;
    // Layout: [flags][call_method][argc][envc][fd_count] then fd_count target
    // words, then NUL-terminated strings in the order file, cwd, argv..., env...;
    // see the encoder in exec/shim.c for the detail. Only what the caller asks for
    // is in these words: who the caller is comes from the connection the request
    // arrived on, not from the request itself (see Packet::caller).
    const uint8_t* b = req.body.data();
    size_t n = req.body.size();
    uint32_t flags, method, argc, envc, fd_count;
    size_t off;

    if (n < 20) {
        Logger::GetInstance()->LogE("[exec] request too short: %zu bytes", n);
        return false;
    }
    flags = get32(b);
    // Bits 0 and 1 are the shim's (EXEC_FLAG_WAIT, EXEC_FLAG_STDIO); this one is
    // set only by exec_session for a PTY shell. Reading bit 0 here made every
    // command the shim launched a session leader of its own, which silently broke
    // the shell's job control: the program left the session the terminal signals.
    sr.controlling_tty = (flags & 4u) != 0;
    sr.sync_wait = (flags & 1u) != 0;
    // Which exec the client called. Every value the shim can send is known here,
    // and anything else is a request this server cannot interpret: the field picks
    // the rule that decides where the program is filed, so guessing a method would
    // be guessing at the shape of the table. Such a request is refused.
    method = get32(b + 4);
    if (method >= CALL_METHOD_END) {
        Logger::GetInstance()->LogE("[exec] unknown call method %u", method);
        return false;
    }
    sr.call_method = static_cast<CallMethod>(method);
    // The pid of the client that sent the request, read off the connection it
    // arrived on (Packet::caller, from SO_PEERCRED -- see PeerPidOf). It is what
    // ties a child to the client that asked for it -- and, for an exec, what says
    // where the program belongs in the tree -- so a request without a usable one is
    // refused: 0 and the values that read back as negative are not pids a live
    // caller can have, and accepting one would file the child under an owner that
    // cannot be tested for liveness later.
    sr.caller_pid = static_cast<pid_t>(req.caller);
    if (sr.caller_pid <= 0) {
        // Without a peer identity the request cannot be tied to the process that
        // asked for it. Filing it under the server (the old behaviour) made
        // /proc/self/exe and the liveness checks reason about the wrong process,
        // so this is refused rather than guessed.
        Logger::GetInstance()->LogE(
            "[exec] SO_PEERCRED unavailable (caller %u); refusing the request",
            req.caller);
        put32(reply.body, 0);
        put32(reply.body, static_cast<uint32_t>(EACCES));
        const char why[] = "caller identity is unavailable\0";
        reply.body.insert(reply.body.end(), why, why + sizeof why - 1);
        return true;
    }
    argc = get32(b + 8);
    envc = get32(b + 12);
    fd_count = get32(b + 16);

    // The refusal shape the client understands: [0][errno][text NUL]. Saying why
    // is the difference between a field report that can be acted on and one that
    // only says "handler failed".
    auto refuse = [&](const std::string& why) -> bool {
        put32(reply.body, 0);
        put32(reply.body, static_cast<uint32_t>(EINVAL));
        reply.body.insert(reply.body.end(), why.begin(), why.end());
        reply.body.push_back('\0');
        return true;
    };

    // One target word per fd that arrived with the request, in the order the
    // framework received them, so the two lists have to be the same length. A
    // disagreement cannot be resolved -- whichever way the targets were then
    // matched up, they might be off by one, and the child would get the caller's
    // stderr on its stdout -- so the request is refused rather than guessed at.
    if (fd_count != req.fds.size()) {
        Logger::GetInstance()->LogE(
            "[exec] fd_count %u does not match %zu attached fds", fd_count, req.fds.size());
        return refuse("fd_count does not match the attached descriptors");
    }
    if (n < 20 + (size_t)fd_count * 4) {
        Logger::GetInstance()->LogE("[exec] request too short for %u fd targets", fd_count);
        return refuse("request too short for its descriptor targets");
    }

    // The strings start after the header and the target list, so every offset
    // below moves with fd_count.
    off = 20 + (size_t)fd_count * 4;
    for (uint32_t i = 0; i < fd_count; i++) {
        uint32_t target = get32(b + 20 + (size_t)i * 4);
        if (target >= 4096) {
            Logger::GetInstance()->LogE(
                "[exec] fd target %u is out of range", target);
            return refuse("descriptor target is out of range");
        }
        bool dup_target = false;
        for (const InheritedFd& existing : sr.stdio_fds)
            if (static_cast<uint32_t>(existing.target_fd) == target) dup_target = true;
        for (const InheritedFd& existing : sr.extra_fds)
            if (static_cast<uint32_t>(existing.target_fd) == target) dup_target = true;
        if (dup_target) {
            Logger::GetInstance()->LogE(
                "[exec] duplicate fd target %u", target);
            return refuse("duplicate descriptor target");
        }
        if (target <= STDERR_FILENO) {
            sr.stdio_fds.push_back(InheritedFd{req.fds[i], static_cast<int>(target)});
        } else {
            sr.extra_fds.push_back(InheritedFd{req.fds[i], static_cast<int>(target)});
        }
    }

    // Walks one NUL-terminated string. The length is checked as it goes, so a
    // truncated or hostile request cannot run off the end of the buffer.
    auto next = [&](const char* what, std::string& out) -> bool {
        size_t start = off;
        while (off < n && b[off] != '\0') off++;
        if (off >= n) {
            Logger::GetInstance()->LogE("[exec] %s: string is not terminated", what);
            return false;
        }
        out.assign(reinterpret_cast<const char*>(b + start), off - start);
        off++;
        return true;
    };

    std::string file, cwd;
    if (!next("file", file)) return false;
    if (!next("cwd", cwd)) return false;
    sr.cwd = cwd;
    sr.sid = 0; // todo: multisession in future.

    // A working directory that cannot be entered is refused here rather than
    // discovered after the fork. Every launch route chdir()s in the child and
    // treats a failure as "stay where you are", which for a programmatic caller
    // means "your command ran somewhere you did not ask for" -- and the only
    // trace was a line on the child's stderr, i.e. inside the output the caller
    // is collecting. Refusing turns that into an error the caller can see.
    if (!sr.cwd.empty()) {
        struct stat st {};
        // Existing is not the same as enterable: chdir() also needs search
        // permission, and the launch routes treat a failed chdir() as "stay in the
        // server's directory", which is exactly the silent wrong-cwd this refusal
        // exists to prevent. Keep the failing errno from the check that failed:
        // reading it afterwards can report an unrelated stale errno (for a regular
        // file that was "No child processes", which sent the reader down the wrong
        // path).
        int why = 0;
        if (stat(sr.cwd.c_str(), &st) != 0) {
            why = errno;
        } else if (!S_ISDIR(st.st_mode)) {
            why = ENOTDIR;
        } else if (access(sr.cwd.c_str(), X_OK) != 0) {
            why = errno;
        }
        if (why != 0) {
            Logger::GetInstance()->LogW("[exec] cwd %s is not an enterable directory: %s",
                                        sr.cwd.c_str(), strerror(why));
            put32(reply.body, 0);
            put32(reply.body, static_cast<uint32_t>(ENOENT));
            return true;
        }
    }

    const bool self_path = ResolveSelfPath(&file, sr.caller_pid);
    if (self_path)
        Logger::GetInstance()->LogI("[exec] self path -> %s (caller %d)",
                                    file.c_str(), (int)sr.caller_pid);

    for (uint32_t i = 0; i < argc; i++) {
        std::string a;
        if (!next("argv", a)) return false;
        sr.argv.push_back(a);
    }
    for (uint32_t i = 0; i < envc; i++) {
        std::string e;
        if (!next("env", e)) return false;
        sr.env.push_back(e);
    }

    // The job a request belongs to travels in the environment, not in a field of
    // its own; see the note on SpawnRequest::job. Read before IEC_SYSROOT is
    // appended so that the value recorded is the one the caller sent, not one
    // this function invented.
    sr.job = JobOfEnv(sr.env);

    // Every request passes through here, whatever member of the family sent it, which is
    // why the fake root is applied at this point rather than inside the path search. That
    // search is only reached by the three calls whose names end in p, and the calls that
    // name an absolute path -- the shell a terminal starts, for one -- never go near it.
    // Use IEC_SYSROOT from the request environment (falling back to compile-time
    // FAKE_SYSROOT) so versioned runtimes under files/runtime-<ver>/ resolve /bin/sh
    // and other system-bin paths to the active runtime. Logged after this, so what the
    // log shows is what will be started.
    const std::string sysroot = SysrootForEnv(sr.env);
    if (!self_path) file = UnderFakeRoot(file, sysroot);

    std::string fd_map;
    for (const InheritedFd& fd : sr.stdio_fds)
        fd_map += " " + std::to_string(fd.source_fd) + "->" + std::to_string(fd.target_fd);
    for (const InheritedFd& fd : sr.extra_fds)
        fd_map += " " + std::to_string(fd.source_fd) + "->" + std::to_string(fd.target_fd);
    Logger::GetInstance()->LogI(
        "[exec] file=%s cwd=%s flags=0x%x method=%d caller=%d argc=%u envc=%u fds=%zu%s",
        file.c_str(), cwd.empty() ? "(inherit)" : cwd.c_str(),
        flags, (int)sr.call_method, (int)sr.caller_pid, argc, envc, req.fds.size(),
        fd_map.c_str());

    // Full argv/env is diagnostic material, not routine Info: a command line
    // can carry a password or a token, so it is Debug and off by default.
    for (size_t i = 0; i < sr.argv.size(); i++)
        Logger::GetInstance()->LogD("[exec]   argv[%zu] = %s", i, sr.argv[i].c_str());
    for (size_t i = 0; i < sr.env.size(); i++)
        Logger::GetInstance()->LogD("[exec]   env[%zu] = %s", i, sr.env[i].c_str());

    // The client-side fs shim maps absolute paths (including the PATH entries a
    // shell stats before exec) relative to this root. A real execve() replaces
    // the environment with sr.env, and the shared-object route installs sr.env
    // in the child, so the root has to travel with the request rather than be
    // set only in the server's own process.
    bool has_iec_root = false;
    for (std::string& e : sr.env) {
        if (e.compare(0, 12, "IEC_SYSROOT=") == 0) {
            if (e.size() == 12 || e[12] != '/') {
                e = std::string("IEC_SYSROOT=") + sysroot;
                Logger::GetInstance()->LogD("[exec]   env[] = %s (replaced)", e.c_str());
            }
            has_iec_root = true;
            break;
        }
    }
    if (!has_iec_root) {
        const std::string iec_root = std::string("IEC_SYSROOT=") + sysroot;
        sr.env.push_back(iec_root);
        Logger::GetInstance()->LogD("[exec]   env[] = %s (added)", iec_root.c_str());
    }
    if (off != n)
        Logger::GetInstance()->LogW("[exec] %zu trailing bytes ignored", n - off);

    if (SearchesPath(sr.call_method)) {
        sr.path = ResolveFilePath(file, sr.env, sr.cwd);
        if (sr.path.empty()) {
            Logger::GetInstance()->LogW("[exec] %s: no such file on PATH (method %d)",
                                        file.c_str(), (int)sr.call_method);
            put32(reply.body, 0);                        // no pid: nothing was started
            put32(reply.body, static_cast<uint32_t>(ENOENT));
            return true;
        }
        if (sr.path != file)
            Logger::GetInstance()->LogI("[exec] %s resolved to %s",
                                        file.c_str(), sr.path.c_str());
    } else {
        sr.path = file;
    }
    // 相对路径按调用者 cwd 归一化后再判定 launch kind（见 ResolveAgainstCwd）。
    sr.path = ResolveAgainstCwd(sr.path, sr.cwd);
    // 启动器可能是符号链接：真实链接由内核跟随，但本运行时用 .IEC_SYMLINK 标记文件
    // 模拟链接，内核看不见它。不在这里解析，`ln -s bin/ls myls; ./myls` 会被判成
    // kUnexecutable，shell 退回按脚本执行文本启动器。见 ResolveLaunchPath()。
    sr.path = ResolveLaunchPath(sr.path, sr.cwd);
    sr.kind_hint = ResolveKind(sr.path);

    // 不是 ELF、不是 launcher、也没有 shebang 的文本文件：execve(2) 会返回
    // ENOEXEC，POSIX shell 收到后会改用 sh 重试（`./v.sh` 没有 shebang 也能跑）。
    // 若在这里起一个"成功启动但 exit 127"的替身，调用方永远等不到那个 errno。
    if (sr.kind_hint == LaunchKind::kUnexecutable) {
        put32(reply.body, 0);
        put32(reply.body, static_cast<uint32_t>(ENOEXEC));
        return true;
    }

    // A request turns into a real process whose stdio is the caller's: the fds
    // that came with the request are dup2'd onto the targets the request named, in
    // the child, before it execs (see InstallInheritedFds). The pid goes back in
    // the reply, and it is the whole point of the reply: the caller has no other
    // way to name this child, and OP_WAIT is how it collects the exit status.
    SpawnResult res = Spawn(sr);
    if (res.pid < 0) {
        Logger::GetInstance()->LogE(
            "[exec] spawn failed: %s",
            res.error.empty() ? "unknown error" : res.error.c_str());
        // Tell the client why, not just "handler failed": at the far end this is
        // the difference between "your shell is broken" and "the native child
        // process API refused and fork is unavailable too". Shape:
        // [0][errno][message NUL]: the first two words are the refusal shape the
        // client already understands, the text is what it can show a human.
        put32(reply.body, 0);
        put32(reply.body, static_cast<uint32_t>(res.error_code));
        const std::string why = res.error.empty() ? "cannot start" : res.error;
        reply.body.insert(reply.body.end(), why.begin(), why.end());
        reply.body.push_back('\0');
        return true;
    }
    Logger::GetInstance()->LogI("[exec] spawned pid %d", (int)res.pid);
    put32(reply.body, static_cast<uint32_t>(res.pid));
    return true;
}

// Answers whether one child has finished, and with what status. It is the second
// half of the exec handshake: the client's stand-in polls this until the state
// word flips, then leaves with the same status, so that its caller's waitpid()
// sees what the real program did (see the wait loop in exec/shim.c).
//
// Only a pid this server really spawned may be waited for, and procmap is the
// authority on that, not waitpid() itself: waitpid() would happily answer for any
// child of this process, and the request names the pid as a plain unsigned word,
// so a request for -1 -- which collects an arbitrary child -- or for a child of
// some future feature has to be refused here rather than looked up and passed on.
bool ExecServer::onWait(const Packet& req, Reply& reply) {
    if (req.body.size() < 4) {
        Logger::GetInstance()->LogE("[exec] wait request too short: %zu bytes", req.body.size());
        return false;
    }
    pid_t pid = static_cast<pid_t>(get32(req.body.data()));

    // A native child's ending may already have arrived through the platform's
    // callback; fold those in before asking the kernel about anything.
    DrainNativeExits();

    auto it = procmap.find(pid);
    if (it == procmap.end()) {
        Logger::GetInstance()->LogW(
            "[exec] wait for pid %d: not a process this server spawned", (int)pid);
        return false;
    }

    // Only live forked children need polling. Native exits arrive via the
    // callback, and onTick may already have collected a forked child's status.
    ProcessInfo& info = it->second;
    const pid_t caller = static_cast<pid_t>(req.caller);
    if (caller != getpid()) {
        const bool is_owner = caller > 0 &&
            ((info.standin_pid > 0 && caller == info.standin_pid) ||
             (info.parent_pid > 0 && caller == info.parent_pid));
        if (!is_owner) {
            Logger::GetInstance()->LogW(
                "[exec] wait for pid %d refused: caller %d is not owner %d",
                (int)pid, (int)caller, (int)info.standin_pid);
            return false;
        }
    }
    if (info.check_owner_ms && caller == info.standin_pid) {
        if (info.launch_fd >= 0) {
            ssize_t n;
            do { n = send(info.launch_fd, "1", 1, MSG_NOSIGNAL); } while (n < 0 && errno == EINTR);
            close(info.launch_fd);
            info.launch_fd = -1;
        }
        info.check_owner_ms = NowMillis() + 60;
    }
    if (info.alive && info.prikind != PrimaryLaunchKind::kNcp) {
        int status = 0;
        const pid_t reaped = waitpid(pid, &status, WNOHANG);
        if (reaped < 0) {
            Logger::GetInstance()->LogE("[exec] waitpid(%d) failed: %s", (int)pid, strerror(errno));
            return false;
        }
        if (reaped == pid) RecordExit(info, status);
    }

    put32(reply.body, info.alive ? 0 : 1);
    put32(reply.body, info.alive ? 0 : static_cast<uint32_t>(info.status));
    if (!info.alive) procmap.erase(it);
    return true;
}

// Delivers a signal to a program this server started, on behalf of the stand-in
// that received it. The stand-in is where a terminal's signals land -- it is what
// the caller's shell left in the foreground process group -- while the program
// runs here, in the server's own process group and session, so the kernel never
// hands it the signal and no kill() aimed at the stand-in reaches it either. This
// is the other half of the catch-and-forward the client does (see the signal
// section in exec/shim.c).
//
// The pid is checked against procmap first, exactly as onWait() does and for the
// same reason: the request names it as a plain unsigned word, and without the
// lookup this would be a general-purpose kill() for any client of this socket --
// a request for pid -1 or 0 would reach the server's whole process group, and any
// child of the server could be named. procmap is the authority on which pids this
// server may be asked about, not the kernel.
// Answers a foreground-group claim with the group the shell really foregrounded.
//
// A program started here runs in this server's session, but its shell put a
// stand-in -- a local child of the shell, in the shell's session -- in the
// terminal's foreground group. The client shim's start-up claim names the
// program's own group, which no terminal signal can be aimed at: it is not in
// the shell's session, so the tty service would have to reject it. Translating
// the claim to the stand-in's group (and the stand-in's session) is the only
// answer that keeps ^C, ^Z and SIGWINCH working for real programs.
bool ExecServer::onPtyPgrp(const Packet& req, Reply& reply) {
    if (req.body.size() != 8) return false;
    pid_t group = static_cast<pid_t>(get32(req.body.data()));
    pid_t sid = static_cast<pid_t>(get32(req.body.data() + 4));

    // With job control off the stand-in is a member, not the leader. Its
    // pid becomes stale as soon as the command exits. Walk through any
    // intermediate IEC groups to the group the interactive shell assigned.
    for (size_t depth = 0; depth < procmap.size(); ++depth) {
        const auto it = procmap.find(group);
        if (it == procmap.end() || !it->second.alive || it->second.terminal_root ||
            it->second.standin_pid <= 0) break;
        const pid_t next = getpgid(it->second.standin_pid);
        if (next <= 1 || next == group) break;
        const pid_t real_sid = getsid(next);
        if (real_sid <= 0) break;
        group = next;
        sid = real_sid;
    }
    put32(reply.body, static_cast<uint32_t>(group));
    put32(reply.body, static_cast<uint32_t>(sid));
    return true;
}

bool ExecServer::onPtySignal(const Packet& req, Reply& reply) {
    if (static_cast<pid_t>(req.caller) != getpid()) {
        Logger::GetInstance()->LogW(
            "[exec] pty stop refused: caller %u is not host process", req.caller);
        return false;
    }
    if (req.body.size() != 12) return false;
    const pid_t group = get32(req.body.data());
    const pid_t sid = get32(req.body.data() + 4);
    const int sig = get32(req.body.data() + 8);
    if (sig != SIGTSTP || group <= 0 || sid <= 0 || group == getpgrp() || getsid(group) != sid)
        return false;
    bool found = false;
    for (auto& item : procmap) {
        const auto& process = item.second;
        if (!process.alive || process.terminal_root) continue;
        // The group the shell put in the foreground is the stand-in's group, and
        // the stand-in is exactly the caller that asked for this program: its pid
        // is the group id the terminal names. Matching the program's own group
        // would never find it -- the program runs as this server's child with a
        // group of its own, which is the very thing the stand-in exists to fix.
        if (process.standin_pid != group) continue;
        // SIGTSTP cannot do the job in either place: the program's group is
        // orphaned in this session and the kernel discards the stop, and the
        // stand-in has to end up stopped for the shell to report the job as
        // stopped. SIGSTOP cannot be caught or discarded, so stop the program
        // first (it cannot run on without the stand-in noticing) and then the
        // stand-in. bg/fg sends SIGCONT, which the stand-in catches and relays.
        kill(process.pid, SIGSTOP);
        // A pending TSTP would be forwarded and re-raised by the shim on
        // resume, stopping the job a second time immediately after bg/fg.
        kill(process.standin_pid, SIGSTOP);
        found = true;
    }
    if (found) put32(reply.body, 1);
    Logger::GetInstance()->LogI("[exec] pty stop: group %d %s", (int)group,
                                found ? "matched a stand-in" : "matched nothing");
    return found;
}

// Killing the proxy first makes waitpid()/Node's exit event observable
// before the worker stops writing. Leave the proxy alive to mirror the
// worker's wait status. A stale or unrelated pid gets ordinary kill semantics.
bool ExecServer::onKillStandin(const Packet& req, Reply& reply) {
    if (req.body.size() != 4) return false;
    const pid_t proxy = static_cast<pid_t>(get32(req.body.data()));
    const pid_t caller = static_cast<pid_t>(req.caller);
    bool handled = false;
    if (caller > 0 && proxy > 1 && proxy != getpid() && iec_parent_pid(proxy) == caller) {
        for (const auto& item : procmap) {
            const auto& p = item.second;
            if (!p.alive || !p.check_owner_ms || p.standin_pid != proxy ||
                !p.standin_ticks || ReadProcStartTime(proxy) != p.standin_ticks) continue;
            const auto start = g_proc_start_ticks.find(p.pid);
            if (start == g_proc_start_ticks.end() || !start->second ||
                ReadProcStartTime(p.pid) != start->second) continue;
            CancelDescendants({p.pid}, SIGKILL, 0);
            SignalPids({p.pid}, SIGKILL);
            // A stopped proxy cannot consume OP_WAIT until resumed.
            char state = 0;
            if (ReadProcStartTime(proxy, &state) == p.standin_ticks && state == 'T')
                kill(proxy, SIGCONT);
            handled = true;
            break;
        }
    }
    put32(reply.body, handled ? 1 : 0);
    return true;
}

bool ExecServer::onSignal(const Packet& req, Reply& reply) {
    if (req.body.size() < 8) {
        Logger::GetInstance()->LogE("[exec] signal request too short: %zu bytes", req.body.size());
        return false;
    }
    pid_t pid = static_cast<pid_t>(get32(req.body.data()));
    int signo = static_cast<int>(get32(req.body.data() + 4));

    auto it = procmap.find(pid);
    if (it == procmap.end()) {
        Logger::GetInstance()->LogW(
            "[exec] signal %d for pid %d: not a process this server spawned",
            signo, (int)pid);
        return false;
    }

    const ProcessInfo& info = it->second;
    const pid_t caller = static_cast<pid_t>(req.caller);
    if (caller != getpid()) {
        const bool allowed =
            caller > 0 &&
            ((info.standin_pid > 0 && caller == info.standin_pid) ||
             (info.parent_pid > 0 && caller == info.parent_pid));
        if (!allowed) {
            Logger::GetInstance()->LogW(
                "[exec] signal %d for pid %d refused: caller %d is not owner %d",
                signo, (int)pid, (int)caller, (int)info.standin_pid);
            return false;
        }
    }

    // Already reaped or recycled PID: treat like ESRCH so we never signal a
    // stranger that reused the pid.
    if (!info.alive) return true;
    const auto st_it = g_proc_start_ticks.find(pid);
    if (st_it != g_proc_start_ticks.end() && st_it->second != 0) {
        const unsigned long long cur = ReadProcStartTime(pid);
        if (cur != 0 && cur != st_it->second) {
            Logger::GetInstance()->LogW(
                "[exec] signal %d for pid %d skipped: starttime mismatch",
                signo, (int)pid);
            return true;
        }
    }

    // ESRCH is not a failure. The child can exit between the stand-in catching the
    // signal and this request arriving, and that race is the normal case for a
    // signal that ends a program: the status it left behind is what the next
    // OP_WAIT reports, so there is nothing left to do and nothing wrong. Every
    // other failure (EINVAL for a signal number that does not exist, EPERM) is
    // reported to the client rather than swallowed.
    // Every IEC exec creates another process group. Its members include
    // the stand-ins for foreground commands launched without job control.
    // They forward to the next IEC group, just as the outer stand-in did.
    // A forwarded TERM may already be covered by the outer cancellation.
    // Avoid walking procfs once per command in a deep chain.
    const auto pending = orphan_deadlines.find(pid);
    if (signo == SIGKILL || (signo == SIGTERM &&
        (pending == orphan_deadlines.end() || pending->second.ticks != ReadProcStartTime(pid))))
        CancelDescendants({pid}, signo, NowMillis() + 800);
    const bool cascade = signo == SIGINT || signo == SIGQUIT ||
                         signo == SIGTERM || signo == SIGKILL || signo == SIGHUP;
    const pid_t target = cascade && pid > 1 && getpgid(pid) == pid &&
                         pid != getpgrp() ? -pid : pid;
    if (kill(target, signo) < 0 && errno != ESRCH) {
        Logger::GetInstance()->LogE("[exec] kill(%d, %d) failed: %s",
                                    (int)pid, signo, strerror(errno));
        return false;
    }
    // The reply is empty: whether the signal was accepted or refused is the whole
    // answer, and the fate of the program shows up in OP_WAIT like any other end.
    return true;
}

// Delivers one signal to every process of a job. This is the primitive toybox
// timeout needs: it owns the deadline and the TERM -> KILL escalation, but the
// programs it started are the server's children, not its own, so a plain
// kill(-pid) cannot name them (process groups are deliberately flat here; see
// the OP_TERMINATE_JOB comment). Sending to the job reaches them all.
bool ExecServer::onSignalJob(const Packet& req, Reply& reply) {
    if (req.body.size() < 5) {
        Logger::GetInstance()->LogE("[exec] signal job request too short: %zu bytes",
                                    req.body.size());
        return false;
    }
    const int signo = static_cast<int>(get32(req.body.data()));
    std::string job(reinterpret_cast<const char*>(req.body.data() + 4),
                    req.body.size() - 4);
    if (!job.empty() && job.back() == '\0') job.pop_back();
    if (job.empty()) {
        Logger::GetInstance()->LogE("[exec] signal job: empty id");
        return false;
    }
    const pid_t caller = static_cast<pid_t>(req.caller);
    if (caller != getpid()) {
        const auto cit = procmap.find(caller);
        const bool allowed = (cit != procmap.end() && !cit->second.job.empty() &&
                              JobOwns(job, cit->second.job));
        if (!allowed) {
            Logger::GetInstance()->LogW(
                "[exec] signal job %s refused: unauthorized caller %d",
                job.c_str(), (int)caller);
            return false;
        }
    }

    const std::vector<pid_t> pids = JobPids(job);
    if (!pids.empty()) SignalPids(pids, signo);
    Logger::GetInstance()->LogI("[exec] signal job %s: %zu process(es), signal %d",
                                job.c_str(), pids.size(), signo);
    put32(reply.body, static_cast<uint32_t>(pids.size()));
    return true;
}

// Ends every process of one job, gently first and with SIGKILL once the grace
// period has passed. See OP_TERMINATE_JOB for why the request names a job rather
// than a pid.
//
// SIGTERM goes out here, on the server thread, and the escalation is left to
// onTick(): a timer thread would have to read procmap to avoid killing a recycled
// pid, and procmap is not shared. The cost is that the SIGKILL lands up to one
// poll pass (500 ms) after the deadline, which is well inside what a caller that
// asked for a grace period is prepared to wait.
bool ExecServer::onTerminateJob(const Packet& req, Reply& reply) {
    if (req.body.size() < 5) {
        Logger::GetInstance()->LogE("[exec] terminate job: request too short: %zu",
                                    req.body.size());
        return false;
    }

    const uint32_t grace_ms = get32(req.body.data());
    std::string job(reinterpret_cast<const char*>(req.body.data() + 4),
                    req.body.size() - 4);
    if (!job.empty() && job.back() == '\0') job.pop_back();
    if (job.empty()) {
        Logger::GetInstance()->LogE("[exec] terminate job: empty id");
        return false;
    }
    const pid_t caller = static_cast<pid_t>(req.caller);
    if (caller != getpid()) {
        const auto cit = procmap.find(caller);
        const bool allowed = (cit != procmap.end() && !cit->second.job.empty() &&
                              JobOwns(job, cit->second.job));
        if (!allowed) {
            Logger::GetInstance()->LogW(
                "[exec] terminate job %s refused: unauthorized caller %d",
                job.c_str(), (int)caller);
            return false;
        }
    }

    const std::vector<pid_t> pids = JobPids(job);
    const int64_t due = NowMillis() + static_cast<int64_t>(grace_ms);
    CancelDescendants(pids, grace_ms ? SIGTERM : SIGKILL, due);
    if (grace_ms == 0) {
        SignalPids(pids, SIGKILL);
    } else {
        SignalPids(pids, SIGTERM);
        for (pid_t pid : pids) {
            const auto it = procmap.find(pid);
            if (it == procmap.end()) continue;
            PendingKill pending;
            pending.pid = pid;
            pending.job = job;
            pending.start_ms = it->second.start_time_ms;
            pending.due_ms = due;
            pending_kills_.push_back(pending);
        }
    }

    Logger::GetInstance()->LogI("[exec] terminate job %s: %zu process(es), grace %u ms",
                                job.c_str(), pids.size(), grace_ms);
    put32(reply.body, static_cast<uint32_t>(pids.size()));
    return true;
}

// One line per process this server started; see OP_LIST. The command goes last
// because it is the only field that may contain spaces.
bool ExecServer::onList(const Packet& req, Reply& reply) {
    (void)req;

    std::string out;
    for (const auto& kv : procmap) {
        const ProcessInfo& p = kv.second;
        out += "pid " + std::to_string(p.pid);
        out += " job " + (p.job.empty() ? std::string("-") : p.job);
        out += " alive " + std::to_string(p.alive ? 1 : 0);
        out += " code " + std::to_string(p.exit_code);
        out += " cmd " + p.cmd + "\n";
    }
    reply.body.assign(out.begin(), out.end());
    return true;
}
