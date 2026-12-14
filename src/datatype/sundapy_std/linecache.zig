const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => "",
    };
}

fn toI64(d: Dynamic) i64 {
    return switch (d.value) {
        .i64_type => |v| v,
        else => 0,
    };
}

const sync = @import("datatype/dynamic/sync.zig");
var cache_map: ?std.StringHashMap([]const []const u8) = null;
var cache_lock: sync.Mutex = .{};

fn lockCache() void {
    cache_lock.lock();
}

fn getOrLoadLines(fn_str: []const u8) ?[]const []const u8 {
    if (fn_str.len == 0 or std.mem.indexOfScalar(u8, fn_str, 0) != null) return null;
    const alloc = std.heap.c_allocator;

    lockCache();
    if (cache_map == null) {
        cache_map = std.StringHashMap([]const []const u8).init(alloc);
    }
    if (cache_map.?.get(fn_str)) |lines| {
        cache_lock.unlock();
        return lines;
    }
    cache_lock.unlock();

    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();
    const io = threaded.io();
    var cwd = std.Io.Dir.cwd();
    const content = cwd.readFileAlloc(io, fn_str, alloc, @enumFromInt(32 * 1024 * 1024)) catch return null;
    defer alloc.free(content);

    const trimmed = if (std.mem.endsWith(u8, content, "\n")) content[0 .. content.len - 1] else content;
    var list = std.ArrayList([]const u8).empty;
    var it = std.mem.splitScalar(u8, trimmed, '\n');
    while (it.next()) |line| {
        const line_nl = std.fmt.allocPrint(alloc, "{s}\n", .{line}) catch continue;
        list.append(alloc, line_nl) catch {
            alloc.free(line_nl);
            continue;
        };
    }
    const owned = list.toOwnedSlice(alloc) catch {
        for (list.items) |l| alloc.free(l);
        list.deinit(alloc);
        return null;
    };

    lockCache();
    defer cache_lock.unlock();
    if (cache_map == null) {
        cache_map = std.StringHashMap([]const []const u8).init(alloc);
    }
    if (cache_map.?.get(fn_str)) |existing| {
        for (owned) |l| alloc.free(l);
        alloc.free(owned);
        return existing;
    }
    const key_dup = alloc.dupe(u8, fn_str) catch return owned;
    cache_map.?.put(key_dup, owned) catch {
        alloc.free(key_dup);
    };
    return owned;
}

pub fn getline(filename_arg: anytype, lineno_arg: anytype) Dynamic {
    const fn_str = toSlice(Dynamic.fromAny(filename_arg));
    const target_line = toI64(Dynamic.fromAny(lineno_arg));
    if (target_line <= 0) return Dynamic.initStr("");
    const lines = getOrLoadLines(fn_str) orelse return Dynamic.initStr("");
    const idx = std.math.cast(usize, target_line - 1) orelse return Dynamic.initStr("");
    if (idx >= lines.len) return Dynamic.initStr("");
    return Dynamic.initStr(lines[idx]);
}

pub fn getlines(filename_arg: anytype) Dynamic {
    const fn_str = toSlice(Dynamic.fromAny(filename_arg));
    const alloc = std.heap.c_allocator;
    var list = std.ArrayList(Dynamic).empty;
    if (getOrLoadLines(fn_str)) |lines| {
        list.ensureTotalCapacity(alloc, lines.len) catch {};
        for (lines) |l| list.append(alloc, Dynamic.initStr(l)) catch {};
    }
    return Dynamic.initList(list);
}

pub fn clearcache() void {
    const alloc = std.heap.c_allocator;
    lockCache();
    defer cache_lock.unlock();
    if (cache_map) |*m| {
        var it = m.iterator();
        while (it.next()) |entry| {
            alloc.free(entry.key_ptr.*);
            for (entry.value_ptr.*) |l| alloc.free(l);
            alloc.free(entry.value_ptr.*);
        }
        m.clearRetainingCapacity();
    }
}

pub fn checkcache() void {
    clearcache();
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "getline")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 2) return error.TypeError; return getline(a[0], a[1]); } }.f } };
    if (std.mem.eql(u8, attr, "getlines")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 1) return error.TypeError; return getlines(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "clearcache")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { clearcache(); return Dynamic.initNone(); } }.f } };
    if (std.mem.eql(u8, attr, "checkcache")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { checkcache(); return Dynamic.initNone(); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
