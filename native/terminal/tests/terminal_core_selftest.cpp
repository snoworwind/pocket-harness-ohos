// Host self-test for the libghostty-vt backed terminal core.
// Built and run inside the fresh Docker build environment (no device needed).
#include "terminal_core.h"

#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

namespace {

struct Cell {
    uint32_t chars;
    uint32_t fg;
    uint32_t bg;
    uint8_t attrs;
    uint8_t width;
};

[[noreturn]] void Fail(const char* what, int line) {
    std::fprintf(stderr, "terminal_core_selftest: FAIL line %d: %s\n", line, what);
    std::exit(1);
}

#define CHECK(cond)                                    \
    do {                                               \
        if (!(cond)) Fail(#cond, __LINE__);            \
    } while (0)

Cell At(const std::vector<unsigned char>& buf, int cols, int row, int col) {
    const unsigned char* p =
        buf.data() + (static_cast<size_t>(row) * static_cast<size_t>(cols) + col) * 16;
    Cell c{};
    std::memcpy(&c.chars, p + 0, 4);
    std::memcpy(&c.fg, p + 4, 4);
    std::memcpy(&c.bg, p + 8, 4);
    c.attrs = p[12];
    c.width = p[13];
    return c;
}

void Write(DshTerminalCore* t, const char* s) {
    dsh_terminal_core_input(t, reinterpret_cast<const unsigned char*>(s), std::strlen(s));
}

int CopyScreen(DshTerminalCore* t, std::vector<unsigned char>& buf, int cols, int rows) {
    buf.assign(static_cast<size_t>(cols) * rows * 16, 0);
    return dsh_terminal_core_copy_screen(t, buf.data(), buf.size());
}

void TestWrapBoundaries() {
    DshTerminalCore* t = dsh_terminal_core_create(5, 3);
    CHECK(t != nullptr);
    Write(t, "1234567890\r\nx");
    std::vector<unsigned char> buf;
    CHECK(CopyScreen(t, buf, 5, 3) == 15);
    CHECK(buf[14] == 1);
    CHECK(buf[5 * 16 + 14] == 0);
    Write(t, "\r\ny");
    CHECK(dsh_terminal_core_copy_scrollback(t, 0, buf.data(), buf.size()) == 5);
    CHECK(buf[14] == 1);
    dsh_terminal_core_destroy(t);
}

void TestPlainScreenAndCursor() {
    const int cols = 10, rows = 4;
    DshTerminalCore* t = dsh_terminal_core_create(cols, rows);
    CHECK(t != nullptr);
    Write(t, "hello\r\n");
    std::vector<unsigned char> buf;
    CHECK(CopyScreen(t, buf, cols, rows) == cols * rows);
    static const char kHello[] = "hello";
    for (int i = 0; i < 5; ++i) {
        Cell c = At(buf, cols, 0, i);
        CHECK(c.chars == static_cast<uint32_t>(kHello[i]));
        CHECK(c.fg == 0xFFFFFFFFu);
        CHECK(c.bg == 0xFFFFFFFFu);
        CHECK(c.attrs == 0);
        CHECK(c.width == 1);
    }
    CHECK(At(buf, cols, 0, 5).chars == 0);
    CHECK(At(buf, cols, 0, 5).fg == 0xFFFFFFFFu);
    CHECK(At(buf, cols, 0, 5).width == 1);

    uint32_t cursor = dsh_terminal_core_cursor(t);
    CHECK((cursor & 1u) != 0);          // visible
    CHECK(((cursor >> 1) & 0x7FFFu) == 0);  // col
    CHECK(((cursor >> 16) & 0xFFFFu) == 1); // row
    dsh_terminal_core_destroy(t);
}

void TestAttributesAndColors() {
    const int cols = 10, rows = 4;
    DshTerminalCore* t = dsh_terminal_core_create(cols, rows);
    CHECK(t != nullptr);
    Write(t, "\x1b[2;1H\x1b[0m"
             "\x1b[1;3;4;7;9;38;2;10;20;30;48;2;40;50;60mX"
             "\x1b[0mY");
    std::vector<unsigned char> buf;
    CHECK(CopyScreen(t, buf, cols, rows) == cols * rows);
    Cell x = At(buf, cols, 1, 0);
    CHECK(x.chars == 'X');
    CHECK(x.fg == 0x0A141Eu);
    CHECK(x.bg == 0x28323Cu);
    CHECK((x.attrs & 1u) != 0);   // bold
    CHECK((x.attrs & 2u) != 0);   // underline
    CHECK((x.attrs & 4u) != 0);   // italic
    CHECK((x.attrs & 8u) != 0);   // reverse
    CHECK((x.attrs & 16u) == 0);  // blink not set
    CHECK((x.attrs & 32u) != 0);  // strikethrough
    CHECK(x.width == 1);

    Cell y = At(buf, cols, 1, 1);
    CHECK(y.chars == 'Y');
    CHECK(y.fg == 0xFFFFFFFFu);
    CHECK(y.bg == 0xFFFFFFFFu);
    CHECK(y.attrs == 0);
    dsh_terminal_core_destroy(t);
}

void TestWideCharacters() {
    const int cols = 8, rows = 3;
    DshTerminalCore* t = dsh_terminal_core_create(cols, rows);
    CHECK(t != nullptr);
    Write(t, "A\xe6\xb1\x89" "B");  // A + U+6C49 (CJK) + B
    std::vector<unsigned char> buf;
    CHECK(CopyScreen(t, buf, cols, rows) == cols * rows);
    Cell a = At(buf, cols, 0, 0);
    CHECK(a.chars == 'A' && a.width == 1);
    Cell han = At(buf, cols, 0, 1);
    CHECK(han.chars == 0x6C49u);
    CHECK(han.width == 2);
    Cell tail = At(buf, cols, 0, 2);
    CHECK(tail.chars == 0);
    CHECK(tail.width == 1);
    Cell b = At(buf, cols, 0, 3);
    CHECK(b.chars == 'B' && b.width == 1);
    uint32_t cursor = dsh_terminal_core_cursor(t);
    CHECK(((cursor >> 1) & 0x7FFFu) == 4);
    dsh_terminal_core_destroy(t);
}

void TestScrollback() {
    const int cols = 20, rows = 3;
    DshTerminalCore* t = dsh_terminal_core_create(cols, rows);
    CHECK(t != nullptr);
    char line[32];
    for (int i = 0; i < 10; ++i) {
        std::snprintf(line, sizeof(line), "L%02d\r\n", i);
        Write(t, line);
    }
    // 10 newlines on a 3-row terminal: 8 lines scrolled into history.
    CHECK(dsh_terminal_core_scrollback_count(t) == 8);

    std::vector<unsigned char> sb(static_cast<size_t>(cols) * 16, 0);
    CHECK(dsh_terminal_core_copy_scrollback(t, 0, sb.data(), sb.size()) == cols);
    CHECK(At(sb, cols, 0, 0).chars == 'L');
    CHECK(At(sb, cols, 0, 1).chars == '0');
    CHECK(At(sb, cols, 0, 2).chars == '0');
    CHECK(At(sb, cols, 0, 3).chars == 0);

    CHECK(dsh_terminal_core_copy_scrollback(t, 7, sb.data(), sb.size()) == cols);
    CHECK(At(sb, cols, 0, 0).chars == 'L');
    CHECK(At(sb, cols, 0, 1).chars == '0');
    CHECK(At(sb, cols, 0, 2).chars == '7');

    CHECK(dsh_terminal_core_copy_scrollback(t, -1, sb.data(), sb.size()) == -1);
    CHECK(dsh_terminal_core_copy_scrollback(t, 8, sb.data(), sb.size()) == -1);
    CHECK(dsh_terminal_core_copy_scrollback(t, 0, sb.data(), sb.size() - 1) == -1);

    std::vector<unsigned char> screen;
    CHECK(CopyScreen(t, screen, cols, rows) == cols * rows);
    CHECK(At(screen, cols, 0, 0).chars == 'L');
    CHECK(At(screen, cols, 0, 1).chars == '0');
    CHECK(At(screen, cols, 0, 2).chars == '8');
    CHECK(At(screen, cols, 1, 2).chars == '9');

    // Resize should reflow and keep the terminal usable.
    dsh_terminal_core_resize(t, 40, 6);
    Write(t, "\r\nresized");
    std::vector<unsigned char> resized;
    CHECK(CopyScreen(t, resized, 40, 6) == 40 * 6);
    bool found = false;
    for (int row = 0; row < 6 && !found; ++row) {
        std::string text;
        for (int col = 0; col < 40; ++col) {
            uint32_t ch = At(resized, 40, row, col).chars;
            text.push_back(ch > 0 && ch < 128 ? static_cast<char>(ch) : ' ');
        }
        found = text.find("resized") != std::string::npos;
    }
    CHECK(found);
    dsh_terminal_core_destroy(t);
}

void TestReplies() {
    const int cols = 20, rows = 3;
    DshTerminalCore* t = dsh_terminal_core_create(cols, rows);
    CHECK(t != nullptr);
    CHECK(dsh_terminal_core_take_output(t).empty());
    Write(t, "\x1b[6n");  // DSR: cursor position report
    std::string reply = dsh_terminal_core_take_output(t);
    CHECK(!reply.empty());
    CHECK(reply.find("\x1b[") == 0);
    CHECK(reply.back() == 'R');
    CHECK(dsh_terminal_core_take_output(t).empty());

    Write(t, "\x1b[c");  // DA1
    reply = dsh_terminal_core_take_output(t);
    CHECK(!reply.empty());
    CHECK(reply.find("\x1b[?") == 0);
    dsh_terminal_core_destroy(t);
}

void TestAltScreen() {
    const int cols = 10, rows = 3;
    DshTerminalCore* t = dsh_terminal_core_create(cols, rows);
    CHECK(t != nullptr);
    Write(t, "main\r\n");
    Write(t, "\x1b[?1049h\x1b[2J\x1b[Halt");
    std::vector<unsigned char> buf;
    CHECK(CopyScreen(t, buf, cols, rows) == cols * rows);
    CHECK(At(buf, cols, 0, 0).chars == 'a');
    CHECK(At(buf, cols, 0, 1).chars == 'l');
    CHECK(At(buf, cols, 0, 2).chars == 't');
    Write(t, "\x1b[?1049l");
    CHECK(CopyScreen(t, buf, cols, rows) == cols * rows);
    CHECK(At(buf, cols, 0, 0).chars == 'm');
    dsh_terminal_core_destroy(t);
}

void TestInvalidState() {
    CHECK(dsh_terminal_core_create(0, 24) == nullptr);
    CHECK(dsh_terminal_core_create(80, 0) == nullptr);
    CHECK(dsh_terminal_core_create(2000, 24) == nullptr);
    dsh_terminal_core_destroy(nullptr);
    CHECK(dsh_terminal_core_scrollback_count(nullptr) == 0);
    CHECK(dsh_terminal_core_cursor(nullptr) == 0);
    CHECK(dsh_terminal_core_take_output(nullptr).empty());
    std::vector<unsigned char> tiny(8, 0);
    DshTerminalCore* t = dsh_terminal_core_create(80, 24);
    CHECK(t != nullptr);
    CHECK(dsh_terminal_core_copy_screen(t, tiny.data(), tiny.size()) == -1);
    CHECK(dsh_terminal_core_copy_scrollback(t, 0, tiny.data(), tiny.size()) == -1);
    dsh_terminal_core_destroy(t);
}

}  // namespace

int main() {
    TestWrapBoundaries();
    TestPlainScreenAndCursor();
    TestAttributesAndColors();
    TestWideCharacters();
    TestScrollback();
    TestReplies();
    TestAltScreen();
    TestInvalidState();
    std::printf("terminal_core_selftest: all tests passed\n");
    return 0;
}
