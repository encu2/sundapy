const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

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
    tc: u8,
    itemsize: usize,
    buffer: std.ArrayList(u8),

    pub fn init(alloc: std.mem.Allocator, tc: u8) ArrayObj {
        _ = alloc;
        return .{
            .tc = tc,
            .itemsize = getItemSize(tc),
            .buffer = std.ArrayList(u8).empty,
        };
    }

    pub fn append(self: *ArrayObj, val_arg: anytype) !void {
        const d = Dynamic.fromAny(val_arg);
        const alloc = std.heap.c_allocator;
        switch (self.tc) {
            'b' => {
                const v: i8 = @truncate(d.toInt());
                try self.buffer.append(alloc, @bitCast(v));
            },
            'B' => {
                const v: u8 = @truncate(@as(u64, @bitCast(d.toInt())));
                try self.buffer.append(alloc, v);
            },
            'h' => {
                const v: i16 = @truncate(d.toInt());
                const bytes = std.mem.asBytes(&v);
                try self.buffer.appendSlice(alloc, bytes);
            },
            'H' => {
                const v: u16 = @truncate(@as(u64, @bitCast(d.toInt())));
                const bytes = std.mem.asBytes(&v);
                try self.buffer.appendSlice(alloc, bytes);
            },
            'i', 'l' => {
                const v: i32 = @truncate(d.toInt());
                const bytes = std.mem.asBytes(&v);
                try self.buffer.appendSlice(alloc, bytes);
            },
            'I', 'L' => {
                const v: u32 = @truncate(@as(u64, @bitCast(d.toInt())));
                const bytes = std.mem.asBytes(&v);
                try self.buffer.appendSlice(alloc, bytes);
            },
            'q' => {
                const v: i64 = d.toInt();
                const bytes = std.mem.asBytes(&v);
                try self.buffer.appendSlice(alloc, bytes);
            },
            'Q' => {
                const v: u64 = @bitCast(d.toInt());
                const bytes = std.mem.asBytes(&v);
                try self.buffer.appendSlice(alloc, bytes);
            },
            'f' => {
                const f: f32 = @floatCast(d.toFloat());
                const bytes = std.mem.asBytes(&f);
                try self.buffer.appendSlice(alloc, bytes);
            },
            'd' => {
                const f: f64 = d.toFloat();
                const bytes = std.mem.asBytes(&f);
                try self.buffer.appendSlice(alloc, bytes);
            },
            else => {
                const v: u8 = @truncate(@as(u64, @bitCast(d.toInt())));
                try self.buffer.append(alloc, v);
            },
        }
    }

    pub fn len(self: *const ArrayObj) usize {
        return if (self.itemsize > 0) self.buffer.items.len / self.itemsize else 0;
    }

    pub fn tolist(self: *const ArrayObj) !Dynamic {
        const alloc = std.heap.c_allocator;
        var list = std.ArrayList(Dynamic).empty;
        const count = self.len();
        try list.ensureTotalCapacity(alloc, count);
        var i: usize = 0;
        while (i < count) : (i += 1) {
            const offset = i * self.itemsize;
            const slice = self.buffer.items[offset .. offset + self.itemsize];
            const elem: Dynamic = switch (self.tc) {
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
            try list.append(alloc, elem);
        }
        return Dynamic.initList(list);
    }

    pub fn tobytes(self: *const ArrayObj) Dynamic {
        const alloc = std.heap.c_allocator;
        return Dynamic{ .value = .{ .bytes_type = alloc.dupe(u8, self.buffer.items) catch "" } };
    }

    pub fn frombytes(self: *ArrayObj, bytes_arg: anytype) !void {
        const d = Dynamic.fromAny(bytes_arg);
        const slice: []const u8 = switch (d.value) {
            .bytes_type => |b| b,
            .str_type => |s| s,
            else => return error.TypeError,
        };
        const alloc = std.heap.c_allocator;
        try self.buffer.appendSlice(alloc, slice);
    }
};

pub fn array(tc_arg: anytype, init_arg: anytype) anyerror!Dynamic {
    const tc_dyn = Dynamic.fromAny(tc_arg);
    const tc_slice: []const u8 = switch (tc_dyn.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => "b",
    };
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    _ = d.setDynamicItem(Dynamic.initStr("typecode"), Dynamic.initStr(tc_slice)) catch {};

    const init_dyn = Dynamic.fromAny(init_arg);
    if (init_dyn.value == .list_type) {
        _ = d.setDynamicItem(Dynamic.initStr("items"), init_dyn) catch {};
    } else {
        const l = std.ArrayList(Dynamic).empty;
        _ = d.setDynamicItem(Dynamic.initStr("items"), Dynamic.initList(l)) catch {};
    }

    return d;
}

fn dyn_array(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    const init_val = if (args.len > 1) args[1] else Dynamic.initNone();
    return array(args[0], init_val);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "array")) return Dynamic{ .value = .{ .func_type_slice = dyn_array } };
    if (std.mem.eql(u8, attr, "typecodes")) return Dynamic.initStr(typecodes);
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
