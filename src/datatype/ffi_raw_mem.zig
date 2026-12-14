const std = @import("std");
const Dynamic = @import("dynamic.zig").Dynamic;
const types = @import("ffi_types.zig");

extern "c" fn malloc(size: usize) ?*anyopaque;
extern "c" fn free(ptr: ?*anyopaque) void;

pub fn rawAlloc(bytes: usize) ?*anyopaque {
    return malloc(bytes);
}

pub fn rawFree(ptr: ?*anyopaque) void {
    if (ptr) |p| free(p);
}

pub fn rawMemcpy(dst: *anyopaque, src: *anyopaque, size: usize) void {
    const d: [*]u8 = @ptrCast(dst);
    const s: [*]const u8 = @ptrCast(src);
    @memcpy(d[0..size], s[0..size]);
}

pub fn makeCString(allocator: std.mem.Allocator, s: []const u8) ![*:0]const u8 {
    const buf = try allocator.allocSentinel(u8, s.len, 0);
    @memcpy(buf[0..s.len], s);
    return buf.ptr;
}

pub fn readMemory(ptr: *anyopaque, type_id: u8) Dynamic {
    switch (type_id) {
        types.TYPE_I8 => {
            const p: *const i8 = @ptrCast(ptr);
            return Dynamic.initInt(@as(i64, p.*));
        },
        types.TYPE_I16 => {
            const p: *align(1) const i16 = @ptrCast(ptr);
            return Dynamic.initInt(@as(i64, p.*));
        },
        types.TYPE_I32 => {
            const p: *align(1) const i32 = @ptrCast(ptr);
            return Dynamic.initInt(@as(i64, p.*));
        },
        types.TYPE_I64 => {
            const p: *align(1) const i64 = @ptrCast(ptr);
            return Dynamic.initInt(p.*);
        },
        types.TYPE_U8 => {
            const p: *const u8 = @ptrCast(ptr);
            return Dynamic.initInt(@as(i64, p.*));
        },
        types.TYPE_U16 => {
            const p: *align(1) const u16 = @ptrCast(ptr);
            return Dynamic.initInt(@as(i64, p.*));
        },
        types.TYPE_U32 => {
            const p: *align(1) const u32 = @ptrCast(ptr);
            return Dynamic.initInt(@as(i64, p.*));
        },
        types.TYPE_U64 => {
            const p: *align(1) const u64 = @ptrCast(ptr);
            return Dynamic.initInt(@as(i64, @bitCast(p.*)));
        },
        types.TYPE_F32 => {
            const p: *align(1) const f32 = @ptrCast(ptr);
            return Dynamic.initFloat(@as(f64, p.*));
        },
        types.TYPE_F64 => {
            const p: *align(1) const f64 = @ptrCast(ptr);
            return Dynamic.initFloat(p.*);
        },
        types.TYPE_BOOL => {
            const p: *const bool = @ptrCast(ptr);
            return Dynamic.initBool(p.*);
        },
        types.TYPE_C_STR => {
            const p: *align(1) const ?[*:0]const u8 = @ptrCast(ptr);
            const cs = p.* orelse return Dynamic.initNone();
            return Dynamic.initStr(std.mem.span(cs));
        },
        types.TYPE_PTR => {
            const p: *align(1) const ?*anyopaque = @ptrCast(ptr);
            const inner = p.* orelse return Dynamic.initInt(0);
            return Dynamic.initInt(@as(i64, @intCast(@intFromPtr(inner))));
        },
        else => return Dynamic.initNone(),
    }
}

pub fn writeMemory(ptr: *anyopaque, type_id: u8, val: Dynamic) void {
    const iv = val.asInt();
    const uv: u64 = @bitCast(iv);
    switch (type_id) {
        types.TYPE_I8 => {
            const p: *i8 = @ptrCast(ptr);
            p.* = @truncate(iv);
        },
        types.TYPE_I16 => {
            const p: *align(1) i16 = @ptrCast(ptr);
            p.* = @truncate(iv);
        },
        types.TYPE_I32 => {
            const p: *align(1) i32 = @ptrCast(ptr);
            p.* = @truncate(iv);
        },
        types.TYPE_I64 => {
            const p: *align(1) i64 = @ptrCast(ptr);
            p.* = iv;
        },
        types.TYPE_U8 => {
            const p: *u8 = @ptrCast(ptr);
            p.* = @truncate(uv);
        },
        types.TYPE_U16 => {
            const p: *align(1) u16 = @ptrCast(ptr);
            p.* = @truncate(uv);
        },
        types.TYPE_U32 => {
            const p: *align(1) u32 = @ptrCast(ptr);
            p.* = @truncate(uv);
        },
        types.TYPE_U64 => {
            const p: *align(1) u64 = @ptrCast(ptr);
            p.* = uv;
        },
        types.TYPE_F32 => {
            const p: *align(1) f32 = @ptrCast(ptr);
            p.* = @floatCast(val.asFloat());
        },
        types.TYPE_F64 => {
            const p: *align(1) f64 = @ptrCast(ptr);
            p.* = val.asFloat();
        },
        types.TYPE_BOOL => {
            const p: *bool = @ptrCast(ptr);
            p.* = val.toBool();
        },
        types.TYPE_PTR => {
            const p: *align(1) ?*anyopaque = @ptrCast(ptr);
            const addr: usize = @truncate(uv);
            p.* = if (addr == 0) null else @ptrFromInt(addr);
        },
        else => {},
    }
}
