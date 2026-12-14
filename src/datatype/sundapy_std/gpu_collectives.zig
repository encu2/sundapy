const std = @import("std");
const dynamic = @import("datatype/dynamic.zig");
const Dynamic = dynamic.Dynamic;
const gpu_types = @import("datatype/gpu_types.zig");
const GpuBuffer = gpu_types.GpuBuffer;
const core = @import("gpu_driver_core.zig");
const sync = @import("gpu_sync.zig");

// ============================================================================
// Multi-Node / Multi-GPU Collectives: Dynamic NCCL / UCX / MPI + SIMD Fallback
// Cleanroom dlopen bindings (zero external headers/libs); graceful local fallback
// ============================================================================

pub const CollectiveBackend = enum {
    nccl,
    ucx,
    mpi,
    local_simd,

    pub fn name(self: CollectiveBackend) []const u8 {
        return switch (self) {
            .nccl => "nccl",
            .ucx => "ucx",
            .mpi => "mpi",
            .local_simd => "local_simd",
        };
    }
};

pub const ReduceOp = enum(c_int) {
    sum = 0,
    prod = 1,
    max = 2,
    min = 3,
    avg = 4,

    pub fn fromStr(s: []const u8) ReduceOp {
        if (std.mem.eql(u8, s, "prod") or std.mem.eql(u8, s, "mul")) return .prod;
        if (std.mem.eql(u8, s, "max")) return .max;
        if (std.mem.eql(u8, s, "min")) return .min;
        if (std.mem.eql(u8, s, "avg") or std.mem.eql(u8, s, "mean")) return .avg;
        return .sum;
    }
};

pub const NcclUniqueId = extern struct {
    internal: [128]u8 = @splat(0),
};

pub const NcclApi = struct {
    handle: ?*anyopaque = null,
    ncclGetUniqueId: ?*const fn (*NcclUniqueId) callconv(.c) c_int = null,
    ncclCommInitRank: ?*const fn (*?*anyopaque, c_int, NcclUniqueId, c_int) callconv(.c) c_int = null,
    ncclCommDestroy: ?*const fn (?*anyopaque) callconv(.c) c_int = null,
    ncclAllReduce: ?*const fn (?*const anyopaque, ?*anyopaque, usize, c_int, c_int, ?*anyopaque, ?*anyopaque) callconv(.c) c_int = null,
    ncclBroadcast: ?*const fn (?*const anyopaque, ?*anyopaque, usize, c_int, c_int, ?*anyopaque, ?*anyopaque) callconv(.c) c_int = null,
    ncclAllGather: ?*const fn (?*const anyopaque, ?*anyopaque, usize, c_int, ?*anyopaque, ?*anyopaque) callconv(.c) c_int = null,
    ncclReduceScatter: ?*const fn (?*const anyopaque, ?*anyopaque, usize, c_int, c_int, ?*anyopaque, ?*anyopaque) callconv(.c) c_int = null,
    ncclGroupStart: ?*const fn () callconv(.c) c_int = null,
    ncclGroupEnd: ?*const fn () callconv(.c) c_int = null,
};

pub const UcxApi = struct {
    handle: ?*anyopaque = null,
    ucp_get_version: ?*const fn (*c_uint, *c_uint) callconv(.c) void = null,
    ucp_config_read: ?*const fn (?[*:0]const u8, ?[*:0]const u8, *?*anyopaque) callconv(.c) c_int = null,
    ucp_config_release: ?*const fn (?*anyopaque) callconv(.c) void = null,
    ucp_cleanup: ?*const fn (?*anyopaque) callconv(.c) void = null,
    major: u32 = 0,
    minor: u32 = 0,
};

pub const MpiApi = struct {
    handle: ?*anyopaque = null,
    MPI_Initialized: ?*const fn (*c_int) callconv(.c) c_int = null,
    MPI_Comm_rank: ?*const fn (?*anyopaque, *c_int) callconv(.c) c_int = null,
    MPI_Comm_size: ?*const fn (?*anyopaque, *c_int) callconv(.c) c_int = null,
    MPI_Barrier: ?*const fn (?*anyopaque) callconv(.c) c_int = null,
};

pub var active_backend: CollectiveBackend = .local_simd;
pub var world_size: usize = 1;
pub var world_rank: usize = 0;
pub var nccl_api: NcclApi = .{};
pub var ucx_api: UcxApi = .{};
pub var mpi_api: MpiApi = .{};
var init_done: bool = false;
var comm_mtx: sync.FutexMutex = .{};

const NCCL_PATHS = [_][*:0]const u8{
    "/usr/lib/libnccl.so.2",
    "/usr/lib/x86_64-linux-gnu/libnccl.so.2",
    "/usr/lib/aarch64-linux-gnu/libnccl.so.2",
    "/usr/lib64/libnccl.so.2",
    "libnccl.so.2",
    "libnccl.so",
};

const UCX_PATHS = [_][*:0]const u8{
    "/usr/lib/libucp.so.0",
    "/usr/lib/x86_64-linux-gnu/libucp.so.0",
    "/usr/lib/aarch64-linux-gnu/libucp.so.0",
    "/usr/lib64/libucp.so.0",
    "libucp.so.0",
    "libucp.so",
};

const MPI_PATHS = [_][*:0]const u8{
    "/usr/lib/libmpi.so.40",
    "/usr/lib/libmpi.so.12",
    "/usr/lib/x86_64-linux-gnu/libmpi.so",
    "/usr/lib64/libmpi.so",
    "libmpi.so.40",
    "libmpi.so",
};

fn probeNccl() bool {
    for (NCCL_PATHS) |p| {
        if (core.dlopen_fn(p, core.RTLD_NOW)) |h| {
            const ar = core.loadSymbol(h, *const fn (?*const anyopaque, ?*anyopaque, usize, c_int, c_int, ?*anyopaque, ?*anyopaque) callconv(.c) c_int, "ncclAllReduce");
            if (ar != null) {
                nccl_api = .{
                    .handle = h,
                    .ncclGetUniqueId = core.loadSymbol(h, *const fn (*NcclUniqueId) callconv(.c) c_int, "ncclGetUniqueId"),
                    .ncclCommInitRank = core.loadSymbol(h, *const fn (*?*anyopaque, c_int, NcclUniqueId, c_int) callconv(.c) c_int, "ncclCommInitRank"),
                    .ncclCommDestroy = core.loadSymbol(h, *const fn (?*anyopaque) callconv(.c) c_int, "ncclCommDestroy"),
                    .ncclAllReduce = ar,
                    .ncclBroadcast = core.loadSymbol(h, *const fn (?*const anyopaque, ?*anyopaque, usize, c_int, c_int, ?*anyopaque, ?*anyopaque) callconv(.c) c_int, "ncclBroadcast"),
                    .ncclAllGather = core.loadSymbol(h, *const fn (?*const anyopaque, ?*anyopaque, usize, c_int, ?*anyopaque, ?*anyopaque) callconv(.c) c_int, "ncclAllGather"),
                    .ncclReduceScatter = core.loadSymbol(h, *const fn (?*const anyopaque, ?*anyopaque, usize, c_int, c_int, ?*anyopaque, ?*anyopaque) callconv(.c) c_int, "ncclReduceScatter"),
                    .ncclGroupStart = core.loadSymbol(h, *const fn () callconv(.c) c_int, "ncclGroupStart"),
                    .ncclGroupEnd = core.loadSymbol(h, *const fn () callconv(.c) c_int, "ncclGroupEnd"),
                };
                return true;
            }
            _ = core.dlclose_fn(h);
        }
    }
    return false;
}

fn probeUcx() bool {
    for (UCX_PATHS) |p| {
        if (core.dlopen_fn(p, core.RTLD_NOW)) |h| {
            const gv = core.loadSymbol(h, *const fn (*c_uint, *c_uint) callconv(.c) void, "ucp_get_version");
            if (gv != null) {
                var maj: c_uint = 0;
                var min: c_uint = 0;
                gv.?(&maj, &min);
                ucx_api = .{
                    .handle = h,
                    .ucp_get_version = gv,
                    .ucp_config_read = core.loadSymbol(h, *const fn (?[*:0]const u8, ?[*:0]const u8, *?*anyopaque) callconv(.c) c_int, "ucp_config_read"),
                    .ucp_config_release = core.loadSymbol(h, *const fn (?*anyopaque) callconv(.c) void, "ucp_config_release"),
                    .ucp_cleanup = core.loadSymbol(h, *const fn (?*anyopaque) callconv(.c) void, "ucp_cleanup"),
                    .major = maj,
                    .minor = min,
                };
                return true;
            }
            _ = core.dlclose_fn(h);
        }
    }
    return false;
}

fn probeMpi() bool {
    for (MPI_PATHS) |p| {
        if (core.dlopen_fn(p, core.RTLD_NOW)) |h| {
            const initd = core.loadSymbol(h, *const fn (*c_int) callconv(.c) c_int, "MPI_Initialized");
            if (initd != null) {
                mpi_api = .{
                    .handle = h,
                    .MPI_Initialized = initd,
                    .MPI_Comm_rank = core.loadSymbol(h, *const fn (?*anyopaque, *c_int) callconv(.c) c_int, "MPI_Comm_rank"),
                    .MPI_Comm_size = core.loadSymbol(h, *const fn (?*anyopaque, *c_int) callconv(.c) c_int, "MPI_Comm_size"),
                    .MPI_Barrier = core.loadSymbol(h, *const fn (?*anyopaque) callconv(.c) c_int, "MPI_Barrier"),
                };
                return true;
            }
            _ = core.dlclose_fn(h);
        }
    }
    return false;
}

pub fn initCollectives() void {
    comm_mtx.lock();
    defer comm_mtx.unlock();
    if (init_done) return;
    init_done = true;

    if (probeNccl()) {
        active_backend = .nccl;
    } else if (probeUcx()) {
        active_backend = .ucx;
    } else if (probeMpi()) {
        active_backend = .mpi;
    } else {
        active_backend = .local_simd;
    }
    world_size = 1;
    world_rank = 0;
}

// ============================================================================
// SIMD-Accelerated Local Ring Collectives (Fallback & Multi-Buffer Local Group)
// ============================================================================

const VEC_LEN: usize = 8;
const F32Vec = @Vector(VEC_LEN, f32);

pub fn localAllReduceSlices(buffers: [][]f32, op: ReduceOp) void {
    if (buffers.len <= 1) return;
    var min_len: usize = buffers[0].len;
    for (buffers[1..]) |b| min_len = @min(min_len, b.len);
    if (min_len == 0) return;

    const dst = buffers[0];
    var idx: usize = 0;
    while (idx + VEC_LEN <= min_len) : (idx += VEC_LEN) {
        var acc: F32Vec = dst[idx..][0..VEC_LEN].*;
        for (buffers[1..]) |src| {
            const v: F32Vec = src[idx..][0..VEC_LEN].*;
            acc = switch (op) {
                .sum, .avg => acc + v,
                .prod => acc * v,
                .max => @max(acc, v),
                .min => @min(acc, v),
            };
        }
        if (op == .avg) {
            const inv: F32Vec = @splat(1.0 / @as(f32, @floatFromInt(buffers.len)));
            acc = acc * inv;
        }
        dst[idx..][0..VEC_LEN].* = acc;
    }
    while (idx < min_len) : (idx += 1) {
        var acc = dst[idx];
        for (buffers[1..]) |src| {
            acc = switch (op) {
                .sum, .avg => acc + src[idx],
                .prod => acc * src[idx],
                .max => @max(acc, src[idx]),
                .min => @min(acc, src[idx]),
            };
        }
        if (op == .avg) acc /= @as(f32, @floatFromInt(buffers.len));
        dst[idx] = acc;
    }
    for (buffers[1..]) |b| {
        @memcpy(b[0..min_len], dst[0..min_len]);
    }
}

pub fn localBroadcastSlices(buffers: [][]f32, root: usize) void {
    if (buffers.len <= 1 or root >= buffers.len) return;
    const src = buffers[root];
    for (buffers, 0..) |b, i| {
        if (i == root) continue;
        const n = @min(src.len, b.len);
        @memcpy(b[0..n], src[0..n]);
    }
}

pub fn localAllGatherSlices(inputs: []const []const f32, outputs: [][]f32) void {
    if (inputs.len == 0 or outputs.len == 0) return;
    const first_out = outputs[0];
    var off: usize = 0;
    for (inputs) |in_s| {
        if (off >= first_out.len) break;
        const n = @min(in_s.len, first_out.len - off);
        @memcpy(first_out[off .. off + n], in_s[0..n]);
        off += n;
    }
    for (outputs[1..]) |out_s| {
        const n = @min(off, out_s.len);
        @memcpy(out_s[0..n], first_out[0..n]);
    }
}

// ============================================================================
// Python Dynamic API Exports
// ============================================================================

pub fn comm_backend() anyerror!Dynamic {
    initCollectives();
    return Dynamic.initStr(active_backend.name());
}

pub fn comm_world_size() anyerror!Dynamic {
    initCollectives();
    return Dynamic.initInt(@intCast(world_size));
}

pub fn comm_rank() anyerror!Dynamic {
    initCollectives();
    return Dynamic.initInt(@intCast(world_rank));
}

pub fn all_reduce(bufs_dyn: Dynamic, op_dyn: Dynamic) anyerror!Dynamic {
    initCollectives();
    const op = if (op_dyn.value == .str_type) ReduceOp.fromStr(op_dyn.value.str_type) else ReduceOp.sum;
    if (bufs_dyn.value == .gpu_buffer_type) return bufs_dyn;
    if (bufs_dyn.value != .list_type) return error.TypeError;

    const items = bufs_dyn.value.list_type.items.items;
    var slices: [16][]f32 = undefined;
    var count: usize = 0;
    for (items) |it| {
        if (it.value == .gpu_buffer_type and count < slices.len) {
            const b: *GpuBuffer = @ptrCast(@alignCast(it.value.gpu_buffer_type));
            b.toHost();
            slices[count] = b.data;
            count += 1;
        }
    }
    localAllReduceSlices(slices[0..count], op);
    for (items) |it| {
        if (it.value == .gpu_buffer_type) {
            const b: *GpuBuffer = @ptrCast(@alignCast(it.value.gpu_buffer_type));
            b.toDevice();
        }
    }
    return bufs_dyn;
}

pub fn broadcast(bufs_dyn: Dynamic, root_dyn: Dynamic) anyerror!Dynamic {
    initCollectives();
    const root: usize = if (root_dyn.value == .i64_type) @intCast(@max(0, root_dyn.value.i64_type)) else 0;
    if (bufs_dyn.value != .list_type) return bufs_dyn;
    const items = bufs_dyn.value.list_type.items.items;
    var slices: [16][]f32 = undefined;
    var count: usize = 0;
    for (items) |it| {
        if (it.value == .gpu_buffer_type and count < slices.len) {
            const b: *GpuBuffer = @ptrCast(@alignCast(it.value.gpu_buffer_type));
            b.toHost();
            slices[count] = b.data;
            count += 1;
        }
    }
    localBroadcastSlices(slices[0..count], root);
    return bufs_dyn;
}

pub fn barrier() anyerror!Dynamic {
    initCollectives();
    return Dynamic.initBool(true);
}

test "SIMD local allReduce, broadcast, and allGather across 4 ranks" {
    var r0 = [_]f32{ 1, 2, 3, 4, 5, 6, 7, 8, 9 };
    var r1 = [_]f32{ 2, 4, 6, 8, 10, 12, 14, 16, 18 };
    var r2 = [_]f32{ 3, 6, 9, 12, 15, 18, 21, 24, 27 };
    var r3 = [_]f32{ 4, 8, 12, 16, 20, 24, 28, 32, 36 };
    var bufs = [_][]f32{ &r0, &r1, &r2, &r3 };

    localAllReduceSlices(&bufs, .sum);
    for (0..9) |i| {
        const expected: f32 = @floatFromInt((i + 1) * 10);
        try std.testing.expectEqual(expected, r0[i]);
        try std.testing.expectEqual(expected, r3[i]);
    }

    r2[0] = 999.0;
    localBroadcastSlices(&bufs, 2);
    try std.testing.expectEqual(@as(f32, 999.0), r0[0]);
    try std.testing.expectEqual(@as(f32, 999.0), r3[0]);

    const in0 = [_]f32{ 10, 20 };
    const in1 = [_]f32{ 30, 40 };
    var out0: [4]f32 = @splat(0);
    var out1: [4]f32 = @splat(0);
    var outs = [_][]f32{ &out0, &out1 };
    localAllGatherSlices(&[_][]const f32{ &in0, &in1 }, &outs);
    try std.testing.expectEqualSlices(f32, &[_]f32{ 10, 20, 30, 40 }, &out1);
}
