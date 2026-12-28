#define COBJMACROS
#include <stdlib.h>
#include <string.h>

#include "win32_internal.h"
#include <mfapi.h>
#include <mfidl.h>
#include <setupapi.h>

/* ---- Low-level keyboard/mouse hooks + SendInput -------------------------- */

#define W32_HOOK_RING_SIZE 256
#define W32_HOOK_RING_MASK (W32_HOOK_RING_SIZE - 1)

static HHOOK g_kb_hook = NULL;
static HHOOK g_ms_hook = NULL;
static w32_hook_event g_hook_ring[W32_HOOK_RING_SIZE];
static volatile LONG g_hook_head = 0; /* monotonic next-write counter */
static volatile LONG g_hook_tail = 0; /* monotonic next-read counter */

static void w32_hook_push(const w32_hook_event *ev) {
    LONG idx = InterlockedIncrement(&g_hook_head) - 1;
    g_hook_ring[idx & W32_HOOK_RING_MASK] = *ev;
}

static LRESULT CALLBACK w32_keyboard_hook_proc(int nCode, WPARAM wParam, LPARAM lParam) {
    if (nCode == HC_ACTION && lParam) {
        const KBDLLHOOKSTRUCT *kb = (const KBDLLHOOKSTRUCT *)(const void *)lParam;
        w32_hook_event ev;
        memset(&ev, 0, sizeof(ev));
        ev.kind = 1; /* keyboard */
        ev.vk_or_button = (uint32_t)kb->vkCode;
        ev.flags = kb->flags;
        (void)wParam;
        w32_hook_push(&ev);
    }
    return CallNextHookEx(g_kb_hook, nCode, wParam, lParam);
}

static LRESULT CALLBACK w32_mouse_hook_proc(int nCode, WPARAM wParam, LPARAM lParam) {
    if (nCode == HC_ACTION && lParam) {
        const MSLLHOOKSTRUCT *ms = (const MSLLHOOKSTRUCT *)(const void *)lParam;
        w32_hook_event ev;
        memset(&ev, 0, sizeof(ev));
        ev.kind = 2; /* mouse */
        ev.vk_or_button = (uint32_t)wParam; /* WM_* mouse message */
        ev.x = ms->pt.x;
        ev.y = ms->pt.y;
        ev.flags = ms->mouseData;
        w32_hook_push(&ev);
    }
    return CallNextHookEx(g_ms_hook, nCode, wParam, lParam);
}

uint8_t w32_in_install_keyboard_hook(void) {
    if (g_kb_hook) return 1;
    HMODULE hmod = GetModuleHandleW(NULL);
    g_kb_hook = SetWindowsHookExW(WH_KEYBOARD_LL, w32_keyboard_hook_proc, hmod, 0);
    return g_kb_hook ? 1 : 0;
}

uint8_t w32_in_install_mouse_hook(void) {
    if (g_ms_hook) return 1;
    HMODULE hmod = GetModuleHandleW(NULL);
    g_ms_hook = SetWindowsHookExW(WH_MOUSE_LL, w32_mouse_hook_proc, hmod, 0);
    return g_ms_hook ? 1 : 0;
}

void w32_in_uninstall_hooks(void) {
    if (g_kb_hook) {
        UnhookWindowsHookEx(g_kb_hook);
        g_kb_hook = NULL;
    }
    if (g_ms_hook) {
        UnhookWindowsHookEx(g_ms_hook);
        g_ms_hook = NULL;
    }
}

uint8_t w32_in_poll_hook_event(w32_hook_event *out) {
    if (!out) return 0;
    LONG tail = g_hook_tail;
    LONG head = g_hook_head;
    if (tail >= head) return 0;
    *out = g_hook_ring[tail & W32_HOOK_RING_MASK];
    InterlockedIncrement(&g_hook_tail);
    return 1;
}

void w32_in_pump_messages_brief(uint32_t ms) {
    DWORD start = GetTickCount();
    for (;;) {
        MSG msg;
        int pumped = 0;
        while (PeekMessageW(&msg, NULL, 0, 0, PM_REMOVE)) {
            pumped = 1;
            if (msg.message == WM_QUIT) {
                PostQuitMessage((int)msg.wParam);
                return;
            }
            TranslateMessage(&msg);
            DispatchMessageW(&msg);
        }
        if ((DWORD)(GetTickCount() - start) >= (DWORD)ms) return;
        if (!pumped) Sleep(1);
    }
}

uint8_t w32_in_send_key(uint32_t vk, uint8_t down) {
    INPUT inp;
    memset(&inp, 0, sizeof(inp));
    inp.type = INPUT_KEYBOARD;
    inp.ki.wVk = (WORD)vk;
    inp.ki.wScan = 0;
    inp.ki.time = 0;
    inp.ki.dwExtraInfo = 0;
    inp.ki.dwFlags = down ? 0 : KEYEVENTF_KEYUP;
    return SendInput(1, &inp, sizeof(inp)) == 1 ? 1 : 0;
}

uint8_t w32_in_send_mouse_move(int32_t x, int32_t y) {
    int vx = GetSystemMetrics(SM_XVIRTUALSCREEN);
    int vy = GetSystemMetrics(SM_YVIRTUALSCREEN);
    int vw = GetSystemMetrics(SM_CXVIRTUALSCREEN);
    int vh = GetSystemMetrics(SM_CYVIRTUALSCREEN);
    if (vw <= 1 || vh <= 1) return 0;
    int32_t nx = (int32_t)(((int64_t)x - (int64_t)vx) * 65535 / (int64_t)(vw - 1));
    int32_t ny = (int32_t)(((int64_t)y - (int64_t)vy) * 65535 / (int64_t)(vh - 1));
    if (nx < 0) nx = 0;
    if (nx > 65535) nx = 65535;
    if (ny < 0) ny = 0;
    if (ny > 65535) ny = 65535;

    INPUT inp;
    memset(&inp, 0, sizeof(inp));
    inp.type = INPUT_MOUSE;
    inp.mi.dx = (LONG)nx;
    inp.mi.dy = (LONG)ny;
    inp.mi.mouseData = 0;
    inp.mi.dwFlags = MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE;
    inp.mi.time = 0;
    inp.mi.dwExtraInfo = 0;
    return SendInput(1, &inp, sizeof(inp)) == 1 ? 1 : 0;
}

/* ---- Raw input devices (user32, already linked) -------------------------- */

static RAWINPUTDEVICELIST *w32_raw_device_list(UINT *out_count) {
    UINT count = 0;
    UINT sz = sizeof(RAWINPUTDEVICELIST);
    SetLastError(0);
    UINT got = GetRawInputDeviceList(NULL, &count, sz);
    if (got == (UINT)-1 || count == 0) return NULL;
    RAWINPUTDEVICELIST *list = (RAWINPUTDEVICELIST *)malloc((size_t)count * sizeof(RAWINPUTDEVICELIST));
    if (!list) return NULL;
    UINT cap = count;
    got = GetRawInputDeviceList(list, &cap, sz);
    if (got == (UINT)-1) {
        free(list);
        return NULL;
    }
    *out_count = got;
    return list;
}

uint8_t w32_in_raw_device_count(uint32_t *out_count) {
    if (!out_count) return 0;
    UINT count = 0;
    UINT sz = sizeof(RAWINPUTDEVICELIST);
    SetLastError(0);
    UINT got = GetRawInputDeviceList(NULL, &count, sz);
    if (got == (UINT)-1) return 0;
    *out_count = (uint32_t)count;
    return 1;
}

uint8_t w32_in_raw_device_name(uint32_t index, gs_rref out) {
    UINT count = 0;
    RAWINPUTDEVICELIST *list = w32_raw_device_list(&count);
    if (!list || index >= count) {
        free(list);
        return 0;
    }
    HANDLE hdev = list[index].hDevice;
    free(list);

    UINT size = 0;
    SetLastError(0);
    UINT got = GetRawInputDeviceInfoW(hdev, RIDI_DEVICENAME, NULL, &size);
    if (got == (UINT)-1 || size == 0) return 0;
    wchar_t *buf = (wchar_t *)malloc((size_t)size);
    if (!buf) return 0;
    got = GetRawInputDeviceInfoW(hdev, RIDI_DEVICENAME, buf, &size);
    if (got == (UINT)-1) {
        free(buf);
        return 0;
    }
    int wlen = (int)(size / sizeof(wchar_t));
    while (wlen > 0 && buf[wlen - 1] == L'\0') wlen--;
    uint8_t ok = w32_append_wide_as_utf8(buf, wlen, out);
    free(buf);
    return ok;
}

uint8_t w32_in_raw_device_type(uint32_t index, uint32_t *out_type) {
    if (!out_type) return 0;
    UINT count = 0;
    RAWINPUTDEVICELIST *list = w32_raw_device_list(&count);
    if (!list || index >= count) {
        free(list);
        return 0;
    }
    HANDLE hdev = list[index].hDevice;
    free(list);

    DWORD dtype = 0;
    UINT size = sizeof(dtype);
    SetLastError(0);
    UINT got = GetRawInputDeviceInfoW(hdev, 0x20000002u /* RIDI_DEVICETYPE */, &dtype, &size);
    if (got == (UINT)-1) return 0;
    *out_type = (uint32_t)dtype;
    return 1;
}

/* ---- HID device count (hid.dll + setupapi.dll, lazily loaded) ------------ */

typedef void (WINAPI *pfn_HidD_GetHidGuid)(LPGUID);
typedef HDEVINFO (WINAPI *pfn_SetupDiGetClassDevsW)(const GUID *, PCWSTR, HWND, DWORD);
typedef BOOL (WINAPI *pfn_SetupDiEnumDeviceInterfaces)(HDEVINFO, PSP_DEVINFO_DATA, REFGUID, DWORD, PSP_DEVICE_INTERFACE_DATA);
typedef BOOL (WINAPI *pfn_SetupDiDestroyDeviceInfoList)(HDEVINFO);

static struct {
    int tried;
    pfn_HidD_GetHidGuid get_hid_guid;
    pfn_SetupDiGetClassDevsW get_class_devs;
    pfn_SetupDiEnumDeviceInterfaces enum_interfaces;
    pfn_SetupDiDestroyDeviceInfoList destroy_list;
} g_hid_api;

static int ensure_hid_api(void) {
    if (g_hid_api.get_hid_guid && g_hid_api.get_class_devs && g_hid_api.enum_interfaces && g_hid_api.destroy_list) {
        return 1;
    }
    if (g_hid_api.tried) return 0;
    g_hid_api.tried = 1;
    HMODULE h_hid = LoadLibraryW(L"hid.dll");
    HMODULE h_setup = LoadLibraryW(L"setupapi.dll");
    if (h_hid) {
        g_hid_api.get_hid_guid = (pfn_HidD_GetHidGuid)(uintptr_t)GetProcAddress(h_hid, "HidD_GetHidGuid");
    }
    if (h_setup) {
        g_hid_api.get_class_devs = (pfn_SetupDiGetClassDevsW)(uintptr_t)GetProcAddress(h_setup, "SetupDiGetClassDevsW");
        g_hid_api.enum_interfaces =
            (pfn_SetupDiEnumDeviceInterfaces)(uintptr_t)GetProcAddress(h_setup, "SetupDiEnumDeviceInterfaces");
        g_hid_api.destroy_list =
            (pfn_SetupDiDestroyDeviceInfoList)(uintptr_t)GetProcAddress(h_setup, "SetupDiDestroyDeviceInfoList");
    }
    return (g_hid_api.get_hid_guid && g_hid_api.get_class_devs && g_hid_api.enum_interfaces && g_hid_api.destroy_list) ? 1 : 0;
}

/* GUID_DEVINTERFACE_HID ({4D1E55B2-F16F-11CF-88CB-001111000030}), defined
   locally to avoid depending on an externally linked GUID symbol. */
static const GUID w32_guid_devinterface_hid =
    { 0x4D1E55B2, 0xF16F, 0x11CF, { 0x88, 0xCB, 0x00, 0x11, 0x11, 0x00, 0x00, 0x30 } };

uint8_t w32_in_hid_device_count(uint32_t *out_count) {
    if (!out_count) return 0;
    if (!ensure_hid_api()) return 0;

    GUID hid_guid;
    memset(&hid_guid, 0, sizeof(hid_guid));
    g_hid_api.get_hid_guid(&hid_guid);

    HDEVINFO hdevs = g_hid_api.get_class_devs(
        &hid_guid, NULL, NULL, DIGCF_PRESENT | DIGCF_DEVICEINTERFACE
    );
    if (hdevs == INVALID_HANDLE_VALUE) return 0;

    uint32_t count = 0;
    for (;;) {
        SP_DEVICE_INTERFACE_DATA ifdata;
        memset(&ifdata, 0, sizeof(ifdata));
        ifdata.cbSize = sizeof(ifdata);
        if (!g_hid_api.enum_interfaces(
                hdevs, NULL, &w32_guid_devinterface_hid, count, &ifdata)) {
            break;
        }
        count++;
    }
    g_hid_api.destroy_list(hdevs);
    *out_count = count;
    return 1;
}

/* ---- Touch (user32, already linked) --------------------------------------- */

#ifndef SM_DIGITIZER
#define SM_DIGITIZER 94
#endif

uint8_t w32_in_register_touch_window(uint64_t hwnd, uint32_t flags) {
    if (!hwnd) return 0;
    return RegisterTouchWindow((HWND)(uintptr_t)hwnd, (ULONG)flags) ? 1 : 0;
}

uint8_t w32_in_touch_supported(void) {
    int metrics = GetSystemMetrics(SM_DIGITIZER);
    return (metrics & 0x01) ? 1 : 0; /* NID_INTEGRATED_TOUCH */
}

/* ---- Bluetooth radios (bluetoothapis.dll, lazily loaded) ------------------ */

typedef struct {
    DWORD dwSize;
} w32_bluetooth_find_radio_params;

typedef BOOL (WINAPI *pfn_BluetoothFindFirstRadio)(const w32_bluetooth_find_radio_params *, HANDLE *);
typedef BOOL (WINAPI *pfn_BluetoothFindNextRadio)(HANDLE, HANDLE *);
typedef BOOL (WINAPI *pfn_BluetoothFindRadioClose)(HANDLE);

static struct {
    int tried;
    pfn_BluetoothFindFirstRadio find_first;
    pfn_BluetoothFindNextRadio find_next;
    pfn_BluetoothFindRadioClose find_close;
} g_bt_api;

static int ensure_bt_api(void) {
    if (g_bt_api.find_first && g_bt_api.find_next && g_bt_api.find_close) return 1;
    if (g_bt_api.tried) return 0;
    g_bt_api.tried = 1;
    HMODULE h_bt = LoadLibraryW(L"bluetoothapis.dll");
    if (!h_bt) return 0;
    g_bt_api.find_first = (pfn_BluetoothFindFirstRadio)(uintptr_t)GetProcAddress(h_bt, "BluetoothFindFirstRadio");
    g_bt_api.find_next = (pfn_BluetoothFindNextRadio)(uintptr_t)GetProcAddress(h_bt, "BluetoothFindNextRadio");
    g_bt_api.find_close = (pfn_BluetoothFindRadioClose)(uintptr_t)GetProcAddress(h_bt, "BluetoothFindRadioClose");
    return (g_bt_api.find_first && g_bt_api.find_next && g_bt_api.find_close) ? 1 : 0;
}

uint8_t w32_in_bluetooth_radio_count(uint32_t *out_count) {
    if (!out_count) return 0;
    if (!ensure_bt_api()) return 0;

    w32_bluetooth_find_radio_params params;
    params.dwSize = (DWORD)sizeof(params);
    uint32_t count = 0;
    HANDLE radio = NULL;
    SetLastError(0);
    if (g_bt_api.find_first(&params, &radio)) {
        for (;;) {
            count++;
            HANDLE next_radio = NULL;
            BOOL more = g_bt_api.find_next(radio, &next_radio);
            g_bt_api.find_close(radio);
            if (!more) break;
            radio = next_radio;
        }
    }
    /* API was available; a missing radio set simply yields count 0. */
    *out_count = count;
    return 1;
}

/* ---- Cameras (Media Foundation, mfplat.dll lazily loaded) ----------------- */

typedef HRESULT (WINAPI *pfn_MFStartup)(ULONG, DWORD);
typedef HRESULT (WINAPI *pfn_MFShutdown)(void);
typedef HRESULT (WINAPI *pfn_MFEnumDeviceSources)(const GUID *, IMFActivate ***, UINT32 *);

static struct {
    int tried;
    pfn_MFStartup startup;
    pfn_MFShutdown shutdown;
    pfn_MFEnumDeviceSources enum_sources;
} g_cam_api;

/* MFBYCLSID_VideoInputDeviceCategory ({860BB310-5D01-11D0-BD3B-00A0C911CE86}). */
static const GUID w32_guid_video_input_category =
    { 0x860BB310, 0x5D01, 0x11D0, { 0xBD, 0x3B, 0x00, 0xA0, 0xC9, 0x11, 0xCE, 0x86 } };

/* MF_DEVSOURCE_ATTRIBUTE_FRIENDLY_NAME ({C60ACD60-EE16-46D8-B8EC-0519C7E6A96B}). */
static const GUID w32_guid_friendly_name =
    { 0xC60ACD60, 0xEE16, 0x46D8, { 0xB8, 0xEC, 0x05, 0x19, 0xC7, 0xE6, 0xA9, 0x6B } };

static int ensure_cam_api(void) {
    if (g_cam_api.startup && g_cam_api.shutdown && g_cam_api.enum_sources) return 1;
    if (g_cam_api.tried) return 0;
    g_cam_api.tried = 1;
    HMODULE h_mfplat = LoadLibraryW(L"mfplat.dll");
    if (!h_mfplat) return 0;
    g_cam_api.startup = (pfn_MFStartup)(uintptr_t)GetProcAddress(h_mfplat, "MFStartup");
    g_cam_api.shutdown = (pfn_MFShutdown)(uintptr_t)GetProcAddress(h_mfplat, "MFShutdown");
    g_cam_api.enum_sources = (pfn_MFEnumDeviceSources)(uintptr_t)GetProcAddress(h_mfplat, "MFEnumDeviceSources");
    return (g_cam_api.startup && g_cam_api.shutdown && g_cam_api.enum_sources) ? 1 : 0;
}

typedef struct {
    IMFActivate **items;
    UINT32 count;
    int com_initialized;
    int mf_started;
} w32_cam_list;

static int w32_cam_enum(w32_cam_list *out_list) {
    memset(out_list, 0, sizeof(*out_list));
    if (!ensure_cam_api()) return 0;

    HRESULT hr = CoInitializeEx(NULL, COINIT_APARTMENTTHREADED);
    if (hr == RPC_E_CHANGED_MODE) {
        out_list->com_initialized = 0;
    } else if (SUCCEEDED(hr)) {
        out_list->com_initialized = 1;
    } else {
        return 0;
    }

    hr = g_cam_api.startup(MF_VERSION, 0);
    if (FAILED(hr)) {
        if (out_list->com_initialized) CoUninitialize();
        out_list->com_initialized = 0;
        return 0;
    }
    out_list->mf_started = 1;

    hr = g_cam_api.enum_sources(&w32_guid_video_input_category, &out_list->items, &out_list->count);
    if (FAILED(hr)) {
        g_cam_api.shutdown();
        out_list->mf_started = 0;
        if (out_list->com_initialized) CoUninitialize();
        out_list->com_initialized = 0;
        out_list->items = NULL;
        out_list->count = 0;
        return 0;
    }
    return 1;
}

static void w32_cam_list_release(w32_cam_list *list) {
    if (list->items) {
        for (UINT32 i = 0; i < list->count; i++) {
            if (list->items[i]) IMFActivate_Release(list->items[i]);
        }
        CoTaskMemFree(list->items);
        list->items = NULL;
    }
    list->count = 0;
    if (list->mf_started && g_cam_api.shutdown) {
        g_cam_api.shutdown();
        list->mf_started = 0;
    }
    if (list->com_initialized) {
        CoUninitialize();
        list->com_initialized = 0;
    }
}

uint8_t w32_in_camera_count(uint32_t *out_count) {
    if (!out_count) return 0;
    w32_cam_list list;
    if (!w32_cam_enum(&list)) return 0;
    *out_count = (uint32_t)list.count;
    w32_cam_list_release(&list);
    return 1;
}

uint8_t w32_in_camera_name(uint32_t index, gs_rref out) {
    w32_cam_list list;
    if (!w32_cam_enum(&list)) return 0;
    if (index >= list.count || !list.items[index]) {
        w32_cam_list_release(&list);
        return 0;
    }

    wchar_t *name = NULL;
    HRESULT hr = IMFAttributes_GetAllocatedString(
        (IMFAttributes *)list.items[index], &w32_guid_friendly_name, &name, NULL
    );
    uint8_t ok = 0;
    if (SUCCEEDED(hr) && name) {
        ok = w32_append_wide_as_utf8(name, -1, out);
        CoTaskMemFree(name);
    }
    w32_cam_list_release(&list);
    return ok;
}
