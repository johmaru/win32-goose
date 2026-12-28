#include <stdlib.h>
#include <string.h>

#include "win32_internal.h"

/* ---- Sleeper thread -------------------------------------------------------- */

static DWORD WINAPI w32_aio_sleeper_proc(LPVOID param) {
    uint32_t delay_ms = *(uint32_t *)param;
    free(param);
    Sleep((DWORD)delay_ms);
    return (DWORD)delay_ms;
}

uint64_t w32_aio_thread_create_sleeper(uint32_t delay_ms, uint32_t *out_thread_id) {
    if (out_thread_id) *out_thread_id = 0;
    uint32_t *param = (uint32_t *)malloc(sizeof(uint32_t));
    if (!param) return 0;
    *param = delay_ms;
    DWORD thread_id = 0;
    HANDLE h = CreateThread(NULL, 0, w32_aio_sleeper_proc, param, 0, &thread_id);
    if (!h) {
        free(param);
        return 0;
    }
    if (out_thread_id) *out_thread_id = (uint32_t)thread_id;
    return (uint64_t)(uintptr_t)h;
}

uint8_t w32_aio_thread_exit_code(uint64_t hthread, uint32_t *out_code) {
    if (!hthread || !out_code) return 0;
    DWORD code = 0;
    if (!GetExitCodeThread((HANDLE)(uintptr_t)hthread, &code)) return 0;
    *out_code = (uint32_t)code;
    return 1;
}

/* ---- I/O completion port --------------------------------------------------- */

uint64_t w32_aio_create_iocp(int32_t max_threads) {
    DWORD concurrency = max_threads > 0 ? (DWORD)max_threads : 0;
    HANDLE h = CreateIoCompletionPort(INVALID_HANDLE_VALUE, NULL, 0, concurrency);
    if (!h) return 0;
    return (uint64_t)(uintptr_t)h;
}

uint8_t w32_aio_iocp_post(uint64_t port, uint64_t key, uint32_t bytes, uint64_t overlapped_id) {
    if (!port) return 0;
    /* overlapped_id is carried as the opaque LPOVERLAPPED token and never
       dereferenced; 0 maps to NULL, which GetQueuedCompletionStatus reports
       back as overlapped_id 0. */
    LPOVERLAPPED overlapped = (LPOVERLAPPED)(uintptr_t)overlapped_id;
    return PostQueuedCompletionStatus(
        (HANDLE)(uintptr_t)port,
        (DWORD)bytes,
        (ULONG_PTR)key,
        overlapped
    ) ? 1 : 0;
}

uint8_t w32_aio_iocp_get(
    uint64_t port,
    uint32_t timeout_ms,
    uint64_t *out_key,
    uint32_t *out_bytes,
    uint64_t *out_id
) {
    if (!port || !out_key || !out_bytes || !out_id) return 0;
    *out_key = 0;
    *out_bytes = 0;
    *out_id = 0;
    DWORD bytes = 0;
    ULONG_PTR key = 0;
    LPOVERLAPPED overlapped = NULL;
    BOOL ok = GetQueuedCompletionStatus(
        (HANDLE)(uintptr_t)port,
        &bytes,
        &key,
        &overlapped,
        (DWORD)timeout_ms
    );
    if (!ok) return 0; /* includes WAIT_TIMEOUT */
    *out_key = (uint64_t)key;
    *out_bytes = (uint32_t)bytes;
    *out_id = (uint64_t)(uintptr_t)overlapped;
    return 1;
}

/* ---- Async (overlapped) file I/O ------------------------------------------- */

uint64_t w32_aio_create_file_async(w32_bytes path) {
    w32_wide_buf wb;
    if (!w32_wide_init(&wb, path) || wb.len == 0) {
        w32_wide_free(&wb);
        return 0;
    }
    HANDLE h = CreateFileW(
        wb.ptr,
        GENERIC_READ | GENERIC_WRITE,
        FILE_SHARE_READ | FILE_SHARE_WRITE,
        NULL,
        CREATE_ALWAYS,
        FILE_FLAG_OVERLAPPED,
        NULL
    );
    w32_wide_free(&wb);
    if (h == INVALID_HANDLE_VALUE) return 0;
    return (uint64_t)(uintptr_t)h;
}

static void w32_aio_fill_overlapped(OVERLAPPED *ov, int64_t offset) {
    memset(ov, 0, sizeof(*ov));
    ov->Offset = (DWORD)((uint64_t)offset & 0xFFFFFFFFu);
    ov->OffsetHigh = (DWORD)((uint64_t)offset >> 32);
    ov->hEvent = CreateEventW(NULL, TRUE, FALSE, NULL);
}

uint8_t w32_aio_async_write(uint64_t hfile, int64_t offset, w32_bytes data, uint32_t *out_written) {
    if (!hfile || !out_written) return 0;
    *out_written = 0;
    if (!data.data || data.len <= 0) return 1;
    if (data.len > 0xFFFFFFFFLL) return 0;

    OVERLAPPED ov;
    w32_aio_fill_overlapped(&ov, offset);
    if (!ov.hEvent) return 0;

    DWORD written = 0;
    BOOL ok = WriteFile(
        (HANDLE)(uintptr_t)hfile,
        data.data,
        (DWORD)data.len,
        &written,
        &ov
    );
    if (!ok) {
        if (GetLastError() != ERROR_IO_PENDING) {
            CloseHandle(ov.hEvent);
            return 0;
        }
        if (!GetOverlappedResult((HANDLE)(uintptr_t)hfile, &ov, &written, TRUE)) {
            CloseHandle(ov.hEvent);
            return 0;
        }
    }
    CloseHandle(ov.hEvent);
    *out_written = (uint32_t)written;
    return 1;
}

uint8_t w32_aio_async_read(uint64_t hfile, int64_t offset, w32_mut_bytes buf, uint32_t *out_read) {
    if (!hfile || !out_read) return 0;
    *out_read = 0;
    if (!buf.data || buf.len <= 0) return 1;
    if (buf.len > 0xFFFFFFFFLL) return 0;

    OVERLAPPED ov;
    w32_aio_fill_overlapped(&ov, offset);
    if (!ov.hEvent) return 0;

    DWORD read_count = 0;
    BOOL ok = ReadFile(
        (HANDLE)(uintptr_t)hfile,
        buf.data,
        (DWORD)buf.len,
        &read_count,
        &ov
    );
    if (!ok) {
        if (GetLastError() != ERROR_IO_PENDING) {
            CloseHandle(ov.hEvent);
            return 0;
        }
        if (!GetOverlappedResult((HANDLE)(uintptr_t)hfile, &ov, &read_count, TRUE)) {
            CloseHandle(ov.hEvent);
            return 0;
        }
    }
    CloseHandle(ov.hEvent);
    *out_read = (uint32_t)read_count;
    return 1;
}
