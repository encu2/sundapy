const std = @import("std");
const dynamic = @import("datatype/dynamic.zig");
const Dynamic = dynamic.Dynamic;
const arena = @import("datatype/arena.zig");
const sync = @import("datatype/dynamic/sync.zig");
const zig_obj = @import("datatype/dynamic/zig_obj.zig");
const uring = @import("io_uring.zig");
const loop_mod = @import("asyncio_loop.zig");

pub fn _is_abi() void {}

pub const TaskState = struct {
    result: Dynamic = Dynamic.initNone(),
    err: ?anyerror = null,
    done_ev: sync.Event = .{},
    thread: ?std.Thread = null,
    awaited: std.atomic.Value(bool) = .init(false),
    alloc: std.mem.Allocator,
};

fn sleepNs(total_ns: u64) void {
    if (total_ns == 0) return;
    var ring = uring.IoRing.init(8);
    defer ring.deinit();
    ring.sleepNs(total_ns);
}

pub fn createTask(comptime func: anytype, args: []const Dynamic) anyerror!Dynamic {
    dynamic.global_await_fn = awaitTask;
    const alloc = arena.default_alloc;
    const state = try alloc.create(TaskState);
    errdefer alloc.destroy(state);
    state.* = .{ .alloc = alloc };

    const args_copy = try alloc.dupe(Dynamic, args);
    errdefer alloc.free(args_copy);

    const Worker = struct {
        fn run(st: *TaskState, owned_args: []Dynamic) void {
            defer arena.deinitThreadArenas();
            defer st.alloc.free(owned_args);
            const res = func(owned_args) catch |e| {
                st.err = e;
                st.done_ev.set();
                return;
            };
            st.result = res;
            st.done_ev.set();
        }
    };

    state.thread = std.Thread.spawn(.{}, Worker.run, .{ state, args_copy }) catch blk: {
        // Fallback if thread creation fails: execute inline cleanly
        Worker.run(state, args_copy);
        break :blk null;
    };

    return .{ .value = .{ .task_type = @ptrCast(state) } };
}

pub fn awaitTask(ptr: *anyopaque) Dynamic {
    const state: *TaskState = @ptrCast(@alignCast(ptr));
    if (state.awaited.cmpxchgStrong(false, true, .acq_rel, .acquire) != null) {
        return Dynamic.initNone();
    }
    _ = state.done_ev.wait(null);
    if (state.thread) |*t| {
        t.join();
        state.thread = null;
    }
    const res = state.result;
    state.alloc.destroy(state);
    return res;
}

fn awaitTaskTimeout(ptr: *anyopaque, timeout_ns: ?u64) anyerror!Dynamic {
    const state: *TaskState = @ptrCast(@alignCast(ptr));
    if (timeout_ns) |tns| {
        if (!state.done_ev.wait(tns)) return error.TimeoutError;
    } else {
        _ = state.done_ev.wait(null);
    }
    if (state.awaited.cmpxchgStrong(false, true, .acq_rel, .acquire) != null) {
        return Dynamic.initNone();
    }
    if (state.thread) |*t| {
        t.join();
        state.thread = null;
    }
    const res = state.result;
    const err = state.err;
    state.alloc.destroy(state);
    if (err) |e| return e;
    return res;
}

pub fn run(coro: Dynamic) anyerror!Dynamic {
    if (coro.value == .task_type and coro.value.task_type != null) {
        return awaitTaskTimeout(coro.value.task_type.?, null);
    }
    return coro;
}

pub fn sleep(seconds: Dynamic) anyerror!Dynamic {
    switch (seconds.value) {
        .i64_type => |s| {
            if (s < 0) return error.ValueError;
            if (s > 0) sleepNs(@as(u64, @intCast(@min(s, 315_360_000))) * 1_000_000_000);
        },
        .float_type => |f| {
            if (std.math.isNan(f) or f < 0.0) return error.ValueError;
            if (f > 0.0) {
                const clamped = @min(f, 315_360_000.0);
                sleepNs(@intFromFloat(clamped * 1_000_000_000.0));
            }
        },
        else => {},
    }
    return Dynamic.initNone();
}

pub fn create_task(coro: Dynamic) anyerror!Dynamic {
    return coro;
}

fn fn_wait_for(_: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    var timeout_d = if (args.len > 1) args[1] else Dynamic.initNone();
    if (timeout_d.isNone()) if (kwargs) |kw| if (kw.value == .dict_type) {
        if (kw.value.dict_type.get(Dynamic.initStr("timeout"))) |tv| timeout_d = tv;
    };
    const tns: ?u64 = if (timeout_d.isNone()) null else blk: {
        const s = timeout_d.toFloat();
        if (s < 0.0) return error.ValueError;
        break :blk @intFromFloat(s * 1_000_000_000.0);
    };
    if (args[0].value == .task_type and args[0].value.task_type != null) {
        return awaitTaskTimeout(args[0].value.task_type.?, tns);
    }
    return args[0];
}

fn fn_gather(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    var results = std.ArrayList(Dynamic).empty;
    errdefer results.deinit(alloc);
    for (args) |a| {
        if (a.value == .list_type) {
            for (a.value.list_type.items.items) |item| {
                if (item.value == .task_type and item.value.task_type != null) {
                    try results.append(alloc, try awaitTaskTimeout(item.value.task_type.?, null));
                } else {
                    try results.append(alloc, item);
                }
            }
        } else if (a.value == .task_type and a.value.task_type != null) {
            try results.append(alloc, try awaitTaskTimeout(a.value.task_type.?, null));
        } else {
            try results.append(alloc, a);
        }
    }
    return Dynamic.initListWith(alloc, results);
}

fn fn_Queue(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    var ms: usize = 0;
    if (args.len > 0 and !args[0].isNone()) ms = @intCast(@max(0, args[0].toInt()));
    if (kwargs) |kw| if (kw.value == .dict_type) {
        if (kw.value.dict_type.get(Dynamic.initStr("maxsize"))) |v| ms = @intCast(@max(0, v.toInt()));
    };
    const q = try alloc.create(loop_mod.AsyncQueue);
    q.* = loop_mod.AsyncQueue.init(alloc, ms);
    return zig_obj.initZigObjPtr(loop_mod.AsyncQueue, q);
}

fn fn_Event(alloc: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const ev = try alloc.create(loop_mod.AsyncEvent);
    ev.* = .{};
    return zig_obj.initZigObjPtr(loop_mod.AsyncEvent, ev);
}

fn fn_start_server(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 3) return error.TypeError;
    return loop_mod.startServer(args[0], args[1], args[2]);
}

fn fn_open_connection(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 2) return error.TypeError;
    return loop_mod.openConnection(args[0], args[1]);
}

const linux = std.os.linux;
const sock_mod = @import("socket.zig");
const sock_ops = @import("socket_ops.zig");
const buffer_mod = @import("datatype/dynamic/buffer.zig");

threadlocal var tls_epfd: i32 = -1;
threadlocal var tls_acc_socks: [64]sock_mod.SocketObj = undefined;
threadlocal var tls_acc_peers: [64][2]Dynamic = undefined;
threadlocal var tls_acc_tups: [64][2]Dynamic = undefined;
threadlocal var tls_acc_idx: usize = 0;
threadlocal var tls_recv_ring: [64][4096]u8 = undefined;
threadlocal var tls_recv_idx: usize = 0;

fn epollWaitFd(fd: i32, events: u32) anyerror!void {
    if (tls_epfd < 0) {
        const rc = linux.epoll_create1(linux.EPOLL.CLOEXEC);
        const s: isize = @bitCast(rc);
        if (s < 0) return error.OSError;
        tls_epfd = @intCast(s);
    }
    var ev = linux.epoll_event{ .events = events | linux.EPOLL.ERR | linux.EPOLL.HUP, .data = .{ .fd = fd } };
    _ = linux.epoll_ctl(tls_epfd, linux.EPOLL.CTL_ADD, fd, &ev);
    defer _ = linux.epoll_ctl(tls_epfd, linux.EPOLL.CTL_DEL, fd, null);
    while (true) {
        var out: [4]linux.epoll_event = undefined;
        const wrc = linux.epoll_wait(tls_epfd, &out, 4, 5000);
        const ws: isize = @bitCast(wrc);
        if (ws < 0) {
            if (-ws == 4) continue;
            return error.OSError;
        }
        if (ws > 0) return;
    }
}

fn unwrapSocket(d: Dynamic) anyerror!*sock_mod.SocketObj {
    if (d.value != .zig_obj_type) return error.TypeError;
    return @ptrCast(@alignCast(d.value.zig_obj_type.ptr));
}

pub const EventLoop = struct {
    pub const __sundapy_class_name__: []const u8 = "EventLoop";

    pub fn run_until_complete(_: *EventLoop, coro: Dynamic) anyerror!Dynamic { return run(coro); }
    pub fn close(_: *EventLoop) Dynamic { return Dynamic.initNone(); }

    pub fn sock_accept(_: *EventLoop, sock_d: Dynamic) anyerror!Dynamic {
        const s = try unwrapSocket(sock_d);
        if (s.fd < 0) return error.EBADF;
        var storage: [128]u8 align(8) = @splat(0);
        var slen: linux.socklen_t = @sizeOf(@TypeOf(storage));
        while (true) {
            const rc = linux.accept4(s.fd, @ptrCast(&storage), &slen, linux.SOCK.CLOEXEC);
            const s_rc: isize = @bitCast(rc);
            if (s_rc < 0) {
                if (-s_rc == 4) continue;
                if (-s_rc == 11) {
                    try epollWaitFd(s.fd, linux.EPOLL.IN);
                    continue;
                }
                return error.OSError;
            }
            const slot = tls_acc_idx & 63;
            tls_acc_idx +%= 1;
            tls_acc_socks[slot] = .{ .fd = @intCast(s_rc), .family = s.family, .sock_type = s.sock_type, .proto = s.proto, .timeout_sec = null };
            const peer: Dynamic = if (s.family == sock_mod.AF_INET) blk: {
                const sin: *const linux.sockaddr.in = @ptrCast(@alignCast(&storage));
                const oct: [4]u8 = @bitCast(sin.addr);
                const port = std.mem.bigToNative(u16, sin.port);
                const ip_str: []const u8 = if (oct[0] == 127 and oct[1] == 0 and oct[2] == 0 and oct[3] == 1)
                    "127.0.0.1"
                else
                    try std.fmt.allocPrint(arena.alloc, "{d}.{d}.{d}.{d}", .{ oct[0], oct[1], oct[2], oct[3] });
                tls_acc_peers[slot] = .{ Dynamic.initStr(ip_str), Dynamic.initInt(port) };
                break :blk Dynamic.initTupleSlice(null, &tls_acc_peers[slot]);
            } else try sock_ops.formatSockAddr(arena.alloc, &storage, s.family);
            tls_acc_tups[slot] = .{ zig_obj.initZigObjPtr(sock_mod.SocketObj, &tls_acc_socks[slot]), peer };
            return Dynamic.initTupleSlice(null, &tls_acc_tups[slot]);
        }
    }

    pub fn sock_connect(_: *EventLoop, sock_d: Dynamic, addr: Dynamic) anyerror!Dynamic {
        const s = try unwrapSocket(sock_d);
        if (s.fd < 0) return error.EBADF;
        if (s.family == sock_mod.AF_UNIX) {
            const u = try sock_ops.makeUnixAddr(addr);
            const rc = linux.connect(s.fd, @ptrCast(&u.sa), u.len);
            const s_rc: isize = @bitCast(rc);
            if (s_rc >= 0) return Dynamic.initNone();
            if (-s_rc != 115 and -s_rc != 11) return error.ConnectionError;
        } else {
            const hp = try sock_ops.extractHostPort(addr);
            const sin = try sock_ops.resolveIpv4(hp.host, hp.port);
            const rc = linux.connect(s.fd, @ptrCast(&sin), @sizeOf(linux.sockaddr.in));
            const s_rc: isize = @bitCast(rc);
            if (s_rc >= 0) return Dynamic.initNone();
            if (-s_rc != 115 and -s_rc != 11) return error.ConnectionError;
        }
        try epollWaitFd(s.fd, linux.EPOLL.OUT);
        var so_err: i32 = 0;
        var elen: linux.socklen_t = @sizeOf(i32);
        _ = linux.getsockopt(s.fd, linux.SOL.SOCKET, linux.SO.ERROR, @ptrCast(&so_err), &elen);
        if (so_err != 0) return error.ConnectionError;
        return Dynamic.initNone();
    }

    pub fn sock_recv(_: *EventLoop, sock_d: Dynamic, n_d: Dynamic) anyerror!Dynamic {
        const s = try unwrapSocket(sock_d);
        if (s.fd < 0) return error.EBADF;
        const req = n_d.toInt();
        if (req <= 0) return .{ .value = .{ .bytes_type = "" } };
        const sz: usize = @min(@as(usize, @intCast(req)), 16 * 1024 * 1024);
        const use_ring = sz <= 4096;
        const slot = tls_recv_idx & 63;
        if (use_ring) tls_recv_idx +%= 1;
        const buf: []u8 = if (use_ring) tls_recv_ring[slot][0..sz] else try arena.alloc.alloc(u8, sz);
        while (true) {
            const rc = linux.recvfrom(s.fd, buf.ptr, buf.len, 0, null, null);
            const s_rc: isize = @bitCast(rc);
            if (s_rc < 0) {
                if (-s_rc == 4) continue;
                if (-s_rc == 11) {
                    try epollWaitFd(s.fd, linux.EPOLL.IN);
                    continue;
                }
                return error.ConnectionResetError;
            }
            return .{ .value = .{ .bytes_type = buf[0..@intCast(s_rc)] } };
        }
    }

    pub fn sock_sendall(_: *EventLoop, sock_d: Dynamic, data_d: Dynamic) anyerror!Dynamic {
        const s = try unwrapSocket(sock_d);
        if (s.fd < 0) return error.EBADF;
        const raw = buffer_mod.extractRawBytes(data_d) orelse return error.TypeError;
        var off: usize = 0;
        while (off < raw.len) {
            const rc = linux.sendto(s.fd, raw[off..].ptr, raw.len - off, linux.MSG.NOSIGNAL, null, 0);
            const s_rc: isize = @bitCast(rc);
            if (s_rc < 0) {
                if (-s_rc == 4) continue;
                if (-s_rc == 11) {
                    try epollWaitFd(s.fd, linux.EPOLL.OUT);
                    continue;
                }
                return error.BrokenPipeError;
            }
            if (s_rc == 0) return error.BrokenPipeError;
            off += @intCast(s_rc);
        }
        return Dynamic.initNone();
    }
};

var default_event_loop = EventLoop{};
pub fn dummy_close() anyerror!Dynamic { return Dynamic.initNone(); }
pub fn dummy_run_until_complete(coro: Dynamic) anyerror!Dynamic { return run(coro); }
pub fn get_event_loop() anyerror!Dynamic { return zig_obj.initZigObjPtr(EventLoop, &default_event_loop); }
pub fn get_running_loop() anyerror!Dynamic { return zig_obj.initZigObjPtr(EventLoop, &default_event_loop); }

pub fn dummy_create_subprocess_shell(_: Dynamic) anyerror!Dynamic { return Dynamic.initNone(); }

pub fn dummy_subprocess() anyerror!Dynamic {
    var dict = try Dynamic.tryInitDict(arena.alloc);
    try dict.dictSet(Dynamic.initStr("PIPE"), Dynamic.initInt(-1));
    return dict;
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "sleep")) return dynamic.toDynamicFunc(sleep);
    if (std.mem.eql(u8, attr, "gather")) return .{ .value = .{ .func_type_slice = fn_gather } };
    if (std.mem.eql(u8, attr, "run")) return dynamic.toDynamicFunc(run);
    if (std.mem.eql(u8, attr, "create_task")) return dynamic.toDynamicFunc(create_task);
    if (std.mem.eql(u8, attr, "wait_for")) return .{ .value = .{ .func_type_slice = fn_wait_for } };
    if (std.mem.eql(u8, attr, "Queue")) return .{ .value = .{ .func_type_slice = fn_Queue } };
    if (std.mem.eql(u8, attr, "Event")) return .{ .value = .{ .func_type_slice = fn_Event } };
    if (std.mem.eql(u8, attr, "start_server")) return .{ .value = .{ .func_type_slice = fn_start_server } };
    if (std.mem.eql(u8, attr, "open_connection")) return .{ .value = .{ .func_type_slice = fn_open_connection } };
    if (std.mem.eql(u8, attr, "get_event_loop")) return dynamic.toDynamicFunc(get_event_loop);
    if (std.mem.eql(u8, attr, "get_running_loop")) return dynamic.toDynamicFunc(get_running_loop);
    if (std.mem.eql(u8, attr, "run_until_complete")) return dynamic.toDynamicFunc(dummy_run_until_complete);
    if (std.mem.eql(u8, attr, "close")) return dynamic.toDynamicFunc(dummy_close);
    if (std.mem.eql(u8, attr, "create_subprocess_shell")) return dynamic.toDynamicFunc(dummy_create_subprocess_shell);
    if (std.mem.eql(u8, attr, "subprocess")) return dummy_subprocess() catch Dynamic.initNone();
    if (std.mem.eql(u8, attr, "TimeoutError")) return Dynamic.initStr("TimeoutError");
    return Dynamic.initNone();
}

pub fn __sundapy_module_init() !void {
    dynamic.global_await_fn = awaitTask;
}
