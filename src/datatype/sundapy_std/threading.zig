const std = @import("std");
const dynamic = @import("datatype/dynamic.zig");
const arena_rt = @import("datatype/arena.zig");
const sync = @import("datatype/dynamic/sync.zig");
const zig_obj = @import("datatype/dynamic/zig_obj.zig");
const Dynamic = dynamic.Dynamic;

fn parseWaitTimeoutNs(d: Dynamic) ?u64 {
    if (d.isNone()) return null;
    const sec = d.toFloat();
    if (std.math.isNan(sec) or sec <= 0.0) return 0;
    const clamped = @min(sec, 315_360_000.0);
    return @intFromFloat(clamped * 1_000_000_000.0);
}

fn parseAcquireTimeoutNs(d: Dynamic) ?u64 {
    if (d.isNone()) return null;
    const sec = d.toFloat();
    if (sec == -1.0) return null;
    if (std.math.isNan(sec) or sec <= 0.0) return 0;
    const clamped = @min(sec, 315_360_000.0);
    return @intFromFloat(clamped * 1_000_000_000.0);
}

const AcquireOpts = struct { blocking: bool, timeout_ns: ?u64 };
fn parseAcquireOpts(args: []const Dynamic, kwargs: ?Dynamic) AcquireOpts {
    const blk_arg = kwGet(kwargs, "blocking") orelse if (args.len > 0) args[0] else Dynamic.initNone();
    const blocking = if (!blk_arg.isNone()) blk_arg.toBool() else true;
    const to_arg = kwGet(kwargs, "timeout") orelse if (args.len > 1) args[1] else Dynamic.initNone();
    return .{ .blocking = blocking, .timeout_ns = parseAcquireTimeoutNs(to_arg) };
}

pub const Lock = struct {
    pub const __sundapy_class_name__: []const u8 = "lock";
    mu: *sync.Mutex,

    pub fn __init__(self: *Lock) anyerror!void {
        const m = try arena_rt.default_alloc.create(sync.Mutex);
        m.* = .{};
        self.mu = m;
    }

    pub fn acquire(self: Lock, args: []const Dynamic, kwargs: ?Dynamic) Dynamic {
        const opt = parseAcquireOpts(args, kwargs);
        if (!opt.blocking) return Dynamic.initBool(self.mu.tryLock());
        if (opt.timeout_ns) |tns| return Dynamic.initBool(self.mu.lockTimeoutNs(tns));
        self.mu.lock();
        return Dynamic.initBool(true);
    }

    pub fn release(self: Lock) anyerror!Dynamic {
        if (!self.mu.isLocked()) return error.RuntimeError;
        self.mu.unlock();
        return Dynamic.initNone();
    }

    pub fn locked(self: Lock) bool { return self.mu.isLocked(); }
    pub fn __enter__(self: Lock) Dynamic { self.mu.lock(); return Dynamic.initBool(true); }
    pub fn __exit__(self: Lock) Dynamic { self.mu.unlock(); return Dynamic.initBool(false); }
};
pub const LockObj = Lock;

pub const RLock = struct {
    pub const __sundapy_class_name__: []const u8 = "RLock";
    rl: *sync.RLock,

    pub fn __init__(self: *RLock) anyerror!void {
        const r = try arena_rt.default_alloc.create(sync.RLock);
        r.* = .{};
        self.rl = r;
    }

    pub fn acquire(self: RLock, args: []const Dynamic, kwargs: ?Dynamic) Dynamic {
        const opt = parseAcquireOpts(args, kwargs);
        if (!opt.blocking) return Dynamic.initBool(self.rl.tryLock());
        if (opt.timeout_ns) |tns| return Dynamic.initBool(self.rl.lockTimeoutNs(tns));
        self.rl.lock();
        return Dynamic.initBool(true);
    }

    pub fn release(self: RLock) anyerror!Dynamic {
        if (!self.rl.unlock()) return error.RuntimeError;
        return Dynamic.initNone();
    }

    pub fn __enter__(self: RLock) Dynamic { self.rl.lock(); return Dynamic.initBool(true); }
    pub fn __exit__(self: RLock) Dynamic { _ = self.rl.unlock(); return Dynamic.initBool(false); }
};
pub const RLockObj = RLock;

pub const Event = struct {
    pub const __sundapy_class_name__: []const u8 = "Event";
    ev: *sync.Event,

    pub fn __init__(self: *Event) anyerror!void {
        const e = try arena_rt.default_alloc.create(sync.Event);
        e.* = .{};
        self.ev = e;
    }

    pub fn is_set(self: Event) bool { return self.ev.isSet(); }
    pub fn isSet(self: Event) bool { return self.ev.isSet(); }
    pub fn set(self: Event) Dynamic { self.ev.set(); return Dynamic.initNone(); }
    pub fn clear(self: Event) Dynamic { self.ev.clear(); return Dynamic.initNone(); }
    pub fn wait(self: Event, args: []const Dynamic, kwargs: ?Dynamic) Dynamic {
        const to_arg = kwGet(kwargs, "timeout") orelse if (args.len > 0) args[0] else Dynamic.initNone();
        return Dynamic.initBool(self.ev.wait(parseWaitTimeoutNs(to_arg)));
    }
};
pub const EventObj = Event;

const CondState = struct {
    mu: sync.Mutex = .{},
    cond: sync.Cond = .{},
};

pub const Condition = struct {
    pub const __sundapy_class_name__: []const u8 = "Condition";
    st: *CondState,

    pub fn __init__(self: *Condition) anyerror!void {
        const s = try arena_rt.default_alloc.create(CondState);
        s.* = .{};
        self.st = s;
    }

    pub fn acquire(self: Condition, args: []const Dynamic, kwargs: ?Dynamic) Dynamic {
        const opt = parseAcquireOpts(args, kwargs);
        if (!opt.blocking) return Dynamic.initBool(self.st.mu.tryLock());
        if (opt.timeout_ns) |tns| return Dynamic.initBool(self.st.mu.lockTimeoutNs(tns));
        self.st.mu.lock();
        return Dynamic.initBool(true);
    }

    pub fn release(self: Condition) Dynamic {
        self.st.mu.unlock();
        return Dynamic.initNone();
    }

    pub fn wait(self: Condition, args: []const Dynamic, kwargs: ?Dynamic) Dynamic {
        const to_arg = kwGet(kwargs, "timeout") orelse if (args.len > 0) args[0] else Dynamic.initNone();
        return Dynamic.initBool(self.st.cond.waitTimeoutNs(&self.st.mu, parseWaitTimeoutNs(to_arg)));
    }

    pub fn notify(self: Condition, args: []const Dynamic, kwargs: ?Dynamic) Dynamic {
        const n_arg = kwGet(kwargs, "n") orelse if (args.len > 0) args[0] else Dynamic.initNone();
        const n = if (n_arg.isNone()) @as(i64, 1) else n_arg.toInt();
        if (n <= 0) return Dynamic.initNone();
        if (n == 1) self.st.cond.notifyOne() else self.st.cond.notifyN(@intCast(@min(n, @as(i64, std.math.maxInt(i32)))));
        return Dynamic.initNone();
    }

    pub fn notify_all(self: Condition) Dynamic { self.st.cond.notifyAll(); return Dynamic.initNone(); }
    pub fn notifyAll(self: Condition) Dynamic { return self.notify_all(); }
    pub fn __enter__(self: Condition) Dynamic { self.st.mu.lock(); return Dynamic.initBool(true); }
    pub fn __exit__(self: Condition) Dynamic { self.st.mu.unlock(); return Dynamic.initBool(false); }
};
pub const ConditionObj = Condition;

pub const Thread = struct {
    pub const __sundapy_class_name__: []const u8 = "Thread";

    target: Dynamic = Dynamic.initNone(),
    args: Dynamic = Dynamic.initNone(),
    kwargs: ?Dynamic = null,
    daemon: bool = false,
    name: []const u8 = "Thread",
    thread: ?std.Thread = null,
    started: bool = false,
    done_ev: sync.Event = .{},
    alive: std.atomic.Value(bool) = .init(false),

    pub fn __init__(self: *Thread, target: anytype, args: anytype) anyerror!Dynamic {
        self.target = Dynamic.fromAny(target);
        self.args = Dynamic.fromAny(args);
        self.kwargs = null;
        self.thread = null;
        self.started = false;
        self.done_ev.clear();
        self.alive.store(false, .release);
        return Dynamic.initNone();
    }

    pub fn start(self: *Thread) anyerror!Dynamic {
        if (self.started or self.thread != null) return error.RuntimeError;
        self.started = true;
        self.done_ev.clear();
        self.alive.store(true, .release);
        self.thread = try std.Thread.spawn(.{}, struct {
            fn worker(th: *Thread) void {
                defer {
                    th.alive.store(false, .release);
                    th.done_ev.set();
                }
                defer arena_rt.deinitThreadArenas();
                defer @import("datatype/rt_strict_ops.zig")._sundapy_strict_flush();
                const alloc = arena_rt.default_alloc;
                const a = th.args;
                switch (a.value) {
                    .list_type => |l| _ = th.target.builtin_call(alloc, l.items.items, th.kwargs) catch {},
                    .tuple_type => |t| _ = th.target.builtin_call(alloc, t.items, th.kwargs) catch {},
                    else => {
                        var empty = [_]Dynamic{};
                        _ = th.target.builtin_call(alloc, &empty, th.kwargs) catch {};
                    },
                }
            }
        }.worker, .{self});
        return Dynamic.initNone();
    }

    pub fn join(self: *Thread, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
        const timeout_arg = kwGet(kwargs, "timeout") orelse if (args.len > 0) args[0] else Dynamic.initNone();
        if (self.thread) |*t| {
            if (!timeout_arg.isNone()) {
                if (!self.done_ev.wait(parseWaitTimeoutNs(timeout_arg))) return Dynamic.initNone();
            }
            t.join();
            self.thread = null;
        }
        return Dynamic.initNone();
    }

    pub fn is_alive(self: *const Thread) bool { return self.alive.load(.acquire); }
};

fn kwGet(kwargs: ?Dynamic, key: []const u8) ?Dynamic {
    if (kwargs) |kw| if (kw.value == .dict_type) return kw.value.dict_type.get(Dynamic.initStr(key));
    return null;
}

fn fn_Thread(_: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    const th = try arena_rt.default_alloc.create(Thread);
    th.* = .{};
    if (args.len > 1 and !args[1].isNone()) th.target = args[1] else if (args.len > 0 and args[0].isFunction()) th.target = args[0];
    if (args.len > 3 and !args[3].isNone()) th.args = args[3];
    if (kwGet(kwargs, "target")) |t| th.target = t;
    if (kwGet(kwargs, "args")) |a| th.args = a;
    if (kwGet(kwargs, "kwargs")) |k| th.kwargs = k;
    if (kwGet(kwargs, "daemon")) |d| th.daemon = d.toBool();
    if (kwGet(kwargs, "name")) |n| if (n.value == .str_type) { th.name = n.value.str_type; };
    return zig_obj.initZigObjPtr(Thread, th);
}

fn fn_Lock(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const lk = try arena_rt.default_alloc.create(Lock);
    errdefer arena_rt.default_alloc.destroy(lk);
    try lk.__init__();
    return zig_obj.initZigObjPtr(Lock, lk);
}

fn fn_RLock(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const rl = try arena_rt.default_alloc.create(RLock);
    errdefer arena_rt.default_alloc.destroy(rl);
    try rl.__init__();
    return zig_obj.initZigObjPtr(RLock, rl);
}

fn fn_Event(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const ev = try arena_rt.default_alloc.create(Event);
    errdefer arena_rt.default_alloc.destroy(ev);
    try ev.__init__();
    return zig_obj.initZigObjPtr(Event, ev);
}

fn fn_Condition(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const c = try arena_rt.default_alloc.create(Condition);
    errdefer arena_rt.default_alloc.destroy(c);
    try c.__init__();
    return zig_obj.initZigObjPtr(Condition, c);
}

pub fn spawn(target: Dynamic) anyerror!Dynamic {
    const t = try std.Thread.spawn(.{}, struct {
        fn worker(tgt: Dynamic) void {
            defer @import("datatype/rt_strict_ops.zig")._sundapy_strict_flush();
            defer arena_rt.deinitThreadArenas();
            var args_arr = [_]Dynamic{};
            _ = tgt.builtin_call(arena_rt.default_alloc, &args_arr, null) catch {};
        }
    }.worker, .{target});
    t.detach();
    return Dynamic.initNone();
}

pub fn get_ident() i64 { return sync.currentTid(); }

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "Thread")) return .{ .value = .{ .func_type_slice = fn_Thread } };
    if (std.mem.eql(u8, attr, "Lock")) return .{ .value = .{ .func_type_slice = fn_Lock } };
    if (std.mem.eql(u8, attr, "RLock")) return .{ .value = .{ .func_type_slice = fn_RLock } };
    if (std.mem.eql(u8, attr, "Event")) return .{ .value = .{ .func_type_slice = fn_Event } };
    if (std.mem.eql(u8, attr, "Condition")) return .{ .value = .{ .func_type_slice = fn_Condition } };
    if (std.mem.eql(u8, attr, "spawn")) return dynamic.toDynamicFunc(spawn);
    if (std.mem.eql(u8, attr, "get_ident")) return .{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initInt(get_ident()); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
