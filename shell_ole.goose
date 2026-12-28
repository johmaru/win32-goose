// Win32 Shell/OLE/Automation: COM initialization, OLE IDropTarget drag &
// drop, shell file associations, command-line parsing, UI Automation
// availability/root name, and IME open-status helpers.
namespace win32;

import constants;
import types;
import raw;

// --- Domain constants -------------------------------------------------------

let DROPEFFECT_NONE: u32 = 0;
let DROPEFFECT_COPY: u32 = 1;
let DROPEFFECT_MOVE: u32 = 2;
let DROPEFFECT_LINK: u32 = 4;

let ASSOCSTR_COMMAND: u32 = 1;

// --- COM initialization (ole32) ---------------------------------------------

extern fn co_initialize() -> bool = "w32_co_initialize";
extern fn co_uninitialize() = "w32_co_uninitialize";

// --- OLE IDropTarget drag & drop (ole32) ------------------------------------

extern fn shim_register_drop_target(hwnd: u64) -> bool = "w32_register_drop_target";
extern fn shim_revoke_drop_target(hwnd: u64) -> bool = "w32_revoke_drop_target";
extern fn shim_poll_drop_file(out_x: i32&, out_y: i32&, out_path: u8[>..]&) -> bool = "w32_poll_drop_file";

fn register_drop_target(w: Hwnd) -> bool {
    return w.is_valid() && shim_register_drop_target(w.raw);
}

fn revoke_drop_target(w: Hwnd) -> bool {
    return w.is_valid() && shim_revoke_drop_target(w.raw);
}

// Returns (ok, path, x, y). The path is the first dropped file (CF_HDROP);
// x/y are the drop point (POINTL from IDropTarget::Drop).
fn poll_drop_file() -> bool, u8[>..], i32, i32 {
    var x: i32 = 0;
    var y: i32 = 0;
    var path: u8[>..] = [];
    let ok = shim_poll_drop_file(x, y, path);
    return ok, path, x, y;
}

// --- Shell associations & admin check (shlwapi, lazy) -----------------------

extern fn shim_assoc_query_open_command(ext: const u8[:], out: u8[>..]&) -> bool = "w32_assoc_query_open_command";
extern fn is_user_admin() -> bool = "w32_is_user_admin";

// Returns (open_command, ok) for an extension such as ".txt".
fn assoc_open_command(ext: const u8[:]) -> u8[>..], bool {
    var out: u8[>..] = [];
    let ok = shim_assoc_query_open_command(ext, out);
    return out, ok;
}

// --- Command line (shell32) -------------------------------------------------

extern fn shim_cmdline_to_argv(out_count: i32&, out_args: u8[>..]&) -> bool = "w32_cmdline_to_argv";

// Returns (count, args) with args joined by '\n'.
fn command_line_argv() -> i32, u8[>..] {
    var count: i32 = 0;
    var args: u8[>..] = [];
    shim_cmdline_to_argv(count, args);
    return count, args;
}

// --- UI Automation (ole32 COM, best effort) ---------------------------------

extern fn uia_available() -> bool = "w32_uia_available";
extern fn shim_uia_root_name(out: u8[>..]&) -> bool = "w32_uia_root_name";

// Returns (name, ok). ok is false when UIA or the root element is unavailable.
fn uia_root_name() -> u8[>..], bool {
    var out: u8[>..] = [];
    let ok = shim_uia_root_name(out);
    return out, ok;
}

// --- IME (imm32, lazy) ------------------------------------------------------

extern fn shim_imm_get_context(hwnd: u64) -> u64 = "w32_imm_get_context";
extern fn shim_imm_release_context(hwnd: u64, ctx: u64) -> bool = "w32_imm_release_context";
extern fn shim_imm_get_open_status(ctx: u64) -> bool = "w32_imm_get_open_status";
extern fn shim_imm_set_open_status(ctx: u64, open_status: bool) -> bool = "w32_imm_set_open_status";

fn imm_get_context(w: Hwnd) -> u64 {
    return if w.is_valid() { shim_imm_get_context(w.raw) } else { 0 };
}

fn imm_release_context(w: Hwnd, ctx: u64) -> bool {
    return w.is_valid() && ctx != 0 && shim_imm_release_context(w.raw, ctx);
}

fn imm_get_open_status(ctx: u64) -> bool {
    return ctx != 0 && shim_imm_get_open_status(ctx);
}

fn imm_set_open_status(ctx: u64, open_status: bool) -> bool {
    return ctx != 0 && shim_imm_set_open_status(ctx, open_status);
}
