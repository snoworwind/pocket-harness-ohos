/* One invocation in a disposable IEC command process. Trusted guests only. */
#include "iec_guest.h"
#include <elf.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

int iec_qemu_main(int argc, char **argv, int guest_fd, const char *prefix);
int iec_linux_main(int argc, char **argv);
int qemu_entry(int argc, char **argv);

/* Consumed by load_elf_interp in this single-use IEC child. */
int iec_linux_interp_fd = -1;
const char *iec_guest_argv0;
static char launcher[PATH_MAX];
char iec_guest_root[PATH_MAX];
char iec_link_root[PATH_MAX];
int iec_map_root_owner;
extern int iec_private_execve(const char *, char *const [], char *const []);
int iec_guest_exec(const char *, char **, char **);

/* Also deny process launch from statically linked GLib helpers. */
pid_t __wrap_fork(void);
int __wrap_execv(const char *, char *const []);
int __wrap_execve(const char *, char *const [], char *const []);
extern __typeof__(posix_spawn) __wrap_posix_spawn;
extern __typeof__(posix_spawnp) __wrap_posix_spawnp
    __attribute__((alias("__wrap_posix_spawn")));

int __wrap_posix_spawn(pid_t *pid, const char *path,
                       const posix_spawn_file_actions_t *actions,
                       const posix_spawnattr_t *attrs, char *const argv[], char *const envp[])
{
    return ENOSYS;
}

pid_t __wrap_fork(void)
{
    errno = ENOSYS;
    return -1;
}

int __wrap_execv(const char *path, char *const argv[])
{
    errno = ENOSYS;
    return -1;
}

int __wrap_execve(const char *path, char *const argv[], char *const envp[])
{
    return __wrap_execv(path, argv);
}

enum { INTERP_SIZE = 64 };

/* Pass NULL for the loader itself. It must be a self-contained ET_DYN. */
static int valid_guest(int fd, char *interp)
{
    struct stat st;
    Elf64_Ehdr h;
    int entry = 0, dynamic = 0;

    if (fstat(fd, &st) || !S_ISREG(st.st_mode) ||
        pread(fd, &h, sizeof(h), 0) != sizeof(h) ||
        memcmp(h.e_ident, ELFMAG, SELFMAG) ||
        h.e_ident[EI_CLASS] != ELFCLASS64 ||
        h.e_ident[EI_DATA] != ELFDATA2LSB ||
        h.e_ident[EI_VERSION] != EV_CURRENT ||
        h.e_version != EV_CURRENT || h.e_machine != EM_AARCH64 ||
        (h.e_type != ET_EXEC && h.e_type != ET_DYN) || h.e_ehsize != sizeof(h) ||
        h.e_phentsize != sizeof(Elf64_Phdr) || !h.e_phnum ||
        h.e_phnum == PN_XNUM || h.e_phoff < sizeof(h) ||
        h.e_phoff > (uint64_t)st.st_size ||
        h.e_phnum > (st.st_size - h.e_phoff) / sizeof(Elf64_Phdr)) {
        return 0;
    }
    for (unsigned i = 0; i < h.e_phnum; ++i) {
        Elf64_Phdr p;
        if (pread(fd, &p, sizeof(p), h.e_phoff + i * sizeof(p)) != sizeof(p)) {
            return 0;
        }
        if (p.p_type == PT_INTERP || p.p_type == PT_DYNAMIC) {
            if (p.p_offset > (uint64_t)st.st_size || !p.p_filesz ||
                p.p_filesz > st.st_size - p.p_offset) {
                return 0;
            }
            if (p.p_type == PT_INTERP) {
                if (!interp || interp[0] || p.p_filesz > INTERP_SIZE ||
                    pread(fd, interp, p.p_filesz, p.p_offset) != (ssize_t)p.p_filesz ||
                    memchr(interp, 0, p.p_filesz) != interp + p.p_filesz - 1 ||
                    (strcmp(interp, "/lib/ld-musl-aarch64.so.1") &&
                     strcmp(interp, "/lib/ld-linux-aarch64.so.1"))) {
                    return 0;
                }
            } else if (++dynamic > 1 || p.p_filesz % sizeof(Elf64_Dyn)) {
                return 0;
            }
        }
        if (p.p_type == PT_LOAD) {
            if (p.p_filesz > p.p_memsz || p.p_offset > (uint64_t)st.st_size ||
                p.p_filesz > st.st_size - p.p_offset ||
                p.p_memsz > UINT64_MAX - p.p_vaddr) {
                return 0;
            }
            if ((p.p_flags & PF_X) && h.e_entry >= p.p_vaddr &&
                h.e_entry - p.p_vaddr < p.p_filesz) {
                entry = 1;
            }
        }
    }
    if (!interp) {
        return entry && dynamic && h.e_type == ET_DYN;
    }
    return entry && (interp[0] ? dynamic : (!dynamic && h.e_type == ET_EXEC));
}

static int open_loader(const char *prefix, const char *interp)
{
    char path[PATH_MAX], resolved[PATH_MAX];
    size_t n = strlen(prefix);
    if (snprintf(path, sizeof(path), "%s%s", prefix, interp) >= (int)sizeof(path) ||
        !iec_fs_realpath(path, resolved) || strncmp(resolved, prefix, n) || resolved[n] != '/') {
        return -1;
    }
    int fd = open(resolved, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW);
    if (fd >= 0 && !valid_guest(fd, NULL)) {
        close(fd);
        return -1;
    }
    return fd;
}

/* IEC executes validated ELF images as data on noexec filesystems. Only
 * relax X_OK for a readable, supported guest executable, never a directory. */
int iec_guest_access(int d, const char *path, int mode, int flags)
{
    int rc = iec_fs_faccessat(d, path, mode, flags);
    if (!rc || !(mode & X_OK) || (errno != EACCES && errno != EPERM) ||
        (flags & AT_SYMLINK_NOFOLLOW)) return rc;
    int saved = errno;
    char interp[INTERP_SIZE] = {0}, buf[PATH_MAX];
    const char *p = iec_guest_open_path(d, path, 0, buf);
    if (p && !iec_fs_faccessat(d, path, (mode & ~X_OK) | R_OK, flags)) {
        int fd = openat(d, p, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
        if (fd >= 0) {
            int ok = valid_guest(fd, interp);
            close(fd);
            if (ok) return 0;
        }
    }
    errno = saved;
    return -1;
}

/* The IEC shim starts the fixed linux launcher and becomes its wait proxy.
 * No guest filename is ever used as the service command. */
int iec_guest_exec(const char *file, char **args, char **env)
{
    char resolved[PATH_MAX], interp[INTERP_SIZE] = {0};
    if (!iec_fs_realpath(file, resolved)) return -1;
    int fd = open(resolved, O_RDONLY | O_CLOEXEC | O_NONBLOCK);
    if (fd < 0) return -1;
    int ok = valid_guest(fd, interp);
    close(fd);
    if (!ok) {
        errno = ENOEXEC;
        return -1;
    }
    if (interp[0]) {
        if (!iec_guest_root[0] || (fd = open_loader(iec_guest_root, interp)) < 0) {
            errno = ENOENT;
            return -1;
        }
        close(fd);
    }
    if (!launcher[0]) {
        errno = ENOSYS;
        return -1;
    }
    size_t argc = 0, envc = 0;
    while (args[argc]) ++argc;
    while (env[envc]) ++envc;
    char **av = calloc(argc + 10, sizeof(*av));
    char **ep = calloc(envc + 3, sizeof(*ep));
    if (!av || !ep) {
        free(av);
        free(ep);
        errno = ENOMEM;
        return -1;
    }
    size_t n = 0;
    av[n++] = launcher;
    if (iec_map_root_owner) av[n++] = (char *)"--map-root-owner";
    if (iec_link_root[0]) {
        av[n++] = (char *)"--link-root";
        av[n++] = iec_link_root;
    }
    if (iec_guest_root[0]) {
        av[n++] = (char *)"--root";
        av[n++] = iec_guest_root;
    }
    av[n++] = (char *)"--argv0";
    av[n++] = argc ? args[0] : (char *)"";
    av[n++] = resolved;
    for (size_t i = 1; i < argc; ++i) av[n++] = args[i];
    n = 0;
    for (size_t i = 0; i < envc; ++i) {
        if (strncmp(env[i], "LD_", 3) && strncmp(env[i], "QEMU_", 5) &&
            strncmp(env[i], "IEC_", 4)) ep[n++] = env[i];
    }
    /* Keep descendants in the original job even with a guest-supplied envp.
     * Never let the guest select a different IEC runtime or cancellation job. */
    int job = 0, root = 0;
    for (char **s = environ; *s; ++s) {
        if (!job && !strncmp(*s, "IEC_JOB=", 8)) {
            ep[n++] = *s;
            job = 1;
        }
        if (!root && !strncmp(*s, "IEC_SYSROOT=", 12)) {
            ep[n++] = *s;
            root = 1;
        }
    }
    iec_private_execve(launcher, av, ep);
    int saved = errno;
    free(av);
    free(ep);
    errno = saved;
    return -1;
}

static int valid_root(const char *dir, char *resolved)
{
    struct stat st;
    return realpath(dir, resolved) && strcmp(resolved, "/") &&
           !stat(resolved, &st) && S_ISDIR(st.st_mode);
}

/* Both IEC routes pass [launcher, guest path, guest arguments...] here. */
static int run_guest(int argc, char **argv, const char *libdir)
{
    char interp[INTERP_SIZE] = {0};
    const char *root = getenv("IEC_SYSROOT");
    if (root && root[0] == '/' && root[1] &&
        snprintf(launcher, sizeof(launcher), "%s/bin/linux", root) >= (int)sizeof(launcher)) {
        launcher[0] = 0;
    }
    if (argc < 2 || !argv[1][0] || argv[1][0] == '-') {
        fprintf(stderr, "usage: linux [--clean-env] [--map-root-owner] [--link-root DIR] [--root DIR] ./program [args...]\n");
        return 2;
    }
    if (libdir && !valid_root(libdir, iec_guest_root)) {
        fprintf(stderr, "linux: invalid guest library root: %s\n", libdir);
        return 1;
    }
    char program[PATH_MAX];
    int fd = iec_fs_realpath(argv[1], program) ?
        open(program, O_RDONLY | O_CLOEXEC | O_NONBLOCK) : -1;
    if (fd < 0) {
        fprintf(stderr, "linux: %s: %s\n", argv[1], strerror(errno));
        return 1;
    }
    if (!valid_guest(fd, interp)) {
        fprintf(stderr, "linux: %s: expected AArch64 static EXEC or musl/glibc executable\n", argv[1]);
        close(fd);
        return 1;
    }
    if (interp[0] && !iec_guest_root[0]) {
        fprintf(stderr, "linux: %s requires --root DIR or IEC_LINUX_ROOT containing %s\n", argv[1], interp);
        close(fd);
        return 1;
    }
    if (interp[0] && (iec_linux_interp_fd = open_loader(iec_guest_root, interp)) < 0) {
        fprintf(stderr, "linux: missing or invalid AArch64 loader: %s%s\n", iec_guest_root, interp);
        close(fd);
        return 1;
    }

    /* QEMU reads environment options before argv. Drop them in the child. */
    char **out = environ;
    for (char **in = environ; *in; ++in) {
        if (strncmp(*in, "QEMU_", 5) && (!interp[0] || strncmp(*in, "LD_", 3))) {
            *out++ = *in;
        }
    }
    *out = NULL;
    iec_guest_foreground();
    return iec_qemu_main(argc, argv, fd, iec_guest_root);
}

/* #IECSOv2 launcher, also used by the guest exec bridge. */
int iec_linux_main(int argc, char **argv)
{
    const char *libdir = getenv("IEC_LINUX_ROOT");
    while (argc >= 3) {
        int skip;
        if (!strcmp(argv[1], "--clean-env")) {
            unsetenv("NODE_OPTIONS");
            unsetenv("NODE_PATH");
            unsetenv("PYTHONHOME");
            unsetenv("PYTHONPATH");
            skip = 1;
        } else if (!strcmp(argv[1], "--map-root-owner")) {
            iec_map_root_owner = 1;
            skip = 1;
        } else if (argc >= 4 && !strcmp(argv[1], "--link-root")) {
            if (!valid_root(argv[2], iec_link_root)) {
                fprintf(stderr, "linux: invalid guest link root: %s\n", argv[2]);
                return 1;
            }
            skip = 2;
        } else if (argc >= 4 && !strcmp(argv[1], "--root")) {
            libdir = argv[2];
            skip = 2;
        } else {
            break;
        }
        argv[skip] = argv[0];
        argv += skip;
        argc -= skip;
    }
    if (argc >= 4 && !strcmp(argv[1], "--argv0")) {
        iec_guest_argv0 = argv[2];
        argv[2] = argv[0];
        argv += 2;
        argc -= 2;
    }
    return run_guest(argc, argv, libdir);
}

/* SpawnQemu supplies [qemu-aarch64, -0, original argv[0], path, ...]
 * or [qemu-aarch64, path]. Never parse launcher flags after the path. */
int qemu_entry(int argc, char **argv)
{
    if (argc >= 4 && !strcmp(argv[1], "-0")) {
        iec_guest_argv0 = argv[2];
        argv[2] = argv[0];
        argv += 2;
        argc -= 2;
    }
    return run_guest(argc, argv, getenv("IEC_LINUX_ROOT"));
}
