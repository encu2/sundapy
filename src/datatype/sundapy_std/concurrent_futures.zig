const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

pub const FIRST_COMPLETED: i64 = 1;
pub const FIRST_EXCEPTION: i64 = 2;
pub const ALL_COMPLETED: i64 = 3;

pub const TimeoutError = error.TimeoutError;
pub const CancelledError = error.CancelledError;

pub const FutureState = enum {
    pending,
    running,
    finished,
    cancelled,
};

pub const Future = struct {
    alloc: std.mem.Allocator,
    mutex: std.atomic.Mutex,
    state: FutureState,
    result_val: Dynamic,

    pub fn init(alloc: std.mem.Allocator) Future {
        return .{
            .alloc = alloc,
            .mutex = .unlocked,
            .state = .pending,
            .result_val = Dynamic.initNone(),
        };
    }

    fn lock(self: *Future) void { while (!self.mutex.tryLock()) {} }
    pub fn done(self: *Future) bool { self.lock(); defer self.mutex.unlock(); return self.state == .finished or self.state == .cancelled; }
    pub fn cancelled(self: *Future) bool { self.lock(); defer self.mutex.unlock(); return self.state == .cancelled; }
    pub fn running(self: *Future) bool { self.lock(); defer self.mutex.unlock(); return self.state == .running; }
    pub fn cancel(self: *Future) bool {
        self.lock();
        defer self.mutex.unlock();
        if (self.state == .pending) { self.state = .cancelled; return true; }
        return false;
    }
    pub fn set_result(self: *Future, val: Dynamic) void {
        self.lock();
        defer self.mutex.unlock();
        if (self.state == .cancelled) return;
        self.result_val = val;
        self.state = .finished;
    }

    pub fn result(self: *Future, timeout_d: Dynamic) !Dynamic {
        if (timeout_d.value == .none_type) {
            while (true) {
                while (!self.mutex.tryLock()) {}
                const done_flag = (self.state == .finished or self.state == .cancelled);
                const curr_state = self.state;
                const res = self.result_val;
                self.mutex.unlock();

                if (done_flag) {
                    if (curr_state == .cancelled) return CancelledError;
                    return res;
                }
                var req = std.os.linux.timespec{ .sec = 0, .nsec = 100_000 };
                _ = std.os.linux.nanosleep(&req, null);
            }
        } else {
            const timeout_sec = timeout_d.toFloat();
            var ts_start: std.os.linux.timespec = undefined;
            _ = std.os.linux.clock_gettime(.MONOTONIC, &ts_start);
            const t0: f64 = @as(f64, @floatFromInt(ts_start.sec)) + @as(f64, @floatFromInt(ts_start.nsec)) / 1e9;

            while (true) {
                while (!self.mutex.tryLock()) {}
                const done_flag = (self.state == .finished or self.state == .cancelled);
                const curr_state = self.state;
                const res = self.result_val;
                self.mutex.unlock();

                if (done_flag) {
                    if (curr_state == .cancelled) return CancelledError;
                    return res;
                }

                var ts_cur: std.os.linux.timespec = undefined;
                _ = std.os.linux.clock_gettime(.MONOTONIC, &ts_cur);
                const t_now: f64 = @as(f64, @floatFromInt(ts_cur.sec)) + @as(f64, @floatFromInt(ts_cur.nsec)) / 1e9;
                if (t_now - t0 >= timeout_sec) {
                    return TimeoutError;
                }

                var req = std.os.linux.timespec{ .sec = 0, .nsec = 100_000 };
                _ = std.os.linux.nanosleep(&req, null);
            }
        }
    }

    pub fn exception(self: *Future, timeout_d: Dynamic) !Dynamic {
        _ = try self.result(timeout_d);
        return Dynamic.initNone();
    }
};

pub const WorkItem = struct {
    func: Dynamic,
    args: []Dynamic,
    kwargs: ?Dynamic,
    future: *Future,
    alloc: std.mem.Allocator,

    pub fn execute(self: *WorkItem) void {
        {
            while (!self.future.mutex.tryLock()) {}
            if (self.future.state == .cancelled) {
                self.future.mutex.unlock();
                return;
            }
            self.future.state = .running;
            self.future.mutex.unlock();
        }

        const res = self.func.builtin_call(self.alloc, self.args, self.kwargs) catch Dynamic.initNone();
        self.future.set_result(res);
        self.alloc.free(self.args);
        self.alloc.destroy(self);
    }
};

pub const ThreadPoolExecutor = struct {
    alloc: std.mem.Allocator,
    max_workers: usize,
    shutdown_flag: bool,
    active_threads: usize,
    mutex: std.atomic.Mutex,

    pub fn init(alloc: std.mem.Allocator, max_workers: usize) ThreadPoolExecutor {
        return .{
            .alloc = alloc,
            .max_workers = if (max_workers > 0) max_workers else 4,
            .shutdown_flag = false,
            .active_threads = 0,
            .mutex = .unlocked,
        };
    }

    pub fn submit(self: *ThreadPoolExecutor, func: Dynamic, args: []const Dynamic, kwargs: ?Dynamic) !*Future {
        if (self.shutdown_flag) return error.RuntimeError;

        const fut = try self.alloc.create(Future);
        fut.* = Future.init(self.alloc);

        const args_copy = try self.alloc.alloc(Dynamic, args.len);
        @memcpy(args_copy, args);

        const item = try self.alloc.create(WorkItem);
        item.* = .{
            .func = func,
            .args = args_copy,
            .kwargs = kwargs,
            .future = fut,
            .alloc = self.alloc,
        };

        const t = try std.Thread.spawn(.{}, struct {
            fn worker(w: *WorkItem) void {
                w.execute();
            }
        }.worker, .{item});
        t.detach();

        return fut;
    }

    pub fn shutdown(self: *ThreadPoolExecutor, wait_flag: bool) void {
        _ = wait_flag;
        self.shutdown_flag = true;
    }
};

// Dynamic helper methods
var last_future: ?*Future = null;
var last_pool: ?*ThreadPoolExecutor = null;

fn resolveFuture(args: []const Dynamic) ?*Future {
    if (args.len > 0 and args[0].value == .dict_type) {
        if (args[0].dictGet(Dynamic.initStr("_ptr")) catch null) |p| {
            if (p.value == .py_obj_type and p.value.py_obj_type != null) {
                return @ptrCast(@alignCast(p.value.py_obj_type));
            }
        }
    }
    return last_future;
}

fn resolvePool(args: []const Dynamic) ?*ThreadPoolExecutor {
    if (args.len > 0 and args[0].value == .dict_type) {
        if (args[0].dictGet(Dynamic.initStr("_ptr")) catch null) |p| {
            if (p.value == .py_obj_type and p.value.py_obj_type != null) {
                return @ptrCast(@alignCast(p.value.py_obj_type));
            }
        }
    }
    return last_pool;
}

fn dyn_fut_done(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const f = resolveFuture(args) orelse return Dynamic.initBool(true);
    return Dynamic.initBool(f.done());
}

fn dyn_fut_cancelled(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const f = resolveFuture(args) orelse return Dynamic.initBool(false);
    return Dynamic.initBool(f.cancelled());
}

fn dyn_fut_running(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const f = resolveFuture(args) orelse return Dynamic.initBool(false);
    return Dynamic.initBool(f.running());
}

fn dyn_fut_cancel(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const f = resolveFuture(args) orelse return Dynamic.initBool(false);
    return Dynamic.initBool(f.cancel());
}

fn dyn_fut_result(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const f = resolveFuture(args) orelse return Dynamic.initNone();
    const offset: usize = if (args.len > 0 and args[0].value == .dict_type) 1 else 0;
    const timeout = if (args.len > offset) args[offset] else Dynamic.initNone();
    return f.result(timeout);
}

fn dyn_fut_exception(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const f = resolveFuture(args) orelse return Dynamic.initNone();
    const offset: usize = if (args.len > 0 and args[0].value == .dict_type) 1 else 0;
    const timeout = if (args.len > offset) args[offset] else Dynamic.initNone();
    return f.exception(timeout);
}

fn dyn_fut_set_result(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const f = resolveFuture(args) orelse return Dynamic.initNone();
    const offset: usize = if (args.len > 0 and args[0].value == .dict_type) 1 else 0;
    if (args.len > offset) {
        f.set_result(args[offset]);
    }
    return Dynamic.initNone();
}

pub fn createFuture() Dynamic {
    const alloc = std.heap.c_allocator;
    const f = alloc.create(Future) catch unreachable;
    f.* = Future.init(alloc);
    last_future = f;

    var d = Dynamic.initDict(alloc);
    _ = d.dictSet(Dynamic.initStr("done"), Dynamic{ .value = .{ .func_type_slice = dyn_fut_done } }) catch {};
    _ = d.dictSet(Dynamic.initStr("cancelled"), Dynamic{ .value = .{ .func_type_slice = dyn_fut_cancelled } }) catch {};
    _ = d.dictSet(Dynamic.initStr("running"), Dynamic{ .value = .{ .func_type_slice = dyn_fut_running } }) catch {};
    _ = d.dictSet(Dynamic.initStr("cancel"), Dynamic{ .value = .{ .func_type_slice = dyn_fut_cancel } }) catch {};
    _ = d.dictSet(Dynamic.initStr("result"), Dynamic{ .value = .{ .func_type_slice = dyn_fut_result } }) catch {};
    _ = d.dictSet(Dynamic.initStr("exception"), Dynamic{ .value = .{ .func_type_slice = dyn_fut_exception } }) catch {};
    _ = d.dictSet(Dynamic.initStr("set_result"), Dynamic{ .value = .{ .func_type_slice = dyn_fut_set_result } }) catch {};
    _ = d.dictSet(Dynamic.initStr("_ptr"), Dynamic.initObject(f)) catch {};
    return d;
}

fn dyn_pool_submit(_: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    const p = resolvePool(args) orelse return error.ValueError;
    const offset: usize = if (args.len > 0 and args[0].value == .dict_type) 1 else 0;
    if (args.len <= offset) return error.TypeError;
    const fn_arg = args[offset];
    const call_args = if (args.len > offset + 1) args[offset + 1 ..] else &.{};
    const fut = try p.submit(fn_arg, call_args, kwargs);
    last_future = fut;

    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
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

fn dyn_pool_shutdown(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const p = resolvePool(args) orelse return Dynamic.initNone();
    const offset: usize = if (args.len > 0 and args[0].value == .dict_type) 1 else 0;
    const wait_flag = if (args.len > offset) args[offset].toBool() else true;
    p.shutdown(wait_flag);
    return Dynamic.initNone();
}

pub fn createThreadPoolExecutor(max_workers: usize) Dynamic {
    const alloc = std.heap.c_allocator;
    const p = alloc.create(ThreadPoolExecutor) catch unreachable;
    p.* = ThreadPoolExecutor.init(alloc, max_workers);
    last_pool = p;

    var d = Dynamic.initDict(alloc);
    _ = d.dictSet(Dynamic.initStr("submit"), Dynamic{ .value = .{ .func_type_slice = dyn_pool_submit } }) catch {};
    _ = d.dictSet(Dynamic.initStr("shutdown"), Dynamic{ .value = .{ .func_type_slice = dyn_pool_shutdown } }) catch {};
    _ = d.dictSet(Dynamic.initStr("__enter__"), Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return if (a.len > 0) a[0] else Dynamic.initNone(); } }.f } }) catch {};
    _ = d.dictSet(Dynamic.initStr("__exit__"), Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { _ = dyn_pool_shutdown(std.heap.c_allocator, a, null) catch {}; return Dynamic.initNone(); } }.f } }) catch {};
    _ = d.dictSet(Dynamic.initStr("_ptr"), Dynamic.initObject(p)) catch {};
    return d;
}

pub fn as_completed(fs_arg: anytype) Dynamic {
    const d = Dynamic.fromAny(fs_arg);
    const alloc = std.heap.c_allocator;
    var list = std.ArrayList(Dynamic).empty;

    if (d.value == .list_type) {
        for (d.value.list_type.items.items) |fut| {
            // Wait for future result to finish
            if (fut.value == .dict_type) {
                if (fut.dictGet(Dynamic.initStr("_ptr")) catch null) |ptr_d| {
                    if (ptr_d.value == .py_obj_type and ptr_d.value.py_obj_type != null) {
                        const f: *Future = @ptrCast(@alignCast(ptr_d.value.py_obj_type));
                        _ = f.result(Dynamic.initNone()) catch {};
                    }
                }
            }
            list.append(alloc, fut) catch {};
        }
    }
    return Dynamic{ .value = .{ .list_type = .{ .items = list } } };
}

pub fn wait(fs_arg: anytype) Dynamic {
    const d = Dynamic.fromAny(fs_arg);
    const alloc = std.heap.c_allocator;
    var done_list = std.ArrayList(Dynamic).empty;
    const not_done_list = std.ArrayList(Dynamic).empty;

    if (d.value == .list_type) {
        for (d.value.list_type.items.items) |fut| {
            if (fut.value == .dict_type) {
                if (fut.dictGet(Dynamic.initStr("_ptr")) catch null) |ptr_d| {
                    if (ptr_d.value == .py_obj_type and ptr_d.value.py_obj_type != null) {
                        const f: *Future = @ptrCast(@alignCast(ptr_d.value.py_obj_type));
                        _ = f.result(Dynamic.initNone()) catch {};
                    }
                }
            }
            done_list.append(alloc, fut) catch {};
        }
    }

    var pair = [_]Dynamic{
        Dynamic{ .value = .{ .list_type = .{ .items = done_list } } },
        Dynamic{ .value = .{ .list_type = .{ .items = not_done_list } } },
    };
    return Dynamic.initTuple(alloc, &pair);
}

fn dyn_ThreadPoolExecutor_class(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    var mw: usize = 4;
    if (args.len > 0 and args[0].value == .i64_type and args[0].value.i64_type > 0) {
        mw = @intCast(args[0].value.i64_type);
    }
    return createThreadPoolExecutor(mw);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "ThreadPoolExecutor")) return Dynamic{ .value = .{ .func_type_slice = dyn_ThreadPoolExecutor_class } };
    if (std.mem.eql(u8, attr, "ProcessPoolExecutor")) return Dynamic{ .value = .{ .func_type_slice = dyn_ThreadPoolExecutor_class } };
    if (std.mem.eql(u8, attr, "Future")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return createFuture(); } }.f } };
    if (std.mem.eql(u8, attr, "as_completed")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return as_completed(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "wait")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return wait(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "FIRST_COMPLETED")) return Dynamic.initInt(FIRST_COMPLETED);
    if (std.mem.eql(u8, attr, "FIRST_EXCEPTION")) return Dynamic.initInt(FIRST_EXCEPTION);
    if (std.mem.eql(u8, attr, "ALL_COMPLETED")) return Dynamic.initInt(ALL_COMPLETED);
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
