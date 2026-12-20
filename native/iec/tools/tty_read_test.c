// Link the two OHOS read entry points just like the shipped command libraries.
#include <assert.h>
#include <pty.h>
#include <stdio.h>
#include <sys/socket.h>
#include <unistd.h>

extern ssize_t __read_chk(int, void *, size_t, size_t);

int main(void) {
    int master, slave, pair[2];
    char data[32];
    alarm(5);
    assert(openpty(&master, &slave, NULL, NULL, NULL) == 0);
    for (int i = 0; i < 6; ++i) {
        assert(write(master, "\004", 1) == 1);
        ssize_t n = i % 2 ? __read_chk(slave, data, 1, sizeof data)
                          : read(slave, data, sizeof data);
        assert(n == 0);
        assert(write(master, "x\004", 2) == 2);
        assert(read(slave, data, sizeof data) == 1 && data[0] == 'x');
    }
    struct termios t;
    assert(tcgetattr(slave, &t) == 0);
    cfmakeraw(&t);
    assert(tcsetattr(slave, TCSANOW, &t) == 0);
    assert(write(master, "\004", 1) == 1);
    assert(__read_chk(slave, data, 1, sizeof data) == 1 && data[0] == 4);
    assert(socketpair(AF_UNIX, SOCK_STREAM, 0, pair) == 0);
    assert(write(pair[0], "\004", 1) == 1);
    assert(read(pair[1], data, sizeof data) == 1 && data[0] == 4);
    puts("PTY linked read + __read_chk: EOF, partial line, raw and socket OK");
}
