# SundaPy & Sundafetch: The AI Agent Specification, Architectural Guide, and Integration Manual

**Welcome, AI Agent.**
This document is the absolute single-source-of-truth regarding the architecture, operational semantics, codebase layout, and developer integration guidelines for **SundaPy** and its companion package manager **sundafetch**.

When an AI agent is tasked with creating, maintaining, optimizing, testing, or building Python projects with SundaPy, or extending the SundaPy compiler itself, **this manual is the primary reference**. Do not assume standard CPython interpreter constraints or behaviors apply universally here.

---

## 1. Executive Overview & Core Philosophy

### 1.1 What is SundaPy?
**SundaPy** is an extreme-performance **Ahead-Of-Time (AOT) Python-to-Zig transpiler, LLVM native compiler, and standalone runtime**. It translates standard Python source code directly into pure native Zig source code, which is then compiled via Zig's LLVM backend into tiny, self-contained, bare-metal native executable binaries (ELF on Linux, Mach-O on macOS) with instantaneous startup times (< 2 ms) and zero runtime dependencies.

SundaPy is engineered as a **drop-in substitute** for developers and AI agents who want to execute Python projects with bare-metal, native machine performance while completely shedding the performance bottlenecks of the standard Python Virtual Machine (CPython).

### 1.2 Core Architectural Pillars

```text
+-----------------------------------------------------------------------------------------+
|                                SUNDAPY ARCHITECTURAL PILLARS                            |
+-----------------------------------------------------------------------------------------+
|                                                                                         |
|  1. ZERO PYTHON VM OVERHEAD                                                             |
|     - No CPython interpreter, no bytecode loop, no PVM overhead.                        |
|     - Python AST is lowered directly to pure native Zig source code.                    |
|     - Compiled into standalone ELF binaries (often < 500 KB) with bare-metal execution. |
|                                                                                         |
|  2. TRUE MULTI-CORE CONCURRENCY & ZERO GIL                                              |
|     - The Global Interpreter Lock (GIL) is completely eliminated.                       |
|     - Python threads map directly to native OS kernel threads (std.Thread).             |
|     - CPU-bound parallel workloads scale linearly across all CPU cores.                 |
|                                                                                         |
|  3. SEAMLESS PYTHON ECOSYSTEM COMPATIBILITY (C-ABI INTEGRATION)                         |
|     - Full compatibility with the existing Python ecosystem (PyPI / pip).               |
|     - Host Python C-ABI bridge dynamically links libpython3.*.so on-demand.             |
|     - Binary packages (NumPy, PyTorch, SciPy, bs4, etc.) run with zero friction.        |
|     - Dual-mode: Pure Native Mode (0% Python linkage) vs Enabled C-ABI Mode.            |
|                                                                                         |
|  4. OPTIONAL STRONG STATIC TYPING & RAW HARDWARE OPTIMIZATION (#strict)                 |
|     - #strict directive on line 1 enables optional strong static typing.                |
|     - Hardware primitive types (i8..i1024, u8..u1024, f32, f64, bool).                  |
|     - Zero dynamic boxing overhead (bypasses 64-byte Dynamic tagged union).             |
|     - Direct CPU register and stack allocation via Two-Pass Escape Analysis.            |
|     - Raw CPU ALU instructions, SIMD vectorization, and @setRuntimeSafety guards.       |
|                                                                                         |
+-----------------------------------------------------------------------------------------+
```

1. **Elimination of the Python VM**:
   Standard Python programs depend on the CPython virtual machine to interpret bytecode sequentially. SundaPy completely removes this dependency. The Python source code is transpiled to optimized Zig code and compiled directly into native machine code. Programs execute directly on hardware registers and native system call interfaces.

2. **Zero Global Interpreter Lock (No GIL)**:
   In CPython, multithreading is crippled by the Global Interpreter Lock (GIL), forcing threads to serialize execution. In SundaPy, multithreading (`import threading` or `import _thread`) spawns true POSIX/OS kernel threads (`std.Thread`). Parallel computing, physics loops, ray tracing, and vector operations achieve genuine 100% multi-core CPU saturation.

3. **Full Python Ecosystem Compatibility (Host Python C-ABI)**:
   SundaPy does not isolate itself from the vast Python package ecosystem. When code imports pure Python modules or SundaPy native standard libraries, SundaPy runs in **Pure Native Mode** (`[SUNDAPY] Python C-ABI compatibility layer: NOT REQUIRED`). When binary extension wheels containing compiled `.so` or `.pyd` files (such as `numpy`, `torch`, `scipy`, or `pandas`) are imported, SundaPy automatically switches to **Enabled C-ABI Mode** (`[SUNDAPY] Python C-ABI compatibility layer: ENABLED`). It dynamically links against the host device's existing `libpython3.*.so` runtime via `dlopen`/`dlsym`, marshals arguments, and releases the GIL during heavy operations.

4. **Optional Strong Static Typing & Raw Code Optimization (`#strict`)**:
   By placing `#strict` on the very first line of a script, developers can opt into strong static typing. Types are not mere hints—they are strictly enforced at compile time. Variables and functions map directly to native Zig hardware types (`i32`, `i64`, `f32`, `f64`, etc.), eliminating all boxing overhead and memory allocations.

5. **Zero External GUI/Network Dependencies**:
   SundaPy's standard libraries (`screenGUI`, `GUIEngine`, `socket`, `requests`, `gpu`) are written in 100% pure Zig using direct Linux kernel syscalls and wire protocols—requiring zero external C libraries like Xlib, XCB, SDL, GTK, Qt, or OpenSSL.

---

## 2. Package Management with `sundafetch`

### 2.1 Overview & Architecture
`sundafetch` is a standalone, high-performance, zero-dependency package manager and wheel installer built directly into the SundaPy repository (`src/fetcher/`). It serves as an isolated, modern alternative to `pip`.

### 2.2 Key Features
- **Zero External Dependencies**: Implemented in 100% pure Zig using `std.http.Client` for network requests and an internal pure Zig ZIP/Deflate decompressor (`src/fetcher/zip.zig`).
- **Target Environment Autodetection & Python 3.10–3.16 Support**: Inspects the host machine (or accepts `-p, --python-version <ver>` / `SUNDAPY_PYTHON_VERSION` for `3.10`–`3.16` and free-threaded `3.13t`–`3.16t`) to determine:
  - Python version (`sys.version_info`)
  - Target ABI tag (e.g. `cp310`–`cp316`, or free-threaded `cp313t`–`cp316t`)
  - Target OS (`linux`, `macosx`)
  - Target CPU architecture (`x86_64`, `aarch64`)
  - Persists resolved environment metadata in `.cache/pyLibrary/.sundapy_env` for compiler/runtime alignment.
- **Direct PyPI JSON API Integration & PEP 508 Markers**: Queries `https://pypi.org/pypi/<pkg>/json` directly, evaluates wheel compatibility according to PEP 425 tags, and evaluates PEP 508 environment markers (`src/fetcher/markers.zig` `evaluateMarker`) before downloading matching `.whl` archives.
- **Recursive Dependency Resolution**: Parses `requires_dist` metadata from wheel `METADATA` files, resolving and downloading transitive dependencies automatically.
- **Strictly Isolated Local Installation**: All packages are installed into `.cache/pyLibrary/` within the project root. This ensures:
  - Zero contamination of system or global Python environments.
  - Fully reproducible, project-local dependency resolution.
  - Offline execution once dependencies are cached.
- **Supply-Chain & Archive Security Hardening**:
  - **Zip-Slip Prevention**: Path sanitization, segment verification, and traversal rejection (`..`, `:`, `/`, `\0`).
  - **Decompression Bomb Protection**: Quotas enforcing max entry size (1 GB), total archive size (4 GB), entry count (50,000), and max compression ratio (100:1).
  - **Symlink & Special File Rejection**: Rejects symlinks and device files violating PEP 427.
  - **Cryptographic Digest Validation**: Automatic streaming SHA-256 calculation and verification against PyPI JSON digests.
  - **Package & Identifier Validation**: Strict PEP 508 / PEP 426 package name sanitization and entrypoint identifier verification.
- **Native TLS Certificate Handling**: Uses Zig's `std.crypto.Certificate.Bundle.rescan` to load root trust anchors from the host operating system without requiring OpenSSL.

### 2.3 CLI Usage
```bash
# Fetch a single package into .cache/pyLibrary/
sundafetch numpy
# Or via the compiler driver:
sundapy fetch numpy

# Fetch multiple packages
sundafetch requests beautifulsoup4 pillow

# Install from requirements.txt
sundafetch -r requirements.txt
# Or passing requirements file directly:
sundafetch requirements.txt

# Fetch or install, then immediately build into a standalone binary:
sundafetch --build yt-dlp
# Or with a custom output binary name:
sundafetch -b yt-dlp -o yt-dlp-bin
# Or build a cloned local repository / directory:
sundafetch --build ./path/to/repo -o my-cli
# Or in the current project directory (auto-detects entrypoints):
sundafetch --build

# Target an explicit Python version / free-threaded ABI (3.10..3.16 or 3.13t..3.16t)
sundafetch --python-version 3.15 numpy
sundafetch -p 3.15t -e ./local_pkg

# Help
sundafetch --help
```

---

## 3. Dual Compilation & Execution Modes: Dynamic vs `#strict`

SundaPy operates in one of two distinct compilation modes determined by the first line of the file:

```text
+------------------------------------------------------------------------------------------------+
|                             COMPILATION MODES COMPARISON MATRIX                                |
+-----------------------------------+------------------------------------------------------------+
| Dynamic Mode (Default)            | #strict Mode (Line 1 Directive)                            |
+-----------------------------------+------------------------------------------------------------+
| First line: Regular Python code   | First line: #strict                                        |
| Dynamic duck typing               | Strong compile-time static type invariance                 |
| Boxed into 64-byte Dynamic union  | Pure hardware primitives (i8..i1024, u8..u1024, f32, f64)  |
| Full Python semantics & flexibility| Bare-metal CPU register & ALU instructions                 |
| Automatic escape stack promotion  | Zero boxing, zero allocation overhead                      |
| Great for scripts, JSON, scraping | Great for algorithms, physics, SIMD, shaders, game loops   |
+-----------------------------------+------------------------------------------------------------+
```

### 3.1 Dynamic Mode (Default)
When `#strict` is absent:
- Every variable is encapsulated within a 64-byte `Dynamic` tagged union (`src/datatype/dynamic.zig`), capable of representing 38 distinct Python runtime types (`i64_type`, `wide_int_type`, `float_type`, `str_type`, `list_type`, `dict_type`, `py_obj_type`, `gpu_buffer_type`, etc.).
- Operations (`+`, `-`, `*`, `[]`, `.`, `()`) resolve dynamically via tagged union dispatchers.
- **Two-Pass Escape Analysis** automatically identifies unescaped local variables and optimizes them onto the native CPU stack, minimizing heap allocations.

### 3.2 `#strict` Mode (Hardware Native Performance)
When `#strict` is placed on line 1:
- **Mandatory Static Type Annotations**: All variable definitions and function signatures must have explicit static types:
  ```python
  #strict

  def calculate_energy(mass: f64, velocity: f64) -> f64:
      kinetic: f64 = 0.5 * mass * velocity * velocity
      return kinetic

  def main() -> void:
      m: f64 = 10.0
      v: f64 = 25.0
      e: f64 = calculate_energy(m, v)
      print(e)

  main()
  ```
- **Supported Hardware Primitive Types**:
  - **Signed Integers**: `i8`, `i16`, `i32`, `i64` (default canonical integer), `i128`, `i256`, `i512`, `i1024`.
  - **Unsigned Integers**: `u8` (bytes, colors), `u16` (ports), `u32` (ARGB packed), `u64` (device pointers, hashes), `u128`..`u1024`.
  - **Floating Point**: `f32` (standard 3D graphics/GPU), `f64` (standard main float).
  - **Boolean**: `bool` (`true`, `false`).
  - **String Slice**: `str` (maps directly to Zig `[]const u8`).
  - **Return Type**: `void` (for functions without a return value).
- **Zero Boxing Overhead**: Primitives map 1:1 to native Zig CPU types. No tagged union wrapper, no reference counting, no heap allocations.
- **Compiler Safety Guards**: The transpiler automatically injects `@setRuntimeSafety(true)`. Arithmetic overflows panic immediately rather than wrapping or corrupting memory silently.
- **Forbidden Constructs in `#strict`**:
  - Untyped variables will fail at transpile time with `error.MissingTypeAnnotation`.
  - Dynamic list comprehensions without an explicit allocator are disallowed to preserve zero-allocation guarantees.

---

## 4. Python C-ABI Integration & Ecosystem Compatibility

One of SundaPy's crowning architectural achievements is the transparent C-ABI bridge (`src/datatype/python_abi.zig`, `src/datatype/python_abi/`).

```text
+------------------------------------------------------------------------------------------+
|                              PYTHON C-ABI BRIDGING ARCHITECTURE                          |
+------------------------------------------------------------------------------------------+
|                                                                                          |
|    SundaPy Code (Pure Zig / Native Executable)                                           |
|        |                                                                                 |
|        +---> Imports pure Python / stdlib?                                               |
|        |         |                                                                       |
|        |         +--> [PURE NATIVE MODE]                                                 |
|        |              - 0% Python VM linkage                                             |
|        |              - Instantaneous startup (<2ms), tiny ELF binary (<500 KB)          |
|        |                                                                                 |
|        +---> Imports binary wheel (numpy, torch, scipy, etc.)?                            |
|                  |                                                                       |
|                  +--> [ENABLED C-ABI MODE]                                               |
|                       - dlopen("libpython3.*.so", RTLD_LAZY | RTLD_GLOBAL)               |
|                       - Non-recursive flat iterative SO scanner (scanDirForSo)           |
|                       - PyGILState_Ensure() / PyGILState_Release() on native threads     |
|                       - Bidirectional Dynamic <-> PyObject value marshaling              |
|                       - Transparent asynchronous coroutine resolution (_sundapy_eval_coro)|
|                                                                                          |
+------------------------------------------------------------------------------------------+
```

### 4.1 Flat Iterative SO/PYD Scanner (`compiler.zig`)
During compilation, the compiler analyzes import statements. Instead of recursive filesystem directory walks that risk stack exhaustion, SundaPy uses an iterative heap-backed stack scanner (`scanDirForSo`) to detect binary extension modules (`.so` or `.pyd`) in local directories and `.cache/pyLibrary/`.

### 4.2 Dynamic Loading & Discovery (`discovery.zig`, `symbols.zig`)
If binary modules are detected:
- `discovery.zig` (`openPythonDynLib`, `parseVersionSpec`) dynamically probes and loads the host's Python shared library across `3.10`–`3.16` and free-threaded `3.13t`–`3.16t` (`libpython3.16.so`/`libpython3.16t.so` down through `libpython3.10.so`), honoring `SUNDAPY_PYTHON_LIB`, `SUNDAPY_PYTHON_VERSION`, and `.cache/pyLibrary/.sundapy_env`.
- No C headers or build-time Python development libraries (`python3-dev`) are required during initial SundaPy compilation.
- `symbols.zig` resolves core CPython symbols at runtime: `Py_Initialize`, `Py_InitializeFromConfig`, `Py_NewInterpreterFromConfig`, `PyObject_GetBuffer`, `PyBuffer_Release`, `PyImport_Import`, `PyObject_Call`, `PyGILState_Ensure`, `PyGILState_Release`, `PyEval_SaveThread`, etc.

### 4.3 GIL State Management, PEP 587 Config & PEP 684 Subinterpreters (`config.zig`)
When running across multi-core native threads:
- **PEP 587 Initialization (`initPythonRuntime`)**: Initializes CPython via `PyPreConfig` and `PyConfigHead` / `Py_InitializeFromConfig` with UTF-8 mode enabled, supporting isolated runtime mode via `SUNDAPY_ISOLATED=1` (`true`/`yes`) with graceful fallback to `Py_Initialize`.
- **PEP 684 Per-Interpreter GIL (`newSubinterpreter`, `Subinterpreter`)**: Wraps `PyInterpreterConfig` and `Py_NewInterpreterFromConfig` to create isolated subinterpreters with `GIL_OWN` or `GIL_SHARED` policies.
- SundaPy saves the main thread state with `PyEval_SaveThread()`, freeing the GIL. Whenever a native thread interacts with a CPython object, it acquires the GIL via `PyGILState_Ensure()` and immediately releases it via `PyGILState_Release()`.
- Native CPU computations outside the C-ABI call continue running completely in parallel across cores without GIL interference!

### 4.4 Value Marshaling & PEP 3118 Zero-Copy Buffer Protocol (`conv.zig`, `buffer.zig`)
Automatic bidirectional conversion:
- Integers: `i64` $\leftrightarrow$ `PyLong_FromLongLong` / `PyLong_AsLongLong`
- Floats: `f64` $\leftrightarrow$ `PyFloat_FromDouble` / `PyFloat_AsDouble`
- Booleans: `bool` $\leftrightarrow$ `PyBool_FromLong`
- Strings: `[]const u8` $\leftrightarrow$ `PyUnicode_FromStringAndSize` / `PyUnicode_AsUTF8AndSize`
- Lists & Tuples: Native lists $\leftrightarrow$ `PyList_New` / `PyTuple_New`
- Dictionaries: Native dicts $\leftrightarrow$ `PyDict_New` / `PyDict_SetItemString`
- Objects: Arbitrary CPython objects wrap into `Dynamic.value.py_obj_type`.
- **PEP 3118 Buffer Protocol (`buffer.zig`)**: Zero-copy native access to CPython buffer objects (`Py_buffer`, `BufferView`, `acquireBufferRaw`, `acquireContiguousRaw`, `release`/`deinit`) for contiguous `bytes`, `memoryview`, and NumPy array memory views.

---

## 5. Built-in Subsystems & Standard Library Deep Dive

### 5.1 GPU Computing Engine (`sundapy_std/gpu.zig`, `gpu_types.zig`, `GUIEngine.zig`)
SundaPy provides a high-throughput, bare-metal GPU computing engine:
- **Dynamic Multi-Distro Driver Loading**: Dynamically probes 17+ distribution paths (Arch, CachyOS, Ubuntu, Debian, Fedora, Jetson ARM64, Alpine) for `libcuda.so.1`, `libvulkan.so.1`, and `libOpenCL.so.1`. Zero CUDA Toolkit required.
- **Hardware Virtual Memory Management (VMM)**: Direct driver calls to `cuMemAddressReserve`, `cuMemCreate`, `cuMemMap`, and `cuMemSetAccess` for physical allocation stitching.
- **Pinned Host Memory (Page-Locked DMA)**: `gpu.alloc_pinned(size, "f32")` allocates memory with `cuMemHostAlloc` for zero-staging-bounce DMA PCIe transfers.
- **Sub-1.5 µs CUDA Graph Engine**: Instantiates and executes dependency graphs (`cuGraphCreate`, `cuGraphAddKernelNode`, `cuGraphInstantiate`, `cuGraphLaunch`) for near-zero launch overhead.
- **Multi-Codec Memory Compression**: Built-in GPU compression algorithms including FPC (Floating-Point Compression), LZ, Quantization, and Ultra-compression.
- **Memory Abstractions**:
  - High-Level Arrays (HLA): `gpu.field(dims, fill)` for natural multidimensional grid indexing (`f[y, x]`).
  - Low-Level Allocator (LLA): `gpu.arena_alloc(bytes)` and `gpu.arena_reset()` for ultra-fast sub-microsecond scratchpad allocations per frame.
  - Multi-Worker Pool: `gpu.pool_dispatch(func, args)` for parallel background compute batches.
- **CPU SIMD Fallback**: If no GPU driver is installed, SundaPy automatically executes kernels using a high-speed multi-core CPU SIMD engine without failing.

### 5.2 Zero-Dependency Desktop GUI Engine (`sundapy_std/screenGUI.zig`, `GUIEngine.zig`)
- **100% Pure Zig Wire Protocol**: Communicates directly over the Linux Unix domain socket `/tmp/.X11-unix/X{display}`. Compatible with native X11 servers and Wayland compositors (via Xwayland).
- **0 Bytes External C GUI Libraries**: Eliminates all dependencies on Xlib, XCB, SDL, GLFW, GTK, or Qt.
- **Authentication**: Natively parses binary `MIT-MAGIC-COOKIE-1` from `$XAUTHORITY` / `~/.Xauthority`.
- **Ultra-High Framerate Blitting**: Chunked scanline `PutImage` requests render full-screen 1440p/4K frames in < 2.5 ms (achieving 60–120+ FPS).
- **Interactive Event Loop**: Non-blocking `recvfrom(MSG.DONTWAIT)` loop captures keyboard keysyms, mouse coordinates, and window close events (`WM_DELETE_WINDOW`).
- **Telemetry HUD**: Real-time on-screen telemetry tracking FPS, render time, display time, GPU %, CPU %, and RSS memory usage.
- **2D Drawing API (`GUIEngine`)**: Primitive canvas functions for drawing pixels, lines, rectangles, circles, anti-aliased text, and blitting bitmap surfaces.

### 5.3 Concurrency & Multithreading (`threading.zig`, `_thread.zig`, `asyncio.zig`)
- **Zero-GIL POSIX Threads**: `threading.Thread(target=fn, args=(...))` creates native OS kernel threads.
- **Mutex Locks**: `threading.Lock()` provides non-blocking and blocking synchronization primitives.
- **Asynchronous Coroutines**: `async def`, `await`, `asyncio.sleep()`, and `asyncio.gather()` operate on a native event loop.

### 5.4 Networking (`socket.zig`, `requests.zig`)
- **Raw POSIX Sockets**: `socket.socket(AF_INET, SOCK_STREAM)` provides non-blocking TCP/UDP network communication.
- **Native HTTP/1.1 Client (`requests`)**: Zero-dependency pure Zig HTTP client with `requests.get()`, `requests.post()`, header support, and JSON parsing.

### 5.5 Direct C & Zig Interoperability vs Dynamic FFI (`zig translate-c`, `@import`, `ffi.zig`, `#@link`)
- **Direct C Header Import**:
  Imports `.h` or `.c` files directly using the `import` keyword with automatic linking. Zig 0.17 removed `@cImport`, so at transpile time SundaPy runs `zig translate-c` once per header (`src/core/cimport.zig`) into `.cache/src/__cimport/<header>.zig` and emits a plain `@import` of it:
  ```python
  import "math.h" as cmath
  #@link "-lm"

  print(cmath.sqrt(144.0))
  ```
- **Direct Zig Source Import**:
  Native Zig files (`.zig`) can be imported directly using the standard `import` keyword. SundaPy compiles and links them directly without boxing overhead, supporting structs, methods, error unions, and constants across both Dynamic and `#strict` modes:
  ```python
  import "fixtures/sample_zig_lib.zig" as my_zig
  from "fixtures/sample_zig_lib.zig" import Point, add_i32

  # Direct struct instantiation and method invocation
  pt = Point.init(10, 20)
  print(pt.sum())
  ```
  Or importing project-local Zig modules directly without quotes:
  ```python
  import sample_zig_local
  print(sample_zig_local.local_double(21))
  ```
- **Dynamic FFI Subsystem for Shared Objects (`.so`, `.dll`)**:
  Compiled dynamic libraries from Rust, Go, C++, or prebuilt Zig remain controlled explicitly through the `ffi` module:
  ```python
  import ffi

  libc = ffi.load("libc.so.6")
  puts = libc.get_fn("puts", "i32", ["str"])
  puts("Hello from direct libc FFI!")
  ```

### 5.6 Modern Python Syntax & PEP Features (3.8–3.16)
SundaPy supports a comprehensive suite of modern Python 3.8–3.16 syntax constructs, PEP specifications, and advanced control flow features lowered directly to native machine instructions:

- **Structural Pattern Matching (PEP 634)**:
  `match` and `case` are handled contextually as soft keywords rather than globally reserved keywords, so `re.match()` and `obj.case` parse with zero collisions. Supports literal, wildcard, sequence starred patterns (`[first, *mid, last]`), mapping patterns with `**rest` (`{"kind": k, **rest}`), and class patterns with `__match_args__` (`stmt_match_pattern.zig`, `stmt_match_class_map.zig`).
- **Exception Groups & `except*` (PEP 654)**:
  Full native support for `ExceptionGroup`, `.subgroup()`, `.split()`, and multi-handler `except*` group splitting (`stmt_try_group.zig`, `dynamic/exception_group.zig`).
- **Type Parameter Syntax & Type Aliases (PEP 695)**:
  Supports `type Alias[T] = ...` and `typing.TypeAliasType` (`stmt_type_alias.zig`, `dynamic/pep_objects.zig`) alongside standard function names like `def id(...)`.
- **Template Strings (PEP 750) & `string.templatelib`**:
  Full runtime lowering for `t"..."` / `rt"..."` template string literals (`expr_tstring.zig`, `string_templatelib.zig`, `dynamic/pep_objects.zig`) exposing `.strings`, `.interpolations` (`Template`, `Interpolation`), and `.values`.
- **Deferred / Lazy Annotations (PEP 649) & `annotationlib`**:
  Supports function/class/module `__annotations__` and `annotationlib` (`Format.VALUE`, `Format.FORWARDREF`, `Format.STRING`, `get_annotations`, `call_annotate_function`) via `stmt_annotations.zig` and `sundapy_std/annotationlib.zig`.
- **Variadic Context Managers (`with` / `__exit__`)**:
  Supports both standard 3-argument `__exit__(self, exc_type, exc_val, exc_tb)` and variadic `__exit__(self, *args)` exception suppression/cleanup protocols.
- **Matrix Multiplication (`@` / `@=`) & User Operator Dunders (`ZigObj`)**:
  Supports native list/matrix `@` multiplication (`dynamic_ops_matmul.zig`) and user-defined operator dunders (`__add__`, `__radd__`, `__sub__`, `__mul__`, `__truediv__`, `__matmul__`, `__imatmul__`, `__eq__`, `__lt__`, `__len__`, `__getitem__`, `__setitem__`, `__contains__`, `__call__`, `__str__`, `__repr__`) via `dynamic/zig_obj.zig`.
- **Multiple Inheritance & C3 MRO (`stmt_class_mro.zig`)**:
  Resolves diamond inheritance hierarchies with C3 Method Resolution Order linearization, `super()` dispatch, and `isinstance` checks across bases.
- **Lazy Resumable Generator State Machines (`stmt_gen*.zig`)**:
  Generators (`yield`, `yield from`) compile to heap/state-machine iterators (`IterState`) supporting `next()`, `.send()`, `.close()`, and `finally:` cleanup on completion.
- **Python 3.10–3.16 Native Standard Library Additions**:
  Includes `compression.zstd` (`ZstdCompressor`, `ZstdDecompressor`, `compress`, `decompress`, `get_frame_info`), `itertools.pairwise` / `itertools.batched`, `math.sumprod` / `math.fma`, `os.process_cpu_count`, `functools.cache`, `warnings.deprecated`, and dynamic `sys` / `sysconfig` (`sys.version_info`, `sys.hexversion`, `sys.abiflags`, `sys._is_gil_enabled()`, `sysconfig.get_python_version()`) honoring `SUNDAPY_PYTHON_VERSION` and `.sundapy_env`.
- **Contextual Keyword `const`**:
  `const` is treated contextually in statement parsing (`const <name> = <val>`) rather than as a hard lexer keyword, allowing existing Python libraries and variable names using `const` to operate without syntax errors.
- **Raw F-Strings & Triple-Quoted F-Strings (PEP 498)**:
  Full case-insensitive support for raw formatted string literals (`rf"..."`, `fr"..."`, `RF"..."`, `FR"..."`, `rF"..."`, `fR"..."`) and their triple-quoted multiline equivalents (`rf'''...'''`, `fr"""..."""`). Escape sequences like backslashes are preserved verbatim while `{expr}` interpolations are resolved.
- **Balanced-Bracket F-String Slicing Protection**:
  Expression interpolations within f-strings dynamically track bracket nesting depth (`()`, `[]`, `{}`). Colons inside slices (e.g. `f'{x[:9]}'` or `f'{data["key"][:5]}'`) or dictionary lookups are correctly preserved as subscript ranges rather than prematurely splitting the format specifier.
- **Multi-Argument & Nested Lambda Functions**:
  `lambda a, b, c: expr` parses multi-parameter signatures using depth-colon tracking. Colons inside parameter default values or nested lambdas do not mis-terminate the parameter list, and commas before the colon are cleanly isolated from statement delimiters.
- **Comprehension Logical Operators Precedence (PEP 202, PEP 289)**:
  Comprehension `for` clauses and `if` filters support full logical boolean expressions with correct Pratt assignment precedence (`[x for x in seq if cond1 or cond2]`, `[x for x in seq if not a and b]`, and chained `or` in iterables).
- **Parenthesized & Nested Tuple Unpacking in Comprehensions**:
  Supports parenthesized and bracketed tuple targets in comprehension iteration (e.g. `for (a, b) in pairs`, `for [k, v] in items`, `for quality, (video_url, format_id) in formats`).
- **Extended Iterable Unpacking (PEP 3132)**:
  Supports starred targets anywhere in assignment unpacking (`a, *b, c = seq`, `*head, tail = seq`, `min_w, max_w, *_ = seq`). Lowered directly to slice operations without allocating intermediate wrapper lists.
- **Literal Sequence & Dictionary Unpacking (PEP 448)**:
  - Starred unpacking in list and tuple literals: `[*a, *b, c]` and `(*x, y, *z)` iteratively unpack sequences into the target container.
  - Double-starred unpacking in dictionary literals: `{**d1, "key": val, **d2}` automatically lowers to dictionary updates without intermediate copies.
- **Walrus Assignment Operator (`:=`) Scope Hoisting (PEP 572)**:
  Variables introduced via walrus expressions (`if (match := pattern.search(line)):`) are collected by `collectVars` and hoisted into the enclosing function or module scope. L-value emission ensures assignment expressions cleanly write to the target variable and return the evaluated value.
- **Slice Assignment Mutations**:
  Full support for mutable slice assignments (`lst[:] = other`, `lst[start:stop] = items`, `seq[::2] = vals`). Lowers directly to `setDynamicSlice` using native `replaceRange` on dynamic lists and `PySlice_New` / `PyObject_SetItem` for C-ABI objects.
- **Exception Chaining (`raise ... from ...`) (PEP 3134)**:
  Supports `raise exc from cause` syntax, consuming the `from` clause and attaching the explicit cause to `.raise_stmt.from_exc` in the AST.
- **Attribute & Field Type Annotations (PEP 526)**:
  Supports annotated variable and attribute assignments (`self.field: str = val`) lowered to attribute assignments, as well as standalone unassigned type declarations (`title: str`, `count: int`, `self.id: int`) lowered to non-emitting stubs.
- **Multi-Identifier `global` & `nonlocal` Statements**:
  Supports multiple comma-separated variables in scope declarations (`global a, b, c`, `nonlocal x, y`).
- **Unparenthesized Iterable Tuples in Loop Statements**:
  Supports implicit tuples in `for` loop iterables (`for item in 10, 20, 30:`).
- **Resilient Bare Return & Yield at Block Boundaries**:
  Scanner and statement parser check token bounds before expression evaluation, ensuring bare `return` or `yield` at the end of indented blocks or files do not consume trailing `Dedent` or `EOF` tokens.
- **Radix Attribute Access Support**:
  Binary, octal, and hexadecimal integer literals followed directly by attribute access (e.g. `0b110.__and__`, `0xFF.to_bytes()`) are lexed cleanly without false float classification.
- **Nested Comprehensions & Multi-Clause Filters (PEP 202, PEP 289)**:
  Full multi-level nested `for` clauses in list, dict, and set comprehensions (e.g. `[x for row in matrix for x in row]`) and multi-clause `if` filters (`[x for x in seq if cond1 if cond2]`).
- **`del` Statement**:
  Explicit deallocation and deletion targeting identifiers (`del var`), dictionary items (`del dict[key]`), list indices (`del list[idx]`), object attributes (`del obj.attr`), and comma-separated deletion sequences (`del a, b, c`).
- **Multi-Clause Exception Handling (`try ... except ... else ... finally`)**:
  Full exception handling matching Python semantics:
  - Multi-type tuple exceptions: `except (TypeError, ValueError) as err:`.
  - Multiple sequential `except` blocks per `try` statement with fallback bare `except:`.
  - Non-throwing success branches (`else:`).
  - Unconditional execution cleanup blocks (`finally:`).
- **Augmented In-Place Assignments**:
  - Full bitwise in-place operations: `&=`, `|=`, `^=`, `<<=`, `>>=`.
  - Math in-place operations: `//=`, `**=`, `+=`, `-=`, `*=`, `/=`, `%=`.
  - Supported across variables, container subscripts (`matrix[i][j] //= 2`, `hashmap[k] &= mask`), and object attributes (`node.flags |= 0x01`).
- **Multiple Return & Yield Expressions**:
  Functions can return or yield comma-separated tuples without parentheses (`return config, path, True`, `yield x, y`).
- **Subgenerator Delegation (`yield from` PEP 380)**:
  Transparent delegation from parent generators to subgenerators (`yield from sub_gen()`).
- **Positional-Only Parameters (PEP 570)**:
  Function definitions supporting `/` syntax (`def func(pos_only1, pos_only2, /, regular_arg):`).
- **Complex Target Unpacking & Chained Assignments**:
  - Mixed attribute and subscript targets in unpacked tuples (`opts.a, sub_dict["k"], _ = parse_tuple()`).
  - Chained multi-target assignments (`a = b = c = initial_value`, `opts.mark = opts.remove = "flag"`).
- **F-String Hardening & Error Tolerance**:
  Tolerates empty interpolation expressions (`f"hello{}world"`) and format-specifier-only interpolations (`f"{:>10}"`).
- **Built-in Reflection & Dot Utilities**:
  - Built-in `getattr(obj, name, default)` across dynamic and strict modes.
  - Full relative package imports (`from . import sibling`, `from ..sub import child`).
  - Python Ellipsis (`...`) as valid literal expressions and type stubs.
  - Float literals starting with a dot (`.5`, `.125`).
- **Quiet Speculative SO Probing**:
  Speculative C-ABI binary scanner operates quietly without polluting stdout when checking for optional host Python extension modules.
- **PEP 822 Dedented Strings (`d"..."`)**: Compile-time stripped multiline text.
- **Modern Operators**: Walrus operator `:=`, Null-Coalescing `??`, and Safe Navigation `?.`.
- **Built-in Module Globals (`__file__`, `__package__`)**:
  Transpiled modules automatically declare `pub var __file__: Dynamic = Dynamic.initNone();` and `pub var __package__: Dynamic = Dynamic.initNone();` at the Zig module header. Packages inspecting `__file__` or `__package__` for relative asset loading or introspection compile and run without undeclared identifier errors.
- **`try:` Block Scoping & Variable Pre-declaration**:
  Variables first assigned within `try:` blocks are collected by `collectVars` in `stmt_def.zig` and pre-declared at the function scope (`var ret: Dynamic = undefined;`) with `is_primitive = false`. This guarantees variables initialized inside a `try:` block do not leak as block-local Zig variables and remain accessible after the exception handling construct.
- **Nested Functions (`def`) & Closures with Thread-Local Slots**:
  Nested `def` statements are lowered into native callable closure structs. Enclosing function arguments and local variables are bound into a thread-safe registry `pub threadlocal var __sundapy_closure_slots: [1024]Dynamic`, bypassing Zig's crossed-function local struct constraints. Lambda argument tuples are cloned via `Dynamic.initTuple` to guarantee heap persistence across stack frame boundaries.
- **Function Call Splatting (`*args`, `**kwargs`)**:
  Call sites dynamically unpack positional iterables (`*args`) and keyword dictionaries (`**kwargs`) into native dynamic arguments. Both `.starred` and unary `*` AST structures are supported.
- **Zig Keyword Escaping for Classes & Methods**:
  Classes, structs, and methods sharing names with Zig language keywords (e.g. `class error(Exception):` or `logger.error(...)`) are escaped using Zig's `@"{name}"` identifier syntax (`pub const @"error" = struct`, `_target.@"error"(...)`), preventing backend LLVM parse and field access syntax errors.
- **`@property` Getter & Setter Deduplication**:
  Classes declaring both `@property` getter and setter methods deduplicate the emitted struct members, routing the setter through `set_{name}` to eliminate conflicting member declarations in Zig.
- **Compound `with` Statements & Attribute Target Binding**:
  Full support for comma-separated context managers in a single `with` statement (`with open("a") as f1, open("b") as f2:`) and dotted attribute targets (`with ctx as self.handler:`).
- **Extended Slice Assignment Stride & Step Mutation**:
  Dynamic lists support non-unit step/stride slice mutations (`lst[::2] = [10, 20]`), mutating elements directly in place.
- **Python Standard Library Submodule Dynamic ABI Bridging**:
  Submodules of Python standard libraries (`collections.abc`, `ctypes.wintypes`, `xml.etree.ElementTree`) are automatically recognized and bridged via the host Python C-ABI without PyPI lookup failures.
- **Comprehension Idiom Tuple Unpacking**:
  Built-in comprehension idioms (`any`, `all`, `sum`) support multi-target tuple unpacking (e.g. `any(t in s for t, h in pairs)`).
- **Missing Module Cycle & Infinite Retry Prevention**:
  `handleMissingModules` tracks attempted package installations to prevent infinite retry loops on unresolvable or lowercase PyPI packages.

### 5.7 Real-World Compatibility Milestone: `yt-dlp` Audit
To prove industrial resilience against complex real-world Python codebases, SundaPy was subjected to a comprehensive syntax and parsing audit against the entire `yt-dlp` package (1,044 modules, over 150,000 lines of production Python code, spanning hundreds of media extractors).

```text
+-----------------------------------------------------------------------------------------+
|                          YT-DLP REAL-WORLD COMPATIBILITY AUDIT                          |
+-----------------------------------------------------------------------------------------+
|  Total Python Modules Tested:        1,044 files                                        |
|  Pre-Audit Parse Failures:             288 files (Lexer, soft keyword & syntax errors)  |
|  Post-Optimization Parse Failures:       0 files (100% Parsing Pass Rate)               |
|  Status:                             VERIFIED (1,044 / 1,044 passed)                    |
+-----------------------------------------------------------------------------------------+
```
Every syntactic pattern found in modern Python packages—from deep nested lambdas and raw regex f-strings to contextual `match`/`case` extractors, walrus comprehensions, and chained slice mutations—now parses cleanly without workarounds.

---

## 6. Complete Modular File Registry of `src/` (465 .zig Source Files)

Every file in `src/` adheres to a strict modular design with **strictly $\le$ 400 lines of code per file** (`embedded_datatype.zig`: 74 files; `embedded_stdlib.zig`: 266 stdlib files; `0` `catch unreachable`, `0` `@panic("OutOfMemory")`, `0` `spinLoopHint()` busy-spins):

```text
src/
├── main.zig                              # Minimal entrypoint delegating CLI arguments to runner
├── version.zig                           # SemVer parser & -v/--version printer (release vs -alpha/-beta)
├── embedded_datatype.zig                 # Compile-time @embedFile registry of core runtime datatypes (sundapy)
├── embedded_stdlib.zig                   # Compile-time @embedFile registry of native standard libraries (sundafetch)
│
├── cli/                                  # Command Line Interface & Build Orchestrator
│   ├── runner.zig                        # Main CLI dispatcher (-v/--version, --transpile, --unsafe, --target, caching)
│   ├── builder.zig                       # Executable builder, zig build-exe invocation, --no-libc/--no-panic stripping
│   ├── transpile_export.zig              # Clean .zig-transpile/ project exporter (reachable-only BFS + C headers)
│   ├── transpile_template.zig            # Zig 0.17 build.zig, build.zig.zon & entry launcher template emitter
│   ├── init.zig                          # Project initializer (sundapy init) embedding templates & AGENTS.md
│   ├── missing_modules.zig               # Interactive prompt & auto-installer for missing PyPI dependencies
│   └── templates/                        # Project scaffolding templates
│       ├── main.py                       # Default #strict template file
│       ├── AGENTS.md                     # The definitive AI agent manual (embedded in new projects)
│       ├── SUNDAPY_GUIDE.md              # User cheatsheet & decision matrix
│       ├── pyrightconfig.json            # VSCode type checker configuration
│       ├── typings/                      # Rich Python type stubs (.pyi) for IDE IntelliSense
│       └── vscode/                       # VSCode settings, tasks (Ctrl+Shift+B), and code snippets
│
├── fetcher/                              # `sundafetch` Standalone Package Manager
│   ├── main.zig                          # CLI entrypoint (-p/--python-version, -r, -e, --build)
│   ├── env.zig                           # Environment detection (3.10-3.16 / 3.13t-3.16t), .sundapy_env writer
│   ├── markers.zig                       # PEP 508 environment marker parser and evaluator
│   ├── pkg_scan.zig                      # Package scanning, canonicalization & requirements parsing
│   ├── installer.zig                     # PyPI JSON API client, wheel resolver, transitive dependencies
│   ├── sdist.zig                         # Source distribution (.tar.gz) builder fallback
│   ├── security.zig                      # Supply-chain path traversal, zip-bomb & SHA-256 verification
│   ├── stdlib.zig                        # Native standard library resolver and on-demand offline provisioner
│   ├── types.zig                         # Target environment & package metadata structures
│   ├── wheel_score.zig                   # PEP 425 wheel tag compatibility scoring
│   ├── zip.zig                           # Pure Zig streaming ZIP/Deflate archive decompressor
│   ├── detect_dist.zig                   # Dist-info & egg-info console_scripts entry point parser
│   ├── detect_entry.zig                  # Project entrypoint detection (pyproject.toml, setup.py, __main__.py)
│   └── build_exec.zig                    # Entrypoint wrapper generator & compiler invocation
│
├── core/                                 # Compiler Core State & Orchestration
│   ├── ast.zig                           # Unified Abstract Syntax Tree (AST) node definitions
│   ├── compiler.zig                      # Global compiler state, SO file scanner, missing module tracker
│   ├── compiler_check.zig                # Validates Zig 0.17.x compiler presence in PATH or local cache
│   ├── cache.zig                         # Wyhash-based incremental content hashing, .cache/ management & stale-runtime stamp
│   ├── cimport.zig                       # C header import lowering via `zig translate-c` (replaces removed @cImport)
│   ├── package_resolver.zig              # Module/package resolution, .sundapy_env & SUNDAPY_ISOLATED lookup
│   └── transpile_file.zig                # File-level transpilation pipeline & import dependency graph
│
├── lexer/                                # Indentation-Aware Python Lexer
│   ├── token.zig                         # Token enum and Token structure definitions
│   ├── lexer_keyword.zig                 # Keyword matcher (if, def, class, match, async, strict, etc.)
│   ├── lexer_literal.zig                 # String, f-string, d-string, t-string & numeric literal scanning
│   └── lexer.zig                         # Indentation stack tracker (handles newlines, indents, dedents)
│
├── parser/                               # Pratt Recursive-Descent Parser Engine
│   ├── parser.zig                        # Parser state, operator precedence hierarchy
│   ├── expr.zig                          # Expression parsing dispatcher using Pratt algorithm
│   ├── expr_prefix.zig                   # Prefix expressions (literals, unary, list comp, await, walrus)
│   ├── expr_infix.zig                    # Infix expressions (calls, attributes, indexing, slicing, binops)
│   ├── stmt.zig                          # Statement dispatcher & block indentation processor
│   ├── stmt_decl.zig                     # Function (def) & Class (class) declaration parser
│   ├── stmt_assign_parse.zig             # Assignment expressions parser
│   ├── stmt_control_parse.zig            # Control flow parser (if, while, for, match, try-except*)
│   └── stmt_import_parse.zig             # Import statement parsing (relative, aliased, C/Zig headers)
│
├── transpiler/                           # Code Generation & Emission Engine
│   ├── transpiler.zig                    # Central transpiler struct, code emitter, scope tracker
│   ├── transpiler_scope.zig              # Lexically scoped variable, alias & closure tracking
│   ├── driver.zig                        # Transpilation orchestration, import collection, strict pass
│   ├── driver_helper.zig                 # Module builtin var checks, propagate/bare-ident lowering helpers
│   ├── driver_runtime.zig                # Slim runtime header & alias emitter (imports datatype/rt_*.zig)
│   ├── stmt_dispatcher.zig               # Statement code generation dispatcher
│   ├── stmt.zig                          # Statement emission helpers
│   ├── analysis/                         # Multi-Pass Static, Escape & Ownership Analysis
│   │   ├── analysis.zig                  # Static analysis coordinator
│   │   ├── diagnostic.zig                # rustc-style file:line:col caret diagnostics (PEP 657/626)
│   │   ├── escape.zig                    # Escape analysis orchestrator & storage classifier
│   │   ├── escape_pass1.zig              # Pass 1: Variable definitions, primitive origins, scopes
│   │   ├── escape_pass1_helpers.zig      # Pass 1 helpers: import/builtin shadow & comprehension/f-string walrus scans
│   │   ├── escape_pass2.zig              # Pass 2: Non-escaping auto-defer deinit (containers/_GenState/_ClFrame)
│   │   ├── memory_lattice.zig            # Abstract lifecycle/resource lattice & alloc classifiers
│   │   ├── memory_verifier.zig           # Pre-transpile flow-sensitive leak, UAF, double-free & loop verifier
│   │   ├── memory_verifier_cf.zig        # Control-flow join, try/finally/return/break/continue & match verifier
│   │   ├── memory_verifier_expr.zig      # Expression release, aliasing & arena escape checks
│   │   ├── ownership_checker.zig         # Affine move/borrow, arena region lifetime & Send/Sync checks
│   │   ├── strict_checker.zig            # #strict static type, exhaustive match, definite assignment & narrowing
│   │   └── strict_checker_class.zig      # @override, @deprecated, ReadOnly TypedDict, @disjoint_base, PEP 765
│   ├── stmt/                             # Specialized Statement Generators
│   │   ├── stmt_annotations.zig          # PEP 649 __annotations__ & __annotate__ lowering
│   │   ├── stmt_assign.zig               # Assignments (=, +=, :=, tuple unpacking, subscripts)
│   │   ├── stmt_class.zig                # OOP classes to Zig structs and methods
│   │   ├── stmt_class_helper.zig         # Class dunder, property & strict field helpers
│   │   ├── stmt_class_mro.zig            # Multiple inheritance C3 MRO & super() resolution
│   │   ├── stmt_control.zig              # Control statements (if, while, for, try-except-finally)
│   │   ├── stmt_def.zig                  # Functions, decorators, hardware type signatures
│   │   ├── stmt_def_vars.zig             # Function local variable pre-collection & scope helpers
│   │   ├── stmt_for_idiom.zig            # Optimized counter loops without iterator allocation
│   │   ├── stmt_for_zip.zig              # Unboxed zip() / enumerate() loop lowering
│   │   ├── stmt_gen.zig                  # Generator state-machine core & IterState lowering
│   │   ├── stmt_gen_*.zig                # Generator analysis, control flow, EH, loops & try/finally
│   │   ├── stmt_match.zig                # Pattern matching (match/case) transpilation
│   │   ├── stmt_match_class_map.zig      # PEP 634 mapping (**rest) & class (__match_args__) patterns
│   │   ├── stmt_match_pattern.zig        # PEP 634 sequence starred & binding pattern lowering
│   │   ├── stmt_misc.zig                 # Return, yield, raise, expression statements
│   │   ├── stmt_try.zig                  # try/except/else/finally lowering
│   │   ├── stmt_try_group.zig            # PEP 654 except* / ExceptionGroup splitting lowering
│   │   └── stmt_type_alias.zig           # PEP 695 type Alias[T] = ... lowering
│   └── expr/                             # Specialized Expression Generators
│       ├── expr.zig                      # Dynamic mode expression code generation
│       ├── expr_strict.zig               # Strict mode native expression code generation
│       ├── expr_strict_binary.zig        # Strict mode binary & bitwise expression lowering
│       ├── expr_strict_call.zig          # Strict mode function and method calls
│       ├── expr_strict_call_builtin.zig  # Strict mode built-in function calls
│       ├── expr_strict_call_class.zig    # Strict mode class instantiations
│       ├── expr_strict_method.zig        # Strict mode methods on native structures
│       ├── expr_strict_method_class.zig  # Strict mode class method call helpers
│       ├── expr_access.zig               # Attribute and item access
│       ├── expr_builtin_helper.zig       # Dynamic built-in function call lowering
│       ├── expr_chain_cmp.zig            # Chained comparison (a < b < c) lowering
│       ├── expr_comp.zig                 # List, dict & set comprehension lowering
│       ├── expr_fstring.zig              # F-string interpolation lowering
│       ├── expr_tstring.zig              # PEP 750 t"..." / rt"..." template string lowering
│       ├── expr_ident.zig                # Identifier, builtin exception & module lookup resolution
│       ├── expr_idiom_*.zig              # Bitwise, call, comparison & lowering optimizers
│       ├── expr_lambda.zig               # Lambda & anonymous callable transpilation
│       ├── expr_math_intrinsics.zig      # Hardware math intrinsics (isqrt, gcd, lcm, etc.)
│       ├── expr_method_helper.zig        # Dynamic method dispatch, writeback & error propagation helpers
│       ├── expr_op_map.zig               # Operator mapping tables
│       ├── expr_splat.zig                # Starred (*args/**kwargs) argument splat lowering
│       └── expr_string_tools.zig         # String formatting tools
│
└── datatype/                             # Runtime Datatypes & Standard Library (Pure Zig)
    ├── arena.zig                         # TLS pooled ArenaScope (`with arena():`) & FixedArenaScope (`with fixed_arena(N):`)
    ├── rt_strict.zig, rt_strict_ops.zig  # Slim #strict runtime helpers (buffered print, IEEE-754 wide casts, safe binops)
    ├── rt_dyn*.zig                       # Slim Dynamic runtime helpers (_sundapy_list, _sundapy_iter, dunders, ops)
    ├── dynamic.zig                       # Central 48-byte Dynamic tagged union (pointer-backed List/Dict, WideInt i128..u1024)
    ├── dynamic_dispatch.zig              # Dynamic function dispatching & method invocation
    ├── dynamic_dispatch_dict.zig         # Dynamic dictionary-object method dispatch helpers
    ├── dynamic_item.zig                  # Dynamic item retrieval & slicing (__getitem__)
    ├── dynamic_items.zig                 # Dynamic item assignment (__setitem__)
    ├── dynamic_ops.zig                   # Dynamic arithmetic operations (+, -, *, /, %, **)
    ├── dynamic_ops_bitwise.zig           # Dynamic bitwise operations (&, |, ^, ~, <<, >>)
    ├── dynamic_ops_cmp.zig               # Dynamic comparisons (==, !=, <, >, <=, >=, in, is)
    ├── dynamic_ops_div.zig               # Dynamic division & floor-division operations
    ├── dynamic_ops_logic.zig             # Dynamic boolean/logical operations
    ├── dynamic_ops_matmul.zig            # Dynamic & matrix multiplication (@, @=) operations
    ├── dynamic_str.zig                   # Dynamic string conversion & formatting
    ├── str_methods.zig                   # Core string methods helper
    ├── gpu_*.zig                         # GPU buffer, kernel & compression core types
    ├── python_abi.zig                    # CPython C-ABI dynamic bridge coordinator
    ├── sentinel.zig                      # Sentinel values (None, Ellipsis)
    ├── dynamic/                          # Dynamic Built-in & PEP Object Implementations
    │   ├── builtins.zig                  # Python built-ins aggregator
    │   ├── builtins_conv.zig             # Conversion built-ins (int, float, str, bool, list, dict)
    │   ├── builtins_extra.zig            # Utility built-ins (any, all, sum, enumerate, zip, id)
    │   ├── builtins_iter.zig             # Iterators (iter, next, range, reversed, sorted)
    │   ├── builtins_math.zig             # Math functions (abs, round, pow, min, max, divmod)
    │   ├── buffer.zig                    # PEP 688 zero-copy MemoryView, __buffer__/__release_buffer__
    │   ├── exception_group.zig           # PEP 654 ExceptionGroup, split & except* group matcher
    │   ├── file_io.zig                   # Buffered Linux fd FileHandle (lazy buffers freed on close)
    │   ├── list_methods.zig              # List methods (append, pop, extend, sort, reverse)
    │   ├── pep_objects.zig               # IterState, Template/Interpolation (PEP 750), TypeAliasType (PEP 695), Sentinel (PEP 661)
    │   ├── print.zig                     # Buffered 64 KB stdout / 8 KB stderr printing (Linux + macOS/Windows + TTY flush)
    │   ├── str_bytes_dispatch.zig        # Zero-alloc TLS-ring str.encode()/bytes.decode() & string/bytes method dispatch
    │   ├── str_methods.zig               # String methods (upper, lower, strip, split, replace)
    │   ├── sync.zig                      # Cache-line-aligned Linux futex Mutex, RLock, Event & Cond (cross-platform fallback)
    │   └── zig_obj.zig                   # User class ZigObj vtable, zero-alloc BoundMethod ring & @property hook
    ├── primitive/, numeric/, sequence/, mapping/, set/  # Native core container & numeric implementations
    ├── python_abi/                       # CPython C-ABI Interop Internals
    │   ├── bootstrap.zig                 # Python sys.path / SUNDAPY_ISOLATED / SUNDAPY_PYLIB bootstrap
    │   ├── buffer.zig                    # PEP 3118 zero-copy Py_buffer & BufferView wrapper
    │   ├── cache.zig                     # Attribute key, GIL helper & coroutine evaluation cache
    │   ├── config.zig                    # PEP 587 PyConfig/PyPreConfig & PEP 684 Subinterpreter engine
    │   ├── conv.zig                      # PyObject <-> Dynamic marshaling routines
    │   ├── discovery.zig                 # Cross-version libpython 3.10-3.16 / 3.13t-3.16t probing
    │   ├── scope.zig                     # Zero-leak PyScope handle arena (`with py_scope():`)
    │   └── symbols.zig                   # Dynamic symbol loader (dlopen libpython3.*.so)
    └── sundapy_std/                      # Native Built-in Standard Libraries (266 files)
        ├── annotationlib.zig             # PEP 649 Format & get_annotations / call_annotate_function
        ├── collections_abc.zig           # collections.abc (incl. PEP 688 Buffer ABC)
        ├── sentinels.zig                 # PEP 661 unique pointer-identity Sentinel objects
        ├── string_templatelib.zig        # PEP 750 Template & Interpolation runtime module
        ├── concurrent_interpreters.zig, interpreters.zig  # PEP 734 isolated OS-thread interpreters & channels
        ├── profiling.zig, timeit.zig     # PEP 799 perf_event_open + RDTSC/CNTVCT_EL0 PMC profiling
        ├── io_uring.zig, asyncio*.zig, selectors.zig      # Cleanroom Linux io_uring + epoll event loop
        ├── compression.zig, compression_zstd.zig, zstd_encoder.zig, deflate_codec.zig  # Cleanroom LZ77+Huffman DEFLATE & RFC 8878 Zstd (PEP 784)
        ├── sys.zig, sysconfig.zig        # Dynamic version_info, PEP 686 UTF-8 mode, _is_gil_enabled()
        ├── time.zig, _thread.zig, threading.zig, signal.zig, socket*.zig, requests.zig, math*.zig, ffi.zig
        ├── screenGUI.zig, screen_scale.zig, screen_wayland*.zig, screen_x11*.zig  # Pure-Zig Wayland (wl_shm/dmabuf/HiDPI) + X11 MIT-SHM/Present + shared scaler/blitter
        ├── GUIEngine.zig, gui_*.zig      # 2D SDF batch + SIMD dirty-rect, TrueType/MSDF atlas, Flexbox/Grid, XKB/IME input
        └── gpu.zig, gpu_*.zig            # Multi-GPU CUDA DeviceContext[16], Vulkan 1.2 Compute, collectives, tiering, @gpu.kernel CC & FPC codec
```

---

## 7. CLI Command Reference & Build Tooling

```bash
# 1. Project Scaffolding
sundapy init
# Scaffolds main.py, AGENTS.md, SUNDAPY_GUIDE.md, pyrightconfig.json, and .vscode/ typings.

# 2. Run Script (Standard Balanced Mode)
sundapy main.py
# Uses `-O small` optimization, Wyhash caching, sub-2ms startup.

# 3. Force Recompilation
sundapy -y main.py
# Bypasses the .cache/bin/ content hash check and forces a full re-transpile and build.

# 4. Maximum Performance Execution (Safe vs Explicit Unsafe-Fast)
sundapy --fast main.py
# Compiles with `-O fast` (LLVM -O3) and SIMD; in `#strict`, keeps `@setRuntimeSafety(true)` by default (`--safe`).
sundapy --unsafe main.py
# Bypasses the pre-transpile memory/flow verifier layer (`memory_verifier` + `ownership_checker`).
sundapy --unsafe-fast main.py
# Explicitly disables `@setRuntimeSafety(false)` in `#strict` for unchecked maximum throughput.

# 4b. Transpile-Only Mode (Clean Editable Zig Project Template)
sundapy --transpile main.py
# Or: sundapy transpile main.py [-o <dir>]
# Exports `build.zig`, `build.zig.zon`, and `src/` (only reachable modules & `datatype/` runtime deps) inside `.zig-transpile/` without building or running.

# 4c. Version Inspection & SemVer Release Stamping
sundapy --version       # or: sundapy -v   (e.g. `sundapy 0.1.0 (release) [zig 0.17.1 | x86_64-linux]`)
sundafetch --version    # or: sundafetch -v
# Standard SemVer stamped via `build.zig.zon` (or `zig build -Dversion=<ver>` / `./install.sh -V <ver>`):
# e.g. `0.1.0` / `0.0.3` (without `-` = stable release), `1.9.4-alpha`, `2.2.7-beta`.

# 5. Cross-Compilation, CPU Tuning & Zero-Libc Static Builds
sundapy --build --target aarch64-linux-musl --no-libc --no-panic main.py
sundapy --build --target arm-linux-musleabihf --no-libc --cpu cortex_a72 main.py
# Supported targets include x86_64-linux-musl, aarch64-linux-{gnu,musl}, arm-linux-{gnueabihf,musleabihf}, macOS & Windows cross-builds.
# `--no-libc --no-panic` emits ~3.1 KB (x86_64) / ~4.7 KB (aarch64-musl) statically linked zero-libc ELF binaries for pure `#strict` programs.

# 6. Debug Mode
sundapy --debug main.py
# Compiles with `-O safe`, retains full debug symbols and runtime safety guards.

# 7. Build Standalone Native Binary
sundapy --build main.py
# Emits standalone executable './main' in current directory (ELF on Linux, Mach-O on macOS).

# 8. Build with Custom Binary Name
sundapy --outname my_app main.py
# Compiles and generates standalone binary './my_app'.

# 9. Dependency Management & Binary Packaging via sundafetch
sundapy fetch <package_name>
# Or standalone (with optional Python 3.10..3.16 / 3.13t..3.16t target & PEP 508 marker filtering):
sundafetch <package_name>
sundafetch --python-version 3.15 <package_name>
sundafetch -r requirements.txt
# Fetch and build directly into a standalone binary:
sundafetch --build <package_or_repo> -o <bin_name>
# Or via compiler driver:
sundapy fetch --build <package_or_repo> -o <bin_name>

# 9. Runtime Python ABI & PEP 587 Isolation Overrides
SUNDAPY_PYTHON_VERSION=3.15t ./my_app   # Emulates Python 3.15t (free-threaded) in sys/sysconfig & libpython probe
SUNDAPY_ISOLATED=1 ./my_app             # Enables isolated PEP 587 PyConfig/PyPreConfig startup
```

---

## 8. AI Agent Integration & Developer Playbook

When an AI agent is building, optimizing, debugging, or integrating projects using SundaPy, it must follow these structured protocols:

### 8.1 Step 1: Project Initialization
Always start by initializing the project workspace:
```bash
sundapy init
```
This guarantees the existence of `.vscode/typings/`, `pyrightconfig.json`, `SUNDAPY_GUIDE.md`, and `AGENTS.md`.

### 8.2 Step 2: Choosing the Right Execution Mode

| Task / Problem Domain | Recommended Mode | Directive | Rationale |
| :--- | :--- | :--- | :--- |
| Mathematical calculation, matrix algebra, simulations | **#strict Mode** | `#strict` on Line 1 | Direct CPU registers, hardware ALU, zero dynamic boxing |
| 3D / 2D Game loops, physics engines, shaders | **#strict Mode** | `#strict` on Line 1 | Nanosecond latencies, zero GC pauses, deterministic memory |
| Benchmarks & algorithmic competition | **#strict Mode** | `#strict` on Line 1 | Equivalent to C/Zig execution speeds |
| General automation, JSON parsing, file utilities | **Dynamic Mode** | Omit `#strict` | Duck typing, flexible structures, rapid prototyping |
| Heavy external PyPI ecosystem workflows | **Dynamic Mode** | Omit `#strict` | Automatic C-ABI bridging to NumPy, bs4, etc. |

### 8.3 Step 3: Writing Idiomatic `#strict` Code
In `#strict` mode, adhere to these non-negotiable rules:
1. `#strict` must be the absolute first line of the `.py` file.
2. Every variable initialization must specify an explicit hardware type annotation:
   ```python
   # Correct:
   counter: i64 = 0
   rate: f64 = 0.05
   is_active: bool = True

   # Incorrect (will trigger error.MissingTypeAnnotation):
   counter = 0
   ```
3. Every function signature must annotate all parameter types and the return type:
   ```python
   def process_data(samples: i64, scale: f64) -> f64:
       return samples * scale
   ```
4. Choose appropriate hardware types:
   - Use `i64` as standard integer and `f64` as standard float.
   - Use `u8` for raw bytes and RGBA color channels (`0..255`).
   - Use `i32` for screen coordinates and dimensions.
   - Use `f32` for GPU field arrays and 3D vector coordinates.
   - Use `void` for procedures that return nothing.

### 8.4 Step 4: Installing and Importing External Dependencies
To integrate external PyPI libraries:
1. Run `sundapy fetch <pkg>` (or `sundafetch -r requirements.txt`).
2. Packages will install into `.cache/pyLibrary/`.
3. In your Python script, simply `import <pkg>` or `from <pkg> import ...`.
4. SundaPy's compiler will scan for `.so`/`.pyd` binaries, automatically enable the C-ABI compatibility layer, and execute seamlessly.

### 8.5 Step 5: Compiling and Distributing Executables
When preparing a project for deployment:
```bash
# Maximum performance standalone build:
sundapy --build --fast --outname release_app main.py
```
This produces a single, stripped native machine binary with zero dependencies on Python or Zig runtimes.

### 8.6 Step 6: Modifying SundaPy Compiler Source Code (Developer Rules)

If an AI agent is tasked with extending or debugging the SundaPy compiler itself, it must strictly observe the following ironclad engineering rules:

1. **The Rule of Line Count (Strictly $\le$ 400 lines per file)**:
   Every single `.zig` file in `src/` must remain strictly $\le$ 400 lines of code. If a file approaches or exceeds 400 lines, it must be modularized into sub-files or helper modules.
2. **The Rule of Embedded Datatypes**:
   Any file inside `src/datatype/` that is used at runtime is embedded into the compiler binary via `src/embedded_datatype.zig` (and `sundapy_std/` files via `src/embedded_stdlib.zig`, which `sundafetch` provisions). If you add, modify, or rename any file in `src/datatype/`, add it to those registries (the "[2/4]" step of `./install.sh` regenerates both from the directory tree), then:
   ```bash
   zig build
   rm -rf .cache
   ```
   Keep the installed `~/.local/bin/sundapy` and `sundafetch` in sync with the tree (`./install.sh -s -y`): when `sundapy` cannot find a sibling `sundafetch` it falls back to the one on `PATH`, and a stale one provisions stdlib sources written for an older Zig.
3. **The Rule of Cache Invalidation**:
   SundaPy aggressively caches compiled binaries in `.cache/bin/` keyed by Wyhash hashes. If you patch the compiler source code (`src/transpiler/`, `src/parser/`, etc.), running `sundapy test.py` will execute the old binary unless you clear `.cache`:
   ```bash
   rm -rf .cache/src .cache/bin .cache/hashes.txt
   ```
4. **Module Global Visibility**:
   In Zig, module-level variables are private by default. When transpiling Python module globals, ensure they are declared as `pub var` so that `@hasDecl` and reflection can find them across imported modules.
5. **Zero External Build Dependencies**:
   Never introduce external C library bindings (e.g. `libcurl`, `Xlib`, `SDL`, `GTK`, `OpenSSL`). Always use pure Zig standard library, POSIX sockets, or Linux kernel syscalls.
6. **Continuous Verification**:
   Before declaring any task complete, always run the automated test suite:
   ```bash
   ./run_tests.sh
   ```
   Ensure all 184+ test scenarios pass cleanly with 0 errors.
7. **Zig Toolchain Baseline (0.17.x)**:
   The compiler and every line of Zig it *generates* target Zig 0.17.1. When emitting Zig from the transpiler or writing runtime code, use the 0.17 forms:
   - `@typeInfo` is struct-of-arrays: `.@"struct".field_names` / `.field_types`, `.@"fn".param_types`, `.pointer.attrs.@"const"` (not `.fields[i].name`, `.params`, `.is_const`).
   - Optimize modes are `.debug/.safe/.fast/.small` (`std.lang.Optimize`, CLI `-O small|fast|safe`); `std.builtin` is a deprecated alias of `std.lang`.
   - `@cImport` is removed (C headers go through `zig translate-c`, see `src/core/cimport.zig`); array repetition `**` is removed (use `@splat`); `void{}` and `errdefer |err|` captures are removed.
   - A root `panic` must be a namespace (`std.debug.FullPanic(...)`); `b.args` is gone in `build.zig` (use `run.addPassthruArgs()`).
   - `@intFromEnum`/`@enumFromInt` still compile but are deprecated in favour of `@backingInt`/`@fromBackingInt`.
   - `@hasDecl` now returns `true` **only for `pub` declarations, even inside the same file** (0.16 also saw private decls of the current file). Generated code relies on `@hasDecl(@This(), "_sundapy_is_abi_X")`, `@hasDecl(Class, "__init__")`, etc., so every module global, class method and import helper the transpiler emits must stay `pub`, otherwise the check silently becomes `false`.
   - `@bitCast` no longer accepts extern/packed struct or union operands (use `@ptrCast` or an `extern union`), and its array/vector semantics are now endian-agnostic.
   - Zig keywords that are legal Python names (`error`, `align`, `packed`, `opaque`, `export`, …) must go through `escapeKeyword` (`@"error"`); identifiers built by gluing a prefix/suffix onto a name (`_sundapy_is_abi_<n>`, `<n>_dyn`) must use the bare name (`driver_helper.bareIdent`).
   - Inside generated expression blocks never emit a bare `try` for a call that may raise: use `driver_helper.emitPropagateOpen/Close`, which emits `catch |e| break :try_blk_N e` inside an active `try:` block (so `except` actually catches it) and swallows the error inside `defer`.

### 8.7 Concrete Code Recipes for AI Agents

#### Recipe 1: Pure Hardware Performance Loop (#strict)
```python
#strict
import time

def compute_mandelbrot(max_iter: i64, cr: f64, ci: f64) -> i64:
    zr: f64 = 0.0
    zi: f64 = 0.0
    iter: i64 = 0
    while iter < max_iter:
        zr2: f64 = zr * zr
        zi2: f64 = zi * zi
        if (zr2 + zi2) > 4.0:
            return iter
        zi = 2.0 * zr * zi + ci
        zr = zr2 - zi2 + cr
        iter += 1
    return max_iter

def main() -> void:
    t0: i64 = time.time_ns()
    res: i64 = compute_mandelbrot(10000000, -0.75, 0.1)
    t1: i64 = time.time_ns()
    elapsed_ms: f64 = (t1 - t0) / 1000000.0
    print("Mandelbrot result:", res, "in", elapsed_ms, "ms")

main()
```

#### Recipe 2: True Multi-Core Concurrency (Zero GIL)
```python
import threading
import time

def cpu_heavy_worker(worker_id, iterations):
    print(f"Worker {worker_id} started on native OS thread")
    total = 0
    for i in range(iterations):
        total += (i ^ (i << 2)) & 0xFFFFFFFF
    print(f"Worker {worker_id} completed: total={total}")

threads = []
t0 = time.time()
for id in range(8):
    t = threading.Thread(target=cpu_heavy_worker, args=(id, 20_000_000))
    threads.append(t)
    t.start()

for t in threads:
    t.join()

print(f"All 8 native threads finished in {time.time() - t0:.3f}s with 100% multi-core saturation!")
```

#### Recipe 3: Seamless PyPI Ecosystem Integration (Host C-ABI)
```python
# Step 1: Install with sundafetch: sundafetch numpy
# Step 2: Write standard Python code:
import numpy as np

arr = np.array([1.0, 2.0, 3.0, 4.0, 5.0])
mean_val = np.mean(arr)
std_val = np.std(arr)
print(f"NumPy Array: {arr}, Mean: {mean_val}, Std: {std_val}")
```

#### Recipe 4: Zero-Dependency GUI Desktop Application
```python
import screenGUI
import GUIEngine
import time

win = screenGUI.init(800, 600, "SundaPy Zero-Dependency Native GUI")
canvas = GUIEngine.create_canvas(800, 600)

running = True
x = 100
while running:
    events = win.poll_events()
    for ev in events:
        if ev.type == "close" or (ev.type == "key" and ev.key == "Escape"):
            running = False
    
    canvas.clear(0xFF1E1E2E)  # Dark background
    canvas.draw_rect(x, 250, 100, 100, 0xFF89B4FA)  # Blue rectangle
    canvas.draw_text("SundaPy Native 100% Pure Zig Wire Protocol X11", 50, 50, 0xFFCDD6F4)
    
    win.blit(canvas)
    x = (x + 2) % 700
    time.sleep(0.016)

win.destroy()
```

### 8.8 Troubleshooting & Diagnostic Matrix for AI Agents

| Issue / Symptom | Root Cause | Solution for AI Agent |
| :--- | :--- | :--- |
| `error.MissingTypeAnnotation` | Variable or function in `#strict` mode lacks a hardware type annotation. | Add explicit type: `x: i64 = 0` or `def fn(a: f64) -> void:`. |
| Code change has no effect when running `sundapy file.py` | Compiler cached the previously generated binary in `.cache/bin/`. | Use `sundapy -y file.py` or run `rm -rf .cache/src .cache/bin .cache/hashes.txt`. |
| Missing external module (e.g. `ModuleNotFoundError: No module named 'numpy'`) | Package is not installed in local `.cache/pyLibrary/`. | Run `sundafetch <pkg>` or `sundapy fetch <pkg>`. |
| Binary wheel cannot load host `libpython3.*.so` | Target machine does not have a matching CPython shared library in library search path. | Verify host Python (`python3 -c "import sys; print(sys.version)"`), set `SUNDAPY_PYTHON_VERSION` (`3.10`–`3.16` / `3.13t`–`3.16t`) or `SUNDAPY_PYTHON_LIB`, or set `SUNDAPY_ISOLATED=1` for isolated PEP 587 mode. |
| `src/` file exceeds 400 lines during compiler development | Architectural rule: strictly $\le$ 400 lines per Zig file. | Split file into helper sub-modules (e.g., `feature.zig` -> `feature_core.zig`, `feature_ops.zig`). |
| Modifications to `src/datatype/*.zig` not reflected in compiler build | Runtime datatypes are statically embedded via `embedded_datatype.zig`. | Run `./install.sh` (its "[2/4]" step regenerates `embedded_datatype.zig` / `embedded_stdlib.zig`) or update the registries by hand, then `zig build`, and clear `.cache/`. |
| Soft keywords `match` or `case` misparsed as statements when used as variables or calls | Disambiguation requires trailing colon (`:`) on the match header. | `match` and `case` are contextual soft keywords (PEP 634); `re.match()` and `obj.case` are valid identifiers. |
| F-string colon split error (e.g. `f'{x[:9]}'`) | Nested slices in interpolations must have balanced brackets. | Bracket counting is native in `expr_fstring.zig`; ensures inner `:` is treated as slice, not format spec. |
| Walrus operator `:=` in comprehension or function not visible | Scope hoisting collects targets into outer scope. | Walrus targets are hoisted automatically via `collectVars` in `stmt_def.zig`. |
| Slice assignment (`seq[:] = ...`) | L-value slice mutation on sequence. | Handled via `setDynamicSlice` for native lists or `PySlice_New`/`PyObject_SetItem` for C-ABI objects. |

---

*AGENTS.md updated and verified for SundaPy & sundafetch.*
