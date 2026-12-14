const std = @import("std");
const builtin = @import("builtin");
const types = @import("types.zig");
const markers = @import("markers.zig");
const pkg_scan = @import("pkg_scan.zig");
const TargetEnv = types.TargetEnv;

pub const canonicalMatch = pkg_scan.canonicalMatch;
pub const canonicalPkgName = pkg_scan.canonicalPkgName;
pub const appendUnique = pkg_scan.appendUnique;
pub const parseRequirementLine = pkg_scan.parseRequirementLine;
pub const parseRequirementsFile = pkg_scan.parseRequirementsFile;
pub const isLocalDirectory = pkg_scan.isLocalDirectory;
pub const isInstallableLocalProject = pkg_scan.isInstallableLocalProject;
pub const isPythonScript = pkg_scan.isPythonScript;
pub const isLocalProjectPath = pkg_scan.isLocalProjectPath;
pub const isPackageInstalled = pkg_scan.isPackageInstalled;

pub fn printHelp() void {
    std.debug.print(
        \\sundafetch - High-performance zero-dependency PyPI package fetcher & installer
        \\
        \\Usage:
        \\  sundafetch <package> [<package2> ...]
        \\  sundafetch --build <package>
        \\  sundafetch --build <path/to/project> [-o <outname>]
        \\  sundafetch -r <requirements.txt>
        \\  sundafetch <requirements.txt>
        \\
        \\Options:
        \\  -b, --build                 Build an executable binary from the package/project entrypoint
        \\  -o, --outname <name>        Specify custom output binary name (implies --build)
        \\  -p, --python-version <ver>  Target Python version (3.10..3.16 or 3.13t..3.16t)
        \\  -r, --requirement <file>    Install from the given requirements file
        \\  -e, --editable <path>       Install local project from directory path
        \\  -v, --version               Show sundafetch version and release channel and exit
        \\  -h, --help                  Show this help message and exit
        \\
        \\All packages are installed strictly into .cache/pyLibrary/ (isolated from global).
        \\
    , .{});
}

pub const evaluateMarker = markers.evaluateMarker;

pub fn isMarkerSupportedForEnv(marker: []const u8, os: []const u8, py_ver_num: u32) bool {
    return markers.evaluateMarker(marker, .{
        .py_tag = "cp314",
        .abi_tag = "cp314",
        .py_ver_num = py_ver_num,
        .is_free_threaded = false,
        .arch = detectHostArch(),
        .os = os,
    });
}

pub fn isMarkerSupported(marker: []const u8, os: []const u8) bool {
    return isMarkerSupportedForEnv(marker, os, 314);
}

fn detectHostArch() []const u8 {
    return switch (builtin.target.cpu.arch) {
        .aarch64 => "aarch64",
        .riscv64 => "riscv64",
        .arm => "armv7l",
        .powerpc64le => "ppc64le",
        .s390x => "s390x",
        .x86 => "i686",
        else => "x86_64",
    };
}

pub const ParsedPythonVersion = struct {
    ver_num: u32,
    maj: u32,
    min: u32,
    free_threaded: bool,
    ver_str: []const u8,
    py_tag: []const u8,
    abi_tag: []const u8,
};

pub fn parsePythonVersionFlag(raw_in: []const u8) ?ParsedPythonVersion {
    const trimmed = std.mem.trim(u8, raw_in, " \t\r\n");
    const vers = [_][]const u8{ "3.10", "3.11", "3.12", "3.13", "3.14", "3.15", "3.16" };
    const py_tags = [_][]const u8{ "cp310", "cp311", "cp312", "cp313", "cp314", "cp315", "cp316" };
    const ft_tags = [_][]const u8{ "cp310", "cp311", "cp312", "cp313t", "cp314t", "cp315t", "cp316t" };
    for (vers, 0..) |v, idx| {
        const min: u32 = @intCast(10 + idx);
        if (std.mem.eql(u8, trimmed, v)) {
            return .{ .ver_num = 300 + min, .maj = 3, .min = min, .free_threaded = false, .ver_str = v, .py_tag = py_tags[idx], .abi_tag = py_tags[idx] };
        }
        if (min >= 13 and trimmed.len == v.len + 1 and trimmed[trimmed.len - 1] == 't' and std.mem.startsWith(u8, trimmed, v)) {
            return .{ .ver_num = 300 + min, .maj = 3, .min = min, .free_threaded = true, .ver_str = v, .py_tag = py_tags[idx], .abi_tag = ft_tags[idx] };
        }
    }
    return null;
}

fn fillHostUname(allocator: std.mem.Allocator, env: *TargetEnv) void {
    if (builtin.target.os.tag == .linux) {
        var uts: std.os.linux.utsname = undefined;
        const rc = std.os.linux.uname(&uts);
        if (std.os.linux.errno(rc) == .SUCCESS) {
            const rel = std.mem.sliceTo(&uts.release, 0);
            const ver = std.mem.sliceTo(&uts.version, 0);
            if (rel.len > 0) env.plat_release = allocator.dupe(u8, rel) catch "";
            if (ver.len > 0) env.plat_version = allocator.dupe(u8, ver) catch "";
        }
    }
}

fn probePythonBinary(
    allocator: std.mem.Allocator,
    io: std.Io,
    py_cmd: []const u8,
    environ_map: ?*const std.process.Environ.Map,
    env: *TargetEnv,
) bool {
    const py_res = std.process.run(allocator, io, .{
        .argv = &[_][]const u8{
            py_cmd,
            "-c",
            "import sys,sysconfig,platform; print('|'.join([f'{sys.version_info.major}{sys.version_info.minor}', sys.abiflags or '-', sys.executable or '-', sysconfig.get_config_var('LIBDIR') or '-', platform.python_version(), sys.implementation.name, platform.python_implementation()]))",
        },
        .environ_map = environ_map,
    }) catch return false;
    defer allocator.free(py_res.stdout);
    defer allocator.free(py_res.stderr);
    if (py_res.term != .exited or py_res.term.exited != 0) return false;

    const line = std.mem.trim(u8, py_res.stdout, " \t\r\n");
    var parts = std.mem.splitScalar(u8, line, '|');
    const ver_str = parts.next() orelse return false;
    const v = std.fmt.parseInt(u32, ver_str, 10) catch return false;
    env.py_ver_num = v;
    env.py_tag = std.fmt.allocPrint(allocator, "cp{d}", .{v}) catch "cp314";
    const flags = parts.next() orelse "-";
    const is_t = !std.mem.eql(u8, flags, "-") and std.mem.indexOfScalar(u8, flags, 't') != null;
    env.is_free_threaded = is_t;
    env.abi_tag = if (is_t)
        (std.fmt.allocPrint(allocator, "cp{d}t", .{v}) catch "cp314t")
    else
        env.py_tag;
    if (parts.next()) |exe| {
        if (!std.mem.eql(u8, exe, "-")) env.py_exec = allocator.dupe(u8, exe) catch py_cmd;
    }
    if (parts.next()) |ld| {
        if (!std.mem.eql(u8, ld, "-")) env.lib_dir = allocator.dupe(u8, ld) catch "";
    }
    if (parts.next()) |full_v| {
        if (full_v.len > 0) env.py_full_ver = allocator.dupe(u8, full_v) catch "";
    }
    if (parts.next()) |impl_n| {
        if (impl_n.len > 0) env.impl_name = allocator.dupe(u8, impl_n) catch "cpython";
    }
    if (parts.next()) |py_impl| {
        if (py_impl.len > 0) env.plat_py_impl = allocator.dupe(u8, py_impl) catch "CPython";
    }
    return true;
}

pub fn detectTargetEnvWithOptions(
    allocator: std.mem.Allocator,
    io: std.Io,
    cli_py_ver: ?[]const u8,
    environ_map: ?*const std.process.Environ.Map,
) !TargetEnv {
    var env = TargetEnv{
        .py_tag = "cp314",
        .abi_tag = "cp314",
        .py_ver_num = 314,
        .is_free_threaded = false,
        .arch = detectHostArch(),
        .os = if (builtin.target.os.tag == .macos) "macosx" else if (builtin.target.os.tag == .windows) "win32" else "linux",
        .is_musl = builtin.target.abi.isMusl(),
        .environ_map = environ_map,
    };
    fillHostUname(allocator, &env);

    var override_spec: ?ParsedPythonVersion = null;
    if (cli_py_ver) |cli_v| {
        override_spec = parsePythonVersionFlag(cli_v) orelse return error.InvalidPythonVersion;
    } else if (environ_map) |emap| {
        if (emap.get("SUNDAPY_PYTHON_VERSION")) |env_v| {
            override_spec = parsePythonVersionFlag(env_v);
            if (override_spec == null) {
                std.debug.print("[sundafetch] Warning: ignoring unsupported SUNDAPY_PYTHON_VERSION='{s}' (expected 3.10..3.16 or 3.13t..3.16t)\n", .{env_v});
            }
        }
    }

    if (override_spec) |spec| {
        var cmd_buf: [24]u8 = undefined;
        const cand_cmd = std.fmt.bufPrint(&cmd_buf, "python{s}{s}", .{ spec.ver_str, if (spec.free_threaded) "t" else "" }) catch "python3";
        if (probePythonBinary(allocator, io, cand_cmd, environ_map, &env) and
            env.py_ver_num == spec.ver_num and env.is_free_threaded == spec.free_threaded)
        {
            return env;
        }
        env.py_ver_num = spec.ver_num;
        env.py_tag = spec.py_tag;
        env.abi_tag = spec.abi_tag;
        env.is_free_threaded = spec.free_threaded;
        env.py_full_ver = std.fmt.allocPrint(allocator, "{d}.{d}.0", .{ spec.maj, spec.min }) catch "";
        env.py_exec = allocator.dupe(u8, cand_cmd) catch "python3";
        env.lib_dir = "";
        return env;
    }

    _ = probePythonBinary(allocator, io, "python3", environ_map, &env);
    return env;
}

pub fn detectTargetEnv(allocator: std.mem.Allocator, io: std.Io) TargetEnv {
    return detectTargetEnvWithOptions(allocator, io, null, null) catch TargetEnv{
        .py_tag = "cp314",
        .abi_tag = "cp314",
        .py_ver_num = 314,
        .is_free_threaded = false,
        .arch = detectHostArch(),
        .os = if (builtin.target.os.tag == .macos) "macosx" else "linux",
        .is_musl = builtin.target.abi.isMusl(),
    };
}

pub fn writeEnvStamp(allocator: std.mem.Allocator, io: std.Io, env: TargetEnv) void {
    const maj = env.py_ver_num / 100;
    const min = env.py_ver_num % 100;
    const content = std.fmt.allocPrint(
        allocator,
        "py_ver={d}.{d}\npy_abi={s}\nfree_threaded={s}\npy_exec={s}\nlib_dir={s}\nos={s}\narch={s}\n",
        .{
            maj, min,
            env.abi_tag,
            if (env.is_free_threaded) "1" else "0",
            env.py_exec,
            env.lib_dir,
            env.os,
            env.arch,
        },
    ) catch return;
    defer allocator.free(content);
    std.Io.Dir.cwd().writeFile(io, .{ .sub_path = ".cache/pyLibrary/.sundapy_env", .data = content }) catch {};
}

test "isMarkerSupportedForEnv and parsePythonVersionFlag" {
    try std.testing.expect(isMarkerSupportedForEnv("sys_platform != 'win32'", "linux", 314));
    try std.testing.expect(!isMarkerSupportedForEnv("sys_platform != 'win32'", "win32", 314));
    try std.testing.expect(!isMarkerSupportedForEnv("python_version < '3.11'", "linux", 314));
    try std.testing.expect(isMarkerSupportedForEnv("python_version < '3.11'", "linux", 310));
    try std.testing.expect(isMarkerSupportedForEnv("platform_system == 'Linux' and python_version >= '3.13'", "linux", 314));
    try std.testing.expect(!isMarkerSupportedForEnv("extra == 'dev'", "linux", 314));
    try std.testing.expect(!isMarkerSupportedForEnv("platform_system == 'Windows' or extra == 'dev'", "linux", 314));
    try std.testing.expect(!isMarkerSupportedForEnv("nonexistent_var == '1'", "linux", 314));

    const v310 = parsePythonVersionFlag("3.10").?;
    try std.testing.expectEqual(@as(u32, 310), v310.ver_num);
    try std.testing.expectEqualStrings("cp310", v310.abi_tag);
    try std.testing.expect(!v310.free_threaded);

    const v316t = parsePythonVersionFlag("3.16t").?;
    try std.testing.expectEqual(@as(u32, 316), v316t.ver_num);
    try std.testing.expectEqualStrings("cp316", v316t.py_tag);
    try std.testing.expectEqualStrings("cp316t", v316t.abi_tag);
    try std.testing.expect(v316t.free_threaded);

    try std.testing.expect(parsePythonVersionFlag("3.12t") == null);
    try std.testing.expect(parsePythonVersionFlag("3.9") == null);
    try std.testing.expect(parsePythonVersionFlag("3.17") == null);
}
