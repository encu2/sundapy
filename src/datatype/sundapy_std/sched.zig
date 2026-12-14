const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

pub fn default_time() f64 {
    var ts: std.os.linux.timespec = undefined;
    _ = std.os.linux.clock_gettime(.MONOTONIC, &ts);
    return @as(f64, @floatFromInt(ts.sec)) + @as(f64, @floatFromInt(ts.nsec)) / 1e9;
}

pub fn default_delay(delay_sec: f64) void {
    if (std.math.isNan(delay_sec) or delay_sec <= 0.0) return;
    const clamped = @min(delay_sec, 315_360_000.0);
    const sec_i: i64 = @intFromFloat(clamped);
    const rem_f = @max(0.0, (clamped - @as(f64, @floatFromInt(sec_i))) * 1e9);
    const nsec_i: i64 = @min(@as(i64, 999_999_999), @as(i64, @intFromFloat(rem_f)));
    const max_sec = std.math.maxInt(@FieldType(std.os.linux.timespec, "sec"));
    var req = std.os.linux.timespec{
        .sec = @intCast(@min(sec_i, max_sec)),
        .nsec = @intCast(nsec_i),
    };
    var rem = std.os.linux.timespec{ .sec = 0, .nsec = 0 };
    while (true) {
        const rc = std.os.linux.nanosleep(&req, &rem);
        const s_rc: isize = @bitCast(rc);
        if (s_rc >= 0) break;
        if (-s_rc == 4) {
            req = rem;
            continue;
        }
        break;
    }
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
        if (std.math.isNan(time_val)) return error.ValueError;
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
        errdefer self.alloc.destroy(ev);
        try self.insertSorted(ev);
        return ev;
    }

    pub fn enter(self: *Scheduler, delay_val: f64, priority_val: i64, action: Dynamic, argument: Dynamic, kwargs: ?Dynamic) !*Event {
        if (std.math.isNan(delay_val)) return error.ValueError;
        return self.enterabs(self.getTime() + delay_val, priority_val, action, argument, kwargs);
    }

    pub fn cancel(self: *Scheduler, ev: *Event) !void {
        return self.cancelBySeq(ev.sequence);
    }

    pub fn cancelBySeq(self: *Scheduler, seq: usize) !void {
        for (self.events.items, 0..) |item, i| {
            if (item.sequence == seq) {
                _ = self.events.orderedRemove(i);
                self.alloc.destroy(item);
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
                const action = ev.action;
                const argument = ev.argument;
                const kwargs = ev.kwargs;
                const canceled = ev.canceled;
                self.alloc.destroy(ev);
                if (!canceled) {
                    var args_slice: []const Dynamic = &.{};
                    if (argument.value == .tuple_type) {
                        args_slice = argument.value.tuple_type.items;
                    } else if (argument.value == .list_type) {
                        args_slice = argument.value.list_type.items.items;
                    }
                    _ = action.builtin_call(self.alloc, args_slice, kwargs) catch {};
                }
            }
        }
    }

    pub fn getQueue(self: *Scheduler) Dynamic {
        var list = std.ArrayList(Dynamic).empty;
        for (self.events.items) |ev| {
            list.append(self.alloc, ev.toDynamic(self.alloc)) catch {};
        }
        return Dynamic.initList(list);
    }
};

fn resolveSched(args: []const Dynamic) ?*Scheduler {
    if (args.len > 0 and args[0].value == .dict_type) {
        if (args[0].dictGet(Dynamic.initStr("_ptr")) catch null) |p| {
            if (p.value == .py_obj_type and p.value.py_obj_type != null) {
                return @ptrCast(@alignCast(p.value.py_obj_type));
            }
        }
    }
    return null;
}

fn dyn_sched_enterabs(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    _ = kwargs;
    const s = resolveSched(args) orelse return error.ValueError;
    const time_val = if (args.len > 1) args[1].toFloat() else 0.0;
    const prio_val = if (args.len > 2) args[2].toInt() else 0;
    const action = if (args.len > 3) args[3] else Dynamic.initNone();
    const argument = if (args.len > 4) args[4] else Dynamic.initTuple(alloc, &.{});
    const kw = if (args.len > 5) args[5] else null;
    const ev = try s.enterabs(time_val, prio_val, action, argument, kw);
    return ev.toDynamic(alloc);
}

fn dyn_sched_enter(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    _ = kwargs;
    const s = resolveSched(args) orelse return error.ValueError;
    const delay_val = if (args.len > 1) args[1].toFloat() else 0.0;
    const prio_val = if (args.len > 2) args[2].toInt() else 0;
    const action = if (args.len > 3) args[3] else Dynamic.initNone();
    const argument = if (args.len > 4) args[4] else Dynamic.initTuple(alloc, &.{});
    const kw = if (args.len > 5) args[5] else null;
    const ev = try s.enter(delay_val, prio_val, action, argument, kw);
    return ev.toDynamic(alloc);
}

fn dyn_sched_cancel(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const s = resolveSched(args) orelse return error.ValueError;
    if (args.len > 1 and args[1].value == .dict_type) {
        if (args[1].dictGet(Dynamic.initStr("sequence")) catch null) |seq_d| {
            const seq_i = seq_d.toInt();
            if (seq_i < 0 or seq_i > std.math.maxInt(usize)) return error.ValueError;
            try s.cancelBySeq(@intCast(seq_i));
            return Dynamic.initNone();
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
    const blocking = if (args.len > 1) args[1].toBool() else true;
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

    const s = alloc.create(Scheduler) catch return Dynamic.initNone();
    s.* = Scheduler.init(alloc, if (tf_d.value == .none_type) null else tf_d, if (df_d.value == .none_type) null else df_d);

    var d = Dynamic.initDict(alloc);
    _ = d.dictSet(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true)) catch {};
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
