// Win32 Input Devices: low-level keyboard/mouse hooks, SendInput injection,
// raw input device enumeration, HID device count, touch window registration,
// Bluetooth radio count, and Media Foundation camera enumeration.
namespace win32;

import constants;
import types;
import raw;

// --- Hook / input constants (local to this module) --------------------------

let WH_KEYBOARD_LL: u32 = 13;
let WH_MOUSE_LL: u32 = 14;

// HookEvent.kind values.
let HOOK_EVENT_KEYBOARD: u32 = 1;
let HOOK_EVENT_MOUSE: u32 = 2;

// GetRawInputDeviceInfoW command ids (RIDI_*).
let RIDI_DEVICENAME: u32 = 0x20000007;
let RIDI_DEVICETYPE: u32 = 0x20000008;
let RIDI_DEVICEINFO: u32 = 0x2000000B;

// GetRawInputDeviceInfoW RIDI_DEVICETYPE results (RIM_TYPE*).
let RIM_TYPEMOUSE: u32 = 0;
let RIM_TYPEKEYBOARD: u32 = 1;
let RIM_TYPEHID: u32 = 2;

// GetSystemMetrics index for digitizer presence (SM_DIGITIZER).
let SM_DIGITIZER: i32 = 94;
// SM_DIGITIZER bits: integrated / external touch presence.
let NID_INTEGRATED_TOUCH: i32 = 0x01;
let NID_EXTERNAL_TOUCH: i32 = 0x02;

// RegisterTouchWindow flags (TOUCHFEEDBACK_*).
let TOUCHFEEDBACK_DEFAULT: u32 = 0x0001;
let TOUCHFEEDBACK_NONE: u32 = 0x0002;
let TOUCHFEEDBACK_NOGESTURES: u32 = 0x0008;

// Must match w32_hook_event in include/win32_shim.h (packed).
// Keyboard events: kind=HOOK_EVENT_KEYBOARD, vk_or_button=virtual-key code,
//   flags=KBDLLHOOKSTRUCT.flags (LLKHF_*), x/y are 0.
// Mouse events: kind=HOOK_EVENT_MOUSE, vk_or_button=WM_* mouse message,
//   x/y=screen coordinates, flags=MSLLHOOKSTRUCT.mouseData (wheel delta).
struct HookEvent {
    kind: u32 = 0,
    vk_or_button: u32 = 0,
    x: i32 = 0,
    y: i32 = 0,
    flags: u32 = 0,
}

// --- Low-level hooks & SendInput injection ----------------------------------

extern fn shim_install_keyboard_hook() -> bool = "w32_in_install_keyboard_hook";
extern fn shim_install_mouse_hook() -> bool = "w32_in_install_mouse_hook";
extern fn shim_uninstall_hooks() = "w32_in_uninstall_hooks";
extern fn shim_poll_hook_event(out: HookEvent&) -> bool = "w32_in_poll_hook_event";
extern fn shim_pump_messages_brief(ms: u32) = "w32_in_pump_messages_brief";
extern fn shim_send_key(vk: u32, down: bool) -> bool = "w32_in_send_key";
extern fn shim_send_mouse_move(x: i32, y: i32) -> bool = "w32_in_send_mouse_move";

fn install_keyboard_hook() -> bool { shim_install_keyboard_hook() }
fn install_mouse_hook() -> bool { shim_install_mouse_hook() }
fn uninstall_hooks() { shim_uninstall_hooks(); }
fn poll_hook_event(out: HookEvent&) -> bool { shim_poll_hook_event(out) }
fn pump_messages_brief(ms: u32) { shim_pump_messages_brief(ms); }

// Injects a key press (down=true) or release (down=false) via SendInput.
fn send_key(vk: u32, down: bool) -> bool { shim_send_key(vk, down) }

// Moves the mouse to absolute screen pixel (x, y) via SendInput
// (scaled to the 0..65535 absolute range internally).
fn send_mouse_move(x: i32, y: i32) -> bool { shim_send_mouse_move(x, y) }

// --- Raw input devices (user32) ----------------------------------------------

extern fn shim_raw_device_count(out_count: u32&) -> bool = "w32_in_raw_device_count";
extern fn shim_raw_device_name(index: u32, out: u8[>..]&) -> bool = "w32_in_raw_device_name";
extern fn shim_raw_device_type(index: u32, out_type: u32&) -> bool = "w32_in_raw_device_type";

fn raw_device_count(out_count: u32&) -> bool { shim_raw_device_count(out_count) }
fn raw_device_name(index: u32, out: u8[>..]&) -> bool { shim_raw_device_name(index, out) }
fn raw_device_type(index: u32, out_type: u32&) -> bool { shim_raw_device_type(index, out_type) }

// --- HID devices (hid.dll + setupapi.dll, lazily loaded) ---------------------

extern fn shim_hid_device_count(out_count: u32&) -> bool = "w32_in_hid_device_count";

fn hid_device_count(out_count: u32&) -> bool { shim_hid_device_count(out_count) }

// --- Touch (user32) ----------------------------------------------------------

extern fn shim_register_touch_window(hwnd: u64, flags: u32) -> bool = "w32_in_register_touch_window";
extern fn shim_touch_supported() -> bool = "w32_in_touch_supported";

fn register_touch_window(hwnd: Hwnd, flags: u32 = TOUCHFEEDBACK_DEFAULT) -> bool {
    hwnd.is_valid() && shim_register_touch_window(hwnd.raw, flags)
}

fn touch_supported() -> bool { shim_touch_supported() }

// --- Bluetooth radios (bluetoothapis.dll, lazily loaded) ---------------------

extern fn shim_bluetooth_radio_count(out_count: u32&) -> bool = "w32_in_bluetooth_radio_count";

fn bluetooth_radio_count(out_count: u32&) -> bool { shim_bluetooth_radio_count(out_count) }

// --- Cameras (Media Foundation, mfplat.dll lazily loaded) --------------------

extern fn shim_camera_count(out_count: u32&) -> bool = "w32_in_camera_count";
extern fn shim_camera_name(index: u32, out: u8[>..]&) -> bool = "w32_in_camera_name";

fn camera_count(out_count: u32&) -> bool { shim_camera_count(out_count) }
fn camera_name(index: u32, out: u8[>..]&) -> bool { shim_camera_name(index, out) }
