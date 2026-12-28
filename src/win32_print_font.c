#include <stdlib.h>
#include <string.h>

#include "win32_internal.h"
#include <winspool.h>

/* ---- Printers (winspool.drv, lazy-loaded; not linked) -------------------- */

typedef BOOL (WINAPI *pfn_EnumPrintersW)(
    DWORD flags, LPWSTR name, DWORD level, LPBYTE printer_enum, DWORD cb_buf,
    LPDWORD pcb_needed, LPDWORD pc_returned
);
typedef BOOL (WINAPI *pfn_GetDefaultPrinterW)(LPWSTR buffer, LPDWORD pcch_buffer);
typedef BOOL (WINAPI *pfn_OpenPrinterW)(LPWSTR printer_name, LPHANDLE printer, LPPRINTER_DEFAULTSW defaults);
typedef BOOL (WINAPI *pfn_GetPrinterW)(HANDLE printer, DWORD level, LPBYTE printer_info, DWORD cb_buf, LPDWORD pcb_needed);
typedef BOOL (WINAPI *pfn_ClosePrinter)(HANDLE printer);

static struct {
    int tried;
    HMODULE mod;
    pfn_EnumPrintersW enum_printers;
    pfn_GetDefaultPrinterW get_default_printer;
    pfn_OpenPrinterW open_printer;
    pfn_GetPrinterW get_printer;
    pfn_ClosePrinter close_printer;
} g_winspool;

static int ensure_winspool(void) {
    if (g_winspool.enum_printers && g_winspool.get_default_printer &&
        g_winspool.open_printer && g_winspool.get_printer && g_winspool.close_printer) {
        return 1;
    }
    if (g_winspool.tried) return 0;
    g_winspool.tried = 1;
    g_winspool.mod = LoadLibraryW(L"winspool.drv");
    if (!g_winspool.mod) return 0;
    g_winspool.enum_printers =
        (pfn_EnumPrintersW)(uintptr_t)GetProcAddress(g_winspool.mod, "EnumPrintersW");
    g_winspool.get_default_printer =
        (pfn_GetDefaultPrinterW)(uintptr_t)GetProcAddress(g_winspool.mod, "GetDefaultPrinterW");
    g_winspool.open_printer =
        (pfn_OpenPrinterW)(uintptr_t)GetProcAddress(g_winspool.mod, "OpenPrinterW");
    g_winspool.get_printer =
        (pfn_GetPrinterW)(uintptr_t)GetProcAddress(g_winspool.mod, "GetPrinterW");
    g_winspool.close_printer =
        (pfn_ClosePrinter)(uintptr_t)GetProcAddress(g_winspool.mod, "ClosePrinter");
    return (g_winspool.enum_printers && g_winspool.get_default_printer &&
            g_winspool.open_printer && g_winspool.get_printer && g_winspool.close_printer) ? 1 : 0;
}

/* Two-call EnumPrintersW at level 4. On success *out_buf is a malloc'd buffer
   (NULL when there are no printers) and *out_count is the printer count. */
static uint8_t enum_printers_level4(LPBYTE *out_buf, DWORD *out_count) {
    DWORD needed = 0;
    DWORD returned = 0;
    SetLastError(0);
    BOOL ok = g_winspool.enum_printers(PRINTER_ENUM_LOCAL, NULL, 4, NULL, 0, &needed, &returned);
    if (ok) {
        *out_buf = NULL;
        *out_count = returned;
        return 1;
    }
    if (GetLastError() != ERROR_INSUFFICIENT_BUFFER) return 0;
    if (needed == 0) {
        *out_buf = NULL;
        *out_count = 0;
        return 1;
    }
    LPBYTE buf = (LPBYTE)malloc((size_t)needed);
    if (!buf) return 0;
    DWORD needed2 = 0;
    DWORD returned2 = 0;
    ok = g_winspool.enum_printers(PRINTER_ENUM_LOCAL, NULL, 4, buf, needed, &needed2, &returned2);
    if (!ok) {
        free(buf);
        return 0;
    }
    *out_buf = buf;
    *out_count = returned2;
    return 1;
}

uint8_t w32_pf_printer_count(uint32_t *out_count) {
    if (!out_count || !ensure_winspool()) return 0;
    LPBYTE buf = NULL;
    DWORD count = 0;
    if (!enum_printers_level4(&buf, &count)) return 0;
    free(buf);
    *out_count = (uint32_t)count;
    return 1;
}

uint8_t w32_pf_printer_name_at(int32_t index, gs_rref out) {
    if (index < 0 || !ensure_winspool()) return 0;
    LPBYTE buf = NULL;
    DWORD count = 0;
    if (!enum_printers_level4(&buf, &count)) return 0;
    if ((DWORD)index >= count || !buf) {
        free(buf);
        return 0;
    }
    PRINTER_INFO_4W *info = (PRINTER_INFO_4W *)buf;
    const wchar_t *name = info[index].pPrinterName;
    uint8_t ok = name ? w32_append_wide_as_utf8(name, -1, out) : 0;
    free(buf);
    return ok;
}

uint8_t w32_pf_get_default_printer(gs_rref out) {
    if (!ensure_winspool()) return 0;
    DWORD cch = 0;
    SetLastError(0);
    BOOL ok = g_winspool.get_default_printer(NULL, &cch);
    if (!ok) {
        if (GetLastError() != ERROR_INSUFFICIENT_BUFFER || cch == 0) return 0;
    }
    DWORD alloc = cch + 1;
    wchar_t *buf = (wchar_t *)malloc((size_t)alloc * sizeof(wchar_t));
    if (!buf) return 0;
    DWORD cch2 = alloc;
    ok = g_winspool.get_default_printer(buf, &cch2);
    if (!ok) {
        free(buf);
        return 0;
    }
    uint8_t appended = w32_append_wide_as_utf8(buf, -1, out);
    free(buf);
    return appended;
}

uint64_t w32_pf_open_printer_by_name(w32_bytes name) {
    if (!ensure_winspool()) return 0;
    w32_wide_buf wb;
    if (!w32_wide_init(&wb, name) || wb.len == 0) {
        w32_wide_free(&wb);
        return 0;
    }
    HANDLE hprinter = NULL;
    BOOL ok = g_winspool.open_printer(wb.ptr, &hprinter, NULL);
    w32_wide_free(&wb);
    return ok ? (uint64_t)(uintptr_t)hprinter : 0;
}

uint8_t w32_pf_close_printer(uint64_t hprinter) {
    if (!hprinter || !ensure_winspool()) return 0;
    return g_winspool.close_printer((HANDLE)(uintptr_t)hprinter) ? 1 : 0;
}

uint8_t w32_pf_printer_status_by_name(w32_bytes name, uint32_t *out_status) {
    if (!out_status || !ensure_winspool()) return 0;
    w32_wide_buf wb;
    if (!w32_wide_init(&wb, name) || wb.len == 0) {
        w32_wide_free(&wb);
        return 0;
    }
    HANDLE hprinter = NULL;
    BOOL opened = g_winspool.open_printer(wb.ptr, &hprinter, NULL);
    w32_wide_free(&wb);
    if (!opened) return 0;

    uint8_t ok = 0;
    DWORD needed = 0;
    SetLastError(0);
    BOOL got = g_winspool.get_printer(hprinter, 2, NULL, 0, &needed);
    if (!got && GetLastError() == ERROR_INSUFFICIENT_BUFFER && needed > 0) {
        LPBYTE buf = (LPBYTE)malloc((size_t)needed);
        if (buf) {
            DWORD needed2 = 0;
            got = g_winspool.get_printer(hprinter, 2, buf, needed, &needed2);
            if (got) {
                *out_status = (uint32_t)((PRINTER_INFO_2W *)buf)->Status;
                ok = 1;
            }
            free(buf);
        }
    }
    g_winspool.close_printer(hprinter);
    return ok;
}

/* ---- Fonts (gdi32, linked) ------------------------------------------------ */

#define W32_PF_MAX_FONT_FAMILIES 512

typedef struct {
    gs_rref out;
    int32_t count;
} w32_pf_font_ctx;

static int CALLBACK w32_pf_enum_font_cb(
    const LOGFONTW *elfe, const TEXTMETRICW *ntme, DWORD font_type, LPARAM lparam
) {
    (void)ntme;
    (void)font_type;
    w32_pf_font_ctx *ctx = (w32_pf_font_ctx *)(uintptr_t)lparam;
    if (!ctx || !elfe) return 0;
    if (ctx->count >= W32_PF_MAX_FONT_FAMILIES) return 0;
    const wchar_t *face = elfe->lfFaceName;
    if (face[0] == L'\0') return 1;
    if (!w32_append_wide_as_utf8(face, -1, ctx->out)) return 0;
    {
        char nl = '\n';
        gs_bld_append(ctx->out, &nl, 1);
    }
    ctx->count++;
    return ctx->count < W32_PF_MAX_FONT_FAMILIES ? 1 : 0;
}

uint8_t w32_pf_enum_font_families(gs_rref out) {
    HDC hdc = GetDC(NULL);
    if (!hdc) return 0;
    LOGFONTW lf;
    memset(&lf, 0, sizeof(lf));
    lf.lfCharSet = DEFAULT_CHARSET;
    lf.lfFaceName[0] = L'\0';
    w32_pf_font_ctx ctx;
    ctx.out = out;
    ctx.count = 0;
    int result = EnumFontFamiliesExW(hdc, &lf, w32_pf_enum_font_cb, (LPARAM)(uintptr_t)&ctx, 0);
    ReleaseDC(NULL, hdc);
    /* EnumFontFamiliesExW returns the last callback return value (1 = done,
       0 = stopped early); failure is 0 with no families appended. */
    return (result != 0 || ctx.count > 0) ? 1 : 0;
}

uint8_t w32_pf_add_font_resource(w32_bytes path) {
    w32_wide_buf wb;
    if (!w32_wide_init(&wb, path) || wb.len == 0) {
        w32_wide_free(&wb);
        return 0;
    }
    BOOL ok = AddFontResourceW(wb.ptr);
    w32_wide_free(&wb);
    return ok ? 1 : 0;
}

uint8_t w32_pf_remove_font_resource(w32_bytes path) {
    w32_wide_buf wb;
    if (!w32_wide_init(&wb, path) || wb.len == 0) {
        w32_wide_free(&wb);
        return 0;
    }
    BOOL ok = RemoveFontResourceW(wb.ptr);
    w32_wide_free(&wb);
    return ok ? 1 : 0;
}

uint64_t w32_pf_create_simple_font(int32_t height, int32_t weight, uint8_t italic, w32_bytes face) {
    w32_wide_buf wb;
    const wchar_t *wface = NULL;
    if (face.data && face.len > 0) {
        if (!w32_wide_init(&wb, face) || wb.len == 0) {
            w32_wide_free(&wb);
            return 0;
        }
        wface = wb.ptr;
    } else {
        wb.ptr = NULL;
        wb.len = 0;
    }
    HFONT hfont = CreateFontW(
        (int)height, 0, 0, 0, (int)weight,
        italic ? TRUE : FALSE, FALSE, FALSE,
        DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS,
        DEFAULT_QUALITY, DEFAULT_PITCH | FF_DONTCARE,
        wface
    );
    if (wface) w32_wide_free(&wb);
    return (uint64_t)(uintptr_t)hfont;
}

uint8_t w32_pf_delete_font(uint64_t hfont) {
    if (!hfont) return 0;
    return DeleteObject((HGDIOBJ)(uintptr_t)hfont) ? 1 : 0;
}

/* ---- Extra GDI (gdi32, linked) -------------------------------------------- */

uint64_t w32_pf_create_compatible_dc(uint64_t src_hdc) {
    HDC hdc = CreateCompatibleDC((HDC)(uintptr_t)src_hdc);
    return (uint64_t)(uintptr_t)hdc;
}

uint8_t w32_pf_delete_dc(uint64_t hdc) {
    if (!hdc) return 0;
    /* DCs from CreateCompatibleDC must be released with DeleteDC, not ReleaseDC. */
    return DeleteDC((HDC)(uintptr_t)hdc) ? 1 : 0;
}

uint8_t w32_pf_bit_blt(
    uint64_t dst_hdc, int32_t x, int32_t y, int32_t w, int32_t h,
    uint64_t src_hdc, int32_t sx, int32_t sy, uint32_t rop
) {
    if (!dst_hdc || !src_hdc) return 0;
    BOOL ok = BitBlt(
        (HDC)(uintptr_t)dst_hdc, (int)x, (int)y, (int)w, (int)h,
        (HDC)(uintptr_t)src_hdc, (int)sx, (int)sy, (DWORD)rop
    );
    return ok ? 1 : 0;
}

uint8_t w32_pf_pat_blt(uint64_t hdc, int32_t x, int32_t y, int32_t w, int32_t h, uint32_t rop) {
    if (!hdc) return 0;
    BOOL ok = PatBlt((HDC)(uintptr_t)hdc, (int)x, (int)y, (int)w, (int)h, (DWORD)rop);
    return ok ? 1 : 0;
}

uint8_t w32_pf_select_font(uint64_t hdc, uint64_t hfont, uint64_t *out_prev) {
    if (!hdc || !hfont) return 0;
    HGDIOBJ prev = SelectObject((HDC)(uintptr_t)hdc, (HGDIOBJ)(uintptr_t)hfont);
    if (!prev) return 0;
    if (out_prev) *out_prev = (uint64_t)(uintptr_t)prev;
    return 1;
}
