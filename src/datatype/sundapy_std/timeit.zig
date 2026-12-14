const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

pub fn default_timer() f64 {
    var threaded = std.Io.Threaded.init_single_threaded;
    const io = threaded.io();
    const ts = std.Io.Clock.Timestamp.now(io, .awake);
    const ns = ts.raw.nanoseconds;
    return @as(f64, @floatFromInt(ns)) / 1e9;
}

pub const Timer = struct {
    alloc: std.mem.Allocator,
    stmt: Dynamic,
    setup: Dynamic,
    timer: ?Dynamic,

    pub fn init(alloc: std.mem.Allocator, stmt: Dynamic, setup: Dynamic, timer: ?Dynamic) Timer {
        return .{
            .alloc = alloc,
            .stmt = stmt,
            .setup = setup,
            .timer = timer,
        };
    }

    fn getNow(self: *Timer) f64 {
        if (self.timer) |t| {
            if (t.value != .none_type) {
                const res = t.builtin_call(self.alloc, &.{}, null) catch Dynamic.initFloat(default_timer());
                return res.toFloat();
            }
        }
        return default_timer();
    }

    pub fn timeit(self: *Timer, number: i64) f64 {
        // Run setup if callable
        if (self.setup.isFunction() or self.setup.value == .py_obj_type) {
            _ = self.setup.builtin_call(self.alloc, &.{}, null) catch {};
        }

        const is_callable = self.stmt.isFunction() or self.stmt.value == .py_obj_type;
        const count: usize = if (number > 0) (std.math.cast(usize, number) orelse std.math.maxInt(usize)) else 1;

        const t0 = self.getNow();
        var i: usize = 0;
        if (is_callable) {
            while (i < count) : (i += 1) {
                _ = self.stmt.builtin_call(self.alloc, &.{}, null) catch {};
            }
        } else {
            // Emulate fast loop if string statement
            while (i < count) : (i += 1) {
                std.mem.doNotOptimizeAway(i);
            }
        }
        const t1 = self.getNow();
        return @max(0.0, t1 - t0);
    }

    pub fn repeat(self: *Timer, rep_count: i64, number: i64) Dynamic {
        const reps: usize = if (rep_count > 0) (std.math.cast(usize, rep_count) orelse std.math.maxInt(usize)) else 5;
        var list = std.ArrayList(Dynamic).empty;
        var i: usize = 0;
        while (i < reps) : (i += 1) {
            const val = self.timeit(number);
            list.append(self.alloc, Dynamic.initFloat(val)) catch {};
        }
        return Dynamic.initList(list);
    }

    pub fn autorange(self: *Timer) Dynamic {
        var n: i64 = 1;
        while (true) {
            const elapsed = self.timeit(n);
            if (elapsed >= 0.2) {
                var pair = [_]Dynamic{ Dynamic.initInt(n), Dynamic.initFloat(elapsed) };
                return Dynamic.initTuple(self.alloc, &pair);
            }
            n *= 10;
            if (n >= 1_000_000_000) {
                var pair = [_]Dynamic{ Dynamic.initInt(n), Dynamic.initFloat(elapsed) };
                return Dynamic.initTuple(self.alloc, &pair);
            }
        }
    }
};

var last_timer: std.atomic.Value(?*Timer) = .init(null);

fn resolveTimer(args: []const Dynamic) ?*Timer {
    if (args.len > 0 and args[0].value == .dict_type) {
        if (args[0].dictGet(Dynamic.initStr("_ptr")) catch null) |p| {
            if (p.value == .py_obj_type and p.value.py_obj_type != null) {
                return @ptrCast(@alignCast(p.value.py_obj_type));
            }
        }
    }
    return last_timer.load(.acquire);
}

fn dyn_timer_timeit(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const t = resolveTimer(args) orelse return Dynamic.initFloat(0.0);
    const offset: usize = if (args.len > 0 and args[0].value == .dict_type) 1 else 0;
    const num = if (args.len > offset) args[offset].toInt() else 1000000;
    return Dynamic.initFloat(t.timeit(num));
}

fn dyn_timer_repeat(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const t = resolveTimer(args) orelse return Dynamic.initList(.empty);
    const offset: usize = if (args.len > 0 and args[0].value == .dict_type) 1 else 0;
    const rep = if (args.len > offset) args[offset].toInt() else 5;
    const num = if (args.len > offset + 1) args[offset + 1].toInt() else 1000000;
    return t.repeat(rep, num);
}

fn dyn_timer_autorange(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const t = resolveTimer(args) orelse return Dynamic.initNone();
    return t.autorange();
}

pub fn createTimer(stmt: Dynamic, setup: Dynamic, timer: ?Dynamic) Dynamic {
    const alloc = std.heap.c_allocator;
    const t = alloc.create(Timer) catch return Dynamic.initNone();
    t.* = Timer.init(alloc, stmt, setup, timer);
    last_timer.store(t, .release);

    var d = Dynamic.initDict(alloc);
    _ = d.dictSet(Dynamic.initStr("timeit"), Dynamic{ .value = .{ .func_type_slice = dyn_timer_timeit } }) catch {};
    _ = d.dictSet(Dynamic.initStr("repeat"), Dynamic{ .value = .{ .func_type_slice = dyn_timer_repeat } }) catch {};
    _ = d.dictSet(Dynamic.initStr("autorange"), Dynamic{ .value = .{ .func_type_slice = dyn_timer_autorange } }) catch {};
    _ = d.dictSet(Dynamic.initStr("_ptr"), Dynamic.initObject(t)) catch {};
    return d;
}

pub fn timeit(stmt: anytype, setup: anytype, timer: anytype, number: anytype, globals: anytype) f64 {
    _ = globals;
    const alloc = std.heap.c_allocator;
    var t = Timer.init(alloc, Dynamic.fromAny(stmt), Dynamic.fromAny(setup), Dynamic.fromAny(timer));
    return t.timeit(Dynamic.fromAny(number).toInt());
}

pub fn repeat(stmt: anytype, setup: anytype, timer: anytype, rep_count: anytype, number: anytype, globals: anytype) Dynamic {
    _ = globals;
    const alloc = std.heap.c_allocator;
    var t = Timer.init(alloc, Dynamic.fromAny(stmt), Dynamic.fromAny(setup), Dynamic.fromAny(timer));
    return t.repeat(Dynamic.fromAny(rep_count).toInt(), Dynamic.fromAny(number).toInt());
}

fn dyn_timeit(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const s = if (args.len > 0) args[0] else Dynamic.initStr("pass");
    const setup = if (args.len > 1) args[1] else Dynamic.initStr("pass");
    const timer = if (args.len > 2) args[2] else Dynamic.initNone();
    const num = if (args.len > 3) args[3].toInt() else 1000000;
    const globals = if (args.len > 4) args[4] else Dynamic.initNone();
    return Dynamic.initFloat(timeit(s, setup, timer, num, globals));
}

fn dyn_repeat(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const s = if (args.len > 0) args[0] else Dynamic.initStr("pass");
    const setup = if (args.len > 1) args[1] else Dynamic.initStr("pass");
    const timer = if (args.len > 2) args[2] else Dynamic.initNone();
    const reps = if (args.len > 3) args[3].toInt() else 5;
    const num = if (args.len > 4) args[4].toInt() else 1000000;
    const globals = if (args.len > 5) args[5] else Dynamic.initNone();
    return repeat(s, setup, timer, reps, num, globals);
}

fn dyn_Timer_class(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const s = if (args.len > 0) args[0] else Dynamic.initStr("pass");
    const setup = if (args.len > 1) args[1] else Dynamic.initStr("pass");
    const timer = if (args.len > 2) args[2] else null;
    return createTimer(s, setup, timer);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "default_timer")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initFloat(default_timer()); } }.f } };
    if (std.mem.eql(u8, attr, "timeit")) return Dynamic{ .value = .{ .func_type_slice = dyn_timeit } };
    if (std.mem.eql(u8, attr, "repeat")) return Dynamic{ .value = .{ .func_type_slice = dyn_repeat } };
    if (std.mem.eql(u8, attr, "Timer")) return Dynamic{ .value = .{ .func_type_slice = dyn_Timer_class } };
    if (std.mem.eql(u8, attr, "pmc_measure")) return @import("profiling.zig").builtin_getattr("pmc_measure");
    if (std.mem.eql(u8, attr, "pmc_cycles")) return @import("profiling.zig").builtin_getattr("read_cycles");
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
