const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;
const arena = @import("datatype/arena.zig");
const sync = @import("datatype/dynamic/sync.zig");
const zig_obj = @import("datatype/dynamic/zig_obj.zig");

const RING_CAP: usize = 1024;
const RING_MASK: usize = RING_CAP - 1;

pub const InterpQueue = struct {
    pub const __sundapy_class_name__: []const u8 = "Queue";

    slots: [RING_CAP]Dynamic = @splat(Dynamic.initNone()),
    head: std.atomic.Value(usize) align(std.atomic.cache_line) = .init(0),
    tail: std.atomic.Value(usize) align(std.atomic.cache_line) = .init(0),
    overflow: std.ArrayList(Dynamic) = .empty,
    mu: sync.Mutex = .{},
    not_empty: sync.Cond = .{},
    not_full: sync.Cond = .{},
    maxsize: usize = 0,
    alloc: std.mem.Allocator,

    pub fn init(alloc: std.mem.Allocator, maxsize: usize) InterpQueue {
        return .{ .alloc = alloc, .maxsize = maxsize };
    }

    pub fn deinit(self: *InterpQueue) void {
        self.overflow.deinit(self.alloc);
    }

    fn countLocked(self: *const InterpQueue) usize {
        const h = self.head.load(.monotonic);
        const t = self.tail.load(.monotonic);
        return (t -% h) + self.overflow.items.len;
    }

    pub fn qsize(self: *InterpQueue) i64 {
        self.mu.lock();
        defer self.mu.unlock();
        return @intCast(self.countLocked());
    }

    pub fn empty(self: *InterpQueue) bool {
        return self.qsize() == 0;
    }

    pub fn full(self: *InterpQueue) bool {
        if (self.maxsize == 0) return false;
        return @as(usize, @intCast(self.qsize())) >= self.maxsize;
    }

    pub fn put(self: *InterpQueue, item: Dynamic) anyerror!Dynamic {
        self.mu.lock();
        defer self.mu.unlock();
        while (self.maxsize > 0 and self.countLocked() >= self.maxsize) {
            self.not_full.wait(&self.mu);
        }
        const h = self.head.load(.monotonic);
        const t = self.tail.load(.monotonic);
        if ((t -% h) < RING_CAP and self.overflow.items.len == 0) {
            self.slots[t & RING_MASK] = item;
            self.tail.store(t +% 1, .release);
        } else {
            try self.overflow.append(self.alloc, item);
        }
        self.not_empty.notifyOne();
        return Dynamic.initNone();
    }

    pub fn get(self: *InterpQueue, timeout_arg: Dynamic) anyerror!Dynamic {
        const timeout_ns: ?u64 = if (timeout_arg.isNone()) null else blk: {
            const sec = timeout_arg.toFloat();
            if (sec < 0) return error.ValueError;
            break :blk @intFromFloat(sec * 1_000_000_000.0);
        };
        self.mu.lock();
        defer self.mu.unlock();
        while (self.countLocked() == 0) {
            if (!self.not_empty.waitTimeoutNs(&self.mu, timeout_ns)) return error.QueueEmpty;
        }
        const h = self.head.load(.monotonic);
        const t = self.tail.load(.monotonic);
        var val = Dynamic.initNone();
        if (t != h) {
            val = self.slots[h & RING_MASK];
            self.head.store(h +% 1, .release);
            if (self.overflow.items.len > 0) {
                const moved = self.overflow.orderedRemove(0);
                const nt = self.tail.load(.monotonic);
                self.slots[nt & RING_MASK] = moved;
                self.tail.store(nt +% 1, .release);
            }
        } else {
            val = self.overflow.orderedRemove(0);
        }
        self.not_full.notifyOne();
        return val;
    }
};

fn evalSimpleExpr(ns: Dynamic, raw_expr: []const u8) anyerror!Dynamic {
    const s = std.mem.trim(u8, raw_expr, " \t\r\n");
    if (s.len == 0) return Dynamic.initNone();
    if (std.mem.eql(u8, s, "True")) return Dynamic.initBool(true);
    if (std.mem.eql(u8, s, "False")) return Dynamic.initBool(false);
    if (std.mem.eql(u8, s, "None")) return Dynamic.initNone();
    if (std.mem.indexOf(u8, s, "==")) |pos| {
        const l = try evalSimpleExpr(ns, s[0..pos]);
        const r = try evalSimpleExpr(ns, s[pos + 2 ..]);
        return l.eq(r);
    }
    if (std.mem.indexOf(u8, s, "!=")) |pos| {
        const l = try evalSimpleExpr(ns, s[0..pos]);
        const r = try evalSimpleExpr(ns, s[pos + 2 ..]);
        return l.neq(r);
    }
    if ((s[0] == '"' and s[s.len - 1] == '"') or (s[0] == '\'' and s[s.len - 1] == '\'')) {
        if (s.len >= 2) return Dynamic.initStr(try arena.alloc.dupe(u8, s[1 .. s.len - 1]));
    }
    if (std.fmt.parseInt(i64, s, 10)) |iv| return Dynamic.initInt(iv) else |_| {}
    if (std.fmt.parseFloat(f64, s)) |fv| return Dynamic.initFloat(fv) else |_| {}
    if (ns.value == .dict_type) {
        if (ns.value.dict_type.get(Dynamic.initStr(s))) |v| return v;
    }
    return error.NameError;
}

fn execIsolatedCode(ns: Dynamic, code: []const u8) anyerror!void {
    var line_it = std.mem.splitScalar(u8, code, '\n');
    while (line_it.next()) |raw_line| {
        var stmt_it = std.mem.splitScalar(u8, raw_line, ';');
        while (stmt_it.next()) |raw_stmt| {
            const stmt = std.mem.trim(u8, raw_stmt, " \t\r");
            if (stmt.len == 0 or stmt[0] == '#') continue;
            if (std.mem.startsWith(u8, stmt, "assert ")) {
                const cond = try evalSimpleExpr(ns, stmt[7..]);
                if (!cond.toBool()) return error.AssertionError;
                continue;
            }
            if (std.mem.indexOfScalar(u8, stmt, '=')) |eq_idx| {
                if (eq_idx > 0 and (eq_idx + 1 >= stmt.len or stmt[eq_idx + 1] != '=') and stmt[eq_idx - 1] != '!' and stmt[eq_idx - 1] != '<' and stmt[eq_idx - 1] != '>') {
                    const lhs = std.mem.trim(u8, stmt[0..eq_idx], " \t");
                    const rhs = try evalSimpleExpr(ns, stmt[eq_idx + 1 ..]);
                    const owned_k = try arena.default_alloc.dupe(u8, lhs);
                    try ns.dictSet(Dynamic.initStr(owned_k), rhs);
                    continue;
                }
            }
            _ = try evalSimpleExpr(ns, stmt);
        }
    }
}

pub const InterpreterObj = struct {
    pub const __sundapy_class_name__: []const u8 = "Interpreter";

    id: i64,
    closed: std.atomic.Value(bool) = .init(false),
    running: std.atomic.Value(bool) = .init(false),
    locals: Dynamic,

    pub fn is_running(self: *const InterpreterObj) bool {
        return self.running.load(.acquire);
    }

    pub fn close(self: *InterpreterObj) anyerror!Dynamic {
        if (self.id == 0) return error.InterpreterError;
        self.closed.store(true, .release);
        removeInterpreter(self.id);
        return Dynamic.initNone();
    }

    pub fn exec(self: *InterpreterObj, code_arg: Dynamic) anyerror!Dynamic {
        if (self.closed.load(.acquire)) return error.InterpreterError;
        const code = switch (code_arg.value) {
            .str_type => |s| s,
            .bytes_type => |b| b,
            else => return error.TypeError,
        };
        const Ctx = struct {
            interp: *InterpreterObj,
            src: []const u8,
            err: ?anyerror = null,
            fn run(ctx: *@This()) void {
                defer arena.deinitThreadArenas();
                const prev = tls_current_interp;
                tls_current_interp = ctx.interp;
                defer tls_current_interp = prev;
                ctx.interp.running.store(true, .release);
                defer ctx.interp.running.store(false, .release);
                var scope = arena.ArenaScope.init();
                scope.enter();
                defer scope.exit();
                execIsolatedCode(ctx.interp.locals, ctx.src) catch |e| {
                    ctx.err = e;
                };
            }
        };
        var ctx = Ctx{ .interp = self, .src = code };
        const t = try std.Thread.spawn(.{}, Ctx.run, .{&ctx});
        t.join();
        if (ctx.err) |e| return e;
        return Dynamic.initNone();
    }

    pub fn call(self: *InterpreterObj, args: []const Dynamic) anyerror!Dynamic {
        if (self.closed.load(.acquire)) return error.InterpreterError;
        if (args.len == 0) return error.TypeError;
        const Ctx = struct {
            interp: *InterpreterObj,
            func: Dynamic,
            call_args: []const Dynamic,
            result: Dynamic = Dynamic.initNone(),
            err: ?anyerror = null,
            fn run(ctx: *@This()) void {
                defer arena.deinitThreadArenas();
                const prev = tls_current_interp;
                tls_current_interp = ctx.interp;
                defer tls_current_interp = prev;
                ctx.interp.running.store(true, .release);
                defer ctx.interp.running.store(false, .release);
                ctx.result = ctx.func.builtin_call(arena.default_alloc, ctx.call_args, null) catch |e| {
                    ctx.err = e;
                    return;
                };
            }
        };
        var ctx = Ctx{
            .interp = self,
            .func = args[0],
            .call_args = if (args.len > 1) args[1..] else &.{},
        };
        const t = try std.Thread.spawn(.{}, Ctx.run, .{&ctx});
        t.join();
        if (ctx.err) |e| return e;
        return ctx.result;
    }
};

var reg_mu: sync.Mutex = .{};
var next_interp_id: i64 = 1;
var main_interp: ?*InterpreterObj = null;
var active_interps: std.ArrayList(*InterpreterObj) = .empty;
threadlocal var tls_current_interp: ?*InterpreterObj = null;

fn ensureMainLocked() !*InterpreterObj {
    if (main_interp) |m| return m;
    const alloc = arena.default_alloc;
    const m = try alloc.create(InterpreterObj);
    m.* = .{ .id = 0, .locals = try Dynamic.tryInitDict(alloc) };
    main_interp = m;
    try active_interps.append(alloc, m);
    return m;
}

fn removeInterpreter(id: i64) void {
    reg_mu.lock();
    defer reg_mu.unlock();
    for (active_interps.items, 0..) |it, idx| {
        if (it.id == id) {
            _ = active_interps.orderedRemove(idx);
            return;
        }
    }
}

pub fn get_main() anyerror!Dynamic {
    reg_mu.lock();
    defer reg_mu.unlock();
    const m = try ensureMainLocked();
    return zig_obj.initZigObjPtr(InterpreterObj, m);
}

pub fn get_current() anyerror!Dynamic {
    if (tls_current_interp) |cur| return zig_obj.initZigObjPtr(InterpreterObj, cur);
    return get_main();
}

pub fn create() anyerror!Dynamic {
    reg_mu.lock();
    defer reg_mu.unlock();
    _ = try ensureMainLocked();
    const alloc = arena.default_alloc;
    const obj = try alloc.create(InterpreterObj);
    const id = next_interp_id;
    next_interp_id += 1;
    obj.* = .{ .id = id, .locals = try Dynamic.tryInitDict(alloc) };
    try active_interps.append(alloc, obj);
    return zig_obj.initZigObjPtr(InterpreterObj, obj);
}

pub fn list_all() anyerror!Dynamic {
    reg_mu.lock();
    defer reg_mu.unlock();
    _ = try ensureMainLocked();
    const alloc = arena.alloc;
    var list = std.ArrayList(Dynamic).empty;
    errdefer list.deinit(alloc);
    for (active_interps.items) |it| {
        if (!it.closed.load(.acquire)) {
            try list.append(alloc, zig_obj.initZigObjPtr(InterpreterObj, it));
        }
    }
    return Dynamic.initListWith(alloc, list);
}

pub fn create_queue(maxsize_arg: anytype) anyerror!Dynamic {
    const ms_d = Dynamic.fromAny(maxsize_arg);
    const ms: usize = if (ms_d.isNone()) 0 else @intCast(@max(0, ms_d.toInt()));
    const alloc = arena.default_alloc;
    const q = try alloc.create(InterpQueue);
    q.* = InterpQueue.init(alloc, ms);
    return zig_obj.initZigObjPtr(InterpQueue, q);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "get_main")) return .{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return get_main(); } }.f } };
    if (std.mem.eql(u8, attr, "get_current")) return .{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return get_current(); } }.f } };
    if (std.mem.eql(u8, attr, "create")) return .{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return create(); } }.f } };
    if (std.mem.eql(u8, attr, "list_all")) return .{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return list_all(); } }.f } };
    if (std.mem.eql(u8, attr, "create_queue")) return .{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return create_queue(if (a.len > 0) a[0] else Dynamic.initInt(0)); } }.f } };
    if (std.mem.eql(u8, attr, "InterpreterError")) return Dynamic.initStr("InterpreterError");
    if (std.mem.eql(u8, attr, "QueueEmpty")) return Dynamic.initStr("QueueEmpty");
    if (std.mem.eql(u8, attr, "QueueFull")) return Dynamic.initStr("QueueFull");
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
