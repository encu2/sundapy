const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;
const arena = @import("datatype/arena.zig");
const zig_obj = @import("datatype/dynamic/zig_obj.zig");
const buffer_mod = @import("datatype/dynamic/buffer.zig");

pub const typecodes = "bBuhHiIlLqQfd";

fn getItemSize(tc: u8) usize {
    return switch (tc) {
        'b', 'B', 'c' => 1,
        'u', 'h', 'H' => 2,
        'i', 'I', 'l', 'L' => 4,
        'q', 'Q' => 8,
        'f' => 4,
        'd' => 8,
        else => 1,
    };
}

pub const ArrayObj = struct {
    pub const __sundapy_class_name__: []const u8 = "array";
    pub const __sundapy_bases__: []const []const u8 = &.{"Buffer"};

    tc: u8,
    typecode: []const u8,
    itemsize: usize,
    alloc: std.mem.Allocator,
    buffer: std.ArrayList(u8),

    pub fn init(alloc: std.mem.Allocator, tc_slice: []const u8) ArrayObj {
        const tc: u8 = if (tc_slice.len > 0) tc_slice[0] else 'B';
        return .{
            .tc = tc,
            .typecode = if (tc_slice.len > 0) tc_slice else "B",
            .itemsize = getItemSize(tc),
            .alloc = alloc,
            .buffer = .empty,
        };
    }

    pub fn deinit(self: *ArrayObj) void {
        self.buffer.deinit(self.alloc);
    }

    pub fn append(self: *ArrayObj, val_arg: anytype) !void {
        const d = Dynamic.fromAny(val_arg);
        var buf: [8]u8 = undefined;
        switch (self.tc) {
            'b' => try self.buffer.append(self.alloc, @bitCast(@as(i8, @truncate(d.toInt())))),
            'B' => try self.buffer.append(self.alloc, @truncate(@as(u64, @bitCast(d.toInt())))),
            'h' => {
                std.mem.writeInt(i16, buf[0..2], @truncate(d.toInt()), .little);
                try self.buffer.appendSlice(self.alloc, buf[0..2]);
            },
            'H' => {
                std.mem.writeInt(u16, buf[0..2], @truncate(@as(u64, @bitCast(d.toInt()))), .little);
                try self.buffer.appendSlice(self.alloc, buf[0..2]);
            },
            'i', 'l' => {
                std.mem.writeInt(i32, buf[0..4], @truncate(d.toInt()), .little);
                try self.buffer.appendSlice(self.alloc, buf[0..4]);
            },
            'I', 'L' => {
                std.mem.writeInt(u32, buf[0..4], @truncate(@as(u64, @bitCast(d.toInt()))), .little);
                try self.buffer.appendSlice(self.alloc, buf[0..4]);
            },
            'q' => {
                std.mem.writeInt(i64, buf[0..8], d.toInt(), .little);
                try self.buffer.appendSlice(self.alloc, buf[0..8]);
            },
            'Q' => {
                std.mem.writeInt(u64, buf[0..8], @bitCast(d.toInt()), .little);
                try self.buffer.appendSlice(self.alloc, buf[0..8]);
            },
            'f' => {
                const f: f32 = @floatCast(d.toFloat());
                std.mem.writeInt(u32, buf[0..4], @bitCast(f), .little);
                try self.buffer.appendSlice(self.alloc, buf[0..4]);
            },
            'd' => {
                std.mem.writeInt(u64, buf[0..8], @bitCast(d.toFloat()), .little);
                try self.buffer.appendSlice(self.alloc, buf[0..8]);
            },
            else => try self.buffer.append(self.alloc, @truncate(@as(u64, @bitCast(d.toInt())))),
        }
    }

    pub fn len(self: *const ArrayObj) usize {
        return if (self.itemsize > 0) self.buffer.items.len / self.itemsize else 0;
    }

    pub fn __len__(self: *const ArrayObj) i64 {
        return @intCast(self.len());
    }

    pub fn __getitem__(self: *const ArrayObj, key: Dynamic) anyerror!Dynamic {
        const count = self.len();
        const n: i64 = @intCast(count);
        var idx = key.toInt();
        if (idx < 0) idx += n;
        if (idx < 0 or idx >= n) return error.IndexError;
        const offset = @as(usize, @intCast(idx)) * self.itemsize;
        const slice = self.buffer.items[offset .. offset + self.itemsize];
        return switch (self.tc) {
            'b' => Dynamic.initInt(@as(i8, @bitCast(slice[0]))),
            'B' => Dynamic.initInt(slice[0]),
            'h' => Dynamic.initInt(std.mem.readInt(i16, slice[0..2], .little)),
            'H' => Dynamic.initInt(std.mem.readInt(u16, slice[0..2], .little)),
            'i', 'l' => Dynamic.initInt(std.mem.readInt(i32, slice[0..4], .little)),
            'I', 'L' => Dynamic.initInt(std.mem.readInt(u32, slice[0..4], .little)),
            'q' => Dynamic.initInt(std.mem.readInt(i64, slice[0..8], .little)),
            'Q' => Dynamic.initInt(@bitCast(std.mem.readInt(u64, slice[0..8], .little))),
            'f' => Dynamic.initFloat(@floatCast(@as(f32, @bitCast(std.mem.readInt(u32, slice[0..4], .little))))),
            'd' => Dynamic.initFloat(@as(f64, @bitCast(std.mem.readInt(u64, slice[0..8], .little)))),
            else => Dynamic.initInt(slice[0]),
        };
    }

    pub fn __setitem__(self: *ArrayObj, key: Dynamic, val: Dynamic) anyerror!void {
        const count = self.len();
        const n: i64 = @intCast(count);
        var idx = key.toInt();
        if (idx < 0) idx += n;
        if (idx < 0 or idx >= n) return error.IndexError;
        const offset = @as(usize, @intCast(idx)) * self.itemsize;
        const slice = self.buffer.items[offset .. offset + self.itemsize];
        switch (self.tc) {
            'b' => slice[0] = @bitCast(@as(i8, @truncate(val.toInt()))),
            'B' => slice[0] = @truncate(@as(u64, @bitCast(val.toInt()))),
            'h' => std.mem.writeInt(i16, slice[0..2], @truncate(val.toInt()), .little),
            'H' => std.mem.writeInt(u16, slice[0..2], @truncate(@as(u64, @bitCast(val.toInt()))), .little),
            'i', 'l' => std.mem.writeInt(i32, slice[0..4], @truncate(val.toInt()), .little),
            'I', 'L' => std.mem.writeInt(u32, slice[0..4], @truncate(@as(u64, @bitCast(val.toInt()))), .little),
            'q' => std.mem.writeInt(i64, slice[0..8], val.toInt(), .little),
            'Q' => std.mem.writeInt(u64, slice[0..8], @bitCast(val.toInt()), .little),
            'f' => std.mem.writeInt(u32, slice[0..4], @bitCast(@as(f32, @floatCast(val.toFloat()))), .little),
            'd' => std.mem.writeInt(u64, slice[0..8], @bitCast(val.toFloat()), .little),
            else => slice[0] = @truncate(@as(u64, @bitCast(val.toInt()))),
        }
    }

    pub fn __buffer__(self: *ArrayObj, _: Dynamic) anyerror!Dynamic {
        const mv = try arena.alloc.create(buffer_mod.MemoryView);
        mv.* = buffer_mod.MemoryView.initFromBuffer(.{
            .ptr = self.buffer.items.ptr,
            .ro_ptr = self.buffer.items.ptr,
            .len = self.buffer.items.len,
            .readonly = false,
            .itemsize = self.itemsize,
            .format = self.typecode,
        });
        return zig_obj.initZigObjPtr(buffer_mod.MemoryView, mv);
    }

    pub fn __release_buffer__(_: *ArrayObj, _: Dynamic) anyerror!void {}

    pub fn tolist(self: *const ArrayObj) !Dynamic {
        const alloc = arena.alloc;
        var list = std.ArrayList(Dynamic).empty;
        errdefer list.deinit(alloc);
        const count = self.len();
        try list.ensureTotalCapacity(alloc, count);
        var i: usize = 0;
        while (i < count) : (i += 1) {
            try list.append(alloc, try self.__getitem__(Dynamic.initInt(@intCast(i))));
        }
        return Dynamic.initListWith(alloc, list);
    }

    pub fn tobytes(self: *const ArrayObj) anyerror!Dynamic {
        return .{ .value = .{ .bytes_type = try arena.alloc.dupe(u8, self.buffer.items) } };
    }

    pub fn frombytes(self: *ArrayObj, bytes_arg: anytype) !void {
        const d = Dynamic.fromAny(bytes_arg);
        const slice = buffer_mod.extractRawBytes(d) orelse return error.TypeError;
        try self.buffer.appendSlice(self.alloc, slice);
    }
};

pub fn array(tc_arg: anytype, init_arg: anytype) anyerror!Dynamic {
    const tc_dyn = Dynamic.fromAny(tc_arg);
    const tc_slice: []const u8 = switch (tc_dyn.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => "B",
    };
    const alloc = arena.alloc;
    const obj = try alloc.create(ArrayObj);
    errdefer alloc.destroy(obj);
    obj.* = ArrayObj.init(alloc, tc_slice);
    errdefer obj.deinit();

    const init_dyn = Dynamic.fromAny(init_arg);
    switch (init_dyn.value) {
        .none_type => {},
        .bytes_type => |b| try obj.buffer.appendSlice(alloc, b),
        .bytearray_type => |ba| try obj.buffer.appendSlice(alloc, ba.list.items),
        .list_type => |l| for (l.items.items) |it| try obj.append(it),
        .tuple_type => |t| for (t.items) |it| try obj.append(it),
        else => {},
    }
    return zig_obj.initZigObjPtr(ArrayObj, obj);
}

fn dyn_array(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    const init_val = if (args.len > 1) args[1] else Dynamic.initNone();
    return array(args[0], init_val);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "array")) return .{ .value = .{ .func_type_slice = dyn_array } };
    if (std.mem.eql(u8, attr, "typecodes")) return Dynamic.initStr(typecodes);
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
