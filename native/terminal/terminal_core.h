// terminal_core.h — libghostty-vt backed terminal core for the sidebar terminal.
//
// The NAPI wrapper and the host self-test both drive this API. Cells use the
// same fixed 16-byte layout the ArkTS Canvas renderer already consumes:
//   chars u32 (little endian) / fg u32 / bg u32 / attrs u8 / width u8 / pad u16
// Colors are 0xRRGGBB, 0xFFFFFFFF means "terminal default (theme decides)".
#pragma once

#include <cstddef>
#include <cstdint>
#include <string>

#define DSH_TERMINAL_CELL_BYTES 16

struct DshTerminalCore;

DshTerminalCore* dsh_terminal_core_create(int cols, int rows);
void dsh_terminal_core_destroy(DshTerminalCore* core);

void dsh_terminal_core_input(DshTerminalCore* core, const unsigned char* data, size_t len);
void dsh_terminal_core_resize(DshTerminalCore* core, int cols, int rows);

// Fills out with rows*cols cells. Returns the cell count, or -1 on bad state.
int dsh_terminal_core_copy_screen(DshTerminalCore* core, unsigned char* out, size_t out_len);
int dsh_terminal_core_scrollback_count(DshTerminalCore* core);
int dsh_terminal_core_copy_scrollback(DshTerminalCore* core, int index,
                                     unsigned char* out, size_t out_len);
uint32_t dsh_terminal_core_cursor(DshTerminalCore* core);

// Drains bytes the terminal wants written back to the PTY (DSR/DA replies).
std::string dsh_terminal_core_take_output(DshTerminalCore* core);
