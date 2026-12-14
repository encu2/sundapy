const std = @import("std");
const Dynamic = @import("../dynamic.zig").Dynamic;
const Dict = @import("../mapping/dict.zig").Dict;

const INDEX_THRESHOLD: usize = 8;

pub const SetIndex = struct {
    map: std.StringHashMapUnmanaged(void) = .{},
    indexed_len: usize = 0,
    allocator: std.mem.Allocator,
};

pub const Set = struct {
    items: std.ArrayList(Dynamic),
    index: ?*SetIndex = null,

    pub fn init(allocator: std.mem.Allocator) Set {
        _ = allocator;
        return .{ .items = .empty, .index = null };
    }

    pub fn deinit(self: *Set) void {
        const items_alloc = if (self.index) |idx| idx.allocator else @import("../arena.zig").alloc;
        if (self.index) |idx| {
            var it = idx.map.keyIterator();
            while (it.next()) |kp| idx.allocator.free(kp.*);
            idx.map.deinit(idx.allocator);
            idx.allocator.destroy(idx);
            self.index = null;
        }
        if (self.items.capacity > 0) self.items.deinit(items_alloc);
    }

    fn insertKey(idx: *SetIndex, item: Dynamic) !bool {
        var buf: [128]u8 = undefined;
        const enc = (try Dict.encodeKey(idx.allocator, item, &buf)) orelse return false;
        if (idx.map.contains(enc.slice)) {
            if (enc.owned) idx.allocator.free(enc.slice);
            return true;
        }
        const stored = if (enc.owned) enc.slice else try idx.allocator.dupe(u8, enc.slice);
        errdefer idx.allocator.free(stored);
        try idx.map.put(idx.allocator, stored, {});
        return true;
    }

    fn ensureIndexSynced(self: *Set, alloc: std.mem.Allocator) !*SetIndex {
        var idx = self.index orelse blk: {
            const p = try alloc.create(SetIndex);
            p.* = .{ .allocator = alloc };
            self.index = p;
            break :blk p;
        };
        // Detach without mutating shared index if a value-copied Set diverged in length.
        if (self.items.items.len < idx.indexed_len) {
            const p = try alloc.create(SetIndex);
            p.* = .{ .allocator = alloc };
            self.index = p;
            idx = p;
        }
        if (idx.indexed_len < self.items.items.len) {
            for (self.items.items[idx.indexed_len..]) |existing| {
                _ = try insertKey(idx, existing);
            }
            idx.indexed_len = self.items.items.len;
        }
        return idx;
    }

    pub fn add(self: *Set, alloc: std.mem.Allocator, item: Dynamic) !void {
        const arena_a = @import("../arena.zig").alloc;
        const is_arena = alloc.ptr == arena_a.ptr and alloc.vtable == arena_a.vtable;
        if (self.index == null and is_arena and self.items.items.len < INDEX_THRESHOLD) {
            for (self.items.items) |existing| {
                if (existing.eq(item).toBool()) return;
            }
            try self.items.append(alloc, item);
            return;
        }
        const idx = try self.ensureIndexSynced(alloc);
        var buf: [128]u8 = undefined;
        if (try Dict.encodeKey(idx.allocator, item, &buf)) |enc| {
            if (idx.map.contains(enc.slice)) {
                if (enc.owned) idx.allocator.free(enc.slice);
                return;
            }
            const stored = if (enc.owned) enc.slice else try idx.allocator.dupe(u8, enc.slice);
            errdefer idx.allocator.free(stored);
            try idx.map.put(idx.allocator, stored, {});
            errdefer _ = idx.map.remove(stored);
            try self.items.append(alloc, item);
            idx.indexed_len = self.items.items.len;
            return;
        }
        // Fallback for unkeyed dynamic elements if any.
        for (self.items.items) |existing| {
            if (existing.eq(item).toBool()) return;
        }
        try self.items.append(alloc, item);
        idx.indexed_len = self.items.items.len;
    }

    pub fn contains(self: Set, item: Dynamic) bool {
        if (self.index) |idx| {
            if (idx.indexed_len == self.items.items.len) {
                var buf: [128]u8 = undefined;
                if (Dict.encodeKey(idx.allocator, item, &buf) catch null) |enc| {
                    defer if (enc.owned) idx.allocator.free(enc.slice);
                    return idx.map.contains(enc.slice);
                }
            }
        }
        for (self.items.items) |existing| {
            if (existing.eq(item).toBool()) return true;
        }
        return false;
    }

    pub const Lookup = struct {
        map: ?std.StringHashMapUnmanaged(void) = null,
        alloc: std.mem.Allocator = undefined,
        fallback: []const Dynamic = &.{},

        pub fn init(alloc: std.mem.Allocator, slice: []const Dynamic) !Lookup {
            if (slice.len < INDEX_THRESHOLD) return .{ .fallback = slice };
            var m = std.StringHashMapUnmanaged(void){};
            var unkeyed: bool = false;
            errdefer {
                var it = m.keyIterator();
                while (it.next()) |kp| alloc.free(kp.*);
                m.deinit(alloc);
            }
            for (slice) |elem| {
                var buf: [128]u8 = undefined;
                if (try Dict.encodeKey(alloc, elem, &buf)) |enc| {
                    if (m.contains(enc.slice)) {
                        if (enc.owned) alloc.free(enc.slice);
                        continue;
                    }
                    const stored = if (enc.owned) enc.slice else try alloc.dupe(u8, enc.slice);
                    errdefer alloc.free(stored);
                    try m.put(alloc, stored, {});
                } else {
                    unkeyed = true;
                }
            }
            return .{
                .map = m,
                .alloc = alloc,
                .fallback = if (unkeyed) slice else &.{},
            };
        }

        pub fn deinit(self: *Lookup) void {
            if (self.map) |*m| {
                var it = m.keyIterator();
                while (it.next()) |kp| self.alloc.free(kp.*);
                m.deinit(self.alloc);
                self.map = null;
            }
        }

        pub fn contains(self: *const Lookup, item: Dynamic) bool {
            if (self.map) |m| {
                var buf: [128]u8 = undefined;
                if (Dict.encodeKey(self.alloc, item, &buf) catch null) |enc| {
                    defer if (enc.owned) self.alloc.free(enc.slice);
                    if (m.contains(enc.slice)) return true;
                    if (self.fallback.len == 0) return false;
                }
            }
            for (self.fallback) |elem| {
                if (elem.eq(item).toBool()) return true;
            }
            return false;
        }
    };
};

pub const FrozenSet = struct {
    items: []const Dynamic,
    allocator: std.mem.Allocator,

    pub fn init(allocator: std.mem.Allocator, items: []const Dynamic) !FrozenSet {
        const slice = try allocator.alloc(Dynamic, items.len);
        @memcpy(slice, items);
        return .{ .items = slice, .allocator = allocator };
    }

    pub fn deinit(self: *FrozenSet) void {
        self.allocator.free(self.items);
    }
};
