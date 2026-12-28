// Win32 Cryptography & Credentials:
// BCrypt hashing (SHA-256 / SHA-1) and OS random bytes (bcrypt.dll, lazy-loaded),
// DPAPI protect/unprotect and X.509 certificate stores (crypt32.dll, lazy-loaded),
// and the Windows Credential Manager (advapi32, CredWriteW/CredReadW/CredDeleteW).
namespace win32;

import constants;
import types;
import raw;

// Domain-local constants (not in constants.goose).
let CRYPTPROTECT_UI_FORBIDDEN: u32 = 1;
let CRED_TYPE_GENERIC: u32 = 1;
let CRED_PERSIST_LOCAL_MACHINE: u32 = 2;
let CERT_NAME_SIMPLE_DISPLAY_TYPE: u32 = 4;

extern fn shim_hash_sha256(data: const u8[:], out: u8[>..]&) -> bool = "w32_hash_sha256";
extern fn shim_hash_sha1(data: const u8[:], out: u8[>..]&) -> bool = "w32_hash_sha1";
extern fn shim_random_bytes(buf: u8[:], out_filled: u32&) -> bool = "w32_random_bytes";
extern fn shim_dpapi_protect(data: const u8[:], out: u8[>..]&) -> bool = "w32_dpapi_protect";
extern fn shim_dpapi_unprotect(data: const u8[:], out: u8[>..]&) -> bool = "w32_dpapi_unprotect";
extern fn shim_cert_store_open(system_name: const u8[:]) -> u64 = "w32_cert_store_open";
extern fn shim_cert_store_count(store: u64, out_count: u32&) -> bool = "w32_cert_store_count";
extern fn shim_cert_subject_at(store: u64, index: u32, out: u8[>..]&) -> bool = "w32_cert_subject_at";
extern fn shim_cert_store_close(store: u64) -> bool = "w32_cert_store_close";
extern fn shim_cred_set(target: const u8[:], user: const u8[:], password: const u8[:]) -> bool = "w32_cred_set";
extern fn shim_cred_get(target: const u8[:], out: u8[>..]&) -> bool = "w32_cred_get";
extern fn shim_cred_delete(target: const u8[:], cred_type: u32) -> bool = "w32_cred_delete";

// --- Hashing (BCrypt) --------------------------------------------------------

// Appends the raw 32-byte SHA-256 digest of `data` to `out`.
fn hash_sha256(data: const u8[:], out: u8[>..]&) -> bool {
    return shim_hash_sha256(data, out);
}

// Appends the raw 20-byte SHA-1 digest of `data` to `out`.
fn hash_sha1(data: const u8[:], out: u8[>..]&) -> bool {
    return shim_hash_sha1(data, out);
}

// Fills `buf` in place with cryptographically secure random bytes from the
// OS RNG (BCryptGenRandom with BCRYPT_USE_SYSTEM_PREFERRED_RNG) and reports
// the number of bytes filled via `out_filled`.
fn random_bytes(buf: u8[:], out_filled: u32&) -> bool {
    return shim_random_bytes(buf, out_filled);
}

// --- DPAPI (crypt32) ---------------------------------------------------------

// Encrypts `data` with DPAPI for the current user (no entropy / description,
// CRYPTPROTECT_UI_FORBIDDEN so it never prompts). Appends the ciphertext blob.
fn dpapi_protect(data: const u8[:], out: u8[>..]&) -> bool {
    return shim_dpapi_protect(data, out);
}

// Decrypts a blob produced by dpapi_protect on this machine/user and appends
// the plaintext bytes to `out`.
fn dpapi_unprotect(data: const u8[:], out: u8[>..]&) -> bool {
    return shim_dpapi_unprotect(data, out);
}

// --- Certificate stores (crypt32) --------------------------------------------

// Opaque HCERTSTORE wrapper (system store handle, 0 = invalid).
struct Hcertstore { raw: u64 = 0 }

fn is_valid(s: Hcertstore) -> bool { s.raw != 0 }

// Opens a system certificate store by name (e.g. "Root", "My", "CA").
fn cert_store_open(system_name: const u8[:]) -> Hcertstore {
    return Hcertstore { raw: shim_cert_store_open(system_name) };
}

// Counts the certificates in the store by walking CertEnumCertificatesInStore.
fn cert_store_count(s: Hcertstore, out_count: u32&) -> bool {
    return s.is_valid() && shim_cert_store_count(s.raw, out_count);
}

// Appends the CERT_NAME_SIMPLE_DISPLAY_TYPE subject name of the certificate
// at `index` (0-based enumeration order) to `out` as UTF-8.
fn cert_subject_at(s: Hcertstore, index: u32, out: u8[>..]&) -> bool {
    return s.is_valid() && shim_cert_subject_at(s.raw, index, out);
}

fn close(s: Hcertstore) -> bool {
    return s.is_valid() && shim_cert_store_close(s.raw);
}

// --- Credential Manager (advapi32) -------------------------------------------
// The credential blob stores the password bytes exactly as given (UTF-8);
// cred_get reads back the same raw bytes. Target/user are converted to wide.

fn cred_set(target: const u8[:], user: const u8[:], password: const u8[:]) -> bool {
    return shim_cred_set(target, user, password);
}

fn cred_get(target: const u8[:], out: u8[>..]&) -> bool {
    return shim_cred_get(target, out);
}

fn cred_delete(target: const u8[:], cred_type: u32 = CRED_TYPE_GENERIC) -> bool {
    return shim_cred_delete(target, cred_type);
}
