const std = @import("std");
const builtin = @import("builtin");

pub const default_alloc: std.mem.Allocator = if (builtin.link_libc) std.heap.c_allocator else std.heap.smp_allocator;
pub threadlocal var alloc: std.mem.Allocator = default_alloc;

pub const MAX_POOLED_ARENAS: usize = 16;

const ArenaSlot = struct {
    arena: std.heap.ArenaAllocator = undefined,
    initialized: bool = false,
    from_default: bool = false,
};

threadlocal var tls_slots: [MAX_POOLED_ARENAS]ArenaSlot = @splat(.{});
threadlocal var tls_depth: usize = 0;
threadlocal var tls_fixed_depth: usize = 0;

pub fn deinitThreadArenas() void {
    for (&tls_slots) |*slot| {
        if (slot.initialized) {
            slot.arena.deinit();
            slot.initialized = false;
            slot.from_default = false;
        }
    }
    tls_depth = 0;
}

pub const ArenaScope = struct {
    prev_alloc: std.mem.Allocator = undefined,
    slot_idx: ?usize = null,
    heap_arena: ?std.heap.ArenaAllocator = null,
    entered: bool = false,

    pub fn init() ArenaScope {
        return .{};
    }

    pub fn enter(self: *ArenaScope) void {
        if (self.entered) return;
        self.prev_alloc = alloc;
        const can_pool = tls_fixed_depth == 0 and tls_depth < MAX_POOLED_ARENAS and
            (self.prev_alloc.vtable == default_alloc.vtable or (tls_depth > 0 and tls_slots[tls_depth - 1].from_default));
        if (can_pool) {
            const idx = tls_depth;
            var slot = &tls_slots[idx];
            if (!slot.initialized) {
                slot.arena = std.heap.ArenaAllocator.init(default_alloc);
                slot.initialized = true;
                slot.from_default = true;
            }
            tls_depth = idx + 1;
            self.slot_idx = idx;
            alloc = slot.arena.allocator();
        } else {
            self.heap_arena = std.heap.ArenaAllocator.init(self.prev_alloc);
            self.slot_idx = null;
            alloc = self.heap_arena.?.allocator();
        }
        self.entered = true;
    }

    pub fn reset(self: *ArenaScope) void {
        if (!self.entered) return;
        if (self.slot_idx) |idx| {
            _ = tls_slots[idx].arena.reset(.retain_capacity);
        } else if (self.heap_arena) |*ha| {
            _ = ha.reset(.retain_capacity);
        }
    }

    pub fn query_capacity(self: *const ArenaScope) usize {
        if (!self.entered) return 0;
        if (self.slot_idx) |idx| return tls_slots[idx].arena.queryCapacity();
        if (self.heap_arena) |*ha| return ha.queryCapacity();
        return 0;
    }

    pub fn exit(self: *ArenaScope) void {
        if (!self.entered) return;
        alloc = self.prev_alloc;
        self.entered = false;
        if (self.slot_idx) |idx| {
            tls_depth = idx;
            var slot = &tls_slots[idx];
            if (slot.from_default and tls_fixed_depth == 0) {
                _ = slot.arena.reset(.retain_capacity);
            } else {
                slot.arena.deinit();
                slot.initialized = false;
                slot.from_default = false;
            }
            self.slot_idx = null;
        } else if (self.heap_arena) |*ha| {
            ha.deinit();
            self.heap_arena = null;
        }
    }
};

pub const FixedArenaScope = struct {
    prev_alloc: std.mem.Allocator = undefined,
    fba: std.heap.FixedBufferAllocator = undefined,
    page_buf: ?[]u8 = null,
    entered: bool = false,

    pub fn initWithBuffer(buf: []u8) FixedArenaScope {
        return .{
            .fba = std.heap.FixedBufferAllocator.init(buf),
        };
    }

    pub fn initSized(n: usize, stack_buf: []u8) !FixedArenaScope {
        if (n <= stack_buf.len) {
            return .{
                .fba = std.heap.FixedBufferAllocator.init(stack_buf[0..n]),
            };
        }
        const page = try default_alloc.alloc(u8, n);
        return .{
            .fba = std.heap.FixedBufferAllocator.init(page),
            .page_buf = page,
        };
    }

    pub fn enter(self: *FixedArenaScope) void {
        if (self.entered) return;
        self.prev_alloc = alloc;
        self.fba.reset();
        tls_fixed_depth += 1;
        alloc = self.fba.allocator();
        self.entered = true;
    }

    pub fn reset(self: *FixedArenaScope) void {
        if (!self.entered) return;
        self.fba.reset();
    }

    pub fn query_capacity(self: *const FixedArenaScope) usize {
        return self.fba.buffer.len;
    }

    pub fn remaining(self: *const FixedArenaScope) usize {
        if (self.fba.end_index >= self.fba.buffer.len) return 0;
        return self.fba.buffer.len - self.fba.end_index;
    }

    pub fn exit(self: *FixedArenaScope) void {
        if (!self.entered) return;
        alloc = self.prev_alloc;
        if (tls_fixed_depth > 0) tls_fixed_depth -= 1;
        self.entered = false;
        if (self.page_buf) |pb| {
            default_alloc.free(pb);
            self.page_buf = null;
        }
    }
};

pub const ArenaHandle = struct {
    is_fixed: bool = false,
    scope_ptr: *anyopaque,

    pub fn forArena(s: *ArenaScope) ArenaHandle {
        return .{ .is_fixed = false, .scope_ptr = @ptrCast(s) };
    }

    pub fn forFixed(f: *FixedArenaScope) ArenaHandle {
        return .{ .is_fixed = true, .scope_ptr = @ptrCast(f) };
    }

    pub fn reset(self: *ArenaHandle) void {
        if (self.is_fixed) {
            const f: *FixedArenaScope = @ptrCast(@alignCast(self.scope_ptr));
            f.reset();
        } else {
            const s: *ArenaScope = @ptrCast(@alignCast(self.scope_ptr));
            s.reset();
        }
    }

    pub fn query_capacity(self: *const ArenaHandle) i64 {
        if (self.is_fixed) {
            const f: *const FixedArenaScope = @ptrCast(@alignCast(self.scope_ptr));
            return @intCast(f.query_capacity());
        }
        const s: *const ArenaScope = @ptrCast(@alignCast(self.scope_ptr));
        return @intCast(s.query_capacity());
    }

    pub fn remaining(self: *const ArenaHandle) i64 {
        if (self.is_fixed) {
            const f: *const FixedArenaScope = @ptrCast(@alignCast(self.scope_ptr));
            return @intCast(f.remaining());
        }
        const s: *const ArenaScope = @ptrCast(@alignCast(self.scope_ptr));
        return @intCast(s.query_capacity());
    }
};

test "arena scope retain_capacity soak and restore" {
    defer deinitThreadArenas();
    const initial_vt = alloc.vtable;
    var i: usize = 0;
    while (i < 1000) : (i += 1) {
        var scope = ArenaScope.init();
        scope.enter();
        defer scope.exit();
        const buf = try alloc.alloc(u8, 256);
        @memset(buf, 0xaa);
        try std.testing.expect(scope.query_capacity() >= 256);
    }
    try std.testing.expectEqual(initial_vt, alloc.vtable);
    try std.testing.expectEqual(@as(usize, 0), tls_depth);
}

test "fixed_arena zero malloc and OOM propagation" {
    defer deinitThreadArenas();
    const initial_vt = alloc.vtable;
    var backing: [128]u8 = undefined;
    var scope = FixedArenaScope.initWithBuffer(&backing);
    scope.enter();
    defer scope.exit();

    var handle = ArenaHandle.forFixed(&scope);
    try std.testing.expectEqual(@as(i64, 128), handle.query_capacity());
    const ok_slice = try alloc.alloc(u8, 64);
    try std.testing.expectEqual(@as(usize, 64), ok_slice.len);
    try std.testing.expect(handle.remaining() <= 64);

    try std.testing.expectError(error.OutOfMemory, alloc.alloc(u8, 128));
    handle.reset();
    try std.testing.expectEqual(@as(i64, 128), handle.remaining());

    scope.exit();
    try std.testing.expectEqual(initial_vt, alloc.vtable);
    try std.testing.expectEqual(@as(usize, 0), tls_fixed_depth);
}

test "fixed_arena initSized default_alloc fallback and nested arena budget" {
    defer deinitThreadArenas();
    var small_buf: [64]u8 = undefined;
    var fixed = try FixedArenaScope.initSized(4096, &small_buf);
    fixed.enter();
    defer fixed.exit();

    {
        var inner = ArenaScope.init();
        inner.enter();
        defer inner.exit();
        _ = try alloc.alloc(u8, 1024);
        try std.testing.expectError(error.OutOfMemory, alloc.alloc(u8, 8192));
    }

    try std.testing.expectEqual(@as(usize, 1), tls_fixed_depth);
}

test "nested dynamic arena scopes and deep recursion fallback" {
    defer deinitThreadArenas();
    const initial_vt = alloc.vtable;
    var scopes: [MAX_POOLED_ARENAS + 4]ArenaScope = undefined;
    for (&scopes) |*s| {
        s.* = ArenaScope.init();
        s.enter();
        _ = try alloc.alloc(u8, 32);
    }
    var idx: usize = scopes.len;
    while (idx > 0) {
        idx -= 1;
        scopes[idx].exit();
    }
    try std.testing.expectEqual(@as(usize, 0), tls_depth);
    try std.testing.expectEqual(initial_vt, alloc.vtable);
}

test "threadlocal alloc isolation across spawned OS threads" {
    defer deinitThreadArenas();
    var parent_buf: [64]u8 = undefined;
    var parent_fixed = FixedArenaScope.initWithBuffer(&parent_buf);
    parent_fixed.enter();
    defer parent_fixed.exit();

    const Worker = struct {
        fn run() !void {
            defer deinitThreadArenas();
            try std.testing.expectEqual(default_alloc.vtable, alloc.vtable);
            var child_buf: [256]u8 = undefined;
            var child_fixed = FixedArenaScope.initWithBuffer(&child_buf);
            child_fixed.enter();
            defer child_fixed.exit();
            const p = try alloc.alloc(u8, 128);
            try std.testing.expectEqual(@as(usize, 128), p.len);
        }
    };
    const t = try std.Thread.spawn(.{}, Worker.run, .{});
    t.join();
    try std.testing.expectEqual(@as(usize, 1), tls_fixed_depth);
    try std.testing.expectEqual(@as(usize, 64), parent_fixed.remaining());
}

test "fixed_arena makes zero backing allocations inside scope" {
    defer deinitThreadArenas();
    var fail = std.testing.FailingAllocator.init(std.testing.allocator, .{ .fail_index = 0 });
    const prev = alloc;
    alloc = fail.allocator();
    defer alloc = prev;

    var buf: [256]u8 = undefined;
    var scope = FixedArenaScope.initWithBuffer(&buf);
    scope.enter();
    defer scope.exit();

    const a = try alloc.alloc(u8, 64);
    @memset(a, 0x11);
    const b = try alloc.alloc(u64, 8);
    b[0] = 42;
    try std.testing.expectError(error.OutOfMemory, alloc.alloc(u8, 512));
    try std.testing.expectEqual(@as(usize, 0), fail.allocated_bytes);
}
