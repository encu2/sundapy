# 📖 PANDUAN LENGKAP & REFERENSI ARSITEKTUR SUNDAPY
> **Buku Pegangan Developer Murni (Cheatsheet, API Dictionary & Decision Matrix)**

Selamat datang di **SundaPy**! Dokumen ini adalah kamus referensi lengkap yang dirancang agar Anda dapat menguasai seluruh aspek bahasa, modul bawaan, tipe data perangkat keras, dan pola arsitektural SundaPy tanpa perlu membuka kode sumber compiler.

---

## DAFTAR ISI
1. [Filosofi & Cara Kerja SundaPy](#1-filosofi--cara-kerja-sundapy)
2. [Mode Kompilasi: #strict vs Dinamis](#2-mode-kompilasi-strict-vs-dinamis)
3. [Tipe Data Hardware Primitif (i8 s.d. f64)](#3-tipe-data-hardware-primitif)
4. [Kata Kunci & Alur Kontrol (Keywords)](#4-kata-kunci--alur-kontrol)
5. [Fungsi-Fungsi Bawaan (Built-in Functions)](#5-fungsi-fungsi-bawaan)
6. [Modul Standar & Matriks Keputusan (Decision Matrix)](#6-modul-standar--matriks-keputusan)
   - [A. Grafika & Antarmuka: screenGUI vs GUIEngine](#a-grafika--antarmuka-screengui-vs-guiengine)
   - [B. Komputasi GPU: gpu.field vs gpu.arena vs gpu.pool](#b-komputasi-gpu-gpufield-vs-gpuarena-vs-gpupool)
   - [C. Konkurensi: threading vs asyncio](#c-konkurensi-threading-vs-asyncio)
   - [D. Jaringan: socket vs requests](#d-jaringan-socket-vs-requests)
   - [E. Kompatibilitas Python 3.10–3.16, C-ABI & Modul Standar Baru](#e-kompatibilitas-python-310316-c-abi--modul-standar-baru)
7. [Perintah CLI & Build Tooling](#7-perintah-cli--build-tooling)
8. [Integrasi VSCode & Daftar Snippets](#8-integrasi-vscode--daftar-snippets)

---

## 1. FILOSOFI & CARA KERJA SUNDAPY

SundaPy adalah dialek bahasa berorientasi Python yang **ditranspilasikan langsung menjadi bahasa Zig native**, lalu dikompilasi oleh LLVM menjadi file biner mesin mandiri (*Ahead-Of-Time / AOT Compilation*).

* **Nol GIL (No Global Interpreter Lock):** Thread Python Anda berjalan paralel murni di multi-core CPU.
* **Nol Garbage Collector Pause:** Tipe hardware dialokasikan di register CPU dan stack.
* **Zero-Copy Memory Interop:** Berbagi buffer memori langsung antara CPU $\leftrightarrow$ GPU VRAM $\leftrightarrow$ Display Server X11 tanpa duplikasi byte.

---

## 2. MODE KOMPILASI: #strict VS DINAMIS

### A. Kapan Menggunakan `#strict`?
Tulis `#strict` di baris pertama file Anda jika:
* Anda membangun algoritma numerik, game loop, simulasi fisika, benchmark, atau shader/grafika.
* Anda membutuhkan **kecepatan hardware native setara bahasa C/Zig** (eksekusi dalam nanodetik).
* **Aturan Strict:** Semua fungsi wajib mendeklarasikan tipe parameter dan tipe balikan (`def func(x: i64) -> f64:`).

### B. Kapan Memakai Mode Dinamis (Tanpa `#strict`)?
Jangan gunakan `#strict` jika:
* Anda membuat script otomatisasi cepat, parsing JSON fleksibel, web scraping, atau mengimpor library dinamis.

---

## 3. TIPE DATA HARDWARE PRIMITIF

| Tipe Data | Ukuran | Rentang Nilai | Kapan Menggunakan? | Skenario Penggunaan |
| :--- | :--- | :--- | :--- | :--- |
| **`i8`** | 1 Byte | -128 s.d. 127 | Offset koordinat kecil, delta signed | Audio sample 8-bit, matriks rotasi diskrit |
| **`u8`** | 1 Byte | 0 s.d. 255 | Nilai warna channel RGBA, byte biner | Buffer warna piksel (`0-255`), raw byte network |
| **`i16`** | 2 Byte | -32.768 s.d. 32.767 | Game retro 2D, koordinat tile map | Posisi karakter platformer, data sensor 16-bit |
| **`u16`** | 2 Byte | 0 s.d. 65.535 | Nomor port jaringan | Port TCP/UDP (`8080`, `443`), mesh vertex index |
| **`i32`** | 4 Byte | ±2,1 Miliar | Resolusi layar modern, counter umum | Lebar/tinggi layar 1440p/4K, offset buffer grafis |
| **`u32`** | 4 Byte | 0 s.d. 4,2 Miliar | Warna ARGB 32-bit packed (`0xAARRGGBB`) | Indeks alokasi VRAM hingga 4 GB |
| **`i64`** | 8 Byte | ±9,2 Triliun Miliar | **STANDAR INTEGER UTAMA** | Waktu nanodetik (`time_ns()`), pointer memori |
| **`u64`** | 8 Byte | 0 s.d. 18 Triliun Miliar | Pointer fisik 64-bit perangkat keras | Alamat VRAM GPU (`dev_ptr`), Wyhash 64-bit |
| **`i128`**| 16 Byte| ±1,7 × $10^{38}$ | Angka raksasa tanpa overhead BigInt | Fibonacci besar, faktorial, kriptografi native |
| **`f32`** | 4 Byte | 7 digit presisi | **STANDAR GRAFIKA 3D & GPU FIELD** | Koordinat partikel GPU, vertex shader, VRAM hemat |
| **`f64`** | 8 Byte | 15-17 digit presisi | **STANDAR FLOAT UTAMA** | Kalkulasi sains, delta-time host, astronomi |
| **`void`**| 0 Byte | - | Return type fungsi tanpa return | `def main() -> void:` |

---

## 4. KATA KUNCI & ALUR KONTROL

* **Perulangan `while`:** Kontrol perulangan berbasis kondisi. Diterjemahkan langsung ke instruksi jump register hardware.
* **Perulangan `for ... in range(...)`:** Dioptimasi compiler menjadi counter register tanpa alokasi iterator objek.
* **Percabangan `if / elif / else`:** Evaluasi logika kondisional native.
* **Pattern Matching Struktural (`match / case`, PEP 634):**
  Mendukung pencocokan literal, wildcard (`_`), sequence berbintang (`case [first, *mid, last]:`), mapping dengan `**rest` (`case {"kind": k, **rest}:`), dan pola class dengan `__match_args__` (`case Pt(vx, vy):`).
  ```python
  match status:
      case 200: print("Sukses")
      case [head, *tail]: print(head, tail)
      case _: print("Lainnya")
  ```
* **Kelas, Multiple Inheritance & Operator Dunder (`class`):**
  Mendukung atribut bertipe hardware (`x: f64`), multiple inheritance dengan C3 MRO (`super()`), matrix multiplication `@` / `@=`, serta operator dunder (`__add__`, `__matmul__`, `__imatmul__`, `__getitem__`, `__call__`, dll.).
* **Context Manager (`with`):**
  Mendukung `__exit__(self, exc_type, exc_val, exc_tb)` 3-argumen maupun variadik `__exit__(self, *args)` untuk penanganan/penekanan exception.
* **Penanganan Error Lengkap (`try / except / except* / else / finally`, PEP 654):**
  - Multi-tipe tuple: `except (ValueError, TypeError) as err:`
  - Multi-klausa sequential `except` dengan fallback bare `except:`
  - **Exception Group (`except*` & `ExceptionGroup`):** Memecah dan menangkap kelompok exception secara native via `.subgroup()` dan `.split()`.
  - Blok `else:` (dijalankan jika tidak ada exception yang dilempar)
  - Blok `finally:` (dijalankan tanpa syarat untuk pembersihan resource)
* **Type Aliases (PEP 695) & Template Strings (PEP 750):**
  - Mendukung `type Alias[T] = ...` dan `typing.TypeAliasType`.
  - Mendukung literal template string `t"..."` / `rt"..."` dan modul `string.templatelib` (`Template`, `Interpolation`).
* **Anotasi Tipe & PEP 649 (`__annotations__` & `annotationlib`):**
  Mendukung anotasi berdiri sendiri (`title: str`, PEP 526) serta inspeksi runtime `__annotations__` dan `annotationlib` (`Format.VALUE`, `Format.FORWARDREF`, `Format.STRING`, `get_annotations`).
* **Pernyataan Hapus (`del`):**
  Menghapus variabel (`del var`), item dictionary (`del d[key]`), indeks list (`del lst[idx]`), atribut objek (`del obj.attr`), maupun sekuens tuple (`del a, b, c`).
* **Unpacking Fleksibel (PEP 3132 Starred Unpacking):**
  Mendukung target berbintang di mana saja: `a, *b, c = seq`, `*head, tail = seq`, atau `x, y, *_ = seq`.
* **Chained Assignment & Target Kompleks:**
  - Penugasan berantai: `a = b = c = 42` dan `obj.x = obj.y = "val"`.
  - Target kompleks pada unpacking tuple: `opts.flag, sub_dict["key"], _ = get_data()`.
* **Augmented In-Place Assignments Lengkap:**
  Mendukung seluruh operator bitwise (`&=`, `|=`, `^=`, `<<=`, `>>=`), pembagian bulat (`//=`), perpangkatan (`**=`), serta aritmatika standar pada variabel, atribut objek, maupun subscript (`dict[k] &= mask`).
* **Comprehension Bersarang & Multi-If (PEP 202, PEP 289):**
  - Multi-loop: `[x for row in matrix for x in row]`
  - Multi-filter: `[x for x in seq if cond1 if cond2]`
* **Multiple Return & Yield Tanpa Kurung:**
  Mengembalikan atau me-yield tuple koma secara langsung: `return config, path, True` dan `yield x, y`.
* **Generator Lazy State Machine & Delegasi (`yield`, `yield from` PEP 380):**
  Generator (`yield`, `yield from sub_generator()`) dikompilasi menjadi state machine resumable yang mendukung `next()`, `.send()`, `.close()`, serta blok `finally:`.
* **Parameter Positional-Only (PEP 570):**
  Mendukung sintaks tanda garis miring: `def hitung(a, b, /, c):`.
* **Konkurensi (`async def / await`):**
  Mendefinisikan coroutine asinkron non-blocking pada native event loop.
* **Import Relatif & Utilitas Dot Python:**
  Mendukung import relatif paket (`from . import helper`, `from ..parent import sub`), simbol Ellipsis (`...`), dan literal float titik (`.5`, `.125`).

---

## 5. FUNGSI-FUNGSI BAWAAN (BUILT-IN)

* `print(*args)`: Mencetak ke konsol tanpa alokasi buffer string Python.
* `getattr(obj, name, default)`: Membaca atribut objek secara dinamis atau mengembalikan nilai default bila tidak ada.
* `len(obj)`: Membaca ukuran array/list secara $O(1)$.
* `range(start, stop, step)`: Iterator angka hardware.
* `abs(x)`, `min(*args)`, `max(*args)`, `sum(iter)`: Pemetaan ke instruksi aritmatika CPU.
* `enumerate(iter)`, `zip(*iters)`: Iterasi multi-koleksi tanpa duplikasi data.
* `int(x)`, `float(x)`, `str(x)`: Konversi tipe data aman.

---

## 6. MODUL STANDAR & MATRIKS KEPUTUSAN

### A. Grafika & Antarmuka: `screenGUI` vs `GUIEngine`
* **`screenGUI` (Jendela & Layar Fisik — Wayland + X11 + ANSI):**
  * ✅ Pure-Zig **Wayland wire client** (`wl_shm` + `memfd_create` + `linux-dmabuf` + fractional HiDPI) dengan fallback otomatis ke **X11 `MIT-SHM` + Present** dan terminal ANSI. Mendukung input lengkap (mouse, wheel, keyboard XKB, clipboard, resize, IME hooks).
* **`GUIEngine` (Kuas, SDF, MSDF & Layout 2D):**
  * ✅ Mendukung primitif kanvas (`draw_pixel`, `draw_rect`, `draw_line`, `draw_circle`, `draw_text`), batch 2D SDF instanced + SIMD dirty-rect software fallback, atlas glif TrueType/MSDF UTF-8 (PEP 686), dan engine layout Flexbox/CSS Grid 2-pass di atas Zero-GC Frame Arena.
* **Aturan Pakai:** Buat kanvas dengan `GUIEngine`, gambar seluruh objek, lalu kirim hasilnya ke monitor via `screenGUI.render(canvas)`.

---

### B. Komputasi GPU: Multi-GPU CUDA, Vulkan Compute, Tiering & `@gpu.kernel`
* **`gpu.field(dims, fill)` (HLA - High-Level Array):**
  * ✅ Grid 2D/3D/tensor dengan koordinat alami `f[y, x]`, lossless FPC (`Max Err: 0.0000`), dan interop buffer zero-copy **PEP 688 + PEP 3118**.
* **`gpu.arena_alloc(bytes)` (LLA - Low-Level Allocator) & Consumer Tiering:**
  * ✅ Alokasi cepat per frame (`gpu.arena_reset()` < 0.2 µs) + profil daya & budget memori Low/Mid/High otomatis (`gpu_tier.zig`).
* **Multi-GPU, Collectives, Vulkan Compute & `@gpu.kernel`:**
  * ✅ `DeviceContext[16]` multi-GPU CUDA (async streams/events, P2P memcpy), kolektif `dlopen` (`libnccl`/`libucp`/`libmpi` + SIMD fallback), **Vulkan 1.2 Compute** SPIR-V (`gpu_vulkan*.zig`), dan kompilasi `#strict` `@gpu.kernel` ke `nvptx64-cuda`, `amdgcn-amdhsa`, atau `spirv64-vulkan`.

---

### C. Konkurensi, Arena Zero-GC & Daemon
* **Arena Memori Deterministik (`with arena():` / `with fixed_arena(N):` / `with py_scope():`):**
  * ✅ `with arena():` memakai TLS `ArenaScope` (`reset(.retain_capacity)`, 0-byte RSS growth); `with fixed_arena(N):` memakai buffer tetap dan melempar `MemoryError` saat OOM; `with py_scope():` melepas seluruh referensi `PyObject*` C-ABI saat keluar blok.
* **`threading` (Multi-Core CPU, Zero Busy-Spin):**
  * ✅ Thread native Linux tanpa GIL, menerima `args` berupa `tuple` maupun `list`, serta `Lock`/`RLock`/`Event`/`Condition` berbasis Linux `futex` (`align(cache_line)`).
* **`asyncio` & `io_uring` / `signal` / `profiling`:**
  * ✅ Event loop non-blocking berbasis `epoll` + `io_uring` (fallback aman ke `epoll`), handler sinyal `linux.sigaction` (`signal.zig`), interpreter terisolasi **PEP 734** (`concurrent.interpreters`), CPU affinity/NUMA (`os.sched_setaffinity`, `os.get_numa_node`), dan profiling PMC **PEP 799** (`profiling.pmc_measure`, `profiling.pmc_scope`, `profiling.read_cycles`).

---

### D. Jaringan & Kompresi Cleanroom
* **`socket` (POSIX Network Lengkap):**
  * ✅ Mendukung TCP server/client (`bind`, `listen`, `accept`, `setsockopt`, timeout), UDP (`SOCK_DGRAM`), `AF_UNIX`, dan `AF_CAN`.
* **`requests` (HTTP/HTTPS Client):**
  * ✅ Mendukung `headers`, `params`, `json`, `data`, `timeout`, serta `Response.json()`, `.content`, `.text`, `.headers`, dan `.raise_for_status()`.
* **Kompresi Native:**
  * ✅ Kompresor cleanroom LZ77 + Fixed Huffman DEFLATE (`zlib`, `gzip`) dan Zstandard compressed-block encoder (`compression.zstd`, **PEP 784**).

---

### E. Kompatibilitas Python 3.10–3.16, `#strict` Rust-Grade & PEP Modern
* **Diagnostik `#strict` Gaya Rust (`error[E...]` dengan `file:line:col` & `^^^`):**
  * ✅ Pemeriksaan statis pra-emisi (PEP 657/626 spans): exhaustive `match` (`E0004`), anotasi wajib (`E0101`), nol kebocoran `Dynamic` (`E0102`), `Send`/`Sync` thread (`E0277`), integer narrowing termasuk `return` (`E0308`), literal overflow (`E0309`), definite assignment (`E0381`), affine `move`/`borrow` (`E0382`/`E0502`), dangling arena lifetime (`E0597`), `@override` (`E0698`), `@deprecated` (`W0702`), `ReadOnly` `TypedDict` (`E0705`), larangan `return`/`break`/`continue` di `finally` (**PEP 765**, `E0765`), dan `@disjoint_base` (**PEP 800**, `E0800`), plus `defer`/`errdefer` dan auto-SIMD `#strict`.
* **PEP Tambahan:**
  * ✅ PEP 695/696/646 (monomorfisasi `comptime T: type`, default, `*Ts`), PEP 647/742 (`TypeGuard`/`TypeIs`), PEP 655/705/728/764 (`TypedDict` `Required`/`NotRequired`/`ReadOnly`/inline), PEP 661 (`sentinels.sentinel`), PEP 686 (UTF-8 mode aktif default), PEP 688 (`memoryview` & `collections.abc.Buffer`), PEP 750 (`t"..."` zero-alloc `.rodata` di `#strict`), PEP 798 (comprehension unpacking via `@memcpy`), PEP 810 (`lazy import` comptime DCE).
* **Target Versi & C-ABI (`3.10`–`3.16` & `3.13t`–`3.16t`):**
  * ✅ Runtime `sys`/`sysconfig` dinamis (`SUNDAPY_PYTHON_VERSION` / `.sundapy_env`), inisialisasi PEP 587 (`SUNDAPY_ISOLATED=1`), subinterpreter PEP 684, dan buffer zero-copy PEP 3118. Output `print()` di-buffer di userspace (64 KB stdout fd 1).

---

## 7. PERINTAH CLI & BUILD TOOLING

| Perintah | Fungsi & Kegunaan |
| :--- | :--- |
| `sundapy --version` / `-v` | Menampilkan versi SemVer `sundapy` & kanal rilis (`0.1.0` tanpa `-` = `release`; `1.9.4-alpha` / `2.2.7-beta` = pre-release). Sama berlaku untuk `sundafetch --version` / `-v`. |
| `sundapy main.py` | Menjalankan program secara normal (mode seimbang). |
| `sundapy --fast main.py` | **Mode Cepat Aman (`--safe` default):** Kompilasi LLVM `-O3` (`-O fast`) + SIMD; pada `#strict` tetap menjaga `@setRuntimeSafety(true)`. |
| `sundapy --unsafe main.py` | **Bypass Memory Verifier:** Melewati layer pre-transpile flow/memory verifier (`E0381`–`E0605`). |
| `sundapy --unsafe-fast main.py` | **Mode Cepat Tanpa Guard:** Mematikan `@setRuntimeSafety(false)` secara eksplisit di `#strict`. |
| `sundapy --transpile main.py` | **Transpile Saja (`.zig-transpile/`):** Menghasilkan proyek Zig 0.17 bersih (`build.zig`, `build.zig.zon`, `src/`) dengan kode Zig 1:1 yang ramping tanpa build/run (opsional `-o <dir>`). |
| `sundapy --build --target <triple> --no-libc --no-panic main.py` | Cross-compile biner statis mandiri tanpa libc (`aarch64-linux-musl`, `arm-linux-musleabihf`, `aarch64-linux-gnu`, `arm-linux-gnueabihf`, `--cpu <model>`, hingga ~3–5 KB ELF pada `#strict`). |
| `./install.sh -s -V 0.1.0 -y` | Membangun & memasang `sundapy` + `sundafetch` dengan stempel versi SemVer (`0.1.0` = release, `1.9.4-alpha` / `2.2.7-beta` = pre-release). |
| `sundapy --build main.py` | Menghasilkan file binary executable mandiri di direktori saat ini. |
| `sundapy --outname app main.py` | Mengompilasi menjadi binary mandiri dengan nama kustom `app`. |
| `sundapy -y main.py` | Memaksa kompilasi ulang (bypass hash cache). |
| `sundapy fetch <package>` | Mengunduh package wheel dari PyPI ke `.cache/pyLibrary`. |
| `sundafetch -p 3.15 <package>` | Mengunduh wheel untuk target Python `3.10`–`3.16` / `3.13t`–`3.16t`, mengevaluasi marker PEP 508, dan menulis `.cache/pyLibrary/.sundapy_env`. |
| `sundapy fetch --build <pkg>` | Mengunduh package lalu otomatis mengompilasi menjadi binary executable mandiri. |
| `sundafetch --build <pkg/dir> -o <bin>` | Mengompilasi library/repo Python menjadi binary mandiri dengan nama kustom. |
| `SUNDAPY_PYTHON_VERSION=3.15t ./app` | Mengatur versi Python / ABI free-threaded pada runtime `sys`, `sysconfig`, dan C-ABI discovery. |
| `SUNDAPY_ISOLATED=1 ./app` | Mengaktifkan mode runtime Python terisolasi via PEP 587 `PyConfig`. |

---

## 8. INTEGRASI VSCODE & DAFTAR SNIPPETS

### Keyboard Shortcuts
* **`Ctrl + Shift + B`:** Menjalankan file aktif saat ini secara otomatis di terminal VSCode.

### Daftar Snippet Cepat (Ketik prefix lalu tekan `Tab`):
* `sunda-strict` $\rightarrow$ Template skrip numerik hardware AOT.
* `sunda-bench` $\rightarrow$ Template microbenchmark presisi nanodetik.
* `sunda-gui` $\rightarrow$ Template window game loop X11 60 FPS.
* `sunda-canvas` $\rightarrow$ Template kanvas gambar 2D (`GUIEngine`).
* `sunda-gpu-field` $\rightarrow$ Template array multidimensi GPU VRAM (HLA).
* `sunda-gpu-arena` $\rightarrow$ Template VRAM fast scratchpad sub-allocator (LLA).
* `sunda-class` $\rightarrow$ Template kelas OOP dengan atribut bertipe hardware.
* `sunda-match` $\rightarrow$ Template pattern matching modern.
* `sunda-tcp-server` $\rightarrow$ Template server jaringan socket TCP.
* `sunda-thread` $\rightarrow$ Template multi-core threading dengan Mutex Lock.
* `sunda-async` $\rightarrow$ Template coroutine asinkron `asyncio`.
* `sunda-http` $\rightarrow$ Template HTTP REST client `requests`.
