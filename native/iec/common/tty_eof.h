#pragma once
#include "constant.h"
#include "rpc.h"
#include "sock_operation.h"
#include <errno.h>
#include <sys/stat.h>
#include <termios.h>

// Called only for a single ^D. Identify the current fd, not a cached number:
// guest dup/close and fd reuse must not turn binary data into EOF.
static inline int iec_slave_eof(int fd) {
    struct stat st;
    struct termios t;
    uint8_t id[8];
    uint32_t len = 0;
    int saved = errno;
    int eof = !fstat(fd, &st) && S_ISSOCK(st.st_mode) &&
        !iec_rpc_call_fds(TTY_SOCK_PATH, OP_IDENTIFY, NULL, 0, &fd, 1,
                          id, sizeof id, &len) && len == sizeof id &&
        !iec_get32(id + 4) &&
        !iec_rpc_fixed(TTY_SOCK_PATH, OP_TCGETATTR, id, 4, &t, sizeof t) &&
        (t.c_lflag & ICANON) && t.c_cc[VEOF] == 4;
    errno = saved;
    return eof;
}
