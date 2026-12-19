/* Host-only IEC launcher. Restrict one harmless query in this child so the
 * library constructor and a real guest both encounter SECCOMP_RET_TRAP. */
#include <dlfcn.h>
#include <errno.h>
#include <linux/filter.h>
#include <linux/seccomp.h>
#include <stddef.h>
#include <stdio.h>
#include <sys/prctl.h>
#include <sys/syscall.h>
#include <unistd.h>

__attribute__((constructor)) static void check_constructor(void)
{
    struct sock_filter code[] = {
        BPF_STMT(BPF_LD | BPF_W | BPF_ABS, offsetof(struct seccomp_data, nr)),
        BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, SYS_getpgid, 0, 1),
        BPF_STMT(BPF_RET | BPF_K, SECCOMP_RET_TRAP),
        BPF_STMT(BPF_RET | BPF_K, SECCOMP_RET_ALLOW),
    };
    struct sock_fprog filter = { sizeof(code) / sizeof(code[0]), code };
    if (prctl(PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0) ||
        prctl(PR_SET_SECCOMP, SECCOMP_MODE_FILTER, &filter)) {
        perror("install test filter");
        _exit(90);
    }
    errno = 0;
    if (syscall(SYS_getpgid, 0) != -1 || errno != ENOSYS) _exit(91);
}

int probe_main(int argc, char **argv)
{
    void *lib = dlopen("./libqemu-aarch64.so", RTLD_NOW | RTLD_GLOBAL);
    int (*entry)(int, char **) = lib ? dlsym(lib, "qemu_entry") : NULL;
    if (!entry) return 92;
    char *args[] = {"qemu-aarch64", "./musl-sigsys", NULL};
    return entry(2, args);
}
