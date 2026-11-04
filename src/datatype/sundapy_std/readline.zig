const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

var history: std.ArrayList([]const u8) = std.ArrayList([]const u8).empty;
var completer_fn: Dynamic = Dynamic.initNone();
var completer_delims: []const u8 = " \t\n`~!@#$%^&*()-=+[{]}\\|;:'\",<>/?";

fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => "",
    };
}

pub fn get_completer() Dynamic {
    return completer_fn;
}

pub fn set_completer(f: anytype) void {
    completer_fn = Dynamic.fromAny(f);
}

pub fn get_history_item(index: anytype) Dynamic {
    const idx = Dynamic.fromAny(index).toInt();
    if (idx < 1 or @as(usize, @intCast(idx)) > history.items.len) {
        return Dynamic.initNone();
    }
    const actual_idx: usize = @intCast(idx - 1);
    return Dynamic.initStr(history.items[actual_idx]);
}

pub fn get_current_history_length() i64 {
    return @intCast(history.items.len);
}

pub fn add_history(string_arg: anytype) void {
    const alloc = std.heap.c_allocator;
    const s = toSlice(Dynamic.fromAny(string_arg));
    const duped = alloc.dupe(u8, s) catch return;
    history.append(alloc, duped) catch {};
}

pub fn clear_history() void {
    history.clearRetainingCapacity();
}

pub fn remove_history_item(pos: anytype) void {
    const idx = Dynamic.fromAny(pos).toInt();
    if (idx >= 0 and @as(usize, @intCast(idx)) < history.items.len) {
        _ = history.orderedRemove(@intCast(idx));
    }
}

pub fn replace_history_item(pos: anytype, line: anytype) void {
    const alloc = std.heap.c_allocator;
    const idx = Dynamic.fromAny(pos).toInt();
    if (idx >= 0 and @as(usize, @intCast(idx)) < history.items.len) {
        const s = toSlice(Dynamic.fromAny(line));
        const duped = alloc.dupe(u8, s) catch return;
        history.items[@intCast(idx)] = duped;
    }
}

pub fn read_history_file(filename_arg: anytype) void {
    const alloc = std.heap.c_allocator;
    const fn_str = toSlice(Dynamic.fromAny(filename_arg));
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
    var out = std.ArrayList(u8).empty;
    defer out.deinit(alloc);

    for (history.items) |item| {
        out.appendSlice(alloc, item) catch break;
        out.append(alloc, '\n') catch break;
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
    return Dynamic.initStr(completer_delims);
}

pub fn set_completer_delims(delims: anytype) void {
    const alloc = std.heap.c_allocator;
    const s = toSlice(Dynamic.fromAny(delims));
    completer_delims = alloc.dupe(u8, s) catch completer_delims;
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

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "get_completer")) return Dynamic{ .value = .{ .func_type_slice = dyn_get_completer } };
    if (std.mem.eql(u8, attr, "set_completer")) return Dynamic{ .value = .{ .func_type_slice = dyn_set_completer } };
    if (std.mem.eql(u8, attr, "get_history_item")) return Dynamic{ .value = .{ .func_type_slice = dyn_get_history_item } };
    if (std.mem.eql(u8, attr, "get_current_history_length")) return Dynamic{ .value = .{ .func_type_slice = dyn_get_current_history_length } };
    if (std.mem.eql(u8, attr, "add_history")) return Dynamic{ .value = .{ .func_type_slice = dyn_add_history } };
    if (std.mem.eql(u8, attr, "clear_history")) return Dynamic{ .value = .{ .func_type_slice = dyn_clear_history } };
    if (std.mem.eql(u8, attr, "parse_and_bind")) return Dynamic{ .value = .{ .func_type_slice = dyn_parse_and_bind } };
    if (std.mem.eql(u8, attr, "read_history_file")) return Dynamic{ .value = .{ .func_type_slice = dyn_read_history_file } };
    if (std.mem.eql(u8, attr, "write_history_file")) return Dynamic{ .value = .{ .func_type_slice = dyn_write_history_file } };
    if (std.mem.eql(u8, attr, "get_completer_delims")) return @import("datatype/dynamic.zig").toDynamicFunc(get_completer_delims);
    if (std.mem.eql(u8, attr, "set_completer_delims")) return @import("datatype/dynamic.zig").toDynamicFunc(set_completer_delims);
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
