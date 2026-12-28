#include <stdlib.h>
#include <string.h>

#include "win32_internal.h"
#include <aclapi.h>

/* ---- Process handles and remote memory ------------------------------------ */

uint64_t w32_open_process(uint32_t access, uint32_t pid) {
    HANDLE h = OpenProcess((DWORD)access, FALSE, (DWORD)pid);
    return (uint64_t)(uintptr_t)h;
}

uint8_t w32_read_process_memory(uint64_t hproc, uint64_t addr, w32_mut_bytes buf, uint32_t *out_read) {
    if (!out_read) return 0;
    *out_read = 0;
    if (!hproc || !buf.data || buf.len <= 0 || buf.len > 0x7FFFFFFFLL) return 0;
    SIZE_T got = 0;
    BOOL ok = ReadProcessMemory(
        (HANDLE)(uintptr_t)hproc,
        (LPCVOID)(uintptr_t)addr,
        buf.data,
        (SIZE_T)buf.len,
        &got
    );
    *out_read = (uint32_t)got;
    return ok ? 1 : 0;
}

uint8_t w32_write_process_memory(uint64_t hproc, uint64_t addr, w32_bytes data, uint32_t *out_written) {
    if (!out_written) return 0;
    *out_written = 0;
    if (!hproc || !data.data || data.len <= 0 || data.len > 0x7FFFFFFFLL) return 0;
    SIZE_T done = 0;
    BOOL ok = WriteProcessMemory(
        (HANDLE)(uintptr_t)hproc,
        (LPVOID)(uintptr_t)addr,
        data.data,
        (SIZE_T)data.len,
        &done
    );
    *out_written = (uint32_t)done;
    return ok ? 1 : 0;
}

/* ---- Debugging ------------------------------------------------------------ */

uint8_t w32_debug_active_process(uint32_t pid) {
    return DebugActiveProcess((DWORD)pid) ? 1 : 0;
}

uint8_t w32_debug_stop_process(uint32_t pid) {
    return DebugActiveProcessStop((DWORD)pid) ? 1 : 0;
}

uint8_t w32_wait_debug_event(uint32_t timeout_ms, w32_debug_event *out) {
    if (!out) return 0;
    memset(out, 0, sizeof(*out));
    DEBUG_EVENT ev;
    memset(&ev, 0, sizeof(ev));
    if (!WaitForDebugEvent(&ev, (DWORD)timeout_ms)) return 0;
    out->code = (uint32_t)ev.dwDebugEventCode;
    out->pid = (uint32_t)ev.dwProcessId;
    out->tid = (uint32_t)ev.dwThreadId;
    if (ev.dwDebugEventCode == EXCEPTION_DEBUG_EVENT) {
        out->addr = (uint64_t)(uintptr_t)ev.u.Exception.ExceptionRecord.ExceptionAddress;
    } else {
        out->addr = 0;
    }
    return 1;
}

/* ---- Job objects ---------------------------------------------------------- */

uint64_t w32_create_job_object(w32_bytes name) {
    w32_wide_buf wb;
    const wchar_t *wname = NULL;
    if (name.data && name.len > 0) {
        if (!w32_wide_init(&wb, name)) return 0;
        wname = wb.ptr;
    } else {
        wb.ptr = NULL;
        wb.len = 0;
    }
    HANDLE h = CreateJobObjectW(NULL, wname);
    if (wname) w32_wide_free(&wb);
    return (uint64_t)(uintptr_t)h;
}

uint8_t w32_assign_process_to_job(uint64_t job, uint64_t hproc) {
    if (!job || !hproc) return 0;
    return AssignProcessToJobObject((HANDLE)(uintptr_t)job, (HANDLE)(uintptr_t)hproc) ? 1 : 0;
}

uint8_t w32_set_job_memory_limit(uint64_t job, uint64_t bytes) {
    if (!job) return 0;
    JOBOBJECT_EXTENDED_LIMIT_INFORMATION info;
    memset(&info, 0, sizeof(info));
    info.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_PROCESS_MEMORY;
    info.ProcessMemoryLimit = (SIZE_T)bytes;
    return SetInformationJobObject(
        (HANDLE)(uintptr_t)job,
        JobObjectExtendedLimitInformation,
        &info,
        (DWORD)sizeof(info)
    ) ? 1 : 0;
}

/* ---- Access tokens (advapi32) --------------------------------------------- */

uint8_t w32_open_process_token(uint64_t hproc, uint32_t access, uint64_t *out_token) {
    if (!hproc || !out_token) return 0;
    *out_token = 0;
    HANDLE token = NULL;
    BOOL ok = OpenProcessToken((HANDLE)(uintptr_t)hproc, (DWORD)access, &token);
    if (!ok) return 0;
    *out_token = (uint64_t)(uintptr_t)token;
    return 1;
}

uint8_t w32_token_is_elevated(uint64_t token, uint8_t *out_elevated) {
    if (!token || !out_elevated) return 0;
    TOKEN_ELEVATION elev;
    memset(&elev, 0, sizeof(elev));
    DWORD needed = 0;
    BOOL ok = GetTokenInformation(
        (HANDLE)(uintptr_t)token,
        TokenElevation,
        &elev,
        (DWORD)sizeof(elev),
        &needed
    );
    if (!ok) return 0;
    *out_elevated = elev.TokenIsElevated ? 1 : 0;
    return 1;
}

/* Returns 0 on success, 1 when the privilege name lookup fails, and
   2 when AdjustTokenPrivileges fails or reports the privilege was
   not assigned (ERROR_NOT_ALL_ASSIGNED). */
int32_t w32_enable_token_privilege(uint64_t token, w32_bytes name, uint8_t enable) {
    if (!token) return 2;
    w32_wide_buf wb;
    if (!w32_wide_init(&wb, name) || wb.len == 0) {
        w32_wide_free(&wb);
        return 1;
    }
    LUID luid;
    memset(&luid, 0, sizeof(luid));
    if (!LookupPrivilegeValueW(NULL, wb.ptr, &luid)) {
        w32_wide_free(&wb);
        return 1;
    }
    w32_wide_free(&wb);

    TOKEN_PRIVILEGES tp;
    memset(&tp, 0, sizeof(tp));
    tp.PrivilegeCount = 1;
    tp.Privileges[0].Luid = luid;
    tp.Privileges[0].Attributes = enable ? SE_PRIVILEGE_ENABLED : 0;

    SetLastError(0);
    if (!AdjustTokenPrivileges((HANDLE)(uintptr_t)token, FALSE, &tp, 0, NULL, NULL)) {
        return 2;
    }
    if (GetLastError() == ERROR_NOT_ALL_ASSIGNED) return 2;
    return 0;
}

/* ---- File security descriptor: owner and size (advapi32) ------------------ */

uint8_t w32_get_file_owner(w32_bytes path, gs_rref out) {
    w32_wide_buf wb;
    if (!w32_wide_init(&wb, path) || wb.len == 0) {
        w32_wide_free(&wb);
        return 0;
    }
    PSID owner = NULL;
    PSECURITY_DESCRIPTOR sd = NULL;
    DWORD st = GetNamedSecurityInfoW(
        wb.ptr,
        SE_FILE_OBJECT,
        OWNER_SECURITY_INFORMATION,
        &owner,
        NULL,
        NULL,
        NULL,
        &sd
    );
    if (st != ERROR_SUCCESS) {
        w32_wide_free(&wb);
        return 0;
    }

    uint8_t ok = 0;
    DWORD name_cap = 256;
    DWORD domain_cap = 256;
    wchar_t *name_buf = (wchar_t *)malloc((size_t)name_cap * sizeof(wchar_t));
    wchar_t *domain_buf = (wchar_t *)malloc((size_t)domain_cap * sizeof(wchar_t));
    if (name_buf && domain_buf) {
        for (int attempt = 0; attempt < 4; attempt++) {
            DWORD name_len = name_cap;
            DWORD domain_len = domain_cap;
            SID_NAME_USE use;
            memset(&use, 0, sizeof(use));
            SetLastError(0);
            BOOL lok = LookupAccountSidW(NULL, owner, name_buf, &name_len, domain_buf, &domain_len, &use);
            if (lok) {
                ok = 1;
                if (domain_buf[0] != L'\0') {
                    ok = w32_append_wide_as_utf8(domain_buf, -1, out);
                    if (ok) ok = w32_append_wide_as_utf8(L"\\", 1, out);
                }
                if (ok) ok = w32_append_wide_as_utf8(name_buf, -1, out);
                break;
            }
            if (GetLastError() != ERROR_INSUFFICIENT_BUFFER) break;
            int grew = 0;
            if (name_len > name_cap) {
                wchar_t *nb = (wchar_t *)realloc(name_buf, (size_t)name_len * sizeof(wchar_t));
                if (nb) {
                    name_buf = nb;
                    name_cap = name_len;
                    grew = 1;
                }
            }
            if (domain_len > domain_cap) {
                wchar_t *db = (wchar_t *)realloc(domain_buf, (size_t)domain_len * sizeof(wchar_t));
                if (db) {
                    domain_buf = db;
                    domain_cap = domain_len;
                    grew = 1;
                }
            }
            if (!grew) break;
        }
    }
    free(name_buf);
    free(domain_buf);
    if (sd) LocalFree(sd);
    w32_wide_free(&wb);
    return ok;
}

uint8_t w32_get_security_descriptor_size(w32_bytes path, uint32_t *out_size) {
    if (!out_size) return 0;
    *out_size = 0;
    w32_wide_buf wb;
    if (!w32_wide_init(&wb, path) || wb.len == 0) {
        w32_wide_free(&wb);
        return 0;
    }
    PSID owner = NULL;
    PSECURITY_DESCRIPTOR sd = NULL;
    DWORD st = GetNamedSecurityInfoW(
        wb.ptr,
        SE_FILE_OBJECT,
        OWNER_SECURITY_INFORMATION,
        &owner,
        NULL,
        NULL,
        NULL,
        &sd
    );
    w32_wide_free(&wb);
    if (st != ERROR_SUCCESS) return 0;
    *out_size = (uint32_t)GetSecurityDescriptorLength(sd);
    if (sd) LocalFree(sd);
    return 1;
}
