#define _GNU_SOURCE
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <termios.h>
#include <unistd.h>

#define REQUIRE(expr) do { if (!(expr)) { \
    fprintf(stderr, "%d: %s: %s\n", __LINE__, #expr, strerror(errno)); return 1; \
} } while (0)

static int links(void)
{
    int d = open("tree", O_RDONLY | O_DIRECTORY);
    REQUIRE(d >= 0);
    struct stat st;
    char buf[64] = {0};
    REQUIRE(!fstatat(d, "host", &st, AT_SYMLINK_NOFOLLOW) && S_ISLNK(st.st_mode));
    REQUIRE(readlinkat(d, "host", buf, sizeof buf) == 4 && !strcmp(buf, "data"));
    REQUIRE(!symlinkat("host", d, "guest"));
    REQUIRE(symlinkat("data", d, "guest") < 0 && errno == EEXIST);
    REQUIRE(openat(d, "guest", O_WRONLY | O_CREAT | O_EXCL, 0600) < 0 && errno == EEXIST);
    REQUIRE(openat(d, "guest", O_RDONLY | O_NOFOLLOW) < 0 && errno == ELOOP);
    REQUIRE(!lstat("tree/guest", &st) && S_ISLNK(st.st_mode));
    REQUIRE(!fstatat(d, "guest", &st, 0) && (st.st_mode & 0777) == 0711);
#ifdef __GLIBC__
    struct statx sx;
    REQUIRE(!statx(d, "guest", AT_SYMLINK_NOFOLLOW, STATX_BASIC_STATS, &sx));
    REQUIRE(S_ISLNK(sx.stx_mode) && sx.stx_size == 4 && (sx.stx_mask & STATX_TYPE));
    REQUIRE(!statx(d, "guest", 0, STATX_BASIC_STATS, &sx) && S_ISREG(sx.stx_mode));
#endif
    int fd = openat(d, "guest", O_RDONLY);
    REQUIRE(fd >= 0 && read(fd, buf, sizeof buf) == 2 && !memcmp(buf, "42", 2));
    REQUIRE(!fstat(fd, &st) && (st.st_mode & 0777) == 0711);
    close(fd);
    REQUIRE(!fchmodat(d, "guest", 0640, 0));
    REQUIRE(!fstatat(d, "data", &st, 0) && (st.st_mode & 0777) == 0640);
    REQUIRE(!fchmodat(d, "other", 0600, 0));
    REQUIRE(!fstatat(d, "other", &st, 0) && (st.st_mode & 0777) == 0600);
    REQUIRE(!renameat(d, "guest", d, "moved"));
    REQUIRE(!symlinkat("moved", d, "cycle"));
    REQUIRE(!unlinkat(d, "moved", 0) && !symlinkat("cycle", d, "moved"));
    REQUIRE(openat(d, "cycle", O_RDONLY) < 0 && errno == ELOOP);
    REQUIRE(!unlinkat(d, "cycle", 0) && !unlinkat(d, "moved", 0));
    REQUIRE(symlinkat("../../outside", d, "escape") < 0 && errno == EACCES);
    REQUIRE(symlinkat("/etc/passwd", d, "absolute") < 0 && errno == EACCES);
    REQUIRE(openat(d, "bad", O_RDONLY) < 0 && errno == EACCES);
    REQUIRE(!symlinkat("data", d, "tmp") && !renameat(d, "tmp", d, "guest"));
    REQUIRE(!mkdirat(d, "sub", 0755) && !symlinkat("../data", d, "sub/ref"));
    REQUIRE(!symlinkat("sub", d, "dir") && !fstatat(d, "dir/ref", &st, 0));
    REQUIRE(!unlinkat(d, "dir/ref", 0) && !unlinkat(d, "dir", 0));
    REQUIRE(!unlinkat(d, "sub", AT_REMOVEDIR));
    DIR *dir = fdopendir(d);
    REQUIRE(dir);
    int found = 0;
    for (struct dirent *e; (e = readdir(dir));) {
        REQUIRE(!strstr(e->d_name, ".IEC_"));
        if (!strcmp(e->d_name, "guest") || !strcmp(e->d_name, "host")) {
            REQUIRE(e->d_type == DT_LNK);
            found++;
        }
    }
    REQUIRE(found == 2);
    return closedir(dir);
}

static volatile sig_atomic_t resized, interrupted;
static void signal_received(int sig)
{
    if (sig == SIGWINCH) resized = 1;
    if (sig == SIGINT) interrupted = 1;
}

static int terminal(void)
{
    struct termios saved, t;
    struct winsize w;
    REQUIRE(isatty(0) && !tcgetattr(0, &saved));
    REQUIRE(!ioctl(0, TIOCGWINSZ, &w) && w.ws_row == 24 && w.ws_col == 80);
    REQUIRE(tcgetpgrp(0) == getpgrp());
    t = saved;
    t.c_lflag ^= ECHO;
    REQUIRE(!tcsetattr(0, TCSANOW, &t) && !tcgetattr(0, &t));
    REQUIRE((saved.c_lflag ^ t.c_lflag) & ECHO);
    REQUIRE(!tcsetattr(0, TCSADRAIN, &saved) && !tcgetattr(0, &t));
    REQUIRE(t.c_lflag == saved.c_lflag);
    signal(SIGWINCH, signal_received);
    signal(SIGINT, signal_received);
    puts("ready");
    fflush(stdout);
    for (int i = 0; i < 300 && (!resized || !interrupted); ++i) usleep(10000);
    REQUIRE(resized && interrupted);
    REQUIRE(!ioctl(0, TIOCGWINSZ, &w) && w.ws_row == 31 && w.ws_col == 99);
    int p[2];
    REQUIRE(!pipe(p) && dup2(p[0], 0) == 0 && !isatty(0));
    return 0;
}

int main(int argc, char **argv)
{
    REQUIRE(argc == 2);
    if (!strcmp(argv[1], "links")) return links();
    if (!strcmp(argv[1], "owner")) {
        struct stat st;
        REQUIRE(geteuid() != 0 && getegid() != 0);
        REQUIRE(!chown("owned", 0, 0));
        REQUIRE(!stat("owned", &st) && st.st_uid == geteuid() && st.st_gid == getegid());
        int fd = open("owned", O_RDWR);
        REQUIRE(fd >= 0 && !fchown(fd, 0, 0));
        REQUIRE(fchown(fd, geteuid() + 1, getegid()) < 0 && errno == EPERM);
        return close(fd);
    }
    if (!strcmp(argv[1], "tty")) return terminal();
    if (!strcmp(argv[1], "env")) {
        REQUIRE(getenv("IEC_SYSROOT") && getenv("IEC_JOB") && getenv("PATH"));
        printf("%d%d%d%d\n", !!getenv("NODE_OPTIONS"), !!getenv("NODE_PATH"),
               !!getenv("PYTHONHOME"), !!getenv("PYTHONPATH"));
        return 0;
    }
    if (!strcmp(argv[1], "shell")) {
        REQUIRE(!access("/bin/sh", X_OK));
        execl("/bin/sh", "sh", "env-exec", (char *)0);
    }
    if (!strcmp(argv[1], "env-exec")) {
        REQUIRE(!strcmp(argv[0], "sh") && !access("/usr/bin/env", X_OK));
        execl("/usr/bin/env", "env", "done", (char *)0);
    }
    REQUIRE(!strcmp(argv[1], "done") && !strcmp(argv[0], "env"));
    REQUIRE(!access("./hello", R_OK));
    puts("guest exec OK");
    return 0;
}
