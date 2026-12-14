const std = @import("std");
const sym = @import("symbols.zig");
const cache = @import("cache.zig");

pub const Py_buffer = sym.Py_buffer;

pub const PyBUF_SIMPLE: c_int = 0;
pub const PyBUF_WRITABLE: c_int = 0x0001;
pub const PyBUF_FORMAT: c_int = 0x0004;
pub const PyBUF_ND: c_int = 0x0008;
pub const PyBUF_STRIDES: c_int = 0x0018;
pub const PyBUF_C_CONTIGUOUS: c_int = 0x0038;
pub const PyBUF_F_CONTIGUOUS: c_int = 0x0058;
pub const PyBUF_ANY_CONTIGUOUS: c_int = 0x0098;
pub const PyBUF_INDIRECT: c_int = 0x0118;
pub const PyBUF_CONTIG: c_int = 0x0009;
pub const PyBUF_CONTIG_RO: c_int = 0x0008;
pub const PyBUF_RECORDS_RO: c_int = 0x001c;
pub const PyBUF_FULL_RO: c_int = 0x011c;

pub const BufferView = struct {
    raw: Py_buffer = .{},
    active: bool = false,

    pub fn release(self: *BufferView) void {
        if (!self.active) return;
        self.active = false;
        const rel_fn = sym.fn_PyBuffer_Release orelse return;
        const gs = cache.gilEnter();
        defer cache.gilExit(gs);
        rel_fn(&self.raw);
    }

    pub fn deinit(self: *BufferView) void {
        self.release();
    }

    pub fn byteLen(self: *const BufferView) usize {
        if (!self.active or self.raw.len <= 0) return 0;
        return @intCast(self.raw.len);
    }

    pub fn isReadonly(self: *const BufferView) bool {
        return self.raw.readonly != 0;
    }

    pub fn ndim(self: *const BufferView) usize {
        if (self.raw.ndim <= 0) return 0;
        return @intCast(self.raw.ndim);
    }

    pub fn itemsize(self: *const BufferView) usize {
        if (self.raw.itemsize <= 0) return 0;
        return @intCast(self.raw.itemsize);
    }

    pub fn formatStr(self: *const BufferView) ?[]const u8 {
        const fmt = self.raw.format orelse return null;
        return std.mem.span(fmt);
    }

    pub fn shapeSlice(self: *const BufferView) []const isize {
        if (self.raw.ndim <= 0) return &.{};
        const s = self.raw.shape orelse return &.{};
        return s[0..@intCast(self.raw.ndim)];
    }

    pub fn stridesSlice(self: *const BufferView) []const isize {
        if (self.raw.ndim <= 0) return &.{};
        const s = self.raw.strides orelse return &.{};
        return s[0..@intCast(self.raw.ndim)];
    }

    pub fn isContiguous(self: *const BufferView, order: u8) bool {
        if (!self.active) return false;
        if (sym.fn_PyBuffer_IsContiguous) |contig_fn| {
            return contig_fn(&self.raw, order) != 0;
        }
        if (self.raw.ndim <= 0) return true;
        if (self.raw.ndim == 1) {
            const st = self.stridesSlice();
            return st.len == 0 or st[0] == self.raw.itemsize;
        }
        return false;
    }

    pub fn asBytes(self: *const BufferView) ?[]const u8 {
        if (!self.active) return null;
        const n = self.byteLen();
        if (n == 0) return &.{};
        if (!self.isContiguous('C') and !self.isContiguous('F')) return null;
        const ptr: [*]const u8 = @ptrCast(self.raw.buf orelse return null);
        return ptr[0..n];
    }

    pub fn asMutableBytes(self: *const BufferView) ?[]u8 {
        if (!self.active or self.isReadonly()) return null;
        const n = self.byteLen();
        if (n == 0) return &.{};
        if (!self.isContiguous('C') and !self.isContiguous('F')) return null;
        const ptr: [*]u8 = @ptrCast(self.raw.buf orelse return null);
        return ptr[0..n];
    }
};

pub fn hasBufferProtocol() bool {
    return sym.fn_PyObject_CheckBuffer != null and
        sym.fn_PyObject_GetBuffer != null and
        sym.fn_PyBuffer_Release != null;
}

pub fn checkBufferRaw(py_obj: *anyopaque) bool {
    const chk_fn = sym.fn_PyObject_CheckBuffer orelse return false;
    const gs = cache.gilEnter();
    defer cache.gilExit(gs);
    return chk_fn(py_obj) == 1;
}

pub fn acquireBufferRaw(py_obj: *anyopaque, flags: c_int) !BufferView {
    const get_fn = sym.fn_PyObject_GetBuffer orelse return error.UnsupportedOperation;
    if (sym.fn_PyBuffer_Release == null) return error.UnsupportedOperation;

    const gs = cache.gilEnter();
    defer cache.gilExit(gs);

    var raw: Py_buffer = .{};
    if (get_fn(py_obj, &raw, flags) != 0) {
        sym.fn_PyErr_Clear();
        return error.BufferProtocolError;
    }
    return .{ .raw = raw, .active = true };
}

pub fn acquireContiguousRaw(py_obj: *anyopaque, writable: bool) !BufferView {
    const flags: c_int = (if (writable) PyBUF_WRITABLE else 0) | PyBUF_ANY_CONTIGUOUS | PyBUF_FORMAT;
    var view = try acquireBufferRaw(py_obj, flags);
    if (!view.isContiguous('C') and !view.isContiguous('F')) {
        view.release();
        return error.NonContiguousBuffer;
    }
    return view;
}

pub fn copyContiguousBytesRaw(allocator: std.mem.Allocator, py_obj: *anyopaque) ![]u8 {
    var view = try acquireBufferRaw(py_obj, PyBUF_FULL_RO);
    defer view.release();

    const n = view.byteLen();
    const out = try allocator.alloc(u8, n);
    errdefer allocator.free(out);
    if (n == 0) return out;

    if (view.isContiguous('C')) {
        if (view.raw.buf) |src_ptr| {
            const src: [*]const u8 = @ptrCast(src_ptr);
            @memcpy(out, src[0..n]);
            return out;
        }
    }

    const to_contig = sym.fn_PyBuffer_ToContiguous orelse return error.NonContiguousBuffer;
    const gs = cache.gilEnter();
    defer cache.gilExit(gs);
    if (to_contig(out.ptr, &view.raw, @intCast(n), 'C') != 0) {
        sym.fn_PyErr_Clear();
        return error.BufferProtocolError;
    }
    return out;
}

test "PEP 3118 Py_buffer ABI layout and BufferView safety" {
    const expected_size: usize = if (@sizeOf(usize) == 8) 80 else 44;
    try std.testing.expectEqual(expected_size, @sizeOf(Py_buffer));
    try std.testing.expectEqual(@as(usize, 0), @offsetOf(Py_buffer, "buf"));
    try std.testing.expectEqual(@sizeOf(usize), @offsetOf(Py_buffer, "obj"));
    try std.testing.expectEqual(@sizeOf(usize) * 2, @offsetOf(Py_buffer, "len"));
    try std.testing.expectEqual(@sizeOf(usize) * 3, @offsetOf(Py_buffer, "itemsize"));
    try std.testing.expectEqual(@sizeOf(usize) * 4, @offsetOf(Py_buffer, "readonly"));

    var bytes = [_]u8{ 10, 20, 30, 40 };
    var shape = [_]isize{4};
    var strides = [_]isize{1};
    var view = BufferView{
        .raw = .{
            .buf = @ptrCast(&bytes),
            .len = 4,
            .itemsize = 1,
            .readonly = 0,
            .ndim = 1,
            .shape = &shape,
            .strides = &strides,
        },
        .active = true,
    };
    try std.testing.expect(view.isContiguous('C'));
    try std.testing.expectEqualSlices(u8, &bytes, view.asBytes().?);
    const mut_slice = view.asMutableBytes().?;
    mut_slice[1] = 99;
    try std.testing.expectEqual(@as(u8, 99), bytes[1]);
    view.release();
    try std.testing.expect(!view.active);
    try std.testing.expect(view.asBytes() == null);
}
