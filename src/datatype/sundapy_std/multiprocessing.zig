const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;
const linux = std.os.linux;

var next_proc_id = std.atomic.Value(i64).init(10000);

inline fn kwGet(kwargs: ?Dynamic, key: []const u8) ?Dynamic {
    if (kwargs) |kw| if (kw.value == .dict_type) return kw.value.dict_type.get(Dynamic.initStr(key));
    return null;
}

inline fn asI64(d: Dynamic) !i64 {
    return switch (d.value) {
        .i64_type => |v| v, .i32_type => |v| v, .i16_type => |v| v, .i8_type => |v| v,
        .u64_type => |v| @intCast(v), .u32_type => |v| v, .u16_type => |v| v, .u8_type => |v| v,
        .bool_type => |v| if (v) 1 else 0,
        else => error.TypeError,
    };
}

inline fn asF64(d: Dynamic) !f64 {
    return switch (d.value) { .float_type => |v| v, else => @floatFromInt(try asI64(d)) };
}

inline fn putRaw(d: Dynamic, key: []const u8, val: Dynamic) void {
    d.value.dict_type.put(Dynamic.initStr(key), val) catch {};
}

inline fn putFn(d: Dynamic, key: []const u8, f: *const fn (std.mem.Allocator, []const Dynamic, ?Dynamic) anyerror!Dynamic) void {
    putRaw(d, key, Dynamic{ .value = .{ .func_type_slice = f } });
}

inline fn getPtr(comptime T: type, self: Dynamic, field: []const u8) !*T {
    const raw = self.value.dict_type.get(Dynamic.initStr(field)) orelse return error.ValueError;
    return @ptrFromInt(@as(usize, @bitCast(try asI64(raw))));
}

fn sleepUs(us: u64) void {
    const req = linux.timespec{ .sec = @intCast(us / 1_000_000), .nsec = @intCast((us % 1_000_000) * 1000) };
    _ = linux.nanosleep(&req, null);
}

fn noopFn(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initNone(); }
fn selfFn(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return a[0]; }
fn exitFalseFn(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initBool(false); }

fn fn_cpu_count(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    return Dynamic.initInt(@intCast(std.Thread.getCpuCount() catch 1));
}

fn lck_acquire(_: std.mem.Allocator, a: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    const m = try getPtr(std.atomic.Mutex, a[0], "_mtx");
    if (!(if (a.len > 1) a[1] else kwGet(kw, "block") orelse Dynamic.initBool(true)).toBool()) return Dynamic.initBool(m.tryLock());
    while (!m.tryLock()) std.atomic.spinLoopHint();
    return Dynamic.initBool(true);
}
fn lck_release(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    (try getPtr(std.atomic.Mutex, a[0], "_mtx")).unlock();
    return Dynamic.initNone();
}
fn lck_exit(al: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    _ = try lck_release(al, a, null);
    return Dynamic.initBool(false);
}

fn fn_Lock(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const heap = std.heap.c_allocator;
    const mtx = try heap.create(std.atomic.Mutex);
    mtx.* = .unlocked;
    const d = Dynamic.initDict(heap);
    putRaw(d, "__bind_methods__", Dynamic.initBool(true));
    putRaw(d, "_mtx", Dynamic.initInt(@bitCast(@intFromPtr(mtx))));
    putFn(d, "acquire", lck_acquire); putFn(d, "release", lck_release);
    putFn(d, "__enter__", lck_acquire); putFn(d, "__exit__", lck_exit);
    return d;
}

fn ev_set(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    (try getPtr(std.atomic.Value(bool), a[0], "_ev")).store(true, .release);
    return Dynamic.initNone();
}
fn ev_clear(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    (try getPtr(std.atomic.Value(bool), a[0], "_ev")).store(false, .release);
    return Dynamic.initNone();
}
fn ev_is_set(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    return Dynamic.initBool((try getPtr(std.atomic.Value(bool), a[0], "_ev")).load(.acquire));
}
fn ev_wait(_: std.mem.Allocator, a: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    const fl = try getPtr(std.atomic.Value(bool), a[0], "_ev");
    const t_d = if (a.len > 1) a[1] else kwGet(kw, "timeout") orelse Dynamic.initNone();
    const max_us: ?u64 = if (t_d.isNone()) null else @intFromFloat(@max(0.0, (try asF64(t_d)) * 1_000_000.0));
    var waited: u64 = 0;
    while (!fl.load(.acquire)) {
        if (max_us) |m| if (waited >= m) return Dynamic.initBool(false);
        sleepUs(200); waited += 200;
    }
    return Dynamic.initBool(true);
}

fn fn_Event(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const heap = std.heap.c_allocator;
    const flag = try heap.create(std.atomic.Value(bool));
    flag.* = std.atomic.Value(bool).init(false);
    const d = Dynamic.initDict(heap);
    putRaw(d, "__bind_methods__", Dynamic.initBool(true));
    putRaw(d, "_ev", Dynamic.initInt(@bitCast(@intFromPtr(flag))));
    putFn(d, "set", ev_set); putFn(d, "clear", ev_clear);
    putFn(d, "is_set", ev_is_set); putFn(d, "wait", ev_wait);
    return d;
}

const QueueState = struct { mtx: std.atomic.Mutex = .unlocked, items: std.ArrayList(Dynamic) = .empty, maxsize: usize = 0 };

fn qPop(q: *QueueState, block: bool, timeout_opt: ?f64) !Dynamic {
    var waited: u64 = 0;
    const max_us: ?u64 = if (timeout_opt) |t| @intFromFloat(@max(0.0, t * 1_000_000.0)) else null;
    while (true) {
        while (!q.mtx.tryLock()) std.atomic.spinLoopHint();
        if (q.items.items.len > 0) { const v = q.items.orderedRemove(0); q.mtx.unlock(); return v; }
        q.mtx.unlock();
        if (!block or (max_us != null and waited >= max_us.?)) return error.Empty;
        sleepUs(200); waited += 200;
    }
}

fn q_put(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 2) return error.TypeError;
    const qs = try getPtr(QueueState, a[0], "_q");
    while (true) {
        while (!qs.mtx.tryLock()) std.atomic.spinLoopHint();
        if (qs.maxsize == 0 or qs.items.items.len < qs.maxsize) {
            try qs.items.append(std.heap.c_allocator, a[1]);
            qs.mtx.unlock(); return Dynamic.initNone();
        }
        qs.mtx.unlock(); sleepUs(200);
    }
}
fn q_put_nowait(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 2) return error.TypeError;
    const qs = try getPtr(QueueState, a[0], "_q");
    while (!qs.mtx.tryLock()) std.atomic.spinLoopHint();
    defer qs.mtx.unlock();
    if (qs.maxsize > 0 and qs.items.items.len >= qs.maxsize) return error.Full;
    try qs.items.append(std.heap.c_allocator, a[1]);
    return Dynamic.initNone();
}
fn q_get(_: std.mem.Allocator, a: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    const qs = try getPtr(QueueState, a[0], "_q");
    const blk_d = if (a.len > 1) a[1] else kwGet(kw, "block") orelse Dynamic.initBool(true);
    const t_d = if (a.len > 2) a[2] else kwGet(kw, "timeout") orelse Dynamic.initNone();
    return qPop(qs, blk_d.toBool(), if (t_d.isNone()) null else try asF64(t_d));
}
fn q_get_nowait(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    return qPop(try getPtr(QueueState, a[0], "_q"), false, null);
}
fn q_qsize(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const qs = try getPtr(QueueState, a[0], "_q"); while (!qs.mtx.tryLock()) std.atomic.spinLoopHint(); defer qs.mtx.unlock();
    return Dynamic.initInt(@intCast(qs.items.items.len));
}
fn q_empty(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const qs = try getPtr(QueueState, a[0], "_q"); while (!qs.mtx.tryLock()) std.atomic.spinLoopHint(); defer qs.mtx.unlock();
    return Dynamic.initBool(qs.items.items.len == 0);
}
fn q_full(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const qs = try getPtr(QueueState, a[0], "_q"); while (!qs.mtx.tryLock()) std.atomic.spinLoopHint(); defer qs.mtx.unlock();
    return Dynamic.initBool(qs.maxsize > 0 and qs.items.items.len >= qs.maxsize);
}

fn fn_Queue(_: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    const ms = try asI64(if (args.len > 0) args[0] else kwGet(kwargs, "maxsize") orelse Dynamic.initInt(0));
    const heap = std.heap.c_allocator;
    const q = try heap.create(QueueState);
    q.* = .{ .maxsize = if (ms > 0) @intCast(ms) else 0 };
    const d = Dynamic.initDict(heap);
    putRaw(d, "__bind_methods__", Dynamic.initBool(true));
    putRaw(d, "_q", Dynamic.initInt(@bitCast(@intFromPtr(q))));
    putFn(d, "put", q_put); putFn(d, "put_nowait", q_put_nowait);
    putFn(d, "get", q_get); putFn(d, "get_nowait", q_get_nowait);
    putFn(d, "qsize", q_qsize); putFn(d, "empty", q_empty);
    putFn(d, "full", q_full); putFn(d, "close", noopFn);
    return d;
}

fn pc_send(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 2) return error.TypeError;
    if ((a[0].value.dict_type.get(Dynamic.initStr("closed")) orelse Dynamic.initBool(false)).toBool()) return error.OSError;
    const q = try getPtr(QueueState, a[0], "_tx");
    while (!q.mtx.tryLock()) std.atomic.spinLoopHint();
    defer q.mtx.unlock();
    try q.items.append(std.heap.c_allocator, a[1]);
    return Dynamic.initNone();
}
fn pc_recv(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if ((a[0].value.dict_type.get(Dynamic.initStr("closed")) orelse Dynamic.initBool(false)).toBool()) return error.EOFError;
    return qPop(try getPtr(QueueState, a[0], "_rx"), true, null);
}
fn pc_poll(_: std.mem.Allocator, a: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    const q = try getPtr(QueueState, a[0], "_rx");
    const t_d = if (a.len > 1) a[1] else kwGet(kw, "timeout") orelse Dynamic.initFloat(0.0);
    const max_us: ?u64 = if (t_d.isNone()) null else @intFromFloat(@max(0.0, (try asF64(t_d)) * 1_000_000.0));
    var waited: u64 = 0;
    while (true) {
        while (!q.mtx.tryLock()) std.atomic.spinLoopHint();
        const has = q.items.items.len > 0; q.mtx.unlock();
        if (has) return Dynamic.initBool(true);
        if (max_us != null and waited >= max_us.?) return Dynamic.initBool(false);
        sleepUs(200); waited += 200;
    }
}
fn pc_close(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    putRaw(a[0], "closed", Dynamic.initBool(true));
    return Dynamic.initNone();
}
fn pc_exit(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    putRaw(a[0], "closed", Dynamic.initBool(true));
    return Dynamic.initBool(false);
}

fn makePipeConn(heap: std.mem.Allocator, rx: *QueueState, tx: *QueueState) Dynamic {
    const d = Dynamic.initDict(heap);
    putRaw(d, "__bind_methods__", Dynamic.initBool(true));
    putRaw(d, "_rx", Dynamic.initInt(@bitCast(@intFromPtr(rx))));
    putRaw(d, "_tx", Dynamic.initInt(@bitCast(@intFromPtr(tx))));
    putRaw(d, "closed", Dynamic.initBool(false));
    putFn(d, "send", pc_send); putFn(d, "recv", pc_recv);
    putFn(d, "poll", pc_poll); putFn(d, "close", pc_close);
    putFn(d, "__enter__", selfFn); putFn(d, "__exit__", pc_exit);
    return d;
}

fn fn_Pipe(alloc: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const heap = std.heap.c_allocator;
    const qa = try heap.create(QueueState);
    const qb = try heap.create(QueueState);
    qa.* = .{};
    qb.* = .{};
    const pair = [_]Dynamic{ makePipeConn(heap, qa, qb), makePipeConn(heap, qb, qa) };
    return Dynamic.initTuple(alloc, &pair);
}

const ProcState = struct { target: Dynamic, args: Dynamic, kwargs: ?Dynamic, thread: ?std.Thread = null, alive: std.atomic.Value(bool) = std.atomic.Value(bool).init(false), self_dict: Dynamic };

fn pr_start(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const ps = try getPtr(ProcState, a[0], "_ps");
    ps.alive.store(true, .release);
    ps.thread = try std.Thread.spawn(.{}, struct {
        fn run(s: *ProcState) void {
            defer s.alive.store(false, .release);
            if (!s.target.isNone()) {
                var arg_list = std.ArrayList(Dynamic).empty;
                defer arg_list.deinit(std.heap.c_allocator);
                for (0..s.args.len()) |i| arg_list.append(std.heap.c_allocator, s.args.getItem(i)) catch {};
                const code: i64 = if (s.target.builtin_call(std.heap.c_allocator, arg_list.items, s.kwargs)) |_| 0 else |_| 1;
                putRaw(s.self_dict, "exitcode", Dynamic.initInt(code));
            } else putRaw(s.self_dict, "exitcode", Dynamic.initInt(0));
        }
    }.run, .{ps});
    return Dynamic.initNone();
}
fn pr_join(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const ps = try getPtr(ProcState, a[0], "_ps"); if (ps.thread) |t| { t.join(); ps.thread = null; } return Dynamic.initNone();
}
fn pr_alive(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initBool((try getPtr(ProcState, a[0], "_ps")).alive.load(.acquire)); }
fn pr_term(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    (try getPtr(ProcState, a[0], "_ps")).alive.store(false, .release); putRaw(a[0], "exitcode", Dynamic.initInt(-15)); return Dynamic.initNone();
}

fn fn_Process(_: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    const target = kwGet(kwargs, "target") orelse (if (args.len > 1) args[1] else if (args.len == 1) args[0] else Dynamic.initNone());
    const call_args = kwGet(kwargs, "args") orelse (if (args.len > 3) args[3] else if (args.len == 2) args[1] else Dynamic.initList(std.ArrayList(Dynamic).empty));
    const heap = std.heap.c_allocator;
    const d = Dynamic.initDict(heap);
    const st = try heap.create(ProcState);
    st.* = .{ .target = target, .args = call_args, .kwargs = kwGet(kwargs, "kwargs"), .self_dict = d };
    putRaw(d, "__bind_methods__", Dynamic.initBool(true));
    putRaw(d, "_ps", Dynamic.initInt(@bitCast(@intFromPtr(st))));
    putRaw(d, "pid", Dynamic.initInt(next_proc_id.fetchAdd(1, .monotonic)));
    putRaw(d, "name", kwGet(kwargs, "name") orelse Dynamic.initStr("Process"));
    putRaw(d, "exitcode", Dynamic.initNone());
    putFn(d, "start", pr_start); putFn(d, "join", pr_join); putFn(d, "is_alive", pr_alive);
    putFn(d, "terminate", pr_term); putFn(d, "kill", pr_term); putFn(d, "close", noopFn);
    return d;
}

const MapCtx = struct { func: Dynamic, inputs: []const Dynamic, outputs: []Dynamic, next_idx: std.atomic.Value(usize), err_flag: std.atomic.Value(bool), star: bool };

fn poolWorker(ctx: *MapCtx) void {
    const heap = std.heap.c_allocator;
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
    const inputs = try alloc.alloc(Dynamic, total);
    defer alloc.free(inputs);
    for (0..total) |i| inputs[i] = iterable.getItem(i);
    const outputs = try alloc.alloc(Dynamic, total);
    defer alloc.free(outputs);

    var ctx = MapCtx{ .func = func, .inputs = inputs, .outputs = outputs, .next_idx = std.atomic.Value(usize).init(0), .err_flag = std.atomic.Value(bool).init(false), .star = star };
    const wc = @min(@max(n_workers, 1), total);
    const threads = try alloc.alloc(std.Thread, wc);
    defer alloc.free(threads);
    var spawned: usize = 0;
    for (0..wc) |w| {
        if (std.Thread.spawn(.{}, poolWorker, .{&ctx})) |t| { threads[spawned] = t; spawned += 1; } else |_| if (w == 0) poolWorker(&ctx);
    }
    for (threads[0..spawned]) |t| t.join();
    if (ctx.err_flag.load(.acquire)) return error.RuntimeError;
    try out_list.appendSlice(alloc, outputs);
    return Dynamic.initList(out_list);
}

fn pl_map(al: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 3) return error.TypeError;
    return runPoolMap(al, @intCast(try asI64(a[0].value.dict_type.get(Dynamic.initStr("_workers")).?)), a[1], a[2], false);
}
fn pl_starmap(al: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 3) return error.TypeError;
    return runPoolMap(al, @intCast(try asI64(a[0].value.dict_type.get(Dynamic.initStr("_workers")).?)), a[1], a[2], true);
}
fn pl_apply(al: std.mem.Allocator, a: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    if (a.len < 2) return error.TypeError;
    const call_a = if (a.len > 2) a[2] else kwGet(kw, "args") orelse Dynamic.initList(std.ArrayList(Dynamic).empty);
    var sub = std.ArrayList(Dynamic).empty; defer sub.deinit(al);
    for (0..call_a.len()) |i| try sub.append(al, call_a.getItem(i));
    return a[1].builtin_call(std.heap.c_allocator, sub.items, if (a.len > 3) a[3] else kwGet(kw, "kwds"));
}

fn fn_Pool(_: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    const p_opt = if (args.len > 0) args[0] else kwGet(kwargs, "processes") orelse Dynamic.initNone();
    const workers: usize = if (p_opt.isNone()) (std.Thread.getCpuCount() catch 1) else @intCast(@max(1, try asI64(p_opt)));
    const d = Dynamic.initDict(std.heap.c_allocator);
    putRaw(d, "__bind_methods__", Dynamic.initBool(true));
    putRaw(d, "_workers", Dynamic.initInt(@intCast(workers)));
    putFn(d, "map", pl_map); putFn(d, "starmap", pl_starmap); putFn(d, "apply", pl_apply);
    putFn(d, "close", noopFn); putFn(d, "terminate", noopFn); putFn(d, "join", noopFn);
    putFn(d, "__enter__", selfFn); putFn(d, "__exit__", exitFalseFn);
    return d;
}

fn getLockFn(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return a[0].value.dict_type.get(Dynamic.initStr("_lock")) orelse Dynamic.initNone(); }
fn arr_len(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initInt(@intCast(a[0].value.dict_type.get(Dynamic.initStr("_arr")).?.len())); }
fn arr_get(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return a[0].value.dict_type.get(Dynamic.initStr("_arr")).?.getDynamicItem(a[1]); }
fn arr_set(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { try a[0].value.dict_type.get(Dynamic.initStr("_arr")).?.setDynamicItem(a[1], a[2]); return Dynamic.initNone(); }

fn fn_Value(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const d = Dynamic.initDict(std.heap.c_allocator);
    putRaw(d, "__bind_methods__", Dynamic.initBool(true));
    putRaw(d, "value", if (args.len > 1) args[1] else Dynamic.initInt(0));
    putRaw(d, "_lock", try fn_Lock(alloc, &.{}, null));
    putFn(d, "get_lock", getLockFn);
    return d;
}

fn fn_Array(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 2) return error.TypeError;
    const heap = std.heap.c_allocator;
    var list = std.ArrayList(Dynamic).empty;
    if (asI64(args[1])) |sz| {
        for (0..@intCast(@max(0, sz))) |_| try list.append(heap, Dynamic.initInt(0));
    } else |_| {
        for (0..args[1].len()) |i| try list.append(heap, args[1].getItem(i));
    }
    const d = Dynamic.initDict(heap);
    putRaw(d, "__bind_methods__", Dynamic.initBool(true));
    putRaw(d, "_arr", Dynamic.initList(list));
    putRaw(d, "_lock", try fn_Lock(alloc, &.{}, null));
    putFn(d, "get_lock", getLockFn);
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
    for (funcs) |entry| { if (std.mem.eql(u8, attr, entry.n)) return Dynamic{ .value = .{ .func_type_slice = entry.f } }; }
    return Dynamic.initNone();
}
pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
