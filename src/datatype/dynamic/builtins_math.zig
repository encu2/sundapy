const std = @import("std");
const Dynamic = @import("../dynamic.zig").Dynamic;
const arena = @import("../arena.zig");

pub fn builtin_min(args: []const Dynamic) Dynamic {
    if (args.len == 0) {
        std.debug.panic("TypeError: min expected at least 1 argument, got 0\n", .{});
    }
    if (args.len == 1) {
        const self = args[0];
        if (self.value == .list_type) {
            const items = self.value.list_type.items.items;
            if (items.len == 0) std.debug.panic("ValueError: min() arg is an empty sequence\n", .{});
            var m = items[0];
            for (items[1..]) |it| {
                if (it.lt(m).value.bool_type) m = it;
            }
            return m;
        } else if (self.value == .tuple_type) {
            const items = self.value.tuple_type.items;
            if (items.len == 0) std.debug.panic("ValueError: min() arg is an empty sequence\n", .{});
            var m = items[0];
            for (items[1..]) |it| {
                if (it.lt(m).value.bool_type) m = it;
            }
            return m;
        }
        std.debug.panic("TypeError: min() arg is not iterable\n", .{});
        unreachable;
    }
    var m = args[0];
    for (args[1..]) |it| {
        if (it.lt(m).value.bool_type) m = it;
    }
    return m;
}

pub fn builtin_max(args: []const Dynamic) Dynamic {
    if (args.len == 0) {
        std.debug.panic("TypeError: max expected at least 1 argument, got 0\n", .{});
    }
    if (args.len == 1) {
        const self = args[0];
        if (self.value == .list_type) {
            const items = self.value.list_type.items.items;
            if (items.len == 0) std.debug.panic("ValueError: max() arg is an empty sequence\n", .{});
            var m = items[0];
            for (items[1..]) |it| {
                if (it.gt(m).value.bool_type) m = it;
            }
            return m;
        } else if (self.value == .tuple_type) {
            const items = self.value.tuple_type.items;
            if (items.len == 0) std.debug.panic("ValueError: max() arg is an empty sequence\n", .{});
            var m = items[0];
            for (items[1..]) |it| {
                if (it.gt(m).value.bool_type) m = it;
            }
            return m;
        }
        std.debug.panic("TypeError: max() arg is not iterable\n", .{});
        unreachable;
    }
    var m = args[0];
    for (args[1..]) |it| {
        if (it.gt(m).value.bool_type) m = it;
    }
    return m;
}

pub fn builtin_sum(self: Dynamic) !Dynamic {
    if (self.value == .list_type) {
        const items = self.value.list_type.items.items;
        var sum = Dynamic.initInt(0);
        for (items) |it| {
            sum = try sum.add(it);
        }
        return sum;
    }
    return error.TypeError;
}

pub fn builtin_abs(self: Dynamic) Dynamic {
    switch (self.value) {
        .i64_type => |i| return if (i == std.math.minInt(i64)) .{ .value = .{ .i128_type = -@as(i128, i) } } else Dynamic.initInt(if (i < 0) -i else i),
        .float_type => |f| return Dynamic.initFloat(@abs(f)),
        .bool_type => |b| return Dynamic.initInt(if (b) 1 else 0),
        else => {
            if (@import("../numeric/int.zig").asWideInt(self)) |w| {
                return @import("../numeric/int.zig").fromWideInt(if (w < 0) -w else w);
            }
            std.debug.panic("TypeError: bad operand type for abs()\n", .{});
        },
    }
}

pub fn builtin_round(self: Dynamic) Dynamic {
    switch (self.value) {
        .i8_type, .i16_type, .i32_type, .i64_type, .i128_type, .u8_type, .u16_type, .u32_type, .u64_type, .u128_type, .wide_int_type => return self,
        .bool_type => |b| return Dynamic.initInt(if (b) 1 else 0),
        .float_type => |f| {
            const rf = @round(f);
            if (std.math.isNan(rf) or std.math.isInf(rf) or rf < -9223372036854775808.0 or rf >= 9223372036854775808.0) {
                std.debug.panic("OverflowError: cannot convert float to integer\n", .{});
            }
            return Dynamic.initInt(@intFromFloat(rf));
        },
        else => std.debug.panic("TypeError: type doesn't define __round__ method\n", .{}),
    }
}

pub fn builtin_divmod(self: Dynamic, other: Dynamic) !Dynamic {
    const q = try self.floorDiv(other);
    const r = try self.mod(other);
    const alloc = arena.alloc;
    const items = try alloc.alloc(Dynamic, 2);
    items[0] = q;
    items[1] = r;
    return Dynamic{ .value = .{ .tuple_type = .{ .items = items, .allocator = alloc } } };
}

pub fn builtin_pow(self: Dynamic, other: Dynamic) !Dynamic {
    return self.pow(other);
}
