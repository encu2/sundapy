const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;
const linux = std.os.linux;

pub const Empty = "Empty";
pub const Full = "Full";

const QueueKind = enum { fifo, lifo, priority, simple };

const QueueState = struct {
    mtx: @import("datatype/dynamic/sync.zig").Mutex = .{},
    wait_seq: std.atomic.Value(u32) = .init(0),
    join_seq: std.atomic.Value(u32) = .init(0),
    kind: QueueKind,
    maxsize: usize,
    items: std.ArrayList(Dynamic) = .empty,
    head: usize = 0,
    unfinished: usize = 0,

    fn lock(self: *QueueState) void {
        self.mtx.lock();
    }
    fn unlock(self: *QueueState) void {
        self.mtx.unlock();
    }
    fn countUnlocked(self: *const QueueState) usize {
        return self.items.items.len - self.head;
    }
    fn notifyWaiters(seq: *std.atomic.Value(u32)) void {
        _ = seq.fetchAdd(1, .release);
        _ = linux.futex_3arg(&seq.raw, .{ .cmd = .WAKE, .private = true }, std.math.maxInt(i32));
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
        if (self.kind == .lifo) return self.items.pop().?;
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
    var ts: linux.timespec = undefined;
    _ = linux.clock_gettime(.MONOTONIC, &ts);
    return @as(i128, ts.sec) * 1_000_000_000 + ts.nsec;
}

fn parseDeadline(timeout_dyn: Dynamic) !?i128 {
    if (timeout_dyn.isNone()) return null;
    const tf = timeout_dyn.toFloat();
    if (std.math.isNan(tf) or tf < 0.0) return error.ValueError;
    if (std.math.isInf(tf) or tf > 315_360_000.0) return null;
    return nowNs() + @as(i128, @intFromFloat(tf * 1_000_000_000.0));
}

fn futexWaitUntil(seq: *const std.atomic.Value(u32), observed: u32, deadline: ?i128) bool {
    if (deadline) |dl| {
        const rem = dl - nowNs();
        if (rem <= 0) return false;
        const max_sec: i128 = std.math.maxInt(@FieldType(linux.timespec, "sec"));
        const sec_i128 = @min(@divTrunc(rem, 1_000_000_000), max_sec);
        const ts = linux.timespec{
            .sec = @intCast(sec_i128),
            .nsec = @intCast(@mod(rem, 1_000_000_000)),
        };
        _ = linux.futex_4arg(&seq.raw, .{ .cmd = .WAIT, .private = true }, observed, &ts);
    } else {
        _ = linux.futex_4arg(&seq.raw, .{ .cmd = .WAIT, .private = true }, observed, null);
    }
    return true;
}

fn getState(ag: []const Dynamic) !*QueueState {
    if (ag.len == 0) return error.TypeError;
    const self = ag[0];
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
        const st = try getState(ag);
        st.lock();
        defer st.unlock();
        return Dynamic.initInt(@intCast(st.countUnlocked()));
    }
    fn empty(_: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        const st = try getState(ag);
        st.lock();
        defer st.unlock();
        return Dynamic.initBool(st.countUnlocked() == 0);
    }
    fn full(_: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        const st = try getState(ag);
        st.lock();
        defer st.unlock();
        return Dynamic.initBool(st.maxsize > 0 and st.countUnlocked() >= st.maxsize);
    }
    fn put(_: std.mem.Allocator, ag: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
        if (ag.len < 2) return error.TypeError;
        const st = try getState(ag);
        var block = if (ag.len > 2 and !ag[2].isNone()) ag[2].toBool() else true;
        var timeout_dyn: Dynamic = if (ag.len > 3) ag[3] else Dynamic.initNone();
        if (kw) |k| if (k.value == .dict_type) {
            if (k.value.dict_type.get(Dynamic.initStr("block"))) |v| block = v.toBool();
            if (k.value.dict_type.get(Dynamic.initStr("timeout"))) |v| timeout_dyn = v;
        };
        if (st.kind == .simple) block = true;
        const deadline = if (block) try parseDeadline(timeout_dyn) else null;

        while (true) {
            const obs = st.wait_seq.load(.acquire);
            st.lock();
            if (st.maxsize == 0 or st.countUnlocked() < st.maxsize) {
                defer st.unlock();
                try st.pushUnlocked(ag[1]);
                QueueState.notifyWaiters(&st.wait_seq);
                return Dynamic.initNone();
            }
            st.unlock();
            if (!block) return error.Full;
            if (!futexWaitUntil(&st.wait_seq, obs, deadline)) return error.Full;
        }
    }
    fn put_nowait(_: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        if (ag.len < 2) return error.TypeError;
        const st = try getState(ag);
        st.lock();
        defer st.unlock();
        if (st.maxsize > 0 and st.countUnlocked() >= st.maxsize) return error.Full;
        try st.pushUnlocked(ag[1]);
        QueueState.notifyWaiters(&st.wait_seq);
        return Dynamic.initNone();
    }
    fn get(_: std.mem.Allocator, ag: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
        const st = try getState(ag);
        var block = if (ag.len > 1 and !ag[1].isNone()) ag[1].toBool() else true;
        var timeout_dyn: Dynamic = if (ag.len > 2) ag[2] else Dynamic.initNone();
        if (kw) |k| if (k.value == .dict_type) {
            if (k.value.dict_type.get(Dynamic.initStr("block"))) |v| block = v.toBool();
            if (k.value.dict_type.get(Dynamic.initStr("timeout"))) |v| timeout_dyn = v;
        };
        const deadline = if (block) try parseDeadline(timeout_dyn) else null;

        while (true) {
            const obs = st.wait_seq.load(.acquire);
            st.lock();
            if (st.countUnlocked() > 0) {
                defer st.unlock();
                const val = st.popUnlocked();
                QueueState.notifyWaiters(&st.wait_seq);
                return val;
            }
            st.unlock();
            if (!block) return error.Empty;
            if (!futexWaitUntil(&st.wait_seq, obs, deadline)) return error.Empty;
        }
    }
    fn get_nowait(_: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        const st = try getState(ag);
        st.lock();
        defer st.unlock();
        if (st.countUnlocked() == 0) return error.Empty;
        const val = st.popUnlocked();
        QueueState.notifyWaiters(&st.wait_seq);
        return val;
    }
    fn task_done(_: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        const st = try getState(ag);
        st.lock();
        defer st.unlock();
        if (st.unfinished == 0) return error.ValueError;
        st.unfinished -= 1;
        if (st.unfinished == 0) QueueState.notifyWaiters(&st.join_seq);
        return Dynamic.initNone();
    }
    fn join(_: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        const st = try getState(ag);
        while (true) {
            const obs = st.join_seq.load(.acquire);
            st.lock();
            const done = (st.unfinished == 0);
            st.unlock();
            if (done) return Dynamic.initNone();
            _ = futexWaitUntil(&st.join_seq, obs, null);
        }
    }
};

fn makeQueue(alloc: std.mem.Allocator, kind: QueueKind, args: []const Dynamic, kw: ?Dynamic) !Dynamic {
    var ms_i: i64 = if (kind != .simple and args.len > 0 and !args[0].isNone()) args[0].toInt() else 0;
    if (kind != .simple and kw != null and kw.?.value == .dict_type) {
        if (kw.?.value.dict_type.get(Dynamic.initStr("maxsize"))) |v| ms_i = v.toInt();
    }
    const maxsize: usize = if (ms_i <= 0) 0 else if (ms_i > std.math.maxInt(usize)) return error.Overflow else @intCast(ms_i);
    const st = try std.heap.c_allocator.create(QueueState);
    st.* = .{ .kind = kind, .maxsize = maxsize };

    const d = Dynamic.initDict(alloc);
    const dt = d.value.dict_type;
    dt.put(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true)) catch {};
    dt.put(Dynamic.initStr("_qs"), Dynamic.initObject(st)) catch {};
    dt.put(Dynamic.initStr("maxsize"), Dynamic.initInt(if (ms_i < 0) ms_i else if (maxsize > std.math.maxInt(i64)) std.math.maxInt(i64) else @intCast(maxsize))) catch {};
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
