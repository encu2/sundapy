const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

pub const BdbQuit = error.BdbQuit;

pub const BreakpointState = struct {
    number: i64,
    file: []const u8,
    line: i64,
    temporary: bool = false,
    cond: ?[]const u8 = null,
    funcname: ?[]const u8 = null,
    enabled: bool = true,
    hits: i64 = 0,
};

var bp_counter: std.atomic.Value(usize) = .init(0);

pub fn Breakpoint(file_arg: anytype, line_arg: anytype) Dynamic {
    const alloc = std.heap.c_allocator;
    const bp_num: i64 = @intCast(bp_counter.fetchAdd(1, .acq_rel) +% 1);
    const f_d = Dynamic.fromAny(file_arg);
    const fn_str: []const u8 = switch (f_d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => "",
    };
    const line_num = Dynamic.fromAny(line_arg).toInt();

    var d = Dynamic.initDict(alloc);
    _ = d.setDynamicItem(Dynamic.initStr("number"), Dynamic.initInt(bp_num)) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("file"), Dynamic.initStr(alloc.dupe(u8, fn_str) catch fn_str)) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("line"), Dynamic.initInt(line_num)) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("temporary"), Dynamic.initBool(false)) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("enabled"), Dynamic.initBool(true)) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("hits"), Dynamic.initInt(0)) catch {};
    return d;
}

pub const BdbState = struct {
    breaks: std.StringHashMap(std.ArrayList(i64)),
    stopframe: ?Dynamic = null,
    returnframe: ?Dynamic = null,
    quitting: bool = false,
    alloc: std.mem.Allocator,

    pub fn init(alloc: std.mem.Allocator) BdbState {
        return .{
            .breaks = std.StringHashMap(std.ArrayList(i64)).init(alloc),
            .alloc = alloc,
        };
    }

    pub fn reset(self: *BdbState) void {
        self.stopframe = null;
        self.returnframe = null;
        self.quitting = false;
    }

    pub fn canonic(self: *BdbState, fn_str: []const u8) []const u8 {
        _ = self;
        return fn_str;
    }

    pub fn set_step(self: *BdbState) void {
        self.stopframe = null;
        self.returnframe = null;
        self.quitting = false;
    }

    pub fn set_next(self: *BdbState, frame: Dynamic) void {
        self.stopframe = frame;
        self.returnframe = null;
        self.quitting = false;
    }

    pub fn set_return(self: *BdbState, frame: Dynamic) void {
        self.stopframe = null;
        self.returnframe = frame;
        self.quitting = false;
    }

    pub fn set_until(self: *BdbState, frame: Dynamic) void {
        self.stopframe = frame;
        self.returnframe = null;
        self.quitting = false;
    }

    pub fn set_quit(self: *BdbState) void {
        self.stopframe = null;
        self.returnframe = null;
        self.quitting = true;
    }

    pub fn set_break(self: *BdbState, filename: []const u8, lineno: i64) void {
        var gop = self.breaks.getOrPut(filename) catch return;
        if (!gop.found_existing) {
            const key_dup = self.alloc.dupe(u8, filename) catch {
                _ = self.breaks.remove(filename);
                return;
            };
            gop.key_ptr.* = key_dup;
            gop.value_ptr.* = std.ArrayList(i64).empty;
        }
        gop.value_ptr.append(self.alloc, lineno) catch {};
    }

    pub fn clear_break(self: *BdbState, filename: []const u8, lineno: i64) void {
        if (self.breaks.getPtr(filename)) |list| {
            var i: usize = 0;
            while (i < list.items.len) {
                if (list.items[i] == lineno) {
                    _ = list.orderedRemove(i);
                } else {
                    i += 1;
                }
            }
        }
    }

    pub fn clear_all_breaks(self: *BdbState) void {
        self.breaks.clearRetainingCapacity();
    }
};

var global_bdb: ?*BdbState = null;

fn dyn_canonic(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return Dynamic.initStr("");
    return args[0];
}

fn dyn_reset(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (global_bdb) |b| b.reset();
    return Dynamic.initNone();
}

fn dyn_trace_dispatch(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len > 0) return args[0];
    return Dynamic.initNone();
}

fn dyn_dispatch_line(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len > 0) return args[0];
    return Dynamic.initNone();
}

fn dyn_set_step(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (global_bdb) |b| b.set_step();
    return Dynamic.initNone();
}

fn dyn_set_next(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (global_bdb) |b| b.set_next(if (args.len > 0) args[0] else Dynamic.initNone());
    return Dynamic.initNone();
}

fn dyn_set_return(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (global_bdb) |b| b.set_return(if (args.len > 0) args[0] else Dynamic.initNone());
    return Dynamic.initNone();
}

fn dyn_set_until(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (global_bdb) |b| b.set_until(if (args.len > 0) args[0] else Dynamic.initNone());
    return Dynamic.initNone();
}

fn dyn_set_quit(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (global_bdb) |b| b.set_quit();
    return Dynamic.initNone();
}

fn dyn_set_break(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (global_bdb) |b| {
        if (args.len > 1) {
            const fn_str = switch (args[0].value) {
                .str_type => |s| s,
                .bytes_type => |b_str| b_str,
                else => "",
            };
            b.set_break(fn_str, args[1].toInt());
        }
    }
    return Dynamic.initNone();
}

fn dyn_clear_break(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (global_bdb) |b| {
        if (args.len > 1) {
            const fn_str = switch (args[0].value) {
                .str_type => |s| s,
                .bytes_type => |b_str| b_str,
                else => "",
            };
            b.clear_break(fn_str, args[1].toInt());
        }
    }
    return Dynamic.initNone();
}

fn dyn_clear_all_breaks(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (global_bdb) |b| b.clear_all_breaks();
    return Dynamic.initNone();
}

pub fn Bdb() Dynamic {
    const alloc = std.heap.c_allocator;
    const ptr = alloc.create(BdbState) catch return Dynamic.initNone();
    ptr.* = BdbState.init(alloc);
    global_bdb = ptr;

    var d = Dynamic.initDict(alloc);
    _ = d.setDynamicItem(Dynamic.initStr("canonic"), Dynamic{ .value = .{ .func_type_slice = dyn_canonic } }) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("reset"), Dynamic{ .value = .{ .func_type_slice = dyn_reset } }) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("trace_dispatch"), Dynamic{ .value = .{ .func_type_slice = dyn_trace_dispatch } }) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("dispatch_line"), Dynamic{ .value = .{ .func_type_slice = dyn_dispatch_line } }) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("set_step"), Dynamic{ .value = .{ .func_type_slice = dyn_set_step } }) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("set_next"), Dynamic{ .value = .{ .func_type_slice = dyn_set_next } }) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("set_return"), Dynamic{ .value = .{ .func_type_slice = dyn_set_return } }) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("set_until"), Dynamic{ .value = .{ .func_type_slice = dyn_set_until } }) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("set_quit"), Dynamic{ .value = .{ .func_type_slice = dyn_set_quit } }) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("set_break"), Dynamic{ .value = .{ .func_type_slice = dyn_set_break } }) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("clear_break"), Dynamic{ .value = .{ .func_type_slice = dyn_clear_break } }) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("clear_all_breaks"), Dynamic{ .value = .{ .func_type_slice = dyn_clear_all_breaks } }) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("_ptr"), Dynamic.initObject(ptr)) catch {};
    return d;
}

fn dyn_Bdb_ctor(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    return Bdb();
}

fn dyn_Breakpoint_ctor(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const f = if (args.len > 0) args[0] else Dynamic.initStr("");
    const l = if (args.len > 1) args[1] else Dynamic.initInt(1);
    return Breakpoint(f, l);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "Bdb")) return Dynamic{ .value = .{ .func_type_slice = dyn_Bdb_ctor } };
    if (std.mem.eql(u8, attr, "Breakpoint")) return Dynamic{ .value = .{ .func_type_slice = dyn_Breakpoint_ctor } };
    if (std.mem.eql(u8, attr, "BdbQuit")) return Dynamic.initStr("BdbQuit");
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
