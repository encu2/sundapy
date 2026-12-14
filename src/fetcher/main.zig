const std = @import("std");
const version = @import("version");
const types = @import("types.zig");
const env_mod = @import("env.zig");
const installer = @import("installer.zig");
const sdist_mod = @import("sdist.zig");
const build_exec = @import("build_exec.zig");
const stdlib = @import("stdlib.zig");

fn cleanupStaleTmpFiles(io: std.Io) void {
    const cwd = std.Io.Dir.cwd();
    var pylib = cwd.openDir(io, ".cache/pyLibrary", .{ .iterate = true }) catch return;
    defer pylib.close(io);
    var it = pylib.iterate();
    while (it.next(io) catch null) |entry| {
        if (entry.kind == .file and std.mem.startsWith(u8, entry.name, ".tmp_dl_") and std.mem.endsWith(u8, entry.name, ".whl")) {
            pylib.deleteFile(io, entry.name) catch {};
        }
    }
    if (pylib.openDir(io, ".tmp", .{ .iterate = true })) |tmp_d_val| {
        var tmp_d = tmp_d_val;
        defer tmp_d.close(io);
        var tit = tmp_d.iterate();
        while (tit.next(io) catch null) |e| {
            if (e.kind == .file) tmp_d.deleteFile(io, e.name) catch {};
        }
    } else |_| {}
}

pub fn main(ctx: std.process.Init) !void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    var threaded = std.Io.Threaded.init(allocator, .{ .environ = ctx.minimal.environ });
    defer threaded.deinit();
    const io = threaded.io();

    var args_iter = try std.process.Args.Iterator.initAllocator(ctx.minimal.args, allocator);
    defer args_iter.deinit();

    _ = args_iter.next();

    var raw_packages = std.ArrayList([]const u8).empty;
    defer raw_packages.deinit(allocator);

    var build_executable = false;
    var out_name: ?[]const u8 = null;
    var py_ver_override: ?[]const u8 = null;

    while (args_iter.next()) |arg| {
        if (std.mem.eql(u8, arg, "-h") or std.mem.eql(u8, arg, "--help")) {
            env_mod.printHelp();
            std.process.exit(0);
        } else if (std.mem.eql(u8, arg, "-v") or std.mem.eql(u8, arg, "--version")) {
            version.printVersion("sundafetch");
            std.process.exit(0);
        } else if (std.mem.eql(u8, arg, "-b") or std.mem.eql(u8, arg, "--build") or std.mem.eql(u8, arg, "build")) {
            build_executable = true;
        } else if (std.mem.eql(u8, arg, "-o") or std.mem.eql(u8, arg, "--outname")) {
            if (args_iter.next()) |name_arg| {
                out_name = name_arg;
                build_executable = true;
            } else {
                std.debug.print("Error: -o/--outname requires an argument\n", .{});
                std.process.exit(1);
            }
        } else if (std.mem.startsWith(u8, arg, "-o=")) {
            out_name = arg["-o=".len..];
            build_executable = true;
        } else if (std.mem.startsWith(u8, arg, "--outname=")) {
            out_name = arg["--outname=".len..];
            build_executable = true;
        } else if (std.mem.eql(u8, arg, "-p") or std.mem.eql(u8, arg, "--python-version")) {
            if (args_iter.next()) |pv| {
                py_ver_override = pv;
            } else {
                std.debug.print("Error: -p/--python-version requires a version (e.g. 3.14, 3.15t)\n", .{});
                std.process.exit(1);
            }
        } else if (std.mem.startsWith(u8, arg, "-p=") or std.mem.startsWith(u8, arg, "--python-version=")) {
            py_ver_override = if (std.mem.startsWith(u8, arg, "-p=")) arg[3..] else arg["--python-version=".len..];
        } else if (std.mem.eql(u8, arg, "-r") or std.mem.eql(u8, arg, "--requirement")) {
            if (args_iter.next()) |req_file| {
                try env_mod.parseRequirementsFile(allocator, io, req_file, &raw_packages);
            } else {
                std.debug.print("Error: -r/--requirement requires a file path\n", .{});
                std.process.exit(1);
            }
        } else if (std.mem.startsWith(u8, arg, "-r=") or std.mem.startsWith(u8, arg, "--requirement=")) {
            const req_file = if (std.mem.startsWith(u8, arg, "-r=")) arg[3..] else arg["--requirement=".len..];
            try env_mod.parseRequirementsFile(allocator, io, req_file, &raw_packages);
        } else if (std.mem.eql(u8, arg, "-e") or std.mem.eql(u8, arg, "--editable")) {
            if (args_iter.next()) |editable_path| {
                try env_mod.appendUnique(allocator, &raw_packages, editable_path);
            } else {
                std.debug.print("Error: -e/--editable requires a path\n", .{});
                std.process.exit(1);
            }
        } else if (std.mem.startsWith(u8, arg, "-e=") or std.mem.startsWith(u8, arg, "--editable=")) {
            const editable_path = if (std.mem.startsWith(u8, arg, "-e=")) arg[3..] else arg["--editable=".len..];
            try env_mod.appendUnique(allocator, &raw_packages, editable_path);
        } else if (std.mem.endsWith(u8, arg, ".txt")) {
            try env_mod.parseRequirementsFile(allocator, io, arg, &raw_packages);
        } else if (std.mem.startsWith(u8, arg, "-")) {
            // Ignore other flags
        } else {
            if (stdlib.isNativeStdlib(arg) or env_mod.isInstallableLocalProject(io, arg) or env_mod.isLocalDirectory(io, arg) or env_mod.isPythonScript(arg)) {
                try env_mod.appendUnique(allocator, &raw_packages, arg);
            } else if (env_mod.parseRequirementLine(arg)) |pkg_name| {
                try env_mod.appendUnique(allocator, &raw_packages, pkg_name);
            }
        }
    }

    if (py_ver_override) |pv| {
        if (env_mod.parsePythonVersionFlag(pv) == null) {
            std.debug.print("Error: Invalid --python-version '{s}' (supported: 3.10..3.16 or 3.13t..3.16t)\n", .{pv});
            std.process.exit(1);
        }
    }

    const cwd = std.Io.Dir.cwd();

    if (raw_packages.items.len == 0) {
        if (build_executable) {
            if (cwd.access(io, "pyproject.toml", .{}) catch null != null or
                cwd.access(io, "setup.py", .{}) catch null != null or
                cwd.access(io, "setup.cfg", .{}) catch null != null or
                cwd.access(io, "main.py", .{}) catch null != null or
                cwd.access(io, "__main__.py", .{}) catch null != null or
                cwd.access(io, "app.py", .{}) catch null != null or
                cwd.access(io, "cli.py", .{}) catch null != null or
                cwd.access(io, "run.py", .{}) catch null != null)
            {
                try raw_packages.append(allocator, ".");
            }
        }
    }

    if (raw_packages.items.len == 0) {
        env_mod.printHelp();
        std.process.exit(1);
    }

    var primary_targets = std.ArrayList([]const u8).empty;
    defer primary_targets.deinit(allocator);
    var external_packages = std.ArrayList([]const u8).empty;
    defer external_packages.deinit(allocator);

    for (raw_packages.items) |p| {
        if (stdlib.isNativeStdlib(p)) {
            _ = try stdlib.provisionStdlib(allocator, io, p);
            std.debug.print("[sundafetch] Provisioned built-in native stdlib '{s}' into .cache/src.\n", .{p});
        } else {
            try external_packages.append(allocator, p);
            try primary_targets.append(allocator, try allocator.dupe(u8, p));
        }
    }

    if (external_packages.items.len == 0) {
        return;
    }

    cwd.createDirPath(io, ".cache/pyLibrary") catch {};
    cleanupStaleTmpFiles(io);

    const target_env = env_mod.detectTargetEnvWithOptions(allocator, io, py_ver_override, ctx.environ_map) catch |err| {
        std.debug.print("Error: Invalid Python version target ({any})\n", .{err});
        std.process.exit(1);
    };
    env_mod.writeEnvStamp(allocator, io, target_env);
    std.debug.print("[sundafetch] Target: {s}-{s} on {s}/{s} (Python {})\n", .{
        target_env.py_tag,
        target_env.abi_tag,
        target_env.os,
        target_env.arch,
        target_env.py_ver_num,
    });

    var bundle = std.crypto.Certificate.Bundle.empty;
    try bundle.rescan(allocator, io, std.Io.Clock.real.now(io));
    defer bundle.deinit(allocator);

    var client = std.http.Client{
        .allocator = allocator,
        .io = io,
        .ca_bundle = bundle,
        .now = std.Io.Clock.real.now(io),
    };
    defer {
        client.ca_bundle = .empty;
        client.deinit();
    }

    var visited_map = std.StringHashMap(bool).init(allocator);
    defer visited_map.deinit();

    var queue = std.ArrayList([]const u8).empty;
    defer queue.deinit(allocator);

    for (external_packages.items) |pkg| {
        const canonical = if (env_mod.isLocalProjectPath(io, pkg) or env_mod.isPythonScript(pkg))
            try allocator.dupe(u8, pkg)
        else
            try env_mod.canonicalPkgName(allocator, pkg);
        if (!visited_map.contains(canonical)) {
            try visited_map.put(canonical, true);
            try queue.append(allocator, canonical);
        }
    }

    var idx: usize = 0;
    while (idx < queue.items.len) : (idx += 1) {
        const pkg = queue.items[idx];
        const new_deps = if (env_mod.isInstallableLocalProject(io, pkg)) blk: {
            break :blk try sdist_mod.buildAndInstallLocalProject(allocator, io, pkg, target_env);
        } else if (env_mod.isLocalDirectory(io, pkg)) blk: {
            const req_cand = try std.fmt.allocPrint(allocator, "{s}/requirements.txt", .{pkg});
            defer allocator.free(req_cand);
            var dir_deps = std.ArrayList([]const u8).empty;
            if (cwd.access(io, req_cand, .{})) |_| {
                try env_mod.parseRequirementsFile(allocator, io, req_cand, &dir_deps);
            } else |_| {}
            break :blk try dir_deps.toOwnedSlice(allocator);
        } else if (env_mod.isPythonScript(pkg)) blk: {
            break :blk &[_][]const u8{};
        } else blk: {
            break :blk try installer.fetchAndInstallPackageWithClient(allocator, io, &client, pkg, target_env);
        };
        for (new_deps) |dep| {
            if (stdlib.isNativeStdlib(dep)) {
                _ = try stdlib.provisionStdlib(allocator, io, dep);
                continue;
            }
            const canonical_dep = try env_mod.canonicalPkgName(allocator, dep);
            if (!visited_map.contains(canonical_dep) and !env_mod.isPackageInstalled(io, canonical_dep)) {
                try visited_map.put(canonical_dep, true);
                try queue.append(allocator, canonical_dep);
            }
        }
    }

    std.debug.print("\n[sundafetch] All packages installed into .cache/pyLibrary successfully.\n", .{});

    if (build_executable) {
        for (primary_targets.items) |target| {
            try build_exec.generateAndBuild(allocator, io, target, out_name, target_env.environ_map);
        }
    }
}
