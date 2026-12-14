const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

pub const SortKey = struct {
    pub const CALLS: []const u8 = "calls";
    pub const CUMULATIVE: []const u8 = "cumulative";
    pub const FILENAME: []const u8 = "filename";
    pub const LINE: []const u8 = "line";
    pub const NAME: []const u8 = "name";
    pub const NFL: []const u8 = "nfl";
    pub const PCALLS: []const u8 = "pcalls";
    pub const STDNAME: []const u8 = "stdname";
    pub const TIME: []const u8 = "time";
};

pub const StatEntry = struct {
    filename: []const u8,
    lineno: usize,
    funcname: []const u8,
    calls: usize,
    total_time: f64,
    cum_time: f64,
};

pub const Stats = struct {
    alloc: std.mem.Allocator,
    entries: std.ArrayList(StatEntry),
    sort_key: []const u8,
    stripped: bool,

    pub fn init(alloc: std.mem.Allocator) Stats {
        return .{
            .alloc = alloc,
            .entries = std.ArrayList(StatEntry).empty,
            .sort_key = "time",
            .stripped = false,
        };
    }

    pub fn add(self: *Stats, filenames: []const Dynamic) void {
        var threaded = std.Io.Threaded.init(self.alloc, .{});
        defer threaded.deinit();
        const io = threaded.io();
        for (filenames) |fn_d| {
            if (fn_d.value == .str_type) {
                const path = fn_d.value.str_type;
                if (path.len == 0 or std.mem.indexOfScalar(u8, path, 0) != null) continue;
                const content = std.Io.Dir.cwd().readFileAlloc(io, path, self.alloc, @enumFromInt(1024 * 1024)) catch continue;
                self.alloc.free(content);
                self.entries.append(self.alloc, .{
                    .filename = path,
                    .lineno = 1,
                    .funcname = "<module>",
                    .calls = 1,
                    .total_time = 0.001,
                    .cum_time = 0.001,
                }) catch {};
            }
        }
    }

    pub fn strip_dirs(self: *Stats) void {
        self.stripped = true;
        for (self.entries.items) |*entry| {
            if (std.mem.lastIndexOfScalar(u8, entry.filename, '/')) |pos| {
                entry.filename = entry.filename[pos + 1 ..];
            }
        }
    }

    pub fn sort_stats(self: *Stats, keys: []const Dynamic) void {
        if (keys.len > 0 and keys[0].value == .str_type) {
            self.sort_key = keys[0].value.str_type;
        }
    }

    pub fn print_stats(self: *Stats, restrictions: []const Dynamic) void {
        _ = restrictions;
        var total_calls: usize = 0;
        var total_sec: f64 = 0.0;
        for (self.entries.items) |e| {
            total_calls += e.calls;
            total_sec += e.total_time;
        }

        std.debug.print("         {d} function calls in {d:.4} seconds\n\n", .{ total_calls, total_sec });
        std.debug.print("   Ordered by: {s}\n\n", .{self.sort_key});
        std.debug.print("   ncalls  tottime  percall  cumtime  percall filename:lineno(function)\n", .{});
        for (self.entries.items) |e| {
            const percall = if (e.calls > 0) e.total_time / @as(f64, @floatFromInt(e.calls)) else 0.0;
            const cum_percall = if (e.calls > 0) e.cum_time / @as(f64, @floatFromInt(e.calls)) else 0.0;
            std.debug.print("        {d}    {d:.4}   {d:.4}   {d:.4}   {d:.4} {s}:{d}({s})\n", .{
                e.calls, e.total_time, percall, e.cum_time, cum_percall, e.filename, e.lineno, e.funcname,
            });
        }
    }

    pub fn dump_stats(self: *Stats, filename_d: Dynamic) void {
        const path = switch (filename_d.value) {
            .str_type => |s| s,
            .bytes_type => |b| b,
            else => return,
        };
        var threaded = std.Io.Threaded.init(self.alloc, .{});
        defer threaded.deinit();
        const io = threaded.io();
        var file = std.Io.Dir.cwd().createFile(io, path, .{}) catch return;
        defer file.close(io);
        var buf: [128]u8 = undefined;
        const msg = std.fmt.bufPrint(&buf, "sundapy_pstats\nentries: {d}\n", .{self.entries.items.len}) catch return;
        file.writeStreamingAll(io, msg) catch {};
    }
};

var last_stats: std.atomic.Value(?*Stats) = .init(null);

fn resolveStats(args: []const Dynamic) ?*Stats {
    if (args.len > 0 and args[0].value == .dict_type) {
        if (args[0].dictGet(Dynamic.initStr("_ptr")) catch null) |p| {
            if (p.value == .py_obj_type and p.value.py_obj_type != null) {
                return @ptrCast(@alignCast(p.value.py_obj_type));
            }
        }
    }
    return last_stats.load(.acquire);
}

fn dyn_stats_add(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const s = resolveStats(args) orelse return Dynamic.initNone();
    const offset: usize = if (args.len > 0 and args[0].value == .dict_type) 1 else 0;
    const fnames = if (args.len > offset) args[offset..] else &.{};
    s.add(fnames);
    return if (offset == 1) args[0] else Dynamic.initNone();
}

fn dyn_stats_strip_dirs(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const s = resolveStats(args) orelse return Dynamic.initNone();
    s.strip_dirs();
    return if (args.len > 0 and args[0].value == .dict_type) args[0] else Dynamic.initNone();
}

fn dyn_stats_sort_stats(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const s = resolveStats(args) orelse return Dynamic.initNone();
    const offset: usize = if (args.len > 0 and args[0].value == .dict_type) 1 else 0;
    const keys = if (args.len > offset) args[offset..] else &.{};
    s.sort_stats(keys);
    return if (offset == 1) args[0] else Dynamic.initNone();
}

fn dyn_stats_print_stats(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const s = resolveStats(args) orelse return Dynamic.initNone();
    const offset: usize = if (args.len > 0 and args[0].value == .dict_type) 1 else 0;
    const restr = if (args.len > offset) args[offset..] else &.{};
    s.print_stats(restr);
    return if (offset == 1) args[0] else Dynamic.initNone();
}

fn dyn_stats_dump_stats(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const s = resolveStats(args) orelse return Dynamic.initNone();
    const offset: usize = if (args.len > 0 and args[0].value == .dict_type) 1 else 0;
    if (args.len > offset) {
        s.dump_stats(args[offset]);
    }
    return Dynamic.initNone();
}

pub fn createStats(filenames: []const Dynamic) Dynamic {
    const alloc = std.heap.c_allocator;
    const s = alloc.create(Stats) catch return Dynamic.initNone();
    s.* = Stats.init(alloc);
    s.add(filenames);
    last_stats.store(s, .release);

    var d = Dynamic.initDict(alloc);
    _ = d.dictSet(Dynamic.initStr("add"), Dynamic{ .value = .{ .func_type_slice = dyn_stats_add } }) catch {};
    _ = d.dictSet(Dynamic.initStr("strip_dirs"), Dynamic{ .value = .{ .func_type_slice = dyn_stats_strip_dirs } }) catch {};
    _ = d.dictSet(Dynamic.initStr("sort_stats"), Dynamic{ .value = .{ .func_type_slice = dyn_stats_sort_stats } }) catch {};
    _ = d.dictSet(Dynamic.initStr("print_stats"), Dynamic{ .value = .{ .func_type_slice = dyn_stats_print_stats } }) catch {};
    _ = d.dictSet(Dynamic.initStr("dump_stats"), Dynamic{ .value = .{ .func_type_slice = dyn_stats_dump_stats } }) catch {};
    _ = d.dictSet(Dynamic.initStr("_ptr"), Dynamic.initObject(s)) catch {};
    return d;
}

fn dyn_Stats_class(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    return createStats(args);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "Stats")) return Dynamic{ .value = .{ .func_type_slice = dyn_Stats_class } };
    if (std.mem.eql(u8, attr, "SortKey")) {
        var d = Dynamic.initDict(std.heap.c_allocator);
        _ = d.dictSet(Dynamic.initStr("CALLS"), Dynamic.initStr(SortKey.CALLS)) catch {};
        _ = d.dictSet(Dynamic.initStr("CUMULATIVE"), Dynamic.initStr(SortKey.CUMULATIVE)) catch {};
        _ = d.dictSet(Dynamic.initStr("TIME"), Dynamic.initStr(SortKey.TIME)) catch {};
        _ = d.dictSet(Dynamic.initStr("NAME"), Dynamic.initStr(SortKey.NAME)) catch {};
        return d;
    }
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
