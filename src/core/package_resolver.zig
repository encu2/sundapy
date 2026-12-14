const std = @import("std");

var env_map: ?*const std.process.Environ.Map = null;

pub fn setEnvironMap(em: *const std.process.Environ.Map) void {
    env_map = em;
}

fn getEnv(name: []const u8) ?[]const u8 {
    return if (env_map) |em| em.get(name) else null;
}

pub const PackageInfo = struct {
    mod_name: ?[]const u8,
    is_pkg: bool,
};

pub fn detectModuleAndPackage(allocator: std.mem.Allocator, io: std.Io, file_path: []const u8) !PackageInfo {
    const is_pkg = std.mem.endsWith(u8, file_path, "__init__.py");
    const dir_opt = std.fs.path.dirname(file_path);
    if (dir_opt == null or dir_opt.?.len == 0) return .{ .mod_name = null, .is_pkg = is_pkg };

    var segments = std.ArrayList([]const u8).empty;
    defer {
        for (segments.items) |s| allocator.free(s);
        segments.deinit(allocator);
    }

    // Walk all ancestor directories, retaining up to the highest `__init__.py` ancestor
    // so PEP 420 namespace subdirectories inside a package (e.g. `rel_pkg/sub/deep/leaf.py`) resolve.
    var pkg_len: usize = 0;
    var cur_dir = dir_opt.?;
    while (cur_dir.len > 0 and !std.mem.eql(u8, cur_dir, ".") and !std.mem.eql(u8, cur_dir, "/")) {
        const seg = std.fs.path.basename(cur_dir);
        if (seg.len == 0 or std.mem.eql(u8, seg, ".") or std.mem.eql(u8, seg, "..")) break;
        try segments.append(allocator, try allocator.dupe(u8, seg));

        const init_path = try std.fmt.allocPrint(allocator, "{s}/__init__.py", .{cur_dir});
        defer allocator.free(init_path);
        if (accessAny(io, init_path)) pkg_len = segments.items.len;

        const next_dir = std.fs.path.dirname(cur_dir);
        if (next_dir) |nd| {
            if (std.mem.eql(u8, nd, cur_dir)) break;
            cur_dir = nd;
        } else break;
    }

    if (pkg_len == 0) return .{ .mod_name = null, .is_pkg = is_pkg };

    var full_name = std.ArrayList(u8).empty;
    defer full_name.deinit(allocator);
    var i = pkg_len;
    while (i > 0) {
        i -= 1;
        if (full_name.items.len > 0) try full_name.append(allocator, '.');
        try full_name.appendSlice(allocator, segments.items[i]);
    }

    if (!is_pkg) {
        const base = std.fs.path.basename(file_path);
        const stem = if (std.mem.lastIndexOfScalar(u8, base, '.')) |dot| base[0..dot] else base;
        try full_name.append(allocator, '.');
        try full_name.appendSlice(allocator, stem);
    }

    return .{ .mod_name = try full_name.toOwnedSlice(allocator), .is_pkg = is_pkg };
}

fn accessAny(io: std.Io, path: []const u8) bool {
    if (std.fs.path.isAbsolute(path)) {
        std.Io.Dir.accessAbsolute(io, path, .{}) catch return false;
        return true;
    }
    std.Io.Dir.cwd().access(io, path, .{}) catch return false;
    return true;
}

pub fn findExtModuleInDir(allocator: std.mem.Allocator, io: std.Io, dir_path: []const u8, basename: []const u8) !?[]const u8 {
    if (basename.len == 0) return null;
    var dir = if (std.fs.path.isAbsolute(dir_path))
        std.Io.Dir.openDirAbsolute(io, dir_path, .{ .iterate = true }) catch return null
    else
        std.Io.Dir.cwd().openDir(io, dir_path, .{ .iterate = true }) catch return null;
    defer dir.close(io);

    var iter = dir.iterate();
    while (true) {
        const entry_opt = iter.next(io) catch break;
        if (entry_opt == null) break;
        const entry = entry_opt.?;
        if (entry.kind != .file and entry.kind != .sym_link) continue;
        if (!std.mem.startsWith(u8, entry.name, basename)) continue;
        if (entry.name.len <= basename.len or entry.name[basename.len] != '.') continue;
        if (std.mem.endsWith(u8, entry.name, ".so") or std.mem.endsWith(u8, entry.name, ".pyd") or std.mem.endsWith(u8, entry.name, ".dylib")) {
            return try std.fmt.allocPrint(allocator, "{s}/{s}", .{ dir_path, entry.name });
        }
    }
    return null;
}

pub fn moduleExistsInDir(allocator: std.mem.Allocator, io: std.Io, base_dir: []const u8, mod_slash: []const u8) bool {
    const py_file = std.fmt.allocPrint(allocator, "{s}/{s}.py", .{ base_dir, mod_slash }) catch return false;
    defer allocator.free(py_file);
    if (accessAny(io, py_file)) return true;

    const init_file = std.fmt.allocPrint(allocator, "{s}/{s}/__init__.py", .{ base_dir, mod_slash }) catch return false;
    defer allocator.free(init_file);
    if (accessAny(io, init_file)) return true;

    const parent = if (std.fs.path.dirname(mod_slash)) |d|
        std.fmt.allocPrint(allocator, "{s}/{s}", .{ base_dir, d }) catch return false
    else
        allocator.dupe(u8, base_dir) catch return false;
    defer allocator.free(parent);
    const leaf = std.fs.path.basename(mod_slash);
    if (findExtModuleInDir(allocator, io, parent, leaf) catch null) |found| {
        allocator.free(found);
        return true;
    }
    return false;
}

fn readTextSmall(allocator: std.mem.Allocator, io: std.Io, path: []const u8) ?[]const u8 {
    if (std.fs.path.isAbsolute(path)) {
        const dir_path = std.fs.path.dirname(path) orelse return null;
        const base = std.fs.path.basename(path);
        var d = std.Io.Dir.openDirAbsolute(io, dir_path, .{}) catch return null;
        defer d.close(io);
        return d.readFileAlloc(io, base, allocator, @enumFromInt(32 * 1024)) catch null;
    }
    return std.Io.Dir.cwd().readFileAlloc(io, path, allocator, @enumFromInt(32 * 1024)) catch null;
}

fn readEnvHintValue(allocator: std.mem.Allocator, io: std.Io, key: []const u8) ?[]const u8 {
    const pylib = getEnv("SUNDAPY_PYLIB") orelse ".cache/pyLibrary";
    const stamp_path = std.fmt.allocPrint(allocator, "{s}/.sundapy_env", .{pylib}) catch return null;
    defer allocator.free(stamp_path);
    const data = readTextSmall(allocator, io, stamp_path) orelse return null;
    defer allocator.free(data);

    var it = std.mem.splitScalar(u8, data, '\n');
    while (it.next()) |line| {
        const tr = std.mem.trim(u8, line, " \r\t");
        if (std.mem.startsWith(u8, tr, key) and tr.len > key.len and tr[key.len] == '=') {
            const v = tr[key.len + 1 ..];
            if (v.len > 0) return allocator.dupe(u8, v) catch null;
        }
    }
    return null;
}

fn detectVenvVersion(allocator: std.mem.Allocator, io: std.Io) ?[]const u8 {
    const venv = getEnv("VIRTUAL_ENV") orelse return null;
    const cfg_path = std.fmt.allocPrint(allocator, "{s}/pyvenv.cfg", .{venv}) catch return null;
    defer allocator.free(cfg_path);
    const data = readTextSmall(allocator, io, cfg_path) orelse return null;
    defer allocator.free(data);

    var ver_raw: []const u8 = "";
    var it = std.mem.splitScalar(u8, data, '\n');
    while (it.next()) |line| {
        const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        const k = std.mem.trim(u8, line[0..eq], " \r\t");
        const v = std.mem.trim(u8, line[eq + 1 ..], " \r\t");
        if (std.mem.eql(u8, k, "version_info") or (ver_raw.len == 0 and std.mem.eql(u8, k, "version"))) ver_raw = v;
    }
    var dot_it = std.mem.splitScalar(u8, ver_raw, '.');
    const maj = dot_it.next() orelse return null;
    const min = dot_it.next() orelse return null;
    return std.fmt.allocPrint(allocator, "python{s}.{s}", .{ maj, min }) catch null;
}

pub fn parsePythonVersionOverride(raw_in: []const u8) ?[]const u8 {
    const trimmed = std.mem.trim(u8, raw_in, " \t\r\n");
    const valid = [_][]const u8{
        "3.10", "3.11", "3.12", "3.13", "3.13t", "3.14", "3.14t", "3.15", "3.15t", "3.16", "3.16t",
    };
    for (valid) |v| {
        if (std.mem.eql(u8, trimmed, v)) return v;
    }
    return null;
}

pub fn isPythonStdlib(mod: []const u8) bool {
    const root = if (std.mem.indexOfScalar(u8, mod, '.')) |dot| mod[0..dot] else mod;
    const stdlib_modules = [_][]const u8{
        "_collections_abc", "_colorize", "_thread", "abc", "annotationlib", "argparse", "array", "ast", "asyncio", "atexit",
        "base64", "bdb", "binascii", "bisect", "builtins", "bz2", "calendar", "cmath", "cmd", "codecs",
        "collections", "collections.abc", "colorsys", "compression", "compression.zstd", "concurrent", "concurrent.interpreters",
        "configparser", "contextlib", "contextvars", "copy", "copyreg", "csv", "ctypes", "curses", "dataclasses",
        "datetime", "dbm", "decimal", "difflib", "dis", "doctest", "email", "encodings", "ensurepip", "enum",
        "errno", "faulthandler", "fcntl", "filecmp", "fileinput", "fnmatch", "fractions", "ftplib", "functools",
        "gc", "getopt", "getpass", "gettext", "glob", "graphlib", "grp", "gzip", "hashlib", "heapq", "hmac",
        "html", "http", "imaplib", "importlib", "inspect", "interpreters", "io", "io_uring", "ipaddress", "itertools", "json", "keyword",
        "linecache", "locale", "logging", "lzma", "mailbox", "marshal", "math", "mimetypes", "mmap", "msvcrt",
        "multiprocessing", "netrc", "numbers", "operator", "optparse", "os", "pathlib", "pdb", "pickle",
        "pkgutil", "platform", "plistlib", "poplib", "posix", "pprint", "profile", "profiling", "pstats", "pty", "pwd",
        "pydoc", "queue", "quopri", "random", "re", "readline", "reprlib", "resource", "rlcompleter", "runpy",
        "sched", "secrets", "select", "selectors", "sentinels", "shelve", "shlex", "shutil", "signal", "site", "smtplib",
        "socket", "socketserver", "sqlite3", "ssl", "stat", "statistics", "string", "string.templatelib",
        "stringprep", "struct", "subprocess", "symtable", "sys", "sysconfig", "syslog", "tarfile", "tempfile",
        "termios", "textwrap", "threading", "time", "timeit", "tkinter", "token", "tokenize", "tomllib",
        "traceback", "tracemalloc", "tty", "turtle", "types", "typing", "typing_extensions", "unicodedata",
        "unittest", "urllib", "uuid", "venv", "warnings", "wave", "weakref", "webbrowser", "winreg",
        "winsound", "wsgiref", "xml", "xmlrpc", "zipapp", "zipfile", "zipimport", "zlib", "zoneinfo",
    };
    for (stdlib_modules) |m| {
        if (std.mem.eql(u8, root, m) or std.mem.eql(u8, mod, m)) return true;
    }
    return false;
}

pub fn modUsesConcurrentRuntime(mod: []const u8) bool {
    const root = if (std.mem.indexOfScalar(u8, mod, '.')) |dot| mod[0..dot] else mod;
    const mods = [_][]const u8{
        "threading", "_thread", "multiprocessing", "concurrent", "interpreters", "asyncio", "ffi", "gpu",
    };
    for (mods) |m| {
        if (std.mem.eql(u8, root, m)) return true;
    }
    return std.mem.startsWith(u8, root, "gpu_");
}

pub fn detectSystemPythonVersion(allocator: std.mem.Allocator, io: std.Io, base_dir: []const u8) !?[]const u8 {
    if (getEnv("SUNDAPY_PYTHON_VERSION")) |env_ver| {
        if (parsePythonVersionOverride(env_ver)) |canon| {
            return @as(?[]const u8, try std.fmt.allocPrint(allocator, "python{s}", .{canon}));
        }
    }
    if (readEnvHintValue(allocator, io, "py_ver")) |ver| {
        defer allocator.free(ver);
        if (readEnvHintValue(allocator, io, "free_threaded")) |ft| {
            defer allocator.free(ft);
            if (std.mem.eql(u8, ft, "1")) {
                return @as(?[]const u8, try std.fmt.allocPrint(allocator, "python{s}t", .{ver}));
            }
        }
        return @as(?[]const u8, try std.fmt.allocPrint(allocator, "python{s}", .{ver}));
    }
    if (detectVenvVersion(allocator, io)) |vv| return @as(?[]const u8, vv);

    const candidates = [_][]const u8{
        "python3.16", "python3.16t", "python3.15", "python3.15t",
        "python3.14", "python3.14t", "python3.13", "python3.13t",
        "python3.12", "python3.11",  "python3.10",
    };
    const scan_bases = [_][]const u8{ base_dir, "/usr/lib", "/usr/local/lib", "/usr/lib64" };
    for (scan_bases) |sb| {
        for (candidates) |cand| {
            const probe = try std.fmt.allocPrint(allocator, "{s}/{s}/os.py", .{ sb, cand });
            defer allocator.free(probe);
            if (accessAny(io, probe)) return @as(?[]const u8, try allocator.dupe(u8, cand));
        }
    }
    return @as(?[]const u8, try allocator.dupe(u8, "python3.14"));
}

fn appendIfExistingDir(allocator: std.mem.Allocator, io: std.Io, dirs: *std.ArrayList([]const u8), path: []const u8) void {
    if (path.len == 0 or !accessAny(io, path)) return;
    for (dirs.items) |existing| {
        if (std.mem.eql(u8, existing, path)) return;
    }
    const dup = allocator.dupe(u8, path) catch return;
    dirs.append(allocator, dup) catch allocator.free(dup);
}

fn appendSiteVariants(allocator: std.mem.Allocator, io: std.Io, dirs: *std.ArrayList([]const u8), prefix: []const u8, py_ver: []const u8) void {
    const suffixes = [_][]const u8{ "site-packages", "dist-packages", "lib-dynload", "" };
    const lib_names = [_][]const u8{ "lib", "lib64" };
    for (lib_names) |ln| {
        for (suffixes) |suf| {
            const p = if (suf.len > 0)
                std.fmt.allocPrint(allocator, "{s}/{s}/{s}/{s}", .{ prefix, ln, py_ver, suf }) catch continue
            else
                std.fmt.allocPrint(allocator, "{s}/{s}/{s}", .{ prefix, ln, py_ver }) catch continue;
            defer allocator.free(p);
            appendIfExistingDir(allocator, io, dirs, p);
        }
    }
}

pub fn moduleExistsInHostEnv(allocator: std.mem.Allocator, io: std.Io, mod_slash: []const u8) !bool {
    const sys_ver = (try detectSystemPythonVersion(allocator, io, "/usr/lib")) orelse try allocator.dupe(u8, "python3.14");
    defer allocator.free(sys_ver);
    var host_dirs = try collectHostPythonDirs(allocator, io, sys_ver);
    defer {
        for (host_dirs.items) |d| allocator.free(d);
        host_dirs.deinit(allocator);
    }
    for (host_dirs.items) |hdir| {
        if (moduleExistsInDir(allocator, io, hdir, mod_slash)) return true;
    }
    return false;
}

pub fn collectHostPythonDirs(allocator: std.mem.Allocator, io: std.Io, py_ver: []const u8) !std.ArrayList([]const u8) {
    var dirs: std.ArrayList([]const u8) = .empty;
    if (getEnv("SUNDAPY_ISOLATED")) |iso| {
        if (std.mem.eql(u8, iso, "1")) return dirs;
    }
    if (getEnv("PYTHONPATH")) |pp| {
        var it = std.mem.splitScalar(u8, pp, ':');
        while (it.next()) |seg| appendIfExistingDir(allocator, io, &dirs, seg);
    }
    if (getEnv("VIRTUAL_ENV")) |venv| appendSiteVariants(allocator, io, &dirs, venv, py_ver);
    if (getEnv("CONDA_PREFIX")) |conda| appendSiteVariants(allocator, io, &dirs, conda, py_ver);

    if (getEnv("VIRTUAL_ENV") == null) {
        if (getEnv("HOME")) |home| {
            const local_sp = try std.fmt.allocPrint(allocator, "{s}/.local/lib/{s}/site-packages", .{ home, py_ver });
            defer allocator.free(local_sp);
            appendIfExistingDir(allocator, io, &dirs, local_sp);
        }
    }
    const sys_prefixes = [_][]const u8{ "/usr", "/usr/local", "/opt/homebrew" };
    for (sys_prefixes) |pref| appendSiteVariants(allocator, io, &dirs, pref, py_ver);
    const deb = "/usr/lib/python3/dist-packages";
    appendIfExistingDir(allocator, io, &dirs, deb);
    return dirs;
}

test "detectModuleAndPackage PEP420 subdirs" {
    const alloc = std.testing.allocator;
    const io = std.testing.io;
    const standalone = try detectModuleAndPackage(alloc, io, "tests_sundapy/test_math.py");
    try std.testing.expect(standalone.mod_name == null);

    if (accessAny(io, "tests_sundapy/scenarios/rel_pkg/__init__.py")) {
        const p_child = try detectModuleAndPackage(alloc, io, "tests_sundapy/scenarios/rel_pkg/sub/child.py");
        defer if (p_child.mod_name) |m| alloc.free(m);
        try std.testing.expectEqualStrings("rel_pkg.sub.child", p_child.mod_name.?);
        try std.testing.expect(!p_child.is_pkg);

        const p_leaf = try detectModuleAndPackage(alloc, io, "tests_sundapy/scenarios/rel_pkg/sub/deep/leaf.py");
        defer if (p_leaf.mod_name) |m| alloc.free(m);
        try std.testing.expectEqualStrings("rel_pkg.sub.deep.leaf", p_leaf.mod_name.?);

        const p_init = try detectModuleAndPackage(alloc, io, "tests_sundapy/scenarios/rel_pkg/__init__.py");
        defer if (p_init.mod_name) |m| alloc.free(m);
        try std.testing.expectEqualStrings("rel_pkg", p_init.mod_name.?);
        try std.testing.expect(p_init.is_pkg);
    }

    try std.testing.expectEqualStrings("3.14", parsePythonVersionOverride("3.14").?);
    try std.testing.expectEqualStrings("3.16t", parsePythonVersionOverride("3.16t").?);
    try std.testing.expect(parsePythonVersionOverride("3.12t") == null);
    try std.testing.expect(parsePythonVersionOverride("3.17") == null);
    try std.testing.expect(isPythonStdlib("annotationlib"));
    try std.testing.expect(isPythonStdlib("string.templatelib"));
    try std.testing.expect(isPythonStdlib("compression.zstd"));
    try std.testing.expect(isPythonStdlib("concurrent.interpreters"));
    try std.testing.expect(!isPythonStdlib("totally_custom_pkg"));
    try std.testing.expect(modUsesConcurrentRuntime("concurrent.interpreters"));
}
