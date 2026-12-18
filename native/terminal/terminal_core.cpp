// terminal_core.cpp — libghostty-vt terminal state adapter.
#include "terminal_core.h"

#include <ghostty/vt.h>

#include <algorithm>
#include <cstring>
#include <new>
#include <utility>

namespace {

constexpr int kScrollbackMaxLines = 2000;
constexpr uint32_t kCellWidthPx = 8;
constexpr uint32_t kCellHeightPx = 16;
constexpr size_t kOutputLimit = 1u << 20;
constexpr uint32_t kDefaultColor = 0xFFFFFFFFu;

inline void PutU32(unsigned char* p, uint32_t v) {
    std::memcpy(p, &v, sizeof(v));
}

inline uint32_t PackRgb(const GhosttyColorRgb& color) {
    return (static_cast<uint32_t>(color.r) << 16) |
           (static_cast<uint32_t>(color.g) << 8) |
           static_cast<uint32_t>(color.b);
}

inline uint8_t AttrBits(GhosttyStyleFlags flags) {
    uint8_t attrs = 0;
    if ((flags & GHOSTTY_STYLE_FLAG_BOLD) != 0) attrs |= 1u;
    if ((flags & GHOSTTY_STYLE_UNDERLINE_MASK) != 0) attrs |= 2u;
    if ((flags & GHOSTTY_STYLE_FLAG_ITALIC) != 0) attrs |= 4u;
    if ((flags & GHOSTTY_STYLE_FLAG_INVERSE) != 0) attrs |= 8u;
    if ((flags & GHOSTTY_STYLE_FLAG_BLINK) != 0) attrs |= 16u;
    if ((flags & GHOSTTY_STYLE_FLAG_STRIKETHROUGH) != 0) attrs |= 32u;
    return attrs;
}

inline void WriteCell(unsigned char* out, uint32_t chars, uint32_t fg, uint32_t bg,
                      uint8_t attrs, uint8_t width) {
    PutU32(out + 0, chars);
    PutU32(out + 4, fg);
    PutU32(out + 8, bg);
    out[12] = attrs;
    out[13] = width > 0 ? width : 1;
    out[14] = 0;
    out[15] = 0;
}

inline void WriteEmptyCell(unsigned char* out) {
    WriteCell(out, 0, kDefaultColor, kDefaultColor, 0, 1);
}

// Byte 14 of the first cell describes the boundary after this physical row.
inline void WriteWrap(unsigned char* first, GhosttyRow row) {
    bool wrap = false;
    if (ghostty_row_get(row, GHOSTTY_ROW_DATA_WRAP, &wrap) == GHOSTTY_SUCCESS) {
        first[14] = wrap ? 1 : 0;
    }
}

inline uint32_t ResolveStyleColor(const GhosttyStyleColor& color,
                                  const GhosttyColorRgb* palette) {
    switch (color.tag) {
        case GHOSTTY_STYLE_COLOR_RGB:
            return PackRgb(color.value.rgb);
        case GHOSTTY_STYLE_COLOR_PALETTE:
            return palette != nullptr ? PackRgb(palette[color.value.palette]) : kDefaultColor;
        case GHOSTTY_STYLE_COLOR_NONE:
        default:
            return kDefaultColor;
    }
}

template <typename Fn>
const void* FunctionPtr(const Fn& fn) {
    const void* out = nullptr;
    static_assert(sizeof(fn) == sizeof(out), "unexpected function pointer size");
    std::memcpy(&out, &fn, sizeof(out));
    return out;
}

}  // namespace

struct DshTerminalCore {
    GhosttyTerminal terminal = nullptr;
    GhosttyRenderState render = nullptr;
    GhosttyRenderStateRowIterator render_rows = nullptr;
    GhosttyRenderStateRowCells render_cells = nullptr;
    int cols = 0;
    int row_count = 0;
    std::string output;
};

namespace {

void OnWritePty(GhosttyTerminal terminal, void* userdata, const uint8_t* data, size_t len) {
    (void)terminal;
    auto* core = static_cast<DshTerminalCore*>(userdata);
    if (core == nullptr || data == nullptr || len == 0) return;
    if (core->output.size() >= kOutputLimit) return;
    const size_t room = kOutputLimit - core->output.size();
    core->output.append(reinterpret_cast<const char*>(data), std::min(len, room));
}

void DestroyCore(DshTerminalCore* core) {
    if (core == nullptr) return;
    if (core->render_cells != nullptr) ghostty_render_state_row_cells_free(core->render_cells);
    if (core->render_rows != nullptr) ghostty_render_state_row_iterator_free(core->render_rows);
    if (core->render != nullptr) ghostty_render_state_free(core->render);
    if (core->terminal != nullptr) ghostty_terminal_free(core->terminal);
    delete core;
}

inline uint8_t CellWidth(GhosttyCellWide wide) {
    return wide == GHOSTTY_CELL_WIDE_WIDE ? 2 : 1;
}

}  // namespace

DshTerminalCore* dsh_terminal_core_create(int cols, int rows) {
    if (cols < 2 || cols > 1024 || rows < 1 || rows > 1024) return nullptr;
    auto* core = new (std::nothrow) DshTerminalCore();
    if (core == nullptr) return nullptr;
    core->cols = cols;
    core->row_count = rows;

    if (ghostty_terminal_new(nullptr, &core->terminal,
                             static_cast<uint16_t>(cols), static_cast<uint16_t>(rows)) !=
        GHOSTTY_SUCCESS) {
        DestroyCore(core);
        return nullptr;
    }
    if (ghostty_terminal_set(core->terminal, GHOSTTY_TERMINAL_OPT_USERDATA, core) != GHOSTTY_SUCCESS ||
        ghostty_terminal_set(core->terminal, GHOSTTY_TERMINAL_OPT_WRITE_PTY,
                             FunctionPtr(static_cast<GhosttyTerminalWritePtyFn>(OnWritePty))) !=
            GHOSTTY_SUCCESS) {
        DestroyCore(core);
        return nullptr;
    }

    // libghostty-vt defaults to a tiny byte limit (10 KB). Keep the same
    // 2000-line ring capacity the old libvterm wrapper exposed, without a
    // second byte cap cutting it short.
    size_t max_lines = kScrollbackMaxLines;
    size_t max_bytes = SIZE_MAX;
    ghostty_terminal_set(core->terminal, GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_LINES, &max_lines);
    ghostty_terminal_set(core->terminal, GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_BYTES, &max_bytes);

    if (ghostty_render_state_new(nullptr, &core->render) != GHOSTTY_SUCCESS ||
        ghostty_render_state_row_iterator_new(nullptr, &core->render_rows) != GHOSTTY_SUCCESS ||
        ghostty_render_state_row_cells_new(nullptr, &core->render_cells) != GHOSTTY_SUCCESS) {
        DestroyCore(core);
        return nullptr;
    }
    if (ghostty_render_state_update(core->render, core->terminal) != GHOSTTY_SUCCESS) {
        DestroyCore(core);
        return nullptr;
    }
    return core;
}

void dsh_terminal_core_destroy(DshTerminalCore* core) {
    DestroyCore(core);
}

void dsh_terminal_core_input(DshTerminalCore* core, const unsigned char* data, size_t len) {
    if (core == nullptr || core->terminal == nullptr || data == nullptr || len == 0) return;
    ghostty_terminal_vt_write(core->terminal, data, len);
}

void dsh_terminal_core_resize(DshTerminalCore* core, int cols, int rows) {
    if (core == nullptr || core->terminal == nullptr) return;
    if (cols < 2 || cols > 1024 || rows < 1 || rows > 1024) return;
    if (ghostty_terminal_resize(core->terminal, static_cast<uint16_t>(cols),
                                static_cast<uint16_t>(rows), kCellWidthPx,
                                kCellHeightPx) != GHOSTTY_SUCCESS) {
        return;
    }
    core->cols = cols;
    core->row_count = rows;
    ghostty_render_state_update(core->render, core->terminal);
}

int dsh_terminal_core_copy_screen(DshTerminalCore* core, unsigned char* out, size_t out_len) {
    if (core == nullptr || out == nullptr) return -1;
    const size_t count = static_cast<size_t>(core->cols) * static_cast<size_t>(core->row_count);
    if (count > SIZE_MAX / DSH_TERMINAL_CELL_BYTES ||
        out_len < count * DSH_TERMINAL_CELL_BYTES) {
        return -1;
    }
    for (size_t i = 0; i < count; ++i) {
        WriteEmptyCell(out + i * DSH_TERMINAL_CELL_BYTES);
    }
    if (ghostty_render_state_update(core->render, core->terminal) != GHOSTTY_SUCCESS) return -1;
    if (ghostty_render_state_get(core->render, GHOSTTY_RENDER_STATE_DATA_ROW_ITERATOR,
                                 &core->render_rows) != GHOSTTY_SUCCESS) {
        return -1;
    }
    while (ghostty_render_state_row_iterator_next(core->render_rows)) {
        int32_t viewport_y = 0;
        if (ghostty_render_state_row_get(core->render_rows,
                                         GHOSTTY_RENDER_STATE_ROW_DATA_VIEWPORT_Y,
                                         &viewport_y) != GHOSTTY_SUCCESS ||
            viewport_y < 0 || viewport_y >= core->row_count) {
            continue;
        }
        if (ghostty_render_state_row_get(core->render_rows, GHOSTTY_RENDER_STATE_ROW_DATA_CELLS,
                                         &core->render_cells) != GHOSTTY_SUCCESS) {
            continue;
        }
        int x = 0;
        while (ghostty_render_state_row_cells_next(core->render_cells)) {
            const int col = x++;
            if (col >= core->cols) continue;
            unsigned char* dst =
                out + (static_cast<size_t>(viewport_y) * static_cast<size_t>(core->cols) +
                       static_cast<size_t>(col)) * DSH_TERMINAL_CELL_BYTES;
            GhosttyCell raw{};
            if (ghostty_render_state_row_cells_get(core->render_cells,
                                                   GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_RAW,
                                                   &raw) != GHOSTTY_SUCCESS) {
                continue;
            }
            uint32_t codepoint = 0;
            bool has_text = false;
            GhosttyCellWide wide = GHOSTTY_CELL_WIDE_NARROW;
            ghostty_cell_get(raw, GHOSTTY_CELL_DATA_CODEPOINT, &codepoint);
            ghostty_cell_get(raw, GHOSTTY_CELL_DATA_HAS_TEXT, &has_text);
            ghostty_cell_get(raw, GHOSTTY_CELL_DATA_WIDE, &wide);

            GhosttyStyle style{};
            if (ghostty_render_state_row_cells_get(core->render_cells,
                                                   GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_STYLE,
                                                   &style) != GHOSTTY_SUCCESS) {
                std::memset(&style, 0, sizeof(style));
            }
            uint32_t fg = kDefaultColor;
            uint32_t bg = kDefaultColor;
            GhosttyColorRgb color{};
            if (ghostty_render_state_row_cells_get(core->render_cells,
                                                   GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_FG_COLOR,
                                                   &color) == GHOSTTY_SUCCESS) {
                fg = PackRgb(color);
            }
            if (ghostty_render_state_row_cells_get(core->render_cells,
                                                   GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_BG_COLOR,
                                                   &color) == GHOSTTY_SUCCESS) {
                bg = PackRgb(color);
            }
            WriteCell(dst, has_text ? codepoint : 0u, fg, bg, AttrBits(style.flags),
                      CellWidth(wide));
        }
        GhosttyRow row{};
        if (ghostty_render_state_row_get(core->render_rows, GHOSTTY_RENDER_STATE_ROW_DATA_RAW,
                                         &row) == GHOSTTY_SUCCESS) {
            WriteWrap(out + static_cast<size_t>(viewport_y) * core->cols * DSH_TERMINAL_CELL_BYTES, row);
        }
    }
    return static_cast<int>(count);
}

int dsh_terminal_core_scrollback_count(DshTerminalCore* core) {
    if (core == nullptr || core->terminal == nullptr) return 0;
    size_t count = 0;
    if (ghostty_terminal_get(core->terminal, GHOSTTY_TERMINAL_DATA_SCROLLBACK_ROWS, &count) !=
        GHOSTTY_SUCCESS) {
        return 0;
    }
    if (count > 0x7FFFFFFFu) count = 0x7FFFFFFFu;
    return static_cast<int>(count);
}

int dsh_terminal_core_copy_scrollback(DshTerminalCore* core, int index,
                                      unsigned char* out, size_t out_len) {
    if (core == nullptr || core->terminal == nullptr || out == nullptr || index < 0) return -1;
    if (static_cast<size_t>(core->cols) > SIZE_MAX / DSH_TERMINAL_CELL_BYTES ||
        out_len < static_cast<size_t>(core->cols) * DSH_TERMINAL_CELL_BYTES) {
        return -1;
    }
    if (index >= dsh_terminal_core_scrollback_count(core)) return -1;

    GhosttyColorRgb palette[256];
    std::memset(palette, 0, sizeof(palette));
    ghostty_terminal_get(core->terminal, GHOSTTY_TERMINAL_DATA_COLOR_PALETTE, palette);

    for (int col = 0; col < core->cols; ++col) {
        unsigned char* dst = out + static_cast<size_t>(col) * DSH_TERMINAL_CELL_BYTES;
        WriteEmptyCell(dst);
        GhosttyPoint point{};
        point.tag = GHOSTTY_POINT_TAG_HISTORY;
        point.value.coordinate.x = static_cast<uint32_t>(col);
        point.value.coordinate.y = static_cast<uint32_t>(index);
        GhosttyGridRef ref{};
        if (ghostty_terminal_grid_ref(core->terminal, point, &ref) != GHOSTTY_SUCCESS) continue;
        GhosttyCell raw{};
        if (ghostty_grid_ref_cell(&ref, &raw) != GHOSTTY_SUCCESS) continue;
        uint32_t codepoint = 0;
        bool has_text = false;
        GhosttyCellWide wide = GHOSTTY_CELL_WIDE_NARROW;
        ghostty_cell_get(raw, GHOSTTY_CELL_DATA_CODEPOINT, &codepoint);
        ghostty_cell_get(raw, GHOSTTY_CELL_DATA_HAS_TEXT, &has_text);
        ghostty_cell_get(raw, GHOSTTY_CELL_DATA_WIDE, &wide);

        GhosttyStyle style{};
        if (ghostty_grid_ref_style(&ref, &style) != GHOSTTY_SUCCESS) {
            std::memset(&style, 0, sizeof(style));
        }
        const uint32_t fg = ResolveStyleColor(style.fg_color, palette);
        const uint32_t bg = ResolveStyleColor(style.bg_color, palette);
        WriteCell(dst, has_text ? codepoint : 0u, fg, bg, AttrBits(style.flags), CellWidth(wide));
        if (col == 0) {
            GhosttyRow row{};
            if (ghostty_grid_ref_row(&ref, &row) == GHOSTTY_SUCCESS) WriteWrap(dst, row);
        }
    }
    return core->cols;
}

uint32_t dsh_terminal_core_cursor(DshTerminalCore* core) {
    if (core == nullptr || core->terminal == nullptr) return 0;
    uint16_t x = 0;
    uint16_t y = 0;
    bool visible = false;
    if (ghostty_terminal_get(core->terminal, GHOSTTY_TERMINAL_DATA_CURSOR_X, &x) != GHOSTTY_SUCCESS ||
        ghostty_terminal_get(core->terminal, GHOSTTY_TERMINAL_DATA_CURSOR_Y, &y) != GHOSTTY_SUCCESS ||
        ghostty_terminal_get(core->terminal, GHOSTTY_TERMINAL_DATA_CURSOR_VISIBLE, &visible) !=
            GHOSTTY_SUCCESS) {
        return 0;
    }
    return (visible ? 1u : 0u) | ((static_cast<uint32_t>(x) & 0x7FFFu) << 1) |
           ((static_cast<uint32_t>(y) & 0xFFFFu) << 16);
}

std::string dsh_terminal_core_take_output(DshTerminalCore* core) {
    std::string out;
    if (core == nullptr) return out;
    out.swap(core->output);
    return out;
}
