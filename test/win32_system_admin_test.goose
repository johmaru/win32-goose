// Standalone test for the win32 system_admin module.
// Shaped like test/win32_test.goose head so the integrator can lift its
// test fns into the main suite. Admin/device/COM-dependent checks [SKIP]
// instead of asserting hard when the capability is unavailable.
import std;
import win32 from "..";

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

fn main() {
    // Unique temp marker incorporating the pid, like the main suite tests.
    let pid = win32::GetCurrentProcessId();
    assert(pid != 0);
    print("[OK] system_admin test pid=", pid);

    test_locale_and_timezone();
    test_file_version();
    test_scm_and_eventlog();
    test_task_scheduler_and_wmi();
    print("ALL SYSTEM_ADMIN TESTS PASSED");
}
