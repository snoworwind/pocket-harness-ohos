/* Link the host-side IEC shim into this driver only. The exec'd QEMU
 * process has no preload and must discover the inherited socket itself. */
#include <pty.h>
#include <signal.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

int main(int argc, char **argv)
{
    int master, status;
    struct stat st;
    struct winsize w = {24, 80};
    char line[256] = {0};
    if (argc != 3) return 2;
    alarm(10);
    pid_t pid = forkpty(&master, NULL, NULL, &w);
    if (pid < 0) { perror("forkpty"); return 1; }
    if (!pid) {
        execl("./load", "load", "--root", argv[1], argv[2], "tty", (char *)0);
        _exit(127);
    }
    if (fstat(master, &st) || !S_ISSOCK(st.st_mode)) return 3;
    int used = 0;
    while (used < sizeof line - 1) {
        int n = read(master, line + used, sizeof line - 1 - used);
        if (n <= 0) break;
        used += n;
        if (strstr(line, "ready")) break;
        if (strstr(line, "again")) {
            if (write(master, "ok\n", 3) != 3) return 7;
            used = 0;
            memset(line, 0, sizeof line);
        } else if (strstr(line, "eof")) {
            if (write(master, "\004", 1) != 1) return 8;
            used = 0;
            memset(line, 0, sizeof line);
        }
    }
    if (!strstr(line, "ready")) { fprintf(stderr, "%s", line); return 4; }
    w.ws_row = 31;
    w.ws_col = 99;
    if (ioctl(master, TIOCSWINSZ, &w) || write(master, "\003", 1) != 1) return 5;
    if (waitpid(pid, &status, 0) != pid || !WIFEXITED(status) || WEXITSTATUS(status)) {
        int n = read(master, line, sizeof line);
        if (n > 0) fwrite(line, 1, n, stderr);
        return 6;
    }
    puts("IEC soft PTY: termios, resize, SIGWINCH, Ctrl+C and fd reuse passed");
    return 0;
}
