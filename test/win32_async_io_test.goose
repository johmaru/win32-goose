// Standalone test for async_io: sleeper thread, IOCP post/get, overlapped file I/O.
import std;
import win32 from "..";

fn main() {
    // --- IOCP post/get roundtrip (plus a timeout check first) ---
    let port = win32::create_iocp(0);
    assert(port.is_valid());

    var t_key: u64 = 0;
    var t_bytes: u32 = 0;
    var t_id: u64 = 0;
    assert(!port.iocp_get(20, t_key, t_bytes, t_id)); // timeout: empty queue

    assert(port.iocp_post(0x1122334455667788, 4242, 0xCAFEBABE));
    var key: u64 = 0;
    var nbytes: u32 = 0;
    var oid: u64 = 0;
    assert(port.iocp_get(1000, key, nbytes, oid));
    assert(key == 0x1122334455667788);
    assert(nbytes == 4242);
    assert(oid == 0xCAFEBABE);
    assert(port.close());
    print("[OK] IOCP post/get roundtrip");

    // --- Sleeper thread: join + exit code == delay ---
    let th, tid = win32::create_sleeper_thread(25);
    assert(th.is_valid());
    assert(tid != 0);
    assert(th.wait() == win32::WAIT_OBJECT_0);
    var code: u32 = 0;
    assert(th.thread_exit_code(code));
    assert(code == 25);
    assert(th.close());
    print("[OK] sleeper thread join + exit code (tid=", tid, ")");

    // --- Overlapped async file write/read roundtrip ---
    let tmp = win32::temp_dir();
    assert(tmp.len > 0);
    var dir: u8[>..] = [];
    format(dir, tmp, "win32_goose_aio_test_", win32::GetCurrentProcessId());
    if !win32::dir_exists(dir) {
        assert(win32::create_directory(dir));
    }
    var path: u8[>..] = [];
    format(path, dir, "\\async_io.bin");

    let f = win32::create_file_async(path);
    assert(f.is_valid());
    var written: u32 = 0;
    assert(f.async_write(0, "async-io", written));
    assert(written == 8);

    var rbuf: u8[64] = [0; 64];
    var got: u32 = 0;
    assert(f.async_read(0, rbuf, got));
    assert(got == 8);
    assert(rbuf[..(got as i64)] == "async-io");
    assert(f.close());

    assert(win32::delete_file(path));
    assert(win32::remove_directory(dir));
    print("[OK] overlapped async file write/read roundtrip");

    print("ALL ASYNC_IO TESTS PASSED");
}
