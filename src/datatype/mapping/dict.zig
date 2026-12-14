const std = @import("std");
const Dynamic = @import("../dynamic.zig").Dynamic;
const sync = @import("../dynamic/sync.zig");

pub const DictEntry = struct {
    key: Dynamic,
    value: Dynamic,
};

pub const EncodedKey = struct {
    slice: []const u8,
    owned: bool,
};

pub const Dict = struct {
    map: *std.StringHashMap(DictEntry),
    lock_state: *sync.Mutex,
    last_attr: []const u8 = "",

    pub fn init(allocator: std.mem.Allocator) !Dict {
        const map_ptr = try allocator.create(std.StringHashMap(DictEntry));
        errdefer allocator.destroy(map_ptr);
        map_ptr.* = std.StringHashMap(DictEntry).init(allocator);
        const lock_ptr = try allocator.create(sync.Mutex);
        lock_ptr.* = .{};
        return Dict{ .map = map_ptr, .lock_state = lock_ptr };
    }

    pub fn deinit(self: *Dict) void {
        const alloc = self.map.allocator;
        var it = self.map.keyIterator();
        while (it.next()) |k| {
            alloc.free(k.*);
        }
        self.map.deinit();
    }

    pub inline fn lock(self: Dict) void {
        self.lock_state.lock();
    }

    pub inline fn unlock(self: Dict) void {
        self.lock_state.unlock();
    }

    fn keyToBufDepth(key: Dynamic, buf: *[128]u8, depth: u8) ?[]const u8 {
        return switch (key.value) {
            .str_type => |s| {
                if (s.len + 1 <= buf.len) {
                    buf[0] = 's';
                    @memcpy(buf[1 .. 1 + s.len], s);
                    return buf[0 .. 1 + s.len];
                }
                return null;
            },
            .bytes_type => |b| {
                if (b.len + 1 <= buf.len) {
                    buf[0] = 'b';
                    @memcpy(buf[1 .. 1 + b.len], b);
                    return buf[0 .. 1 + b.len];
                }
                return null;
            },
            .i64_type => |i| std.fmt.bufPrint(buf, "i{d}", .{i}) catch null,
            .i32_type => |i| std.fmt.bufPrint(buf, "i{d}", .{i}) catch null,
            .i16_type => |i| std.fmt.bufPrint(buf, "i{d}", .{i}) catch null,
            .i8_type => |i| std.fmt.bufPrint(buf, "i{d}", .{i}) catch null,
            .i128_type => |i| std.fmt.bufPrint(buf, "i{d}", .{i}) catch null,
            .u64_type => |u| std.fmt.bufPrint(buf, "i{d}", .{u}) catch null,
            .u32_type => |u| std.fmt.bufPrint(buf, "i{d}", .{u}) catch null,
            .u16_type => |u| std.fmt.bufPrint(buf, "i{d}", .{u}) catch null,
            .u8_type => |u| std.fmt.bufPrint(buf, "i{d}", .{u}) catch null,
            .u128_type => |u| std.fmt.bufPrint(buf, "i{d}", .{u}) catch null,
            .bool_type => |b| if (b) "i1" else "i0",
            .float_type => |f| {
                // Strictly `< 2^63` because 9223372036854775807.0 rounds up to 2^63 in f64.
                if (!std.math.isNan(f) and !std.math.isInf(f) and @floor(f) == f and f >= -9223372036854775808.0 and f < 9223372036854775808.0) {
                    const int_val: i64 = @intFromFloat(f);
                    return std.fmt.bufPrint(buf, "i{d}", .{int_val}) catch null;
                }
                return std.fmt.bufPrint(buf, "f{d}", .{f}) catch null;
            },
            .none_type => "n",
            .ellipsis_type => "...",
            .zig_obj_type => |zo| std.fmt.bufPrint(buf, "Z{x}", .{@intFromPtr(zo.ptr)}) catch null,
            .tuple_type => |t| {
                if (depth >= 16) return null;
                buf[0] = 'T';
                var pos: usize = 1;
                for (t.items) |elem| {
                    var sub_buf: [128]u8 = undefined;
                    const s = keyToBufDepth(elem, &sub_buf, depth + 1) orelse return null;
                    const hdr = std.fmt.bufPrint(buf[pos..], "{d}:", .{s.len}) catch return null;
                    pos += hdr.len;
                    if (pos + s.len > buf.len) return null;
                    @memcpy(buf[pos .. pos + s.len], s);
                    pos += s.len;
                }
                return buf[0..pos];
            },
            else => null,
        };
    }

    pub fn keyToBuf(key: Dynamic, buf: *[128]u8) ?[]const u8 {
        return keyToBufDepth(key, buf, 0);
    }

    fn encodeTupleAlloc(alloc: std.mem.Allocator, out: *std.ArrayList(u8), t_items: []const Dynamic, depth: u8) std.mem.Allocator.Error!bool {
        if (depth >= 16) return false;
        try out.append(alloc, 'T');
        for (t_items) |elem| {
            var buf: [128]u8 = undefined;
            const sub = (try encodeKeyDepth(alloc, elem, &buf, depth + 1)) orelse return false;
            defer if (sub.owned) alloc.free(sub.slice);
            var hdr_buf: [24]u8 = undefined;
            const hdr = std.fmt.bufPrint(&hdr_buf, "{d}:", .{sub.slice.len}) catch return false;
            try out.appendSlice(alloc, hdr);
            try out.appendSlice(alloc, sub.slice);
        }
        return true;
    }

    fn encodeKeyDepth(alloc: std.mem.Allocator, key: Dynamic, buf: *[128]u8, depth: u8) std.mem.Allocator.Error!?EncodedKey {
        if (keyToBufDepth(key, buf, depth)) |s| {
            return .{ .slice = s, .owned = false };
        }
        if (key.value == .wide_int_type) {
            const w = key.value.wide_int_type;
            const s = switch (w.*) {
                .s => |v| try std.fmt.allocPrint(alloc, "i{d}", .{v}),
                .u => |v| try std.fmt.allocPrint(alloc, "i{d}", .{v}),
            };
            return .{ .slice = s, .owned = true };
        }
        if (key.value == .str_type) {
            const s = key.value.str_type;
            const full = try alloc.alloc(u8, s.len + 1);
            full[0] = 's';
            @memcpy(full[1..], s);
            return .{ .slice = full, .owned = true };
        }
        if (key.value == .bytes_type) {
            const b = key.value.bytes_type;
            const full = try alloc.alloc(u8, b.len + 1);
            full[0] = 'b';
            @memcpy(full[1..], b);
            return .{ .slice = full, .owned = true };
        }
        if (key.value == .tuple_type) {
            var out = std.ArrayList(u8).empty;
            errdefer out.deinit(alloc);
            if (!try encodeTupleAlloc(alloc, &out, key.value.tuple_type.items, depth)) {
                out.deinit(alloc);
                return null;
            }
            return .{ .slice = try out.toOwnedSlice(alloc), .owned = true };
        }
        return null;
    }

    pub fn encodeKey(alloc: std.mem.Allocator, key: Dynamic, buf: *[128]u8) !?EncodedKey {
        return encodeKeyDepth(alloc, key, buf, 0);
    }

    pub fn put(self: Dict, key: Dynamic, value: Dynamic) !void {
        self.lock();
        defer self.unlock();
        var buf: [128]u8 = undefined;
        const enc = (try encodeKey(self.map.allocator, key, &buf)) orelse return error.TypeError;
        if (self.map.getEntry(enc.slice)) |entry| {
            if (enc.owned) self.map.allocator.free(enc.slice);
            entry.value_ptr.* = .{ .key = key, .value = value };
            return;
        }
        const stored_key = if (enc.owned) enc.slice else try self.map.allocator.dupe(u8, enc.slice);
        errdefer self.map.allocator.free(stored_key);
        try self.map.put(stored_key, .{ .key = key, .value = value });
    }

    pub fn update(self: Dict, other: Dynamic) !void {
        if (other.value != .dict_type) return;
        const od = other.value.dict_type;
        if (self.lock_state == od.lock_state) return;

        if (@intFromPtr(self.lock_state) < @intFromPtr(od.lock_state)) {
            self.lock();
            od.lock();
        } else {
            od.lock();
            self.lock();
        }
        defer {
            self.unlock();
            od.unlock();
        }

        var iter = od.map.iterator();
        while (iter.next()) |entry| {
            if (self.map.getEntry(entry.key_ptr.*)) |existing| {
                existing.value_ptr.* = entry.value_ptr.*;
            } else {
                const key_str = try self.map.allocator.dupe(u8, entry.key_ptr.*);
                errdefer self.map.allocator.free(key_str);
                try self.map.put(key_str, entry.value_ptr.*);
            }
        }
    }

    pub fn getNoLock(self: Dict, key: Dynamic) ?Dynamic {
        var buf: [128]u8 = undefined;
        const enc = (encodeKey(self.map.allocator, key, &buf) catch return null) orelse return null;
        defer if (enc.owned) self.map.allocator.free(enc.slice);
        if (self.map.get(enc.slice)) |entry| return entry.value;
        return null;
    }

    pub fn get(self: Dict, key: Dynamic) ?Dynamic {
        self.lock();
        defer self.unlock();
        return self.getNoLock(key);
    }

    pub fn count(self: Dict) usize {
        self.lock();
        defer self.unlock();
        return self.map.count();
    }

    pub fn remove(self: Dict, key: Dynamic) bool {
        self.lock();
        defer self.unlock();
        var buf: [128]u8 = undefined;
        const enc = (encodeKey(self.map.allocator, key, &buf) catch return false) orelse return false;
        defer if (enc.owned) self.map.allocator.free(enc.slice);
        if (self.map.fetchRemove(enc.slice)) |kv| {
            self.map.allocator.free(kv.key);
            return true;
        }
        return false;
    }
};
