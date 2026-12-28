#include <stdlib.h>
#include <string.h>

#include "win32_internal.h"
#include <bcrypt.h>
#include <wincrypt.h>
#include <wincred.h>

#ifndef NT_SUCCESS
#define NT_SUCCESS(Status) (((NTSTATUS)(Status)) >= 0)
#endif

/* ---- Lazy BCrypt table (bcrypt.dll) --------------------------------------- */

typedef NTSTATUS (WINAPI *pfn_BCryptOpenAlgorithmProvider)(BCRYPT_ALG_HANDLE *, LPCWSTR, LPCWSTR, DWORD);
typedef NTSTATUS (WINAPI *pfn_BCryptCloseAlgorithmProvider)(BCRYPT_ALG_HANDLE, ULONG);
typedef NTSTATUS (WINAPI *pfn_BCryptCreateHash)(BCRYPT_ALG_HANDLE, BCRYPT_HASH_HANDLE *, PUCHAR, ULONG, PUCHAR, ULONG, ULONG);
typedef NTSTATUS (WINAPI *pfn_BCryptDestroyHash)(BCRYPT_HASH_HANDLE, ULONG);
typedef NTSTATUS (WINAPI *pfn_BCryptHashData)(BCRYPT_HASH_HANDLE, PUCHAR, ULONG, ULONG);
typedef NTSTATUS (WINAPI *pfn_BCryptFinishHash)(BCRYPT_HASH_HANDLE, PUCHAR, ULONG, ULONG);
typedef NTSTATUS (WINAPI *pfn_BCryptGetProperty)(BCRYPT_HANDLE, LPCWSTR, PUCHAR, ULONG, ULONG *, ULONG);
typedef NTSTATUS (WINAPI *pfn_BCryptGenRandom)(BCRYPT_ALG_HANDLE, PUCHAR, ULONG, ULONG);

static struct {
    int tried;
    int loaded;
    HMODULE mod;
    pfn_BCryptOpenAlgorithmProvider  OpenAlgorithmProvider;
    pfn_BCryptCloseAlgorithmProvider CloseAlgorithmProvider;
    pfn_BCryptCreateHash             CreateHash;
    pfn_BCryptDestroyHash            DestroyHash;
    pfn_BCryptHashData               HashData;
    pfn_BCryptFinishHash             FinishHash;
    pfn_BCryptGetProperty            GetProperty;
    pfn_BCryptGenRandom              GenRandom;
} g_bcrypt;

static int ensure_bcrypt(void) {
    if (g_bcrypt.loaded) return 1;
    if (g_bcrypt.tried) return 0;
    g_bcrypt.tried = 1;
    g_bcrypt.mod = LoadLibraryW(L"bcrypt.dll");
    if (!g_bcrypt.mod) return 0;

    g_bcrypt.OpenAlgorithmProvider  = (pfn_BCryptOpenAlgorithmProvider)(uintptr_t)GetProcAddress(g_bcrypt.mod, "BCryptOpenAlgorithmProvider");
    g_bcrypt.CloseAlgorithmProvider = (pfn_BCryptCloseAlgorithmProvider)(uintptr_t)GetProcAddress(g_bcrypt.mod, "BCryptCloseAlgorithmProvider");
    g_bcrypt.CreateHash             = (pfn_BCryptCreateHash)(uintptr_t)GetProcAddress(g_bcrypt.mod, "BCryptCreateHash");
    g_bcrypt.DestroyHash            = (pfn_BCryptDestroyHash)(uintptr_t)GetProcAddress(g_bcrypt.mod, "BCryptDestroyHash");
    g_bcrypt.HashData               = (pfn_BCryptHashData)(uintptr_t)GetProcAddress(g_bcrypt.mod, "BCryptHashData");
    g_bcrypt.FinishHash             = (pfn_BCryptFinishHash)(uintptr_t)GetProcAddress(g_bcrypt.mod, "BCryptFinishHash");
    g_bcrypt.GetProperty            = (pfn_BCryptGetProperty)(uintptr_t)GetProcAddress(g_bcrypt.mod, "BCryptGetProperty");
    g_bcrypt.GenRandom              = (pfn_BCryptGenRandom)(uintptr_t)GetProcAddress(g_bcrypt.mod, "BCryptGenRandom");

    if (g_bcrypt.OpenAlgorithmProvider && g_bcrypt.CloseAlgorithmProvider &&
        g_bcrypt.CreateHash && g_bcrypt.DestroyHash && g_bcrypt.HashData &&
        g_bcrypt.FinishHash && g_bcrypt.GetProperty && g_bcrypt.GenRandom) {
        g_bcrypt.loaded = 1;
        return 1;
    }
    return 0;
}

/* ---- Lazy Crypt32 table (crypt32.dll) -------------------------------------- */

typedef BOOL (WINAPI *pfn_CryptProtectData)(DATA_BLOB *, LPCWSTR, DATA_BLOB *, PVOID, CRYPTPROTECT_PROMPTSTRUCT *, DWORD, DATA_BLOB *);
typedef BOOL (WINAPI *pfn_CryptUnprotectData)(DATA_BLOB *, LPWSTR *, DATA_BLOB *, PVOID, CRYPTPROTECT_PROMPTSTRUCT *, DWORD, DATA_BLOB *);
typedef HCERTSTORE (WINAPI *pfn_CertOpenSystemStoreW)(HCRYPTPROV_LEGACY, LPCWSTR);
typedef BOOL (WINAPI *pfn_CertCloseStore)(HCERTSTORE, DWORD);
typedef PCCERT_CONTEXT (WINAPI *pfn_CertEnumCertificatesInStore)(HCERTSTORE, PCCERT_CONTEXT);
typedef DWORD (WINAPI *pfn_CertGetNameStringW)(PCCERT_CONTEXT, DWORD, DWORD, void *, LPWSTR, DWORD);
typedef BOOL (WINAPI *pfn_CertFreeCertificateContext)(PCCERT_CONTEXT);

static struct {
    int tried;
    int loaded;
    HMODULE mod;
    pfn_CryptProtectData           CryptProtectData;
    pfn_CryptUnprotectData         CryptUnprotectData;
    pfn_CertOpenSystemStoreW       CertOpenSystemStoreW;
    pfn_CertCloseStore             CertCloseStore;
    pfn_CertEnumCertificatesInStore EnumCertificatesInStore;
    pfn_CertGetNameStringW         CertGetNameStringW;
    pfn_CertFreeCertificateContext CertFreeCertificateContext;
} g_crypt32;

static int ensure_crypt32(void) {
    if (g_crypt32.loaded) return 1;
    if (g_crypt32.tried) return 0;
    g_crypt32.tried = 1;
    g_crypt32.mod = LoadLibraryW(L"crypt32.dll");
    if (!g_crypt32.mod) return 0;

    g_crypt32.CryptProtectData            = (pfn_CryptProtectData)(uintptr_t)GetProcAddress(g_crypt32.mod, "CryptProtectData");
    g_crypt32.CryptUnprotectData          = (pfn_CryptUnprotectData)(uintptr_t)GetProcAddress(g_crypt32.mod, "CryptUnprotectData");
    g_crypt32.CertOpenSystemStoreW        = (pfn_CertOpenSystemStoreW)(uintptr_t)GetProcAddress(g_crypt32.mod, "CertOpenSystemStoreW");
    g_crypt32.CertCloseStore              = (pfn_CertCloseStore)(uintptr_t)GetProcAddress(g_crypt32.mod, "CertCloseStore");
    g_crypt32.EnumCertificatesInStore     = (pfn_CertEnumCertificatesInStore)(uintptr_t)GetProcAddress(g_crypt32.mod, "CertEnumCertificatesInStore");
    g_crypt32.CertGetNameStringW          = (pfn_CertGetNameStringW)(uintptr_t)GetProcAddress(g_crypt32.mod, "CertGetNameStringW");
    g_crypt32.CertFreeCertificateContext  = (pfn_CertFreeCertificateContext)(uintptr_t)GetProcAddress(g_crypt32.mod, "CertFreeCertificateContext");

    if (g_crypt32.CryptProtectData && g_crypt32.CryptUnprotectData &&
        g_crypt32.CertOpenSystemStoreW && g_crypt32.CertCloseStore &&
        g_crypt32.EnumCertificatesInStore && g_crypt32.CertGetNameStringW &&
        g_crypt32.CertFreeCertificateContext) {
        g_crypt32.loaded = 1;
        return 1;
    }
    return 0;
}

/* ---- Hashing (BCrypt) ------------------------------------------------------- */

static uint8_t cry_hash(const wchar_t *alg_id, w32_bytes data, gs_rref out) {
    /* SHA-1 digest is 20 bytes, SHA-256 is 32; 64 bytes covers both. */
    uint8_t digest[64];
    PUCHAR hash_obj = NULL;
    BCRYPT_ALG_HANDLE halg = NULL;
    BCRYPT_HASH_HANDLE hhash = NULL;
    NTSTATUS status;
    ULONG obj_len = 0;
    ULONG digest_len = 0;
    ULONG cb_result = 0;
    uint8_t ok = 0;

    if (data.len < 0 || (data.len > 0 && !data.data)) return 0;
    if (!ensure_bcrypt()) return 0;

    status = g_bcrypt.OpenAlgorithmProvider(&halg, alg_id, NULL, 0);
    if (!NT_SUCCESS(status) || !halg) return 0;

    status = g_bcrypt.GetProperty(
        (BCRYPT_HANDLE)halg, BCRYPT_OBJECT_LENGTH,
        (PUCHAR)&obj_len, (ULONG)sizeof(obj_len), &cb_result, 0
    );
    if (!NT_SUCCESS(status) || obj_len == 0) goto cleanup;

    status = g_bcrypt.GetProperty(
        (BCRYPT_HANDLE)halg, BCRYPT_HASH_LENGTH,
        (PUCHAR)&digest_len, (ULONG)sizeof(digest_len), &cb_result, 0
    );
    if (!NT_SUCCESS(status) || digest_len == 0 || digest_len > (ULONG)sizeof(digest)) goto cleanup;

    hash_obj = (PUCHAR)malloc((size_t)obj_len);
    if (!hash_obj) goto cleanup;

    status = g_bcrypt.CreateHash(halg, &hhash, hash_obj, obj_len, NULL, 0, 0);
    if (!NT_SUCCESS(status) || !hhash) goto cleanup;

    {
        int64_t offset = 0;
        while (offset < data.len) {
            int64_t remaining = data.len - offset;
            ULONG chunk = remaining > 0x40000000LL ? 0x40000000UL : (ULONG)remaining;
            status = g_bcrypt.HashData(hhash, (PUCHAR)(data.data + offset), chunk, 0);
            if (!NT_SUCCESS(status)) goto cleanup;
            offset += (int64_t)chunk;
        }
    }

    status = g_bcrypt.FinishHash(hhash, digest, digest_len, 0);
    if (!NT_SUCCESS(status)) goto cleanup;

    gs_bld_append(out, digest, (int64_t)digest_len);
    ok = 1;

cleanup:
    if (hhash) g_bcrypt.DestroyHash(hhash, 0);
    free(hash_obj);
    if (halg) g_bcrypt.CloseAlgorithmProvider(halg, 0);
    return ok;
}

uint8_t w32_hash_sha256(w32_bytes data, gs_rref out) {
    return cry_hash(BCRYPT_SHA256_ALGORITHM, data, out);
}

uint8_t w32_hash_sha1(w32_bytes data, gs_rref out) {
    return cry_hash(BCRYPT_SHA1_ALGORITHM, data, out);
}

/* ---- Random bytes (BCryptGenRandom) ----------------------------------------- */

uint8_t w32_random_bytes(w32_mut_bytes buf, uint32_t *out_filled) {
    if (out_filled) *out_filled = 0;
    if (!buf.data || buf.len < 0) return 0;
    if (!ensure_bcrypt()) return 0;

    uint8_t *ptr = buf.data;
    int64_t remaining = buf.len;
    while (remaining > 0) {
        ULONG chunk = remaining > 0x40000000LL ? 0x40000000UL : (ULONG)remaining;
        NTSTATUS status = g_bcrypt.GenRandom(NULL, ptr, chunk, BCRYPT_USE_SYSTEM_PREFERRED_RNG);
        if (!NT_SUCCESS(status)) return 0;
        ptr += chunk;
        remaining -= (int64_t)chunk;
    }

    if (out_filled) *out_filled = (uint32_t)buf.len;
    return 1;
}

/* ---- DPAPI (crypt32) --------------------------------------------------------- */

uint8_t w32_dpapi_protect(w32_bytes data, gs_rref out) {
    if (data.len < 0 || (data.len > 0 && !data.data)) return 0;
    if (!ensure_crypt32()) return 0;

    DATA_BLOB in_blob;
    DATA_BLOB out_blob;
    memset(&out_blob, 0, sizeof(out_blob));
    in_blob.cbData = (DWORD)data.len;
    in_blob.pbData = (BYTE *)(data.len > 0 ? data.data : (const uint8_t *)"");

    if (!g_crypt32.CryptProtectData(
            &in_blob, NULL, NULL, NULL, NULL,
            CRYPTPROTECT_UI_FORBIDDEN, &out_blob)) {
        return 0;
    }

    if (out_blob.cbData > 0 && out_blob.pbData) {
        gs_bld_append(out, out_blob.pbData, (int64_t)out_blob.cbData);
    }
    if (out_blob.pbData) LocalFree(out_blob.pbData);
    return 1;
}

uint8_t w32_dpapi_unprotect(w32_bytes data, gs_rref out) {
    if (data.len < 0 || (data.len > 0 && !data.data)) return 0;
    if (!ensure_crypt32()) return 0;

    DATA_BLOB in_blob;
    DATA_BLOB out_blob;
    memset(&out_blob, 0, sizeof(out_blob));
    in_blob.cbData = (DWORD)data.len;
    in_blob.pbData = (BYTE *)(data.len > 0 ? data.data : (const uint8_t *)"");

    if (!g_crypt32.CryptUnprotectData(
            &in_blob, NULL, NULL, NULL, NULL,
            CRYPTPROTECT_UI_FORBIDDEN, &out_blob)) {
        return 0;
    }

    if (out_blob.cbData > 0 && out_blob.pbData) {
        gs_bld_append(out, out_blob.pbData, (int64_t)out_blob.cbData);
    }
    if (out_blob.pbData) LocalFree(out_blob.pbData);
    return 1;
}

/* ---- Certificate stores (crypt32) -------------------------------------------- */

uint64_t w32_cert_store_open(w32_bytes system_name) {
    if (!ensure_crypt32()) return 0;

    w32_wide_buf wb;
    if (!w32_wide_init(&wb, system_name) || wb.len == 0) {
        w32_wide_free(&wb);
        return 0;
    }

    HCERTSTORE store = g_crypt32.CertOpenSystemStoreW(0, wb.ptr);
    w32_wide_free(&wb);
    return (uint64_t)(uintptr_t)store;
}

uint8_t w32_cert_store_count(uint64_t store, uint32_t *out_count) {
    if (!store || !out_count) return 0;
    *out_count = 0;
    if (!ensure_crypt32()) return 0;

    HCERTSTORE hstore = (HCERTSTORE)(uintptr_t)store;
    /* CertEnumCertificatesInStore frees the previous context passed in. */
    PCCERT_CONTEXT ctx = NULL;
    uint32_t n = 0;
    while ((ctx = g_crypt32.EnumCertificatesInStore(hstore, ctx)) != NULL) {
        n++;
    }
    *out_count = n;
    return 1;
}

uint8_t w32_cert_subject_at(uint64_t store, uint32_t index, gs_rref out) {
    if (!store) return 0;
    if (!ensure_crypt32()) return 0;

    HCERTSTORE hstore = (HCERTSTORE)(uintptr_t)store;
    /* CertEnumCertificatesInStore frees the previous context passed in. */
    PCCERT_CONTEXT ctx = NULL;
    uint32_t i = 0;
    for (;;) {
        PCCERT_CONTEXT next = g_crypt32.EnumCertificatesInStore(hstore, ctx);
        if (!next) return 0;
        ctx = next;
        if (i == index) break;
        i++;
    }

    DWORD cch = g_crypt32.CertGetNameStringW(
        ctx, CERT_NAME_SIMPLE_DISPLAY_TYPE, 0, NULL, NULL, 0
    );
    if (cch == 0) {
        g_crypt32.CertFreeCertificateContext(ctx);
        return 0;
    }

    wchar_t *name_buf = (wchar_t *)malloc((size_t)cch * sizeof(wchar_t));
    if (!name_buf) {
        g_crypt32.CertFreeCertificateContext(ctx);
        return 0;
    }

    DWORD got = g_crypt32.CertGetNameStringW(
        ctx, CERT_NAME_SIMPLE_DISPLAY_TYPE, 0, NULL, name_buf, cch
    );
    uint8_t ok = 0;
    if (got > 0) {
        DWORD name_len = got;
        if (name_len > 0 && name_buf[name_len - 1] == L'\0') name_len--;
        ok = w32_append_wide_as_utf8(name_buf, (int)name_len, out);
    }

    free(name_buf);
    g_crypt32.CertFreeCertificateContext(ctx);
    return ok;
}

uint8_t w32_cert_store_close(uint64_t store) {
    if (!store) return 0;
    if (!ensure_crypt32()) return 0;
    return g_crypt32.CertCloseStore((HCERTSTORE)(uintptr_t)store, 0) ? 1 : 0;
}

/* ---- Credential Manager (advapi32, directly linked) --------------------------- */

uint8_t w32_cred_set(w32_bytes target, w32_bytes user, w32_bytes password) {
    if (target.len <= 0 || user.len <= 0 || password.len < 0) return 0;
    if (password.len > 0 && !password.data) return 0;

    w32_wide_buf wtarget, wuser;
    if (!w32_wide_init(&wtarget, target)) return 0;
    if (!w32_wide_init(&wuser, user)) {
        w32_wide_free(&wtarget);
        return 0;
    }

    CREDENTIALW cred;
    memset(&cred, 0, sizeof(cred));
    cred.Type = CRED_TYPE_GENERIC;
    cred.TargetName = wtarget.ptr;
    cred.CredentialBlobSize = (DWORD)password.len;
    /* Credential blob: the password bytes as given (UTF-8); read back verbatim. */
    cred.CredentialBlob = (LPBYTE)(password.len > 0 ? password.data : (const uint8_t *)"");
    cred.Persist = CRED_PERSIST_LOCAL_MACHINE;
    cred.UserName = wuser.ptr;

    uint8_t ok = CredWriteW(&cred, 0) ? 1 : 0;

    w32_wide_free(&wuser);
    w32_wide_free(&wtarget);
    return ok;
}

uint8_t w32_cred_get(w32_bytes target, gs_rref out) {
    if (target.len <= 0) return 0;

    w32_wide_buf wtarget;
    if (!w32_wide_init(&wtarget, target)) return 0;

    PCREDENTIALW cred = NULL;
    uint8_t ok = 0;
    if (CredReadW(wtarget.ptr, CRED_TYPE_GENERIC, 0, &cred) && cred) {
        if (cred->CredentialBlobSize > 0 && cred->CredentialBlob) {
            gs_bld_append(out, cred->CredentialBlob, (int64_t)cred->CredentialBlobSize);
        }
        ok = 1;
    }
    if (cred) CredFree(cred);
    w32_wide_free(&wtarget);
    return ok;
}

uint8_t w32_cred_delete(w32_bytes target, uint32_t cred_type) {
    if (target.len <= 0) return 0;

    w32_wide_buf wtarget;
    if (!w32_wide_init(&wtarget, target)) return 0;

    uint8_t ok = CredDeleteW(wtarget.ptr, (DWORD)cred_type, 0) ? 1 : 0;
    w32_wide_free(&wtarget);
    return ok;
}
