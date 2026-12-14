const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;
const linux = std.os.linux;

var next_proc_id = std.atomic.Value(i32).init(10000);

inline fn kwGet(kwargs: ?Dynamic, key: []const u8) ?Dynamic {
    if (kwargs) |kw| if (kw.value == .dict_type) return kw.value.dict_type.get(Dynamic.initStr(key));
    return null;
}
inline fn asI64(d: Dynamic) !i64 {
    return switch (d.value) {
        .i64_type => |v| v, .i32_type => |v| v, .i16_type => |v| v, .i8_type => |v| v,
        .u64_type => |v| if (v <= std.math.maxInt(i64)) @intCast(v) else error.Overflow,
        .u32_type => |v| v, .u16_type => |v| v, .u8_type => |v| v,
        .bool_type => |v| if (v) 1 else 0, else => error.TypeError,
    };
}
inline fn asF64(d: Dynamic) !f64 {
    return switch (d.value) { .float_type => |v| v, else => @floatFromInt(try asI64(d)) };
}
inline fn putRaw(d: Dynamic, key: []const u8, val: Dynamic) void { d.value.dict_type.put(Dynamic.initStr(key), val) catch {}; }
inline fn putFn(d: Dynamic, key: []const u8, f: *const fn (std.mem.Allocator, []const Dynamic, ?Dynamic) anyerror!Dynamic) void { putRaw(d, key, Dynamic{ .value = .{ .func_type_slice = f } }); }

inline fn getPtr(comptime T: type, args: []const Dynamic, field: []const u8) !*T {
    if (args.len == 0 or args[0].value != .dict_type) return error.TypeError;
    const raw = args[0].value.dict_type.get(Dynamic.initStr(field)) orelse return error.ValueError;
    if (raw.value != .py_obj_type or raw.value.py_obj_type == null) return error.ValueError;
    return @ptrCast(@alignCast(raw.value.py_obj_type));
}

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
    } else _ = linux.futex_4arg(&seq.raw, .{ .cmd = .WAIT, .private = true }, expected, null);
}
fn futexWake(seq: *std.atomic.Value(u32), count: u32) void { _ = linux.futex_3arg(&seq.raw, .{ .cmd = .WAKE, .private = true }, count); }

fn parseDeadline(t_opt: ?Dynamic) !?i128 {
    const td = t_opt orelse return null;
    if (td.isNone()) return null;
    const t = try asF64(td);
    if (std.math.isNan(t)) return error.ValueError;
    if (std.math.isInf(t) and t > 0) return null;
    return if (t <= 0.0) monotonicNs() else monotonicNs() + @as(i128, @intFromFloat(@min(t, 1e9) * 1e9));
}

fn noopFn(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initNone(); }
fn selfFn(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return if (a.len > 0) a[0] else Dynamic.initNone(); }
fn exitFalseFn(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initBool(false); }
fn fn_cpu_count(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initInt(@intCast(std.Thread.getCpuCount() catch 1)); }

const FutexLock = struct {
    state: std.atomic.Value(u32) = std.atomic.Value(u32).init(0),
    fn acquire(self: *FutexLock, block: bool) bool {
        if (self.state.cmpxchgWeak(0, 1, .acquire, .monotonic) == null) return true;
        if (!block) return false;
        while (self.state.swap(2, .acquire) != 0) futexWait(&self.state, 2, null);
        return true;
    }
    fn release(self: *FutexLock) void { if (self.state.swap(0, .release) == 2) futexWake(&self.state, 1); }
};
fn lck_acquire(_: std.mem.Allocator, a: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    return Dynamic.initBool((try getPtr(FutexLock, a, "_mtx")).acquire((if (a.len > 1) a[1] else kwGet(kw, "block") orelse Dynamic.initBool(true)).toBool()));
}
fn lck_release(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { (try getPtr(FutexLock, a, "_mtx")).release(); return Dynamic.initNone(); }
fn lck_exit(al: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { _ = try lck_release(al, a, null); return Dynamic.initBool(false); }
fn fn_Lock(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const heap = std.heap.c_allocator;
    const mtx = try heap.create(FutexLock);
    mtx.* = .{};
    const d = Dynamic.initDict(heap);
    putRaw(d, "__bind_methods__", Dynamic.initBool(true)); putRaw(d, "_mtx", Dynamic.initObject(mtx));
    putFn(d, "acquire", lck_acquire); putFn(d, "release", lck_release); putFn(d, "__enter__", lck_acquire); putFn(d, "__exit__", lck_exit);
    return d;
}

fn ev_set(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const fl = try getPtr(std.atomic.Value(u32), a, "_ev");
    if (fl.swap(1, .release) == 0) futexWake(fl, std.math.maxInt(i32));
    return Dynamic.initNone();
}
fn ev_clear(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { (try getPtr(std.atomic.Value(u32), a, "_ev")).store(0, .release); return Dynamic.initNone(); }
fn ev_is_set(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initBool((try getPtr(std.atomic.Value(u32), a, "_ev")).load(.acquire) != 0); }
fn ev_wait(_: std.mem.Allocator, a: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    const fl = try getPtr(std.atomic.Value(u32), a, "_ev");
    const deadline = try parseDeadline(if (a.len > 1) a[1] else kwGet(kw, "timeout"));
    while (fl.load(.acquire) == 0) {
        if (deadline) |dl| {
            const rem = dl - monotonicNs();
            if (rem <= 0) return Dynamic.initBool(false);
            futexWait(fl, 0, rem);
        } else futexWait(fl, 0, null);
    }
    return Dynamic.initBool(true);
}
fn fn_Event(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const heap = std.heap.c_allocator;
    const flag = try heap.create(std.atomic.Value(u32));
    flag.* = std.atomic.Value(u32).init(0);
    const d = Dynamic.initDict(heap);
    putRaw(d, "__bind_methods__", Dynamic.initBool(true)); putRaw(d, "_ev", Dynamic.initObject(flag));
    putFn(d, "set", ev_set); putFn(d, "clear", ev_clear); putFn(d, "is_set", ev_is_set); putFn(d, "wait", ev_wait);
    return d;
}

const QueueState = struct {
    mtx: @import("datatype/dynamic/sync.zig").Mutex = .{},
    items: std.ArrayList(Dynamic) = .empty,
    head: usize = 0,
    maxsize: usize = 0,
    ne_seq: std.atomic.Value(u32) = std.atomic.Value(u32).init(0),
    nf_seq: std.atomic.Value(u32) = std.atomic.Value(u32).init(0),
    fn lock(q: *QueueState) void { q.mtx.lock(); }
    fn count(q: *const QueueState) usize { return q.items.items.len - q.head; }
};
fn qPop(q: *QueueState, block: bool, timeout_d: ?Dynamic) !Dynamic {
    const deadline = try parseDeadline(timeout_d);
    while (true) {
        q.lock();
        if (q.count() > 0) {
            const v = q.items.items[q.head];
            q.head += 1;
            if (q.head >= 64 and q.head * 2 >= q.items.items.len) {
                const rem = q.count();
                std.mem.copyForwards(Dynamic, q.items.items[0..rem], q.items.items[q.head..]);
                q.items.items.len = rem;
                q.head = 0;
            }
            q.mtx.unlock();
            _ = q.nf_seq.fetchAdd(1, .release); futexWake(&q.nf_seq, 1);
            return v;
        }
        const seq = q.ne_seq.load(.acquire);
        q.mtx.unlock();
        if (!block) return error.Empty;
        if (deadline) |dl| { const rem = dl - monotonicNs(); if (rem <= 0) return error.Empty; futexWait(&q.ne_seq, seq, rem); } else futexWait(&q.ne_seq, seq, null);
    }
}
fn qPush(q: *QueueState, item: Dynamic, block: bool, timeout_d: ?Dynamic) !void {
    const deadline = try parseDeadline(timeout_d);
    while (true) {
        q.lock();
        if (q.maxsize == 0 or q.count() < q.maxsize) {
            q.items.append(std.heap.c_allocator, item) catch |e| { q.mtx.unlock(); return e; };
            q.mtx.unlock();
            _ = q.ne_seq.fetchAdd(1, .release); futexWake(&q.ne_seq, 1);
            return;
        }
        const seq = q.nf_seq.load(.acquire);
        q.mtx.unlock();
        if (!block) return error.Full;
        if (deadline) |dl| { const rem = dl - monotonicNs(); if (rem <= 0) return error.Full; futexWait(&q.nf_seq, seq, rem); } else futexWait(&q.nf_seq, seq, null);
    }
}
fn q_put(_: std.mem.Allocator, a: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    if (a.len < 2) return error.TypeError;
    const blk = (if (a.len > 2) a[2] else kwGet(kw, "block") orelse Dynamic.initBool(true)).toBool();
    try qPush(try getPtr(QueueState, a, "_q"), a[1], blk, if (a.len > 3) a[3] else kwGet(kw, "timeout"));
    return Dynamic.initNone();
}
fn q_put_nowait(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 2) return error.TypeError;
    try qPush(try getPtr(QueueState, a, "_q"), a[1], false, null);
    return Dynamic.initNone();
}
fn q_get(_: std.mem.Allocator, a: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    const qs = try getPtr(QueueState, a, "_q");
    const blk = (if (a.len > 1) a[1] else kwGet(kw, "block") orelse Dynamic.initBool(true)).toBool();
    return qPop(qs, blk, if (a.len > 2) a[2] else kwGet(kw, "timeout"));
}
fn q_get_nowait(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return qPop(try getPtr(QueueState, a, "_q"), false, null); }
fn q_qsize(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { const qs = try getPtr(QueueState, a, "_q"); qs.lock(); defer qs.mtx.unlock(); return Dynamic.initInt(@intCast(qs.count())); }
fn q_empty(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { const qs = try getPtr(QueueState, a, "_q"); qs.lock(); defer qs.mtx.unlock(); return Dynamic.initBool(qs.count() == 0); }
fn q_full(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { const qs = try getPtr(QueueState, a, "_q"); qs.lock(); defer qs.mtx.unlock(); return Dynamic.initBool(qs.maxsize > 0 and qs.count() >= qs.maxsize); }
fn fn_Queue(_: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    const ms = try asI64(if (args.len > 0) args[0] else kwGet(kwargs, "maxsize") orelse Dynamic.initInt(0));
    if (ms > std.math.maxInt(i32)) return error.Overflow;
    const heap = std.heap.c_allocator;
    const q = try heap.create(QueueState);
    q.* = .{ .maxsize = if (ms > 0) @intCast(ms) else 0 };
    const d = Dynamic.initDict(heap);
    putRaw(d, "__bind_methods__", Dynamic.initBool(true)); putRaw(d, "_q", Dynamic.initObject(q));
    putFn(d, "put", q_put); putFn(d, "put_nowait", q_put_nowait); putFn(d, "get", q_get); putFn(d, "get_nowait", q_get_nowait);
    putFn(d, "qsize", q_qsize); putFn(d, "empty", q_empty); putFn(d, "full", q_full); putFn(d, "close", noopFn);
    return d;
}

fn pc_send(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 2 or a[0].value != .dict_type) return error.TypeError;
    if ((a[0].value.dict_type.get(Dynamic.initStr("closed")) orelse Dynamic.initBool(false)).toBool()) return error.OSError;
    try qPush(try getPtr(QueueState, a, "_tx"), a[1], true, null);
    return Dynamic.initNone();
}
fn pc_recv(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len == 0 or a[0].value != .dict_type) return error.TypeError;
    if ((a[0].value.dict_type.get(Dynamic.initStr("closed")) orelse Dynamic.initBool(false)).toBool()) return error.EOFError;
    return qPop(try getPtr(QueueState, a, "_rx"), true, null);
}
fn pc_poll(_: std.mem.Allocator, a: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    const q = try getPtr(QueueState, a, "_rx");
    const deadline = try parseDeadline(if (a.len > 1) a[1] else kwGet(kw, "timeout") orelse Dynamic.initFloat(0.0));
    while (true) {
        q.lock(); const has = q.count() > 0; const seq = q.ne_seq.load(.acquire); q.mtx.unlock();
        if (has) return Dynamic.initBool(true);
        if (deadline) |dl| { const rem = dl - monotonicNs(); if (rem <= 0) return Dynamic.initBool(false); futexWait(&q.ne_seq, seq, rem); } else futexWait(&q.ne_seq, seq, null);
    }
}
fn pc_close(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len > 0 and a[0].value == .dict_type) putRaw(a[0], "closed", Dynamic.initBool(true)); return Dynamic.initNone(); }
fn pc_exit(al: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { _ = try pc_close(al, a, null); return Dynamic.initBool(false); }
fn makePipeConn(heap: std.mem.Allocator, rx: *QueueState, tx: *QueueState) Dynamic {
    const d = Dynamic.initDict(heap);
    putRaw(d, "__bind_methods__", Dynamic.initBool(true)); putRaw(d, "_rx", Dynamic.initObject(rx)); putRaw(d, "_tx", Dynamic.initObject(tx)); putRaw(d, "closed", Dynamic.initBool(false));
    putFn(d, "send", pc_send); putFn(d, "recv", pc_recv); putFn(d, "poll", pc_poll); putFn(d, "close", pc_close);
    putFn(d, "__enter__", selfFn); putFn(d, "__exit__", pc_exit);
    return d;
}
fn fn_Pipe(alloc: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const heap = std.heap.c_allocator;
    const qa = try heap.create(QueueState); const qb = try heap.create(QueueState);
    qa.* = .{}; qb.* = .{};
    const pair = [_]Dynamic{ makePipeConn(heap, qa, qb), makePipeConn(heap, qb, qa) };
    return Dynamic.initTuple(alloc, &pair);
}

const ProcState = struct {
    target: Dynamic, args: Dynamic, kwargs: ?Dynamic, thread: ?std.Thread = null,
    started: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    alive: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    done: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    exitcode: std.atomic.Value(i32) = std.atomic.Value(i32).init(0),
};
fn pr_start(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const ps = try getPtr(ProcState, a, "_ps");
    if (ps.started.cmpxchgStrong(false, true, .acq_rel, .acquire) != null) return error.RuntimeError;
    ps.alive.store(true, .release);
    errdefer { ps.alive.store(false, .release); ps.started.store(false, .release); }
    ps.thread = try std.Thread.spawn(.{}, struct {
        fn run(s: *ProcState) void {
            defer { @import("datatype/arena.zig").deinitThreadArenas(); s.alive.store(false, .release); }
            var code: i32 = 0;
            if (!s.target.isNone()) {
                var arg_list = std.ArrayList(Dynamic).empty; defer arg_list.deinit(std.heap.c_allocator);
                for (0..s.args.len()) |i| arg_list.append(std.heap.c_allocator, s.args.getItem(i)) catch {};
                code = if (s.target.builtin_call(std.heap.c_allocator, arg_list.items, s.kwargs)) |_| 0 else |_| 1;
            }
            s.exitcode.store(code, .release);
            s.done.store(true, .release);
        }
    }.run, .{ps});
    return Dynamic.initNone();
}
fn pr_join(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const ps = try getPtr(ProcState, a, "_ps");
    if (ps.thread) |t| { t.join(); ps.thread = null; }
    if (ps.done.load(.acquire)) putRaw(a[0], "exitcode", Dynamic.initInt(@intCast(ps.exitcode.load(.acquire))));
    return Dynamic.initNone();
}
fn pr_alive(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initBool((try getPtr(ProcState, a, "_ps")).alive.load(.acquire)); }
fn pr_term(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    (try getPtr(ProcState, a, "_ps")).alive.store(false, .release);
    putRaw(a[0], "exitcode", Dynamic.initInt(-15));
    return Dynamic.initNone();
}
fn fn_Process(_: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    const target = kwGet(kwargs, "target") orelse (if (args.len > 1) args[1] else if (args.len == 1) args[0] else Dynamic.initNone());
    const call_args = kwGet(kwargs, "args") orelse (if (args.len > 3) args[3] else if (args.len == 2) args[1] else Dynamic.initList(std.ArrayList(Dynamic).empty));
    const heap = std.heap.c_allocator;
    const d = Dynamic.initDict(heap);
    const st = try heap.create(ProcState);
    st.* = .{ .target = target, .args = call_args, .kwargs = kwGet(kwargs, "kwargs") };
    putRaw(d, "__bind_methods__", Dynamic.initBool(true)); putRaw(d, "_ps", Dynamic.initObject(st));
    putRaw(d, "pid", Dynamic.initInt(@intCast(next_proc_id.fetchAdd(1, .monotonic))));
    putRaw(d, "name", kwGet(kwargs, "name") orelse Dynamic.initStr("Process")); putRaw(d, "exitcode", Dynamic.initNone());
    putFn(d, "start", pr_start); putFn(d, "join", pr_join); putFn(d, "is_alive", pr_alive);
    putFn(d, "terminate", pr_term); putFn(d, "kill", pr_term); putFn(d, "close", noopFn);
    return d;
}

const MapCtx = struct { func: Dynamic, inputs: []const Dynamic, outputs: []Dynamic, next_idx: std.atomic.Value(usize), err_flag: std.atomic.Value(bool), star: bool };
fn poolWorker(ctx: *MapCtx) void {
    defer @import("datatype/arena.zig").deinitThreadArenas(); const heap = std.heap.c_allocator;
    while (true) {
        const idx = ctx.next_idx.fetchAdd(1, .monotonic);
        if (idx >= ctx.inputs.len) break;
        const item = ctx.inputs[idx];
        const res = if (ctx.star) blk: {
            var sub = std.ArrayList(Dynamic).empty; defer sub.deinit(heap);
            for (0..item.len()) |k| sub.append(heap, item.getItem(k)) catch {};
            break :blk ctx.func.builtin_call(heap, sub.items, null);
        } else ctx.func.builtin_call(heap, &[_]Dynamic{item}, null);
        if (res) |val| ctx.outputs[idx] = val else |_| { ctx.err_flag.store(true, .release); ctx.outputs[idx] = Dynamic.initNone(); }
    }
}
fn runPoolMap(alloc: std.mem.Allocator, n_workers: usize, func: Dynamic, iterable: Dynamic, star: bool) !Dynamic {
    const total = iterable.len();
    var out_list = std.ArrayList(Dynamic).empty;
    if (total == 0) return Dynamic.initList(out_list);
    const inputs = try alloc.alloc(Dynamic, total); defer alloc.free(inputs);
    for (0..total) |i| inputs[i] = iterable.getItem(i);
    const outputs = try alloc.alloc(Dynamic, total); defer alloc.free(outputs);
    var ctx = MapCtx{ .func = func, .inputs = inputs, .outputs = outputs, .next_idx = std.atomic.Value(usize).init(0), .err_flag = std.atomic.Value(bool).init(false), .star = star };
    const wc = @min(@max(n_workers, 1), @min(total, 1024));
    const threads = try alloc.alloc(std.Thread, wc); defer alloc.free(threads);
    var spawned: usize = 0;
    for (0..wc) |w| if (std.Thread.spawn(.{}, poolWorker, .{&ctx})) |t| { threads[spawned] = t; spawned += 1; } else |_| if (w == 0) poolWorker(&ctx);
    for (threads[0..spawned]) |t| t.join();
    if (ctx.err_flag.load(.acquire)) return error.RuntimeError;
    try out_list.appendSlice(alloc, outputs);
    return Dynamic.initList(out_list);
}
fn pl_map_impl(al: std.mem.Allocator, a: []const Dynamic, star: bool) anyerror!Dynamic {
    if (a.len < 3 or a[0].value != .dict_type) return error.TypeError;
    const w = try asI64(a[0].value.dict_type.get(Dynamic.initStr("_workers")) orelse return error.ValueError);
    if (w <= 0) return error.ValueError;
    return runPoolMap(al, @intCast(@min(w, 1024)), a[1], a[2], star);
}
fn pl_map(al: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return pl_map_impl(al, a, false); }
fn pl_starmap(al: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return pl_map_impl(al, a, true); }
fn pl_apply(al: std.mem.Allocator, a: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    if (a.len < 2) return error.TypeError;
    const call_a = if (a.len > 2) a[2] else kwGet(kw, "args") orelse Dynamic.initList(std.ArrayList(Dynamic).empty);
    var sub = std.ArrayList(Dynamic).empty; defer sub.deinit(al);
    for (0..call_a.len()) |i| try sub.append(al, call_a.getItem(i));
    return a[1].builtin_call(std.heap.c_allocator, sub.items, if (a.len > 3) a[3] else kwGet(kw, "kwds"));
}
fn fn_Pool(_: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    const p_opt = if (args.len > 0) args[0] else kwGet(kwargs, "processes") orelse Dynamic.initNone();
    const workers: usize = if (p_opt.isNone()) @min(std.Thread.getCpuCount() catch 1, 1024) else blk: {
        const v = try asI64(p_opt);
        if (v <= 0) return error.ValueError;
        break :blk @intCast(@min(v, 1024));
    };
    const d = Dynamic.initDict(std.heap.c_allocator);
    putRaw(d, "__bind_methods__", Dynamic.initBool(true)); putRaw(d, "_workers", Dynamic.initInt(@intCast(workers)));
    putFn(d, "map", pl_map); putFn(d, "starmap", pl_starmap); putFn(d, "apply", pl_apply);
    putFn(d, "close", noopFn); putFn(d, "terminate", noopFn); putFn(d, "join", noopFn);
    putFn(d, "__enter__", selfFn); putFn(d, "__exit__", exitFalseFn);
    return d;
}
fn getLockFn(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len == 0 or a[0].value != .dict_type) return error.TypeError;
    return a[0].value.dict_type.get(Dynamic.initStr("_lock")) orelse Dynamic.initNone();
}
fn arr_len(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len == 0 or a[0].value != .dict_type) return error.TypeError;
    return Dynamic.initInt(@intCast((a[0].value.dict_type.get(Dynamic.initStr("_arr")) orelse return error.ValueError).len()));
}
fn arr_get(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 2 or a[0].value != .dict_type) return error.TypeError;
    return (a[0].value.dict_type.get(Dynamic.initStr("_arr")) orelse return error.ValueError).getDynamicItem(a[1]);
}
fn arr_set(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 3 or a[0].value != .dict_type) return error.TypeError;
    var arr = a[0].value.dict_type.get(Dynamic.initStr("_arr")) orelse return error.ValueError;
    try arr.setDynamicItem(a[1], a[2]);
    return Dynamic.initNone();
}
fn fn_Value(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const d = Dynamic.initDict(std.heap.c_allocator);
    putRaw(d, "__bind_methods__", Dynamic.initBool(true)); putRaw(d, "value", if (args.len > 1) args[1] else Dynamic.initInt(0));
    putRaw(d, "_lock", try fn_Lock(alloc, &.{}, null)); putFn(d, "get_lock", getLockFn);
    return d;
}
fn fn_Array(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 2) return error.TypeError;
    const heap = std.heap.c_allocator;
    var list = std.ArrayList(Dynamic).empty;
    if (asI64(args[1])) |sz| {
        if (sz < 0 or sz > 64_000_000) return error.ValueError;
        for (0..@intCast(sz)) |_| try list.append(heap, Dynamic.initInt(0));
    } else |_| for (0..args[1].len()) |i| try list.append(heap, args[1].getItem(i));
    const d = Dynamic.initDict(heap);
    putRaw(d, "__bind_methods__", Dynamic.initBool(true)); putRaw(d, "_arr", Dynamic.initList(list));
    putRaw(d, "_lock", try fn_Lock(alloc, &.{}, null)); putFn(d, "get_lock", getLockFn);
    putFn(d, "__len__", arr_len); putFn(d, "__getitem__", arr_get); putFn(d, "__setitem__", arr_set);
    return d;
}
pub fn builtin_getattr(attr: []const u8) Dynamic {
    const F = struct { n: []const u8, f: *const fn (std.mem.Allocator, []const Dynamic, ?Dynamic) anyerror!Dynamic };
    const funcs = [_]F{
        .{ .n = "cpu_count", .f = fn_cpu_count }, .{ .n = "Process", .f = fn_Process }, .{ .n = "Pool", .f = fn_Pool },
        .{ .n = "Queue", .f = fn_Queue }, .{ .n = "SimpleQueue", .f = fn_Queue }, .{ .n = "Pipe", .f = fn_Pipe },
        .{ .n = "Lock", .f = fn_Lock }, .{ .n = "RLock", .f = fn_Lock }, .{ .n = "Event", .f = fn_Event },
        .{ .n = "Value", .f = fn_Value }, .{ .n = "Array", .f = fn_Array },
    };
    for (funcs) |entry| if (std.mem.eql(u8, attr, entry.n)) return Dynamic{ .value = .{ .func_type_slice = entry.f } };
    return Dynamic.initNone();
}
pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
