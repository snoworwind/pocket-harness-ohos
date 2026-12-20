/* QEMU converts pointers, flags and byte order before calling this adapter.
 * Guest close/dup bypass the preload shim, so never cache a tty by fd number. */
#include "iec_guest.h"
#include "tty_eof.h"
#include "constant.h"
#include "rpc.h"
#include "sock_operation.h"
#include <errno.h>
#include <stddef.h>
#include <string.h>
#include <sys/ioctl.h>
#include <termios.h>

int iec_guest_eof(int fd)
{
    return iec_slave_eof(fd);
}

static int tty_id(int fd, uint8_t *req)
{
    struct stat st;
    uint8_t resp[8];
    uint32_t len;
    if (fstat(fd, &st) || !S_ISSOCK(st.st_mode) ||
        iec_rpc_call_fds(TTY_SOCK_PATH, OP_IDENTIFY, NULL, 0, &fd, 1,
                         resp, sizeof resp, &len) || len != sizeof resp) return 0;
    memcpy(req, resp, 4);
    return 1;
}

static int send_tty(uint32_t op, const uint8_t *req, uint32_t n)
{
    return iec_rpc_call(TTY_SOCK_PATH, op, req, n, NULL, 0, NULL);
}

static int foreground(uint8_t *req, pid_t group)
{
    iec_put32(req + 4, group);
    iec_put32(req + 8, getsid(0));
    return send_tty(OP_TCSETPGRP, req, 12);
}

void iec_guest_foreground(void)
{
    uint8_t req[12];
    if (tty_id(STDIN_FILENO, req)) foreground(req, getpgrp());
}

int iec_guest_ioctl(int fd, unsigned long cmd, void *buf, size_t kernel_size, int *rc)
{
    uint8_t req[8 + sizeof(struct termios)], resp[4];
    switch (cmd) {
    case TIOCGWINSZ: case TIOCSWINSZ:
    case TIOCGPGRP: case TIOCSPGRP:
    case TCGETS: case TCSETS: case TCSETSW: case TCSETSF:
        if (!tty_id(fd, req)) return 0;
        break;
    default:
        return 0;
    }

    switch (cmd) {
    case TIOCGWINSZ:
        *rc = iec_rpc_fixed(TTY_SOCK_PATH, OP_GETWINSZ, req, 4, buf, sizeof(struct winsize));
        break;
    case TIOCSWINSZ:
        memcpy(req + 4, buf, sizeof(struct winsize));
        *rc = send_tty(OP_SETWINSZ, req, 4 + sizeof(struct winsize));
        break;
    case TIOCGPGRP:
        *rc = iec_rpc_fixed(TTY_SOCK_PATH, OP_TCGETPGRP, req, 4, resp, sizeof resp);
        if (!*rc) {
            pid_t group = iec_get32(resp);
            memcpy(buf, &group, sizeof group);
        }
        break;
    case TIOCSPGRP: {
        pid_t group;
        memcpy(&group, buf, sizeof group);
        *rc = foreground(req, group);
        break;
    }
    default: {
        /* Linux x86_64 and arm64 kernel termios are the common prefix of
         * libc termios. Keep libc's extra control characters and speeds. */
        struct termios t;
        if (kernel_size != offsetof(struct termios, c_cc) + 19 || kernel_size > sizeof t) {
            errno = EINVAL;
            *rc = -1;
            break;
        }
        *rc = iec_rpc_fixed(TTY_SOCK_PATH, OP_TCGETATTR, req, 4, &t, sizeof t);
        if (*rc) break;
        if (cmd == TCGETS) {
            memcpy(buf, &t, kernel_size);
        } else {
            memcpy(&t, buf, kernel_size);
            iec_put32(req + 4, cmd == TCSETS ? TCSANOW :
                                 cmd == TCSETSW ? TCSADRAIN : TCSAFLUSH);
            memcpy(req + 8, &t, sizeof t);
            *rc = send_tty(OP_TCSETATTR, req, 8 + sizeof t);
        }
        break;
    }
    }
    return 1;
}
