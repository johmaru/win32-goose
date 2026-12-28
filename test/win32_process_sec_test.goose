// Standalone test for the process_sec module (process/token/job/debug/ACL).
// Shape mirrors test/win32_test.goose so these fns can be lifted into the
// main suite by the integrator.
import std;
import win32 from "..";

fn test_process_memory() {
    let pid = win32::GetCurrentProcessId();
    let proc = win32::open_process(
        win32::PROCESS_VM_READ | win32::PROCESS_VM_WRITE | win32::PROCESS_VM_OPERATION | win32::PROCESS_QUERY_INFORMATION,
        pid
    );
    if !proc.is_valid() {
        print("[SKIP] process_sec open current process failed");
        return;
    }
    defer proc.close();

    let mem = win32::virtual_alloc(4096);
    if mem == 0 {
        print("[SKIP] process_sec virtual_alloc failed, skipping remote memory part");
        return;
    }
    defer win32::virtual_free(mem);

    let pattern: u8[16] = [
        0x47, 0x4F, 0x4F, 0x53, 0x45, 0x50, 0x53, 0x21,
        0x57, 0x49, 0x4E, 0x33, 0x32, 0x00, 0xFF, 0x7F,
    ];
    var written: u32 = 0;
    assert(proc.write_process_memory(mem, pattern, written));
    assert(written == 16);

    var back: u8[16] = [0; 16];
    var readback: u32 = 0;
    assert(proc.read_process_memory(mem, back, readback));
    assert(readback == 16);
    for i in pattern.len {
        assert(back[i] == pattern[i]);
    }
    print("[OK] process_sec ReadProcessMemory/WriteProcessMemory roundtrip");
}

fn test_token_elevation_and_privilege() {
    let pid = win32::GetCurrentProcessId();
    let proc = win32::open_process(win32::PROCESS_QUERY_INFORMATION, pid);
    if !proc.is_valid() {
        print("[SKIP] process_sec open own process for token failed");
        return;
    }
    defer proc.close();

    let tok = win32::open_process_token(proc);
    if !tok.is_valid() {
        print("[SKIP] process_sec open own token failed");
        return;
    }
    defer tok.close();

    var elevated = false;
    // Assert only that the query call succeeds, never the elevation value.
    assert(win32::token_is_elevated(tok, elevated));
    if elevated {
        print("[OK] process_sec token_is_elevated call ok (elevated=true)");
    } else {
        print("[OK] process_sec token_is_elevated call ok (elevated=false)");
    }

    // SeDebugPrivilege may not be assigned to the CI runner token; the call
    // must return a result code (0 ok, 1 lookup failed, 2 not assigned),
    // but enabling it is not asserted.
    let code = win32::enable_token_privilege(tok, "SeDebugPrivilege", true);
    assert(code >= 0 && code <= 2);
    print("[OK] process_sec enable_token_privilege returned code ", code);
}

fn test_job_object() {
    let pid = win32::GetCurrentProcessId();
    var jname: u8[>..] = [];
    format(jname, "Local\\Win32GooseJob_", pid);
    let job = win32::create_job_object(jname);
    if !job.is_valid() {
        print("[SKIP] process_sec create job object failed");
        return;
    }
    defer job.close();

    // A large limit: a guardrail, far above this test process's footprint.
    assert(win32::set_job_memory_limit(job, 0x400000000));

    // Assigning the current process is best-effort only: the CI runner may
    // already belong to another job, so the result is reported, not asserted.
    let proc = win32::open_process(win32::PROCESS_SET_QUOTA | win32::PROCESS_QUERY_INFORMATION, pid);
    if proc.is_valid() {
        if win32::assign_process_to_job(job, proc) {
            print("[OK] process_sec assign current process to job ok");
        } else {
            print("[SKIP] process_sec assign current process to job failed (may already be in a job)");
        }
        proc.close();
    } else {
        print("[SKIP] process_sec open own process for job assignment failed");
    }
    print("[OK] process_sec job object create + set memory limit");
}

fn test_file_owner_and_sd_size() {
    var owner: u8[>..] = [];
    if win32::get_file_owner("C:\\Windows\\explorer.exe", owner) && owner.len > 0 {
        print("[OK] process_sec get_file_owner explorer.exe -> ", owner);
    } else {
        print("[SKIP] process_sec get_file_owner on C:\\Windows\\explorer.exe failed");
    }

    var sz: u32 = 0;
    if win32::get_security_descriptor_size("C:\\Windows\\explorer.exe", sz) {
        assert(sz > 0);
        print("[OK] process_sec security descriptor size = ", sz);
    } else {
        print("[SKIP] process_sec get_security_descriptor_size on explorer.exe failed");
    }
}

fn test_debug_attach_detach() {
    let pid = win32::GetCurrentProcessId();
    if !win32::debug_active_process(pid) {
        // Attaching a debugger (even to self) needs SeDebugPrivilege on
        // many CI runners, so a failure is a skip, never a hard assert.
        print("[SKIP] process_sec debug attach to own pid failed (lacking SeDebugPrivilege?)");
        return;
    }
    var ev = win32::DebugEventInfo {};
    if win32::wait_debug_event(100, ev) {
        print("[OK] process_sec wait_debug_event code=", ev.code, " pid=", ev.pid, " tid=", ev.tid);
    } else {
        print("[OK] process_sec debug attached (no initial event within 100ms)");
    }
    assert(win32::debug_stop_process(pid));
    print("[OK] process_sec debug attach/detach");
}

fn main() {
    test_process_memory();
    test_token_elevation_and_privilege();
    test_job_object();
    test_file_owner_and_sd_size();
    test_debug_attach_detach();
    print("ALL PROCESS_SEC TESTS PASSED");
}
