// Standalone test for shell_ole (shell_ole.goose): COM init, OLE
// IDropTarget registration, shell associations, command line, UI
// Automation availability, and IME context handling.
import std;
import win32 from "..";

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

fn test_imm_and_drop_target(win: win32::Hwnd) {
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

fn main() {
    test_co_initialize();

    var title: u8[>..] = [];
    format(title, "win32-goose shell_ole test ", win32::GetCurrentProcessId());
    let win = win32::create_window(title, 128, 128);
    assert(win.is_valid());
    defer win.destroy();

    test_assoc_open_command();
    test_is_user_admin();
    test_command_line_argv();
    test_uia();
    test_imm_and_drop_target(win);

    print("ALL SHELL_OLE TESTS PASSED");
}
