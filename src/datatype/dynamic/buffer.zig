const std = @import("std");
const Dynamic = @import("../dynamic.zig").Dynamic;
const arena = @import("../arena.zig");
const zig_obj = @import("zig_obj.zig");

pub const BufferSlice = struct {
    ptr: ?[*]u8 = null,
    ro_ptr: ?[*]const u8 = null,
    len: usize = 0,
    readonly: bool = true,
    itemsize: usize = 1,
    format: []const u8 = "B",
    exporter: Dynamic = Dynamic.initNone(),
    exported_view: Dynamic = Dynamic.initNone(),
    has_custom_release: bool = false,

    pub fn constBytes(self: BufferSlice) []const u8 {
        if (self.ptr) |p| return p[0..self.len];
        if (self.ro_ptr) |rp| return rp[0..self.len];
        return "";
    }

    pub fn mutBytes(self: BufferSlice) ?[]u8 {
        if (self.readonly) return null;
        if (self.ptr) |p| return p[0..self.len];
        return null;
    }
};

pub const MemoryView = struct {
    pub const __sundapy_class_name__: []const u8 = "memoryview";
    pub const __sundapy_bases__: []const []const u8 = &.{"Buffer"};

    buf: BufferSlice,
    released: bool = false,
    nbytes: i64 = 0,
    readonly: bool = true,
    itemsize: i64 = 1,
    format: []const u8 = "B",
    ndim: i64 = 1,
    iter_pos: usize = 0,

    pub fn initFromBuffer(b: BufferSlice) MemoryView {
        return .{
            .buf = b,
            .released = false,
            .nbytes = @intCast(b.len),
            .readonly = b.readonly,
            .itemsize = @intCast(b.itemsize),
            .format = b.format,
            .ndim = 1,
            .iter_pos = 0,
        };
    }

    pub fn __len__(self: *const MemoryView) anyerror!i64 {
        if (self.released) return error.ValueError;
        return @intCast(self.buf.len);
    }

    pub fn __bool__(self: *const MemoryView) bool {
        return !self.released and self.buf.len > 0;
    }

    pub fn __enter__(self: *MemoryView) anyerror!Dynamic {
        if (self.released) return error.ValueError;
        return zig_obj.initZigObjPtr(MemoryView, self);
    }

    pub fn __exit__(self: *MemoryView, _: []const Dynamic) anyerror!Dynamic {
        try self.release();
        return Dynamic.initBool(false);
    }

    pub fn release(self: *MemoryView) anyerror!void {
        if (self.released) return;
        self.released = true;
        if (self.buf.has_custom_release) {
            try releaseBuffer(self.buf.exporter, self.buf.exported_view);
        }
        self.buf.ptr = null;
        self.buf.ro_ptr = null;
        self.buf.len = 0;
        self.nbytes = 0;
    }

    pub fn __buffer__(self: *MemoryView, _: Dynamic) anyerror!Dynamic {
        if (self.released) return error.ValueError;
        return zig_obj.initZigObjPtr(MemoryView, self);
    }

    pub fn __release_buffer__(self: *MemoryView, _: Dynamic) anyerror!void {
        _ = self;
    }

    pub fn tobytes(self: *const MemoryView) anyerror!Dynamic {
        if (self.released) return error.ValueError;
        const raw = self.buf.constBytes();
        const copy = try arena.alloc.dupe(u8, raw);
        return .{ .value = .{ .bytes_type = copy } };
    }

    pub fn tolist(self: *const MemoryView) anyerror!Dynamic {
        if (self.released) return error.ValueError;
        const alloc = arena.alloc;
        const raw = self.buf.constBytes();
        var list = std.ArrayList(Dynamic).empty;
        errdefer list.deinit(alloc);
        for (raw) |b| try list.append(alloc, Dynamic.initInt(b));
        return Dynamic.initListWith(alloc, list);
    }

    pub fn __getitem__(self: *const MemoryView, key: Dynamic) anyerror!Dynamic {
        if (self.released) return error.ValueError;
        const raw = self.buf.constBytes();
        const n: i64 = @intCast(raw.len);
        var idx = key.toInt();
        if (idx < 0) idx += n;
        if (idx < 0 or idx >= n) return error.IndexError;
        return Dynamic.initInt(raw[@intCast(idx)]);
    }

    pub fn __setitem__(self: *MemoryView, key: Dynamic, val: Dynamic) anyerror!void {
        if (self.released) return error.ValueError;
        const mut = self.buf.mutBytes() orelse return error.TypeError;
        const n: i64 = @intCast(mut.len);
        var idx = key.toInt();
        if (idx < 0) idx += n;
        if (idx < 0 or idx >= n) return error.IndexError;
        const iv = val.toInt();
        if (iv < 0 or iv > 255) return error.ValueError;
        mut[@intCast(idx)] = @intCast(iv);
    }

    pub fn getSlice(self: *const MemoryView, start_d: Dynamic, stop_d: Dynamic, step_d: Dynamic) anyerror!Dynamic {
        if (self.released) return error.ValueError;
        const raw = self.buf.constBytes();
        const len_i: i64 = @intCast(raw.len);
        const step: i64 = if (step_d.value == .i64_type) step_d.value.i64_type else 1;
        if (step != 1) return error.ValueError;
        var s: i64 = if (start_d.value == .i64_type) start_d.value.i64_type else 0;
        var e: i64 = if (stop_d.value == .i64_type) stop_d.value.i64_type else len_i;
        if (s < 0) s += len_i;
        if (e < 0) e += len_i;
        s = @max(0, @min(len_i, s));
        e = @max(s, @min(len_i, e));
        const us: usize = @intCast(s);
        const ue: usize = @intCast(e);
        const sub = BufferSlice{
            .ptr = if (self.buf.ptr) |p| p + us else null,
            .ro_ptr = if (self.buf.ro_ptr) |rp| rp + us else null,
            .len = ue - us,
            .readonly = self.buf.readonly,
            .itemsize = self.buf.itemsize,
            .format = self.buf.format,
        };
        const mv = try arena.alloc.create(MemoryView);
        mv.* = MemoryView.initFromBuffer(sub);
        return zig_obj.initZigObjPtr(MemoryView, mv);
    }

    pub fn setSlice(self: *MemoryView, start_d: Dynamic, stop_d: Dynamic, step_d: Dynamic, val: Dynamic) anyerror!void {
        if (self.released) return error.ValueError;
        const mut = self.buf.mutBytes() orelse return error.TypeError;
        const len_i: i64 = @intCast(mut.len);
        const step: i64 = if (step_d.value == .i64_type) step_d.value.i64_type else 1;
        if (step != 1) return error.ValueError;
        var s: i64 = if (start_d.value == .i64_type) start_d.value.i64_type else 0;
        var e: i64 = if (stop_d.value == .i64_type) stop_d.value.i64_type else len_i;
        if (s < 0) s += len_i;
        if (e < 0) e += len_i;
        s = @max(0, @min(len_i, s));
        e = @max(s, @min(len_i, e));
        const us: usize = @intCast(s);
        const ue: usize = @intCast(e);
        const src_bytes = extractRawBytes(val) orelse return error.TypeError;
        if (src_bytes.len != ue - us) return error.ValueError;
        @memcpy(mut[us..ue], src_bytes);
    }

    pub fn __iter__(self: *MemoryView) anyerror!Dynamic {
        if (self.released) return error.ValueError;
        self.iter_pos = 0;
        return zig_obj.initZigObjPtr(MemoryView, self);
    }

    pub fn __next__(self: *MemoryView) anyerror!Dynamic {
        if (self.released) return error.ValueError;
        const raw = self.buf.constBytes();
        if (self.iter_pos >= raw.len) return error.StopIteration;
        const b = raw[self.iter_pos];
        self.iter_pos += 1;
        return Dynamic.initInt(b);
    }

    pub fn __eq__(self: *const MemoryView, other: Dynamic) anyerror!Dynamic {
        if (self.released) return Dynamic.initBool(false);
        const raw = self.buf.constBytes();
        if (extractRawBytes(other)) |ob| return Dynamic.initBool(std.mem.eql(u8, raw, ob));
        return Dynamic.initBool(false);
    }

    pub fn __repr__(self: *const MemoryView) anyerror!Dynamic {
        const s = try std.fmt.allocPrint(arena.alloc, "<memory at 0x{x}>", .{@intFromPtr(self)});
        return Dynamic.initStr(s);
    }
};

pub fn asMemoryView(d: Dynamic) ?*MemoryView {
    if (d.value != .zig_obj_type) return null;
    const zo = d.value.zig_obj_type;
    if (!std.mem.eql(u8, zo.vtable.class_name, "memoryview")) return null;
    return @ptrCast(@alignCast(zo.ptr));
}

pub fn extractRawBytes(d: Dynamic) ?[]const u8 {
    switch (d.value) {
        .bytes_type => |b| return b,
        .bytearray_type => |ba| return ba.list.items,
        .str_type => |s| return s,
        .zig_obj_type => {
            if (asMemoryView(d)) |mv| {
                if (mv.released) return null;
                return mv.buf.constBytes();
            }
            return null;
        },
        .dict_type => |dict| {
            if (dict.get(Dynamic.initStr("_raw_buf_ptr"))) |ptr_d| {
                if (dict.get(Dynamic.initStr("_raw_buf_len"))) |len_d| {
                    const addr: usize = @intCast(@as(u64, @bitCast(ptr_d.toInt())));
                    const n: usize = @intCast(@max(0, len_d.toInt()));
                    if (addr != 0) {
                        const p: [*]const u8 = @ptrFromInt(addr);
                        return p[0..n];
                    }
                }
            }
            return null;
        },
        else => return null,
    }
}

pub fn isBufferObject(d: Dynamic) bool {
    switch (d.value) {
        .bytes_type, .bytearray_type, .gpu_buffer_type => return true,
        .zig_obj_type => |zo| {
            if (std.mem.eql(u8, zo.vtable.class_name, "memoryview")) return true;
            if (zo.vtable.has_buffer) return true;
            return false;
        },
        .dict_type => |dict| {
            if (dict.get(Dynamic.initStr("__buffer__")) != null) return true;
            if (dict.get(Dynamic.initStr("_raw_buf_ptr")) != null) return true;
            return false;
        },
        else => return false,
    }
}

pub fn getBuffer(obj: Dynamic, flags: i64) anyerror!BufferSlice {
    switch (obj.value) {
        .bytes_type => |b| return .{
            .ro_ptr = b.ptr,
            .len = b.len,
            .readonly = true,
        },
        .bytearray_type => |ba| return .{
            .ptr = ba.list.items.ptr,
            .ro_ptr = ba.list.items.ptr,
            .len = ba.list.items.len,
            .readonly = false,
        },
        .zig_obj_type => |zo| {
            if (asMemoryView(obj)) |mv| {
                if (mv.released) return error.ValueError;
                return mv.buf;
            }
            if (zo.vtable.buffer_fn) |bf| {
                const exported = try bf(zo.ptr, Dynamic.initInt(flags));
                var inner = try getBuffer(exported, flags);
                inner.exporter = obj;
                inner.exported_view = exported;
                inner.has_custom_release = zo.vtable.release_buffer_fn != null;
                return inner;
            }
            return error.TypeError;
        },
        .dict_type => |dict| {
            if (dict.get(Dynamic.initStr("__buffer__"))) |bf| {
                const exported = try bf.builtin_call(arena.alloc, &[_]Dynamic{ obj, Dynamic.initInt(flags) }, null);
                var inner = try getBuffer(exported, flags);
                inner.exporter = obj;
                inner.exported_view = exported;
                inner.has_custom_release = dict.get(Dynamic.initStr("__release_buffer__")) != null;
                return inner;
            }
            if (dict.get(Dynamic.initStr("_raw_buf_ptr"))) |ptr_d| {
                if (dict.get(Dynamic.initStr("_raw_buf_len"))) |len_d| {
                    const addr: usize = @intCast(@as(u64, @bitCast(ptr_d.toInt())));
                    const n: usize = @intCast(@max(0, len_d.toInt()));
                    const ro = if (dict.get(Dynamic.initStr("_raw_buf_ro"))) |r| r.toBool() else false;
                    if (addr != 0 or n == 0) {
                        const p: ?[*]u8 = if (addr != 0) @ptrFromInt(addr) else null;
                        return .{
                            .ptr = if (!ro) p else null,
                            .ro_ptr = p,
                            .len = n,
                            .readonly = ro,
                        };
                    }
                }
            }
            return error.TypeError;
        },
        else => return error.TypeError,
    }
}

pub fn releaseBuffer(exporter: Dynamic, view: Dynamic) anyerror!void {
    switch (exporter.value) {
        .zig_obj_type => |zo| {
            if (zo.vtable.release_buffer_fn) |rf| {
                try rf(zo.ptr, view);
            }
        },
        .dict_type => |dict| {
            if (dict.get(Dynamic.initStr("__release_buffer__"))) |rf| {
                _ = try rf.builtin_call(arena.alloc, &[_]Dynamic{ exporter, view }, null);
            }
        },
        else => {},
    }
}

pub fn tryBuiltinMemoryview(alloc: std.mem.Allocator, args: []const Dynamic) anyerror!Dynamic {
    if (args.len < 1) return error.TypeError;
    const b = try getBuffer(args[0], 0);
    const mv = try alloc.create(MemoryView);
    mv.* = MemoryView.initFromBuffer(b);
    return zig_obj.initZigObjPtr(MemoryView, mv);
}

pub fn builtin_memoryview(alloc: std.mem.Allocator, args: []const Dynamic) Dynamic {
    return tryBuiltinMemoryview(alloc, args) catch Dynamic.initNone();
}
