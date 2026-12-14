const std = @import("std");
const builtin = @import("builtin");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;
const linux = std.os.linux;

const is_linux = builtin.os.tag == .linux;

pub const Backend = enum { io_uring, epoll };

pub const IoRing = struct {
    backend: Backend = .epoll,
    ring_fd: i32 = -1,
    epoll_fd: i32 = -1,
    sq_ring_ptr: ?[*]align(4096) u8 = null,
    sq_ring_len: usize = 0,
    cq_ring_ptr: ?[*]align(4096) u8 = null,
    cq_ring_len: usize = 0,
    sqes_ptr: ?[*]align(4096) linux.io_uring_sqe = null,
    sqes_len: usize = 0,
    sq_head_off: u32 = 0,
    sq_tail_off: u32 = 0,
    sq_mask_off: u32 = 0,
    sq_array_off: u32 = 0,
    cq_head_off: u32 = 0,
    cq_tail_off: u32 = 0,
    cq_mask_off: u32 = 0,
    cq_cqes_off: u32 = 0,
    single_mmap: bool = false,

    pub fn init(entries: u32) IoRing {
        if (comptime is_linux) {
            if (tryInitUring(entries)) |ring| return ring;
            const ep_rc = linux.epoll_create1(linux.EPOLL.CLOEXEC);
            const ep_i: isize = @bitCast(ep_rc);
            return .{ .backend = .epoll, .epoll_fd = if (ep_i >= 0) @intCast(ep_i) else -1 };
        }
        return .{ .backend = .epoll, .epoll_fd = -1 };
    }

    fn tryInitUring(entries: u32) ?IoRing {
        var params: linux.io_uring_params = std.mem.zeroes(linux.io_uring_params);
        const rc = linux.io_uring_setup(entries, &params);
        const fd_i: isize = @bitCast(rc);
        if (fd_i < 0) return null;
        const fd: i32 = @intCast(fd_i);

        const sq_sz = params.sq_off.array + params.sq_entries * @sizeOf(u32);
        const cq_sz = params.cq_off.cqes + params.cq_entries * @sizeOf(linux.io_uring_cqe);
        const single = (params.features & linux.IORING_FEAT_SINGLE_MMAP) != 0;
        const sq_map_sz = if (single) @max(sq_sz, cq_sz) else sq_sz;

        const sq_addr = linux.mmap(null, sq_map_sz, .{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED, .POPULATE = true }, fd, linux.IORING_OFF_SQ_RING);
        if (@as(isize, @bitCast(sq_addr)) < 0) {
            _ = linux.close(fd);
            return null;
        }
        const sq_ptr: [*]align(4096) u8 = @ptrFromInt(sq_addr);

        var cq_ptr: [*]align(4096) u8 = sq_ptr;
        var cq_map_sz: usize = 0;
        if (!single) {
            const cq_addr = linux.mmap(null, cq_sz, .{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED, .POPULATE = true }, fd, linux.IORING_OFF_CQ_RING);
            if (@as(isize, @bitCast(cq_addr)) < 0) {
                _ = linux.munmap(sq_ptr, sq_map_sz);
                _ = linux.close(fd);
                return null;
            }
            cq_ptr = @ptrFromInt(cq_addr);
            cq_map_sz = cq_sz;
        }

        const sqes_sz = params.sq_entries * @sizeOf(linux.io_uring_sqe);
        const sqes_addr = linux.mmap(null, sqes_sz, .{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED, .POPULATE = true }, fd, linux.IORING_OFF_SQES);
        if (@as(isize, @bitCast(sqes_addr)) < 0) {
            if (!single) _ = linux.munmap(cq_ptr, cq_map_sz);
            _ = linux.munmap(sq_ptr, sq_map_sz);
            _ = linux.close(fd);
            return null;
        }

        return .{
            .backend = .io_uring,
            .ring_fd = fd,
            .sq_ring_ptr = sq_ptr,
            .sq_ring_len = sq_map_sz,
            .cq_ring_ptr = cq_ptr,
            .cq_ring_len = cq_map_sz,
            .sqes_ptr = @ptrFromInt(sqes_addr),
            .sqes_len = sqes_sz,
            .sq_head_off = params.sq_off.head,
            .sq_tail_off = params.sq_off.tail,
            .sq_mask_off = params.sq_off.ring_mask,
            .sq_array_off = params.sq_off.array,
            .cq_head_off = params.cq_off.head,
            .cq_tail_off = params.cq_off.tail,
            .cq_mask_off = params.cq_off.ring_mask,
            .cq_cqes_off = params.cq_off.cqes,
            .single_mmap = single,
        };
    }

    pub fn deinit(self: *IoRing) void {
        if (comptime is_linux) {
            if (self.sqes_ptr) |p| _ = linux.munmap(@ptrCast(p), self.sqes_len);
            if (!self.single_mmap) {
                if (self.cq_ring_ptr) |p| _ = linux.munmap(p, self.cq_ring_len);
            }
            if (self.sq_ring_ptr) |p| _ = linux.munmap(p, self.sq_ring_len);
            if (self.ring_fd >= 0) _ = linux.close(self.ring_fd);
            if (self.epoll_fd >= 0) _ = linux.close(self.epoll_fd);
        }
        self.ring_fd = -1;
        self.epoll_fd = -1;
        self.sqes_ptr = null;
        self.sq_ring_ptr = null;
        self.cq_ring_ptr = null;
    }

    pub fn backendName(self: *const IoRing) []const u8 {
        return if (self.backend == .io_uring) "io_uring" else "epoll";
    }

    fn submitSingleSqe(self: *IoRing, sqe_val: linux.io_uring_sqe) ?i32 {
        const sq_base = self.sq_ring_ptr orelse return null;
        const cq_base = self.cq_ring_ptr orelse return null;
        const sqes = self.sqes_ptr orelse return null;

        const sq_tail_ptr: *std.atomic.Value(u32) = @ptrCast(@alignCast(sq_base + self.sq_tail_off));
        const sq_mask: u32 = @as(*const u32, @ptrCast(@alignCast(sq_base + self.sq_mask_off))).*;
        const sq_array: [*]u32 = @ptrCast(@alignCast(sq_base + self.sq_array_off));

        const tail = sq_tail_ptr.load(.monotonic);
        const idx = tail & sq_mask;
        sqes[idx] = sqe_val;
        sq_array[idx] = idx;
        sq_tail_ptr.store(tail +% 1, .release);

        while (true) {
            const rc = linux.io_uring_enter(self.ring_fd, 1, 1, linux.IORING_ENTER_GETEVENTS, null);
            const s_rc: isize = @bitCast(rc);
            if (s_rc < 0) {
                if (-s_rc == 4) continue;
                return null;
            }
            break;
        }

        const cq_head_ptr: *std.atomic.Value(u32) = @ptrCast(@alignCast(cq_base + self.cq_head_off));
        const cq_tail_ptr: *std.atomic.Value(u32) = @ptrCast(@alignCast(cq_base + self.cq_tail_off));
        const cq_mask: u32 = @as(*const u32, @ptrCast(@alignCast(cq_base + self.cq_mask_off))).*;
        const cqes: [*]linux.io_uring_cqe = @ptrCast(@alignCast(cq_base + self.cq_cqes_off));

        const head = cq_head_ptr.load(.monotonic);
        const ctail = cq_tail_ptr.load(.acquire);
        if (head == ctail) return null;
        const res = cqes[head & cq_mask].res;
        cq_head_ptr.store(head +% 1, .release);
        return res;
    }

    pub fn sleepNs(self: *IoRing, ns: u64) void {
        if (ns == 0) return;
        if (comptime !is_linux) return;
        if (self.backend == .io_uring) {
            var ts = linux.kernel_timespec{
                .sec = @intCast(ns / 1_000_000_000),
                .nsec = @intCast(ns % 1_000_000_000),
            };
            var sqe: linux.io_uring_sqe = std.mem.zeroes(linux.io_uring_sqe);
            sqe.opcode = .TIMEOUT;
            sqe.addr = @intFromPtr(&ts);
            sqe.len = 1;
            sqe.user_data = 1;
            if (self.submitSingleSqe(sqe) != null) return;
        }
        var req = linux.timespec{
            .sec = @intCast(ns / 1_000_000_000),
            .nsec = @intCast(ns % 1_000_000_000),
        };
        var rem = linux.timespec{ .sec = 0, .nsec = 0 };
        while (true) {
            const rc = linux.nanosleep(&req, &rem);
            const s: isize = @bitCast(rc);
            if (s >= 0) break;
            if (-s == 4) { req = rem; continue; }
            break;
        }
    }

    pub fn waitFd(self: *IoRing, fd: i32, poll_mask: u32, timeout_ms: i32) bool {
        if (comptime !is_linux) return true;
        if (self.backend == .io_uring and timeout_ms < 0) {
            var sqe: linux.io_uring_sqe = std.mem.zeroes(linux.io_uring_sqe);
            sqe.opcode = .POLL_ADD;
            sqe.fd = fd;
            sqe.rw_flags = poll_mask;
            sqe.user_data = 2;
            if (self.submitSingleSqe(sqe)) |res| return res >= 0;
        }
        var pfd = [1]linux.pollfd{.{ .fd = fd, .events = @intCast(poll_mask & 0x7fff), .revents = 0 }};
        while (true) {
            const rc = linux.poll(&pfd, 1, timeout_ms);
            const s: isize = @bitCast(rc);
            if (s < 0) {
                if (-s == 4) continue;
                return false;
            }
            return s > 0;
        }
    }
};

pub fn is_available() bool {
    var r = IoRing.init(8);
    defer r.deinit();
    return r.backend == .io_uring;
}

pub fn backend() Dynamic {
    var r = IoRing.init(8);
    defer r.deinit();
    return Dynamic.initStr(r.backendName());
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "is_available")) return .{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initBool(is_available()); } }.f } };
    if (std.mem.eql(u8, attr, "backend")) return .{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return backend(); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}

test "io_uring init with safe epoll fallback and sleep" {
    var ring = IoRing.init(16);
    defer ring.deinit();
    const name = ring.backendName();
    try std.testing.expect(std.mem.eql(u8, name, "io_uring") or std.mem.eql(u8, name, "epoll"));
    ring.sleepNs(1_000_000);
}
