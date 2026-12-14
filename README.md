# SundaPy (`v0.1.0`)

**SundaPy** adalah Ahead-Of-Time (AOT) Python-to-Zig transpiler, LLVM native compiler, dan standalone runtime berkinerja tinggi berbasis **Zig `0.17.1`**. SundaPy mentranspilasi kode Python menjadi kode Zig 1:1 yang ramping dan mudah dibaca, lalu mengompilasinya melalui LLVM menjadi biner executable mandiri (*bare-metal ELF* di Linux / Mach-O di macOS / PE di Windows) dengan startup sekejap (`< 2 ms`), **tanpa GC**, dan **nol runtime dependency eksternal**.

Proyek ini dirancang untuk menghadirkan sintaks Python yang ekspresif dengan kontrol memori, kecepatan eksekusi, dan ukuran biner tingkat bahasa sistem (Zig/C) — mulai dari perangkat IoT/ARM berdaya rendah, daemon 24/7, aplikasi GUI desktop modern, hingga komputasi paralel CPU/GPU.

---

## Pilar Arsitektur Utama

1. **Zero GC & Manajemen Memori Deterministik**
   - Tidak ada Garbage Collector maupun Python VM.
   - Mendukung `with arena():` (TLS pooled arena, 0-byte RSS growth setelah warmup), `with fixed_arena(N):` (zero-`malloc` dengan `MemoryError` deterministik), `with py_scope():` (bulk `Py_DECREF` untuk C-ABI), dan Two-Pass Escape Analysis dengan auto-`defer deinit`.
   - **Pre-Transpile `MemoryVerifier`**: layer verifikasi aliran memori sebelum codegen (mendeteksi leak `E0601`/`E0603`/`E0604`, use-after-free `E0383`, double-free `E0384`, quadratic loop concat `E0602`, invalid `mmap` `E0605`, dan uninit `E0381`) yang menghentikan transpilasi saat pelanggaran ditemukan — dapat dilewati secara eksplisit dengan `--unsafe`.
2. **Transpile Zig 1:1 Ramping & Mode `--transpile`**
   - Boilerplate runtime dipisahkan ke `datatype/rt_strict*.zig` dan `datatype/rt_dyn*.zig` sehingga output `.zig` tetap ringkas dan identik strukturnya dengan `.py`.
   - `sundapy --transpile app.py` menghasilkan proyek Zig 0.17 siap edit di `.zig-transpile/` (`build.zig`, `build.zig.zon`, dan `src/` hanya berisi modul yang benar-benar terpakai).
3. **`#strict` Global Sekejam Rust & Hardware Primitives**
   - Menulis `#strict` di baris pertama mengaktifkan pengetikan statis kuat (`i8`..`i1024`, `u8`..`u1024`, `f32`, `f64`, `bool`, `str`), zero boxing, auto-SIMD, `defer`/`errdefer`, serta diagnostik bergaya `rustc` (`E0004`–`E0800`, `W0702`) lengkap dengan `file:line:col` & caret `^^^`.
   - Mode `--no-libc --no-panic` menghasilkan biner statis mandiri hingga **`~3.1 KB` (x86_64)** dan **`~4.7 KB` (aarch64-musl)**.
4. **Zero-GIL Multi-Core Concurrency & Low-Syscall Runtime**
   - Thread Python (`threading`, `_thread`) memetakan langsung ke OS kernel thread (`std.Thread`) dengan sinkronisasi Linux futex cache-line-aligned (`Mutex`, `RLock`, `Event`, `Condition`, `0` busy-spin).
   - Output `print()` di-buffer di userspace (64 KB `stdout`, 1 syscall `write` untuk 1.000 baris), `asyncio` non-blocking berbasis `epoll` + `io_uring`, `signal` via `sigaction`, `socket` lengkap (`TCP`/`UDP`/`AF_UNIX`/`AF_CAN`), serta kompresor cleanroom murni Zig untuk DEFLATE (`zlib`/`gzip`) & Zstandard (`compression.zstd`).
5. **GPU Computing & Desktop GUI Pure Zig (Zero External GUI/Driver SDK)**
   - **`gpu` Engine**: dukungan Multi-GPU CUDA (`DeviceContext`), Vulkan 1.2 Compute SPIR-V, consumer GPU power tiering, dynamic collectives (`NCCL`/`UCX`/`MPI` + SIMD fallback), compiler `@gpu.kernel` (`nvptx64-cuda`, `amdgcn-amdhsa`, `spirv64-vulkan`), dan kompresi VRAM FPC lossless.
   - **`screenGUI` & `GUIEngine`**: klien wire-protocol murni Zig untuk **Wayland** (`wl_shm`, `dmabuf` hook, HiDPI `wl_surface.set_buffer_scale`), **X11** (`MIT-SHM`/Present), dan **ANSI** headless dengan monitor-aware scaling (`screen_scale.zig`), 2D SDF batch, TrueType/MSDF text atlas, dan Flexbox/Grid layout.
6. **Kompatibilitas Ekosistem Python & PEP (3.8–3.16)**
   - **Host C-ABI Bridge**: tautan dinamis `libpython3.10`–`3.16` & free-threaded `3.13t`–`3.16t` on-demand (mode Pure Native = 0% linkage Python; otomatis aktif saat mengimpor binary wheel seperti NumPy/PyTorch/SciPy), mendukung PEP 587 (`SUNDAPY_ISOLATED=1`), PEP 684 subinterpreter, dan PEP 3118 zero-copy buffer.
   - **Direct C & Zig Interop**: impor langsung `.h`/`.c` (`zig translate-c` + `#@link`) dan modul `.zig`, plus dynamic FFI untuk `.so`/`.dll`.
   - **PEP Modern**: `match`/`case` (PEP 634), `except*` / `ExceptionGroup` (PEP 654), lazy `__annotations__` (PEP 649), generics & `type` alias (PEP 695/696/646), `TypeGuard`/`TypeIs` (PEP 647/742), `TypedDict` `Required`/`NotRequired`/`ReadOnly` (PEP 655/705/728/764), `sentinels` (PEP 661), UTF-8 mode (PEP 686), `memoryview`/`Buffer` (PEP 688), `@override` (PEP 698), `@deprecated` (PEP 702), `concurrent.interpreters` (PEP 734), `t"..."` template string (PEP 750), larangan exit di `finally` (PEP 765), `compression.zstd` (PEP 784), comprehension unpacking (PEP 798), PMC profiling (PEP 799), `@disjoint_base` (PEP 800), `lazy import` (PEP 810), dan `d"..."` dedent string (PEP 822).

---

## Instalasi Cepat

Prasyarat: **Zig `0.17.1`** dan **Python 3** (untuk sinkronisasi embed saat build).

```bash
# Build & pasang sundapy + sundafetch (versi default dari build.zig.zon: 0.1.0 release)
./install.sh -s -y

# Atau tetapkan versi SemVer sendiri (tanpa '-' = release; dengan '-' = pre-release)
./install.sh -s -V 0.1.0 -y
./install.sh -f -V 1.9.4-alpha -y

# Cek versi terpasang
sundapy --version      # atau: sundapy -v
sundafetch --version   # atau: sundafetch -v
```

---

## Ringkasan CLI `sundapy` & `sundafetch`

```bash
# Inisialisasi proyek baru (main.py, typings .pyi, VS Code tasks & docs)
sundapy init

# Jalankan skrip Python langsung (Wyhash cache, startup < 2 ms)
sundapy main.py
sundapy --fast main.py

# Transpile saja menjadi proyek Zig 0.17 bersih di .zig-transpile/
sundapy --transpile main.py
cd .zig-transpile && zig build run

# Bypass pre-transpile MemoryVerifier (atau matikan guard runtime #strict)
sundapy --unsafe main.py
sundapy --unsafe-fast main.py

# Build executable mandiri & cross-compile ARM/IoT static musl
sundapy build main.py -o my_app
sundapy build --target aarch64-linux-musl --no-libc --no-panic main.py -o app_arm64
sundapy build --target arm-linux-musleabihf --no-libc --cpu cortex_a53 main.py -o app_armv7

# Package manager terisolasi (dipasang ke .cache/pyLibrary/)
sundafetch numpy requests beautifulsoup4
sundafetch -p 3.15 -r requirements.txt
sundafetch --build yt-dlp -o yt-dlp-bin
```

---

## Dokumentasi & Referensi

- **[SUNDAPY_GUIDE.md](SUNDAPY_GUIDE.md)**: Panduan praktis developer (Bahasa Indonesia), cheatsheet tipe hardware, matriks keputusan modul, dan daftar perintah CLI.
- **[docs-sundapy-en.md](docs-sundapy-en.md)**: Manual referensi teknis lengkap (English) mencakup tata bahasa, sistem tipe, memori tanpa GC, C/FFI interop, diagnostik compiler, dan cookbook.
- **[AGENTS.md](AGENTS.md)**: Spesifikasi arsitektur lengkap & peta modular `465` file `src/**/*.zig` (seluruh file `<= 400` baris) untuk kontributor maupun AI agent.
- **[tests_sundapy/](tests_sundapy/)**: Kumpulan `187` file uji otomatis (`183/183` non-interaktif + skenario GUI/GPU). Jalankan dengan `./run_tests.sh` dan unit test Zig via `zig build test`.

---

### DO WITH YOUR OWN RISK

**Keseluruhan project ini dibangun dengan menggunakan bantuan Gemini 3.1 Pro High + Agy-cli + Ponytail skill. Selain memudahkan proses pengembangan, hal ini juga karena saya sendiri penggagas projek ini merasa masih skill issue terutama untuk low-level programming seperti memory management, interaksi dengan OS / Kernel, dan keterbatasan knowledge tentang algoritma pemrograman. Perlu diingat kembali projek ini adalah pure hobi dan eksperimen saja, kalau merasa ada yang terbantu dengan projek ini saya sangat bersyukur dan jangan lupa menautkan sumber :V.**
