const std = @import("std");

pub const Bytes = []const u8;

pub const ByteArray = struct {
    list: std.ArrayList(u8),
    allocator: std.mem.Allocator = @import("../arena.zig").default_alloc,

    pub fn init(allocator: std.mem.Allocator) ByteArray {
        return .{ .list = .empty, .allocator = allocator };
    }

    pub inline fn activeAlloc(self: *ByteArray, fallback: std.mem.Allocator) std.mem.Allocator {
        if (self.list.capacity == 0) self.allocator = fallback;
        return self.allocator;
    }

    pub fn deinit(self: *ByteArray) void {
        if (self.list.capacity > 0) self.list.deinit(self.allocator);
    }
};
