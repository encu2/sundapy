const std = @import("std");
const builtin = @import("builtin");

pub const VersionSpec = struct {
    ver: []const u8,
    free_threaded: bool,
};

const LinuxDl = struct {
    extern "c" fn dlopen(path: [*c]const u8, mode: c_int) ?*anyopaque;
};

extern "c" fn getenv(name: [*:0]const u8) ?[*:0]const u8;

const SUPPORTED_VERSIONS = [_][]const u8{
    "3.16", "3.15", "3.14", "3.13", "3.12", "3.11", "3.10",
};

fn supportsFreeThreaded(ver: []const u8) bool {
    return std.mem.eql(u8, ver, "3.16") or
        std.mem.eql(u8, ver, "3.15") or
        std.mem.eql(u8, ver, "3.14") or
        std.mem.eql(u8, ver, "3.13");
}

pub fn parseVersionSpec(raw_in: []const u8) ?VersionSpec {
    const trimmed = std.mem.trim(u8, raw_in, " \r\t\n");
    if (trimmed.len == 0) return null;

    var ft = false;
    var core = trimmed;
    if (core[core.len - 1] == 't') {
        ft = true;
        core = core[0 .. core.len - 1];
    }

    var it = std.mem.splitScalar(u8, core, '.');
    const maj = it.next() orelse return null;
    const min = it.next() orelse return null;
    if (!std.mem.eql(u8, maj, "3")) return null;

    var buf: [8]u8 = undefined;
    const mm = std.fmt.bufPrint(&buf, "{s}.{s}", .{ maj, min }) catch return null;
    for (SUPPORTED_VERSIONS) |canon| {
        if (std.mem.eql(u8, mm, canon)) {
            if (ft and !supportsFreeThreaded(canon)) return null;
            return .{ .ver = canon, .free_threaded = ft };
        }
    }
    return null;
}

pub fn stripDot(buf: *[16]u8, ver: []const u8) ?[]const u8 {
    var idx: usize = 0;
    for (ver) |ch| {
        if (ch == '.') continue;
        if (idx >= buf.len) return null;
        buf[idx] = ch;
        idx += 1;
    }
    return buf[0..idx];
}

pub fn formatWindowsDllName(buf: []u8, ver: []const u8, free_threaded: bool) ?[]const u8 {
    var nodot_buf: [16]u8 = undefined;
    const nodot = stripDot(&nodot_buf, ver) orelse return null;
    const t_suf = if (free_threaded) "t" else "";
    return std.fmt.bufPrint(buf, "python{s}{s}.dll", .{ nodot, t_suf }) catch null;
}

fn tryOpenLib(name: []const u8) ?std.DynLib {
    if (name.len == 0) return null;
    if (builtin.target.os.tag == .linux) {
        const RTLD_NOW = 2;
        const RTLD_GLOBAL = 256;
        var name_c: [512]u8 = undefined;
        if (name.len >= name_c.len) return null;
        @memcpy(name_c[0..name.len], name);
        name_c[name.len] = 0;
        if (LinuxDl.dlopen(&name_c, RTLD_NOW | RTLD_GLOBAL)) |handle| {
            return std.DynLib{ .inner = .{ .handle = handle } };
        }
        return null;
    }
    return std.DynLib.open(name) catch null;
}

fn tryOpenInDir(dir: []const u8, ver: []const u8, free_threaded: bool) ?std.DynLib {
    if (dir.len == 0) return null;
    const t_suf = if (free_threaded) "t" else "";
    var buf: [512]u8 = undefined;

    if (builtin.target.os.tag == .windows) {
        var dll_buf: [32]u8 = undefined;
        const dll_name = formatWindowsDllName(&dll_buf, ver, free_threaded) orelse return null;
        const cand = std.fmt.bufPrint(&buf, "{s}/{s}", .{ dir, dll_name }) catch return null;
        return tryOpenLib(cand);
    }
    if (builtin.target.os.tag == .macos) {
        const cand = std.fmt.bufPrint(&buf, "{s}/libpython{s}{s}.dylib", .{ dir, ver, t_suf }) catch return null;
        return tryOpenLib(cand);
    }

    const cand1 = std.fmt.bufPrint(&buf, "{s}/libpython{s}{s}.so", .{ dir, ver, t_suf }) catch return null;
    if (tryOpenLib(cand1)) |l| return l;
    const cand2 = std.fmt.bufPrint(&buf, "{s}/libpython{s}{s}.so.1.0", .{ dir, ver, t_suf }) catch return null;
    return tryOpenLib(cand2);
}

fn tryOpenByVersion(ver: []const u8, free_threaded: bool) ?std.DynLib {
    const t_suf = if (free_threaded) "t" else "";
    var buf: [128]u8 = undefined;

    if (builtin.target.os.tag == .windows) {
        const dll_name = formatWindowsDllName(&buf, ver, free_threaded) orelse return null;
        return tryOpenLib(dll_name);
    }
    if (builtin.target.os.tag == .macos) {
        const dylib_name = std.fmt.bufPrint(&buf, "libpython{s}{s}.dylib", .{ ver, t_suf }) catch return null;
        return tryOpenLib(dylib_name);
    }

    const so_name = std.fmt.bufPrint(&buf, "libpython{s}{s}.so", .{ ver, t_suf }) catch return null;
    if (tryOpenLib(so_name)) |l| return l;
    const so_v = std.fmt.bufPrint(&buf, "libpython{s}{s}.so.1.0", .{ ver, t_suf }) catch return null;
    return tryOpenLib(so_v);
}

fn readSmallFile(path: []const u8, out: *[1024]u8) ?[]const u8 {
    var path_c: [512]u8 = undefined;
    if (path.len == 0 or path.len >= path_c.len) return null;
    @memcpy(path_c[0..path.len], path);
    path_c[path.len] = 0;

    const fp = std.c.fopen(@ptrCast(&path_c), "rb") orelse return null;
    defer _ = std.c.fclose(fp);
    const n = std.c.fread(out, 1, out.len, fp);
    if (n == 0) return null;
    return out[0..n];
}

const StampInfo = struct {
    ver: []const u8 = "",
    lib_dir: []const u8 = "",
    free_threaded: bool = false,
};

fn readEnvStamp(raw_buf: *[1024]u8) ?StampInfo {
    const pylib = if (getenv("SUNDAPY_PYLIB")) |p| std.mem.span(p) else ".cache/pyLibrary";
    var path_buf: [512]u8 = undefined;
    const stamp_path = std.fmt.bufPrint(&path_buf, "{s}/.sundapy_env", .{pylib}) catch return null;
    const content = readSmallFile(stamp_path, raw_buf) orelse return null;

    var info = StampInfo{};
    var lines = std.mem.splitScalar(u8, content, '\n');
    while (lines.next()) |line| {
        const trimmed = std.mem.trim(u8, line, " \r\t");
        if (std.mem.startsWith(u8, trimmed, "py_ver=")) {
            info.ver = trimmed["py_ver=".len..];
        } else if (std.mem.startsWith(u8, trimmed, "lib_dir=")) {
            info.lib_dir = trimmed["lib_dir=".len..];
        } else if (std.mem.startsWith(u8, trimmed, "free_threaded=")) {
            info.free_threaded = std.mem.eql(u8, trimmed["free_threaded=".len..], "1");
        }
    }
    return info;
}

fn tryOpenPrefixDir(prefix: []const u8, ver: []const u8, ft: bool) ?std.DynLib {
    if (prefix.len == 0) return null;
    var dir_buf: [512]u8 = undefined;
    if (builtin.target.os.tag == .windows) {
        if (tryOpenInDir(prefix, ver, ft)) |l| return l;
        if (std.fmt.bufPrint(&dir_buf, "{s}/DLLs", .{prefix})) |d| {
            if (tryOpenInDir(d, ver, ft)) |l| return l;
        } else |_| {}
    } else {
        if (std.fmt.bufPrint(&dir_buf, "{s}/lib", .{prefix})) |ld| {
            if (tryOpenInDir(ld, ver, ft)) |l| return l;
        } else |_| {}
        if (std.fmt.bufPrint(&dir_buf, "{s}/lib64", .{prefix})) |ld64| {
            if (tryOpenInDir(ld64, ver, ft)) |l| return l;
        } else |_| {}
    }
    return null;
}

fn tryOpenInVenvWithVersion(ver: []const u8, ft: bool) ?std.DynLib {
    const venv = getenv("VIRTUAL_ENV") orelse return null;
    var cfg_buf: [512]u8 = undefined;
    const cfg_path = std.fmt.bufPrint(&cfg_buf, "{s}/pyvenv.cfg", .{std.mem.span(venv)}) catch return null;
    var raw: [1024]u8 = undefined;
    const content = readSmallFile(cfg_path, &raw) orelse return null;

    var home: []const u8 = "";
    var base_prefix: []const u8 = "";
    var lines = std.mem.splitScalar(u8, content, '\n');
    while (lines.next()) |line| {
        const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        const k = std.mem.trim(u8, line[0..eq], " \r\t");
        const v = std.mem.trim(u8, line[eq + 1 ..], " \r\t");
        if (std.mem.eql(u8, k, "home")) {
            home = v;
        } else if (std.mem.eql(u8, k, "base-prefix")) {
            base_prefix = v;
        }
    }
    if (tryOpenPrefixDir(base_prefix, ver, ft)) |l| return l;
    if (home.len > 0) {
        const parent = std.fs.path.dirname(home) orelse home;
        if (builtin.target.os.tag == .windows) {
            if (tryOpenInDir(home, ver, ft)) |l| return l;
        }
        if (tryOpenPrefixDir(parent, ver, ft)) |l| return l;
    }
    return null;
}

fn tryOpenFromEnvStamp() ?std.DynLib {
    var raw: [1024]u8 = undefined;
    const info = readEnvStamp(&raw) orelse return null;
    if (info.ver.len == 0) return null;
    if (info.lib_dir.len > 0) {
        if (tryOpenInDir(info.lib_dir, info.ver, info.free_threaded)) |l| return l;
    }
    return tryOpenByVersion(info.ver, info.free_threaded);
}

fn tryOpenFromVenv() ?std.DynLib {
    const venv = getenv("VIRTUAL_ENV") orelse return null;
    var cfg_buf: [512]u8 = undefined;
    const cfg_path = std.fmt.bufPrint(&cfg_buf, "{s}/pyvenv.cfg", .{std.mem.span(venv)}) catch return null;
    var raw: [1024]u8 = undefined;
    const content = readSmallFile(cfg_path, &raw) orelse return null;

    var ver_raw: []const u8 = "";
    var lines = std.mem.splitScalar(u8, content, '\n');
    while (lines.next()) |line| {
        const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        const k = std.mem.trim(u8, line[0..eq], " \r\t");
        const v = std.mem.trim(u8, line[eq + 1 ..], " \r\t");
        if (std.mem.eql(u8, k, "version_info") or (ver_raw.len == 0 and std.mem.eql(u8, k, "version"))) ver_raw = v;
    }
    var dot_it = std.mem.splitScalar(u8, ver_raw, '.');
    const maj = dot_it.next() orelse return null;
    const min = dot_it.next() orelse return null;
    var mm_buf: [16]u8 = undefined;
    const mm = std.fmt.bufPrint(&mm_buf, "{s}.{s}", .{ maj, min }) catch return null;

    if (tryOpenInVenvWithVersion(mm, false)) |l| return l;
    if (tryOpenInVenvWithVersion(mm, true)) |l| return l;
    if (tryOpenByVersion(mm, false)) |l| return l;
    return tryOpenByVersion(mm, true);
}

fn tryOpenVersionEverywhere(ver: []const u8, ft: bool) ?std.DynLib {
    var raw: [1024]u8 = undefined;
    if (readEnvStamp(&raw)) |info| {
        if (info.lib_dir.len > 0) {
            if (tryOpenInDir(info.lib_dir, ver, ft)) |l| return l;
        }
    }
    if (tryOpenInVenvWithVersion(ver, ft)) |l| return l;
    if (getenv("CONDA_PREFIX")) |conda| {
        if (tryOpenPrefixDir(std.mem.span(conda), ver, ft)) |l| return l;
    }
    return tryOpenByVersion(ver, ft);
}

pub fn openPythonDynLib() ?std.DynLib {
    if (getenv("SUNDAPY_PYTHON_LIB")) |explicit| {
        if (tryOpenLib(std.mem.span(explicit))) |l| return l;
    }
    if (getenv("SUNDAPY_PYTHON_VERSION")) |env_ver| {
        if (parseVersionSpec(std.mem.span(env_ver))) |spec| {
            if (tryOpenVersionEverywhere(spec.ver, spec.free_threaded)) |l| return l;
        }
    }
    if (tryOpenFromEnvStamp()) |l| return l;
    if (tryOpenFromVenv()) |l| return l;
    if (getenv("CONDA_PREFIX")) |conda| {
        const conda_str = std.mem.span(conda);
        for (SUPPORTED_VERSIONS) |v| {
            if (tryOpenPrefixDir(conda_str, v, false)) |l| return l;
            if (supportsFreeThreaded(v)) {
                if (tryOpenPrefixDir(conda_str, v, true)) |l| return l;
            }
        }
    }
    for (SUPPORTED_VERSIONS) |v| {
        if (tryOpenByVersion(v, false)) |l| return l;
        if (supportsFreeThreaded(v)) {
            if (tryOpenByVersion(v, true)) |l| return l;
        }
    }
    const generic = switch (builtin.target.os.tag) {
        .windows => "python3.dll",
        .macos => "libpython3.dylib",
        else => "libpython3.so",
    };
    return tryOpenLib(generic);
}

test "discovery version spec and windows dll naming" {
    const s1 = parseVersionSpec("3.14").?;
    try std.testing.expectEqualStrings("3.14", s1.ver);
    try std.testing.expect(!s1.free_threaded);

    const s2 = parseVersionSpec("3.16t").?;
    try std.testing.expectEqualStrings("3.16", s2.ver);
    try std.testing.expect(s2.free_threaded);

    const s3 = parseVersionSpec("3.13.2t").?;
    try std.testing.expectEqualStrings("3.13", s3.ver);
    try std.testing.expect(s3.free_threaded);

    try std.testing.expect(parseVersionSpec("3.12t") == null);
    try std.testing.expect(parseVersionSpec("3.9") == null);
    try std.testing.expect(parseVersionSpec("3.17") == null);

    var buf: [32]u8 = undefined;
    try std.testing.expectEqualStrings("python310.dll", formatWindowsDllName(&buf, "3.10", false).?);
    try std.testing.expectEqualStrings("python316.dll", formatWindowsDllName(&buf, "3.16", false).?);
    try std.testing.expectEqualStrings("python313t.dll", formatWindowsDllName(&buf, "3.13", true).?);
    try std.testing.expectEqualStrings("python316t.dll", formatWindowsDllName(&buf, "3.16", true).?);
}
