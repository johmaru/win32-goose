// Automated test for the win32 package (runs headless using a hidden window).
import std;
import win32 from "..";

fn test_utf16_roundtrip() {
    let samples: const u8[:][4] = [
        "",
        "Hello, Win32!",
        "こんにちは Win32 ウィンドウ",
        "Goose 🪿 + 日本語 + ASCII",
    ];
    for i in samples.len {
        let s = samples[i];
        let w = win32::utf8_to_utf16z(s);
        assert(w.len >= 1 && w[w.len - 1] == 0);
        let back = win32::utf16_to_utf8(w);
        assert(back == s);
    }
    print("[OK] utf8 <-> utf16 roundtrip");
}

fn test_pure_externs() {
    let pid = win32::GetCurrentProcessId();
    let tid = win32::GetCurrentThreadId();
    assert(pid != 0);
    assert(tid != 0);

    let tick = win32::tick_count_ms();
    let freq = win32::perf_frequency();
    let qpc = win32::perf_counter();
    assert(tick > 0);
    assert(freq > 0);
    assert(qpc > 0);

    win32::SetLastError(5); // ERROR_ACCESS_DENIED
    assert(win32::last_error() == 5);
    let err_text = win32::format_error(5);
    assert(err_text.len > 0);

    let screen_w = win32::GetSystemMetrics(win32::SM_CXSCREEN);
    let screen_h = win32::GetSystemMetrics(win32::SM_CYSCREEN);
    assert(screen_w > 0 && screen_h > 0);

    print("[OK] pure kernel32/user32 externs (pid=", pid, ", screen=", screen_w, "x", screen_h, ")");
}

fn test_window_lifecycle() {
    let win = win32::create_window(
        "win32-goose test",
        320,
        240,
        win32::WS_OVERLAPPEDWINDOW
    );
    assert(win.is_valid());
    assert(win.exists());
    assert(!win.is_visible());

    let rc = win.client_rect();
    assert(rc.width() == 320);
    assert(rc.height() == 240);

    // UTF-8 title round-trip through w32_set_window_text + w32_get_window_text.
    let expected_title = "日本語タイトル 🪿";
    assert(win.set_title(expected_title));
    let actual_title = win.title();
    assert(actual_title == expected_title);

    // Double-buffered GDI paint session.
    var paint_rc = win32::Rect {};
    let dc = win.begin_paint(paint_rc);
    assert(dc.is_valid());
    assert(paint_rc.width() == 320 && paint_rc.height() == 240);
    assert(dc.fill_rect(paint_rc, win32::rgb(24, 28, 36)));
    dc.set_bk_mode(win32::TRANSPARENT);
    dc.set_text_color(win32::rgb(240, 240, 240));
    var text_rc = paint_rc;
    let text_h = dc.draw_text("Hello GDI", text_rc, win32::DT_CENTER | win32::DT_VCENTER | win32::DT_SINGLELINE);
    assert(text_h > 0);
    win.end_paint();

    // Menu bar + submenu + Unicode labels + state toggles + WM_COMMAND dispatch.
    let bar = win32::create_menu();
    assert(bar.is_valid());
    let file_menu = win32::create_popup_menu();
    assert(file_menu.is_valid());
    assert(file_menu.append_item(101, "開く(&O)..."));
    assert(file_menu.append_item(102, "ダークテーマ(&D)", win32::MF_STRING | win32::MF_CHECKED));
    assert(file_menu.append_separator());
    assert(file_menu.append_item(103, "無効項目", win32::MF_STRING | win32::MF_GRAYED));
    assert(file_menu.item_count() == 4);
    assert(file_menu.item_text(101) == "開く(&O)...");
    assert(file_menu.is_checked(102));
    assert(!file_menu.is_enabled(103));
    assert(file_menu.set_checked(102, false));
    assert(!file_menu.is_checked(102));
    assert(file_menu.set_enabled(103, true));
    assert(file_menu.is_enabled(103));

    assert(bar.append_submenu(file_menu, "ファイル(&F)"));
    assert(bar.item_count() == 1);
    assert(win.set_menu(bar));
    assert(win.menu().raw == bar.raw);
    assert(win.draw_menu_bar());

    // Simulate a WM_COMMAND from menu item 101 (notify code 0) and verify Event decoding.
    assert(win.post_message(win32::WM_COMMAND, 101, 0));

    // Post WM_CLOSE -> handle in event loop -> destroy -> observe WM_DESTROY -> PostQuitMessage -> observe WM_QUIT.
    assert(win.close());
    var saw_cmd = false;
    var saw_close = false;
    var saw_destroy = false;
    var saw_quit = false;
    var ev = win32::Event {};
    for step in 64 {
        guard win32::poll_event(ev) else {
            if saw_quit { break; }
            win32::Sleep(1);
            continue;
        }
        if ev.msg == win32::WM_COMMAND && ev.hwnd == win.raw {
            assert(ev.command_id == 101);
            assert(ev.notify_code == 0);
            saw_cmd = true;
        } else if ev.msg == win32::WM_CLOSE && ev.hwnd == win.raw {
            saw_close = true;
            assert(win.destroy());
        } else if ev.msg == win32::WM_DESTROY && ev.hwnd == win.raw {
            saw_destroy = true;
            win32::post_quit_message(0);
        } else if ev.msg == win32::WM_QUIT {
            saw_quit = true;
            break;
        }
    }
    assert(saw_cmd);
    assert(saw_close);
    assert(saw_destroy);
    assert(saw_quit);
    assert(!win.exists());

    print("[OK] window lifecycle, menu bar, WM_COMMAND, GDI paint, and event loop");
}

fn test_clipboard() {
    // Preserve any existing text on the user's clipboard and restore it at the end.
    var saved: u8[>..] = [];
    let had_saved = win32::clipboard_get_text(saved);

    let seq0 = win32::clipboard_sequence_number();
    let sample = "Goose Win32 クリップボード 🪿";
    assert(win32::clipboard_set_text(sample));
    assert(win32::clipboard_has_text());
    assert(win32::clipboard_sequence_number() != seq0);

    let got = win32::clipboard_get_text();
    assert(got == sample);

    // Custom registered binary clipboard format.
    let fmt = win32::register_clipboard_format("Win32Goose.TestBinaryFormat");
    assert(fmt != 0);
    let payload: u8[6] = [0x47, 0x4F, 0x4F, 0x53, 0x45, 0x00];
    assert(win32::clipboard_set_bytes(fmt, payload));
    assert(win32::clipboard_has_format(fmt));
    var got_bin: u8[>..] = [];
    assert(win32::clipboard_get_bytes(fmt, got_bin));
    assert(got_bin.len >= 6);
    for i in 6 {
        assert(got_bin[i] == payload[i]);
    }

    assert(win32::clipboard_clear());
    assert(!win32::clipboard_has_text());

    if had_saved {
        win32::clipboard_set_text(saved);
    }

    print("[OK] clipboard (Unicode text, custom binary format, sequence, clear)");
}

fn test_file_io() {
    let tmp = win32::temp_dir();
    assert(tmp.len > 0);
    let cwd = win32::current_dir();
    assert(cwd.len > 0);
    let abs = win32::full_path(".");
    assert(abs.len > 0);

    var dir: u8[>..] = [];
    format(dir, tmp, "win32_goose_test_", win32::GetCurrentProcessId());
    if !win32::dir_exists(dir) {
        assert(win32::create_directory(dir));
    }
    assert(win32::dir_exists(dir));
    assert(!win32::file_exists(dir));

    // Handle-based streaming I/O (CreateFileW + direct ReadFile/WriteFile/Seek/Truncate).
    var p1: u8[>..] = [];
    format(p1, dir, "\\stream_テスト_🪿.bin");

    let wf = win32::open_file_write(p1);
    assert(wf.is_valid());
    assert(wf.write_all("Hello Win32 File I/O! 日本語"));
    assert(wf.flush());
    let sz1, sz1_ok = wf.size();
    assert(sz1_ok && sz1 == 31);

    // Seek & overwrite in place, then truncate.
    let pos1, pos1_ok = wf.seek(6, win32::FILE_BEGIN);
    assert(pos1_ok && pos1 == 6);
    assert(wf.write_all("Goose"));
    let cur, cur_ok = wf.tell();
    assert(cur_ok && cur == 11);
    let end_pos, end_ok = wf.seek(-9, win32::FILE_END);
    assert(end_ok && end_pos == 22);
    assert(wf.truncate());

    var fi = win32::FileInfo {};
    assert(wf.info(fi));
    assert(fi.size == 22);
    assert(!fi.is_directory());
    assert(wf.close());

    assert(win32::file_exists(p1));

    // Read back through Hfile.read().
    let rf = win32::open_file_read(p1);
    assert(rf.is_valid());
    var rbuf: u8[64] = [0; 64];
    let nread, rok = rf.read(rbuf);
    assert(rok && nread == 22);
    assert(rbuf[..nread] == "Hello Goose File I/O! ");
    assert(rf.close());

    // Whole-file helpers + copy/move.
    var p2: u8[>..] = [];
    format(p2, dir, "\\copy.txt");
    var p3: u8[>..] = [];
    format(p3, dir, "\\moved.txt");

    assert(win32::copy_file(p1, p2, false));
    assert(win32::file_exists(p2));
    assert(win32::move_file(p2, p3, true));
    assert(!win32::file_exists(p2));
    assert(win32::file_exists(p3));

    var all_bytes: u8[>..] = [];
    assert(win32::read_file_bytes(p3, all_bytes));
    assert(all_bytes == "Hello Goose File I/O! ");

    assert(win32::write_file_bytes(p3, "overwritten"));
    all_bytes.clear();
    assert(win32::read_file_bytes(p3, all_bytes));
    assert(all_bytes == "overwritten");

    // Directory enumeration via FindFirstFileW / FindNextFileW.
    var pat: u8[>..] = [];
    format(pat, dir, "\\*");
    var entry_name: u8[>..] = [];
    var entry_info = win32::FileInfo {};
    let hf = win32::find_first_file(pat, entry_name, entry_info);
    assert(hf.is_valid());
    var saw_stream = false;
    var saw_moved = false;
    while true {
        if entry_name == "stream_テスト_🪿.bin" {
            assert(entry_info.size == 22);
            saw_stream = true;
        } else if entry_name == "moved.txt" {
            assert(entry_info.size == 11);
            saw_moved = true;
        }
        entry_name.clear();
        guard hf.next(entry_name, entry_info) else { break; }
    }
    assert(hf.close());
    assert(saw_stream && saw_moved);

    // Cleanup temp files and directory.
    assert(win32::delete_file(p1));
    assert(win32::delete_file(p3));
    assert(win32::remove_directory(dir));
    assert(!win32::dir_exists(dir));

    print("[OK] file I/O (Hfile read/write/seek/truncate, Unicode paths, copy/move, FindFirstFileW)");
}

fn test_sync_objects() {
    let pid = win32::GetCurrentProcessId();

    // 1. Named Mutex (single-instance check + OpenMutexW + recursive lock/release).
    var mname: u8[>..] = [];
    format(mname, "Local\\Win32GooseTestMutex_", pid);
    let m1, m1_exists = win32::create_mutex(true, mname);
    assert(m1.is_valid());
    assert(!m1_exists);

    let m2, m2_exists = win32::create_mutex(false, mname);
    assert(m2.is_valid());
    assert(m2_exists);

    let m3 = win32::open_mutex(mname);
    assert(m3.is_valid());
    assert(m3.lock(0)); // same thread owns mutex, recursive acquire succeeds
    assert(m3.release());
    assert(m1.release());
    assert(m3.close());
    assert(m2.close());
    assert(m1.close());

    // 2. Named Semaphore (initial=1, max=3, acquire/timeout/release_prev).
    var sname: u8[>..] = [];
    format(sname, "Local\\Win32GooseTestSem_", pid);
    let s1, s1_exists = win32::create_semaphore(1, 3, sname);
    assert(s1.is_valid() && !s1_exists);
    let s2 = win32::open_semaphore(sname);
    assert(s2.is_valid());

    assert(s1.acquire(0)); // count: 1 -> 0
    assert(s1.wait(0) == win32::WAIT_TIMEOUT); // count == 0
    var prev: i32 = -1;
    assert(s2.release_prev(2, prev)); // count: 0 -> 2
    assert(prev == 0);
    assert(s1.acquire(0)); // 2 -> 1
    assert(s1.acquire(0)); // 1 -> 0
    assert(s1.wait(0) == win32::WAIT_TIMEOUT);
    assert(s2.close());
    assert(s1.close());

    // 3. Manual-reset and Auto-reset Events + WaitForMultipleObjects.
    var ename: u8[>..] = [];
    format(ename, "Local\\Win32GooseTestEvent_", pid);
    let ev_manual, ev_exists = win32::create_event(true, false, ename);
    assert(ev_manual.is_valid() && !ev_exists);
    let ev_open = win32::open_event(ename);
    assert(ev_open.is_valid());
    let ev_auto, _ = win32::create_event(false, false);
    assert(ev_auto.is_valid());

    assert(ev_manual.wait(0) == win32::WAIT_TIMEOUT);
    assert(ev_open.set());
    // Manual reset stays signaled across multiple waits.
    assert(ev_manual.wait(0) == win32::WAIT_OBJECT_0);
    assert(ev_manual.wait(0) == win32::WAIT_OBJECT_0);

    // WaitForMultipleObjects: wait_all=false sees index 0 (ev_manual); wait_all=true times out until ev_auto is set.
    let handles: u64[2] = [ev_manual.raw, ev_auto.raw];
    assert(win32::wait_multiple(handles, false, 0) == win32::WAIT_OBJECT_0);
    assert(win32::wait_multiple(handles, true, 0) == win32::WAIT_TIMEOUT);
    assert(ev_auto.set());
    assert(win32::wait_multiple(handles, true, 0) == win32::WAIT_OBJECT_0);
    // Auto-reset event was automatically reset by the wait.
    assert(ev_auto.wait(0) == win32::WAIT_TIMEOUT);
    assert(ev_manual.reset());
    assert(ev_manual.wait(0) == win32::WAIT_TIMEOUT);
    assert(ev_auto.close());
    assert(ev_open.close());
    assert(ev_manual.close());

    // 4. Waitable Timer (15ms relative delay, measured via QueryPerformanceCounter).
    let timer, _ = win32::create_waitable_timer(true);
    assert(timer.is_valid());
    let freq = win32::perf_frequency();
    let t0 = win32::perf_counter();
    assert(timer.set_relative_ms(15));
    assert(timer.wait(1000) == win32::WAIT_OBJECT_0);
    let elapsed_ms = ((win32::perf_counter() - t0) * 1000) / freq;
    assert(elapsed_ms >= 5);
    assert(timer.cancel());
    assert(timer.close());

    print("[OK] sync objects (Hmutex, Hsemaphore, Hevent, Htimer, WaitForMultipleObjects)");
}

fn test_dib_and_d3d11() {
    // 1. DIB software pixel buffer + StretchDIBits blit into hidden window DC.
    let win = win32::create_window("win32-goose gfx test", 128, 128, win32::WS_OVERLAPPEDWINDOW);
    assert(win.is_valid());

    var pixels: u32[64 * 64] = [0; 64 * 64];
    win32::clear_pixels(pixels, win32::xrgb(10, 20, 30));
    win32::fill_pixel_rect(pixels, 64, 64, 8, 8, 16, 16, win32::xrgb(250, 120, 40));
    win32::fill_pixel_circle(pixels, 64, 64, 32, 32, 10, win32::xrgb(50, 220, 100));
    assert(pixels[0] == win32::xrgb(10, 20, 30));
    assert(pixels[10 * 64 + 10] == win32::xrgb(250, 120, 40));
    assert(pixels[32 * 64 + 32] == win32::xrgb(50, 220, 100));

    var paint_rc = win32::Rect {};
    let dc = win.begin_paint(paint_rc);
    assert(dc.is_valid());
    assert(dc.blit_pixels(pixels, 64, 64, 0, 0, paint_rc.width(), paint_rc.height()));
    win.end_paint();
    assert(win32::present_pixels(win, pixels, 64, 64));

    // 2. Direct3D 11 device + HLSL shader + GPU draw + staging pixel readback!
    let dev = win32::d3d11_create(win, false);
    assert(dev.is_valid());
    let adapter = dev.adapter_name();
    assert(adapter.len > 0);

    let hlsl = """
struct VSIn { float3 pos : POSITION; float4 col : COLOR; };
struct PSIn { float4 pos : SV_POSITION; float4 col : COLOR; };
PSIn vs_main(VSIn v) { PSIn o; o.pos = float4(v.pos, 1.0); o.col = v.col; return o; }
float4 ps_main(PSIn p) : SV_TARGET { return p.col; }
""";
    var err: u8[>..] = [];
    let pipe = dev.create_pipeline(hlsl, err);
    assert(pipe.is_valid());

    // Fullscreen green triangle (0, 255, 0, 255) over a red clear background.
    let verts: win32::D3dVertex[3] = [
        win32::D3dVertex { x: -1.0, y: -1.0, z: 0.0, r: 0.0, g: 1.0, b: 0.0, a: 1.0 },
        win32::D3dVertex { x: -1.0, y:  3.0, z: 0.0, r: 0.0, g: 1.0, b: 0.0, a: 1.0 },
        win32::D3dVertex { x:  3.0, y: -1.0, z: 0.0, r: 0.0, g: 1.0, b: 0.0, a: 1.0 },
    ];
    let vbuf = dev.create_vertex_buffer(verts, false);
    assert(vbuf.is_valid());

    dev.begin_frame(1.0, 0.0, 0.0, 1.0);
    dev.bind_pipeline(pipe);
    dev.bind_vertex_buffer(vbuf);
    dev.draw(3);

    // Verify center pixel rendered by the HLSL pixel shader is bright green (R~0, G~255, B~0).
    var px: u32 = 0;
    assert(dev.readback_pixel(64, 64, px));
    let r = px & 0xFF;
    let g = (px >> 8) & 0xFF;
    let b = (px >> 16) & 0xFF;
    assert(r < 8 && g > 245 && b < 8);

    assert(dev.end_frame());
    assert(dev.resize(160, 120));

    vbuf.destroy();
    pipe.destroy();
    dev.destroy();

    // 3. Direct2D + DirectWrite GPU 2D vector & text rendering on the hidden window.
    let d2d = win32::d2d_create(win, false);
    assert(d2d.is_valid());
    let font = d2d.create_font("Segoe UI", 16.0, 600);
    assert(font.is_valid());
    font.set_align(win32::D2D_ALIGN_CENTER, win32::D2D_VALIGN_CENTER);
    font.set_word_wrap(false);

    let w_ascii, h_ascii = d2d.measure_text("Direct2D", font);
    let w_trail, _h_tr = d2d.measure_text("Direct2D   ", font);
    let w_jp, h_jp = d2d.measure_text("Direct2D 日本語", font);
    let w_empty, _h_em = d2d.measure_text("", font);
    assert(w_ascii > 30.0 && h_ascii > 10.0);
    assert(w_trail > w_ascii);
    assert(w_jp > w_ascii && h_jp > 10.0);
    assert(w_empty == 0.0);

    d2d.begin_draw();
    d2d.set_identity();
    d2d.clear(win32::colorf_rgb(15, 23, 42));
    d2d.fill_rounded_rect(8.0, 8.0, 112.0, 112.0, 12.0, 12.0, win32::colorf(0.2, 0.4, 0.8, 0.9));
    d2d.draw_rounded_rect(8.0, 8.0, 112.0, 112.0, 12.0, 12.0, win32::colorf(1.0, 1.0, 1.0, 1.0), 2.0);
    d2d.push_clip(8.0, 8.0, 112.0, 112.0);
    d2d.push_clip(16.0, 16.0, 96.0, 96.0);
    d2d.fill_ellipse(64.0, 64.0, 24.0, 24.0, win32::colorf(0.9, 0.8, 0.1, 0.8));
    d2d.draw_line(0.0, 0.0, 128.0, 128.0, win32::colorf(1.0, 1.0, 1.0, 0.5), 1.5);
    d2d.draw_text("Direct2D 日本語", font, 0.0, 0.0, 128.0, 128.0, win32::colorf(1.0, 1.0, 1.0, 1.0));
    d2d.pop_clip();
    d2d.pop_clip();
    assert(d2d.end_draw());
    assert(d2d.resize(160, 120));

    font.destroy();
    d2d.destroy();
    assert(win.destroy());

    // 4. OpenGL 3.3 Core (WGL) + GLSL GPU render & glReadPixels verification on a fresh hidden window.
    let gl_win = win32::create_window("win32-goose gl test", 128, 128, win32::WS_OVERLAPPEDWINDOW);
    assert(gl_win.is_valid());
    let gl = win32::gl_create(gl_win, false);
    if !gl.is_valid() {
        // Headless CI runners without a GPU/WGL 3.3 core context: skip, don't fail.
        print("[SKIP] OpenGL context unavailable on this machine");
        assert(gl_win.destroy());
        print("[OK] DIB + D3D11 + Direct2D/DirectWrite (OpenGL skipped)");
        return;
    }
    let gl_ver = gl.version();
    assert(gl_ver.len > 0);
    assert(gl.renderer_name().len > 0);

    let vs_src = """
#version 330 core
layout(location = 0) in vec3 a_pos;
layout(location = 1) in vec4 a_col;
out vec4 v_col;
void main() { gl_Position = vec4(a_pos, 1.0); v_col = a_col; }
""";
    let fs_src = """
#version 330 core
in vec4 v_col;
uniform float u_scale;
out vec4 frag_color;
void main() { frag_color = vec4(v_col.rgb * u_scale, v_col.a); }
""";
    var gl_err: u8[>..] = [];
    let prog = gl.create_program(vs_src, fs_src, gl_err);
    assert(prog.is_valid());

    // Fullscreen bright-blue triangle (0, 0, 255, 255) over a red clear.
    let gl_verts: win32::D3dVertex[3] = [
        win32::D3dVertex { x: -1.0, y: -1.0, z: 0.0, r: 0.0, g: 0.0, b: 1.0, a: 1.0 },
        win32::D3dVertex { x: -1.0, y:  3.0, z: 0.0, r: 0.0, g: 0.0, b: 1.0, a: 1.0 },
        win32::D3dVertex { x:  3.0, y: -1.0, z: 0.0, r: 0.0, g: 0.0, b: 1.0, a: 1.0 },
    ];
    let mesh = gl.create_mesh(gl_verts, false);
    assert(mesh.is_valid());

    gl.begin_frame(1.0, 0.0, 0.0, 1.0);
    gl.use_program(prog);
    prog.set_uniform("u_scale", 1.0);
    gl.bind_mesh(mesh);
    gl.draw(3);

    var gl_px: u32 = 0;
    assert(gl.readback_pixel(64, 64, gl_px));
    let gl_r = gl_px & 0xFF;
    let gl_g = (gl_px >> 8) & 0xFF;
    let gl_b = (gl_px >> 16) & 0xFF;
    assert(gl_r < 8 && gl_g < 8 && gl_b > 245);
    assert(gl.end_frame());

    mesh.destroy();
    prog.destroy();
    gl.destroy();
    assert(gl_win.destroy());

    print("[OK] DIB + D3D11 + Direct2D/DirectWrite + OpenGL ", gl_ver, " (", adapter, ")");
}

fn test_storage_extensions() {
    // 1. Disk & volume info.
    assert(win32::logical_drives_mask() != 0);
    var ds = win32::DiskSpace {};
    assert(win32::disk_free_space("C:\\", ds));
    assert(ds.total_bytes > 0 && ds.free_bytes <= ds.total_bytes);

    var label: u8[>..] = [];
    var fs: u8[>..] = [];
    var serial: u32 = 0;
    assert(win32::volume_info("C:\\", label, fs, serial));
    assert(fs.len > 0);

    // 2. Memory-mapped file + Directory change notification (using `defer`!).
    let tmp = win32::temp_dir();
    var dir: u8[>..] = [];
    format(dir, tmp, "win32_goose_phase_a_", win32::GetCurrentProcessId());
    if !win32::dir_exists(dir) { assert(win32::create_directory(dir)); }
    defer win32::remove_directory(dir);

    let watch = win32::watch_dir_open(dir, false, win32::FILE_NOTIFY_CHANGE_FILE_NAME | win32::FILE_NOTIFY_CHANGE_LAST_WRITE);
    assert(watch.is_valid());
    defer watch.close();

    var mpath: u8[>..] = [];
    format(mpath, dir, "\\mmap.bin");
    defer win32::delete_file(mpath);
    {
        let f = win32::open_file_write(mpath);
        assert(f.is_valid());
        defer f.close();
        assert(f.write_all("0123456789ABCDEF"));
        let mm = win32::file_map_open(f, true);
        assert(mm.is_valid());
        defer mm.close();
        assert(mm.size() == 16);
        assert(mm.write(4, "GOOSE") == 5);
        assert(mm.flush());
        var out: u8[16] = [0; 16];
        assert(mm.read(0, out) == 16);
        assert(out == "0123GOOSE9ABCDEF");
    }

    // Creating/writing mmap.bin inside `dir` must trigger the directory watcher.
    assert(watch.wait(500) == win32::WAIT_OBJECT_0);
    assert(watch.next());

    print("[OK] storage extensions (memory-mapped file, disk/volume ", fs, ", dir watch)");
}

fn test_bytes_contains(hay: const u8[:], needle: const u8[:]) -> bool {
    if needle.len == 0 { return true; }
    if needle.len > hay.len { return false; }
    let limit = hay.len - needle.len;
    for i in 0..(limit + 1) {
        if hay[i..(i + needle.len)] == needle { return true; }
    }
    return false;
}

fn test_system_services() {
    var si = win32::SystemInfo {};
    win32::system_info(si);
    assert(si.processor_count >= 1 && si.page_size >= 4096);

    var ms = win32::MemoryStatus {};
    assert(win32::memory_status(ms));
    assert(ms.total_phys > 0);

    var lt = win32::SystemTime {};
    var st = win32::SystemTime {};
    win32::local_time(lt);
    win32::system_time(st);
    assert(lt.year >= 2024 && st.year >= 2024);

    assert(win32::computer_name().len > 0);
    assert(win32::user_name().len > 0);
    assert(win32::module_file_name().len > 0);

    // Environment variables.
    assert(win32::env_set("WIN32_GOOSE_TEST_ENV", "日本語_env_42"));
    var env_val: u8[>..] = [];
    assert(win32::env_get("WIN32_GOOSE_TEST_ENV", env_val));
    assert(env_val == "日本語_env_42");
    assert(win32::env_delete("WIN32_GOOSE_TEST_ENV"));
    env_val.clear();
    assert(!win32::env_get("WIN32_GOOSE_TEST_ENV", env_val));

    // Process execution + stdout pipe capture.
    var captured: u8[>..] = [];
    var exit_code: u32 = 99;
    assert(win32::run_process_capture("cmd.exe /c echo win32-goose-ok", captured, exit_code, 5000));
    assert(exit_code == 0);
    assert(captured.len >= 14);

    let proc = win32::spawn_process("cmd.exe /c exit 7", "", true);
    assert(proc.is_valid());
    defer proc.close();
    assert(proc.wait(5000) == win32::WAIT_OBJECT_0);
    var pcode: u32 = 0;
    assert(proc.exit_code(pcode) && pcode == 7);

    // File-redirected spawn (stdout + stderr -> file, append mode) + UTF-8/BOM text decoding.
    var cap_log: u8[>..] = [];
    format(cap_log, win32::temp_dir(), "win32_goose_proc_cap_", win32::GetCurrentProcessId(), ".log");
    defer win32::delete_file(cap_log);
    assert(win32::write_file_bytes(cap_log, "HEADER\n"));
    let cproc = win32::spawn_process_to_file(
        "cmd.exe /c echo stdout-ok && echo stderr-ok 1>&2 && exit 3",
        cap_log,
        "",
        true,
        true
    );
    assert(cproc.is_valid());
    defer cproc.close();
    assert(cproc.pid() > 0);
    assert(cproc.wait(5000) == win32::WAIT_OBJECT_0);
    var ccode: u32 = 0;
    assert(cproc.exit_code(ccode) && ccode == 3);
    assert(!cproc.is_running());

    var cap_raw: u8[>..] = [];
    assert(win32::read_file_bytes(cap_log, cap_raw));
    var cap_utf8: u8[>..] = [];
    assert(win32::decode_text_to_utf8(cap_raw, cap_utf8));
    assert(test_bytes_contains(cap_utf8, "HEADER"));
    assert(test_bytes_contains(cap_utf8, "stdout-ok"));
    assert(test_bytes_contains(cap_utf8, "stderr-ok"));

    var bom_in: u8[>..] = [];
    bom_in.push(0xEF); bom_in.push(0xBB); bom_in.push(0xBF);
    bom_in.append("hello 日本語");
    var bom_out: u8[>..] = [];
    assert(win32::decode_text_to_utf8(bom_in, bom_out));
    assert(bom_out == "hello 日本語");

    // Registry under HKCU\Software\Win32GooseTest_<pid> (cleaned up via defer).
    var subkey: u8[>..] = [];
    format(subkey, "Software\\Win32GooseTest_", win32::GetCurrentProcessId());
    defer win32::reg_delete_key(win32::HKEY_CURRENT_USER, subkey);
    {
        let k = win32::reg_create_key(win32::HKEY_CURRENT_USER, subkey);
        assert(k.is_valid());
        defer k.close();
        assert(k.set_string("Greeting", "こんにちは Registry 🪿"));
        assert(k.set_u32("Answer", 42));
        assert(k.set_u64("Big", 0x123456789ABCDEF0));
        let raw_b: u8[4] = [1, 2, 3, 4];
        assert(k.set_bytes("Bin", raw_b));
    }
    {
        let k = win32::reg_open_key(win32::HKEY_CURRENT_USER, subkey, win32::KEY_ALL_ACCESS);
        assert(k.is_valid());
        defer k.close();
        var s: u8[>..] = [];
        assert(k.get_string("Greeting", s) && s == "こんにちは Registry 🪿");
        var v32: u32 = 0;
        assert(k.get_u32("Answer", v32) && v32 == 42);
        var v64: u64 = 0;
        assert(k.get_u64("Big", v64) && v64 == 0x123456789ABCDEF0);
        var b: u8[>..] = [];
        assert(k.get_bytes("Bin", b) && b.len == 4 && b[3] == 4);
        assert(k.delete_value("Bin"));
    }

    // Running process enumeration (Toolhelp32): current PID must appear.
    {
        let my_pid = win32::GetCurrentProcessId();
        let snap = win32::process_snapshot_open();
        assert(snap.is_valid());
        defer snap.close();
        var pe = win32::ProcessEntry {};
        var exe: u8[>..] = [];
        var found_self = false;
        var count: i32 = 0;
        if snap.first_process(pe, exe) {
            while true {
                count += 1;
                if pe.pid == my_pid {
                    assert(exe.len > 0);
                    found_self = true;
                }
                exe.clear();
                if !snap.next_process(pe, exe) { break; }
            }
        }
        assert(count > 0 && found_self);
    }

    // Dynamic DLL loading (LoadLibraryW / GetProcAddress / FreeLibrary).
    {
        let k32 = win32::load_library("kernel32.dll");
        assert(k32.is_valid());
        defer k32.free();
        assert(k32.proc_address("GetCurrentProcessId") != 0);
        assert(k32.proc_address("NonExistentWin32GooseSymbol_XYZ") == 0);
    }

    // Virtual memory (VirtualAlloc / VirtualProtect / VirtualFree).
    {
        let mem = win32::virtual_alloc(4096);
        assert(mem != 0);
        defer win32::virtual_free(mem);
        var old_prot: u32 = 0;
        assert(win32::virtual_protect(mem, 4096, win32::PAGE_READONLY, old_prot));
        assert(old_prot == win32::PAGE_READWRITE);
    }

    // Power status & sleep prevention.
    {
        var ps = win32::PowerStatus {};
        assert(win32::power_status(ps));
        assert(win32::prevent_sleep(false));
        defer win32::allow_sleep();
    }

    // Named Pipe IPC (nonblocking single-process duplex round-trip).
    {
        var pipe_name: u8[>..] = [];
        format(pipe_name, "\\\\.\\pipe\\win32_goose_test_", win32::GetCurrentProcessId());
        let srv = win32::named_pipe_create(pipe_name, 1, 4096, 4096, true);
        assert(srv.is_valid());
        defer srv.close();

        let cli = win32::named_pipe_open(pipe_name, 1000);
        assert(cli.is_valid());
        defer cli.close();

        assert(cli.write_all("pipe hello!"));
        var pbuf: u8[64] = [0; 64];
        let n1, ok1 = srv.read(pbuf);
        assert(ok1 && n1 == 11 && pbuf[..n1] == "pipe hello!");
        assert(srv.write_all("pipe reply"));
        let n2, ok2 = cli.read(pbuf);
        assert(ok2 && n2 == 10 && pbuf[..n2] == "pipe reply");
        srv.pipe_disconnect();
    }

    print("[OK] system services (sysinfo, memory, env, process+pipe, registry, toolhelp, dll, vmem, power, named-pipe)");
}

fn test_networking() {
    assert(win32::net_init());

    // 1. DNS resolve localhost.
    var ip: u8[>..] = [];
    assert(win32::dns_resolve_ipv4("localhost", ip));
    assert(ip == "127.0.0.1");

    // 2. TCP loopback server/client on ephemeral port.
    let srv = win32::tcp_listen("127.0.0.1", 0);
    assert(srv.is_valid());
    defer srv.close();
    let port = srv.local_port();
    assert(port != 0);

    let cli = win32::tcp_connect("127.0.0.1", port, 2000);
    assert(cli.is_valid());
    defer cli.close();
    let peer = srv.accept();
    assert(peer.is_valid());
    defer peer.close();

    assert(cli.set_timeout(2000, 2000));
    assert(peer.set_timeout(2000, 2000));
    assert(cli.send_all("ping from goose"));
    var rbuf: u8[64] = [0; 64];
    let n1 = peer.recv(rbuf);
    assert(n1 == 15 && rbuf[..n1] == "ping from goose");
    assert(peer.send_all("pong!"));
    let n2 = cli.recv(rbuf);
    assert(n2 == 5 && rbuf[..n2] == "pong!");

    // 2b. WSAPoll readability / writability check.
    assert(cli.poll_writable(100) > 0);
    assert(peer.poll_readable(0) == 0);
    assert(cli.send_all("poll!"));
    assert(peer.poll_readable(1000) > 0);
    let np = peer.recv(rbuf);
    assert(np == 5 && rbuf[..np] == "poll!");

    // 3. UDP loopback send_to / recv_from.
    let u1 = win32::udp_bind("127.0.0.1", 0);
    let u2 = win32::udp_bind("127.0.0.1", 0);
    assert(u1.is_valid() && u2.is_valid());
    defer u1.close();
    defer u2.close();
    assert(u2.set_timeout(2000, 2000));
    let u2_port = u2.local_port();
    assert(u1.send_to("127.0.0.1", u2_port, "udp hello") == 9);
    var from_host: u8[>..] = [];
    var from_port: u16 = 0;
    let n3 = u2.recv_from(rbuf, from_host, from_port);
    assert(n3 == 9 && rbuf[..n3] == "udp hello");
    assert(from_host == "127.0.0.1" && from_port == u1.local_port());

    // 4. WinHTTP offline sanity check (invalid URL returns false cleanly; verifies linkage).
    var hbody: u8[>..] = [];
    var hstatus: u32 = 0;
    assert(!win32::http_get("not-a-valid-url", hbody, hstatus, 500));
    var resp_hdrs: u8[>..] = [];
    assert(!win32::http_request_ex("GET", "not-a-valid-url", "X-Test: 1\r\n", "", hbody, hstatus, resp_hdrs, 500));

    print("[OK] networking (DNS, Winsock2 TCP/UDP/WSAPoll loopback, WinHTTP+ex)");
}

fn test_display_devices() {
    let n = win32::monitor_count();
    assert(n >= 1);

    var mi = win32::MonitorInfo {};
    var dev_name: u8[>..] = [];
    assert(win32::monitor_info(0, mi, dev_name));
    assert(mi.width() > 0 && mi.height() > 0);
    assert(mi.dpi_x >= 96 && mi.dpi_y >= 96);
    assert(dev_name.len > 0);

    var dname: u8[>..] = [];
    var ddesc: u8[>..] = [];
    var active = false;
    assert(win32::display_device(0, dname, ddesc, active));
    assert(dname.len > 0 && ddesc.len > 0);

    var cur_mode = win32::DisplayMode {};
    assert(win32::current_display_mode(dev_name, cur_mode));
    assert(cur_mode.width > 0 && cur_mode.height > 0 && cur_mode.frequency > 0);

    var mode0 = win32::DisplayMode {};
    assert(win32::display_mode_at(dev_name, 0, mode0));
    assert(mode0.width > 0 && mode0.height > 0);

    print("[OK] display devices (", n, " monitor(s), ", cur_mode.width, "x", cur_mode.height, "@", cur_mode.frequency, "Hz, DPI=", mi.dpi_x, ")");
}

fn test_desktop_and_controls() {
    // 1. Known folders.
    let desktop = win32::known_folder_path(win32::KNOWN_FOLDER_DESKTOP);
    let docs = win32::known_folder_path(win32::KNOWN_FOLDER_DOCUMENTS);
    let local_app = win32::known_folder_path(win32::KNOWN_FOLDER_LOCAL_APPDATA);
    assert(desktop.len > 0 && win32::dir_exists(desktop));
    assert(docs.len > 0 && win32::dir_exists(docs));
    assert(local_app.len > 0 && win32::dir_exists(local_app));

    // 2. Hidden window + DWM + Tray + Controls + Drag&Drop + Hotkey.
    assert(win32::init_common_controls());
    let win = win32::create_window("win32-goose controls test", 400, 320, win32::WS_OVERLAPPEDWINDOW);
    assert(win.is_valid());
    defer win.destroy();

    // DWM styling (dark titlebar + rounded corners + flush).
    win.set_dark_titlebar(true);
    win.set_corner_preference(win32::DWMWCP_ROUND);
    win32::dwm_flush();

    // System tray add/update/remove (may be restricted in non-interactive sessions).
    if win.tray_add(1, "win32-goose test tray") {
        defer win.tray_remove(1);
        assert(win.tray_set_tooltip(1, "日本語トレイ 🪿"));
    }

    // Standard controls.
    let btn = win.create_button(201, "押す(&P)", 10, 10, 100, 28);
    let cb = win.create_checkbox(202, "ダークモード", 120, 10, 120, 28, true);
    let lbl = win.create_label(203, "ラベル", 10, 46, 200, 20);
    let edit = win.create_edit(204, "初期テキスト", 10, 72, 240, 24);
    let lb = win.create_listbox(205, 10, 104, 180, 100);
    let combo = win.create_combobox(206, 200, 104, 160, 120);
    let pb = win.create_progressbar(207, 10, 214, 350, 20, 100);
    assert(btn.is_valid() && cb.is_valid() && lbl.is_valid() && edit.is_valid());
    assert(lb.is_valid() && combo.is_valid() && pb.is_valid());

    assert(cb.is_checked());
    cb.set_checked(false);
    assert(!cb.is_checked());

    assert(edit.title() == "初期テキスト");
    assert(edit.set_title("更新済み 🪿"));
    assert(edit.title() == "更新済み 🪿");

    assert(lb.listbox_add("項目A") == 0);
    assert(lb.listbox_add("項目B 日本語") == 1);
    assert(lb.listbox_count() == 2);
    lb.listbox_set_selected(1);
    assert(lb.listbox_selected() == 1);
    assert(lb.listbox_item_text(1) == "項目B 日本語");

    assert(combo.combobox_add("選択肢1") == 0);
    assert(combo.combobox_add("選択肢2") == 1);
    assert(combo.combobox_count() == 2);
    combo.combobox_set_selected(0);
    assert(combo.combobox_selected() == 0);
    assert(combo.combobox_item_text(0) == "選択肢1");

    pb.progress_set_pos(65);
    assert(pb.progress_pos() == 65);

    // Trackbar / Slider, Tab Control & Status Bar.
    let tb = win.create_trackbar(208, 10, 240, 200, 30, 0, 100);
    let tab = win.create_tabcontrol(209, 10, 275, 220, 40);
    let sb = win.create_statusbar(210, "準備完了");
    assert(tb.is_valid() && tab.is_valid() && sb.is_valid());

    tb.trackbar_set_pos(42);
    assert(tb.trackbar_pos() == 42);

    assert(tab.tab_add("一般") == 0);
    assert(tab.tab_add("詳細設定") == 1);
    assert(tab.tab_count() == 2);
    tab.tab_set_selected(1);
    assert(tab.tab_selected() == 1);

    assert(sb.statusbar_set_text("ステータス更新 🪿"));
    sb.statusbar_auto_size();

    // Enable/disable + Drag&Drop + Global Hotkey (Ctrl+Alt+Shift+F12).
    btn.enable(false);
    assert(!btn.is_enabled());
    btn.enable(true);
    assert(btn.is_enabled());

    win.accept_drop_files(true);
    assert(win32::dropped_file_count() == 0);

    let hk_ok = win.register_hotkey(77, win32::MOD_CONTROL | win32::MOD_ALT | win32::MOD_SHIFT | win32::MOD_NOREPEAT, win32::VK_F12);
    if hk_ok {
        assert(win.unregister_hotkey(77));
    }

    print("[OK] desktop (DWM, known folders, tray) + UI controls + drag&drop + hotkey");
}

fn test_phase_c() {
    // 1. Gaming: winmm timer + XInput polling.
    assert(win32::timeBeginPeriod(1) == 0);
    defer win32::timeEndPeriod(1);
    assert(win32::timeGetTime() > 0);

    var connected_pads: i32 = 0;
    for i in 4 {
        var gp = win32::GamepadState {};
        if win32::xinput_get_state(i as! u32, gp) {
            assert(gp.connected);
            let lx = gp.left_stick_x();
            assert(lx >= -1.0 && lx <= 1.0);
            connected_pads += 1;
        }
    }

    // 2. Audio: WASAPI device enumeration & silent PCM render stream.
    let dev_cnt = win32::audio_output_device_count();
    var default_dev: u8[>..] = [];
    win32::audio_default_output_name(default_dev);
    if dev_cnt > 0 {
        var first_dev: u8[>..] = [];
        assert(win32::audio_output_device_name(0, first_dev));
        assert(first_dev.len > 0);

        var fmt = win32::AudioFormat {};
        let audio = win32::wasapi_open_default(fmt);
        if audio.is_valid() {
            defer audio.close();
            assert(fmt.sample_rate >= 8000 && fmt.channels >= 1 && fmt.buffer_frames > 0);
            let avail = audio.available_frames();
            if avail > 0 {
                // Feed silent frames (0.0) so automated tests stay quiet.
                var silence: f32[256] = [0.0; 256];
                let wrote = audio.write_f32(silence);
                assert(wrote > 0);
            }
            audio.stop();
            audio.start();
        }
    }

    // 2b. WASAPI audio capture enumeration + loopback capture test.
    let in_cnt = win32::audio_input_device_count();
    let _ = win32::audio_default_input_name();
    if dev_cnt > 0 {
        var cap_fmt = win32::AudioFormat {};
        let cap = win32::wasapi_capture_open(cap_fmt, true);
        if cap.is_valid() {
            defer cap.close();
            assert(cap_fmt.sample_rate >= 8000 && cap_fmt.channels >= 1);
            win32::Sleep(15);
            var cap_samples: f32[>..] = [];
            let _ = cap.read_f32(cap_samples);
            cap.stop();
            cap.start();
        }
    }

    // 3. Video: Media Foundation startup, error path, and shutdown.
    assert(win32::mf_startup());
    defer win32::mf_shutdown();
    var vinfo = win32::VideoInfo {};
    let bad_vid = win32::video_open("Z:\\nonexistent_win32_goose_video.mp4", vinfo);
    assert(!bad_vid.is_valid());

    print("[OK] gaming/audio/video (XInput pads=", connected_pads, ", WASAPI out=", dev_cnt, " in=", in_cnt, ", default=", default_dev, ", MF ready)");
}

fn test_wic_and_gpu_textures() {
    // 1. WIC PNG & BMP save/load round-trip.
    let tmp = win32::temp_dir();
    assert(tmp.len > 0);
    var png_path: u8[>..] = [];
    var bmp_path: u8[>..] = [];
    format(png_path, tmp, "win32_goose_tex_", win32::GetCurrentProcessId(), ".png");
    format(bmp_path, tmp, "win32_goose_tex_", win32::GetCurrentProcessId(), ".bmp");
    defer win32::delete_file(png_path);
    defer win32::delete_file(bmp_path);

    // BGRA: A=0xFF, R=0xE0, G=0x50, B=0x20 -> 0xFFE05020.
    var src_bgra: u32[256] = [0xFFE05020; 256];
    assert(win32::image_save_png(png_path, src_bgra, 16, 16));
    assert(win32::image_save_bmp(bmp_path, src_bgra, 16, 16));

    var loaded_bgra: u32[>..] = [];
    var lw: i32 = 0;
    var lh: i32 = 0;
    assert(win32::image_load_bgra(png_path, loaded_bgra, lw, lh));
    assert(lw == 16 && lh == 16 && loaded_bgra.len == 256);
    assert(loaded_bgra[0] == 0xFFE05020 && loaded_bgra[255] == 0xFFE05020);

    var loaded_rgba: u32[>..] = [];
    lw = 0;
    lh = 0;
    assert(win32::image_load_rgba(bmp_path, loaded_rgba, lw, lh));
    assert(lw == 16 && lh == 16 && loaded_rgba.len == 256);
    // Little-endian RGBA8 bytes [0xE0, 0x50, 0x20, 0xFF] == 0xFF2050E0.
    assert(loaded_rgba[0] == 0xFF2050E0);

    let quad: win32::D3dTexVertex[4] = [
        win32::D3dTexVertex { x: -1.0, y:  1.0, z: 0.0, u: 0.0, v: 0.0 },
        win32::D3dTexVertex { x:  1.0, y:  1.0, z: 0.0, u: 1.0, v: 0.0 },
        win32::D3dTexVertex { x:  1.0, y: -1.0, z: 0.0, u: 1.0, v: 1.0 },
        win32::D3dTexVertex { x: -1.0, y: -1.0, z: 0.0, u: 0.0, v: 1.0 },
    ];
    let indices: u32[6] = [0, 1, 2, 0, 2, 3];
    // Updated texture: RGBA green (R=0x20, G=0xD0, B=0x30, A=0xFF) -> 0xFF30D020.
    var green_rgba: u32[256] = [0xFF30D020; 256];

    // 2. D3D11 Texture2D + IndexBuffer + DrawIndexed readback verification.
    {
        let win = win32::create_window("win32-goose d3d11 tex test", 128, 128);
        assert(win.is_valid());
        defer win.destroy();

        let dev = win32::d3d11_create(win, false);
        assert(dev.is_valid());
        defer dev.destroy();

        let hlsl: const u8[:] = "Texture2D tex0 : register(t0);\nSamplerState samp0 : register(s0);\nstruct VSIn { float3 pos : POSITION; float2 uv : TEXCOORD; float4 col : COLOR; };\nstruct PSIn { float4 pos : SV_POSITION; float2 uv : TEXCOORD; float4 col : COLOR; };\nPSIn vs_main(VSIn i) { PSIn o; o.pos = float4(i.pos, 1.0); o.uv = i.uv; o.col = i.col; return o; }\nfloat4 ps_main(PSIn i) : SV_TARGET { return tex0.Sample(samp0, i.uv) * i.col; }\n";

        var err: u8[>..] = [];
        let pipe = dev.create_pipeline_textured(hlsl, err);
        assert(pipe.is_valid());
        defer pipe.destroy();

        let vb = dev.create_tex_vertex_buffer(quad);
        let ib = dev.create_index_buffer(indices);
        let tex = dev.create_texture_rgba(16, 16, loaded_rgba);
        assert(vb.is_valid() && ib.is_valid() && tex.is_valid());
        defer vb.destroy();
        defer ib.destroy();
        defer tex.destroy();

        dev.begin_frame(0.0, 0.0, 0.0, 1.0);
        dev.bind_pipeline(pipe);
        dev.bind_tex_vertex_buffer(vb);
        dev.bind_index_buffer(ib);
        dev.bind_texture(0, tex);
        dev.draw_indexed(6);

        var px: u32 = 0;
        assert(dev.readback_pixel(64, 64, px));
        let r = px & 0xFF;
        let g = (px >> 8) & 0xFF;
        let b = (px >> 16) & 0xFF;
        assert(r >= 210 && g >= 65 && g <= 95 && b >= 20 && b <= 45);
        assert(dev.end_frame());

        // Dynamic texture update verification.
        assert(dev.update_texture_rgba(tex, green_rgba));
        dev.begin_frame(0.0, 0.0, 0.0, 1.0);
        dev.bind_pipeline(pipe);
        dev.bind_tex_vertex_buffer(vb);
        dev.bind_index_buffer(ib);
        dev.bind_texture(0, tex);
        dev.draw_indexed(6);
        assert(dev.readback_pixel(64, 64, px));
        let g2 = (px >> 8) & 0xFF;
        assert(g2 >= 195);
        assert(dev.end_frame());
    }

    // 3. OpenGL 3.3 Core Texture2D + Indexed Mesh (EBO) readback verification.
    {
        let win = win32::create_window("win32-goose gl tex test", 128, 128);
        assert(win.is_valid());
        defer win.destroy();

        let gl = win32::gl_create(win, false);
        if !gl.is_valid() {
            print("[SKIP] OpenGL texture test unavailable on this machine");
        } else {
        defer gl.destroy();

        let vs_src: const u8[:] = "#version 330 core\nlayout(location=0) in vec3 a_pos;\nlayout(location=1) in vec2 a_uv;\nlayout(location=2) in vec4 a_col;\nout vec2 v_uv;\nout vec4 v_col;\nvoid main() { gl_Position = vec4(a_pos, 1.0); v_uv = a_uv; v_col = a_col; }\n";
        let fs_src: const u8[:] = "#version 330 core\nuniform sampler2D u_tex;\nin vec2 v_uv;\nin vec4 v_col;\nout vec4 o_col;\nvoid main() { o_col = texture(u_tex, v_uv) * v_col; }\n";

        var err: u8[>..] = [];
        let prog = gl.create_program(vs_src, fs_src, err);
        assert(prog.is_valid());
        defer prog.destroy();

        let mesh = gl.create_indexed_mesh(quad, indices);
        let tex = gl.create_texture_rgba(16, 16, loaded_rgba);
        assert(mesh.is_valid() && tex.is_valid());
        defer mesh.destroy();
        defer tex.destroy();

        gl.begin_frame(0.0, 0.0, 0.0, 1.0);
        gl.use_program(prog);
        prog.set_uniform_i32("u_tex", 0);
        gl.bind_texture(0, tex);
        gl.bind_mesh(mesh);
        gl.draw_indexed(6);

        var px: u32 = 0;
        assert(gl.readback_pixel(64, 64, px));
        let r = px & 0xFF;
        let g = (px >> 8) & 0xFF;
        let b = (px >> 16) & 0xFF;
        assert(r >= 210 && g >= 65 && g <= 95 && b >= 20 && b <= 45);

        assert(gl.update_texture_rgba(tex, green_rgba));
        gl.begin_frame(0.0, 0.0, 0.0, 1.0);
        gl.use_program(prog);
        prog.set_uniform_i32("u_tex", 0);
        gl.bind_texture(0, tex);
        gl.bind_mesh(mesh);
        gl.draw_indexed(6);
        assert(gl.readback_pixel(64, 64, px));
        let g2 = (px >> 8) & 0xFF;
        assert(g2 >= 195);
        assert(gl.end_frame());
        }
    }

    print("[OK] WIC (PNG/BMP save/load) + D3D11 (+ OpenGL 3.3 Texture2D when available)");
}

fn test_cursor_fullscreen_raw_input() {
    let win = win32::create_window("win32-goose input test", 320, 240);
    assert(win.is_valid());
    defer win.destroy();

    assert(win32::set_system_cursor(win32::IDC_ARROW));
    assert(win.enable_raw_mouse(true));
    assert(win.enable_raw_mouse(false));

    assert(win.set_borderless_fullscreen(true));
    assert(win.set_borderless_fullscreen(false));

    assert(win32::unclip_cursor());
    let _ = win32::foreground_window();
    let _ = win.set_capture();
    let _ = win32::release_capture();

    print("[OK] cursor, borderless fullscreen, mouse capture & raw mouse input");
}

fn test_bugfix_regressions() {
    // 1. UTF-8 / UTF-16 invalid sequences: overlong 4-byte UTF-8 and lone surrogates -> U+FFFD.
    let overlong4: u8[4] = [0xF0, 0x80, 0x80, 0x80];
    let w_over = win32::utf8_to_utf16z(overlong4);
    assert(w_over.len == 5 && w_over[0] == 0xFFFD && w_over[4] == 0);

    let lone_hi: u16[1] = [0xD800];
    let u_hi = win32::utf16_to_utf8(lone_hi);
    assert(u_hi.len == 3 && u_hi[0] == 0xEF && u_hi[1] == 0xBF && u_hi[2] == 0xBD);

    let lone_lo: u16[1] = [0xDC00];
    let u_lo = win32::utf16_to_utf8(lone_lo);
    assert(u_lo.len == 3 && u_lo[0] == 0xEF && u_lo[1] == 0xBF && u_lo[2] == 0xBD);

    // 2. 64-bit HKEY_* constants are sign-extended per winreg.h.
    assert(win32::HKEY_CURRENT_USER == 0xFFFFFFFF80000001);

    // 3. run_process_capture must respect timeout_ms even when child keeps stdout open.
    {
        var out: u8[>..] = [];
        var code: u32 = 0;
        let t0 = win32::tick_count_ms();
        let ok = win32::run_process_capture("cmd.exe /c ping -n 6 127.0.0.1", out, code, 150);
        let elapsed = win32::tick_count_ms() - t0;
        assert(!ok);
        assert(elapsed < 2500);
    }

    // 4. file_map_open must reject INVALID_HANDLE_VALUE (must not create pagefile mapping).
    {
        let bad_f = win32::Hfile { raw: win32::INVALID_HANDLE_VALUE };
        let bad_mm = win32::file_map_open(bad_f, true, 4096);
        assert(!bad_mm.is_valid());
    }

    // 5. Empty REG_SZ registry string round-trip.
    {
        var subkey: u8[>..] = [];
        format(subkey, "Software\\Win32GooseRegEmpty_", win32::GetCurrentProcessId());
        defer win32::reg_delete_key(win32::HKEY_CURRENT_USER, subkey);
        let k = win32::reg_create_key(win32::HKEY_CURRENT_USER, subkey);
        assert(k.is_valid());
        defer k.close();
        assert(k.set_string("Empty", ""));
        var got: u8[>..] = [];
        assert(k.get_string("Empty", got) && got.len == 0);
    }

    // 6. WSAPoll on closed socket must report error (< 0), not ready (> 0).
    {
        let s = win32::udp_bind("127.0.0.1", 0);
        assert(s.is_valid());
        let raw_s = s;
        assert(s.close());
        assert(raw_s.poll_readable(0) < 0);
    }

    // 7. play_wav_bytes rejects truncated / non-RIFF buffers safely.
    {
        let tiny: u8[8] = [0x52, 0x49, 0x46, 0x46, 0xFF, 0xFF, 0x00, 0x00];
        assert(!win32::play_wav_bytes(tiny, false));
        assert(!win32::play_wav_bytes(tiny, true));
    }

    // 8. DIB helpers guard against out-of-bounds dimensions and large radius overflow.
    {
        var px: u32[16] = [0; 16];
        win32::fill_pixel_rect(px, 100, 100, -10, -10, 200, 200, 0xFFFFFFFF);
        win32::fill_pixel_circle(px, 4, 4, 2, 2, 100000, 0xFF112233);
        assert(px[0] == 0xFF112233);
    }

    // 9. D3D11 partial update of a non-dynamic (DEFAULT) vertex buffer + multiple fullscreen windows.
    {
        let w1 = win32::create_window("win32-goose reg1", 128, 128);
        let w2 = win32::create_window("win32-goose reg2", 128, 128);
        assert(w1.is_valid() && w2.is_valid());
        assert(w1.set_borderless_fullscreen(true));
        assert(w2.set_borderless_fullscreen(true));
        assert(w1.set_borderless_fullscreen(false));
        assert(w2.set_borderless_fullscreen(false));

        let dev = win32::d3d11_create(w1, false);
        assert(dev.is_valid());
        let v3: win32::D3dVertex[3] = [
            win32::D3dVertex { x: 0.0, y: 0.0, z: 0.0 },
            win32::D3dVertex { x: 1.0, y: 0.0, z: 0.0 },
            win32::D3dVertex { x: 0.0, y: 1.0, z: 0.0 },
        ];
        let vb = dev.create_vertex_buffer(v3, false);
        assert(vb.is_valid());
        let v1: win32::D3dVertex[1] = [win32::D3dVertex { x: 0.5, y: 0.5, z: 0.0 }];
        assert(dev.update_vertex_buffer(vb, v1));
        vb.destroy();
        dev.destroy();

        let sb = w1.create_statusbar(301, "ok");
        assert(sb.is_valid());
        assert(!sb.statusbar_set_text("bad", 256));

        w1.destroy();
        w2.destroy();
    }

    print("[OK] bugfix regressions (utf16, timeout, filemap, reg, poll, wav, dib, d3d11, fullscreen)");
}

fn test_gl2d_sdf_and_text_atlas() {
    let win = win32::create_window("win32-goose gl2d test", 240, 160);
    assert(win.is_valid());
    defer win.destroy();

    let g = win32::gl2d_create(win, false);
    if !g.is_valid() {
        print("[SKIP] GL2D OpenGL context unavailable on this machine");
        return;
    }
    defer g.destroy();

    let f = g.create_font("Segoe UI", 16.0, 600, false);
    assert(f.is_valid());
    defer f.destroy();

    g.begin_draw(win32::colorf_rgb(16, 18, 24, 1.0));
    g.fill_rounded_rect(12.0, 12.0, 100.0, 60.0, 8.0, win32::colorf_rgb(76, 194, 255, 1.0));
    g.fill_ellipse(170.0, 42.0, 24.0, 24.0, win32::colorf_rgb(34, 211, 238, 1.0));
    g.draw_line(12.0, 90.0, 220.0, 90.0, win32::colorf_rgb(139, 92, 246, 1.0), 2.0);
    g.push_clip(12.0, 98.0, 200.0, 40.0);
    g.draw_text("日本語テスト GL2D", f, 14.0, 100.0, 196.0, 32.0, win32::GL2D_ALIGN_START, win32::GL2D_ALIGN_CENTER, win32::colorf_rgb(245, 245, 245, 1.0));
    g.pop_clip();

    var px: u32 = 0;
    assert(g.readback_pixel(40, 40, px));
    let r = px & 0xFF;
    let gch = (px >> 8) & 0xFF;
    let b = (px >> 16) & 0xFF;
    assert(r <= 85 && gch >= 185 && b >= 245);
    assert(g.end_draw());

    print("[OK] OpenGL 3.3 Core 2D SDF + GPU VRAM text atlas (win32_gl2d)");
}

fn test_resize_viewport_and_min_size() {
    // 1. Direct2D automatic client-rect sync & min client size via WM_GETMINMAXINFO
    {
        let win = win32::create_window("win32-goose d2d resize test", 200, 140, win32::WS_OVERLAPPEDWINDOW);
        assert(win.is_valid());
        defer win.destroy();

        let d2d = win32::d2d_create(win, false);
        assert(d2d.is_valid());
        defer d2d.destroy();

        let rc0 = win.client_rect();
        let pw0, ph0 = d2d.pixel_size();
        assert(pw0 == rc0.width() && ph0 == rc0.height());

        let wrc = win.window_rect();
        assert(win.move(wrc.left, wrc.top, wrc.width() + 140, wrc.height() + 90, false));
        let rc1 = win.client_rect();
        assert(rc1.width() >= rc0.width() + 100 && rc1.height() >= rc0.height() + 60);

        // begin_draw must auto-sync D2D surface to new HWND client rect without explicit resize()
        d2d.begin_draw();
        d2d.clear(win32::colorf_rgb(16, 20, 30));
        d2d.fill_rect(rc1.width() - 40.0, rc1.height() - 40.0, 32.0, 32.0, win32::colorf_rgb(76, 194, 255));
        assert(d2d.end_draw());
        let pw1, ph1 = d2d.pixel_size();
        assert(pw1 == rc1.width() && ph1 == rc1.height());

        // Explicit resize + pixel_size verification
        assert(d2d.resize(180, 120));
        let pw2, ph2 = d2d.pixel_size();
        assert(pw2 == 180 && ph2 == 120);

        // Min client size enforced on MoveWindow / WM_GETMINMAXINFO
        assert(win.set_min_size(320, 240));
        assert(win.move(wrc.left, wrc.top, 120, 100, false));
        let rc_min = win.client_rect();
        assert(rc_min.width() >= 320 && rc_min.height() >= 240);

        assert(win.set_min_size(0, 0));
        assert(win.move(wrc.left, wrc.top, 220, 160, false));
        let rc_clr = win.client_rect();
        assert(rc_clr.width() < 320 && rc_clr.height() < 240);
    }

    // 2. OpenGL GL2D expanded viewport rendering verification
    {
        let win = win32::create_window("win32-goose gl2d resize test", 160, 120, win32::WS_OVERLAPPEDWINDOW);
        assert(win.is_valid());
        defer win.destroy();

        let g = win32::gl2d_create(win, false);
        if !g.is_valid() {
            print("[SKIP] GL2D resize test unavailable on this machine");
        } else {
        defer g.destroy();

        let wrc = win.window_rect();
        assert(win.move(wrc.left, wrc.top, wrc.width() + 180, wrc.height() + 140, false));
        let rc1 = win.client_rect();
        assert(rc1.width() >= 300 && rc1.height() >= 220);

        assert(g.resize(rc1.width(), rc1.height()));
        g.begin_draw(win32::colorf_rgb(10, 12, 18, 1.0));
        g.fill_rect(rc1.width() - 60.0, rc1.height() - 60.0, 50.0, 50.0, win32::colorf_rgb(34, 211, 238, 1.0));

        var px: u32 = 0;
        assert(g.readback_pixel(rc1.width() - 35, rc1.height() - 35, px));
        let rch = px & 0xFF;
        let gch = (px >> 8) & 0xFF;
        let bch = (px >> 16) & 0xFF;
        assert(rch <= 45 && gch >= 200 && bch >= 225);
        assert(g.end_draw());
        }
    }

    print("[OK] Direct2D/GL2D resize viewport sync & WM_GETMINMAXINFO min client size");
}

// Ensures every interactive/file-backed shim symbol resolves and links under both JIT and AOT.
fn verify_dialog_linkage(run_ui: bool) {
    guard run_ui;
    var buf: u8[>..] = [];
    var col: u32 = 0;
    win32::open_file_dialog(buf);
    win32::save_file_dialog(buf);
    win32::browse_folder_dialog(buf);
    win32::choose_color_dialog(col);
    win32::input_box(buf);
    win32::shell_open("https://example.com");
    win32::xinput_set_vibration(0, 0, 0);
    win32::play_sound_file("dummy.wav", false);
    win32::play_sound_stop();
    var px: u32[4] = [0; 4];
    var ts: i64 = 0;
    let v = win32::Hvideo {};
    v.read_frame_rgb32(px, ts);
    v.seek_100ns(0);
    v.close();
}

fn pump_until_webview_events(win: win32::Hwnd, timeout_ms: u64, out_ev: win32::WebViewEvent&, out_s1: u8[>..]&, out_s2: u8[>..]&) -> bool {
    let start = win32::tick_count_ms();
    var ev = win32::Event {};
    while win32::tick_count_ms() - start < timeout_ms {
        while win32::poll_event(ev) {
            let _ = ev.hwnd;
        }
        if win32::webview_poll_event(out_ev, out_s1, out_s2) {
            return true;
        }
        win32::Sleep(10);
    }
    return false;
}

fn test_webview() {
    let avail = win32::webview_is_available();
    if !avail {
        print("[SKIP] WebView2 Runtime not installed on this machine");
        return;
    }
    let ver = win32::webview_runtime_version();
    assert(ver.len > 0);

    let win = win32::create_window("win32-goose webview test", 640, 420, win32::WS_OVERLAPPEDWINDOW);
    assert(win.is_valid());
    defer win.destroy();

    let tmp_root = win32::temp_dir();
    let pid = win32::GetCurrentProcessId();
    var vhost_dir: u8[>..] = [];
    format(vhost_dir, tmp_root, "w32_wv_vhost_", pid);
    win32::create_directory(vhost_dir);
    var vhost_file: u8[>..] = [];
    format(vhost_file, vhost_dir, "\\index.html");
    let vhtml = "<!doctype html><html><head><title>VHostTitle</title></head><body><div id='v'>ok</div></body></html>";
    assert(win32::write_file_bytes(vhost_file, vhtml));
    defer win32::remove_directory(vhost_dir);
    defer win32::delete_file(vhost_file);

    var udf_dir: u8[>..] = [];
    format(udf_dir, tmp_root, "w32_wv_udf_", pid);

    let wv = win32::webview_create(win, 0, 0, 640, 420, udf_dir);
    assert(wv.is_valid());
    defer wv.destroy();
    assert(wv.host_hwnd().is_valid());

    assert(wv.set_background_color(18, 20, 28, 255));
    assert(wv.set_color_scheme(win32::WV_SCHEME_DARK));
    assert(wv.set_zoom(1.25));
    assert(wv.add_init_script("window.__gooseInit = 7;"));
    assert(wv.set_virtual_host_mapping("goose-test.local", vhost_dir, win32::WV_HOST_ALLOW));

    let html = "<!doctype html><html><head><title>TestTitle</title></head><body><script>window.chrome.webview.addEventListener('message', e => { window.__lastFromGoose = e.data; window.chrome.webview.postMessage('echo:' + e.data); }); window.chrome.webview.postMessage('hello-goose');</script></body></html>";
    assert(wv.set_html(html));

    var wve = win32::WebViewEvent {};
    var s1: u8[>..] = [];
    var s2: u8[>..] = [];
    var got_ready = false;
    var got_nav_done = false;
    var got_title = false;
    var got_hello = false;
    var got_echo = false;
    var got_eval = false;
    var eval_req: u64 = 0;

    let deadline = win32::tick_count_ms() + 12000;
    while win32::tick_count_ms() < deadline && !(got_ready && got_nav_done && got_title && got_hello && got_echo && got_eval) {
        if !pump_until_webview_events(win, 100, wve, s1, s2) {
            continue;
        }
        if wve.webview_id != wv.id { continue; }
        if wve.kind == win32::WV_EV_INIT_FAILED {
            print("WebView2 init failed hr=", wve.int_val, " msg=", s1);
            assert(false);
        } else if wve.kind == win32::WV_EV_READY {
            got_ready = true;
            assert(wv.is_ready());
        } else if wve.kind == win32::WV_EV_NAV_COMPLETED {
            assert(wve.flag_a);
            got_nav_done = true;
            eval_req = wv.eval_js("21 * 2 + (window.__gooseInit || 0)");
            assert(eval_req != 0);
            assert(wv.post_message_string("ping-from-goose"));
        } else if wve.kind == win32::WV_EV_TITLE_CHANGED {
            if s1 == "TestTitle" { got_title = true; }
        } else if wve.kind == win32::WV_EV_WEB_MESSAGE {
            if s1 == "hello-goose" { got_hello = true; }
            else if s1 == "echo:ping-from-goose" { got_echo = true; }
        } else if wve.kind == win32::WV_EV_SCRIPT_RESULT {
            if wve.req_id == eval_req {
                assert(wve.flag_a);
                assert(s1 == "49");
                got_eval = true;
            }
        }
    }

    assert(got_ready && got_nav_done && got_title && got_hello && got_echo && got_eval);
    assert(wv.title() == "TestTitle");
    assert(wv.zoom() > 1.2 && wv.zoom() < 1.3);

    // Virtual host navigation check.
    var got_vhost_title = false;
    assert(wv.navigate("https://goose-test.local/index.html"));
    let v_deadline = win32::tick_count_ms() + 8000;
    while win32::tick_count_ms() < v_deadline && !got_vhost_title {
        if pump_until_webview_events(win, 100, wve, s1, s2) {
            if wve.webview_id == wv.id && wve.kind == win32::WV_EV_TITLE_CHANGED && s1 == "VHostTitle" {
                got_vhost_title = true;
            }
        }
    }
    assert(got_vhost_title);

    // Clipping & visibility sync check.
    wv.set_bounds_clipped(10, 10, 400, 300, 20, 20, 200, 150);
    wv.set_visible(false);
    wv.set_visible(true);
    wv.notify_parent_pos_changed();

    // Native mute & audio playing state (ICoreWebView2_8).
    assert(!wv.is_muted());
    assert(wv.set_muted(true));
    assert(wv.is_muted());
    assert(wv.set_muted(false));
    assert(!wv.is_muted());
    let _playing = wv.is_playing_audio();

    print("[OK] WebView2 (runtime=", ver, ", eval=49, JS<->Goose bridge, vhost, clipped bounds, mute)");
}

fn test_icons_alpha_images_and_async_http() {
    // 1. WIC in-memory decode + resize + EXE icon extraction ("notepad.exe").
    let tmp = win32::temp_dir();
    var png_path: u8[>..] = [];
    format(png_path, tmp, "win32_goose_mem_", win32::GetCurrentProcessId(), ".png");
    defer win32::delete_file(png_path);

    // 16x16 semi-transparent blue-ish BGRA image (A=0xC0, R=0x20, G=0x80, B=0xF0) -> 0xC02080F0.
    var src_bgra: u32[256] = [0xC02080F0; 256];
    assert(win32::image_save_png(png_path, src_bgra, 16, 16));

    var raw_png: u8[>..] = [];
    assert(win32::read_file_bytes(png_path, raw_png));
    assert(raw_png.len > 16);

    var dec_bgra: u32[>..] = [];
    var dw: i32 = 0;
    var dh: i32 = 0;
    assert(win32::image_load_bgra_mem(raw_png, dec_bgra, dw, dh));
    assert(dw == 16 && dh == 16 && dec_bgra.len == 256 && dec_bgra[0] == 0xC02080F0);

    var resized: u32[>..] = [];
    assert(win32::image_resize_bgra(dec_bgra, 16, 16, 32, 32, resized));
    assert(resized.len == 1024);
    let rpx = resized[512];
    let ra = ((rpx >> 24) & 0xFF) as! i32;
    let rr = ((rpx >> 16) & 0xFF) as! i32;
    let rg = ((rpx >> 8) & 0xFF) as! i32;
    let rb = (rpx & 0xFF) as! i32;
    assert(ra >= 0xBE && ra <= 0xC2 && rr >= 0x1E && rr <= 0x22 && rg >= 0x7E && rg <= 0x82 && rb >= 0xEE && rb <= 0xF2);

    var exe_px: u32[>..] = [];
    var ew: i32 = 0;
    var eh: i32 = 0;
    assert(win32::extract_file_icon_bgra("notepad.exe", 64, exe_px, ew, eh));
    assert(ew >= 16 && eh >= 16 && exe_px.len == (ew as i64) * eh);

    var bad_px: u32[>..] = [];
    var bw: i32 = 0;
    var bh: i32 = 0;
    assert(!win32::extract_file_icon_bgra("C:\\__nonexistent_yulauncher_test__.exe", 64, bad_px, bw, bh));

    // 2. Software GDI alpha-blended image draw.
    {
        let win = win32::create_window("win32-goose gdi img test", 96, 96);
        assert(win.is_valid());
        defer win.destroy();

        let gimg = win32::gdi_create_image(32, 32, resized);
        assert(gimg.is_valid());
        defer gimg.destroy();

        var rc = win32::Rect {};
        let dc = win.begin_paint(rc);
        assert(dc.is_valid());
        assert(dc.draw_image(gimg, 16, 16, 48, 48, 1.0));
        win.end_paint();
    }

    // 3. Direct2D bitmap create & draw.
    {
        let win = win32::create_window("win32-goose d2d bmp test", 96, 96);
        assert(win.is_valid());
        defer win.destroy();

        let d2d = win32::d2d_create(win, false);
        assert(d2d.is_valid());
        defer d2d.destroy();

        let bmp = d2d.create_bitmap(32, 32, resized);
        assert(bmp.is_valid());
        defer bmp.destroy();

        d2d.begin_draw();
        d2d.clear(win32::colorf(0.1, 0.1, 0.1, 1.0));
        d2d.draw_bitmap(bmp, 16.0, 16.0, 48.0, 48.0, 1.0);
        assert(d2d.end_draw());
    }

    // 4. OpenGL 3.3 gl2d image create, draw & readback verification.
    {
        let win = win32::create_window("win32-goose gl2d img test", 96, 96);
        assert(win.is_valid());
        defer win.destroy();

        let gl2d = win32::gl2d_create(win, false);
        if !gl2d.is_valid() {
            print("[SKIP] GL2D image test unavailable on this machine");
        } else {
        defer gl2d.destroy();

        // Opaque orange BGRA: A=0xFF, R=0xF0, G=0x70, B=0x10 -> 0xFFF07010.
        var orange_bgra: u32[64] = [0xFFF07010; 64];
        let gimg = gl2d.create_image(8, 8, orange_bgra);
        assert(gimg.is_valid());
        defer gimg.destroy();

        gl2d.begin_draw(win32::colorf(0.0, 0.0, 0.0, 1.0));
        gl2d.draw_image(gimg, 16.0, 16.0, 64.0, 64.0, 1.0);
        var px: u32 = 0;
        assert(gl2d.readback_pixel(48, 48, px));
        let r = px & 0xFF;
        let g = (px >> 8) & 0xFF;
        let b = (px >> 16) & 0xFF;
        assert(r >= 225 && g >= 95 && g <= 130 && b <= 30);
        assert(gl2d.end_draw());
        }
    }

    // 5. Background non-blocking WinHTTP GET against local loopback TCP server.
    {
        assert(win32::net_init());
        let srv = win32::tcp_listen("127.0.0.1", 0);
        assert(srv.is_valid());
        defer srv.close();
        let port = srv.local_port();
        assert(port != 0);

        let notify_win = win32::create_window("win32-goose async http notify", 64, 64);
        assert(notify_win.is_valid());
        defer notify_win.destroy();

        var url: u8[>..] = [];
        format(url, "http://127.0.0.1:", port, "/icon.png");
        let rid = win32::http_get_async(url, "", 65536, 4000, notify_win);
        assert(rid > 0);

        // Wait for the worker thread to connect and serve the PNG bytes.
        assert(srv.poll_readable(3000) > 0);
        let cli = srv.accept();
        assert(cli.is_valid());
        var req_buf: u8[1024] = [0; 1024];
        let _rn = cli.recv(req_buf);
        var resp: u8[>..] = [];
        format(
            resp,
            "HTTP/1.1 200 OK\r\nContent-Type: image/png\r\nContent-Length: ",
            raw_png.len,
            "\r\nConnection: close\r\n\r\n"
        );
        resp.append(raw_png);
        assert(cli.send_all(resp));
        cli.shutdown();
        cli.close();

        var meta = win32::HttpAsyncMeta {};
        var got_body: u8[>..] = [];
        var got_ct: u8[>..] = [];
        var got_url: u8[>..] = [];
        var polled = false;
        let deadline = win32::tick_count_ms() + 4000;
        while win32::tick_count_ms() < deadline && !polled {
            var ev = win32::Event {};
            while win32::poll_event(ev) {}
            if win32::http_poll_async(meta, got_body, got_ct, got_url) {
                polled = true;
                break;
            }
            win32::Sleep(10);
        }
        assert(polled && meta.req_id == rid && meta.ok && !meta.truncated && meta.status == 200);
        assert(got_body.len == raw_png.len);
        assert(got_ct == "image/png");
        assert(got_url == url);
        win32::http_cancel_all_async();
    }

    print("[OK] WIC mem/resize, EXE icon extraction (", ew, "x", eh, "), D2D/GL2D/GDI alpha images & async WinHTTP");
}

// --- async_io lane tests (merged from test/win32_async_io_test.goose) ---
fn test_async_io() {
    // --- IOCP post/get roundtrip (plus a timeout check first) ---
    let port = win32::create_iocp(0);
    assert(port.is_valid());

    var t_key: u64 = 0;
    var t_bytes: u32 = 0;
    var t_id: u64 = 0;
    assert(!port.iocp_get(20, t_key, t_bytes, t_id)); // timeout: empty queue

    assert(port.iocp_post(0x1122334455667788, 4242, 0xCAFEBABE));
    var key: u64 = 0;
    var nbytes: u32 = 0;
    var oid: u64 = 0;
    assert(port.iocp_get(1000, key, nbytes, oid));
    assert(key == 0x1122334455667788);
    assert(nbytes == 4242);
    assert(oid == 0xCAFEBABE);
    assert(port.close());
    print("[OK] IOCP post/get roundtrip");

    // --- Sleeper thread: join + exit code == delay ---
    let th, tid = win32::create_sleeper_thread(25);
    assert(th.is_valid());
    assert(tid != 0);
    assert(th.wait() == win32::WAIT_OBJECT_0);
    var code: u32 = 0;
    assert(th.thread_exit_code(code));
    assert(code == 25);
    assert(th.close());
    print("[OK] sleeper thread join + exit code (tid=", tid, ")");

    // --- Overlapped async file write/read roundtrip ---
    let tmp = win32::temp_dir();
    assert(tmp.len > 0);
    var dir: u8[>..] = [];
    format(dir, tmp, "win32_goose_aio_test_", win32::GetCurrentProcessId());
    if !win32::dir_exists(dir) {
        assert(win32::create_directory(dir));
    }
    var path: u8[>..] = [];
    format(path, dir, "\\async_io.bin");

    let f = win32::create_file_async(path);
    assert(f.is_valid());
    var written: u32 = 0;
    assert(f.async_write(0, "async-io", written));
    assert(written == 8);

    var rbuf: u8[64] = [0; 64];
    var got: u32 = 0;
    assert(f.async_read(0, rbuf, got));
    assert(got == 8);
    assert(rbuf[..(got as i64)] == "async-io");
    assert(f.close());

    assert(win32::delete_file(path));
    assert(win32::remove_directory(dir));
    print("[OK] overlapped async file write/read roundtrip");

}

// --- process_sec lane tests (merged from test/win32_process_sec_test.goose) ---
fn test_process_memory() {
    let pid = win32::GetCurrentProcessId();
    let proc = win32::open_process(
        win32::PROCESS_VM_READ | win32::PROCESS_VM_WRITE | win32::PROCESS_VM_OPERATION | win32::PROCESS_QUERY_INFORMATION,
        pid
    );
    if !proc.is_valid() {
        print("[SKIP] process_sec open current process failed");
        return;
    }
    defer proc.close();

    let mem = win32::virtual_alloc(4096);
    if mem == 0 {
        print("[SKIP] process_sec virtual_alloc failed, skipping remote memory part");
        return;
    }
    defer win32::virtual_free(mem);

    let pattern: u8[16] = [
        0x47, 0x4F, 0x4F, 0x53, 0x45, 0x50, 0x53, 0x21,
        0x57, 0x49, 0x4E, 0x33, 0x32, 0x00, 0xFF, 0x7F,
    ];
    var written: u32 = 0;
    assert(proc.write_process_memory(mem, pattern, written));
    assert(written == 16);

    var back: u8[16] = [0; 16];
    var readback: u32 = 0;
    assert(proc.read_process_memory(mem, back, readback));
    assert(readback == 16);
    for i in pattern.len {
        assert(back[i] == pattern[i]);
    }
    print("[OK] process_sec ReadProcessMemory/WriteProcessMemory roundtrip");
}

fn test_token_elevation_and_privilege() {
    let pid = win32::GetCurrentProcessId();
    let proc = win32::open_process(win32::PROCESS_QUERY_INFORMATION, pid);
    if !proc.is_valid() {
        print("[SKIP] process_sec open own process for token failed");
        return;
    }
    defer proc.close();

    let tok = win32::open_process_token(proc);
    if !tok.is_valid() {
        print("[SKIP] process_sec open own token failed");
        return;
    }
    defer tok.close();

    var elevated = false;
    // Assert only that the query call succeeds, never the elevation value.
    assert(win32::token_is_elevated(tok, elevated));
    if elevated {
        print("[OK] process_sec token_is_elevated call ok (elevated=true)");
    } else {
        print("[OK] process_sec token_is_elevated call ok (elevated=false)");
    }

    // SeDebugPrivilege may not be assigned to the CI runner token; the call
    // must return a result code (0 ok, 1 lookup failed, 2 not assigned),
    // but enabling it is not asserted.
    let code = win32::enable_token_privilege(tok, "SeDebugPrivilege", true);
    assert(code >= 0 && code <= 2);
    print("[OK] process_sec enable_token_privilege returned code ", code);
}

fn test_job_object() {
    let pid = win32::GetCurrentProcessId();
    var jname: u8[>..] = [];
    format(jname, "Local\\Win32GooseJob_", pid);
    let job = win32::create_job_object(jname);
    if !job.is_valid() {
        print("[SKIP] process_sec create job object failed");
        return;
    }
    defer job.close();

    // A large limit: a guardrail, far above this test process's footprint.
    assert(win32::set_job_memory_limit(job, 0x400000000));

    // Assigning the current process is best-effort only: the CI runner may
    // already belong to another job, so the result is reported, not asserted.
    let proc = win32::open_process(win32::PROCESS_SET_QUOTA | win32::PROCESS_QUERY_INFORMATION, pid);
    if proc.is_valid() {
        if win32::assign_process_to_job(job, proc) {
            print("[OK] process_sec assign current process to job ok");
        } else {
            print("[SKIP] process_sec assign current process to job failed (may already be in a job)");
        }
        proc.close();
    } else {
        print("[SKIP] process_sec open own process for job assignment failed");
    }
    print("[OK] process_sec job object create + set memory limit");
}

fn test_file_owner_and_sd_size() {
    var owner: u8[>..] = [];
    if win32::get_file_owner("C:\\Windows\\explorer.exe", owner) && owner.len > 0 {
        print("[OK] process_sec get_file_owner explorer.exe -> ", owner);
    } else {
        print("[SKIP] process_sec get_file_owner on C:\\Windows\\explorer.exe failed");
    }

    var sz: u32 = 0;
    if win32::get_security_descriptor_size("C:\\Windows\\explorer.exe", sz) {
        assert(sz > 0);
        print("[OK] process_sec security descriptor size = ", sz);
    } else {
        print("[SKIP] process_sec get_security_descriptor_size on explorer.exe failed");
    }
}

fn test_debug_attach_detach() {
    let pid = win32::GetCurrentProcessId();
    if !win32::debug_active_process(pid) {
        // Attaching a debugger (even to self) needs SeDebugPrivilege on
        // many CI runners, so a failure is a skip, never a hard assert.
        print("[SKIP] process_sec debug attach to own pid failed (lacking SeDebugPrivilege?)");
        return;
    }
    var ev = win32::DebugEventInfo {};
    if win32::wait_debug_event(100, ev) {
        print("[OK] process_sec wait_debug_event code=", ev.code, " pid=", ev.pid, " tid=", ev.tid);
    } else {
        print("[OK] process_sec debug attached (no initial event within 100ms)");
    }
    assert(win32::debug_stop_process(pid));
    print("[OK] process_sec debug attach/detach");
}


// --- system_admin lane tests (merged from test/win32_system_admin_test.goose) ---
fn test_locale_and_timezone() {
    let lang = win32::user_lang_id();
    assert(lang != 0);

    var english: u8[>..] = [];
    if win32::get_locale_english_language(win32::ADM_LOCID_USER_DEFAULT, english) {
        assert(english.len > 0);
        print("[OK] locale english language");
    } else {
        print("[SKIP] locale english language unavailable");
    }

    var named: u8[>..] = [];
    if win32::get_locale_string(win32::ADM_LOCID_USER_DEFAULT, 0x0002, named) {
        print("[OK] locale string raw call");
    } else {
        print("[SKIP] locale string raw call unavailable");
    }

    var bias: i32 = 0;
    if win32::get_timezone_bias(bias) {
        print("[OK] timezone bias (", bias, " minutes)");
    } else {
        print("[SKIP] timezone bias unavailable");
    }

    var tz_name: u8[>..] = [];
    if win32::get_timezone_standard_name(tz_name) {
        assert(tz_name.len > 0);
        print("[OK] timezone standard name");
    } else {
        print("[SKIP] timezone standard name unavailable");
    }
}

fn test_file_version() {
    var major: u32 = 0;
    var minor: u32 = 0;
    var build: u32 = 0;
    var revision: u32 = 0;
    if win32::get_file_version("C:\\Windows\\System32\\kernel32.dll", major, minor, build, revision) {
        assert(major > 0);
        print("[OK] file version kernel32.dll (", major, ".", minor, ".", build, ".", revision, ")");
    } else {
        print("[SKIP] file version unavailable");
    }
}

fn test_scm_and_eventlog() {
    let mgr = win32::open_sc_manager();
    if mgr.is_valid() {
        var names: u8[>..] = [];
        if win32::enum_service_names(mgr, names) {
            assert(names.len > 0);
            print("[OK] SCM enum service names");
        } else {
            print("[SKIP] SCM enum service names unavailable");
        }
        assert(mgr.close());
        print("[OK] SCM open/close");
    } else {
        print("[SKIP] SCM open unavailable");
    }

    var state: u32 = 0;
    var start_type: u32 = 0;
    if win32::query_service("Spooler", state, start_type) {
        print("[OK] SCM query Spooler (state=", state, ", start_type=", start_type, ")");
    } else {
        print("[SKIP] SCM query Spooler unavailable");
    }

    // Start/stop normally require admin; the wrappers are real calls that
    // report the Win32 error instead of succeeding silently.
    var err: u32 = 0;
    let started = win32::start_service("Win32GooseNoSuchServiceTest", err);
    assert(!started);
    assert(err != 0);
    print("[OK] SCM start missing service reports error ", err);

    err = 0;
    let stopped = win32::stop_service("Win32GooseNoSuchServiceTest", err);
    assert(!stopped);
    assert(err != 0);
    print("[OK] SCM stop missing service reports error ", err);

    let log = win32::eventlog_open("Application");
    if log.is_valid() {
        var count: u32 = 0;
        var oldest: u32 = 0;
        if win32::eventlog_record_count(log, count, oldest) {
            print("[OK] eventlog Application records (", count, ", oldest ", oldest, ")");
        } else {
            print("[SKIP] eventlog record count unavailable");
        }
        log.close();
    } else {
        print("[SKIP] eventlog Application open unavailable");
    }
}

fn test_task_scheduler_and_wmi() {
    var count: i32 = 0;
    if win32::task_scheduler_task_count(count) {
        assert(count >= 0);
        print("[OK] task scheduler root task count (", count, ")");
    } else {
        print("[SKIP] task scheduler unavailable");
    }

    var names: u8[>..] = [];
    if win32::wmi_process_names(names) {
        assert(names.len > 0);
        print("[OK] WMI process names");
    } else {
        print("[SKIP] WMI process names unavailable");
    }
}


// --- input_dev lane tests (merged from test/win32_input_dev_test.goose) ---
fn test_keyboard_hook() {
    let installed = win32::install_keyboard_hook();
    if !installed {
        print("[SKIP] keyboard hook install unavailable");
        return;
    }

    // 'A' key down + up through SendInput, then pump so the hook can fire.
    let sent_down = win32::send_key(0x41, true);
    let sent_up = win32::send_key(0x41, false);
    win32::pump_messages_brief(300);

    var found = false;
    var ev = win32::HookEvent {};
    var drained = 0;
    while win32::poll_hook_event(ev) {
        drained += 1;
        if ev.kind == win32::HOOK_EVENT_KEYBOARD && ev.vk_or_button == 0x41 {
            found = true;
        }
    }
    win32::uninstall_hooks();

    if found {
        print("[OK] keyboard hook captured SendInput 'A' (events=", drained, ")");
    } else {
        print("[SKIP] keyboard hook saw no 'A' event (sent_down=", (if sent_down { 1 } else { 0 }),
            ", sent_up=", (if sent_up { 1 } else { 0 }), ", events=", drained, ")");
    }
}

fn test_mouse_hook() {
    let installed = win32::install_mouse_hook();
    if !installed {
        print("[SKIP] mouse hook install unavailable");
        return;
    }

    let moved = win32::send_mouse_move(16, 16);
    win32::pump_messages_brief(300);

    var found = false;
    var ev = win32::HookEvent {};
    var drained = 0;
    while win32::poll_hook_event(ev) {
        drained += 1;
        if ev.kind == win32::HOOK_EVENT_MOUSE {
            found = true;
        }
    }
    win32::uninstall_hooks();

    if found {
        print("[OK] mouse hook captured SendInput move (events=", drained, ")");
    } else {
        print("[SKIP] mouse hook saw no move event (moved=", (if moved { 1 } else { 0 }), ", events=", drained, ")");
    }
}

fn test_raw_input_devices() {
    var count: u32 = 0;
    let ok = win32::raw_device_count(count);
    assert(ok);
    if count > 0 {
        var name: u8[>..] = [];
        let name_ok = win32::raw_device_name(0, name);
        var dtype: u32 = 0;
        let type_ok = win32::raw_device_type(0, dtype);
        print("[OK] raw input devices count=", count, " (name_ok=", (if name_ok { 1 } else { 0 }),
            ", type_ok=", (if type_ok { 1 } else { 0 }), ", type=", dtype, ")");
        if name_ok {
            print("     raw device 0 name: ", name);
        }
    } else {
        print("[OK] raw input devices count=0");
    }
}

fn test_hid_devices() {
    var count: u32 = 0;
    let ok = win32::hid_device_count(count);
    assert(ok);
    print("[OK] HID devices count=", count);
}

fn test_touch() {
    let supported = win32::touch_supported();
    print("[OK] touch_supported=", (if supported { 1 } else { 0 }));

    var title: u8[>..] = [];
    format(title, "win32-goose input_dev touch test ", win32::GetCurrentProcessId());
    let win = win32::create_window(title, 128, 128);
    assert(win.is_valid());
    defer win.destroy();

    let registered = win32::register_touch_window(win);
    if registered {
        print("[OK] RegisterTouchWindow succeeded");
    } else {
        print("[SKIP] RegisterTouchWindow returned false (touch may be unavailable)");
    }
}

fn test_bluetooth_and_cameras() {
    var radio_count: u32 = 0;
    let bt_ok = win32::bluetooth_radio_count(radio_count);
    // Either result is acceptable: the DLL/API may be unavailable.
    print("[OK] bluetooth radios ok=", (if bt_ok { 1 } else { 0 }), " count=", radio_count);

    var cam_count: u32 = 0;
    let cam_ok = win32::camera_count(cam_count);
    print("[OK] cameras ok=", (if cam_ok { 1 } else { 0 }), " count=", cam_count);
    if cam_ok && cam_count > 0 {
        var name: u8[>..] = [];
        if win32::camera_name(0, name) {
            print("     camera 0 name: ", name);
        }
    }
}


// --- print_font lane tests (merged from test/win32_print_font_test.goose) ---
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


// --- shell_ole lane tests (merged from test/win32_shell_ole_test.goose) ---
fn test_co_initialize() {
    let ok = win32::co_initialize();
    if ok {
        print("[OK] co_initialize");
    } else {
        print("[SKIP] co_initialize returned false");
    }
}

fn test_assoc_open_command() {
    let cmd, ok = win32::assoc_open_command(".txt");
    if !ok {
        print("[SKIP] assoc_open_command(.txt) unavailable");
        return;
    }
    assert(cmd.len > 0);
    print("[OK] assoc_open_command(.txt) len=", cmd.len);
}

fn test_is_user_admin() {
    let admin = win32::is_user_admin();
    if admin {
        print("[OK] is_user_admin callable, value=true");
    } else {
        print("[OK] is_user_admin callable, value=false");
    }
}

fn test_command_line_argv() {
    let count, args = win32::command_line_argv();
    assert(count >= 1);
    assert(args.len > 0);
    var found_exe = false;
    for i in args.len {
        if i + 3 < args.len && args[i] == 46 && args[i + 1] == 101 && args[i + 2] == 120 && args[i + 3] == 101 {
            found_exe = true;
        }
    }
    assert(found_exe);
    print("[OK] command_line_argv count=", count, " len=", args.len);
}

fn test_uia() {
    let available = win32::uia_available();
    if !available {
        print("[SKIP] uia_available returned false");
        return;
    }
    print("[OK] uia_available");
    let name, ok = win32::uia_root_name();
    if !ok || name.len == 0 {
        print("[SKIP] uia_root_name unavailable");
        return;
    }
    print("[OK] uia_root_name len=", name.len);
}

fn test_imm_and_drop_target() {
    let win = win32::create_window("win32-goose shell_ole imm/drop test", 128, 128);
    assert(win.is_valid());
    defer win.destroy();
    let ctx = win32::imm_get_context(win);
    if ctx == 0 {
        print("[SKIP] imm_get_context returned 0 (no IME on window)");
    } else {
        let open = win32::imm_get_open_status(ctx);
        if open {
            print("[OK] imm_get_open_status=true");
        } else {
            print("[OK] imm_get_open_status=false");
        }
        let toggled = win32::imm_set_open_status(ctx, !open);
        if toggled {
            print("[OK] imm_set_open_status");
        } else {
            print("[SKIP] imm_set_open_status returned false");
        }
        assert(win32::imm_release_context(win, ctx));
        print("[OK] imm_release_context");
    }

    if win32::register_drop_target(win) {
        print("[OK] register_drop_target");
        assert(win32::revoke_drop_target(win));
        print("[OK] revoke_drop_target");
    } else {
        // RegisterDragDrop can be unavailable in non-interactive CI sessions.
        print("[SKIP] register_drop_target unavailable on this machine");
    }

    let dropped, _path, _x, _y = win32::poll_drop_file();
    assert(!dropped);
    print("[OK] poll_drop_file empty queue");
}


// --- crypto lane tests (merged from test/win32_crypto_test.goose) ---
fn test_hash_sha256() {
    var digest: u8[>..] = [];
    assert(win32::hash_sha256("abc", digest));
    assert(digest.len == 32);
    // SHA-256("abc") = ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad
    assert(digest[0] == 0xBA && digest[1] == 0x78 && digest[2] == 0x16 && digest[3] == 0xBF);
    assert(digest[31] == 0xAD);
    print("[OK] hash_sha256(\"abc\") known vector");
}

fn test_hash_sha1() {
    var digest: u8[>..] = [];
    assert(win32::hash_sha1("abc", digest));
    assert(digest.len == 20);
    // SHA-1("abc") = a9993e364706816aba3e25717850c26c9cd0d89d
    assert(digest[0] == 0xA9 && digest[1] == 0x99 && digest[2] == 0x3E && digest[3] == 0x36);
    assert(digest[19] == 0x9D);
    print("[OK] hash_sha1(\"abc\") known vector");
}

fn test_random_bytes() {
    var buf1: u8[32] = [0; 32];
    var buf2: u8[32] = [0; 32];
    var filled1: u32 = 0;
    var filled2: u32 = 0;
    assert(win32::random_bytes(buf1, filled1));
    assert(filled1 == 32);
    assert(win32::random_bytes(buf2, filled2));
    assert(filled2 == 32);
    var differ = false;
    for i in 32 {
        if buf1[i] != buf2[i] {
            differ = true;
        }
    }
    assert(differ);
    print("[OK] random_bytes fills distinct buffers");
}

fn test_dpapi_roundtrip() {
    var blob: u8[>..] = [];
    assert(win32::dpapi_protect("secret-data", blob));
    assert(blob.len > 0);
    var plain: u8[>..] = [];
    assert(win32::dpapi_unprotect(blob, plain));
    assert(plain == "secret-data");
    print("[OK] DPAPI protect/unprotect roundtrip");
}

fn test_cert_store() {
    let store = win32::cert_store_open("Root");
    if !store.is_valid() {
        print("[SKIP] Root certificate store unavailable on this machine");
        return;
    }
    var count: u32 = 0;
    assert(win32::cert_store_count(store, count));
    print("[OK] cert_store_count(Root) =", count);
    if count > 0 {
        var subject: u8[>..] = [];
        assert(win32::cert_subject_at(store, 0, subject));
        assert(subject.len > 0);
        print("[OK] cert_subject_at(Root, 0) =", subject);
    }
    assert(store.close());
}

fn test_credential_manager() {
    let pid = win32::GetCurrentProcessId();
    var target: u8[>..] = [];
    format(target, "win32-goose-crypto-test-", pid);
    assert(win32::cred_set(target, "tester", "pw123"));
    var pw: u8[>..] = [];
    assert(win32::cred_get(target, pw));
    assert(pw == "pw123");
    assert(win32::cred_delete(target));
    print("[OK] Credential Manager set/get/delete roundtrip");
}


fn main() {
    test_utf16_roundtrip();
    test_pure_externs();
    test_window_lifecycle();
    test_clipboard();
    test_file_io();
    test_sync_objects();
    test_dib_and_d3d11();
    test_storage_extensions();
    test_system_services();
    test_networking();
    test_display_devices();
    test_desktop_and_controls();
    test_phase_c();
    test_wic_and_gpu_textures();
    test_cursor_fullscreen_raw_input();
    test_bugfix_regressions();
    test_gl2d_sdf_and_text_atlas();
    test_resize_viewport_and_min_size();
    test_webview();
    test_icons_alpha_images_and_async_http();
    // Core lane tests merged from win32-* lane branches (#1).
    test_async_io();
    test_process_memory();
    test_token_elevation_and_privilege();
    test_job_object();
    test_file_owner_and_sd_size();
    test_debug_attach_detach();
    test_locale_and_timezone();
    test_file_version();
    test_scm_and_eventlog();
    test_task_scheduler_and_wmi();
    test_keyboard_hook();
    test_mouse_hook();
    test_raw_input_devices();
    test_hid_devices();
    test_touch();
    test_bluetooth_and_cameras();
    test_font_families();
    test_create_and_select_font();
    test_add_remove_font_resource();
    test_printers();
    test_gdi_blt();
    test_co_initialize();
    test_assoc_open_command();
    test_is_user_admin();
    test_command_line_argv();
    test_uia();
    test_imm_and_drop_target();
    test_hash_sha256();
    test_hash_sha1();
    test_random_bytes();
    test_dpapi_roundtrip();
    test_cert_store();
    test_credential_manager();
    verify_dialog_linkage(false);
    print("ALL WIN32 TESTS PASSED");
}
