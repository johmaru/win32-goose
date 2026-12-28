#include <objbase.h>
#include <oleidl.h>
#include <shellapi.h>
#include <stdlib.h>
#include <string.h>
#include <wchar.h>

#include "win32_internal.h"

/* ---- COM vtable helpers --------------------------------------------------- */

static void **so_com_vtbl(void *obj) {
    return *(void ***)obj;
}

static ULONG so_com_addref(void *obj) {
    typedef ULONG (STDMETHODCALLTYPE *pfn_AddRef)(void *);
    if (!obj) return 0;
    return ((pfn_AddRef)so_com_vtbl(obj)[1])(obj);
}

static ULONG so_com_release(void *obj) {
    typedef ULONG (STDMETHODCALLTYPE *pfn_Release)(void *);
    if (!obj) return 0;
    return ((pfn_Release)so_com_vtbl(obj)[2])(obj);
}

/* SysFreeString via lazy oleaut32 (not in c_libs_windows). */
typedef void (WINAPI *pfn_SysFreeString)(BSTR);
static pfn_SysFreeString so_sys_free_string_fn(void) {
    static pfn_SysFreeString fn = NULL;
    static int tried = 0;
    HMODULE mod;
    if (tried) return fn;
    tried = 1;
    mod = LoadLibraryW(L"oleaut32.dll");
    if (mod) fn = (pfn_SysFreeString)(uintptr_t)GetProcAddress(mod, "SysFreeString");
    return fn;
}
static void so_bstr_free(BSTR b) {
    pfn_SysFreeString fn;
    if (!b) return;
    fn = so_sys_free_string_fn();
    if (fn) { fn(b); return; }
    /* Fallback: SysAllocString layout has a 4-byte byte-length prefix. */
    HeapFree(GetProcessHeap(), 0, (void *)(((size_t *)b) - 1));
}

static const GUID SO_IID_IUnknown =
    { 0x00000000, 0x0000, 0x0000, { 0xc0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x46 } };
static const GUID SO_IID_IDropTarget =
    { 0x5675f1aa, 0x43c6, 0x11d2, { 0xb4, 0x4c, 0x00, 0xc0, 0x4f, 0x8e, 0xc9, 0x5f } };
/* CLSID_CUIAutomation and IID_IUIAutomation share this GUID (documented UIA quirk). */
static const GUID SO_CLSID_CUIAutomation =
    { 0x30cbe57d, 0xd9d0, 0x452a, { 0xab, 0x13, 0x7a, 0xc5, 0xac, 0x48, 0x3c, 0x81 } };
static const GUID SO_IID_IUIAutomation =
    { 0x30cbe57d, 0xd9d0, 0x452a, { 0xab, 0x13, 0x7a, 0xc5, 0xac, 0x48, 0x3c, 0x81 } };

static int so_guid_equal(REFGUID a, const GUID *b) {
    return a != NULL && memcmp(a, b, sizeof(GUID)) == 0;
}

/* ---- COM initialization --------------------------------------------------- */

uint8_t w32_co_initialize(void) {
    HRESULT hr = CoInitializeEx(NULL, COINIT_APARTMENTTHREADED);
    return (SUCCEEDED(hr) || hr == RPC_E_CHANGED_MODE) ? 1 : 0;
}

void w32_co_uninitialize(void) {
    CoUninitialize();
}

/* ---- OLE IDropTarget ------------------------------------------------------ */

#define SO_DROP_QUEUE_CAP 16
#define SO_DROPEFFECT_COPY 1u

typedef struct {
    const IDropTargetVtbl *lpVtbl;
    LONG ref_count;
    HWND hwnd;
} SO_DropTarget;

static wchar_t *g_so_drop_paths[SO_DROP_QUEUE_CAP];
static int32_t g_so_drop_x[SO_DROP_QUEUE_CAP];
static int32_t g_so_drop_y[SO_DROP_QUEUE_CAP];
static int g_so_drop_head = 0;
static int g_so_drop_count = 0;

static SO_DropTarget *g_so_drop_target = NULL;
static HWND g_so_drop_hwnd = NULL;

static void so_drop_queue_push(const wchar_t *path, int32_t x, int32_t y) {
    int idx;
    wchar_t *copy;
    size_t len = wcslen(path);
    copy = (wchar_t *)malloc((len + 1) * sizeof(wchar_t));
    if (!copy) return;
    memcpy(copy, path, (len + 1) * sizeof(wchar_t));
    if (g_so_drop_count < SO_DROP_QUEUE_CAP) {
        idx = (g_so_drop_head + g_so_drop_count) % SO_DROP_QUEUE_CAP;
        g_so_drop_count++;
    } else {
        idx = g_so_drop_head;
        free(g_so_drop_paths[idx]);
        g_so_drop_head = (g_so_drop_head + 1) % SO_DROP_QUEUE_CAP;
    }
    g_so_drop_paths[idx] = copy;
    g_so_drop_x[idx] = x;
    g_so_drop_y[idx] = y;
}

static HRESULT STDMETHODCALLTYPE so_drop_query_interface(
    IDropTarget *self, REFIID riid, void **ppv_object
) {
    if (!self || !ppv_object) return E_POINTER;
    if (so_guid_equal(riid, &SO_IID_IUnknown) || so_guid_equal(riid, &SO_IID_IDropTarget)) {
        *ppv_object = (void *)self;
        so_com_addref((void *)self);
        return S_OK;
    }
    *ppv_object = NULL;
    return E_NOINTERFACE;
}

static ULONG STDMETHODCALLTYPE so_drop_add_ref(IDropTarget *self) {
    SO_DropTarget *target = (SO_DropTarget *)(void *)self;
    if (!target) return 0;
    return (ULONG)InterlockedIncrement(&target->ref_count);
}

static ULONG STDMETHODCALLTYPE so_drop_release(IDropTarget *self) {
    SO_DropTarget *target = (SO_DropTarget *)(void *)self;
    LONG remaining;
    if (!target) return 0;
    remaining = InterlockedDecrement(&target->ref_count);
    if (remaining == 0) {
        free(target);
        return 0;
    }
    return (ULONG)remaining;
}

static HRESULT STDMETHODCALLTYPE so_drop_drag_enter(
    IDropTarget *self, IDataObject *data_object, DWORD key_state,
    POINTL point, DWORD *effect
) {
    (void)self;
    (void)data_object;
    (void)key_state;
    (void)point;
    if (effect) *effect = SO_DROPEFFECT_COPY;
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE so_drop_drag_over(
    IDropTarget *self, DWORD key_state,
    POINTL point, DWORD *effect
) {
    (void)self;
    (void)key_state;
    (void)point;
    if (effect) *effect = SO_DROPEFFECT_COPY;
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE so_drop_drag_leave(IDropTarget *self) {
    (void)self;
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE so_drop_drop(
    IDropTarget *self, IDataObject *data_object, DWORD key_state,
    POINTL point, DWORD *effect
) {
    FORMATETC format;
    STGMEDIUM medium;
    HDROP drop_handle;
    UINT file_count;
    UINT name_len;
    wchar_t *name_buf;
    HRESULT hr;

    (void)self;
    (void)key_state;
    if (effect) *effect = 0;
    if (!data_object) return E_POINTER;

    memset(&format, 0, sizeof(format));
    format.cfFormat = CF_HDROP;
    format.ptd = NULL;
    format.dwAspect = DVASPECT_CONTENT;
    format.lindex = -1;
    format.tymed = TYMED_HGLOBAL;

    memset(&medium, 0, sizeof(medium));
    /* IDataObject::GetData is slot 3 (lpVtbl->GetData). */
    hr = data_object->lpVtbl->GetData(data_object, &format, &medium);
    if (FAILED(hr)) return hr;
    if (medium.tymed != TYMED_HGLOBAL || !medium.hGlobal) {
        ReleaseStgMedium(&medium);
        return DV_E_TYMED;
    }

    drop_handle = (HDROP)GlobalLock(medium.hGlobal);
    if (!drop_handle) {
        ReleaseStgMedium(&medium);
        return E_FAIL;
    }

    file_count = DragQueryFileW(drop_handle, 0xFFFFFFFFu, NULL, 0);
    if (file_count == 0) {
        GlobalUnlock(medium.hGlobal);
        ReleaseStgMedium(&medium);
        return E_FAIL;
    }

    name_len = DragQueryFileW(drop_handle, 0, NULL, 0);
    name_buf = (wchar_t *)malloc((size_t)(name_len + 1) * sizeof(wchar_t));
    if (!name_buf) {
        GlobalUnlock(medium.hGlobal);
        ReleaseStgMedium(&medium);
        return E_OUTOFMEMORY;
    }
    DragQueryFileW(drop_handle, 0, name_buf, name_len + 1);
    name_buf[name_len] = L'\0';

    so_drop_queue_push(name_buf, (int32_t)point.x, (int32_t)point.y);
    free(name_buf);

    GlobalUnlock(medium.hGlobal);
    ReleaseStgMedium(&medium);
    if (effect) *effect = SO_DROPEFFECT_COPY;
    return S_OK;
}

static const IDropTargetVtbl so_drop_target_vtbl = {
    so_drop_query_interface,
    so_drop_add_ref,
    so_drop_release,
    so_drop_drag_enter,
    so_drop_drag_over,
    so_drop_drag_leave,
    so_drop_drop
};

static int so_drop_unregister_current(void) {
    SO_DropTarget *target = g_so_drop_target;
    HWND hwnd = g_so_drop_hwnd;
    HRESULT hr;
    if (!target) return 0;
    g_so_drop_target = NULL;
    g_so_drop_hwnd = NULL;
    hr = RevokeDragDrop(hwnd);
    CoLockObjectExternal((IUnknown *)(void *)target, FALSE, TRUE);
    so_com_release((void *)target);
    return SUCCEEDED(hr) ? 1 : 0;
}

uint8_t w32_register_drop_target(uint64_t hwnd_u64) {
    HWND hwnd = (HWND)(uintptr_t)hwnd_u64;
    SO_DropTarget *target;
    HRESULT hr;
    if (!hwnd) return 0;
    so_drop_unregister_current();

    target = (SO_DropTarget *)calloc(1, sizeof(SO_DropTarget));
    if (!target) return 0;
    target->lpVtbl = &so_drop_target_vtbl;
    target->ref_count = 1;
    target->hwnd = hwnd;

    hr = CoLockObjectExternal((IUnknown *)(void *)target, TRUE, FALSE);
    if (FAILED(hr)) {
        free(target);
        return 0;
    }
    hr = RegisterDragDrop(hwnd, (IDropTarget *)(void *)target);
    if (FAILED(hr)) {
        CoLockObjectExternal((IUnknown *)(void *)target, FALSE, FALSE);
        free(target);
        return 0;
    }
    g_so_drop_target = target;
    g_so_drop_hwnd = hwnd;
    return 1;
}

uint8_t w32_revoke_drop_target(uint64_t hwnd_u64) {
    HWND hwnd = (HWND)(uintptr_t)hwnd_u64;
    if (!hwnd || !g_so_drop_target || g_so_drop_hwnd != hwnd) return 0;
    return so_drop_unregister_current() ? 1 : 0;
}

uint8_t w32_poll_drop_file(int32_t *out_x, int32_t *out_y, gs_rref out_path) {
    int idx;
    uint8_t ok;
    if (g_so_drop_count == 0) return 0;
    idx = g_so_drop_head;
    if (out_x) *out_x = g_so_drop_x[idx];
    if (out_y) *out_y = g_so_drop_y[idx];
    ok = w32_append_wide_as_utf8(g_so_drop_paths[idx], -1, out_path);
    free(g_so_drop_paths[idx]);
    g_so_drop_paths[idx] = NULL;
    g_so_drop_head = (g_so_drop_head + 1) % SO_DROP_QUEUE_CAP;
    g_so_drop_count--;
    return ok;
}

/* ---- shlwapi lazy table (AssocQueryStringW, IsUserAnAdmin) ---------------- */

typedef HRESULT (WINAPI *pfn_SO_AssocQueryStringW)(
    UINT flags, UINT assoc_str, LPCWSTR assoc, LPCWSTR extra, LPWSTR out_buf, DWORD *out_len
);
typedef BOOL (WINAPI *pfn_SO_IsUserAnAdmin)(void);

static struct {
    int tried;
    HMODULE mod;
    pfn_SO_AssocQueryStringW assoc_query_string_w;
    pfn_SO_IsUserAnAdmin is_user_an_admin;
} g_so_shlwapi;

static int ensure_so_shlwapi(void) {
    if (g_so_shlwapi.assoc_query_string_w && g_so_shlwapi.is_user_an_admin) return 1;
    if (g_so_shlwapi.tried) {
        return (g_so_shlwapi.assoc_query_string_w || g_so_shlwapi.is_user_an_admin) ? 1 : 0;
    }
    g_so_shlwapi.tried = 1;
    g_so_shlwapi.mod = LoadLibraryW(L"shlwapi.dll");
    if (!g_so_shlwapi.mod) return 0;
    g_so_shlwapi.assoc_query_string_w =
        (pfn_SO_AssocQueryStringW)(uintptr_t)GetProcAddress(g_so_shlwapi.mod, "AssocQueryStringW");
    g_so_shlwapi.is_user_an_admin =
        (pfn_SO_IsUserAnAdmin)(uintptr_t)GetProcAddress(g_so_shlwapi.mod, "IsUserAnAdmin");
    return (g_so_shlwapi.assoc_query_string_w || g_so_shlwapi.is_user_an_admin) ? 1 : 0;
}

uint8_t w32_assoc_query_open_command(w32_bytes ext, gs_rref out) {
    w32_wide_buf wext;
    DWORD cch = 0;
    wchar_t *buf;
    HRESULT hr;
    uint8_t ok = 0;

    if (!w32_wide_init(&wext, ext) || wext.len == 0) {
        w32_wide_free(&wext);
        return 0;
    }
    if (!ensure_so_shlwapi() || !g_so_shlwapi.assoc_query_string_w) {
        w32_wide_free(&wext);
        return 0;
    }
    /* First call with a NULL buffer reports the required character count. */
    hr = g_so_shlwapi.assoc_query_string_w(0, 1, wext.ptr, NULL, NULL, &cch);
    if (FAILED(hr) || cch == 0) {
        w32_wide_free(&wext);
        return 0;
    }
    buf = (wchar_t *)malloc((size_t)cch * sizeof(wchar_t));
    if (!buf) {
        w32_wide_free(&wext);
        return 0;
    }
    hr = g_so_shlwapi.assoc_query_string_w(0, 1, wext.ptr, NULL, buf, &cch);
    if (SUCCEEDED(hr)) {
        ok = w32_append_wide_as_utf8(buf, -1, out);
    }
    free(buf);
    w32_wide_free(&wext);
    return ok;
}

uint8_t w32_is_user_admin(void) {
    if (!ensure_so_shlwapi() || !g_so_shlwapi.is_user_an_admin) return 0;
    return g_so_shlwapi.is_user_an_admin() ? 1 : 0;
}

/* ---- Command line (shell32 CommandLineToArgvW) ---------------------------- */

uint8_t w32_cmdline_to_argv(int32_t *out_count, gs_rref out_args) {
    LPWSTR *argv;
    int argc = 0;
    int i;
    uint8_t ok = 1;

    if (out_count) *out_count = 0;
    argv = CommandLineToArgvW(GetCommandLineW(), &argc);
    if (!argv || argc <= 0) return 0;
    for (i = 0; i < argc; i++) {
        if (i > 0) {
            const uint8_t newline[1] = { (uint8_t)'\n' };
            gs_bld_append(out_args, newline, 1);
        }
        ok = w32_append_wide_as_utf8(argv[i], -1, out_args);
        if (!ok) break;
    }
    LocalFree(argv);
    if (ok && out_count) *out_count = (int32_t)argc;
    return ok;
}

/* ---- UI Automation (best effort) ------------------------------------------ */

/* IUIAutomation::GetRootElement is slot 7 (after QueryInterface, AddRef,
   Release, CompareElements, ClearAccessibilityCache, FindAll, FindFirst).
   IUIAutomationElement::get_CurrentName follows the element methods
   (SetFocus, GetRuntimeId, Find*, GetCurrentPattern, property-value getters)
   and is slot 21. It is only ever called behind an HRESULT check and, on
   MSVC, an SEH guard so a mismatch yields false instead of a crash. */
#define SO_UIA_GET_ROOT_ELEMENT_SLOT 7
#define SO_UIA_ELEMENT_GET_CURRENT_NAME_SLOT 21

typedef HRESULT (STDMETHODCALLTYPE *pfn_SO_UiaGetRootElement)(void *, void **);
typedef HRESULT (STDMETHODCALLTYPE *pfn_SO_UiaGetCurrentName)(void *, BSTR *);

static int so_uia_ensure_com(int *need_uninitialize) {
    HRESULT hr;
    *need_uninitialize = 0;
    hr = CoInitializeEx(NULL, COINIT_MULTITHREADED);
    if (hr == RPC_E_CHANGED_MODE) return 1;
    if (FAILED(hr)) return 0;
    *need_uninitialize = 1;
    return 1;
}

static void *so_uia_create_automation(void) {
    void *automation = NULL;
    HRESULT hr = CoCreateInstance(
        &SO_CLSID_CUIAutomation, NULL, CLSCTX_INPROC_SERVER,
        &SO_IID_IUIAutomation, &automation
    );
    if (FAILED(hr) || !automation) return NULL;
    return automation;
}

static uint8_t so_uia_try_root_name(void *root, gs_rref out) {
    BSTR name = NULL;
    HRESULT hr = E_FAIL;
    uint8_t ok = 0;
#ifdef _MSC_VER
    __try {
        hr = ((pfn_SO_UiaGetCurrentName)so_com_vtbl(root)[SO_UIA_ELEMENT_GET_CURRENT_NAME_SLOT])(root, &name);
        if (SUCCEEDED(hr) && name) {
            ok = w32_append_wide_as_utf8(name, -1, out);
            so_bstr_free(name);
            name = NULL;
        }
    } __except (EXCEPTION_EXECUTE_HANDLER) {
        hr = E_FAIL;
        ok = 0;
        name = NULL;
    }
#else
    hr = ((pfn_SO_UiaGetCurrentName)so_com_vtbl(root)[SO_UIA_ELEMENT_GET_CURRENT_NAME_SLOT])(root, &name);
    if (SUCCEEDED(hr) && name) {
        ok = w32_append_wide_as_utf8(name, -1, out);
        so_bstr_free(name);
    }
#endif
    (void)hr;
    return ok;
}

uint8_t w32_uia_available(void) {
    int need_uninitialize = 0;
    void *automation;
    uint8_t available = 0;
    if (!so_uia_ensure_com(&need_uninitialize)) return 0;
    automation = so_uia_create_automation();
    if (automation) {
        available = 1;
        so_com_release(automation);
    }
    if (need_uninitialize) CoUninitialize();
    return available;
}

uint8_t w32_uia_root_name(gs_rref out) {
    int need_uninitialize = 0;
    void *automation;
    void *root = NULL;
    HRESULT hr;
    uint8_t ok = 0;

    if (!so_uia_ensure_com(&need_uninitialize)) return 0;
    automation = so_uia_create_automation();
    if (!automation) {
        if (need_uninitialize) CoUninitialize();
        return 0;
    }
    hr = ((pfn_SO_UiaGetRootElement)so_com_vtbl(automation)[SO_UIA_GET_ROOT_ELEMENT_SLOT])(
        automation, &root
    );
    if (SUCCEEDED(hr) && root) {
        ok = so_uia_try_root_name(root, out);
        so_com_release(root);
    }
    so_com_release(automation);
    if (need_uninitialize) CoUninitialize();
    return ok;
}

/* ---- imm32 lazy table ----------------------------------------------------- */

typedef void * (WINAPI *pfn_SO_ImmGetContext)(HWND hwnd);
typedef BOOL (WINAPI *pfn_SO_ImmReleaseContext)(HWND hwnd, void *ctx);
typedef BOOL (WINAPI *pfn_SO_ImmGetOpenStatus)(void *ctx);
typedef BOOL (WINAPI *pfn_SO_ImmSetOpenStatus)(void *ctx, BOOL open_status);

static struct {
    int tried;
    HMODULE mod;
    pfn_SO_ImmGetContext get_context;
    pfn_SO_ImmReleaseContext release_context;
    pfn_SO_ImmGetOpenStatus get_open_status;
    pfn_SO_ImmSetOpenStatus set_open_status;
} g_so_imm;

static int ensure_so_imm(void) {
    if (g_so_imm.get_context && g_so_imm.release_context &&
        g_so_imm.get_open_status && g_so_imm.set_open_status) {
        return 1;
    }
    if (g_so_imm.tried) return 0;
    g_so_imm.tried = 1;
    g_so_imm.mod = LoadLibraryW(L"imm32.dll");
    if (!g_so_imm.mod) return 0;
    g_so_imm.get_context =
        (pfn_SO_ImmGetContext)(uintptr_t)GetProcAddress(g_so_imm.mod, "ImmGetContext");
    g_so_imm.release_context =
        (pfn_SO_ImmReleaseContext)(uintptr_t)GetProcAddress(g_so_imm.mod, "ImmReleaseContext");
    g_so_imm.get_open_status =
        (pfn_SO_ImmGetOpenStatus)(uintptr_t)GetProcAddress(g_so_imm.mod, "ImmGetOpenStatus");
    g_so_imm.set_open_status =
        (pfn_SO_ImmSetOpenStatus)(uintptr_t)GetProcAddress(g_so_imm.mod, "ImmSetOpenStatus");
    return (g_so_imm.get_context && g_so_imm.release_context &&
            g_so_imm.get_open_status && g_so_imm.set_open_status) ? 1 : 0;
}

uint64_t w32_imm_get_context(uint64_t hwnd_u64) {
    HWND hwnd = (HWND)(uintptr_t)hwnd_u64;
    void *ctx;
    if (!hwnd || !ensure_so_imm()) return 0;
    ctx = g_so_imm.get_context(hwnd);
    return (uint64_t)(uintptr_t)ctx;
}

uint8_t w32_imm_release_context(uint64_t hwnd_u64, uint64_t ctx_u64) {
    HWND hwnd = (HWND)(uintptr_t)hwnd_u64;
    void *ctx = (void *)(uintptr_t)ctx_u64;
    if (!hwnd || !ctx || !ensure_so_imm()) return 0;
    return g_so_imm.release_context(hwnd, ctx) ? 1 : 0;
}

uint8_t w32_imm_get_open_status(uint64_t ctx_u64) {
    void *ctx = (void *)(uintptr_t)ctx_u64;
    if (!ctx || !ensure_so_imm()) return 0;
    return g_so_imm.get_open_status(ctx) ? 1 : 0;
}

uint8_t w32_imm_set_open_status(uint64_t ctx_u64, uint8_t open_status) {
    void *ctx = (void *)(uintptr_t)ctx_u64;
    if (!ctx || !ensure_so_imm()) return 0;
    return g_so_imm.set_open_status(ctx, open_status ? TRUE : FALSE) ? 1 : 0;
}
