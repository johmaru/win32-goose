// Win32 Process Security: OpenProcess / remote memory, debugging,
// job objects, access tokens, and file security descriptor owner/size.
namespace win32;

import constants;
import types;
import raw;

// --- Process access rights (PROCESS_*) --------------------------------------
let PROCESS_TERMINATE: u32 = 0x0001;
let PROCESS_CREATE_THREAD: u32 = 0x0002;
let PROCESS_SET_SESSIONID: u32 = 0x0004;
let PROCESS_VM_OPERATION: u32 = 0x0008;
let PROCESS_VM_READ: u32 = 0x0010;
let PROCESS_VM_WRITE: u32 = 0x0020;
let PROCESS_DUP_HANDLE: u32 = 0x0040;
let PROCESS_CREATE_PROCESS: u32 = 0x0080;
let PROCESS_SET_QUOTA: u32 = 0x0100;
let PROCESS_SET_INFORMATION: u32 = 0x0200;
let PROCESS_QUERY_INFORMATION: u32 = 0x0400;
let PROCESS_SUSPEND_RESUME: u32 = 0x0800;
let PROCESS_QUERY_LIMITED_INFORMATION: u32 = 0x1000;
let PROCESS_ALL_ACCESS: u32 = 0x001F0FFF;

// --- Token access rights (TOKEN_*) ------------------------------------------
let TOKEN_ASSIGN_PRIMARY: u32 = 0x0001;
let TOKEN_DUPLICATE: u32 = 0x0002;
let TOKEN_IMPERSONATE: u32 = 0x0004;
let TOKEN_QUERY: u32 = 0x0008;
let TOKEN_QUERY_SOURCE: u32 = 0x0010;
let TOKEN_ADJUST_PRIVILEGES: u32 = 0x0020;
let TOKEN_ADJUST_GROUPS: u32 = 0x0040;
let TOKEN_ADJUST_DEFAULT: u32 = 0x0080;
let TOKEN_ADJUST_SESSIONID: u32 = 0x0100;
let TOKEN_ALL_ACCESS: u32 = 0x000F01FF;

// --- Job object rights / limit flags ----------------------------------------
let JOB_OBJECT_ASSIGN_PROCESS: u32 = 0x0001;
let JOB_OBJECT_SET_ATTRIBUTES: u32 = 0x0002;
let JOB_OBJECT_QUERY: u32 = 0x0004;
let JOB_OBJECT_TERMINATE: u32 = 0x0008;
let JOB_OBJECT_SET_SECURITY_ATTRIBUTES: u32 = 0x0010;
let JOB_OBJECT_LIMIT_PROCESS_MEMORY: u32 = 0x00000100;

// --- Debug event codes (subset) ---------------------------------------------
let EXCEPTION_DEBUG_EVENT: u32 = 1;

// Must match w32_debug_event in include/win32_shim.h (packed).
struct DebugEventInfo {
    code: u32 = 0,
    pid: u32 = 0,
    tid: u32 = 0,
    addr: u64 = 0,
}

// Opaque handle wrappers for access tokens and job objects.
struct Htoken { raw: u64 = 0 }
struct Hjob { raw: u64 = 0 }

fn is_valid(t: Htoken) -> bool { t.raw != 0 }
fn is_valid(j: Hjob) -> bool { j.raw != 0 }

// --- Raw shim bindings (src/win32_process_sec.c) ----------------------------

extern fn shim_open_process(access: u32, pid: u32) -> u64 = "w32_open_process";
extern fn shim_read_process_memory(hproc: u64, addr: u64, buf: u8[:], out_read: u32&) -> bool = "w32_read_process_memory";
extern fn shim_write_process_memory(hproc: u64, addr: u64, data: const u8[:], out_written: u32&) -> bool = "w32_write_process_memory";

extern fn debug_active_process(pid: u32) -> bool = "w32_debug_active_process";
extern fn debug_stop_process(pid: u32) -> bool = "w32_debug_stop_process";
extern fn wait_debug_event(timeout_ms: u32, out: DebugEventInfo&) -> bool = "w32_wait_debug_event";

extern fn shim_create_job_object(name: const u8[:]) -> u64 = "w32_create_job_object";
extern fn shim_assign_process_to_job(job: u64, hproc: u64) -> bool = "w32_assign_process_to_job";
extern fn shim_set_job_memory_limit(job: u64, bytes: u64) -> bool = "w32_set_job_memory_limit";

extern fn shim_open_process_token(hproc: u64, access: u32, out_token: u64&) -> bool = "w32_open_process_token";
extern fn shim_token_is_elevated(token: u64, out_elevated: bool&) -> bool = "w32_token_is_elevated";
extern fn shim_enable_token_privilege(token: u64, name: const u8[:], enable: bool) -> i32 = "w32_enable_token_privilege";

extern fn shim_get_file_owner(path: const u8[:], out: u8[>..]&) -> bool = "w32_get_file_owner";
extern fn shim_get_security_descriptor_size(path: const u8[:], out_size: u32&) -> bool = "w32_get_security_descriptor_size";

// --- Process handles and remote memory --------------------------------------

// Opens a process by id. Returns an invalid Hprocess (raw == 0) on failure;
// close it with the existing Hprocess close() from system.goose.
fn open_process(access: u32, pid: u32) -> Hprocess {
    return Hprocess { raw: shim_open_process(access, pid) };
}

fn read_process_memory(p: Hprocess, addr: u64, buf: u8[:], out_read: u32&) -> bool {
    return p.is_valid() && shim_read_process_memory(p.raw, addr, buf, out_read);
}

fn write_process_memory(p: Hprocess, addr: u64, data: const u8[:], out_written: u32&) -> bool {
    return p.is_valid() && shim_write_process_memory(p.raw, addr, data, out_written);
}

// --- Job objects ------------------------------------------------------------

fn create_job_object(name: const u8[:] = "") -> Hjob {
    return Hjob { raw: shim_create_job_object(name) };
}

fn assign_process_to_job(job: Hjob, proc: Hprocess) -> bool {
    return job.is_valid() && proc.is_valid() && shim_assign_process_to_job(job.raw, proc.raw);
}

fn set_job_memory_limit(job: Hjob, bytes: u64) -> bool {
    return job.is_valid() && shim_set_job_memory_limit(job.raw, bytes);
}

fn close(j: Hjob) -> bool {
    return j.is_valid() && CloseHandle(j.raw) != 0;
}

// --- Access tokens ----------------------------------------------------------

// Opens the access token of `proc`. The default access is enough to query
// elevation and adjust privileges on the caller's own token.
fn open_process_token(proc: Hprocess, access: u32 = TOKEN_QUERY | TOKEN_ADJUST_PRIVILEGES) -> Htoken {
    guard proc.is_valid() else { return Htoken {}; }
    var raw: u64 = 0;
    if shim_open_process_token(proc.raw, access, raw) {
        return Htoken { raw: raw };
    }
    return Htoken {};
}

fn token_is_elevated(t: Htoken, out_elevated: bool&) -> bool {
    return t.is_valid() && shim_token_is_elevated(t.raw, out_elevated);
}

// Enables (or disables) a named privilege such as "SeDebugPrivilege".
// Returns 0 on success, 1 when the privilege name cannot be found, and
// 2 when the adjustment fails or the privilege is not assigned to the token.
fn enable_token_privilege(t: Htoken, name: const u8[:], enable: bool = true) -> i32 {
    guard t.is_valid() else { return 2; }
    return shim_enable_token_privilege(t.raw, name, enable);
}

fn close(t: Htoken) -> bool {
    return t.is_valid() && CloseHandle(t.raw) != 0;
}

// --- File security descriptor ------------------------------------------------

// Appends the owner of `path` as "DOMAIN\user" (or just the user name when
// the account has no domain) to `out`.
fn get_file_owner(path: const u8[:], out: u8[>..]&) -> bool {
    return shim_get_file_owner(path, out);
}

fn file_owner(path: const u8[:]) -> u8[>..] {
    var out: u8[>..] = [];
    shim_get_file_owner(path, out);
    return out;
}

fn get_security_descriptor_size(path: const u8[:], out_size: u32&) -> bool {
    return shim_get_security_descriptor_size(path, out_size);
}
