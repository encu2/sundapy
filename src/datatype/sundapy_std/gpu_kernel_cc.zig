const std = @import("std");
const dynamic = @import("datatype/dynamic.zig");
const Dynamic = dynamic.Dynamic;
const core = @import("gpu_driver_core.zig");
const cuda = @import("gpu_driver_cuda.zig");

// ============================================================================
// @gpu.kernel #strict Compiler Pipeline (Zig LLVM -> NVPTX / AMDGCN / SPIR-V)
// Zero external CUDA/ROCm/Vulkan SDK tools: invokes `zig build-obj` directly
// ============================================================================

pub const KernelTarget = enum {
    nvptx64_cuda,
    amdgcn_amdhsa,
    spirv64_vulkan,
    cpu_simd,

    pub fn triple(self: KernelTarget) []const u8 {
        return switch (self) {
            .nvptx64_cuda => "nvptx64-cuda",
            .amdgcn_amdhsa => "amdgcn-amdhsa",
            .spirv64_vulkan => "spirv64-vulkan",
            .cpu_simd => "native",
        };
    }

    pub fn defaultCpu(self: KernelTarget) ?[]const u8 {
        return switch (self) {
            .nvptx64_cuda => "sm_75",
            .amdgcn_amdhsa => "gfx1030",
            .spirv64_vulkan => null,
            .cpu_simd => null,
        };
    }

    pub fn fileExt(self: KernelTarget) []const u8 {
        return switch (self) {
            .nvptx64_cuda => "ptx",
            .amdgcn_amdhsa => "hsaco",
            .spirv64_vulkan => "spv",
            .cpu_simd => "o",
        };
    }

    pub fn fromStr(s: []const u8) KernelTarget {
        if (std.mem.eql(u8, s, "cuda") or std.mem.eql(u8, s, "nvptx") or std.mem.eql(u8, s, "nvptx64-cuda")) return .nvptx64_cuda;
        if (std.mem.eql(u8, s, "rocm") or std.mem.eql(u8, s, "amdgcn") or std.mem.eql(u8, s, "amdgcn-amdhsa") or std.mem.eql(u8, s, "amdgcn-amd-amdhsa")) return .amdgcn_amdhsa;
        if (std.mem.eql(u8, s, "vulkan") or std.mem.eql(u8, s, "spirv") or std.mem.eql(u8, s, "spirv64-vulkan")) return .spirv64_vulkan;
        return .cpu_simd;
    }
};

pub const CompiledKernel = struct {
    target: KernelTarget,
    artifact_path: []u8,
    bytes: []u8,
    cu_module: core.CUmodule = null,
    cu_func: core.CUfunction = null,

    pub fn deinit(self: *CompiledKernel, allocator: std.mem.Allocator) void {
        allocator.free(self.artifact_path);
        allocator.free(self.bytes);
    }
};

/// Build exact `zig build-obj` argument vector for Zig 0.17.1 GPU targets.
pub fn buildCompileArgs(
    allocator: std.mem.Allocator,
    zig_bin: []const u8,
    target: KernelTarget,
    src_path: []const u8,
    out_path: []const u8,
    cache_dir: []const u8,
) !std.ArrayList([]const u8) {
    var argv: std.ArrayList([]const u8) = .empty;
    errdefer {
        for (argv.items) |a| allocator.free(a);
        argv.deinit(allocator);
    }

    try argv.append(allocator, try allocator.dupe(u8, zig_bin));
    try argv.append(allocator, try allocator.dupe(u8, "build-obj"));
    try argv.append(allocator, try allocator.dupe(u8, "--cache-dir"));
    try argv.append(allocator, try allocator.dupe(u8, cache_dir));
    try argv.append(allocator, try allocator.dupe(u8, "--global-cache-dir"));
    try argv.append(allocator, try allocator.dupe(u8, cache_dir));
    try argv.append(allocator, try allocator.dupe(u8, "-target"));
    try argv.append(allocator, try allocator.dupe(u8, target.triple()));

    if (target.defaultCpu()) |cpu| {
        try argv.append(allocator, try allocator.dupe(u8, "-mcpu"));
        try argv.append(allocator, try allocator.dupe(u8, cpu));
    }

    switch (target) {
        .nvptx64_cuda => {
            try argv.append(allocator, try allocator.dupe(u8, "-O"));
            try argv.append(allocator, try allocator.dupe(u8, "fast"));
            try argv.append(allocator, try std.fmt.allocPrint(allocator, "-femit-asm={s}", .{out_path}));
            try argv.append(allocator, try allocator.dupe(u8, "-fno-emit-bin"));
        },
        .amdgcn_amdhsa => {
            try argv.append(allocator, try allocator.dupe(u8, "-O"));
            try argv.append(allocator, try allocator.dupe(u8, "fast"));
            try argv.append(allocator, try std.fmt.allocPrint(allocator, "-femit-bin={s}", .{out_path}));
        },
        .spirv64_vulkan => {
            try argv.append(allocator, try std.fmt.allocPrint(allocator, "-femit-bin={s}", .{out_path}));
        },
        .cpu_simd => {
            try argv.append(allocator, try allocator.dupe(u8, "-O"));
            try argv.append(allocator, try allocator.dupe(u8, "fast"));
            try argv.append(allocator, try std.fmt.allocPrint(allocator, "-femit-bin={s}", .{out_path}));
        },
    }

    try argv.append(allocator, try allocator.dupe(u8, src_path));
    return argv;
}

/// Compile a `#strict` Zig GPU kernel source string to PTX / AMDGCN / SPIR-V via Zig LLVM.
pub fn compileKernelSource(
    allocator: std.mem.Allocator,
    io: std.Io,
    zig_bin: []const u8,
    name: []const u8,
    zig_src: []const u8,
    target: KernelTarget,
    out_dir: []const u8,
) !CompiledKernel {
    const cwd = std.Io.Dir.cwd();
    cwd.createDirPath(io, out_dir) catch {};

    const h = std.hash.Wyhash.hash(0, zig_src);
    const src_path = try std.fmt.allocPrint(allocator, "{s}/{s}_{x:0>8}.zig", .{ out_dir, name, @as(u32, @truncate(h)) });
    defer allocator.free(src_path);
    const out_path = try std.fmt.allocPrint(allocator, "{s}/{s}_{x:0>8}.{s}", .{ out_dir, name, @as(u32, @truncate(h)), target.fileExt() });
    errdefer allocator.free(out_path);
    const cache_dir = try std.fmt.allocPrint(allocator, "{s}/zig_cache", .{out_dir});
    defer allocator.free(cache_dir);

    try cwd.writeFile(io, .{ .sub_path = src_path, .data = zig_src });

    var argv = try buildCompileArgs(allocator, zig_bin, target, src_path, out_path, cache_dir);
    defer {
        for (argv.items) |a| allocator.free(a);
        argv.deinit(allocator);
    }

    const res = try std.process.run(allocator, io, .{ .argv = argv.items });
    defer allocator.free(res.stdout);
    defer allocator.free(res.stderr);
    if (res.term != .exited or res.term.exited != 0) {
        return error.KernelCompileFailed;
    }

    const artifact_bytes = try cwd.readFileAlloc(io, out_path, allocator, @enumFromInt(16 * 1024 * 1024));
    errdefer allocator.free(artifact_bytes);

    var ck = CompiledKernel{
        .target = target,
        .artifact_path = out_path,
        .bytes = artifact_bytes,
    };

    // If CUDA is live and target is PTX, load module immediately via cuModuleLoadData
    if (target == .nvptx64_cuda and cuda.cuda_api != null) {
        const api = cuda.cuda_api.?;
        const zbytes = try allocator.allocSentinel(u8, artifact_bytes.len, 0);
        defer allocator.free(zbytes);
        @memcpy(zbytes, artifact_bytes);
        var mod: core.CUmodule = null;
        if (api.cuModuleLoadData(&mod, @ptrCast(zbytes.ptr)) == core.CUDA_SUCCESS and mod != null) {
            ck.cu_module = mod;
            const zname = try allocator.allocSentinel(u8, name.len, 0);
            defer allocator.free(zname);
            @memcpy(zname, name);
            var fn_h: core.CUfunction = null;
            if (api.cuModuleGetFunction(&fn_h, mod, zname.ptr) == core.CUDA_SUCCESS) {
                ck.cu_func = fn_h;
            }
        }
    }
    return ck;
}

extern "c" fn getenv(name: [*:0]const u8) ?[*:0]const u8;

fn fileAccessible(io: std.Io, path: []const u8) bool {
    if (std.fs.path.isAbsolute(path)) {
        std.Io.Dir.accessAbsolute(io, path, .{}) catch return false;
        return true;
    }
    std.Io.Dir.cwd().access(io, path, .{}) catch return false;
    return true;
}

/// Resolve an absolute or workspace-local Zig compiler path without relying on `PATH` in `.environ = .empty`.
pub fn resolveZigBinary(allocator: std.mem.Allocator, io: std.Io) ![]u8 {
    if (getenv("ZIG_BIN")) |zraw| {
        const zs = std.mem.span(zraw);
        if (zs.len > 0 and fileAccessible(io, zs)) return allocator.dupe(u8, zs);
    }
    if (getenv("PATH")) |praw| {
        var it = std.mem.splitScalar(u8, std.mem.span(praw), ':');
        while (it.next()) |dir| {
            if (dir.len == 0) continue;
            const cand = std.fmt.allocPrint(allocator, "{s}/zig", .{dir}) catch continue;
            if (fileAccessible(io, cand)) return cand;
            allocator.free(cand);
        }
    }
    const defaults = [_][]const u8{
        "/usr/bin/zig",
        "/usr/local/bin/zig",
        "/opt/zig/zig",
        ".cache/zig-bin-dev/zig",
    };
    for (defaults) |d| {
        if (fileAccessible(io, d)) return allocator.dupe(u8, d);
    }
    return allocator.dupe(u8, "zig");
}

/// Python Dynamic API: `gpu.compile_kernel(name, zig_src, target="cuda"|"rocm"|"vulkan")`
pub fn compile_kernel(name_dyn: Dynamic, src_dyn: Dynamic, target_dyn: Dynamic) anyerror!Dynamic {
    if (name_dyn.value != .str_type or src_dyn.value != .str_type) return error.TypeError;
    const target = if (target_dyn.value == .str_type) KernelTarget.fromStr(target_dyn.value.str_type) else KernelTarget.nvptx64_cuda;
    var threaded = std.Io.Threaded.init(std.heap.c_allocator, .{ .environ = .empty });
    defer threaded.deinit();
    const io = threaded.io();
    const zig_bin = try resolveZigBinary(std.heap.c_allocator, io);
    defer std.heap.c_allocator.free(zig_bin);

    var ck = try compileKernelSource(
        std.heap.c_allocator,
        io,
        zig_bin,
        name_dyn.value.str_type,
        src_dyn.value.str_type,
        target,
        ".cache/kernels",
    );
    defer ck.deinit(std.heap.c_allocator);

    const a = @import("datatype/arena.zig").alloc;
    var d = try Dynamic.tryInitDict(a);
    try d.value.dict_type.put(Dynamic.initStr("target"), Dynamic.initStr(target.triple()));
    try d.value.dict_type.put(Dynamic.initStr("artifact_path"), Dynamic.initStr(try a.dupe(u8, ck.artifact_path)));
    try d.value.dict_type.put(Dynamic.initStr("size_bytes"), Dynamic.initInt(@intCast(ck.bytes.len)));
    try d.value.dict_type.put(Dynamic.initStr("cuda_loaded"), Dynamic.initBool(ck.cu_func != null));
    return d;
}

test "compileKernelSource compiles real NVPTX64, AMDGCN, and SPIR-V64 kernels via Zig 0.17" {
    const alloc = std.testing.allocator;
    const io = std.testing.io;
    const tmp_dir = "/tmp/sundapy_kernel_test";

    const cuda_src =
        \\export fn vec_scale(a: [*]f32, n: u32, factor: f32) callconv(.kernel) void {
        \\    var i: u32 = 0;
        \\    while (i < n) : (i += 1) {
        \\        a[i] *= factor;
        \\    }
        \\}
    ;

    var ptx_k = try compileKernelSource(alloc, io, "/usr/bin/zig", "vec_scale", cuda_src, .nvptx64_cuda, tmp_dir);
    defer ptx_k.deinit(alloc);
    try std.testing.expect(std.mem.indexOf(u8, ptx_k.bytes, ".visible .entry vec_scale") != null);

    var amd_k = try compileKernelSource(alloc, io, "/usr/bin/zig", "vec_scale", cuda_src, .amdgcn_amdhsa, tmp_dir);
    defer amd_k.deinit(alloc);
    try std.testing.expect(amd_k.bytes.len >= 64);
    try std.testing.expectEqualSlices(u8, "\x7fELF", amd_k.bytes[0..4]);

    const spv_src =
        \\export fn noop_kernel() callconv(.kernel) void {}
    ;
    var spv_k = try compileKernelSource(alloc, io, "/usr/bin/zig", "noop_kernel", spv_src, .spirv64_vulkan, tmp_dir);
    defer spv_k.deinit(alloc);
    try std.testing.expect(spv_k.bytes.len >= 20);
    const magic = std.mem.readInt(u32, spv_k.bytes[0..4], .little);
    try std.testing.expectEqual(@as(u32, 0x07230203), magic);

    // Also exercise Python Dynamic entry point `compile_kernel(...)` end-to-end
    const dyn_res = try compile_kernel(Dynamic.initStr("vec_scale"), Dynamic.initStr(cuda_src), Dynamic.initStr("cuda"));
    const sz_opt = dyn_res.value.dict_type.get(Dynamic.initStr("size_bytes"));
    try std.testing.expect(sz_opt != null and sz_opt.?.value.i64_type > 0);
}
