# win32-goose — Win32 API kapsama ve eksik denetimi

**Tarih:** 2026-12-28 · **Kapsam:** `/Users/shizuka208/src/win32-goose` (HEAD `6d9d113`)
**Yöntem:** kaynak taraması (Goose `extern` blokları + C shim sembolleri + `win32.build`),
alan adı bazlı anahtar/bütünlük kontrolleri. Sayılar aşağıdaki komutların çıktısıdır.

> **Kanıt sınırı:** Bu denetim macOS (arm64) üzerinde yapıldı; `goose` CLI bu makinede yok ve
> proje Windows-only (`c_sources_windows`, `main_thread_only = true`) olduğundan
> `goose run test/win32_test.goose` bu oturumda **çalıştırılamadı → blocked/unverified**.
> Kapsama iddiaları statik envantere dayanır, runtime kanıtına değil.

## Kısa cevap

**Hayır. Win32 API "full" implemente edilmiş değil** — ve bu bir kusur değil; proje baştan
sona *küratörlü bir alt küme* (GUI + grafik + ses + ağ + sistem için gerekli olanlar) olarak
tasarlanmış. 19 C shim dosyası / 25 Goose modülü ile kendi içinde tutarlı, stub'sız bir
kapsama var; ama klasik Win32'nin tamamı (binlerce export) değil, onun kullanım-odaklı bir
dilimi bağlanmış durumda. Proje ayrıca klasik Win32'nin ötesine geçiyor (D3D11, Direct2D,
OpenGL, WASAPI, Media Foundation, WebView2) — yani "Win32 + oyun/GUI motoru katmanı".

## Ölçülen envanter

| Kalem | Sayı | Kaynak |
|---|---|---|
| `extern fn … = "w32_*"` C-shim bağlaması (benzersiz) | **342** | `*.goose` taraması |
| Header'da (`include/win32_shim.h`) beyan edilen `w32_*` | 342 | aynı küme |
| Goose'da bağlanıp C/header'da **olmayan** | **0** | fark kümesi boş |
| C/header'da olup Goose'da **bağlanmayan** (yetim) | **0** | fark kümesi boş |
| `extern "kernel32"` doğrudan bağlama | 33 | `raw.goose` |
| `extern "user32"` doğrudan bağlama | 55 | `raw.goose` |
| `extern "gdi32"` doğrudan bağlama | 14 | `raw.goose` |
| `extern "winmm"` doğrudan bağlama | 3 | `game.goose` |
| **Toplam Win32 yüzeyine bağlanan fonksiyon** | **≈447** | 342 + 33 + 55 + 14 + 3 |
| `constants.goose` sabitleri (`let XXX:`) | 321 | `constants.goose` |
| `WM_*` mesaj sabiti | 34 | `constants.goose` (WndProc'ta işlenen: 29 `case`) |
| `TODO\|FIXME\|stub\|not implemented\|placeholder` işareti | **0** | tüm repo (`.git` hariç) |
| C shim dosyası / `win32.build`'de kayıtlı | 19 / 19 | `src/win32_*.c` |
| Test (`test/win32_test.goose`) | 24 `fn`, ~514 assert satırı | çalıştırılamadı (bkz. sınır) |
| Örnek | 10 demo | `examples/*.goose` |

Kendi içinde tutarlılık güçlü: 342 shim sembolünün üç katmanı (Goose ↔ header ↔ C)
birebir örtüşüyor, `win32.build`'deki 19 C dosyası eksiksiz, stub/TODO yok. Yani eksikler
**yarım bırakılmış kodda değil, hiç başlanmamış alanlarda**.

## Güçlü kapsanan alanlar (fiilen var)

Pencere/event loop + WndProc ring-buffer, Per-Monitor V2 DPI, double-buffer GDI paint;
menüler, diyaloglar (dosya/renk/seçim), clipboard, kontroller + `WM_DROPFILES` + hotkey;
dosya I/O + mmap + dizin izleme + enumeration; kernel senkronizasyonu (mutex/sem/event/timer);
sistem bilgisi, süreç çalıştırma/pipe, Toolhelp süreç listesi, sanal bellek, kayıt defteri
(`advapi32`), Named Pipes; Winsock2 + WinHTTP (async); monitör/DPI; DWM/tray/Known Folders;
WIC, DIB, D3D11+HLSL, Direct2D/DirectWrite, OpenGL 3.3 + GL2D SDF; XInput + Raw Input mouse;
WASAPI (render/capture/loopback), Media Foundation video decode, WebView2 host.
Ağır DLL'ler (`d3d11`, `d2d1`, `mfplat`, `xinput`, `opengl32`, `winhttp`, `ws2_32`, …)
lazy `LoadLibraryW/GetProcAddress` ile yükleniyor (`win32.build` yorumu bunu açıkça söylüyor).

## Eksik Win32 alanları (taramada 0 eşleşme)

Klasik Win32'nin var olmayan büyük dilimleri — her biri grep ile doğrulandı:

| Alan | Durum | Not |
|---|---|---|
| Windows Services (SCM) | ❌ yok | `OpenSCManager/CreateService` araması boş |
| Güvenlik / ACL / token | ❌ yok | `OpenProcessToken/SetSecurityInfo` boş |
| Yazıcı spooler | ❌ yok | `OpenPrinter/WritePrinter` boş |
| WMI | ❌ yok | `IWbem*` boş |
| Kripto (CNG/BCrypt/Cert) | ❌ yok | — |
| Görev Zamanlayıcı (Task Scheduler) | ❌ yok | COM `ITaskService` boş |
| Debug API | ❌ yok | `ReadProcessMemory/WriteProcessMemory` boş |
| Job Objects, threadpool, IOCP / async I/O | ❌ yok | `CreateThreadpool/CreateIoCompletionPort` boş; senkron `ReadFile/WriteFile` var |
| Düşük seviye hook (klavye/mouse) | ❌ yok | `SetWindowsHookEx` boş (Raw Input mouse var, hook yok) |
| IME/TSF, Erişilebilirlik/UI Automation | ❌ yok | — |
| OLE Drag&Drop (`IDataObject/IDropSource`) | ❌ yok | Shell `WM_DROPFILES` var; OLE yok |
| D3D12 / Vulkan | ❌ yok | D3D11 + OpenGL var; amaçlı olarak kapsam dışı görünüyor |
| DirectShow, kamera yakalama | ❌ yok | MF sadece decode (`IMFSourceReader`) |
| Bluetooth/radyo, HID ham cihaz, touch/pen pointer | ⚠️ kısmen | `WM_INPUT` (Raw Input) var; `WM_TOUCH/WM_POINTER` işlenmiyor |
| Yerelleştirme (LCID), saat dilimi, sürüm bilgisi | ❌ yok | `GetLocaleInfo/GetTimeZoneInformation/GetFileVersionInfo` boş |
| Credential Vault, akıllı kart, MSI, ETW/EventRegister | ❌ yok | — |
| WinRT (`RoInitialize`, `Windows.*`) | ❌ yok | Sadece COM + WebView2 var |
| GDI tam kümesi | ⚠️ kısmen | 14 raw + shim paint; font enumerate / `BitBlt` dışındaki geniş GDI yüzeyi yok |

## Proje seviyesinde eksikler

| Kalem | Durum |
|---|---|
| Lisans (`LICENSE`) | **Yok** — repo kökünde yok (paylaşım/hukuki belirsizlik) |
| CI (`.github/workflows`) | **Yok** — Windows'ta derleme/test otomatik koşulmuyor |
| `SECURITY.md` / `CONTRIBUTING.md` / `docs/` | Yok |
| `gl2d.goose` README "Layout" bölümünde | **Yok** — modül var, README'de anılmıyor; `gl2d` örneği de yok (testi var: `test_gl2d_sdf_and_text_atlas`) |
| README ↔ kod uyumu | Örnek listesi güncel; `win32.build` ↔ `src/` birebir eşleşiyor |
| Windows dışı platform | Yok (`main_thread_only`, Windows C kaynakları) — tasarımsal |

## Sonuç / öneri sırası

1. **"Full Win32" iddiasını kullanma.** Doğru ifade: *"GUI/oyun odaklı, küratörlü Win32 alt kümesi +
   D3D11/D2D/GL/WASAPI/MF/WebView2 genişletmeleri, stub'sız."*
2. Önce ucuz kapatmalar: `LICENSE`, Windows CI (`goose run test/win32_test.goose`), README'ye `gl2d.goose` satırı.
3. Alan genişletme istenirse öncelik sırası muhtemelen: thread/async I/O (IOCP veya threadpool) →
   güvenlik/token → servisler → yazdırma. Bunlar GUI çekirdeğine en az temas eden, tek başına modül olabilenler.
4. Runtime doğrulama: Windows makinesinde test süitini koşup sonucu bu rapora eklemek (şu an **not run / blocked**).

## Yeniden üretme

```bash
grep -rhoE 'extern "[^"]+"' *.goose | sort | uniq -c     # 33 kernel32, 55 user32, 14 gdi32, 3 winmm
grep -rn '"w32_' *.goose | wc -l                         # 342 shim bağlaması
grep -rn -iE 'TODO|FIXME|stub|not implemented' --include='*.goose' --include='*.c' .
ls src/*.c | wc -l                                       # 19 — tamamı win32.build'de
```

## Kaynaklar

- Repo: `README.md`, `win32.build`, `raw.goose`, `win32.goose`, `constants.goose`, `include/win32_shim.h`, `src/win32_*.c` (yukarıdaki sayımlar)
- Microsoft Learn (Win32 API indeksi — eksik alanların varlığını doğrulamak için): https://learn.microsoft.com/en-us/windows/win32/apiindex
## Takip issue'ları (2026-12-28 açıldı)

- API kapsama epic: https://github.com/johmaru/win32-goose/issues/1
- Proje hijyeni (LICENSE/CI/gl2d README): https://github.com/johmaru/win32-goose/issues/2

## Ek (2026-12-28, swarm entegrasyonu sonrası)

Çekirdek lane'ler: #4 async_io, #5 process_sec, #6 system_admin, #7 input_dev,
#8 print_font, #9 shell_ole, #10 crypto (+ #3 CI). Entegrasyon tree'sinde ölçülen
yeni envanter: **438 shim sembolü** (342 mevcut + 96 yeni), Goose ↔ header ↔ C
eşleşmesi tam. Toplam bağlanan fonksiyon ≈ 438 + 105 = **543**.

Notlar (kısıtlar dürüstçe): threadpool yok (sleeper thread), ETW yok (EventLog
sayımları var), ACL sadece owner/security-descriptor sorgusu, kamera sadece enumeration,
UIA sadece availability/root-name, OLE drop kaydı CI oturumunda SKIP'leniyor,
Task Scheduler/WMI CI'da SKIP (COM guard'lı). Opsiyonel faz (D3D12/Vulkan/WinRT/
MSI/akıllı kart/D2D effects) hâlâ açık — bkz. issue #1.
