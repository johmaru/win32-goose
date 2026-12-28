// Win32 System Administration: Service Control Manager (SCM), Event Log,
// Locale/NLS, Time Zone, File Version Info, Task Scheduler and WMI.
// Handles are closed with CloseHandle (see close() overloads below).
namespace win32;

import constants;
import types;
import raw;

let ADM_LOCID_USER_DEFAULT: u32 = 0x0400;

// --- SCM -------------------------------------------------------------------

struct Hscmanager { raw: u64 = 0 }
struct Heventlog { raw: u64 = 0 }

fn is_valid(h: Hscmanager) -> bool { h.raw != 0 }
fn is_valid(h: Heventlog) -> bool { h.raw != 0 }

extern fn shim_open_sc_manager() -> u64 = "w32_adm_open_sc_manager";
extern fn shim_close_service_handle(handle: u64) -> bool = "w32_adm_close_service_handle";
extern fn shim_enum_service_names(mgr: u64, out: u8[>..]&) -> bool = "w32_adm_enum_service_names";
extern fn shim_query_service(name: const u8[:], out_state: u32&, out_start_type: u32&) -> bool = "w32_adm_query_service";
extern fn shim_start_service(name: const u8[:], out_error: u32&) -> bool = "w32_adm_start_service";
extern fn shim_stop_service(name: const u8[:], out_error: u32&) -> bool = "w32_adm_stop_service";

fn open_sc_manager() -> Hscmanager {
    return Hscmanager { raw: shim_open_sc_manager() };
}

fn enum_service_names(mgr: Hscmanager, out: u8[>..]&) -> bool {
    return mgr.is_valid() && shim_enum_service_names(mgr.raw, out);
}

fn query_service(name: const u8[:], out_state: u32&, out_start_type: u32&) -> bool {
    return shim_query_service(name, out_state, out_start_type);
}

fn start_service(name: const u8[:], out_error: u32&) -> bool {
    return shim_start_service(name, out_error);
}

fn stop_service(name: const u8[:], out_error: u32&) -> bool {
    return shim_stop_service(name, out_error);
}

fn close(m: Hscmanager) -> bool {
    return m.is_valid() && shim_close_service_handle(m.raw);
}

// --- Event Log -------------------------------------------------------------

extern fn shim_eventlog_open(source: const u8[:]) -> u64 = "w32_adm_eventlog_open";
extern fn shim_eventlog_record_count(heventlog: u64, out_count: u32&, out_oldest: u32&) -> bool = "w32_adm_eventlog_record_count";

fn eventlog_open(source: const u8[:]) -> Heventlog {
    return Heventlog { raw: shim_eventlog_open(source) };
}

fn eventlog_record_count(h: Heventlog, out_count: u32&, out_oldest: u32&) -> bool {
    return h.is_valid() && shim_eventlog_record_count(h.raw, out_count, out_oldest);
}

fn close(h: Heventlog) -> bool {
    return h.is_valid() && shim_close_service_handle(h.raw);
}

// --- Locale / NLS ----------------------------------------------------------

extern fn shim_get_locale_string(lcid: u32, lct_name_type: u32, out: u8[>..]&) -> bool = "w32_adm_get_locale_string";
extern fn shim_get_locale_english_language(lcid: u32, out: u8[>..]&) -> bool = "w32_adm_get_locale_english_language";
extern fn user_lang_id() -> u32 = "w32_adm_user_lang_id";

fn get_locale_string(lcid: u32, lct_name_type: u32, out: u8[>..]&) -> bool {
    return shim_get_locale_string(lcid, lct_name_type, out);
}

fn get_locale_english_language(lcid: u32, out: u8[>..]&) -> bool {
    return shim_get_locale_english_language(lcid, out);
}

// --- Time Zone -------------------------------------------------------------

extern fn shim_get_timezone_bias(out_bias_minutes: i32&) -> bool = "w32_adm_get_timezone_bias";
extern fn shim_get_timezone_standard_name(out: u8[>..]&) -> bool = "w32_adm_get_timezone_standard_name";

fn get_timezone_bias(out_bias_minutes: i32&) -> bool {
    return shim_get_timezone_bias(out_bias_minutes);
}

fn get_timezone_standard_name(out: u8[>..]&) -> bool {
    return shim_get_timezone_standard_name(out);
}

// --- File Version Info (version.dll, lazy-loaded in C) ---------------------

extern fn shim_get_file_version(
    path: const u8[:],
    out_major: u32&,
    out_minor: u32&,
    out_build: u32&,
    out_revision: u32&
) -> bool = "w32_adm_get_file_version";

fn get_file_version(
    path: const u8[:],
    out_major: u32&,
    out_minor: u32&,
    out_build: u32&,
    out_revision: u32&
) -> bool {
    return shim_get_file_version(path, out_major, out_minor, out_build, out_revision);
}

// --- Task Scheduler & WMI (COM) ---------------------------------------------

extern fn shim_task_scheduler_task_count(out_count: i32&) -> bool = "w32_adm_task_scheduler_task_count";
extern fn shim_wmi_process_names(out: u8[>..]&) -> bool = "w32_adm_wmi_process_names";

fn task_scheduler_task_count(out_count: i32&) -> bool {
    return shim_task_scheduler_task_count(out_count);
}

fn wmi_process_names(out: u8[>..]&) -> bool {
    return shim_wmi_process_names(out);
}
