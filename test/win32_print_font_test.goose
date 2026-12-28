// Standalone test for the print_font lane (printers, fonts, extra GDI).
// Integrator: lift these test fns into test/win32_test.goose after adding
// `import print_font;` to win32.goose and src/win32_print_font.c to
// c_sources_windows in win32.build.
import std;
import win32 from "..";

fn test_font_families() {
    var families: u8[>..] = [];
    let ok = win32::font_family_names(families);
    assert(ok);
    assert(families.len > 0);
    print("[OK] font families enumerated (bytes=", families.len, ")");
}

fn test_create_and_select_font() {
    let win = win32::create_window("win32-goose print_font test", 320, 240, win32::WS_OVERLAPPEDWINDOW);
    assert(win.is_valid());

    let font = win32::create_simple_font(16, win32::FW_NORMAL, false, "Segoe UI");
    assert(font.is_valid());

    let dc_raw = win32::GetDC(win.raw);
    assert(dc_raw != 0);
    let dc = win32::Hdc { raw: dc_raw };
    var prev: u64 = 0;
    let selected = win32::select_font(dc, font, prev);
    assert(selected);
    assert(prev != 0);
    // Restore the previously selected object before deleting the font.
    assert(win32::SelectObject(dc_raw, prev) != 0);
    win32::ReleaseDC(win.raw, dc_raw);

    assert(font.delete());
    win.destroy();
    print("[OK] create/select/delete simple font (Segoe UI)");
}

fn test_add_remove_font_resource() {
    // C:\Windows\Fonts\arial.ttf ships with Windows; adding an already
    // installed font may return false, which is acceptable either way.
    let added = win32::add_font_resource("C:\\Windows\\Fonts\\arial.ttf");
    print("[OK] add_font_resource called (added=", added, ")");
    let removed = win32::remove_font_resource("C:\\Windows\\Fonts\\arial.ttf");
    print("[OK] remove_font_resource called (removed=", removed, ")");
}

fn test_printers() {
    var count: u32 = 0;
    let ok = win32::printer_count(count);
    print("[OK] printer_count called (ok=", ok, ", count=", count, ")");
    if ok && count > 0 {
        var name: u8[>..] = [];
        let named = win32::printer_name_at(0, name);
        assert(named);
        assert(name.len > 0);
        print("[OK] printer_name_at(0) = ", name);
    } else {
        print("[SKIP] no local printers reported");
    }

    var def: u8[>..] = [];
    let got_default = win32::get_default_printer(def);
    if got_default && def.len > 0 {
        let printer = win32::open_printer(def);
        assert(printer.is_valid());
        var status: u32 = 0;
        let got_status = win32::printer_status_by_name(def, status);
        assert(got_status);
        print("[OK] default printer ", def, " status=", status);
        assert(printer.close());
    } else {
        print("[SKIP] no default printer on this machine");
    }
}

fn test_gdi_blt() {
    let screen_raw = win32::GetDC(0);
    assert(screen_raw != 0);
    let screen = win32::Hdc { raw: screen_raw };
    let src = win32::create_compatible_dc(screen);
    let dst = win32::create_compatible_dc(screen);
    assert(src.is_valid());
    assert(dst.is_valid());
    win32::ReleaseDC(0, screen_raw);

    let blitted = win32::bit_blt(dst, 0, 0, 4, 4, src, 0, 0, win32::SRCCOPY);
    assert(blitted);
    let patted = win32::pat_blt(dst, 0, 0, 4, 4, win32::PATCOPY);
    assert(patted);
    print("[OK] compatible DC BitBlt/PatBlt");

    assert(dst.delete_dc());
    assert(src.delete_dc());
}

fn main() {
    test_font_families();
    test_create_and_select_font();
    test_add_remove_font_resource();
    test_printers();
    test_gdi_blt();
    print("ALL PRINT_FONT TESTS PASSED");
}
