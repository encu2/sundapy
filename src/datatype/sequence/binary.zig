const std = @import("std");

pub const Bytes = []const u8;

pub const ByteArray = struct {
    list: std.ArrayList(u8),

    pub fn init(_: std.mem.Allocator) ByteArray {
        return .{
            .list = .empty,
        };
    }

    pub fn deinit(self: *ByteArray) void {
        self.list.deinit(std.heap.c_allocator);
    }
};
