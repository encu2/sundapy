const std = @import("std");

pub var global_missing_modules: std.ArrayList([]const u8) = .empty;
pub var global_failed_modules: std.StringHashMapUnmanaged(bool) = .empty;
pub var global_missing_initialized: bool = false;
pub var global_missing_mutex: std.Io.Mutex = .init;

pub fn addMissingModule(allocator: std.mem.Allocator, io: std.Io, mod: []const u8) !void {
    try global_missing_mutex.lock(io);
    defer global_missing_mutex.unlock(io);
    
    if (!global_missing_initialized) return;
    if (mod.len > 0 and mod[0] == '.') return;
    
    const root = if (std.mem.indexOfScalar(u8, mod, '.')) |dot| mod[0..dot] else mod;
    if (global_failed_modules.contains(root)) return;
    for (global_missing_modules.items) |item| {
        if (std.mem.eql(u8, item, root)) return;
    }
    const dup = try allocator.dupe(u8, root);
    try global_missing_modules.append(allocator, dup);
}

pub fn findSoFile(allocator: std.mem.Allocator, io: std.Io, base_dir: []const u8, mod_slash: []const u8) !?[]const u8 {
    const dir_path = if (std.fs.path.dirname(mod_slash)) |d|
        try std.fmt.allocPrint(allocator, "{s}/{s}", .{ base_dir, d })
    else
        try std.fmt.allocPrint(allocator, "{s}", .{base_dir});
    defer allocator.free(dir_path);

    const basename = if (std.fs.path.basename(mod_slash).len > 0)
        std.fs.path.basename(mod_slash)
    else
        mod_slash;

    const cwd_dir = std.Io.Dir.cwd();
    var dir = cwd_dir.openDir(io, dir_path, .{ .iterate = true }) catch return null;
    defer dir.close(io);

    var iter = dir.iterate();
    while (true) {
        const entry_opt = iter.next(io) catch break;
        if (entry_opt == null) break;
        const entry = entry_opt.?;
        if (entry.kind != .file and entry.kind != .sym_link) continue;
        if (std.mem.startsWith(u8, entry.name, basename) and
            entry.name.len > basename.len and entry.name[basename.len] == '.' and
            (std.mem.endsWith(u8, entry.name, ".so") or std.mem.endsWith(u8, entry.name, ".pyd")))
        {
            const result = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ dir_path, entry.name });
            return result;
        }
    }
    return null;
}

var so_scan_arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
var so_scan_cache: std.StringHashMapUnmanaged(bool) = .empty;
var so_scan_mutex: std.Io.Mutex = .init;

pub fn resetSoScanCache() void {
    so_scan_cache = .empty;
    _ = so_scan_arena.reset(.retain_capacity);
}

pub fn packageContainsSo(allocator: std.mem.Allocator, io: std.Io, base_dir: []const u8, mod_slash: []const u8) bool {
    const cache_key = std.fmt.allocPrint(allocator, "{s}:{s}", .{ base_dir, mod_slash }) catch null;
    defer if (cache_key) |ck| allocator.free(ck);

    if (cache_key) |ck| {
        so_scan_mutex.lock(io) catch {};
        const hit = so_scan_cache.get(ck);
        so_scan_mutex.unlock(io);
        if (hit) |h| return h;
    }

    const found = packageContainsSoUncached(allocator, io, base_dir, mod_slash);
    if (cache_key) |ck| {
        so_scan_mutex.lock(io) catch {};
        defer so_scan_mutex.unlock(io);
        if (!so_scan_cache.contains(ck)) {
            const cache_alloc = so_scan_arena.allocator();
            if (cache_alloc.dupe(u8, ck)) |pers_k| {
                so_scan_cache.put(cache_alloc, pers_k, found) catch {};
            } else |_| {}
        }
    }
    return found;
}

fn packageContainsSoUncached(allocator: std.mem.Allocator, io: std.Io, base_dir: []const u8, mod_slash: []const u8) bool {
    const cwd = std.Io.Dir.cwd();

    // 1. Direct file or PEP 3149 ABI-tagged extension (e.g. mod.cpython-314-x86_64-linux-gnu.so)
    if (findSoFile(allocator, io, base_dir, mod_slash) catch null) |matched| {
        allocator.free(matched);
        return true;
    }

    // 2. Package directory scan: base_dir/mod_slash
    const dir_path = std.fmt.allocPrint(allocator, "{s}/{s}", .{ base_dir, mod_slash }) catch return false;
    defer allocator.free(dir_path);

    var dir = cwd.openDir(io, dir_path, .{ .iterate = true }) catch return false;
    defer dir.close(io);

    return scanDirForSo(allocator, io, dir);
}

fn scanDirForSo(allocator: std.mem.Allocator, io: std.Io, root_dir: std.Io.Dir) bool {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const arena_alloc = arena.allocator();

    var stack: std.ArrayList([]const u8) = .empty;

    // 1. Scan root_dir directly
    {
        var iter = root_dir.iterate();
        while (true) {
            const entry_opt = iter.next(io) catch break;
            if (entry_opt == null) break;
            const entry = entry_opt.?;
            if (entry.kind == .file) {
                if (std.mem.endsWith(u8, entry.name, ".so") or std.mem.endsWith(u8, entry.name, ".pyd")) {
                    return true;
                }
            } else if (entry.kind == .directory) {
                if (!std.mem.eql(u8, entry.name, "__pycache__") and !std.mem.startsWith(u8, entry.name, ".")) {
                    const sub_path = arena_alloc.dupe(u8, entry.name) catch continue;
                    stack.append(arena_alloc, sub_path) catch continue;
                }
            }
        }
    }

    // 2. Process all subdirectories purely iteratively (zero recursion)
    while (stack.items.len > 0) {
        const rel_path = stack.pop().?;

        var dir = root_dir.openDir(io, rel_path, .{ .iterate = true }) catch continue;
        defer dir.close(io);

        var iter = dir.iterate();
        while (true) {
            const entry_opt = iter.next(io) catch break;
            if (entry_opt == null) break;
            const entry = entry_opt.?;

            if (entry.kind == .file) {
                if (std.mem.endsWith(u8, entry.name, ".so") or std.mem.endsWith(u8, entry.name, ".pyd")) {
                    return true;
                }
            } else if (entry.kind == .directory) {
                if (!std.mem.eql(u8, entry.name, "__pycache__") and !std.mem.startsWith(u8, entry.name, ".")) {
                    const sub_path = std.fmt.allocPrint(arena_alloc, "{s}/{s}", .{ rel_path, entry.name }) catch continue;
                    stack.append(arena_alloc, sub_path) catch continue;
                }
            }
        }
    }
    return false;
}


pub var global_uses_c_abi: bool = false;
pub var global_uses_threads: bool = false;
pub var is_no_panic: bool = false;
pub var is_safe: bool = true;
pub var is_unsafe: bool = false;
pub var is_unsafe_fast: bool = false;
pub var is_release_fast: bool = false;
pub var is_no_libc: bool = false;
pub var target_triple: ?[]const u8 = null;
pub var target_cpu: ?[]const u8 = null;
pub var global_uses_dynamic: bool = false;
pub var global_uses_strict_print: bool = false;
pub var global_link_libs: std.ArrayList([]const u8) = .empty;
pub var global_c_source_files: std.ArrayList([]const u8) = .empty;

pub const GpuKernelEntry = struct {
    name: []const u8,
    zig_src: []const u8,
};
pub var global_gpu_kernels: std.ArrayList(GpuKernelEntry) = .empty;

pub fn registerGpuKernel(allocator: std.mem.Allocator, name: []const u8, zig_src: []const u8) !void {
    const trimmed = std.mem.trim(u8, name, " \t\r\n");
    if (trimmed.len == 0) return;
    for (global_gpu_kernels.items) |existing| {
        if (std.mem.eql(u8, existing.name, trimmed)) return;
    }
    const name_dup = try allocator.dupe(u8, trimmed);
    errdefer allocator.free(name_dup);
    const src_dup = try allocator.dupe(u8, zig_src);
    errdefer allocator.free(src_dup);
    try global_gpu_kernels.append(allocator, .{ .name = name_dup, .zig_src = src_dup });
}

pub fn clearGpuKernels(allocator: std.mem.Allocator) void {
    for (global_gpu_kernels.items) |k| {
        allocator.free(k.name);
        allocator.free(k.zig_src);
    }
    global_gpu_kernels.clearRetainingCapacity();
}

pub fn addLinkLib(allocator: std.mem.Allocator, lib: []const u8) !void {
    const trimmed = std.mem.trim(u8, lib, " \t\r\n");
    if (trimmed.len == 0) return;
    for (global_link_libs.items) |existing| {
        if (std.mem.eql(u8, existing, trimmed)) return;
    }
    const dup = try allocator.dupe(u8, trimmed);
    try global_link_libs.append(allocator, dup);
}

pub fn addCSourceFile(allocator: std.mem.Allocator, c_file: []const u8) !void {
    const trimmed = std.mem.trim(u8, c_file, " \t\r\n");
    if (trimmed.len == 0) return;
    for (global_c_source_files.items) |existing| {
        if (std.mem.eql(u8, existing, trimmed)) return;
    }
    const dup = try allocator.dupe(u8, trimmed);
    try global_c_source_files.append(allocator, dup);
}

pub const SharedVisited = struct {
    map: std.StringHashMap(bool),
    mutex: std.Io.Mutex = .init,
    
    pub fn init(allocator: std.mem.Allocator) SharedVisited {
        return .{ .map = std.StringHashMap(bool).init(allocator) };
    }
    
    pub fn deinit(self: *SharedVisited) void {
        self.map.deinit();
    }
    
    pub fn containsAndPut(self: *SharedVisited, io: std.Io, path: []const u8) !bool {
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        if (self.map.contains(path)) return true;
        try self.map.put(path, true);
        return false;
    }
};

pub fn getSystemPythonVersion(allocator: std.mem.Allocator, io: std.Io, base_dir: []const u8) !?[]const u8 {
    return @import("package_resolver.zig").detectSystemPythonVersion(allocator, io, base_dir);
}

pub fn isNativeStdlib(raw_mod: []const u8) bool {
    const mod = if (std.mem.endsWith(u8, raw_mod, ".zig")) raw_mod[0 .. raw_mod.len - 4] else raw_mod;
    var canon_buf: [128]u8 = undefined;
    var check_mod = mod;
    if (mod.len < canon_buf.len) {
        @memcpy(canon_buf[0..mod.len], mod);
        for (canon_buf[0..mod.len]) |*c| {
            if (c.* == '.') c.* = '_';
        }
        check_mod = canon_buf[0..mod.len];
    }
    const native_stdlibs = [_][]const u8{
        "abc", "annotationlib", "argparse", "array", "ast", "asyncio", "asyncio_loop", "atexit",
        "base64", "bdb", "binascii", "bisect", "builtins", "bz2", "calendar",
        "cmath", "cmd", "codecs", "collections", "collections_abc", "colorsys", "compression", "compression_zstd",
        "concurrent", "concurrent_futures", "concurrent_interpreters", "contextlib", "contextvars", "copy",
        "copyreg", "cProfile", "csv", "csv_reader", "csv_writer", "dataclasses",
        "datetime", "decimal", "deflate_codec", "difflib", "doctest", "email", "encodings",
        "enum", "errno", "faulthandler", "fcntl", "ffi", "filecmp", "fileinput",
        "fnmatch", "fractions", "ftplib", "functools", "gc", "genericpath",
        "getopt", "getpass", "gettext", "glob", "graphlib", "grp", "gzip",
        "hashlib", "heapq", "hmac", "html", "http", "http_client", "http_cookiejar",
        "http_cookies", "http_server", "imaplib", "importlib", "inspect", "interpreters", "io", "io_uring",
        "ipaddress", "itertools", "json", "json_decoder", "json_encoder", "keyword",
        "linecache", "locale", "logging", "lzma", "mailbox", "marshal", "math",
        "math_integer", "mimetypes", "mmap", "multiprocessing", "netrc", "numbers",
        "operator", "os", "os_path", "pathlib", "pdb", "pickle", "pickletools",
        "pkgutil", "platform", "plistlib", "poplib", "posix", "posixpath", "pprint",
        "profile", "profiling", "pstats", "pty", "pwd", "queue", "quopri", "random", "re",
        "readline", "reprlib", "requests", "resource", "rlcompleter", "sched",
        "screenGUI", "GUIEngine", "gpu", "secrets", "select", "selectors", "sentinels",
        "shelve", "shlex", "shutil", "signal", "site", "smtplib", "socket", "socket_ops",
        "socketserver", "ssl", "stat", "statistics", "string", "string_templatelib", "stringprep",
        "struct", "struct_engine", "subprocess", "sys", "sysconfig", "syslog",
        "tarfile", "tempfile", "termios", "textwrap", "threading", "_thread",
        "time", "timeit", "token", "tokenize", "tomllib", "toml_parser",
        "traceback", "tty", "types", "typing", "unicodedata", "unittest",
        "urllib", "urllib_error", "urllib_parse", "urllib_request", "urllib_response",
        "uuid", "warnings", "wave", "weakref", "webbrowser", "wsgiref", "xml",
        "xmlrpc", "zlib", "zoneinfo", "zstd_encoder",
    };
    for (native_stdlibs) |m| {
        if (std.mem.eql(u8, check_mod, m)) return true;
    }
    if (std.mem.startsWith(u8, check_mod, "screen_") or
        std.mem.startsWith(u8, check_mod, "gui_") or
        std.mem.startsWith(u8, check_mod, "gpu_") or
        std.mem.startsWith(u8, check_mod, "struct_") or
        std.mem.startsWith(u8, check_mod, "json_") or
        std.mem.startsWith(u8, check_mod, "toml_") or
        std.mem.startsWith(u8, check_mod, "csv_") or
        std.mem.startsWith(u8, check_mod, "urllib_") or
        std.mem.startsWith(u8, check_mod, "http_") or
        std.mem.startsWith(u8, check_mod, "concurrent_"))
    {
        return true;
    }
    return false;
}

fn isStdlibAlreadyProvisioned(io: std.Io, dest_path: []const u8, raw_mod: []const u8) bool {
    _ = raw_mod;
    const cwd = std.Io.Dir.cwd();
    var buf: [64 * 1024]u8 = undefined;
    const f = cwd.openFile(io, dest_path, .{}) catch return false;
    defer f.close(io);
    const n = f.readPositionalAll(io, &buf, 0) catch return false;
    const content = buf[0..n];

    var pos: usize = 0;
    while (std.mem.indexOfPos(u8, content, pos, "@import(\"")) |idx| {
        const start = idx + "@import(\"".len;
        const end = std.mem.indexOfPos(u8, content, start, "\")") orelse break;
        const imp = content[start..end];
        pos = end + 2;
        if (std.mem.endsWith(u8, imp, ".zig") and std.mem.indexOfScalar(u8, imp, '/') == null) {
            if (isNativeStdlib(imp)) {
                var pbuf: [256]u8 = undefined;
                const dep = std.fmt.bufPrint(&pbuf, ".cache/src/{s}", .{imp}) catch continue;
                cwd.access(io, dep, .{}) catch return false;
            }
        }
    }
    return true;
}

pub fn ensureNativeStdlib(allocator: std.mem.Allocator, io: std.Io, raw_mod: []const u8, mod_slash: []const u8) !bool {
    _ = mod_slash;
    const mod = if (std.mem.endsWith(u8, raw_mod, ".zig")) raw_mod[0 .. raw_mod.len - 4] else raw_mod;
    if (!isNativeStdlib(mod)) return false;

    if (std.mem.indexOfScalar(u8, mod, '.')) |dot_idx| {
        const base_mod = mod[0..dot_idx];
        _ = try ensureNativeStdlib(allocator, io, base_mod, base_mod);
    }

    var canon_buf: [128]u8 = undefined;
    var canon_mod = mod;
    if (mod.len < canon_buf.len) {
        @memcpy(canon_buf[0..mod.len], mod);
        for (canon_buf[0..mod.len]) |*c| {
            if (c.* == '.') c.* = '_';
        }
        canon_mod = canon_buf[0..mod.len];
    }

    const dest_path = try std.fmt.allocPrint(allocator, ".cache/src/{s}.zig", .{canon_mod});
    defer allocator.free(dest_path);

    if (isStdlibAlreadyProvisioned(io, dest_path, canon_mod)) return true;

    try global_missing_mutex.lock(io);
    defer global_missing_mutex.unlock(io);

    if (isStdlibAlreadyProvisioned(io, dest_path, canon_mod)) return true;

    const sundafetch_bin = @import("../cli/builder.zig").getSundafetchPath(allocator, io);
    const res = try std.process.run(allocator, io, .{
        .argv = &[_][]const u8{ sundafetch_bin, canon_mod },
    });
    defer allocator.free(res.stdout);
    defer allocator.free(res.stderr);
    if (res.stdout.len > 0) std.debug.print("{s}", .{res.stdout});
    if (res.stderr.len > 0) std.debug.print("{s}", .{res.stderr});

    return isStdlibAlreadyProvisioned(io, dest_path, canon_mod);
}

fn transpileFileWorker(allocator_unused: std.mem.Allocator, io: std.Io, file_path: []const u8, visited: *SharedVisited, threads: *std.ArrayList(std.Thread), is_root: bool, mod_name: ?[]const u8) void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    _ = allocator_unused;
    const allocator = arena.allocator();

    transpileFile(allocator, io, file_path, visited, threads, is_root, mod_name, false) catch |err| {
        std.debug.print("Transpilation worker failed for {s}: {any}\n", .{ file_path, err });
    };
}
pub const transpileFile = @import("transpile_file.zig").transpileFile;
