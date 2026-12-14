const std = @import("std");
const dynamic = @import("../dynamic.zig");
const Dynamic = dynamic.Dynamic;
const sym = @import("symbols.zig");
const cache = @import("cache.zig");

/// Thread-local zero-GC handle arena for `with py_scope():` blocks.
/// Tracks owned `PyObject*` handles created within the active scope and
/// releases them deterministically in LIFO order under a single GIL lock on exit.
const INLINE_CAP: usize = 256;

const ThreadScopeState = struct {
    depth: usize = 0,
    total_len: usize = 0,
    inline_handles: [INLINE_CAP]*anyopaque = undefined,
    overflow: std.ArrayList(*anyopaque) = .empty,

    fn backingAlloc() std.mem.Allocator {
        return if (@import("builtin").link_libc) std.heap.c_allocator else std.heap.smp_allocator;
    }

    fn push(self: *ThreadScopeState, ptr: *anyopaque) void {
        if (self.total_len < INLINE_CAP) {
            self.inline_handles[self.total_len] = ptr;
            self.total_len += 1;
            return;
        }
        self.overflow.append(backingAlloc(), ptr) catch return;
        self.total_len += 1;
    }

    fn pop(self: *ThreadScopeState) ?*anyopaque {
        if (self.total_len == 0) return null;
        self.total_len -= 1;
        if (self.total_len < INLINE_CAP) {
            return self.inline_handles[self.total_len];
        }
        return self.overflow.pop();
    }

    fn detachLatest(self: *ThreadScopeState, ptr: *anyopaque, mark: usize) bool {
        var idx = self.total_len;
        while (idx > mark) {
            idx -= 1;
            const cur = if (idx < INLINE_CAP)
                self.inline_handles[idx]
            else
                self.overflow.items[idx - INLINE_CAP];
            if (cur == ptr) {
                const last = self.pop() orelse return true;
                if (idx < self.total_len) {
                    if (idx < INLINE_CAP) {
                        self.inline_handles[idx] = last;
                    } else {
                        self.overflow.items[idx - INLINE_CAP] = last;
                    }
                }
                return true;
            }
        }
        return false;
    }

    fn shrinkIfEmpty(self: *ThreadScopeState) void {
        if (self.depth == 0 and self.total_len == 0 and self.overflow.capacity > 0) {
            self.overflow.deinit(backingAlloc());
            self.overflow = .empty;
        }
    }
};

threadlocal var tls_state: ThreadScopeState = .{};

/// Optional test hook invoked instead of `sym.fn_Py_DecRef` when set by unit tests.
pub var test_decref_hook: ?*const fn (*anyopaque) void = null;

inline fn releaseHandleUnlocked(ptr: *anyopaque) void {
    if (test_decref_hook) |hook| {
        hook(ptr);
        return;
    }
    if (sym.lib != null) {
        sym.fn_Py_DecRef(ptr);
    }
}

pub inline fn isActive() bool {
    return tls_state.depth > 0;
}

pub fn activeDepth() usize {
    return tls_state.depth;
}

/// Track an already-owned `PyObject*` handle in the current thread's active scope.
pub inline fn trackUnlocked(ptr: *anyopaque) void {
    if (tls_state.depth == 0) return;
    if (ptr == sym.py_none or ptr == sym.py_true or ptr == sym.py_false or ptr == sym.py_ellipsis) return;
    tls_state.push(ptr);
}

pub fn pyScopeTrack(ptr: *anyopaque) void {
    trackUnlocked(ptr);
}

pub fn pyScopeEnter() usize {
    const mark = tls_state.total_len;
    tls_state.depth += 1;
    return mark;
}

pub fn pyScopeExit(mark: usize) void {
    if (tls_state.depth > 0) tls_state.depth -= 1;
    if (tls_state.total_len > mark) {
        const use_gil = (test_decref_hook == null and sym.lib != null);
        const gs = if (use_gil) cache.gilEnter() else null;
        defer if (use_gil) cache.gilExit(gs);
        while (tls_state.total_len > mark) {
            if (tls_state.pop()) |ptr| {
                releaseHandleUnlocked(ptr);
            }
        }
    }
    tls_state.shrinkIfEmpty();
}

/// Detach a `Dynamic` carrying a `PyObject*` from the innermost scope (or incref if untracked)
/// so it safely outlives `with py_scope():`.
pub fn pyScopeEscape(val: Dynamic) Dynamic {
    if (val.value == .py_obj_type) {
        if (val.value.py_obj_type) |ptr| {
            if (!tls_state.detachLatest(ptr, 0)) {
                if (test_decref_hook == null and sym.lib != null) {
                    const gs = cache.gilEnter();
                    defer cache.gilExit(gs);
                    sym.fn_Py_IncRef(ptr);
                }
            }
        }
    }
    return val;
}

pub const PyScope = struct {
    mark: usize = 0,
    entered: bool = false,

    pub fn init() PyScope {
        return .{};
    }

    pub fn enter(self: *PyScope) void {
        if (self.entered) return;
        self.mark = pyScopeEnter();
        self.entered = true;
    }

    pub fn exit(self: *PyScope) void {
        if (!self.entered) return;
        self.entered = false;
        pyScopeExit(self.mark);
    }

    pub fn track(self: *const PyScope, ptr: *anyopaque) void {
        if (!self.entered) return;
        trackUnlocked(ptr);
    }

    pub fn retain(self: *const PyScope, val: Dynamic) Dynamic {
        if (!self.entered) return val;
        if (val.value == .py_obj_type) {
            if (val.value.py_obj_type) |ptr| {
                if (!tls_state.detachLatest(ptr, self.mark)) {
                    if (test_decref_hook == null and sym.lib != null) {
                        const gs = cache.gilEnter();
                        defer cache.gilExit(gs);
                        sym.fn_Py_IncRef(ptr);
                    }
                }
            }
        }
        return val;
    }

    pub fn count(self: *const PyScope) usize {
        if (!self.entered or tls_state.total_len < self.mark) return 0;
        return tls_state.total_len - self.mark;
    }
};

test "PyScope nested LIFO release, retain escape, and overflow" {
    const Tracker = struct {
        var released: [512]usize = undefined;
        var released_len: usize = 0;
        fn onDecRef(ptr: *anyopaque) void {
            if (released_len < released.len) {
                released[released_len] = @intFromPtr(ptr);
                released_len += 1;
            }
        }
    };
    Tracker.released_len = 0;
    test_decref_hook = Tracker.onDecRef;
    defer test_decref_hook = null;

    var dummy: [300]u8 = @splat(0);

    var outer = PyScope.init();
    outer.enter();
    defer outer.exit();

    outer.track(&dummy[0]);
    outer.track(&dummy[1]);
    try std.testing.expectEqual(@as(usize, 2), outer.count());

    {
        var inner = PyScope.init();
        inner.enter();
        defer inner.exit();

        for (2..270) |i| {
            pyScopeTrack(&dummy[i]);
        }
        try std.testing.expectEqual(@as(usize, 268), inner.count());

        // Retain dummy[269] so inner exit does NOT release it
        const escaped = inner.retain(Dynamic{ .value = .{ .py_obj_type = &dummy[269] } });
        try std.testing.expect(escaped.value.py_obj_type == @as(?*anyopaque, &dummy[269]));
        try std.testing.expectEqual(@as(usize, 267), inner.count());
    }

    // Inner released 267 handles, outer still has 2
    try std.testing.expectEqual(@as(usize, 267), Tracker.released_len);
    try std.testing.expectEqual(@as(usize, 2), outer.count());

    outer.exit();
    try std.testing.expectEqual(@as(usize, 269), Tracker.released_len);
    // LIFO check for outer's last two releases
    try std.testing.expectEqual(@intFromPtr(&dummy[1]), Tracker.released[267]);
    try std.testing.expectEqual(@intFromPtr(&dummy[0]), Tracker.released[268]);
    try std.testing.expectEqual(@as(usize, 0), activeDepth());
}
