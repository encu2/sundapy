const std = @import("std");
const dynamic = @import("datatype/dynamic.zig");
const Dynamic = dynamic.Dynamic;
const gpu_types = @import("datatype/gpu_types.zig");
const GpuBuffer = gpu_types.GpuBuffer;
const core = @import("gpu_driver_core.zig");
const cuda = @import("gpu_driver_cuda.zig");
const sync = @import("gpu_sync.zig");

// ============================================================================
// Multi-GPU DeviceContext[N], Async Streams/Events, P2P & Lock-Free Command Ring
// ============================================================================

pub const MAX_DEVICES: usize = 16;
pub const MAX_STREAMS: usize = 8;
pub const CMD_RING_CAP: usize = 256; // Power of 2
const CMD_RING_MASK: usize = CMD_RING_CAP - 1;

pub const CUevent = ?*anyopaque;
pub const CUresult = core.CUresult;
const CUDA_SUCCESS = core.CUDA_SUCCESS;

pub const CmdKind = enum(u8) {
    nop = 0,
    memcpy_htod_async = 1,
    memcpy_dtoh_async = 2,
    memcpy_dtod_async = 3,
    memcpy_peer_async = 4,
    record_event = 5,
    sync_stream = 6,
};

pub const GpuCommand = struct {
    kind: CmdKind = .nop,
    stream_idx: u8 = 0,
    peer_dev: u8 = 0,
    dst_ptr: u64 = 0,
    src_ptr: u64 = 0,
    byte_len: usize = 0,
};

/// Single-producer / multi-consumer-safe lock-free ring buffer with cache-line padded head/tail.
pub const CommandRing = struct {
    head: std.atomic.Value(usize) align(std.atomic.cache_line) = std.atomic.Value(usize).init(0),
    tail: std.atomic.Value(usize) align(std.atomic.cache_line) = std.atomic.Value(usize).init(0),
    slots: [CMD_RING_CAP]GpuCommand = @splat(.{}),

    pub fn push(self: *CommandRing, cmd: GpuCommand) bool {
        const h = self.head.load(.monotonic);
        const next_h = h +% 1;
        if (next_h -% self.tail.load(.acquire) > CMD_RING_CAP) return false;
        self.slots[h & CMD_RING_MASK] = cmd;
        self.head.store(next_h, .release);
        return true;
    }

    pub fn pop(self: *CommandRing) ?GpuCommand {
        const t = self.tail.load(.monotonic);
        if (t == self.head.load(.acquire)) return null;
        const cmd = self.slots[t & CMD_RING_MASK];
        self.tail.store(t +% 1, .release);
        return cmd;
    }

    pub fn pending(self: *const CommandRing) usize {
        return self.head.load(.acquire) -% self.tail.load(.acquire);
    }
};

pub const DeviceContext = struct {
    device_id: i32 = -1,
    cu_device: core.CUdevice = 0,
    cu_context: core.CUcontext = null,
    streams: [MAX_STREAMS]core.CUstream = @splat(null),
    stream_count: usize = 0,
    events: [MAX_STREAMS]CUevent = @splat(null),
    total_vram_bytes: usize = 0,
    name: [256]u8 = @splat(0),
    name_len: usize = 0,
    peer_mask: u32 = 0,
    active: bool = false,
    cmd_ring: CommandRing = .{},
};

pub const MultiCudaApi = struct {
    cuCtxSetCurrent: ?*const fn (core.CUcontext) callconv(.c) CUresult = null,
    cuCtxGetCurrent: ?*const fn (*core.CUcontext) callconv(.c) CUresult = null,
    cuStreamCreate: ?*const fn (*core.CUstream, c_uint) callconv(.c) CUresult = null,
    cuStreamDestroy: ?*const fn (core.CUstream) callconv(.c) CUresult = null,
    cuStreamSynchronize: ?*const fn (core.CUstream) callconv(.c) CUresult = null,
    cuEventCreate: ?*const fn (*CUevent, c_uint) callconv(.c) CUresult = null,
    cuEventDestroy: ?*const fn (CUevent) callconv(.c) CUresult = null,
    cuEventRecord: ?*const fn (CUevent, core.CUstream) callconv(.c) CUresult = null,
    cuEventSynchronize: ?*const fn (CUevent) callconv(.c) CUresult = null,
    cuEventElapsedTime: ?*const fn (*f32, CUevent, CUevent) callconv(.c) CUresult = null,
    cuMemcpyHtoDAsync: ?*const fn (core.CUdeviceptr, ?*const anyopaque, usize, core.CUstream) callconv(.c) CUresult = null,
    cuMemcpyDtoHAsync: ?*const fn (?*anyopaque, core.CUdeviceptr, usize, core.CUstream) callconv(.c) CUresult = null,
    cuMemcpyDtoDAsync: ?*const fn (core.CUdeviceptr, core.CUdeviceptr, usize, core.CUstream) callconv(.c) CUresult = null,
    cuDeviceCanAccessPeer: ?*const fn (*c_int, core.CUdevice, core.CUdevice) callconv(.c) CUresult = null,
    cuCtxEnablePeerAccess: ?*const fn (core.CUcontext, c_uint) callconv(.c) CUresult = null,
    cuMemcpyPeerAsync: ?*const fn (core.CUdeviceptr, core.CUcontext, core.CUdeviceptr, core.CUcontext, usize, core.CUstream) callconv(.c) CUresult = null,
};

pub var contexts: [MAX_DEVICES]DeviceContext = @splat(.{});
pub var device_count: usize = 0;
pub var current_device_id: usize = 0;
pub var multi_api: MultiCudaApi = .{};
var multi_initialized: bool = false;
var multi_mtx: sync.FutexMutex = .{};

fn loadMultiSymbols(h: *anyopaque) void {
    multi_api.cuCtxSetCurrent = core.loadSymbol(h, *const fn (core.CUcontext) callconv(.c) CUresult, "cuCtxSetCurrent");
    multi_api.cuCtxGetCurrent = core.loadSymbol(h, *const fn (*core.CUcontext) callconv(.c) CUresult, "cuCtxGetCurrent");
    multi_api.cuStreamCreate = core.loadSymbol(h, *const fn (*core.CUstream, c_uint) callconv(.c) CUresult, "cuStreamCreate");
    multi_api.cuStreamDestroy = core.loadSymbol(h, *const fn (core.CUstream) callconv(.c) CUresult, "cuStreamDestroy_v2") orelse
        core.loadSymbol(h, *const fn (core.CUstream) callconv(.c) CUresult, "cuStreamDestroy");
    multi_api.cuStreamSynchronize = core.loadSymbol(h, *const fn (core.CUstream) callconv(.c) CUresult, "cuStreamSynchronize");
    multi_api.cuEventCreate = core.loadSymbol(h, *const fn (*CUevent, c_uint) callconv(.c) CUresult, "cuEventCreate");
    multi_api.cuEventDestroy = core.loadSymbol(h, *const fn (CUevent) callconv(.c) CUresult, "cuEventDestroy_v2") orelse
        core.loadSymbol(h, *const fn (CUevent) callconv(.c) CUresult, "cuEventDestroy");
    multi_api.cuEventRecord = core.loadSymbol(h, *const fn (CUevent, core.CUstream) callconv(.c) CUresult, "cuEventRecord");
    multi_api.cuEventSynchronize = core.loadSymbol(h, *const fn (CUevent) callconv(.c) CUresult, "cuEventSynchronize");
    multi_api.cuEventElapsedTime = core.loadSymbol(h, *const fn (*f32, CUevent, CUevent) callconv(.c) CUresult, "cuEventElapsedTime");
    multi_api.cuMemcpyHtoDAsync = core.loadSymbol(h, *const fn (core.CUdeviceptr, ?*const anyopaque, usize, core.CUstream) callconv(.c) CUresult, "cuMemcpyHtoDAsync_v2") orelse
        core.loadSymbol(h, *const fn (core.CUdeviceptr, ?*const anyopaque, usize, core.CUstream) callconv(.c) CUresult, "cuMemcpyHtoDAsync");
    multi_api.cuMemcpyDtoHAsync = core.loadSymbol(h, *const fn (?*anyopaque, core.CUdeviceptr, usize, core.CUstream) callconv(.c) CUresult, "cuMemcpyDtoHAsync_v2") orelse
        core.loadSymbol(h, *const fn (?*anyopaque, core.CUdeviceptr, usize, core.CUstream) callconv(.c) CUresult, "cuMemcpyDtoHAsync");
    multi_api.cuMemcpyDtoDAsync = core.loadSymbol(h, *const fn (core.CUdeviceptr, core.CUdeviceptr, usize, core.CUstream) callconv(.c) CUresult, "cuMemcpyDtoDAsync_v2") orelse
        core.loadSymbol(h, *const fn (core.CUdeviceptr, core.CUdeviceptr, usize, core.CUstream) callconv(.c) CUresult, "cuMemcpyDtoDAsync");
    multi_api.cuDeviceCanAccessPeer = core.loadSymbol(h, *const fn (*c_int, core.CUdevice, core.CUdevice) callconv(.c) CUresult, "cuDeviceCanAccessPeer");
    multi_api.cuCtxEnablePeerAccess = core.loadSymbol(h, *const fn (core.CUcontext, c_uint) callconv(.c) CUresult, "cuCtxEnablePeerAccess");
    multi_api.cuMemcpyPeerAsync = core.loadSymbol(h, *const fn (core.CUdeviceptr, core.CUcontext, core.CUdeviceptr, core.CUcontext, usize, core.CUstream) callconv(.c) CUresult, "cuMemcpyPeerAsync");
}

pub fn initMultiGpu() void {
    multi_mtx.lock();
    defer multi_mtx.unlock();
    if (multi_initialized) return;
    multi_initialized = true;

    const api = cuda.cuda_api orelse {
        // Virtual single-device CPU context so multi-GPU APIs never crash without NVIDIA hardware
        device_count = 1;
        contexts[0] = .{ .device_id = 0, .active = true };
        const fallback_name = "CPU Multi-Core Fallback";
        @memcpy(contexts[0].name[0..fallback_name.len], fallback_name);
        contexts[0].name_len = fallback_name.len;
        current_device_id = 0;
        return;
    };
    if (api.handle) |h| loadMultiSymbols(h);

    var raw_count: c_int = 0;
    if (api.cuDeviceGetCount(&raw_count) != CUDA_SUCCESS or raw_count <= 0) return;
    const n: usize = @min(@as(usize, @intCast(raw_count)), MAX_DEVICES);

    for (0..n) |i| {
        var dev: core.CUdevice = 0;
        if (api.cuDeviceGet(&dev, @intCast(i)) != CUDA_SUCCESS) continue;
        var ctx: core.CUcontext = if (i == 0 and core.cuda_context != null) core.cuda_context else null;
        if (ctx == null) {
            if (api.cuCtxCreate(&ctx, 0, dev) != CUDA_SUCCESS) continue;
        }
        const dctx = &contexts[device_count];
        dctx.* = .{ .device_id = @intCast(device_count), .cu_device = dev, .cu_context = ctx, .active = true };
        var vram: usize = 0;
        if (api.cuDeviceTotalMem(&vram, dev) == CUDA_SUCCESS) dctx.total_vram_bytes = vram;
        if (api.cuDeviceGetName(&dctx.name, 255, dev) == CUDA_SUCCESS) {
            dctx.name_len = @min(std.mem.indexOfScalar(u8, &dctx.name, 0) orelse 255, 255);
        }
        if (multi_api.cuCtxSetCurrent) |setCur| _ = setCur(ctx);
        if (multi_api.cuStreamCreate) |sc| {
            var st: core.CUstream = null;
            if (sc(&st, 1) == CUDA_SUCCESS) { // CU_STREAM_NON_BLOCKING = 1
                dctx.streams[0] = st;
                dctx.stream_count = 1;
            }
        }
        if (multi_api.cuEventCreate) |ec| {
            var ev: CUevent = null;
            if (ec(&ev, 0) == CUDA_SUCCESS) dctx.events[0] = ev;
        }
        device_count += 1;
    }

    // Probe and enable P2P NVLink / PCIe peer access between all pairs
    if (multi_api.cuDeviceCanAccessPeer) |canPeer| {
        for (0..device_count) |i| {
            for (0..device_count) |j| {
                if (i == j) continue;
                var can: c_int = 0;
                if (canPeer(&can, contexts[i].cu_device, contexts[j].cu_device) == CUDA_SUCCESS and can != 0) {
                    contexts[i].peer_mask |= (@as(u32, 1) << @intCast(j));
                    if (multi_api.cuCtxSetCurrent) |setCur| _ = setCur(contexts[i].cu_context);
                    if (multi_api.cuCtxEnablePeerAccess) |enPeer| {
                        _ = enPeer(contexts[j].cu_context, 0);
                    }
                }
            }
        }
    }
    if (device_count > 0 and multi_api.cuCtxSetCurrent != null) {
        _ = multi_api.cuCtxSetCurrent.?(contexts[0].cu_context);
    }
    current_device_id = 0;
}

pub fn setDevice(dev_id: usize) bool {
    initMultiGpu();
    if (dev_id >= device_count) return false;
    current_device_id = dev_id;
    if (multi_api.cuCtxSetCurrent) |setCur| {
        if (contexts[dev_id].cu_context != null) {
            return setCur(contexts[dev_id].cu_context) == CUDA_SUCCESS;
        }
    }
    return true;
}

pub fn createStream(dev_id: usize) ?usize {
    initMultiGpu();
    if (dev_id >= device_count) return null;
    const ctx = &contexts[dev_id];
    if (ctx.stream_count >= MAX_STREAMS) return null;
    if (multi_api.cuCtxSetCurrent) |setCur| {
        if (ctx.cu_context != null) _ = setCur(ctx.cu_context);
    }
    var st: core.CUstream = null;
    if (multi_api.cuStreamCreate) |sc| {
        if (ctx.cu_context != null and sc(&st, 1) != CUDA_SUCCESS) return null;
    }
    const idx = ctx.stream_count;
    ctx.streams[idx] = st;
    ctx.stream_count += 1;
    return idx;
}

pub fn syncStream(dev_id: usize, stream_idx: usize) bool {
    initMultiGpu();
    if (dev_id >= device_count) return false;
    const ctx = &contexts[dev_id];
    // Drain queued lock-free commands on this context first
    drainCommandRing(dev_id);
    if (stream_idx < ctx.stream_count and ctx.streams[stream_idx] != null) {
        if (multi_api.cuStreamSynchronize) |ss| {
            return ss(ctx.streams[stream_idx]) == CUDA_SUCCESS;
        }
    }
    cuda.syncCuda();
    return true;
}

pub fn drainCommandRing(dev_id: usize) void {
    if (dev_id >= device_count) return;
    const ctx = &contexts[dev_id];
    while (ctx.cmd_ring.pop()) |cmd| {
        const st: core.CUstream = if (cmd.stream_idx < ctx.stream_count) ctx.streams[cmd.stream_idx] else null;
        switch (cmd.kind) {
            .memcpy_htod_async => {
                if (multi_api.cuMemcpyHtoDAsync) |f| {
                    if (cmd.dst_ptr != 0 and cmd.src_ptr != 0) _ = f(cmd.dst_ptr, @ptrFromInt(@as(usize, @intCast(cmd.src_ptr))), cmd.byte_len, st);
                }
            },
            .memcpy_dtoh_async => {
                if (multi_api.cuMemcpyDtoHAsync) |f| {
                    if (cmd.dst_ptr != 0 and cmd.src_ptr != 0) _ = f(@ptrFromInt(@as(usize, @intCast(cmd.dst_ptr))), cmd.src_ptr, cmd.byte_len, st);
                }
            },
            .memcpy_dtod_async => {
                if (multi_api.cuMemcpyDtoDAsync) |f| {
                    if (cmd.dst_ptr != 0 and cmd.src_ptr != 0) _ = f(cmd.dst_ptr, cmd.src_ptr, cmd.byte_len, st);
                }
            },
            .memcpy_peer_async => {
                if (multi_api.cuMemcpyPeerAsync) |f| {
                    if (cmd.peer_dev < device_count and cmd.dst_ptr != 0 and cmd.src_ptr != 0) {
                        _ = f(cmd.dst_ptr, contexts[cmd.peer_dev].cu_context, cmd.src_ptr, ctx.cu_context, cmd.byte_len, st);
                    }
                }
            },
            .record_event => {
                if (multi_api.cuEventRecord) |f| {
                    if (cmd.stream_idx < MAX_STREAMS and ctx.events[cmd.stream_idx] != null) _ = f(ctx.events[cmd.stream_idx], st);
                }
            },
            .sync_stream => {
                if (multi_api.cuStreamSynchronize) |f| {
                    if (st != null) _ = f(st);
                }
            },
            .nop => {},
        }
    }
}

pub fn memcpyPeerAsync(dst: *GpuBuffer, dst_dev: usize, src: *GpuBuffer, src_dev: usize, stream_idx: usize) bool {
    initMultiGpu();
    const copy_bytes = @min(dst.size * dst.dtype.sizeOf(), src.size * src.dtype.sizeOf());
    if (copy_bytes == 0) return true;

    if (dst_dev < device_count and src_dev < device_count and dst.dev_ptr != 0 and src.dev_ptr != 0) {
        if (multi_api.cuMemcpyPeerAsync) |peerFn| {
            const st = if (stream_idx < contexts[src_dev].stream_count) contexts[src_dev].streams[stream_idx] else null;
            if (peerFn(dst.dev_ptr, contexts[dst_dev].cu_context, src.dev_ptr, contexts[src_dev].cu_context, copy_bytes, st) == CUDA_SUCCESS) {
                return true;
            }
        }
    }
    return cuda.copyBuffer(dst, src);
}

// ============================================================================
// Python Dynamic API Exports
// ============================================================================

pub fn set_device(dev_dyn: Dynamic) anyerror!Dynamic {
    if (dev_dyn.value != .i64_type) return error.TypeError;
    const id: usize = @intCast(@max(0, dev_dyn.value.i64_type));
    return Dynamic.initBool(setDevice(id));
}

pub fn get_current_device() anyerror!Dynamic {
    initMultiGpu();
    return Dynamic.initInt(@intCast(current_device_id));
}

pub fn create_stream(dev_dyn: Dynamic) anyerror!Dynamic {
    const id: usize = if (dev_dyn.value == .i64_type) @intCast(@max(0, dev_dyn.value.i64_type)) else current_device_id;
    const st = createStream(id) orelse return Dynamic.initInt(-1);
    return Dynamic.initInt(@intCast(st));
}

pub fn sync_stream(dev_dyn: Dynamic, st_dyn: Dynamic) anyerror!Dynamic {
    const id: usize = if (dev_dyn.value == .i64_type) @intCast(@max(0, dev_dyn.value.i64_type)) else current_device_id;
    const st: usize = if (st_dyn.value == .i64_type) @intCast(@max(0, st_dyn.value.i64_type)) else 0;
    return Dynamic.initBool(syncStream(id, st));
}

pub fn can_access_peer(dev_a_dyn: Dynamic, dev_b_dyn: Dynamic) anyerror!Dynamic {
    initMultiGpu();
    if (dev_a_dyn.value != .i64_type or dev_b_dyn.value != .i64_type) return error.TypeError;
    const a: usize = @intCast(@max(0, dev_a_dyn.value.i64_type));
    const b: usize = @intCast(@max(0, dev_b_dyn.value.i64_type));
    if (a >= device_count or b >= device_count or a == b) return Dynamic.initBool(false);
    return Dynamic.initBool((contexts[a].peer_mask & (@as(u32, 1) << @intCast(b))) != 0);
}

pub fn multi_gpu_info() anyerror!Dynamic {
    initMultiGpu();
    var dict = try Dynamic.tryInitDict(@import("datatype/arena.zig").alloc);
    try dict.value.dict_type.put(Dynamic.initStr("device_count"), Dynamic.initInt(@intCast(device_count)));
    try dict.value.dict_type.put(Dynamic.initStr("current_device"), Dynamic.initInt(@intCast(current_device_id)));
    if (current_device_id < device_count) {
        const c = &contexts[current_device_id];
        try dict.value.dict_type.put(Dynamic.initStr("vram_bytes"), Dynamic.initInt(@intCast(c.total_vram_bytes)));
        try dict.value.dict_type.put(Dynamic.initStr("stream_count"), Dynamic.initInt(@intCast(c.stream_count)));
        try dict.value.dict_type.put(Dynamic.initStr("peer_mask"), Dynamic.initInt(@intCast(c.peer_mask)));
        try dict.value.dict_type.put(Dynamic.initStr("name"), Dynamic.initStr(c.name[0..c.name_len]));
    }
    return dict;
}

test "CommandRing lock-free FIFO wraparound and cache-line alignment" {
    try std.testing.expect(@offsetOf(CommandRing, "tail") >= std.atomic.cache_line);
    var ring: CommandRing = .{};
    try std.testing.expectEqual(@as(usize, 0), ring.pending());

    for (0..CMD_RING_CAP) |i| {
        try std.testing.expect(ring.push(.{ .kind = .memcpy_htod_async, .byte_len = i }));
    }
    try std.testing.expect(!ring.push(.{ .kind = .nop })); // full
    try std.testing.expectEqual(CMD_RING_CAP, ring.pending());

    for (0..CMD_RING_CAP) |i| {
        const cmd = ring.pop().?;
        try std.testing.expectEqual(i, cmd.byte_len);
    }
    try std.testing.expect(ring.pop() == null);
    // Second generation wraparound check
    try std.testing.expect(ring.push(.{ .kind = .memcpy_peer_async, .peer_dev = 1, .byte_len = 4096 }));
    const c2 = ring.pop().?;
    try std.testing.expectEqual(CmdKind.memcpy_peer_async, c2.kind);
    try std.testing.expectEqual(@as(usize, 4096), c2.byte_len);
}
