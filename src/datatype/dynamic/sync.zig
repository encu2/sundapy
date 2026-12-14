const std = @import("std");
const builtin = @import("builtin");

const is_linux = builtin.os.tag == .linux;
const linux = std.os.linux;

fn futexWait(addr: *const std.atomic.Value(u32), expected: u32, timeout: ?*const linux.timespec) void {
    if (comptime is_linux) {
        const op = linux.FUTEX_OP{ .cmd = .WAIT, .private = true };
        _ = linux.futex_4arg(&addr.raw, op, expected, timeout);
    } else {
        std.Thread.yield() catch {};
    }
}

fn futexWake(addr: *const std.atomic.Value(u32), count: u32) void {
    if (comptime is_linux) {
        const op = linux.FUTEX_OP{ .cmd = .WAKE, .private = true };
        _ = linux.futex_3arg(&addr.raw, op, count);
    }
}

pub fn monotonicNs() u64 {
    if (comptime is_linux) {
        var ts: linux.timespec = .{ .sec = 0, .nsec = 0 };
        _ = linux.clock_gettime(.MONOTONIC, &ts);
        const s: u64 = if (ts.sec > 0) @intCast(ts.sec) else 0;
        const n: u64 = if (ts.nsec > 0) @intCast(ts.nsec) else 0;
        return s *| 1_000_000_000 +| n;
    } else if (comptime builtin.os.tag == .windows) {
        const w = std.os.windows;
        var qpc: w.LARGE_INTEGER = 0;
        var qpf: w.LARGE_INTEGER = 0;
        _ = w.ntdll.RtlQueryPerformanceCounter(&qpc);
        _ = w.ntdll.RtlQueryPerformanceFrequency(&qpf);
        if (qpc <= 0 or qpf <= 0) return 0;
        return @intCast(@as(u128, @intCast(qpc)) * 1_000_000_000 / @as(u128, @intCast(qpf)));
    } else if (comptime builtin.link_libc) {
        var ts: std.c.timespec = .{ .sec = 0, .nsec = 0 };
        _ = std.c.clock_gettime(std.c.CLOCK.MONOTONIC, &ts);
        const s: u64 = if (ts.sec > 0) @intCast(ts.sec) else 0;
        const n: u64 = if (ts.nsec > 0) @intCast(ts.nsec) else 0;
        return s *| 1_000_000_000 +| n;
    }
    return 0;
}

pub fn currentTid() i64 {
    if (comptime is_linux) return @as(i64, linux.gettid());
    const id: u64 = @intCast(std.Thread.getCurrentId());
    return if (id == 0) 1 else @as(i64, @bitCast(id));
}

fn nsToTimespec(ns: u64) linux.timespec {
    const max_sec: u64 = @intCast(std.math.maxInt(@FieldType(linux.timespec, "sec")));
    const sec_u = @min(ns / 1_000_000_000, max_sec);
    const nsec_u = if (ns / 1_000_000_000 > max_sec) 999_999_999 else ns % 1_000_000_000;
    return .{
        .sec = @intCast(sec_u),
        .nsec = @intCast(nsec_u),
    };
}

pub const Mutex = struct {
    state: std.atomic.Value(u32) align(std.atomic.cache_line) = .init(0),

    pub inline fn tryLock(self: *Mutex) bool {
        return self.state.cmpxchgWeak(0, 1, .acquire, .monotonic) == null;
    }

    pub inline fn lock(self: *Mutex) void {
        if (self.state.cmpxchgWeak(0, 1, .acquire, .monotonic) == null) return;
        self.lockSlow();
    }

    noinline fn lockSlow(self: *Mutex) void {
        if (self.state.load(.monotonic) == 2 or self.state.swap(2, .acquire) != 0) {
            while (true) {
                futexWait(&self.state, 2, null);
                if (self.state.swap(2, .acquire) == 0) return;
            }
        }
    }

    pub fn lockTimeoutNs(self: *Mutex, timeout_ns: u64) bool {
        if (self.tryLock()) return true;
        if (timeout_ns == 0) return false;
        const deadline = monotonicNs() +| timeout_ns;
        while (true) {
            if (self.state.swap(2, .acquire) == 0) return true;
            const now = monotonicNs();
            if (now >= deadline) return false;
            var ts = nsToTimespec(deadline - now);
            futexWait(&self.state, 2, &ts);
        }
    }

    pub inline fn unlock(self: *Mutex) void {
        if (self.state.swap(0, .release) == 2) {
            futexWake(&self.state, 1);
        }
    }

    pub inline fn isLocked(self: *const Mutex) bool {
        return self.state.load(.acquire) != 0;
    }
};

pub const RLock = struct {
    mu: Mutex = .{},
    owner: std.atomic.Value(i64) align(std.atomic.cache_line) = .init(0),
    depth: u32 = 0,

    pub fn tryLock(self: *RLock) bool {
        const tid = currentTid();
        if (self.owner.load(.acquire) == tid) {
            self.depth += 1;
            return true;
        }
        if (self.mu.tryLock()) {
            self.owner.store(tid, .release);
            self.depth = 1;
            return true;
        }
        return false;
    }

    pub fn lock(self: *RLock) void {
        const tid = currentTid();
        if (self.owner.load(.acquire) == tid) {
            self.depth += 1;
            return;
        }
        self.mu.lock();
        self.owner.store(tid, .release);
        self.depth = 1;
    }

    pub fn lockTimeoutNs(self: *RLock, timeout_ns: u64) bool {
        const tid = currentTid();
        if (self.owner.load(.acquire) == tid) {
            self.depth += 1;
            return true;
        }
        if (!self.mu.lockTimeoutNs(timeout_ns)) return false;
        self.owner.store(tid, .release);
        self.depth = 1;
        return true;
    }

    pub fn unlock(self: *RLock) bool {
        const tid = currentTid();
        if (self.owner.load(.acquire) != tid or self.depth == 0) return false;
        self.depth -= 1;
        if (self.depth == 0) {
            self.owner.store(0, .release);
            self.mu.unlock();
        }
        return true;
    }

    pub fn isLocked(self: *const RLock) bool {
        return self.owner.load(.acquire) != 0;
    }
};

pub const Event = struct {
    flag: std.atomic.Value(u32) align(std.atomic.cache_line) = .init(0),

    pub inline fn isSet(self: *const Event) bool {
        return self.flag.load(.acquire) != 0;
    }

    pub fn set(self: *Event) void {
        if (self.flag.swap(1, .release) == 0) {
            futexWake(&self.flag, std.math.maxInt(i32));
        }
    }

    pub fn clear(self: *Event) void {
        self.flag.store(0, .release);
    }

    pub fn wait(self: *Event, timeout_ns: ?u64) bool {
        if (self.flag.load(.acquire) != 0) return true;
        if (timeout_ns) |tns| {
            if (tns == 0) return self.flag.load(.acquire) != 0;
            const deadline = monotonicNs() +| tns;
            while (self.flag.load(.acquire) == 0) {
                const now = monotonicNs();
                if (now >= deadline) return false;
                var ts = nsToTimespec(deadline - now);
                futexWait(&self.flag, 0, &ts);
            }
            return true;
        } else {
            while (self.flag.load(.acquire) == 0) {
                futexWait(&self.flag, 0, null);
            }
            return true;
        }
    }
};

pub const Cond = struct {
    seq: std.atomic.Value(u32) align(std.atomic.cache_line) = .init(0),

    pub fn notifyOne(self: *Cond) void {
        _ = self.seq.fetchAdd(1, .release);
        futexWake(&self.seq, 1);
    }

    pub fn notifyN(self: *Cond, count: u32) void {
        if (count == 0) return;
        _ = self.seq.fetchAdd(1, .release);
        futexWake(&self.seq, @min(count, @as(u32, std.math.maxInt(i32))));
    }

    pub fn notifyAll(self: *Cond) void {
        _ = self.seq.fetchAdd(1, .release);
        futexWake(&self.seq, std.math.maxInt(i32));
    }

    pub fn wait(self: *Cond, mu: *Mutex) void {
        const s = self.seq.load(.acquire);
        mu.unlock();
        futexWait(&self.seq, s, null);
        mu.lock();
    }

    pub fn waitTimeoutNs(self: *Cond, mu: *Mutex, timeout_ns: ?u64) bool {
        const tns = timeout_ns orelse {
            self.wait(mu);
            return true;
        };
        const s = self.seq.load(.acquire);
        if (tns == 0) return false;
        const deadline = monotonicNs() +| tns;
        mu.unlock();
        defer mu.lock();
        while (self.seq.load(.acquire) == s) {
            const now = monotonicNs();
            if (now >= deadline) return false;
            var ts = nsToTimespec(deadline - now);
            futexWait(&self.seq, s, &ts);
        }
        return true;
    }
};

test "futex mutex contention and zero-spin event timeout" {
    var mu: Mutex = .{};
    var counter: usize = 0;
    const Worker = struct {
        fn run(m: *Mutex, c: *usize) void {
            var i: usize = 0;
            while (i < 2000) : (i += 1) {
                m.lock();
                c.* += 1;
                m.unlock();
            }
        }
    };
    var threads: [4]std.Thread = undefined;
    for (&threads) |*t| t.* = try std.Thread.spawn(.{}, Worker.run, .{ &mu, &counter });
    for (&threads) |*t| t.join();
    try std.testing.expectEqual(@as(usize, 8000), counter);

    var ev: Event = .{};
    try std.testing.expect(!ev.wait(10_000_000));
    ev.set();
    try std.testing.expect(ev.wait(10_000_000));

    // Verify Event.set() and Cond.notifyAll() wake ALL waiters (not just 1)
    var ev_all: Event = .{};
    var woken_ev: std.atomic.Value(u32) = .init(0);
    const EvW = struct {
        fn run(e: *Event, w: *std.atomic.Value(u32)) void {
            if (e.wait(2_000_000_000)) _ = w.fetchAdd(1, .acq_rel);
        }
    };
    var et: [4]std.Thread = undefined;
    for (&et) |*t| t.* = try std.Thread.spawn(.{}, EvW.run, .{ &ev_all, &woken_ev });
    ev_all.set();
    for (&et) |*t| t.join();
    try std.testing.expectEqual(@as(u32, 4), woken_ev.load(.acquire));

    var c_mu: Mutex = .{};
    var cond: Cond = .{};
    var ready: u32 = 0;
    var go: bool = false;
    const CondW = struct {
        fn run(m: *Mutex, c: *Cond, r: *u32, g: *bool) void {
            m.lock();
            r.* += 1;
            while (!g.*) c.wait(m);
            m.unlock();
        }
    };
    var ct: [4]std.Thread = undefined;
    for (&ct) |*t| t.* = try std.Thread.spawn(.{}, CondW.run, .{ &c_mu, &cond, &ready, &go });
    while (true) {
        c_mu.lock();
        const done = ready == 4;
        if (done) {
            go = true;
            cond.notifyAll();
        }
        c_mu.unlock();
        if (done) break;
        std.Thread.yield() catch {};
    }
    for (&ct) |*t| t.join();
}
