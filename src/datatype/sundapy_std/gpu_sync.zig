const std = @import("std");
const builtin = @import("builtin");

/// Cleanroom, zero-busy-spin Linux futex synchronization primitives with
/// cache-line alignment (`align(std.atomic.cache_line)`) to eliminate
/// CPU burn and cross-core false sharing across GPU/GUI/Screen modules.
const is_linux = builtin.target.os.tag == .linux;

pub inline fn futexWait(val_ptr: *const std.atomic.Value(u32), expected: u32) void {
    if (comptime is_linux) {
        _ = std.os.linux.futex_4arg(
            &val_ptr.raw,
            .{ .cmd = .WAIT, .private = true },
            expected,
            null,
        );
    } else {
        std.Thread.yield() catch {};
    }
}

pub inline fn futexWakeOne(val_ptr: *const std.atomic.Value(u32)) void {
    if (comptime is_linux) {
        _ = std.os.linux.futex_3arg(
            &val_ptr.raw,
            .{ .cmd = .WAKE, .private = true },
            1,
        );
    }
}

pub inline fn futexWakeAll(val_ptr: *const std.atomic.Value(u32)) void {
    if (comptime is_linux) {
        _ = std.os.linux.futex_3arg(
            &val_ptr.raw,
            .{ .cmd = .WAKE, .private = true },
            std.math.maxInt(i32),
        );
    }
}

/// 3-state futex mutex (0 = unlocked, 1 = locked uncontended, 2 = locked with waiters).
/// Zero syscalls on uncontended fast path; kernel futex sleep under contention; zero busy-spin.
pub const FutexMutex = struct {
    state: std.atomic.Value(u32) align(std.atomic.cache_line) = std.atomic.Value(u32).init(0),

    pub inline fn tryLock(self: *FutexMutex) bool {
        return self.state.cmpxchgWeak(0, 1, .acquire, .monotonic) == null;
    }

    pub inline fn lock(self: *FutexMutex) void {
        if (self.state.cmpxchgWeak(0, 1, .acquire, .monotonic) == null) return;
        self.lockSlow();
    }

    fn lockSlow(self: *FutexMutex) void {
        while (true) {
            var c = self.state.load(.monotonic);
            if (c == 0) {
                if (self.state.cmpxchgWeak(0, 2, .acquire, .monotonic) == null) return;
                continue;
            }
            if (c == 1) {
                if (self.state.cmpxchgWeak(1, 2, .monotonic, .monotonic) != null) continue;
                c = 2;
            }
            futexWait(&self.state, 2);
        }
    }

    pub inline fn unlock(self: *FutexMutex) void {
        if (self.state.swap(0, .release) == 2) {
            futexWakeOne(&self.state);
        }
    }
};

/// Adaptive yield helper for rare non-futex polling sites (e.g. non-Linux fallback).
pub inline fn adaptiveYield(step: *usize) void {
    if (step.* < 4) {
        step.* += 1;
        if (comptime is_linux) {
            _ = std.os.linux.sched_yield();
        } else {
            std.Thread.yield() catch {};
        }
    } else {
        if (comptime is_linux) {
            const ts = std.os.linux.timespec{ .sec = 0, .nsec = 50_000 };
            _ = std.os.linux.nanosleep(&ts, null);
        } else {
            std.Thread.yield() catch {};
        }
    }
}

test "FutexMutex cache-line alignment and multithreaded mutual exclusion" {
    try std.testing.expect(@alignOf(FutexMutex) >= std.atomic.cache_line);

    const Ctx = struct {
        mtx: FutexMutex = .{},
        counter: usize = 0,
    };
    var ctx: Ctx = .{};

    const worker = struct {
        fn run(c: *Ctx) void {
            for (0..2000) |_| {
                c.mtx.lock();
                c.counter += 1;
                c.mtx.unlock();
            }
        }
    }.run;

    var threads: [4]std.Thread = undefined;
    for (&threads) |*t| {
        t.* = try std.Thread.spawn(.{}, worker, .{&ctx});
    }
    for (threads) |t| t.join();

    try std.testing.expectEqual(@as(usize, 8000), ctx.counter);
}
