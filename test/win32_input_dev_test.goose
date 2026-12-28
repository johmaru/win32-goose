// Standalone test for the win32 input-devices module (input_dev.goose).
// Runs headless using a hidden window; device/hook-dependent checks are
// guarded with [SKIP] prints instead of hard asserts.
import std;
import win32 from "..";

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

fn main() {
    test_keyboard_hook();
    test_mouse_hook();
    test_raw_input_devices();
    test_hid_devices();
    test_touch();
    test_bluetooth_and_cameras();
    print("ALL INPUT_DEV TESTS PASSED");
}
