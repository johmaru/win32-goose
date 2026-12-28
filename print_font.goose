// Printers (winspool.drv, lazy-loaded), installed fonts, and extra GDI
// operations: compatible DCs, BitBlt/PatBlt, and font selection.
// C symbols use the w32_pf_* prefix (src/win32_print_font.c);
// Goose shim_ externs mirror them one-to-one.
namespace win32;

import constants;
import types;
import raw;

// Printer enumeration flags (winspool PRINTER_ENUM_*).
let PRINTER_ENUM_LOCAL: u32 = 0x00000002;

// GDI font charsets.
let DEFAULT_CHARSET: u32 = 1;

// Raster-operation codes for BitBlt/PatBlt.
let SRCCOPY: u32 = 0x00CC0020;
let PATCOPY: u32 = 0x00F00021;

// Font weights (FW_*).
let FW_DONTCARE: i32 = 0;
let FW_THIN: i32 = 100;
let FW_EXTRALIGHT: i32 = 200;
let FW_LIGHT: i32 = 300;
let FW_NORMAL: i32 = 400;
let FW_MEDIUM: i32 = 500;
let FW_SEMIBOLD: i32 = 600;
let FW_BOLD: i32 = 700;
let FW_EXTRABOLD: i32 = 800;
let FW_HEAVY: i32 = 900;

// --- Printers (src/win32_print_font.c, winspool.drv lazy-loaded) ------------

extern fn shim_pf_printer_count(out_count: u32&) -> bool = "w32_pf_printer_count";
extern fn shim_pf_printer_name_at(index: i32, out: u8[>..]&) -> bool = "w32_pf_printer_name_at";
extern fn shim_pf_get_default_printer(out: u8[>..]&) -> bool = "w32_pf_get_default_printer";
extern fn shim_pf_open_printer(name: const u8[:]) -> u64 = "w32_pf_open_printer_by_name";
extern fn shim_pf_close_printer(hprinter: u64) -> bool = "w32_pf_close_printer";
extern fn shim_pf_printer_status_by_name(name: const u8[:], out_status: u32&) -> bool = "w32_pf_printer_status_by_name";

// --- Fonts & GDI (src/win32_print_font.c, gdi32) ----------------------------

extern fn shim_pf_enum_font_families(out: u8[>..]&) -> bool = "w32_pf_enum_font_families";
extern fn shim_pf_add_font_resource(path: const u8[:]) -> bool = "w32_pf_add_font_resource";
extern fn shim_pf_remove_font_resource(path: const u8[:]) -> bool = "w32_pf_remove_font_resource";
extern fn shim_pf_create_simple_font(height: i32, weight: i32, italic: bool, face: const u8[:]) -> u64 = "w32_pf_create_simple_font";
extern fn shim_pf_delete_font(hfont: u64) -> bool = "w32_pf_delete_font";
extern fn shim_pf_create_compatible_dc(src_hdc: u64) -> u64 = "w32_pf_create_compatible_dc";
extern fn shim_pf_delete_dc(hdc: u64) -> bool = "w32_pf_delete_dc";
extern fn shim_pf_bit_blt(dst_hdc: u64, x: i32, y: i32, w: i32, h: i32, src_hdc: u64, sx: i32, sy: i32, rop: u32) -> bool = "w32_pf_bit_blt";
extern fn shim_pf_pat_blt(hdc: u64, x: i32, y: i32, w: i32, h: i32, rop: u32) -> bool = "w32_pf_pat_blt";
extern fn shim_pf_select_font(hdc: u64, hfont: u64, out_prev: u64&) -> bool = "w32_pf_select_font";

// --- Hprinter ---------------------------------------------------------------

struct Hprinter { raw: u64 = 0 }

fn is_valid(h: Hprinter) -> bool { h.raw != 0 }

fn close(p: Hprinter) -> bool {
    return p.is_valid() && shim_pf_close_printer(p.raw);
}

fn open_printer(name: const u8[:]) -> Hprinter {
    return Hprinter { raw: shim_pf_open_printer(name) };
}

// --- Printer wrappers -------------------------------------------------------

fn printer_count(out_count: u32&) -> bool {
    return shim_pf_printer_count(out_count);
}

fn printer_name_at(index: i32, out: u8[>..]&) -> bool {
    return shim_pf_printer_name_at(index, out);
}

fn get_default_printer(out: u8[>..]&) -> bool {
    return shim_pf_get_default_printer(out);
}

fn default_printer_name() -> u8[>..] {
    var out: u8[>..] = [];
    shim_pf_get_default_printer(out);
    return out;
}

fn printer_status_by_name(name: const u8[:], out_status: u32&) -> bool {
    return shim_pf_printer_status_by_name(name, out_status);
}

// --- Font wrappers ----------------------------------------------------------

fn font_family_names(out: u8[>..]&) -> bool {
    return shim_pf_enum_font_families(out);
}

fn font_family_names_list() -> u8[>..] {
    var out: u8[>..] = [];
    shim_pf_enum_font_families(out);
    return out;
}

fn add_font_resource(path: const u8[:]) -> bool {
    return shim_pf_add_font_resource(path);
}

fn remove_font_resource(path: const u8[:]) -> bool {
    return shim_pf_remove_font_resource(path);
}

fn create_simple_font(height: i32 = 16, weight: i32 = FW_NORMAL, italic: bool = false, face: const u8[:] = "Segoe UI") -> Hfont {
    return Hfont { raw: shim_pf_create_simple_font(height, weight, italic, face) };
}

fn delete(f: Hfont) -> bool {
    return f.is_valid() && shim_pf_delete_font(f.raw);
}

fn select_font(dc: Hdc, font: Hfont, out_prev: u64&) -> bool {
    return dc.is_valid() && font.is_valid() && shim_pf_select_font(dc.raw, font.raw, out_prev);
}

// --- Extra GDI wrappers -----------------------------------------------------

fn create_compatible_dc(src: Hdc) -> Hdc {
    return Hdc { raw: shim_pf_create_compatible_dc(src.raw) };
}

fn delete_dc(dc: Hdc) -> bool {
    return dc.is_valid() && shim_pf_delete_dc(dc.raw);
}

fn bit_blt(dst: Hdc, x: i32, y: i32, w: i32, h: i32, src: Hdc, sx: i32, sy: i32, rop: u32 = SRCCOPY) -> bool {
    return dst.is_valid() && src.is_valid() && shim_pf_bit_blt(dst.raw, x, y, w, h, src.raw, sx, sy, rop);
}

fn pat_blt(dc: Hdc, x: i32, y: i32, w: i32, h: i32, rop: u32 = PATCOPY) -> bool {
    return dc.is_valid() && shim_pf_pat_blt(dc.raw, x, y, w, h, rop);
}
