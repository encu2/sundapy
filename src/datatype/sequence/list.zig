const std = @import("std");
const Dynamic = @import("../dynamic.zig").Dynamic;

pub const Tuple = struct {
    items: []const Dynamic = &.{},
    allocator: ?std.mem.Allocator = null,

    pub fn init(allocator: std.mem.Allocator, items: []const Dynamic) !Tuple {
        const slice = try allocator.alloc(Dynamic, items.len);
        @memcpy(slice, items);
        return .{
            .items = slice,
            .allocator = allocator,
        };
    }

    pub fn deinit(self: *Tuple) void {
        if (self.allocator) |alloc| {
            alloc.free(self.items);
        }
        self.items = &.{};
        self.allocator = null;
    }
};

pub const List = struct {
    items: *std.ArrayList(Dynamic),
    allocator: std.mem.Allocator = @import("../arena.zig").default_alloc,

    pub fn tryInit(allocator: std.mem.Allocator) !List {
        const ptr = try allocator.create(std.ArrayList(Dynamic));
        ptr.* = .empty;
        return .{ .items = ptr, .allocator = allocator };
    }

    pub fn tryInitFrom(allocator: std.mem.Allocator, list: std.ArrayList(Dynamic)) !List {
        const ptr = try allocator.create(std.ArrayList(Dynamic));
        ptr.* = list;
        return .{ .items = ptr, .allocator = allocator };
    }

    pub fn initWithAllocator(allocator: std.mem.Allocator) !List {
        return tryInit(allocator);
    }

    pub inline fn activeAlloc(self: *List, fallback: std.mem.Allocator) std.mem.Allocator {
        if (self.items.capacity == 0) {
            _ = fallback;
        }
        return self.allocator;
    }

    pub fn deinit(self: *List) void {
        if (self.items.capacity > 0) self.items.deinit(self.allocator);
        self.allocator.destroy(self.items);
    }
};
