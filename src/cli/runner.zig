const std = @import("std");
const version = @import("version");
const core = @import("../core/compiler.zig");
const cache = @import("../core/cache.zig");
const builder = @import("builder.zig");
const missing = @import("missing_modules.zig");

fn computeFlagHash(opts: builder.BuildOptions) u64 {
    var hasher = std.hash.Wyhash.init(0x51a7_c0de);
    hasher.update(opts.cacheTag());
    hasher.update(if (opts.is_no_panic) "1" else "0");
    hasher.update(if (opts.is_no_libc) "1" else "0");
    hasher.update(if (opts.is_unsafe) "1" else "0");
    if (opts.target_triple) |t| {
        hasher.update("|t:");
        hasher.update(t);
    }
    if (opts.target_cpu) |c| {
        hasher.update("|c:");
        hasher.update(c);
    }
    return hasher.final();
}

pub fn main(ctx: std.process.Init) !void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    @import("../core/package_resolver.zig").setEnvironMap(ctx.environ_map);

    var args_iter = try std.process.Args.Iterator.initAllocator(ctx.minimal.args, allocator);
    defer args_iter.deinit();

    _ = args_iter.next(); // skip executable

    var is_build_mode = false;
    var is_transpile_mode = false;
    var opts: builder.BuildOptions = .{};
    var is_fetch_mode = false;
    var is_init_mode = false;
    var script_path: ?[]const u8 = null;
    var auto_yes = false;
    var out_name: ?[]const u8 = null;
    var seen_safe = false;
    var seen_unsafe_fast = false;
    var fetch_args: std.ArrayList([]const u8) = .empty;
    defer fetch_args.deinit(allocator);

    while (args_iter.next()) |arg| {
        if (std.mem.eql(u8, arg, "--debug")) {
            opts.is_debug = true; opts.is_release_fast = false; opts.explicit_safe = false;
        } else if (std.mem.eql(u8, arg, "--small") or std.mem.eql(u8, arg, "--release-small") or std.mem.eql(u8, arg, "-Os")) {
            opts.is_debug = false; opts.is_release_fast = false; opts.is_unsafe_fast = false; opts.explicit_safe = false;
        } else if (std.mem.eql(u8, arg, "--power-tier") or std.mem.startsWith(u8, arg, "--power-tier=")) {
            const tv = if (std.mem.startsWith(u8, arg, "--power-tier=")) arg["--power-tier=".len..] else (args_iter.next() orelse {
                std.debug.print("Error: --power-tier requires low|mid|high\n", .{}); std.process.exit(1);
            });
            if (!std.mem.eql(u8, tv, "low") and !std.mem.eql(u8, tv, "mid") and !std.mem.eql(u8, tv, "high")) {
                std.debug.print("Error: invalid --power-tier '{s}' (expected low, mid, or high)\n", .{tv}); std.process.exit(1);
            }
            if (std.mem.eql(u8, tv, "low")) { opts.is_debug = false; opts.is_release_fast = false; opts.is_unsafe_fast = false; } else if (std.mem.eql(u8, tv, "high")) { opts.is_debug = false; opts.is_release_fast = true; opts.explicit_safe = false; }
        } else if (std.mem.eql(u8, arg, "--safe")) {
            seen_safe = true; opts.is_debug = false; opts.is_safe = true; opts.explicit_safe = true; opts.is_release_fast = false; opts.is_unsafe_fast = false;
        } else if (std.mem.eql(u8, arg, "--fast") or std.mem.eql(u8, arg, "--release-fast") or std.mem.eql(u8, arg, "-O3")) {
            opts.is_debug = false; opts.is_release_fast = true; opts.explicit_safe = false;
        } else if (std.mem.eql(u8, arg, "--unsafe")) {
            opts.is_unsafe = true;
        } else if (std.mem.eql(u8, arg, "--unsafe-fast")) {
            seen_unsafe_fast = true; opts.is_debug = false; opts.is_unsafe_fast = true; opts.is_safe = false; opts.is_release_fast = true; opts.explicit_safe = false;
        } else if (std.mem.eql(u8, arg, "--no-libc")) {
            opts.is_no_libc = true;
        } else if (std.mem.eql(u8, arg, "--target")) {
            if (args_iter.next()) |t_arg| {
                opts.target_triple = t_arg;
            } else {
                std.debug.print("Error: --target requires a target triple (e.g. aarch64-linux-musl)\n", .{});
                std.process.exit(1);
            }
        } else if (std.mem.startsWith(u8, arg, "--target=")) {
            opts.target_triple = arg["--target=".len..];
        } else if (std.mem.eql(u8, arg, "--cpu")) {
            if (args_iter.next()) |c_arg| {
                opts.target_cpu = c_arg;
            } else {
                std.debug.print("Error: --cpu requires a CPU model argument\n", .{});
                std.process.exit(1);
            }
        } else if (std.mem.startsWith(u8, arg, "--cpu=")) {
            opts.target_cpu = arg["--cpu=".len..];
        } else if (std.mem.eql(u8, arg, "--build") or std.mem.eql(u8, arg, "build")) {
            is_build_mode = true;
        } else if (std.mem.eql(u8, arg, "--transpile") or std.mem.eql(u8, arg, "transpile")) {
            is_transpile_mode = true;
        } else if (std.mem.eql(u8, arg, "--outname") or std.mem.eql(u8, arg, "-o")) {
            if (args_iter.next()) |name_arg| {
                out_name = name_arg;
                is_build_mode = true;
            } else {
                std.debug.print("Error: -o/--outname requires an argument\n", .{});
                std.process.exit(1);
            }
        } else if (std.mem.startsWith(u8, arg, "--outname=")) {
            out_name = arg["--outname=".len..];
            is_build_mode = true;
        } else if (std.mem.startsWith(u8, arg, "-o=")) {
            out_name = arg["-o=".len..];
            is_build_mode = true;
        } else if (std.mem.eql(u8, arg, "--no-panic")) {
            opts.is_no_panic = true;
            std.debug.print("WARNING: --no-panic is enabled. No error logs will be printed on crash.\n", .{});
        } else if (std.mem.eql(u8, arg, "--help") or std.mem.eql(u8, arg, "-h")) {
            builder.printHelp();
            std.process.exit(0);
        } else if (std.mem.eql(u8, arg, "--version") or std.mem.eql(u8, arg, "-v")) {
            version.printVersion("sundapy");
            std.process.exit(0);
        } else if (std.mem.eql(u8, arg, "-y")) {
            auto_yes = true;
        } else if (std.mem.eql(u8, arg, "init")) {
            is_init_mode = true;
            while (args_iter.next()) |extra| {
                if (std.mem.eql(u8, extra, "-h") or std.mem.eql(u8, extra, "--help")) {
                    builder.printHelp();
                    std.process.exit(0);
                }
                std.debug.print("Error: unknown argument for 'init': '{s}'\n", .{extra});
                std.process.exit(1);
            }
            break;
        } else if (std.mem.eql(u8, arg, "fetch")) {
            is_fetch_mode = true;
            while (args_iter.next()) |fetch_arg| {
                try fetch_args.append(allocator, fetch_arg);
            }
            break;
        } else if (std.mem.startsWith(u8, arg, "-")) {
            std.debug.print("Error: unknown option '{s}'\n", .{arg});
            std.process.exit(1);
        } else {
            script_path = arg;
        }
    }

    if (seen_safe and seen_unsafe_fast) {
        std.debug.print("Error: conflicting safety flags --safe and --unsafe-fast cannot be combined.\n", .{});
        std.process.exit(1);
    }

    if (is_transpile_mode) {
        is_build_mode = false;
    } else if (opts.isCrossArchOrOs()) {
        is_build_mode = true;
    }

    var threaded = std.Io.Threaded.init(allocator, .{ .environ = ctx.minimal.environ });
    defer threaded.deinit();
    const io = threaded.io();

    if (is_init_mode) {
        try @import("init.zig").runInit(allocator, io);
        std.process.exit(0);
    }

    if (is_fetch_mode) {
        var cache_mgr = cache.CacheManager.init(allocator);
        try cache_mgr.ensureCacheDirs(allocator, io);

        const sundafetch_bin = builder.getSundafetchPath(allocator, io);
        var fetch_cmd = std.ArrayList([]const u8).empty;
        try fetch_cmd.append(allocator, sundafetch_bin);

        if (is_build_mode) {
            var has_build = false;
            for (fetch_args.items) |fa| {
                if (std.mem.eql(u8, fa, "--build") or std.mem.eql(u8, fa, "build") or std.mem.eql(u8, fa, "-b")) {
                    has_build = true;
                    break;
                }
            }
            if (!has_build) try fetch_cmd.append(allocator, "--build");
        }
        if (out_name) |oname| {
            var has_out = false;
            for (fetch_args.items) |fa| {
                if (std.mem.eql(u8, fa, "-o") or std.mem.eql(u8, fa, "--outname") or
                    std.mem.startsWith(u8, fa, "-o=") or std.mem.startsWith(u8, fa, "--outname="))
                {
                    has_out = true;
                    break;
                }
            }
            if (!has_out) {
                try fetch_cmd.append(allocator, "-o");
                try fetch_cmd.append(allocator, oname);
            }
        }
        try fetch_cmd.appendSlice(allocator, fetch_args.items);

        std.debug.print("Fetching packages via sundafetch...\n", .{});
        const res = try std.process.run(allocator, io, .{
            .argv = fetch_cmd.items,
            .environ_map = ctx.environ_map,
        });

        if (res.stdout.len > 0) version.writeStdout(res.stdout);
        if (res.stderr.len > 0) std.debug.print("{s}", .{res.stderr});

        if (res.term != .exited or res.term.exited != 0) {
            std.debug.print("Fetch failed!\n", .{});
            std.process.exit(1);
        } else {
            std.process.exit(0);
        }
    }

    const final_script = script_path orelse {
        builder.printHelp();
        std.process.exit(1);
    };

    const compiler_check = @import("../core/compiler_check.zig");
    const zig_bin: []const u8 = if (is_transpile_mode)
        (compiler_check.resolveZigCompiler(allocator, io) catch "zig")
    else
        (compiler_check.resolveZigCompiler(allocator, io) catch {
            std.process.exit(1);
        });

    var cache_mgr = cache.CacheManager.init(allocator);
    try cache_mgr.ensureCacheDirs(allocator, io);

    const cwd = std.Io.Dir.cwd();
    const script_content = cwd.readFileAlloc(io, final_script, allocator, @enumFromInt(10 * 1024 * 1024)) catch |err| {
        std.debug.print("Error reading script '{s}': {}\n", .{ final_script, err });
        std.process.exit(1);
    };
    defer allocator.free(script_content);
    const current_hash = cache_mgr.computeHash(script_content);

    const basename = std.fs.path.basename(final_script);
    const stem = if (std.mem.lastIndexOfScalar(u8, basename, '.')) |idx| basename[0..idx] else basename;
    var entry_stem: []const u8 = stem;
    var entry_stem_alloc: ?[]const u8 = null;
    defer if (entry_stem_alloc) |ea| allocator.free(ea);
    if (@import("../core/package_resolver.zig").detectModuleAndPackage(allocator, io, final_script) catch null) |pkg_info| {
        if (pkg_info.mod_name) |mod_name| {
            const mod_slash = try allocator.dupe(u8, mod_name);
            for (mod_slash) |*c| {
                if (c.* == '.') c.* = '/';
            }
            entry_stem = mod_slash;
            entry_stem_alloc = mod_slash;
        }
    }
    const flag_hash = computeFlagHash(opts);
    const cached_bin_path = try std.fmt.allocPrint(allocator, ".cache/bin/{s}_{s}_{x:0>8}_{x}", .{
        stem,
        opts.cacheTag(),
        @as(u32, @truncate(flag_hash)),
        current_hash,
    });
    defer allocator.free(cached_bin_path);

    var needs_compile = is_build_mode or is_transpile_mode or auto_yes;
    if (!needs_compile) {
        if (try cache_mgr.isCacheValid(io, final_script, current_hash)) {
            if (cwd.access(io, cached_bin_path, .{})) |_| {
                needs_compile = false;
            } else |_| {
                needs_compile = true;
            }
        } else {
            needs_compile = true;
        }
    }

    if (needs_compile) {
        if (is_transpile_mode) {
            std.debug.print("Transpiling {s}...\n", .{final_script});
        } else {
            std.debug.print("Compiling {s}...\n", .{final_script});
        }
        if (opts.is_unsafe) {
            std.debug.print("[SUNDAPY] WARNING: --unsafe enabled (pre-transpile memory/flow verification bypassed).\n", .{});
        }
        try cache_mgr.invalidateStaleRuntime(io);

        var compile_attempts: usize = 0;
        while (compile_attempts < 5) : (compile_attempts += 1) {
            var visited = core.SharedVisited.init(allocator);
            defer visited.deinit();

            var threads: std.ArrayList(std.Thread) = .empty;
            defer threads.deinit(allocator);

            core.global_uses_dynamic = false;
            core.global_uses_strict_print = false;
            core.global_uses_c_abi = false;
            core.global_uses_threads = false;
            core.global_link_libs.clearRetainingCapacity();
            core.global_c_source_files.clearRetainingCapacity();
            core.clearGpuKernels(allocator);
            core.resetSoScanCache();
            core.is_no_panic = opts.is_no_panic;
            core.is_safe = opts.is_safe;
            core.is_unsafe = opts.is_unsafe;
            core.is_unsafe_fast = opts.is_unsafe_fast;
            core.is_release_fast = opts.is_release_fast;
            core.is_no_libc = opts.is_no_libc;
            core.target_triple = opts.target_triple;
            core.target_cpu = opts.target_cpu;
            core.global_missing_modules = .empty;
            core.global_missing_initialized = true;
            defer {
                for (core.global_missing_modules.items) |item| {
                    allocator.free(item);
                }
                core.global_missing_modules.deinit(allocator);
                core.global_missing_initialized = false;
            }

            try core.transpileFile(allocator, io, final_script, &visited, &threads, true, null, false);

            for (threads.items) |t| {
                t.join();
            }

            if (core.global_missing_modules.items.len > 0) {
                const proceed = missing.handleMissingModules(allocator, io, core, &auto_yes, ctx.environ_map);
                if (!proceed) {
                    std.debug.print("[SUNDAPY] Error: failed to resolve/fetch required external module(s); aborting build.\n", .{});
                    std.process.exit(1);
                }
                continue;
            }
            break;
        }

        if (is_transpile_mode) {
            const export_dir = out_name orelse ".zig-transpile";
            @import("transpile_export.zig").exportZigProject(allocator, io, entry_stem, export_dir, opts) catch |err| {
                if (err == error.InvalidOutputDirectory) {
                    std.debug.print("Error: unsafe --transpile output directory '{s}' (refusing to overwrite project root/parent/filesystem root).\n", .{export_dir});
                    std.process.exit(1);
                }
                return err;
            };
            std.process.exit(0);
        }

        try builder.buildExecutable(allocator, io, zig_bin, entry_stem, cached_bin_path, opts);
        try cache_mgr.updateCacheHash(io, final_script, current_hash);

        if (core.global_uses_c_abi) {
            std.debug.print("[SUNDAPY] Python C-ABI compatibility layer: ENABLED ({s} GIL mode)\n", .{
                if (core.global_uses_threads) "shared multithreaded" else "fast single-thread",
            });
        } else {
            std.debug.print("[SUNDAPY] Python C-ABI compatibility layer: NOT REQUIRED (Pure Native Mode)\n", .{});
        }
    }

    if (is_build_mode) {
        const dest_binary = out_name orelse stem;
        const dest_path = try std.fmt.allocPrint(allocator, "{s}", .{dest_binary});
        defer allocator.free(dest_path);

        if (std.fs.path.dirname(dest_path)) |pdir| {
            cwd.createDirPath(io, pdir) catch {};
        }

        const cp_res = try std.process.run(allocator, io, .{
            .argv = &[_][]const u8{ "cp", cached_bin_path, dest_path },
        });
        defer allocator.free(cp_res.stdout);
        defer allocator.free(cp_res.stderr);
        if (cp_res.term != .exited or cp_res.term.exited != 0) {
            std.debug.print("Failed to copy binary out!\n{s}\n", .{cp_res.stderr});
            std.process.exit(1);
        }
        std.debug.print("BUILD MODE: Compilation complete. Binary '{s}' has been generated in current directory.\n", .{dest_path});
    } else {
        const run_cmd = &[_][]const u8{cached_bin_path};
        var child = try std.process.spawn(io, .{
            .argv = run_cmd,
            .stdin = .inherit,
            .stdout = .inherit,
            .stderr = .inherit,
        });
        const term = try child.wait(io);
        if (term != .exited or term.exited != 0) {
            std.process.exit(1);
        }
    }
}
