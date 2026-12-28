// Win32 asynchronous I/O primitives: sleeper threads (CreateThread/Sleep),
// I/O completion ports (CreateIoCompletionPort/PostQueuedCompletionStatus/
// GetQueuedCompletionStatus), and overlapped file I/O (FILE_FLAG_OVERLAPPED
// with OVERLAPPED + GetOverlappedResult synchronous completion).
namespace win32;

import constants;
import types;
import raw;

// FILE_FLAG_OVERLAPPED is not defined in constants.goose.
let FILE_FLAG_OVERLAPPED: u32 = 0x40000000;

extern fn shim_aio_thread_create_sleeper(delay_ms: u32, out_thread_id: u32&) -> u64 = "w32_aio_thread_create_sleeper";
extern fn shim_aio_thread_exit_code(hthread: u64, out_code: u32&) -> bool = "w32_aio_thread_exit_code";
extern fn shim_aio_create_iocp(max_threads: i32) -> u64 = "w32_aio_create_iocp";
extern fn shim_aio_iocp_post(port: u64, key: u64, bytes: u32, overlapped_id: u64) -> bool = "w32_aio_iocp_post";
extern fn shim_aio_iocp_get(port: u64, timeout_ms: u32, out_key: u64&, out_bytes: u32&, out_id: u64&) -> bool = "w32_aio_iocp_get";
extern fn shim_aio_create_file_async(path: const u8[:]) -> u64 = "w32_aio_create_file_async";
extern fn shim_aio_async_write(hfile: u64, offset: i64, data: const u8[:], out_written: u32&) -> bool = "w32_aio_async_write";
extern fn shim_aio_async_read(hfile: u64, offset: i64, buf: u8[:], out_read: u32&) -> bool = "w32_aio_async_read";

// --- Hthread (sleeper thread) ------------------------------------------------

struct Hthread { raw: u64 = 0 }
struct Hiocp { raw: u64 = 0 }

fn is_valid(t: Hthread) -> bool { t.raw != 0 }
fn is_valid(p: Hiocp) -> bool { p.raw != 0 }

// Creates a thread that sleeps for `delay_ms` ms and then exits with exit
// code == delay_ms. Returns (handle, thread_id).
fn create_sleeper_thread(delay_ms: u32 = 0) -> Hthread, u32 {
    var thread_id: u32 = 0;
    let raw = shim_aio_thread_create_sleeper(delay_ms, thread_id);
    return Hthread { raw }, thread_id;
}

fn wait(t: Hthread, timeout_ms: u32 = INFINITE) -> u32 {
    return WaitForSingleObject(t.raw, timeout_ms);
}

fn thread_exit_code(t: Hthread, out_code: u32&) -> bool {
    return t.is_valid() && shim_aio_thread_exit_code(t.raw, out_code);
}

fn close(t: Hthread) -> bool {
    return t.is_valid() && CloseHandle(t.raw) != 0;
}

// --- Hiocp (I/O completion port) ---------------------------------------------

fn create_iocp(max_threads: i32 = 0) -> Hiocp {
    return Hiocp { raw: shim_aio_create_iocp(max_threads) };
}

fn iocp_post(p: Hiocp, key: u64, bytes: u32, overlapped_id: u64) -> bool {
    return p.is_valid() && shim_aio_iocp_post(p.raw, key, bytes, overlapped_id);
}

// Returns false on timeout (WAIT_TIMEOUT) when no packet arrives in time.
fn iocp_get(p: Hiocp, timeout_ms: u32, out_key: u64&, out_bytes: u32&, out_id: u64&) -> bool {
    return p.is_valid() && shim_aio_iocp_get(p.raw, timeout_ms, out_key, out_bytes, out_id);
}

fn close(p: Hiocp) -> bool {
    return p.is_valid() && CloseHandle(p.raw) != 0;
}

// --- Async (overlapped) file I/O ---------------------------------------------
// The file is opened GENERIC_READ|GENERIC_WRITE with FILE_FLAG_OVERLAPPED and
// CREATE_ALWAYS. Each operation is issued with its own OVERLAPPED + event and
// waited to synchronous completion via GetOverlappedResult.

fn create_file_async(path: const u8[:]) -> Hfile {
    return Hfile { raw: shim_aio_create_file_async(path) };
}

fn async_write(f: Hfile, offset: i64, data: const u8[:], out_written: u32&) -> bool {
    return f.is_valid() && shim_aio_async_write(f.raw, offset, data, out_written);
}

fn async_read(f: Hfile, offset: i64, buf: u8[:], out_read: u32&) -> bool {
    return f.is_valid() && shim_aio_async_read(f.raw, offset, buf, out_read);
}
