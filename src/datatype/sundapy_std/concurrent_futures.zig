const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;
const arena_rt = @import("datatype/arena.zig");
const linux = std.os.linux;

pub const FIRST_COMPLETED: i64 = 1;
pub const FIRST_EXCEPTION: i64 = 2;
pub const ALL_COMPLETED: i64 = 3;
pub const TimeoutError = error.TimeoutError;
pub const CancelledError = error.CancelledError;

pub const FutureState = enum { pending, running, finished, cancelled };

fn monotonicNs() i128 {
    var ts: linux.timespec = undefined;
    _ = linux.clock_gettime(.MONOTONIC, &ts);
    return @as(i128, ts.sec) * 1_000_000_000 + @as(i128, ts.nsec);
}

fn futexWait(seq: *std.atomic.Value(u32), expected: u32, rem_ns: ?i128) void {
    if (rem_ns) |ns| {
        if (ns <= 0) return;
        const capped = @min(ns, @as(i128, std.math.maxInt(isize)) * 1_000_000_000);
        const req = linux.timespec{ .sec = @intCast(@divTrunc(capped, 1_000_000_000)), .nsec = @intCast(@mod(capped, 1_000_000_000)) };
        _ = linux.futex_4arg(&seq.raw, .{ .cmd = .WAIT, .private = true }, expected, &req);
    } else {
        _ = linux.futex_4arg(&seq.raw, .{ .cmd = .WAIT, .private = true }, expected, null);
    }
}

fn futexWakeAll(seq: *std.atomic.Value(u32)) void {
    _ = seq.fetchAdd(1, .release);
    _ = linux.futex_3arg(&seq.raw, .{ .cmd = .WAKE, .private = true }, std.math.maxInt(i32));
}

pub const Future = struct {
    alloc: std.mem.Allocator,
    mutex: @import("datatype/dynamic/sync.zig").Mutex,
    state: FutureState,
    result_val: Dynamic,
    futex_seq: std.atomic.Value(u32),

    pub fn init(alloc: std.mem.Allocator) Future {
        return .{ .alloc = alloc, .mutex = .{}, .state = .pending, .result_val = Dynamic.initNone(), .futex_seq = std.atomic.Value(u32).init(0) };
    }
    fn lock(self: *Future) void { self.mutex.lock(); }
    pub fn done(self: *Future) bool { self.lock(); defer self.mutex.unlock(); return self.state == .finished or self.state == .cancelled; }
    pub fn cancelled(self: *Future) bool { self.lock(); defer self.mutex.unlock(); return self.state == .cancelled; }
    pub fn running(self: *Future) bool { self.lock(); defer self.mutex.unlock(); return self.state == .running; }
    pub fn cancel(self: *Future) bool {
        self.lock();
        if (self.state == .pending) { self.state = .cancelled; self.mutex.unlock(); futexWakeAll(&self.futex_seq); return true; }
        self.mutex.unlock();
        return false;
    }
    pub fn set_result(self: *Future, val: Dynamic) void {
        self.lock();
        if (self.state == .cancelled) { self.mutex.unlock(); return; }
        self.result_val = val;
        self.state = .finished;
        self.mutex.unlock();
        futexWakeAll(&self.futex_seq);
    }
    pub fn result(self: *Future, timeout_d: Dynamic) !Dynamic {
        var has_deadline = false;
        var deadline_ns: i128 = 0;
        if (timeout_d.value != .none_type) {
            const t = timeout_d.toFloat();
            if (std.math.isNan(t)) return error.ValueError;
            if (!(std.math.isInf(t) and t > 0)) {
                has_deadline = true;
                deadline_ns = if (t <= 0.0) monotonicNs() else monotonicNs() + @as(i128, @intFromFloat(@min(t, 1e9) * 1e9));
            }
        }
        while (true) {
            const seq = self.futex_seq.load(.acquire);
            self.lock();
            const curr_state = self.state;
            const res = self.result_val;
            self.mutex.unlock();
            if (curr_state == .finished) return res;
            if (curr_state == .cancelled) return CancelledError;
            if (has_deadline) {
                const rem = deadline_ns - monotonicNs();
                if (rem <= 0) return TimeoutError;
                futexWait(&self.futex_seq, seq, rem);
            } else futexWait(&self.futex_seq, seq, null);
        }
    }
    pub fn exception(self: *Future, timeout_d: Dynamic) !Dynamic { _ = try self.result(timeout_d); return Dynamic.initNone(); }
};

pub const WorkItem = struct {
    func: Dynamic,
    args: []Dynamic,
    kwargs: ?Dynamic,
    future: *Future,
    alloc: std.mem.Allocator,

    pub fn execute(self: *WorkItem) void {
        defer { self.alloc.free(self.args); self.alloc.destroy(self); }
        self.future.lock();
        if (self.future.state == .cancelled) { self.future.mutex.unlock(); return; }
        self.future.state = .running;
        self.future.mutex.unlock();
        const res = self.func.builtin_call(self.alloc, self.args, self.kwargs) catch Dynamic.initNone();
        self.future.set_result(res);
    }
};

pub const ThreadPoolExecutor = struct {
    alloc: std.mem.Allocator,
    max_workers: usize,
    shutdown_flag: bool,
    active_threads: usize,
    mutex: @import("datatype/dynamic/sync.zig").Mutex,
    queue: std.ArrayList(*WorkItem),
    queue_head: usize,
    workers: std.ArrayList(std.Thread),
    wake_seq: std.atomic.Value(u32),

    pub fn init(alloc: std.mem.Allocator, max_workers: usize) ThreadPoolExecutor {
        return .{ .alloc = alloc, .max_workers = if (max_workers > 0) @min(max_workers, 1024) else 4, .shutdown_flag = false, .active_threads = 0, .mutex = .{}, .queue = .empty, .queue_head = 0, .workers = .empty, .wake_seq = std.atomic.Value(u32).init(0) };
    }
    fn lock(self: *ThreadPoolExecutor) void { self.mutex.lock(); }
    fn workerLoop(self: *ThreadPoolExecutor) void {
        defer arena_rt.deinitThreadArenas();
        while (true) {
            self.lock();
            if (self.queue_head < self.queue.items.len) {
                const item = self.queue.items[self.queue_head];
                self.queue_head += 1;
                if (self.queue_head >= 64 and self.queue_head * 2 >= self.queue.items.len) {
                    const rem = self.queue.items.len - self.queue_head;
                    std.mem.copyForwards(*WorkItem, self.queue.items[0..rem], self.queue.items[self.queue_head..]);
                    self.queue.items.len = rem;
                    self.queue_head = 0;
                }
                self.active_threads += 1;
                self.mutex.unlock();
                item.execute();
                self.lock();
                self.active_threads -= 1;
                self.mutex.unlock();
                continue;
            }
            if (self.shutdown_flag) { self.mutex.unlock(); return; }
            const seq = self.wake_seq.load(.acquire);
            self.mutex.unlock();
            futexWait(&self.wake_seq, seq, null);
        }
    }
    pub fn submit(self: *ThreadPoolExecutor, func: Dynamic, args: []const Dynamic, kwargs: ?Dynamic) !*Future {
        const fut = try self.alloc.create(Future);
        errdefer self.alloc.destroy(fut);
        fut.* = Future.init(self.alloc);
        const args_copy = try self.alloc.alloc(Dynamic, args.len);
        errdefer self.alloc.free(args_copy);
        @memcpy(args_copy, args);
        const item = try self.alloc.create(WorkItem);
        errdefer self.alloc.destroy(item);
        item.* = .{ .func = func, .args = args_copy, .kwargs = kwargs, .future = fut, .alloc = self.alloc };

        self.lock();
        if (self.shutdown_flag) { self.mutex.unlock(); return error.RuntimeError; }
        try self.queue.append(self.alloc, item);
        const pending = self.queue.items.len - self.queue_head;
        if (self.workers.items.len < self.max_workers and (self.active_threads + pending > self.workers.items.len or self.workers.items.len == 0)) {
            if (std.Thread.spawn(.{}, workerLoop, .{self})) |t| {
                self.workers.append(self.alloc, t) catch t.detach();
            } else |err| if (self.workers.items.len == 0) {
                _ = self.queue.pop();
                self.mutex.unlock();
                return err;
            }
        }
        self.mutex.unlock();
        _ = self.wake_seq.fetchAdd(1, .release);
        _ = linux.futex_3arg(&self.wake_seq.raw, .{ .cmd = .WAKE, .private = true }, 1);
        return fut;
    }
    pub fn shutdown(self: *ThreadPoolExecutor, wait_flag: bool) void {
        self.lock();
        self.shutdown_flag = true;
        const ws = self.workers.toOwnedSlice(self.alloc) catch &.{};
        self.mutex.unlock();
        futexWakeAll(&self.wake_seq);
        if (ws.len > 0) {
            for (ws) |t| if (wait_flag) t.join() else t.detach();
            self.alloc.free(ws);
        }
        if (wait_flag) {
            self.lock();
            self.queue.deinit(self.alloc);
            self.queue = .empty;
            self.queue_head = 0;
            self.mutex.unlock();
        }
    }
};

fn resolvePtr(comptime T: type, args: []const Dynamic) ?*T {
    if (args.len > 0 and args[0].value == .dict_type) {
        if (args[0].dictGet(Dynamic.initStr("_ptr")) catch null) |p| {
            if (p.value == .py_obj_type and p.value.py_obj_type != null) return @ptrCast(@alignCast(p.value.py_obj_type));
        }
    }
    return null;
}

fn dyn_fut_done(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initBool(if (resolvePtr(Future, args)) |f| f.done() else true); }
fn dyn_fut_cancelled(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initBool(if (resolvePtr(Future, args)) |f| f.cancelled() else false); }
fn dyn_fut_running(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initBool(if (resolvePtr(Future, args)) |f| f.running() else false); }
fn dyn_fut_cancel(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initBool(if (resolvePtr(Future, args)) |f| f.cancel() else false); }
fn dyn_fut_result(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const f = resolvePtr(Future, args) orelse return Dynamic.initNone();
    const off: usize = if (args.len > 0 and args[0].value == .dict_type) 1 else 0;
    return f.result(if (args.len > off) args[off] else Dynamic.initNone());
}
fn dyn_fut_exception(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const f = resolvePtr(Future, args) orelse return Dynamic.initNone();
    const off: usize = if (args.len > 0 and args[0].value == .dict_type) 1 else 0;
    return f.exception(if (args.len > off) args[off] else Dynamic.initNone());
}
fn dyn_fut_set_result(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const f = resolvePtr(Future, args) orelse return Dynamic.initNone();
    const off: usize = if (args.len > 0 and args[0].value == .dict_type) 1 else 0;
    if (args.len > off) f.set_result(args[off]);
    return Dynamic.initNone();
}

fn wrapFuture(alloc: std.mem.Allocator, fut: *Future) !Dynamic {
    var d = Dynamic.initDict(alloc);
    _ = try d.dictSet(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    _ = try d.dictSet(Dynamic.initStr("done"), Dynamic{ .value = .{ .func_type_slice = dyn_fut_done } });
    _ = try d.dictSet(Dynamic.initStr("cancelled"), Dynamic{ .value = .{ .func_type_slice = dyn_fut_cancelled } });
    _ = try d.dictSet(Dynamic.initStr("running"), Dynamic{ .value = .{ .func_type_slice = dyn_fut_running } });
    _ = try d.dictSet(Dynamic.initStr("cancel"), Dynamic{ .value = .{ .func_type_slice = dyn_fut_cancel } });
    _ = try d.dictSet(Dynamic.initStr("result"), Dynamic{ .value = .{ .func_type_slice = dyn_fut_result } });
    _ = try d.dictSet(Dynamic.initStr("exception"), Dynamic{ .value = .{ .func_type_slice = dyn_fut_exception } });
    _ = try d.dictSet(Dynamic.initStr("set_result"), Dynamic{ .value = .{ .func_type_slice = dyn_fut_set_result } });
    _ = try d.dictSet(Dynamic.initStr("_ptr"), Dynamic.initObject(fut));
    return d;
}

pub fn createFuture() Dynamic {
    const alloc = std.heap.c_allocator;
    const f = alloc.create(Future) catch return Dynamic.initNone();
    f.* = Future.init(alloc);
    return wrapFuture(alloc, f) catch Dynamic.initNone();
}

fn dyn_pool_submit(_: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    const p = resolvePtr(ThreadPoolExecutor, args) orelse return error.ValueError;
    const off: usize = if (args.len > 0 and args[0].value == .dict_type) 1 else 0;
    if (args.len <= off) return error.TypeError;
    const fut = try p.submit(args[off], if (args.len > off + 1) args[off + 1 ..] else &.{}, kwargs);
    return wrapFuture(std.heap.c_allocator, fut);
}

fn dyn_pool_shutdown(_: std.mem.Allocator, args: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    const p = resolvePtr(ThreadPoolExecutor, args) orelse return Dynamic.initNone();
    const off: usize = if (args.len > 0 and args[0].value == .dict_type) 1 else 0;
    var wait_flag = true;
    if (args.len > off) {
        wait_flag = args[off].toBool();
    } else if (kw) |k| {
        if (k.value == .dict_type) if (k.value.dict_type.get(Dynamic.initStr("wait"))) |w| { wait_flag = w.toBool(); };
    }
    p.shutdown(wait_flag);
    return Dynamic.initNone();
}

fn dyn_pool_map(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const p = resolvePtr(ThreadPoolExecutor, args) orelse return error.RuntimeError;
    const off: usize = if (args.len > 0 and args[0].value == .dict_type) 1 else 0;
    if (args.len < off + 2) return error.TypeError;
    const func = args[off];
    var inputs = std.ArrayList(Dynamic).empty;
    defer inputs.deinit(alloc);
    try @import("datatype/dynamic/builtins_iter.zig").appendIterable(alloc, &inputs, args[off + 1]);
    var futs = std.ArrayList(*Future).empty;
    defer futs.deinit(alloc);
    for (inputs.items) |it| {
        const one = [_]Dynamic{it};
        try futs.append(alloc, try p.submit(func, &one, null));
    }
    var out = std.ArrayList(Dynamic).empty;
    errdefer out.deinit(alloc);
    for (futs.items) |f| {
        try out.append(alloc, try f.result(Dynamic.initNone()));
    }
    return Dynamic.initListWith(alloc, out);
}

pub fn createThreadPoolExecutor(max_workers: usize) anyerror!Dynamic {
    const alloc = arena_rt.default_alloc;
    const p = try alloc.create(ThreadPoolExecutor);
    p.* = ThreadPoolExecutor.init(alloc, max_workers);
    var d = try Dynamic.tryInitDict(alloc);
    try d.dictSet(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    try d.dictSet(Dynamic.initStr("submit"), Dynamic{ .value = .{ .func_type_slice = dyn_pool_submit } });
    try d.dictSet(Dynamic.initStr("map"), Dynamic{ .value = .{ .func_type_slice = dyn_pool_map } });
    try d.dictSet(Dynamic.initStr("shutdown"), Dynamic{ .value = .{ .func_type_slice = dyn_pool_shutdown } });
    try d.dictSet(Dynamic.initStr("__enter__"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return if (a.len > 0) a[0] else Dynamic.initNone(); }
    }.f } });
    try d.dictSet(Dynamic.initStr("__exit__"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (resolvePtr(ThreadPoolExecutor, a)) |pool| pool.shutdown(true);
            return Dynamic.initBool(false);
        }
    }.f } });
    try d.dictSet(Dynamic.initStr("_ptr"), Dynamic.initObject(p));
    return d;
}

pub fn as_completed(fs_arg: anytype) anyerror!Dynamic {
    const d = Dynamic.fromAny(fs_arg);
    const alloc = arena_rt.alloc;
    var list = std.ArrayList(Dynamic).empty;
    errdefer list.deinit(alloc);
    if (d.value == .list_type) {
        for (d.value.list_type.items.items) |fut| {
            if (resolvePtr(Future, &.{fut})) |f| _ = f.result(Dynamic.initNone()) catch {};
            try list.append(alloc, fut);
        }
    }
    return Dynamic.initListWith(alloc, list);
}

pub fn wait(fs_arg: anytype) anyerror!Dynamic {
    const d = Dynamic.fromAny(fs_arg);
    const alloc = arena_rt.alloc;
    var done_list = std.ArrayList(Dynamic).empty;
    errdefer done_list.deinit(alloc);
    const not_done_list = std.ArrayList(Dynamic).empty;
    if (d.value == .list_type) {
        for (d.value.list_type.items.items) |fut| {
            if (resolvePtr(Future, &.{fut})) |f| _ = f.result(Dynamic.initNone()) catch {};
            try done_list.append(alloc, fut);
        }
    }
    var pair = [_]Dynamic{ Dynamic.initListWith(alloc, done_list), Dynamic.initListWith(alloc, not_done_list) };
    return Dynamic.tryInitTuple(alloc, &pair);
}

fn dyn_ThreadPoolExecutor_class(_: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    var mw: usize = 4;
    var mw_arg: ?Dynamic = if (args.len > 0) args[0] else null;
    if (mw_arg == null) if (kwargs) |kw| if (kw.value == .dict_type) { mw_arg = kw.value.dict_type.get(Dynamic.initStr("max_workers")); };
    if (mw_arg) |m| if (m.value != .none_type) {
        const v: i64 = switch (m.value) {
            .i64_type => |x| x, .i32_type => |x| x, .u32_type => |x| x,
            .u64_type => |x| if (x <= std.math.maxInt(i64)) @intCast(x) else return error.ValueError,
            else => return error.TypeError,
        };
        if (v <= 0) return error.ValueError;
        mw = @intCast(@min(v, 1024));
    };
    return createThreadPoolExecutor(mw);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "ThreadPoolExecutor")) return .{ .value = .{ .func_type_slice = dyn_ThreadPoolExecutor_class } };
    if (std.mem.eql(u8, attr, "ProcessPoolExecutor")) return .{ .value = .{ .func_type_slice = dyn_ThreadPoolExecutor_class } };
    if (std.mem.eql(u8, attr, "InterpreterPoolExecutor")) return .{ .value = .{ .func_type_slice = dyn_ThreadPoolExecutor_class } };
    if (std.mem.eql(u8, attr, "Future")) return .{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return createFuture(); } }.f } };
    if (std.mem.eql(u8, attr, "as_completed")) return .{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return as_completed(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "wait")) return .{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return wait(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "FIRST_COMPLETED")) return Dynamic.initInt(FIRST_COMPLETED);
    if (std.mem.eql(u8, attr, "FIRST_EXCEPTION")) return Dynamic.initInt(FIRST_EXCEPTION);
    if (std.mem.eql(u8, attr, "ALL_COMPLETED")) return Dynamic.initInt(ALL_COMPLETED);
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
