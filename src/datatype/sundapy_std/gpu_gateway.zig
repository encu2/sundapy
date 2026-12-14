const std = @import("std");
const dynamic = @import("datatype/dynamic.zig");
const Dynamic = dynamic.Dynamic;
const gpu_types = @import("datatype/gpu_types.zig");
const GpuBuffer = gpu_types.GpuBuffer;
const driver = @import("gpu_driver.zig");
const sparse_vm = @import("gpu_sparse_vm.zig");

// ============================================================================
// Seamless Zero-Copy Interop Gateway (HLA <-> LLA Bridge)
// Unified Sparse Virtual Memory, Slab Sub-allocation & Driver Handle Descriptors
// ============================================================================

pub const MemoryDescriptor = extern struct {
    dev_ptr: u64,
    host_ptr: ?*anyopaque,
    byte_size: usize,
    stride: usize,
    alignment: u32,
    is_managed: u32,
    is_sparse: u32,
    virtual_size: usize,
    physical_size: usize,
    page_size: usize,
};

pub fn to_raw_handle(buf_dyn: Dynamic) anyerror!Dynamic {
    if (buf_dyn.value != .gpu_buffer_type) return error.TypeError;
    const buf: *GpuBuffer = @ptrCast(@alignCast(buf_dyn.value.gpu_buffer_type));

    var dict = try Dynamic.tryInitDict(@import("datatype/arena.zig").alloc);
    try dict.value.dict_type.put(Dynamic.initStr("dev_ptr"), Dynamic.initInt(@bitCast(buf.dev_ptr)));
    const byte_sz = std.math.mul(usize, buf.size, @sizeOf(f32)) catch return error.Overflow;
    try dict.value.dict_type.put(Dynamic.initStr("byte_size"), Dynamic.initInt(std.math.cast(i64, byte_sz) orelse std.math.maxInt(i64)));
    try dict.value.dict_type.put(Dynamic.initStr("stride"), Dynamic.initInt(@sizeOf(f32)));
    try dict.value.dict_type.put(Dynamic.initStr("is_managed"), Dynamic.initBool(buf.is_managed));
    try dict.value.dict_type.put(Dynamic.initStr("is_device"), Dynamic.initBool(buf.is_device_allocated));
    try dict.value.dict_type.put(Dynamic.initStr("is_suballocated"), Dynamic.initBool(buf.is_suballocated));
    try dict.value.dict_type.put(Dynamic.initStr("is_sparse"), Dynamic.initBool(buf.is_sparse_vm));

    if (buf.is_sparse_vm and buf.sparse_vm_ptr != null) {
        const svm: *sparse_vm.SparseVirtualBuffer = @ptrCast(@alignCast(buf.sparse_vm_ptr.?));
        try dict.value.dict_type.put(Dynamic.initStr("virtual_size"), Dynamic.initInt(@intCast(svm.virtual_size_bytes)));
        try dict.value.dict_type.put(Dynamic.initStr("physical_size"), Dynamic.initInt(@intCast(svm.getPhysicalBytes())));
        try dict.value.dict_type.put(Dynamic.initStr("page_size"), Dynamic.initInt(@intCast(svm.page_size_bytes)));
        try dict.value.dict_type.put(Dynamic.initStr("committed_pages"), Dynamic.initInt(@intCast(svm.committed_pages)));
        try dict.value.dict_type.put(Dynamic.initStr("total_pages"), Dynamic.initInt(@intCast(svm.total_pages)));
    } else {
        try dict.value.dict_type.put(Dynamic.initStr("virtual_size"), Dynamic.initInt(@intCast(buf.size * @sizeOf(f32))));
        try dict.value.dict_type.put(Dynamic.initStr("physical_size"), Dynamic.initInt(@intCast(buf.size * @sizeOf(f32))));
        try dict.value.dict_type.put(Dynamic.initStr("page_size"), Dynamic.initInt(4096));
        try dict.value.dict_type.put(Dynamic.initStr("committed_pages"), Dynamic.initInt(1));
        try dict.value.dict_type.put(Dynamic.initStr("total_pages"), Dynamic.initInt(1));
    }
    return dict;
}

pub fn from_raw_handle(dev_ptr_dyn: Dynamic, size_dyn: Dynamic) anyerror!Dynamic {
    if (dev_ptr_dyn.value != .i64_type or size_dyn.value != .i64_type) return error.TypeError;
    const dev_ptr: u64 = @intCast(@max(0, dev_ptr_dyn.value.i64_type));
    const size: usize = @intCast(@max(0, size_dyn.value.i64_type));

    const host_mem = try std.heap.c_allocator.alloc(f32, size);
    errdefer std.heap.c_allocator.free(host_mem);
    @memset(host_mem, 0.0);

    const buf = try std.heap.c_allocator.create(GpuBuffer);
    buf.* = GpuBuffer{
        .allocator = std.heap.c_allocator,
        .size = size,
        .data = host_mem,
        .dev_ptr = dev_ptr,
        .is_device_allocated = (dev_ptr != 0),
        .is_managed = false,
    };
    return buf.asDynamic();
}

pub fn get_raw_pointer(buf_dyn: Dynamic) anyerror!Dynamic {
    if (buf_dyn.value != .gpu_buffer_type) return error.TypeError;
    const buf: *GpuBuffer = @ptrCast(@alignCast(buf_dyn.value.gpu_buffer_type));
    return Dynamic.initInt(@bitCast(buf.dev_ptr));
}

pub fn sparse_page_map(buf_dyn: Dynamic) anyerror!Dynamic {
    if (buf_dyn.value != .gpu_buffer_type) return error.TypeError;
    const buf: *GpuBuffer = @ptrCast(@alignCast(buf_dyn.value.gpu_buffer_type));
    if (!buf.is_sparse_vm or buf.sparse_vm_ptr == null) return error.NotSparseBuffer;

    const svm: *sparse_vm.SparseVirtualBuffer = @ptrCast(@alignCast(buf.sparse_vm_ptr.?));
    return svm.getPageMap(std.heap.c_allocator);
}

pub fn commit_virtual_range(buf_dyn: Dynamic, start_dyn: Dynamic, count_dyn: Dynamic) anyerror!Dynamic {
    return sparse_vm.sparse_commit(buf_dyn, start_dyn, count_dyn);
}

/// PEP 688 + PEP 3118 zero-copy GPU buffer handoff: export host-mapped byte view as `bytes`/`memoryview`
/// without copying, and ingest contiguous Python buffers (`py_obj_type` PEP 3118 or `bytes_type`) directly.
pub fn as_buffer_view(buf_dyn: Dynamic) anyerror!Dynamic {
    if (buf_dyn.value != .gpu_buffer_type) return error.TypeError;
    const buf: *GpuBuffer = @ptrCast(@alignCast(buf_dyn.value.gpu_buffer_type));
    const view = buf.acquireBufferProtocol();
    return Dynamic{ .value = .{ .bytes_type = view.buf[0..view.len] } };
}

pub fn release_buffer_view(buf_dyn: Dynamic) anyerror!Dynamic {
    if (buf_dyn.value != .gpu_buffer_type) return error.TypeError;
    const buf: *GpuBuffer = @ptrCast(@alignCast(buf_dyn.value.gpu_buffer_type));
    buf.releaseBufferProtocol();
    return Dynamic.initNone();
}

pub fn from_buffer(src_dyn: Dynamic) anyerror!Dynamic {
    const py_abi = @import("datatype/python_abi.zig").sundapyBridge;
    switch (src_dyn.value) {
        .bytes_type => |bytes| {
            const count = bytes.len / @sizeOf(f32);
            const buf = try GpuBuffer.init(std.heap.c_allocator, count);
            if (count > 0) @memcpy(std.mem.sliceAsBytes(buf.data), bytes[0 .. count * @sizeOf(f32)]);
            buf.toDevice();
            return buf.asDynamic();
        },
        .py_obj_type => {
            var view = try py_abi.acquireContiguousView(src_dyn, false);
            defer view.release();
            const raw = view.asBytes() orelse return error.NonContiguousBuffer;
            const count = raw.len / @sizeOf(f32);
            const buf = try GpuBuffer.init(std.heap.c_allocator, count);
            if (count > 0) @memcpy(std.mem.sliceAsBytes(buf.data), raw[0 .. count * @sizeOf(f32)]);
            buf.toDevice();
            return buf.asDynamic();
        },
        .gpu_buffer_type => return src_dyn,
        else => return error.TypeError,
    }
}

test "PEP 688 / PEP 3118 zero-copy GpuBuffer hostByteSlice and acquire/release" {
    const alloc = std.testing.allocator;
    var buf = try GpuBuffer.init(alloc, 4);
    defer buf.deinit();
    buf.data[0] = 1.5;
    buf.data[3] = -4.25;

    var view = buf.acquireBufferProtocol();
    try std.testing.expectEqual(@as(u32, 1), buf.buffer_export_count);
    try std.testing.expectEqual(@as(usize, 16), view.len);
    try std.testing.expectEqual(@as(usize, 4), view.itemsize);
    try std.testing.expectEqual(@intFromPtr(buf.data.ptr), @intFromPtr(view.buf));
    // Zero-copy write-through via byte slice mutates GpuBuffer directly
    const f_ptr: [*]f32 = @ptrCast(@alignCast(view.buf));
    f_ptr[1] = 7.75;
    try std.testing.expectEqual(@as(f32, 7.75), buf.data[1]);
    view.release();
    try std.testing.expectEqual(@as(u32, 0), buf.buffer_export_count);
}
