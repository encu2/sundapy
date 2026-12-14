const std = @import("std");
const builtin = @import("builtin");

pub const BuildOptions = struct {
    is_debug: bool = false,
    is_safe: bool = true,
    explicit_safe: bool = false,
    is_release_fast: bool = false,
    is_unsafe: bool = false,
    is_unsafe_fast: bool = false,
    is_no_panic: bool = false,
    is_no_libc: bool = false,
    target_triple: ?[]const u8 = null,
    target_cpu: ?[]const u8 = null,

    pub fn optModeStr(self: BuildOptions) []const u8 {
        if (self.is_debug or self.explicit_safe) return "safe";
        if (self.is_unsafe_fast or self.is_release_fast) return "fast";
        return "small";
    }

    pub fn cacheTag(self: BuildOptions) []const u8 {
        if (self.is_debug) return "debug";
        if (self.is_unsafe_fast) return "ufast";
        if (self.is_release_fast) return "fast";
        if (self.explicit_safe) return "safe";
        return "small";
    }

    pub fn isCrossArchOrOs(self: BuildOptions) bool {
        const triple = self.target_triple orelse return false;
        const host_arch = @tagName(builtin.cpu.arch);
        const host_os = @tagName(builtin.os.tag);
        var it = std.mem.splitScalar(u8, triple, '-');
        const t_arch = it.next() orelse return true;
        const t_os = it.next() orelse return true;
        return !std.mem.eql(u8, t_arch, host_arch) or !std.mem.eql(u8, t_os, host_os);
    }
};

pub fn getSundafetchPath(allocator: std.mem.Allocator, io: std.Io) []const u8 {
    const cwd = std.Io.Dir.cwd();
    if (std.process.executableDirPathAlloc(io, allocator)) |exe_dir| {
        defer allocator.free(exe_dir);
        const candidate = std.fmt.allocPrint(allocator, "{s}/sundafetch", .{exe_dir}) catch return "sundafetch";
        if (cwd.access(io, candidate, .{})) |_| {
            return candidate;
        } else |_| {
            allocator.free(candidate);
        }
    } else |_| {}
    if (cwd.access(io, "zig-out/bin/sundafetch", .{})) |_| {
        return "zig-out/bin/sundafetch";
    } else |_| {}
    return "sundafetch";
}

pub fn printHelp() void {
    std.debug.print(
        \\SundaPy - A Python to Zig transpiler and runtime
        \\
        \\Usage: sundapy [options] [command] <script.py>
        \\
        \\Options:
        \\  -h, --help              Show this help message and exit
        \\  -v, --version           Show SundaPy version and release channel and exit
        \\  --build, build          Build a standalone executable instead of running directly
        \\  --transpile, transpile  Transpile only into a clean Zig project under .zig-transpile/ (no build/run)
        \\  -o, --outname <name>    Custom output binary name (or output dir with --transpile)
        \\  --small, -Os            Compile with -O small while keeping #strict safety guards (default)
        \\  --safe                  Compile with runtime safety enabled (-O safe, default for #strict)
        \\  --fast, --release-fast  Compile with -O fast while keeping #strict safety guards
        \\  --unsafe                Bypass the pre-transpile memory/flow verifier layer
        \\  --unsafe-fast           Compile with -O fast and @setRuntimeSafety(false) (explicit opt-in)
        \\  --debug                 Compile with runtime safety checks and debug info (-O safe)
        \\  --target <triple>       Cross-compile target (e.g. aarch64-linux-musl, arm-linux-musleabihf)
        \\  --cpu <model>           Target CPU model/features (e.g. cortex_a53, baseline, native)
        \\  --no-libc               Zero-libc static build for pure #strict binaries
        \\  -y                      Bypass hash cache and force full recompilation
        \\  --no-panic              Disable crash panic logs
        \\
        \\Commands:
        \\  build <script.py>       Build a standalone executable
        \\  transpile <script.py>   Export a clean, editable Zig project into .zig-transpile/
        \\  init                    Initialize a new SundaPy project with default hierarchy & VSCode helper
        \\  fetch <pkg>             Download and install a package via sundafetch into .cache/pyLibrary
        \\
        \\Examples:
        \\  sundapy init
        \\  sundapy main.py
        \\  sundapy --fast main.py
        \\  sundapy build --target aarch64-linux-musl --no-libc main.py -o app_arm64
        \\  sundapy fetch --build requests
        \\
    , .{});
}

pub fn extractEmbeddedDatatype(allocator: std.mem.Allocator, io: std.Io) !void {
    const cwd = std.Io.Dir.cwd();
    const embedded = @import("../embedded_datatype.zig");
    for (embedded.files) |entry| {
        const rel_path = entry[0];
        const data = entry[1];
        const full_path = try std.fmt.allocPrint(allocator, ".cache/src/datatype/{s}", .{rel_path});
        defer allocator.free(full_path);

        if (cwd.readFileAlloc(io, full_path, allocator, @enumFromInt(4 * 1024 * 1024))) |existing| {
            defer allocator.free(existing);
            if (std.mem.eql(u8, existing, data)) continue;
        } else |_| {}

        if (std.fs.path.dirname(full_path)) |dir_path| {
            cwd.createDirPath(io, dir_path) catch {};
        }
        cwd.writeFile(io, .{ .sub_path = full_path, .data = data }) catch |write_err| {
            std.debug.print("Failed to write embedded file {s}: {any}\n", .{ full_path, write_err });
        };
    }
}

pub fn buildExecutable(
    allocator: std.mem.Allocator,
    io: std.Io,
    zig_bin: []const u8,
    stem: []const u8,
    cached_bin_path: []const u8,
    opts: BuildOptions,
) !void {
    const cwd = std.Io.Dir.cwd();
    const compiler = @import("../core/compiler.zig");

    var entry_content_str = std.ArrayList(u8).empty;
    defer entry_content_str.deinit(allocator);

    const part1 = try std.fmt.allocPrint(allocator, "const std = @import(\"std\");\nconst script = @import(\"{s}.zig\");\n", .{stem});
    defer allocator.free(part1);
    try entry_content_str.appendSlice(allocator, part1);

    if (compiler.global_uses_c_abi) {
        try entry_content_str.appendSlice(allocator, "const sundapyBridge = @import(\"datatype/python_abi.zig\").sundapyBridge;\n");
    }

    if (opts.is_no_panic) {
        // Zig 0.17: root `panic` must be a namespace.
        try entry_content_str.appendSlice(allocator, "pub const panic = std.debug.FullPanic(struct { fn f(msg: []const u8, ret_addr: ?usize) noreturn { _ = msg; _ = ret_addr; while (true) {} } }.f);\n");
    }

    if (opts.is_no_panic) {
        try entry_content_str.appendSlice(allocator, "pub fn main() u8 {\n");
    } else {
        try entry_content_str.appendSlice(allocator, "pub fn main() !void {\n");
    }
    if (compiler.global_uses_strict_print) {
        try entry_content_str.appendSlice(allocator, "    defer @import(\"datatype/rt_strict_ops.zig\")._sundapy_strict_flush();\n");
    }
    if (compiler.global_uses_dynamic) {
        try entry_content_str.appendSlice(allocator, "    defer { const _dyn = @import(\"datatype/dynamic.zig\"); if (comptime @hasDecl(_dyn, \"flushStdout\")) _dyn.flushStdout(); if (comptime @hasDecl(_dyn, \"flushStderr\")) _dyn.flushStderr(); }\n");
    }
    if (compiler.global_uses_c_abi) {
        if (compiler.global_uses_threads) {
            try entry_content_str.appendSlice(allocator, "    sundapyBridge.setMultithreaded(true);\n");
        }
        try entry_content_str.appendSlice(allocator, "    defer sundapyBridge.deinit();\n");
    }
    if (opts.is_no_panic) {
        try entry_content_str.appendSlice(allocator, "    script.__sundapy_module_init() catch return 1;\n    return 0;\n}\n");
    } else {
        try entry_content_str.appendSlice(allocator, "    try script.__sundapy_module_init();\n}\n");
    }
    try cwd.writeFile(io, .{ .sub_path = ".cache/src/__entry.zig", .data = entry_content_str.items });

    const emit_bin_arg = try std.fmt.allocPrint(allocator, "-femit-bin={s}", .{cached_bin_path});
    defer allocator.free(emit_bin_arg);

    try extractEmbeddedDatatype(allocator, io);

    // Emit & compile any registered `@gpu.kernel` #strict targets via Zig LLVM
    if (compiler.global_gpu_kernels.items.len > 0) {
        cwd.createDirPath(io, ".cache/kernels") catch {};
        for (compiler.global_gpu_kernels.items) |k| {
            const k_src = try std.fmt.allocPrint(allocator, ".cache/kernels/{s}.zig", .{k.name});
            defer allocator.free(k_src);
            try cwd.writeFile(io, .{ .sub_path = k_src, .data = k.zig_src });
            const ptx_out = try std.fmt.allocPrint(allocator, "-femit-asm=.cache/kernels/{s}.ptx", .{k.name});
            defer allocator.free(ptx_out);
            if (std.process.run(allocator, io, .{
                .argv = &[_][]const u8{
                    zig_bin, "build-obj", "-target", "nvptx64-cuda", "-mcpu", "sm_75", "-O", "fast",
                    ptx_out, "-fno-emit-bin", "--cache-dir", ".cache/zig_cache", k_src,
                },
            })) |kr| {
                allocator.free(kr.stdout);
                allocator.free(kr.stderr);
            } else |_| {}
        }
    }

    var zig_cmd = std.ArrayList([]const u8).empty;
    defer zig_cmd.deinit(allocator);

    try zig_cmd.appendSlice(allocator, &[_][]const u8{
        zig_bin,
        "build-exe",
        ".cache/src/__entry.zig",
        "-O",
        opts.optModeStr(),
    });

    if (opts.target_triple) |triple| {
        try zig_cmd.appendSlice(allocator, &[_][]const u8{ "-target", triple });
    }
    if (opts.target_cpu) |cpu| {
        try zig_cmd.appendSlice(allocator, &[_][]const u8{ "-mcpu", cpu });
    }

    const requires_libc = compiler.global_uses_c_abi or
        compiler.global_link_libs.items.len > 0 or
        compiler.global_c_source_files.items.len > 0;
    if (!opts.is_no_libc or requires_libc) {
        if (opts.is_no_libc and requires_libc) {
            std.debug.print("[SUNDAPY] Warning: --no-libc overridden because C-ABI or C linkage is required.\n", .{});
        }
        try zig_cmd.appendSlice(allocator, &[_][]const u8{ "-lc", "-I", "." });
    }

    for (compiler.global_link_libs.items) |lib| {
        const link_arg = try std.fmt.allocPrint(allocator, "-l{s}", .{lib});
        try zig_cmd.append(allocator, link_arg);
    }
    for (compiler.global_c_source_files.items) |c_file| {
        try zig_cmd.append(allocator, c_file);
        if (std.fs.path.dirname(c_file)) |c_dir| {
            const inc_arg = try std.fmt.allocPrint(allocator, "-I{s}", .{c_dir});
            try zig_cmd.append(allocator, inc_arg);
        }
    }

    if (!opts.is_debug) {
        try zig_cmd.appendSlice(allocator, &[_][]const u8{ "-fstrip", "--gc-sections" });
        if (!opts.explicit_safe) {
            try zig_cmd.appendSlice(allocator, &[_][]const u8{ "-fno-unwind-tables", "-fomit-frame-pointer" });
        }
    }
    try zig_cmd.appendSlice(allocator, &[_][]const u8{
        "--cache-dir",
        ".cache/zig_cache",
        "--global-cache-dir",
        ".cache/zig_global_cache",
        emit_bin_arg,
    });

    const compile_res = try std.process.run(allocator, io, .{
        .argv = zig_cmd.items,
    });
    defer allocator.free(compile_res.stdout);
    defer allocator.free(compile_res.stderr);

    if (compile_res.term != .exited or compile_res.term.exited != 0) {
        std.debug.print("Compilation failed!\n{s}\n", .{compile_res.stderr});
        std.process.exit(1);
    }

    if (!opts.is_debug and opts.target_triple == null) {
        if (std.process.run(allocator, io, .{
            .argv = &[_][]const u8{ "strip", cached_bin_path },
        })) |sr| {
            allocator.free(sr.stdout);
            allocator.free(sr.stderr);
        } else |_| {}
    }
}

test "BuildOptions safety separation and cross-target detection" {
    const def: BuildOptions = .{};
    try std.testing.expect(def.is_safe);
    try std.testing.expect(!def.is_unsafe_fast);
    try std.testing.expectEqualStrings("small", def.optModeStr());
    try std.testing.expect(!def.isCrossArchOrOs());

    const safe_opt: BuildOptions = .{ .explicit_safe = true };
    try std.testing.expectEqualStrings("safe", safe_opt.optModeStr());
    try std.testing.expectEqualStrings("safe", safe_opt.cacheTag());

    const fast_opt: BuildOptions = .{ .is_release_fast = true };
    try std.testing.expect(fast_opt.is_safe);
    try std.testing.expect(!fast_opt.is_unsafe_fast);
    try std.testing.expectEqualStrings("fast", fast_opt.optModeStr());

    const ufast_opt: BuildOptions = .{ .is_unsafe_fast = true, .is_safe = false, .is_release_fast = true };
    try std.testing.expectEqualStrings("fast", ufast_opt.optModeStr());
    try std.testing.expectEqualStrings("ufast", ufast_opt.cacheTag());

    const arm_opt: BuildOptions = .{ .target_triple = "aarch64-linux-musl", .is_no_libc = true };
    try std.testing.expect(arm_opt.isCrossArchOrOs() == (builtin.cpu.arch != .aarch64 or builtin.os.tag != .linux));
}
