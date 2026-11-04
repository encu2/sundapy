const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

pub fn default_time() f64 {
    var ts: std.os.linux.timespec = undefined;
    _ = std.os.linux.clock_gettime(.MONOTONIC, &ts);
    return @as(f64, @floatFromInt(ts.sec)) + @as(f64, @floatFromInt(ts.nsec)) / 1e9;
}

pub fn default_delay(delay_sec: f64) void {
    if (delay_sec <= 0.0) return;
    const sec: i64 = @intFromFloat(delay_sec);
    const nsec: i64 = @intFromFloat((delay_sec - @as(f64, @floatFromInt(sec))) * 1e9);
    const req = std.os.linux.timespec{ .sec = sec, .nsec = nsec };
    var rem = std.os.linux.timespec{ .sec = 0, .nsec = 0 };
    _ = std.os.linux.nanosleep(&req, &rem);
}

pub const Event = struct {
    time: f64,
    priority: i64,
    action: Dynamic,
    argument: Dynamic,
    kwargs: ?Dynamic,
    sequence: usize,
    canceled: bool = false,

    pub fn toDynamic(self: *const Event, alloc: std.mem.Allocator) Dynamic {
        var d = Dynamic.initDict(alloc);
        _ = d.dictSet(Dynamic.initStr("time"), Dynamic.initFloat(self.time)) catch {};
        _ = d.dictSet(Dynamic.initStr("priority"), Dynamic.initInt(self.priority)) catch {};
        _ = d.dictSet(Dynamic.initStr("action"), self.action) catch {};
        _ = d.dictSet(Dynamic.initStr("argument"), self.argument) catch {};
        _ = d.dictSet(Dynamic.initStr("sequence"), Dynamic.initInt(@intCast(self.sequence))) catch {};
        return d;
    }
};

pub const Scheduler = struct {
    alloc: std.mem.Allocator,
    events: std.ArrayList(*Event),
    timefunc: ?Dynamic,
    delayfunc: ?Dynamic,
    seq_counter: usize,

    pub fn init(alloc: std.mem.Allocator, timefunc: ?Dynamic, delayfunc: ?Dynamic) Scheduler {
        return .{
            .alloc = alloc,
            .events = std.ArrayList(*Event).empty,
            .timefunc = timefunc,
            .delayfunc = delayfunc,
            .seq_counter = 0,
        };
    }

    pub fn getTime(self: *Scheduler) f64 {
        if (self.timefunc) |tf| {
            if (tf.value != .none_type) {
                const res = tf.builtin_call(self.alloc, &.{}, null) catch Dynamic.initFloat(default_time());
                return res.toFloat();
            }
        }
        return default_time();
    }

    pub fn delay(self: *Scheduler, secs: f64) void {
        if (self.delayfunc) |df| {
            if (df.value != .none_type) {
                var args = [_]Dynamic{Dynamic.initFloat(secs)};
                _ = df.builtin_call(self.alloc, &args, null) catch {};
                return;
            }
        }
        default_delay(secs);
    }

    fn insertSorted(self: *Scheduler, ev: *Event) !void {
        var idx: usize = 0;
        while (idx < self.events.items.len) : (idx += 1) {
            const item = self.events.items[idx];
            if (ev.time < item.time) break;
            if (ev.time == item.time) {
                if (ev.priority < item.priority) break;
                if (ev.priority == item.priority and ev.sequence < item.sequence) break;
            }
        }
        try self.events.insert(self.alloc, idx, ev);
    }

    pub fn enterabs(self: *Scheduler, time_val: f64, priority_val: i64, action: Dynamic, argument: Dynamic, kwargs: ?Dynamic) !*Event {
        self.seq_counter += 1;
        const ev = try self.alloc.create(Event);
        ev.* = .{
            .time = time_val,
            .priority = priority_val,
            .action = action,
            .argument = argument,
            .kwargs = kwargs,
            .sequence = self.seq_counter,
            .canceled = false,
        };
        try self.insertSorted(ev);
        return ev;
    }

    pub fn enter(self: *Scheduler, delay_val: f64, priority_val: i64, action: Dynamic, argument: Dynamic, kwargs: ?Dynamic) !*Event {
        const target_time = self.getTime() + delay_val;
        return self.enterabs(target_time, priority_val, action, argument, kwargs);
    }

    pub fn cancel(self: *Scheduler, ev: *Event) !void {
        for (self.events.items, 0..) |item, i| {
            if (item == ev) {
                _ = self.events.orderedRemove(i);
                ev.canceled = true;
                return;
            }
        }
        return error.ValueError;
    }

    pub fn empty(self: *const Scheduler) bool {
        return self.events.items.len == 0;
    }

    pub fn run(self: *Scheduler, blocking: bool) !void {
        while (self.events.items.len > 0) {
            const ev = self.events.items[0];
            const now = self.getTime();
            if (now < ev.time) {
                if (!blocking) return;
                self.delay(ev.time - now);
            } else {
                _ = self.events.orderedRemove(0);
                if (!ev.canceled) {
                    var args_slice: []const Dynamic = &.{};
                    if (ev.argument.value == .tuple_type) {
                        args_slice = ev.argument.value.tuple_type.items;
                    } else if (ev.argument.value == .list_type) {
                        args_slice = ev.argument.value.list_type.items.items;
                    }
                    _ = ev.action.builtin_call(self.alloc, args_slice, ev.kwargs) catch {};
                }
            }
        }
    }

    pub fn getQueue(self: *Scheduler) Dynamic {
        var list = std.ArrayList(Dynamic).empty;
        for (self.events.items) |ev| {
            list.append(self.alloc, ev.toDynamic(self.alloc)) catch {};
        }
        return Dynamic{ .value = .{ .list_type = .{ .items = list } } };
    }
};

var last_scheduler: ?*Scheduler = null;

fn hasSelf(args: []const Dynamic) bool {
    if (args.len > 0 and args[0].value == .dict_type) {
        if (args[0].dictGet(Dynamic.initStr("_ptr")) catch null) |p| {
            return p.value == .py_obj_type and p.value.py_obj_type != null;
        }
    }
    return false;
}

fn resolveSched(args: []const Dynamic) ?*Scheduler {
    if (hasSelf(args)) {
        const p = args[0].dictGet(Dynamic.initStr("_ptr")) catch null;
        if (p != null and p.?.value == .py_obj_type and p.?.value.py_obj_type != null) {
            return @ptrCast(@alignCast(p.?.value.py_obj_type));
        }
    }
    return last_scheduler;
}

fn dyn_sched_enterabs(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    _ = kwargs;
    const s = resolveSched(args) orelse return error.ValueError;
    const offset: usize = if (hasSelf(args)) 1 else 0;
    const time_val = if (args.len > offset) args[offset].toFloat() else 0.0;
    const prio_val = if (args.len > offset + 1) args[offset + 1].toInt() else 0;
    const action = if (args.len > offset + 2) args[offset + 2] else Dynamic.initNone();
    const argument = if (args.len > offset + 3) args[offset + 3] else Dynamic.initTuple(alloc, &.{});
    const kw = if (args.len > offset + 4) args[offset + 4] else null;
    const ev = try s.enterabs(time_val, prio_val, action, argument, kw);
    var d = ev.toDynamic(alloc);
    _ = try d.dictSet(Dynamic.initStr("_ev_ptr"), Dynamic.initObject(ev));
    return d;
}

fn dyn_sched_enter(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    _ = kwargs;
    const s = resolveSched(args) orelse return error.ValueError;
    const offset: usize = if (hasSelf(args)) 1 else 0;
    const delay_val = if (args.len > offset) args[offset].toFloat() else 0.0;
    const prio_val = if (args.len > offset + 1) args[offset + 1].toInt() else 0;
    const action = if (args.len > offset + 2) args[offset + 2] else Dynamic.initNone();
    const argument = if (args.len > offset + 3) args[offset + 3] else Dynamic.initTuple(alloc, &.{});
    const kw = if (args.len > offset + 4) args[offset + 4] else null;
    const ev = try s.enter(delay_val, prio_val, action, argument, kw);
    var d = ev.toDynamic(alloc);
    _ = try d.dictSet(Dynamic.initStr("_ev_ptr"), Dynamic.initObject(ev));
    return d;
}

fn dyn_sched_cancel(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const s = resolveSched(args) orelse return error.ValueError;
    const offset: usize = if (hasSelf(args)) 1 else 0;
    if (args.len > offset) {
        const ev_dyn = args[offset];
        if (ev_dyn.value == .dict_type) {
            if (ev_dyn.dictGet(Dynamic.initStr("_ev_ptr")) catch null) |p| {
                if (p.value == .py_obj_type and p.value.py_obj_type != null) {
                    const ev: *Event = @ptrCast(@alignCast(p.value.py_obj_type));
                    try s.cancel(ev);
                    return Dynamic.initNone();
                }
            }
        }
    }
    return error.ValueError;
}

fn dyn_sched_empty(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const s = resolveSched(args) orelse return Dynamic.initBool(true);
    return Dynamic.initBool(s.empty());
}

fn dyn_sched_run(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const s = resolveSched(args) orelse return error.ValueError;
    const offset: usize = if (hasSelf(args)) 1 else 0;
    const blocking = if (args.len > offset) args[offset].toBool() else true;
    try s.run(blocking);
    return Dynamic.initNone();
}

fn dyn_sched_queue(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const s = resolveSched(args) orelse return Dynamic.initList(.empty);
    return s.getQueue();
}

pub fn scheduler(timefunc: anytype, delayfunc: anytype) Dynamic {
    const alloc = std.heap.c_allocator;
    const tf_d = Dynamic.fromAny(timefunc);
    const df_d = Dynamic.fromAny(delayfunc);

    const s = alloc.create(Scheduler) catch unreachable;
    s.* = Scheduler.init(alloc, if (tf_d.value == .none_type) null else tf_d, if (df_d.value == .none_type) null else df_d);
    last_scheduler = s;

    var d = Dynamic.initDict(alloc);
    _ = d.dictSet(Dynamic.initStr("enterabs"), Dynamic{ .value = .{ .func_type_slice = dyn_sched_enterabs } }) catch {};
    _ = d.dictSet(Dynamic.initStr("enter"), Dynamic{ .value = .{ .func_type_slice = dyn_sched_enter } }) catch {};
    _ = d.dictSet(Dynamic.initStr("cancel"), Dynamic{ .value = .{ .func_type_slice = dyn_sched_cancel } }) catch {};
    _ = d.dictSet(Dynamic.initStr("empty"), Dynamic{ .value = .{ .func_type_slice = dyn_sched_empty } }) catch {};
    _ = d.dictSet(Dynamic.initStr("run"), Dynamic{ .value = .{ .func_type_slice = dyn_sched_run } }) catch {};
    _ = d.dictSet(Dynamic.initStr("queue"), Dynamic{ .value = .{ .func_type_slice = dyn_sched_queue } }) catch {};
    _ = d.dictSet(Dynamic.initStr("_ptr"), Dynamic.initObject(s)) catch {};
    return d;
}

fn dyn_scheduler(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const tf = if (args.len > 0) args[0] else Dynamic.initNone();
    const df = if (args.len > 1) args[1] else Dynamic.initNone();
    return scheduler(tf, df);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "scheduler")) return Dynamic{ .value = .{ .func_type_slice = dyn_scheduler } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
