// Standalone test for the win32 crypto module (hashing, random, DPAPI,
// certificate stores, Credential Manager). Headless-safe: runs on a CI runner.
import std;
import win32 from "..";

fn test_hash_sha256() {
    var digest: u8[>..] = [];
    assert(win32::hash_sha256("abc", digest));
    assert(digest.len == 32);
    // SHA-256("abc") = ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad
    assert(digest[0] == 0xBA && digest[1] == 0x78 && digest[2] == 0x16 && digest[3] == 0xBF);
    assert(digest[31] == 0xAD);
    print("[OK] hash_sha256(\"abc\") known vector");
}

fn test_hash_sha1() {
    var digest: u8[>..] = [];
    assert(win32::hash_sha1("abc", digest));
    assert(digest.len == 20);
    // SHA-1("abc") = a9993e364706816aba3e25717850c26c9cd0d89d
    assert(digest[0] == 0xA9 && digest[1] == 0x99 && digest[2] == 0x3E && digest[3] == 0x36);
    assert(digest[19] == 0x9D);
    print("[OK] hash_sha1(\"abc\") known vector");
}

fn test_random_bytes() {
    var buf1: u8[32] = [0; 32];
    var buf2: u8[32] = [0; 32];
    var filled1: u32 = 0;
    var filled2: u32 = 0;
    assert(win32::random_bytes(buf1, filled1));
    assert(filled1 == 32);
    assert(win32::random_bytes(buf2, filled2));
    assert(filled2 == 32);
    var differ = false;
    for i in 32 {
        if buf1[i] != buf2[i] {
            differ = true;
        }
    }
    assert(differ);
    print("[OK] random_bytes fills distinct buffers");
}

fn test_dpapi_roundtrip() {
    var blob: u8[>..] = [];
    assert(win32::dpapi_protect("secret-data", blob));
    assert(blob.len > 0);
    var plain: u8[>..] = [];
    assert(win32::dpapi_unprotect(blob, plain));
    assert(plain == "secret-data");
    print("[OK] DPAPI protect/unprotect roundtrip");
}

fn test_cert_store() {
    let store = win32::cert_store_open("Root");
    if !store.is_valid() {
        print("[SKIP] Root certificate store unavailable on this machine");
        return;
    }
    var count: u32 = 0;
    assert(win32::cert_store_count(store, count));
    print("[OK] cert_store_count(Root) =", count);
    if count > 0 {
        var subject: u8[>..] = [];
        assert(win32::cert_subject_at(store, 0, subject));
        assert(subject.len > 0);
        print("[OK] cert_subject_at(Root, 0) =", subject);
    }
    assert(store.close());
}

fn test_credential_manager() {
    let pid = win32::GetCurrentProcessId();
    var target: u8[>..] = [];
    format(target, "win32-goose-crypto-test-", pid);
    assert(win32::cred_set(target, "tester", "pw123"));
    var pw: u8[>..] = [];
    assert(win32::cred_get(target, pw));
    assert(pw == "pw123");
    assert(win32::cred_delete(target));
    print("[OK] Credential Manager set/get/delete roundtrip");
}

fn main() {
    test_hash_sha256();
    test_hash_sha1();
    test_random_bytes();
    test_dpapi_roundtrip();
    test_cert_store();
    test_credential_manager();
    print("ALL CRYPTO TESTS PASSED");
}
