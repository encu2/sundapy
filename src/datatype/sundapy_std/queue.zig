const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

pub const Empty = "Empty";
pub const Full = "Full";

const QueueKind = enum { fifo, lifo, priority, simple };

const QueueState = struct {
    mtx: std.atomic.Mutex = .unlocked,
    kind: QueueKind,
    maxsize: usize,
    items: std.ArrayList(Dynamic) = .empty,
    head: usize = 0,
    unfinished: usize = 0,

    fn lock(self: *QueueState) void {
        while (!self.mtx.tryLock()) std.atomic.spinLoopHint();
    }
    fn unlock(self: *QueueState) void {
        self.mtx.unlock();
    }
    fn countUnlocked(self: *const QueueState) usize {
        return self.items.items.len - self.head;
    }
    fn pushUnlocked(self: *QueueState, item: Dynamic) !void {
        const alloc = std.heap.c_allocator;
        if (self.kind == .priority) {
            try self.items.append(alloc, item);
            var idx = self.items.items.len - 1;
            while (idx > 0) {
                const parent = (idx - 1) / 2;
                if (self.items.items[idx].lt(self.items.items[parent]).toBool()) {
                    const tmp = self.items.items[parent];
                    self.items.items[parent] = self.items.items[idx];
                    self.items.items[idx] = tmp;
                    idx = parent;
                } else break;
            }
        } else {
            try self.items.append(alloc, item);
        }
        self.unfinished += 1;
    }
    fn popUnlocked(self: *QueueState) Dynamic {
        if (self.kind == .lifo) {
            return self.items.pop().?;
        }
        if (self.kind == .priority) {
            const top = self.items.items[0];
            const last = self.items.pop().?;
            if (self.items.items.len > 0) {
                self.items.items[0] = last;
                var idx: usize = 0;
                const n = self.items.items.len;
                while (true) {
                    const l = idx * 2 + 1;
                    const r = l + 1;
                    var smallest = idx;
                    if (l < n and self.items.items[l].lt(self.items.items[smallest]).toBool()) smallest = l;
                    if (r < n and self.items.items[r].lt(self.items.items[smallest]).toBool()) smallest = r;
                    if (smallest == idx) break;
                    const tmp = self.items.items[idx];
                    self.items.items[idx] = self.items.items[smallest];
                    self.items.items[smallest] = tmp;
                    idx = smallest;
                }
            }
            return top;
        }
        const val = self.items.items[self.head];
        self.head += 1;
        if (self.head > 64 and self.head * 2 >= self.items.items.len) {
            const rem = self.items.items.len - self.head;
            std.mem.copyForwards(Dynamic, self.items.items[0..rem], self.items.items[self.head..]);
            self.items.shrinkRetainingCapacity(rem);
            self.head = 0;
        }
        return val;
    }
};

fn nowNs() i128 {
    var ts: std.os.linux.timespec = undefined;
    _ = std.os.linux.clock_gettime(.MONOTONIC, &ts);
    return @as(i128, ts.sec) * 1_000_000_000 + ts.nsec;
}

fn getState(self: Dynamic) !*QueueState {
    if (self.value == .dict_type) {
        if (self.value.dict_type.get(Dynamic.initStr("_qs"))) |obj| {
            if (obj.value == .py_obj_type and obj.value.py_obj_type != null) {
                return @ptrCast(@alignCast(obj.value.py_obj_type.?));
            }
        }
    }
    return error.TypeError;
}

const QMethods = struct {
    fn qsize(_: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        const st = try getState(ag[0]);
        st.lock(); defer st.unlock();
        return Dynamic.initInt(@intCast(st.countUnlocked()));
    }
    fn empty(_: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        const st = try getState(ag[0]);
        st.lock(); defer st.unlock();
        return Dynamic.initBool(st.countUnlocked() == 0);
    }
    fn full(_: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        const st = try getState(ag[0]);
        st.lock(); defer st.unlock();
        return Dynamic.initBool(st.maxsize > 0 and st.countUnlocked() >= st.maxsize);
    }
    fn put(_: std.mem.Allocator, ag: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
        if (ag.len < 2) return error.TypeError;
        const st = try getState(ag[0]);
        var block = if (ag.len > 2 and !ag[2].isNone()) ag[2].toBool() else true;
        var timeout_dyn: Dynamic = if (ag.len > 3) ag[3] else Dynamic.initNone();
        if (kw) |k| if (k.value == .dict_type) {
            if (k.value.dict_type.get(Dynamic.initStr("block"))) |v| block = v.toBool();
            if (k.value.dict_type.get(Dynamic.initStr("timeout"))) |v| timeout_dyn = v;
        };
        if (st.kind == .simple) block = true;
        var deadline: ?i128 = null;
        if (block and !timeout_dyn.isNone()) {
            const tf = timeout_dyn.toFloat();
            if (tf < 0.0) return error.ValueError;
            deadline = nowNs() + @as(i128, @intFromFloat(tf * 1_000_000_000.0));
        }
        while (true) {
            st.lock();
            if (st.maxsize == 0 or st.countUnlocked() < st.maxsize) {
                defer st.unlock();
                try st.pushUnlocked(ag[1]);
                return Dynamic.initNone();
            }
            st.unlock();
            if (!block) return error.Full;
            if (deadline) |dl| if (nowNs() >= dl) return error.Full;
            std.atomic.spinLoopHint();
            std.Thread.yield() catch {};
        }
    }
    fn put_nowait(_: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        if (ag.len < 2) return error.TypeError;
        const st = try getState(ag[0]);
        st.lock(); defer st.unlock();
        if (st.maxsize > 0 and st.countUnlocked() >= st.maxsize) return error.Full;
        try st.pushUnlocked(ag[1]);
        return Dynamic.initNone();
    }
    fn get(_: std.mem.Allocator, ag: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
        const st = try getState(ag[0]);
        var block = if (ag.len > 1 and !ag[1].isNone()) ag[1].toBool() else true;
        var timeout_dyn: Dynamic = if (ag.len > 2) ag[2] else Dynamic.initNone();
        if (kw) |k| if (k.value == .dict_type) {
            if (k.value.dict_type.get(Dynamic.initStr("block"))) |v| block = v.toBool();
            if (k.value.dict_type.get(Dynamic.initStr("timeout"))) |v| timeout_dyn = v;
        };
        var deadline: ?i128 = null;
        if (block and !timeout_dyn.isNone()) {
            const tf = timeout_dyn.toFloat();
            if (tf < 0.0) return error.ValueError;
            deadline = nowNs() + @as(i128, @intFromFloat(tf * 1_000_000_000.0));
        }
        while (true) {
            st.lock();
            if (st.countUnlocked() > 0) {
                defer st.unlock();
                return st.popUnlocked();
            }
            st.unlock();
            if (!block) return error.Empty;
            if (deadline) |dl| if (nowNs() >= dl) return error.Empty;
            std.atomic.spinLoopHint();
            std.Thread.yield() catch {};
        }
    }
    fn get_nowait(_: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        const st = try getState(ag[0]);
        st.lock(); defer st.unlock();
        if (st.countUnlocked() == 0) return error.Empty;
        return st.popUnlocked();
    }
    fn task_done(_: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        const st = try getState(ag[0]);
        st.lock(); defer st.unlock();
        if (st.unfinished == 0) return error.ValueError;
        st.unfinished -= 1;
        return Dynamic.initNone();
    }
    fn join(_: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        const st = try getState(ag[0]);
        while (true) {
            st.lock();
            const done = (st.unfinished == 0);
            st.unlock();
            if (done) return Dynamic.initNone();
            std.atomic.spinLoopHint();
        }
    }
};

fn makeQueue(alloc: std.mem.Allocator, kind: QueueKind, args: []const Dynamic, kw: ?Dynamic) !Dynamic {
    var ms_i: i64 = if (kind != .simple and args.len > 0 and !args[0].isNone()) args[0].toInt() else 0;
    if (kind != .simple and kw != null and kw.?.value == .dict_type) {
        if (kw.?.value.dict_type.get(Dynamic.initStr("maxsize"))) |v| ms_i = v.toInt();
    }
    const maxsize: usize = if (ms_i <= 0) 0 else @intCast(ms_i);
    const st = try std.heap.c_allocator.create(QueueState);
    st.* = .{ .kind = kind, .maxsize = maxsize };

    const d = Dynamic.initDict(alloc); const dt = d.value.dict_type;
    dt.put(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true)) catch {};
    dt.put(Dynamic.initStr("_qs"), Dynamic.initObject(st)) catch {};
    dt.put(Dynamic.initStr("maxsize"), Dynamic.initInt(if (ms_i < 0) ms_i else @intCast(maxsize))) catch {};
    const bind = [_]struct { []const u8, *const fn (std.mem.Allocator, []const Dynamic, ?Dynamic) anyerror!Dynamic }{
        .{ "qsize", QMethods.qsize }, .{ "empty", QMethods.empty }, .{ "full", QMethods.full },
        .{ "put", QMethods.put }, .{ "put_nowait", QMethods.put_nowait },
        .{ "get", QMethods.get }, .{ "get_nowait", QMethods.get_nowait },
        .{ "task_done", QMethods.task_done }, .{ "join", QMethods.join },
    };
    for (bind) |e| dt.put(Dynamic.initStr(e[0]), .{ .value = .{ .func_type_slice = e[1] } }) catch {};
    return d;
}

fn fn_Queue(a: std.mem.Allocator, ag: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic { return makeQueue(a, .fifo, ag, kw); }
fn fn_LifoQueue(a: std.mem.Allocator, ag: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic { return makeQueue(a, .lifo, ag, kw); }
fn fn_PriorityQueue(a: std.mem.Allocator, ag: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic { return makeQueue(a, .priority, ag, kw); }
fn fn_SimpleQueue(a: std.mem.Allocator, ag: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic { return makeQueue(a, .simple, ag, kw); }

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "Empty")) return Dynamic.initStr(Empty);
    if (std.mem.eql(u8, attr, "Full")) return Dynamic.initStr(Full);
    if (std.mem.eql(u8, attr, "Queue")) return .{ .value = .{ .func_type_slice = fn_Queue } };
    if (std.mem.eql(u8, attr, "LifoQueue")) return .{ .value = .{ .func_type_slice = fn_LifoQueue } };
    if (std.mem.eql(u8, attr, "PriorityQueue")) return .{ .value = .{ .func_type_slice = fn_PriorityQueue } };
    if (std.mem.eql(u8, attr, "SimpleQueue")) return .{ .value = .{ .func_type_slice = fn_SimpleQueue } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
