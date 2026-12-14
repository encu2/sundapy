const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

const sync = @import("datatype/dynamic/sync.zig");
var rl_mtx: sync.Mutex = .{};
var history: std.ArrayList([]u8) = std.ArrayList([]u8).empty;
var completer_fn: Dynamic = Dynamic.initNone();
var completer_delims: []const u8 = " \t\n`~!@#$%^&*()-=+[{]}\\|;:'\",<>/?";
var delims_owned: ?[]u8 = null;
const MAX_HISTORY_ITEMS: usize = 100_000;

inline fn lock() void {
    rl_mtx.lock();
}

fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => "",
    };
}

pub fn get_completer() Dynamic {
    lock();
    defer rl_mtx.unlock();
    return completer_fn;
}

pub fn set_completer(f: anytype) void {
    lock();
    defer rl_mtx.unlock();
    completer_fn = Dynamic.fromAny(f);
}

pub fn get_history_item(index: anytype) Dynamic {
    const idx = Dynamic.fromAny(index).toInt();
    lock();
    defer rl_mtx.unlock();
    if (idx < 1 or idx > @as(i64, @intCast(history.items.len))) {
        return Dynamic.initNone();
    }
    const actual_idx: usize = @intCast(idx - 1);
    const alloc = std.heap.c_allocator;
    const copy = alloc.dupe(u8, history.items[actual_idx]) catch return Dynamic.initNone();
    return Dynamic.initStr(copy);
}

pub fn get_current_history_length() i64 {
    lock();
    defer rl_mtx.unlock();
    return @intCast(history.items.len);
}

pub fn add_history(string_arg: anytype) void {
    const alloc = std.heap.c_allocator;
    const s = toSlice(Dynamic.fromAny(string_arg));
    const duped = alloc.dupe(u8, s) catch return;
    lock();
    defer rl_mtx.unlock();
    if (history.items.len >= MAX_HISTORY_ITEMS) {
        const oldest = history.orderedRemove(0);
        alloc.free(oldest);
    }
    history.append(alloc, duped) catch {
        alloc.free(duped);
    };
}

pub fn clear_history() void {
    const alloc = std.heap.c_allocator;
    lock();
    defer rl_mtx.unlock();
    for (history.items) |item| alloc.free(item);
    history.clearRetainingCapacity();
}

pub fn remove_history_item(pos: anytype) void {
    const alloc = std.heap.c_allocator;
    const idx = Dynamic.fromAny(pos).toInt();
    lock();
    defer rl_mtx.unlock();
    if (idx >= 0 and idx < @as(i64, @intCast(history.items.len))) {
        const removed = history.orderedRemove(@intCast(idx));
        alloc.free(removed);
    }
}

pub fn replace_history_item(pos: anytype, line: anytype) void {
    const alloc = std.heap.c_allocator;
    const idx = Dynamic.fromAny(pos).toInt();
    const s = toSlice(Dynamic.fromAny(line));
    const duped = alloc.dupe(u8, s) catch return;
    lock();
    defer rl_mtx.unlock();
    if (idx >= 0 and idx < @as(i64, @intCast(history.items.len))) {
        const u_idx: usize = @intCast(idx);
        alloc.free(history.items[u_idx]);
        history.items[u_idx] = duped;
    } else {
        alloc.free(duped);
    }
}

pub fn read_history_file(filename_arg: anytype) void {
    const alloc = std.heap.c_allocator;
    const fn_str = toSlice(Dynamic.fromAny(filename_arg));
    if (fn_str.len == 0 or std.mem.indexOfScalar(u8, fn_str, 0) != null) return;
    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();
    const io = threaded.io();
    var dir = std.Io.Dir.cwd();
    const content = dir.readFileAlloc(io, fn_str, alloc, @enumFromInt(16 * 1024 * 1024)) catch return;
    defer alloc.free(content);

    var it = std.mem.splitScalar(u8, content, '\n');
    while (it.next()) |line| {
        if (line.len == 0) continue;
        const line_clean = if (line[line.len - 1] == '\r') line[0 .. line.len - 1] else line;
        add_history(line_clean);
    }
}

pub fn write_history_file(filename_arg: anytype) void {
    const alloc = std.heap.c_allocator;
    const fn_str = toSlice(Dynamic.fromAny(filename_arg));
    if (fn_str.len == 0 or std.mem.indexOfScalar(u8, fn_str, 0) != null) return;
    var out = std.ArrayList(u8).empty;
    defer out.deinit(alloc);

    {
        lock();
        defer rl_mtx.unlock();
        for (history.items) |item| {
            out.appendSlice(alloc, item) catch break;
            out.append(alloc, '\n') catch break;
        }
    }

    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();
    const io = threaded.io();
    var dir = std.Io.Dir.cwd();
    dir.writeFile(io, .{ .sub_path = fn_str, .data = out.items }) catch {};
}

pub fn parse_and_bind(s: anytype) void {
    _ = s;
}

pub fn get_completer_delims() Dynamic {
    const alloc = std.heap.c_allocator;
    lock();
    defer rl_mtx.unlock();
    return Dynamic.initStr(alloc.dupe(u8, completer_delims) catch completer_delims);
}

pub fn set_completer_delims(delims: anytype) void {
    const alloc = std.heap.c_allocator;
    const s = toSlice(Dynamic.fromAny(delims));
    const duped = alloc.dupe(u8, s) catch return;
    lock();
    defer rl_mtx.unlock();
    if (delims_owned) |old| alloc.free(old);
    delims_owned = duped;
    completer_delims = duped;
}

fn dyn_get_completer(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    return get_completer();
}

fn dyn_set_completer(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len > 0) set_completer(args[0]);
    return Dynamic.initNone();
}

fn dyn_get_history_item(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return Dynamic.initNone();
    return get_history_item(args[0]);
}

fn dyn_get_current_history_length(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    return Dynamic.initInt(get_current_history_length());
}

fn dyn_add_history(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len > 0) add_history(args[0]);
    return Dynamic.initNone();
}

fn dyn_clear_history(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    clear_history();
    return Dynamic.initNone();
}

fn dyn_parse_and_bind(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len > 0) parse_and_bind(args[0]);
    return Dynamic.initNone();
}

fn dyn_read_history_file(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len > 0) read_history_file(args[0]);
    return Dynamic.initNone();
}

fn dyn_write_history_file(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len > 0) write_history_file(args[0]);
    return Dynamic.initNone();
}

fn dyn_remove_history_item(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len > 0) remove_history_item(args[0]);
    return Dynamic.initNone();
}

fn dyn_replace_history_item(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len >= 2) replace_history_item(args[0], args[1]);
    return Dynamic.initNone();
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "get_completer")) return Dynamic{ .value = .{ .func_type_slice = dyn_get_completer } };
    if (std.mem.eql(u8, attr, "set_completer")) return Dynamic{ .value = .{ .func_type_slice = dyn_set_completer } };
    if (std.mem.eql(u8, attr, "get_history_item")) return Dynamic{ .value = .{ .func_type_slice = dyn_get_history_item } };
    if (std.mem.eql(u8, attr, "get_current_history_length")) return Dynamic{ .value = .{ .func_type_slice = dyn_get_current_history_length } };
    if (std.mem.eql(u8, attr, "add_history")) return Dynamic{ .value = .{ .func_type_slice = dyn_add_history } };
    if (std.mem.eql(u8, attr, "clear_history")) return Dynamic{ .value = .{ .func_type_slice = dyn_clear_history } };
    if (std.mem.eql(u8, attr, "remove_history_item")) return Dynamic{ .value = .{ .func_type_slice = dyn_remove_history_item } };
    if (std.mem.eql(u8, attr, "replace_history_item")) return Dynamic{ .value = .{ .func_type_slice = dyn_replace_history_item } };
    if (std.mem.eql(u8, attr, "parse_and_bind")) return Dynamic{ .value = .{ .func_type_slice = dyn_parse_and_bind } };
    if (std.mem.eql(u8, attr, "read_history_file")) return Dynamic{ .value = .{ .func_type_slice = dyn_read_history_file } };
    if (std.mem.eql(u8, attr, "write_history_file")) return Dynamic{ .value = .{ .func_type_slice = dyn_write_history_file } };
    if (std.mem.eql(u8, attr, "get_completer_delims")) return @import("datatype/dynamic.zig").toDynamicFunc(get_completer_delims);
    if (std.mem.eql(u8, attr, "set_completer_delims")) return @import("datatype/dynamic.zig").toDynamicFunc(set_completer_delims);
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
