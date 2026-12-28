#include <stddef.h>
#include <stdlib.h>
#include <string.h>
#include <wchar.h>

#include "win32_internal.h"
#include <taskschd.h>
#include <wbemidl.h>

uint8_t w32_adm_close_service_handle(uint64_t handle) {
    if (!handle) return 0;
    return CloseServiceHandle((HANDLE)(uintptr_t)handle) ? 1 : 0;
}

/* ---- Helpers ------------------------------------------------------------- */

static void **adm_com_vtbl(void *obj) {
    return *(void ***)obj;
}

static ULONG adm_com_release(void *obj) {
    typedef ULONG (STDMETHODCALLTYPE *pfn_Release)(void *);
    if (!obj) return 0;
    return ((pfn_Release)adm_com_vtbl(obj)[2])(obj);
}

/* Returns 1 when this call owns a CoInitializeEx ref (caller CoUninitialize),
   0 when COM was already initialized in another mode (tolerated, no uninit),
   -1 on failure. */
static int adm_com_init(void) {
    HRESULT hr = CoInitializeEx(NULL, COINIT_MULTITHREADED);
    if (hr == S_OK || hr == S_FALSE) return 1;
    if (hr == (HRESULT)RPC_E_CHANGED_MODE) return 0;
    return -1;
}

/* Manual BSTR allocation (length prefix is a UINT) so this file needs no
   oleaut32 import lib for SysAllocString/SysFreeString. */
static BSTR adm_bstr_from_wide(const wchar_t *s) {
    size_t len = wcslen(s);
    char *base = (char *)malloc(sizeof(UINT) + (len + 1) * sizeof(wchar_t));
    BSTR b;
    if (!base) return NULL;
    *(UINT *)base = (UINT)(len * sizeof(wchar_t));
    b = (BSTR)(base + sizeof(UINT));
    memcpy(b, s, (len + 1) * sizeof(wchar_t));
    return b;
}

static void adm_bstr_free(BSTR b) {
    if (b) free((char *)b - sizeof(UINT));
}

/* COM-returned BSTRs must be released with SysFreeString, not free().
   oleaut32 is lazy-loaded so no new import lib is needed. */
typedef void (WINAPI *pfn_adm_SysFreeString)(BSTR);
static struct {
    int tried;
    pfn_adm_SysFreeString sys_free_string;
} g_adm_oleaut;

static void adm_bstr_free_com(BSTR b) {
    HMODULE mod;
    if (!b) return;
    if (!g_adm_oleaut.sys_free_string && !g_adm_oleaut.tried) {
        g_adm_oleaut.tried = 1;
        mod = LoadLibraryW(L"oleaut32.dll");
        if (mod) {
            g_adm_oleaut.sys_free_string =
                (pfn_adm_SysFreeString)(uintptr_t)GetProcAddress(mod, "SysFreeString");
        }
    }
    if (g_adm_oleaut.sys_free_string) g_adm_oleaut.sys_free_string(b);
}

/* ---- SCM (advapi32) ------------------------------------------------------ */

uint64_t w32_adm_open_sc_manager(void) {
    SC_HANDLE h = OpenSCManagerW(NULL, NULL, (DWORD)(SC_MANAGER_ENUMERATE_SERVICE | SC_MANAGER_CONNECT));
    return (uint64_t)(uintptr_t)h;
}

uint8_t w32_adm_enum_service_names(uint64_t mgr, gs_rref out) {
    SC_HANDLE hscm = (SC_HANDLE)(uintptr_t)mgr;
    DWORD bytes_needed = 0;
    DWORD services_returned = 0;
    DWORD resume_handle = 0;
    ENUM_SERVICE_STATUS_PROCESSW *buf = NULL;
    uint8_t ok = 0;
    DWORD i;

    if (!hscm) return 0;
    /* Two-call sizing: first call with NULL buffer to learn bytes_needed. */
    EnumServicesStatusExW(
        hscm, SC_ENUM_PROCESS_INFO, SERVICE_WIN32, SERVICE_ACTIVE,
        NULL, 0, &bytes_needed, &services_returned, &resume_handle, NULL
    );
    if (bytes_needed == 0) return 0;
    buf = (ENUM_SERVICE_STATUS_PROCESSW *)malloc(bytes_needed);
    if (!buf) return 0;
    memset(buf, 0, bytes_needed);
    if (!EnumServicesStatusExW(
            hscm, SC_ENUM_PROCESS_INFO, SERVICE_WIN32, SERVICE_ACTIVE,
            (LPBYTE)buf, bytes_needed, &bytes_needed, &services_returned, &resume_handle, NULL
        )) {
        free(buf);
        return 0;
    }
    ok = 1;
    for (i = 0; i < services_returned; i++) {
        if (buf[i].lpServiceName) {
            if (!w32_append_wide_as_utf8(buf[i].lpServiceName, -1, out)) { ok = 0; break; }
            gs_bld_append(out, (const uint8_t *)"\n", 1);
        }
    }
    free(buf);
    return ok;
}

uint8_t w32_adm_query_service(w32_bytes name, uint32_t *out_state, uint32_t *out_start_type) {
    w32_wide_buf wname;
    SC_HANDLE hscm = NULL;
    SC_HANDLE hsvc = NULL;
    uint8_t ok = 0;
    DWORD needed = 0;
    QUERY_SERVICE_CONFIGW *cfg = NULL;
    SERVICE_STATUS_PROCESS ssp;
    DWORD got = 0;

    if (!name.data || name.len <= 0) return 0;
    if (!w32_wide_init(&wname, name) || wname.len == 0) {
        w32_wide_free(&wname);
        return 0;
    }
    hscm = OpenSCManagerW(NULL, NULL, SC_MANAGER_CONNECT);
    if (!hscm) {
        w32_wide_free(&wname);
        return 0;
    }
    hsvc = OpenServiceW(hscm, wname.ptr, SERVICE_QUERY_CONFIG | SERVICE_QUERY_STATUS);
    w32_wide_free(&wname);
    if (!hsvc) {
        CloseServiceHandle(hscm);
        return 0;
    }

    /* Start type via QueryServiceConfigW (two-call sizing). */
    QueryServiceConfigW(hsvc, NULL, 0, &needed);
    if (needed > 0) {
        cfg = (QUERY_SERVICE_CONFIGW *)malloc(needed);
        if (cfg && QueryServiceConfigW(hsvc, cfg, needed, &needed)) {
            if (out_start_type) *out_start_type = (uint32_t)cfg->dwStartType;
            ok = 1;
        }
        if (cfg) free(cfg);
    }

    /* State via QueryServiceStatusEx. */
    memset(&ssp, 0, sizeof(ssp));
    if (QueryServiceStatusEx(hsvc, SC_STATUS_PROCESS_INFO, (LPBYTE)&ssp, (DWORD)sizeof(ssp), &got)) {
        if (out_state) *out_state = (uint32_t)ssp.dwCurrentState;
        ok = 1;
    }

    CloseServiceHandle(hsvc);
    CloseServiceHandle(hscm);
    return ok;
}

static uint8_t adm_service_control(w32_bytes name, uint8_t is_start, uint32_t *out_error) {
    w32_wide_buf wname;
    SC_HANDLE hscm = NULL;
    SC_HANDLE hsvc = NULL;
    DWORD access = is_start ? (DWORD)SERVICE_START : (DWORD)(SERVICE_STOP | SERVICE_QUERY_STATUS);
    BOOL ok = FALSE;
    DWORD err = 0;

    if (out_error) *out_error = 0;
    if (!name.data || name.len <= 0) {
        if (out_error) *out_error = (uint32_t)ERROR_INVALID_PARAMETER;
        return 0;
    }
    if (!w32_wide_init(&wname, name) || wname.len == 0) {
        w32_wide_free(&wname);
        if (out_error) *out_error = (uint32_t)ERROR_INVALID_PARAMETER;
        return 0;
    }
    hscm = OpenSCManagerW(NULL, NULL, SC_MANAGER_CONNECT);
    if (!hscm) {
        err = GetLastError();
        w32_wide_free(&wname);
        if (out_error) *out_error = (uint32_t)err;
        return 0;
    }
    hsvc = OpenServiceW(hscm, wname.ptr, access);
    w32_wide_free(&wname);
    if (!hsvc) {
        err = GetLastError();
        CloseServiceHandle(hscm);
        if (out_error) *out_error = (uint32_t)err;
        return 0;
    }
    if (is_start) {
        ok = StartServiceW(hsvc, 0, NULL);
    } else {
        SERVICE_STATUS ss;
        memset(&ss, 0, sizeof(ss));
        ok = ControlService(hsvc, SERVICE_CONTROL_STOP, &ss);
    }
    /* Capture before any CloseServiceHandle calls overwrite last error. */
    err = ok ? 0 : GetLastError();
    CloseServiceHandle(hsvc);
    CloseServiceHandle(hscm);
    if (out_error) *out_error = (uint32_t)err;
    return ok ? 1 : 0;
}

uint8_t w32_adm_start_service(w32_bytes name, uint32_t *out_error) {
    return adm_service_control(name, 1, out_error);
}

uint8_t w32_adm_stop_service(w32_bytes name, uint32_t *out_error) {
    return adm_service_control(name, 0, out_error);
}

/* ---- Event Log (advapi32) ------------------------------------------------ */

uint64_t w32_adm_eventlog_open(w32_bytes source) {
    w32_wide_buf wsrc;
    HANDLE h = NULL;
    const wchar_t *wsource = NULL;
    if (!w32_wide_init(&wsrc, source)) return 0;
    if (wsrc.len > 0) wsource = wsrc.ptr;
    h = OpenEventLogW(NULL, wsource);
    w32_wide_free(&wsrc);
    return (uint64_t)(uintptr_t)h;
}

uint8_t w32_adm_eventlog_record_count(uint64_t heventlog, uint32_t *out_count, uint32_t *out_oldest) {
    HANDLE h = (HANDLE)(uintptr_t)heventlog;
    DWORD count = 0, oldest = 0;
    if (!h) return 0;
    if (!GetNumberOfEventLogRecords(h, &count)) return 0;
    if (!GetOldestEventLogRecord(h, &oldest)) return 0;
    if (out_count) *out_count = (uint32_t)count;
    if (out_oldest) *out_oldest = (uint32_t)oldest;
    return 1;
}

/* ---- Locale / NLS (kernel32) --------------------------------------------- */

static uint8_t adm_locale_string_impl(DWORD lcid, DWORD lctype, gs_rref out) {
    int needed = GetLocaleInfoW(lcid, lctype, NULL, 0);
    wchar_t *buf = NULL;
    int got = 0;
    uint8_t ok = 0;
    if (needed <= 0) return 0;
    buf = (wchar_t *)malloc((size_t)needed * sizeof(wchar_t));
    if (!buf) return 0;
    got = GetLocaleInfoW(lcid, lctype, buf, needed);
    if (got > 0) {
        int len = got;
        if (len > 0 && buf[len - 1] == L'\0') len--;
        ok = w32_append_wide_as_utf8(buf, len, out);
    }
    free(buf);
    return ok;
}

uint8_t w32_adm_get_locale_string(uint32_t lcid, uint32_t lct_name_type, gs_rref out) {
    return adm_locale_string_impl((DWORD)lcid, (DWORD)lct_name_type, out);
}

uint8_t w32_adm_get_locale_english_language(uint32_t lcid, gs_rref out) {
    return adm_locale_string_impl((DWORD)lcid, (DWORD)0x0002 /* LOCALE_SENGLISHLANGUAGE */, out);
}

uint32_t w32_adm_user_lang_id(void) {
    return (uint32_t)GetUserDefaultUILanguage();
}

/* ---- Time zone (kernel32) ------------------------------------------------ */

uint8_t w32_adm_get_timezone_bias(int32_t *out_bias_minutes) {
    TIME_ZONE_INFORMATION tz;
    DWORD ret;
    memset(&tz, 0, sizeof(tz));
    ret = GetTimeZoneInformation(&tz);
    if (ret == TIME_ZONE_ID_INVALID) return 0;
    if (out_bias_minutes) {
        int32_t bias = tz.Bias;
        if (ret == TIME_ZONE_ID_DAYLIGHT) bias += tz.DaylightBias;
        *out_bias_minutes = bias;
    }
    return 1;
}

uint8_t w32_adm_get_timezone_standard_name(gs_rref out) {
    TIME_ZONE_INFORMATION tz;
    DWORD ret;
    memset(&tz, 0, sizeof(tz));
    ret = GetTimeZoneInformation(&tz);
    if (ret == TIME_ZONE_ID_INVALID) return 0;
    return w32_append_wide_as_utf8(tz.StandardName, -1, out);
}

/* ---- Version info (version.dll, lazy-loaded) ----------------------------- */

typedef DWORD (WINAPI *pfn_GetFileVersionInfoSizeW)(LPCWSTR, LPDWORD);
typedef BOOL (WINAPI *pfn_GetFileVersionInfoW)(LPCWSTR, DWORD, DWORD, LPVOID);
typedef BOOL (WINAPI *pfn_VerQueryValueW)(LPVOID, LPCWSTR, LPVOID *, PUINT);

typedef struct {
    DWORD dwSignature;
    DWORD dwStrucVersion;
    DWORD dwFileVersionMS;
    DWORD dwFileVersionLS;
    DWORD dwProductVersionMS;
    DWORD dwProductVersionLS;
    DWORD dwFileFlagsMask;
    DWORD dwFileFlags;
    DWORD dwFileOS;
    DWORD dwFileType;
    DWORD dwFileSubtype;
    DWORD dwFileDateMS;
    DWORD dwFileDateLS;
} adm_vs_fixedfileinfo;

static struct {
    int tried;
    HMODULE mod;
    pfn_GetFileVersionInfoSizeW size_fn;
    pfn_GetFileVersionInfoW get_fn;
    pfn_VerQueryValueW query_fn;
} g_adm_version_api;

static int adm_ensure_version_api(void) {
    if (g_adm_version_api.size_fn && g_adm_version_api.get_fn && g_adm_version_api.query_fn) return 1;
    if (g_adm_version_api.tried) return 0;
    g_adm_version_api.tried = 1;
    g_adm_version_api.mod = LoadLibraryW(L"version.dll");
    if (!g_adm_version_api.mod) return 0;
    g_adm_version_api.size_fn = (pfn_GetFileVersionInfoSizeW)(uintptr_t)GetProcAddress(g_adm_version_api.mod, "GetFileVersionInfoSizeW");
    g_adm_version_api.get_fn = (pfn_GetFileVersionInfoW)(uintptr_t)GetProcAddress(g_adm_version_api.mod, "GetFileVersionInfoW");
    g_adm_version_api.query_fn = (pfn_VerQueryValueW)(uintptr_t)GetProcAddress(g_adm_version_api.mod, "VerQueryValueW");
    return (g_adm_version_api.size_fn && g_adm_version_api.get_fn && g_adm_version_api.query_fn) ? 1 : 0;
}

uint8_t w32_adm_get_file_version(
    w32_bytes path,
    uint32_t *out_major,
    uint32_t *out_minor,
    uint32_t *out_build,
    uint32_t *out_revision
) {
    w32_wide_buf wpath;
    DWORD handle = 0;
    DWORD size = 0;
    void *buf = NULL;
    adm_vs_fixedfileinfo *ffi = NULL;
    UINT ffi_len = 0;
    uint8_t ok = 0;

    if (!adm_ensure_version_api()) return 0;
    if (!w32_wide_init(&wpath, path) || wpath.len == 0) {
        w32_wide_free(&wpath);
        return 0;
    }
    size = g_adm_version_api.size_fn(wpath.ptr, &handle);
    if (size == 0) {
        w32_wide_free(&wpath);
        return 0;
    }
    buf = malloc(size);
    if (!buf) {
        w32_wide_free(&wpath);
        return 0;
    }
    if (g_adm_version_api.get_fn(wpath.ptr, 0, size, buf) &&
        g_adm_version_api.query_fn(buf, L"\\", (LPVOID *)&ffi, &ffi_len) &&
        ffi && ffi_len >= sizeof(adm_vs_fixedfileinfo) &&
        ffi->dwSignature == 0xFEEF04BD) {
        if (out_major) *out_major = (uint32_t)HIWORD(ffi->dwFileVersionMS);
        if (out_minor) *out_minor = (uint32_t)LOWORD(ffi->dwFileVersionMS);
        if (out_build) *out_build = (uint32_t)HIWORD(ffi->dwFileVersionLS);
        if (out_revision) *out_revision = (uint32_t)LOWORD(ffi->dwFileVersionLS);
        ok = 1;
    }
    free(buf);
    w32_wide_free(&wpath);
    return ok;
}

/* ---- Task Scheduler (COM, ole32) ----------------------------------------- */

/* Local GUID constants (INITGUID not used; avoids ole32 lib symbol refs). */
static const GUID adm_CLSID_TaskScheduler =
    { 0x148BD697, 0xA2D6, 0x47FC, { 0x8F, 0xDB, 0x99, 0xE5, 0xA5, 0xD5, 0x5F, 0xEC } };
static const GUID adm_IID_ITaskService =
    { 0x2FABA594, 0x67F4, 0x4141, { 0xAE, 0x3C, 0x90, 0xFA, 0xD9, 0xE9, 0x84, 0xF5 } };

uint8_t w32_adm_task_scheduler_task_count(int32_t *out_count) {
    int com_owned = adm_com_init();
    ITaskService *svc = NULL;
    ITaskFolder *folder = NULL;
    void *tasks = NULL; /* ITaskCollection (SDK header name quirk); accessed via vtbl */
    BSTR path = NULL;
    LONG count = 0;
    HRESULT hr;
    uint8_t ok = 0;
    int i;

    if (com_owned < 0) return 0;
    hr = CoCreateInstance(&adm_CLSID_TaskScheduler, NULL, CLSCTX_INPROC_SERVER, &adm_IID_ITaskService, (void **)&svc);
    if (hr != S_OK || !svc) goto done;

    {
        VARIANT args[4];
        for (i = 0; i < 4; i++) {
            memset(&args[i], 0, sizeof(VARIANT));
            args[i].vt = VT_EMPTY;
        }
        hr = svc->lpVtbl->Connect(svc, args[0], args[1], args[2], args[3]);
    }
    if (hr != S_OK) goto done;

    path = adm_bstr_from_wide(L"\\");
    if (!path) goto done;
    hr = svc->lpVtbl->GetFolder(svc, path, &folder);
    adm_bstr_free(path);
    path = NULL;
    if (hr != S_OK || !folder) goto done;

    hr = folder->lpVtbl->GetTasks(folder, 0, (IRegisteredTaskCollection **)&tasks);
    if (hr != S_OK || !tasks) goto done;

    {
        typedef HRESULT (STDMETHODCALLTYPE *pfn_TC_Count)(void *, LONG *);
        hr = ((pfn_TC_Count)adm_com_vtbl(tasks)[3])(tasks, &count);
    }
    if (hr != S_OK) goto done;
    if (out_count) *out_count = (int32_t)count;
    ok = 1;

done:
    if (path) adm_bstr_free(path);
    if (tasks) adm_com_release(tasks);
    if (folder) adm_com_release(folder);
    if (svc) adm_com_release(svc);
    if (com_owned == 1) CoUninitialize();
    return ok;
}

/* ---- WMI process names (COM, ole32) -------------------------------------- */

static const GUID adm_CLSID_WbemLocator =
    { 0x4590F811, 0x1D3A, 0x11D0, { 0x89, 0x1F, 0x00, 0xAA, 0x00, 0x4B, 0x2E, 0x24 } };
static const GUID adm_IID_IWbemLocator =
    { 0xDC12A687, 0x737F, 0x11CF, { 0x88, 0x4D, 0x00, 0xAA, 0x00, 0x4B, 0x2E, 0x24 } };

uint8_t w32_adm_wmi_process_names(gs_rref out) {
    int com_owned = adm_com_init();
    IWbemLocator *locator = NULL;
    IWbemServices *svc = NULL;
    IEnumWbemClassObject *enumerator = NULL;
    BSTR namespace_bstr = NULL;
    BSTR lang_bstr = NULL;
    BSTR query_bstr = NULL;
    BSTR name_bstr = NULL;
    HRESULT hr;
    uint8_t ok = 0;
    int iter;

    if (com_owned < 0) return 0;

    hr = CoCreateInstance(&adm_CLSID_WbemLocator, NULL, CLSCTX_INPROC_SERVER, &adm_IID_IWbemLocator, (void **)&locator);
    if (hr != S_OK || !locator) goto done;

    namespace_bstr = adm_bstr_from_wide(L"ROOT\\CIMV2");
    if (!namespace_bstr) goto done;
    hr = locator->lpVtbl->ConnectServer(
        locator, namespace_bstr, NULL, NULL, NULL, 0, NULL, NULL, &svc
    );
    if (hr != S_OK || !svc) goto done;

    lang_bstr = adm_bstr_from_wide(L"WQL");
    query_bstr = adm_bstr_from_wide(L"SELECT Name FROM Win32_Process");
    if (!lang_bstr || !query_bstr) goto done;
    hr = svc->lpVtbl->ExecQuery(
        svc, lang_bstr, query_bstr,
        (LONG)(WBEM_FLAG_FORWARD_ONLY | WBEM_FLAG_RETURN_IMMEDIATELY),
        NULL, &enumerator
    );
    if (hr != S_OK || !enumerator) goto done;

    ok = 1;
    int appended_any = 0;
    for (iter = 0; iter < 8192; iter++) {
        IWbemClassObject *obj = NULL;
        ULONG returned = 0;
        VARIANT v;
        memset(&v, 0, sizeof(v));
        v.vt = VT_EMPTY;
        hr = enumerator->lpVtbl->Next(enumerator, (LONG)WBEM_INFINITE, 1, &obj, &returned);
        if (hr != S_OK || returned == 0 || !obj) {
            if (obj) adm_com_release(obj);
            break;
        }
        name_bstr = adm_bstr_from_wide(L"Name");
        if (name_bstr) {
            HRESULT ghr = obj->lpVtbl->Get(obj, name_bstr, 0, &v, NULL, NULL);
            adm_bstr_free(name_bstr);
            name_bstr = NULL;
            if (ghr == S_OK && v.vt == VT_BSTR && v.bstrVal) {
                if (!w32_append_wide_as_utf8(v.bstrVal, -1, out)) ok = 0;
                else { gs_bld_append(out, (const uint8_t *)"\n", 1); appended_any = 1; }
                adm_bstr_free_com(v.bstrVal);
                v.bstrVal = NULL;
            }
            v.vt = VT_EMPTY;
        }
        adm_com_release(obj);
        if (!ok) break;
    }

done:
    if (name_bstr) adm_bstr_free(name_bstr);
    if (query_bstr) adm_bstr_free(query_bstr);
    if (lang_bstr) adm_bstr_free(lang_bstr);
    if (namespace_bstr) adm_bstr_free(namespace_bstr);
    if (enumerator) adm_com_release(enumerator);
    if (svc) adm_com_release(svc);
    if (locator) adm_com_release(locator);
    if (com_owned == 1) CoUninitialize();
    /* Report failure when the query yielded no rows (e.g. restricted CI
       session) so callers can [SKIP] instead of seeing an empty success. */
    return (ok && appended_any) ? 1 : 0;
}
