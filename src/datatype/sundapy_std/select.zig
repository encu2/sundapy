const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;
const linux = std.os.linux;

pub const POLLIN: i64 = 1;
pub const POLLPRI: i64 = 2;
pub const POLLOUT: i64 = 4;
pub const POLLERR: i64 = 8;
pub const POLLHUP: i64 = 16;
pub const POLLNVAL: i64 = 32;
pub const POLLRDNORM: i64 = 64;
pub const POLLRDBAND: i64 = 128;
pub const POLLWRNORM: i64 = 256;
pub const POLLWRBAND: i64 = 512;
pub const POLLRDHUP: i64 = 0x2000;

pub const EPOLLIN: i64 = 1;
pub const EPOLLPRI: i64 = 2;
pub const EPOLLOUT: i64 = 4;
pub const EPOLLERR: i64 = 8;
pub const EPOLLHUP: i64 = 16;
pub const EPOLLRDHUP: i64 = 0x2000;
pub const EPOLLONESHOT: i64 = 1 << 30;
pub const EPOLLET: i64 = 1 << 31;
pub const EPOLL_CLOEXEC: i64 = 0x80000;

inline fn kwGet(kwargs: ?Dynamic, key: []const u8) ?Dynamic {
    if (kwargs) |kw| {
        if (kw.value == .dict_type) return kw.value.dict_type.get(Dynamic.initStr(key));
    }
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

inline fn checkFd(v: i64) !i32 {
    if (v < 0 or v > std.math.maxInt(i32)) return error.ValueError;
    return @intCast(v);
}

inline fn secsToMs(val: f64, scale: f64, neg_is_err: bool) !i32 {
    if (std.math.isNan(val)) return error.ValueError;
    if (val < 0.0) return if (neg_is_err) error.ValueError else -1;
    const ms = @ceil(val * scale);
    if (!std.math.isFinite(ms) or ms >= @as(f64, @floatFromInt(std.math.maxInt(i32)))) return std.math.maxInt(i32);
    return @intFromFloat(ms);
}

pub fn extractFd(alloc: std.mem.Allocator, obj: Dynamic) !i32 {
    if (asI64(obj)) |v| return checkFd(v) else |_| {}
    if (obj.value == .dict_type) {
        if (obj.value.dict_type.get(Dynamic.initStr("fileno"))) |fn_v| {
            if (fn_v.isFunction()) return checkFd(try asI64(try obj.builtin_getattr("fileno").builtin_call(alloc, &.{}, null)));
            if (asI64(fn_v)) |fd| return checkFd(fd) else |_| {}
        }
        if (obj.value.dict_type.get(Dynamic.initStr("fd"))) |fd_v| return checkFd(try asI64(fd_v));
    }
    const f_attr = obj.builtin_getattr("fileno");
    if (!f_attr.isNone() and f_attr.isFunction()) return checkFd(try asI64(try f_attr.builtin_call(alloc, &.{}, null)));
    const fd_attr = obj.builtin_getattr("fd");
    if (!fd_attr.isNone()) return checkFd(try asI64(fd_attr));
    return error.TypeError;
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

fn doPoll(pfds: []linux.pollfd, timeout_ms: i32) !usize {
    while (true) {
        const rc = linux.poll(pfds.ptr, pfds.len, timeout_ms);
        const s_rc = @as(isize, @bitCast(rc));
        if (s_rc >= 0) return @intCast(s_rc);
        if (-s_rc == 4) continue; // EINTR
        return error.OSError;
    }
}

fn fn_select(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    if (args.len < 3) return error.TypeError;
    const rlist = args[0];
    const wlist = args[1];
    const xlist = args[2];
    const t_dyn = if (args.len > 3) args[3] else kwGet(kwargs, "timeout") orelse Dynamic.initNone();

    const timeout_ms: i32 = if (t_dyn.isNone()) -1 else try secsToMs(try asF64(t_dyn), 1000.0, true);

    const rn = rlist.len();
    const wn = wlist.len();
    const xn = xlist.len();
    var pfds = std.ArrayList(linux.pollfd).empty;
    defer pfds.deinit(alloc);
    try pfds.ensureTotalCapacity(alloc, rn + wn + xn);
    var fd_map = std.AutoHashMap(i32, usize).init(alloc);
    defer fd_map.deinit();

    var r_idx = try alloc.alloc(usize, rn);
    defer alloc.free(r_idx);
    var w_idx = try alloc.alloc(usize, wn);
    defer alloc.free(w_idx);
    var x_idx = try alloc.alloc(usize, xn);
    defer alloc.free(x_idx);

    const addFd = struct {
        fn add(a: std.mem.Allocator, list: *std.ArrayList(linux.pollfd), map: *std.AutoHashMap(i32, usize), fd: i32, ev: i16) !usize {
            const gop = try map.getOrPut(fd);
            if (gop.found_existing) {
                list.items[gop.value_ptr.*].events |= ev;
                return gop.value_ptr.*;
            }
            const pos = list.items.len;
            try list.append(a, .{ .fd = fd, .events = ev, .revents = 0 });
            gop.value_ptr.* = pos;
            return pos;
        }
    }.add;

    for (0..rn) |i| r_idx[i] = try addFd(alloc, &pfds, &fd_map, try extractFd(alloc, rlist.getItem(i)), linux.POLL.IN);
    for (0..wn) |i| w_idx[i] = try addFd(alloc, &pfds, &fd_map, try extractFd(alloc, wlist.getItem(i)), linux.POLL.OUT);
    for (0..xn) |i| x_idx[i] = try addFd(alloc, &pfds, &fd_map, try extractFd(alloc, xlist.getItem(i)), linux.POLL.PRI);

    _ = try doPoll(pfds.items, timeout_ms);

    var out_r = std.ArrayList(Dynamic).empty;
    var out_w = std.ArrayList(Dynamic).empty;
    var out_x = std.ArrayList(Dynamic).empty;

    for (0..rn) |i| {
        const rev = pfds.items[r_idx[i]].revents;
        if ((rev & (linux.POLL.IN | linux.POLL.HUP | linux.POLL.ERR | linux.POLL.NVAL)) != 0) {
            if ((rev & linux.POLL.NVAL) != 0) return error.OSError;
            try out_r.append(alloc, rlist.getItem(i));
        }
    }
    for (0..wn) |i| {
        const rev = pfds.items[w_idx[i]].revents;
        if ((rev & (linux.POLL.OUT | linux.POLL.ERR | linux.POLL.NVAL)) != 0) {
            if ((rev & linux.POLL.NVAL) != 0) return error.OSError;
            try out_w.append(alloc, wlist.getItem(i));
        }
    }
    for (0..xn) |i| {
        const rev = pfds.items[x_idx[i]].revents;
        if ((rev & (linux.POLL.PRI | linux.POLL.NVAL)) != 0) {
            if ((rev & linux.POLL.NVAL) != 0) return error.OSError;
            try out_x.append(alloc, xlist.getItem(i));
        }
    }

    const tup = [_]Dynamic{ Dynamic.initList(out_r), Dynamic.initList(out_w), Dynamic.initList(out_x) };
    return Dynamic.initTuple(alloc, &tup);
}

const PollState = struct {
    map: std.AutoHashMap(i32, i16),
};

fn getPollState(self: Dynamic) !*PollState {
    if (self.value != .dict_type) return error.TypeError;
    const raw = self.value.dict_type.get(Dynamic.initStr("_pstate")) orelse return error.ValueError;
    if (raw.value != .py_obj_type or raw.value.py_obj_type == null) return error.ValueError;
    return @ptrCast(@alignCast(raw.value.py_obj_type.?));
}

fn p_register(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    if (args.len < 2) return error.TypeError;
    const st = try getPollState(args[0]);
    const fd = try extractFd(alloc, args[1]);
    const mask_d = if (args.len > 2) args[2] else kwGet(kwargs, "eventmask") orelse Dynamic.initInt(POLLIN | POLLPRI | POLLOUT);
    const mask: i16 = @truncate(try asI64(mask_d));
    try st.map.put(fd, mask);
    return Dynamic.initNone();
}

fn p_modify(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    if (args.len < 3 and kwGet(kwargs, "eventmask") == null) return error.TypeError;
    const st = try getPollState(args[0]);
    const fd = try extractFd(alloc, args[1]);
    if (!st.map.contains(fd)) return error.OSError;
    const mask_d = if (args.len > 2) args[2] else kwGet(kwargs, "eventmask").?;
    try st.map.put(fd, @truncate(try asI64(mask_d)));
    return Dynamic.initNone();
}

fn p_unregister(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 2) return error.TypeError;
    const st = try getPollState(args[0]);
    const fd = try extractFd(alloc, args[1]);
    if (!st.map.remove(fd)) return error.KeyError;
    return Dynamic.initNone();
}

fn p_poll(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    if (args.len < 1) return error.TypeError;
    const st = try getPollState(args[0]);
    const t_dyn = if (args.len > 1) args[1] else kwGet(kwargs, "timeout") orelse Dynamic.initNone();
    const timeout_ms: i32 = if (t_dyn.isNone()) -1 else try secsToMs(try asF64(t_dyn), 1.0, false);

    var pfds = std.ArrayList(linux.pollfd).empty;
    defer pfds.deinit(alloc);
    try pfds.ensureTotalCapacity(alloc, st.map.count());
    var it = st.map.iterator();
    while (it.next()) |e| {
        try pfds.append(alloc, .{ .fd = e.key_ptr.*, .events = e.value_ptr.*, .revents = 0 });
    }
    _ = try doPoll(pfds.items, timeout_ms);

    var out = std.ArrayList(Dynamic).empty;
    for (pfds.items) |pfd| {
        if (pfd.revents != 0) {
            const pair = [_]Dynamic{ Dynamic.initInt(pfd.fd), Dynamic.initInt(@as(u16, @bitCast(pfd.revents))) };
            try out.append(alloc, Dynamic.initTuple(alloc, &pair));
        }
    }
    return Dynamic.initList(out);
}

fn fn_poll(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const heap = std.heap.c_allocator;
    const st = try heap.create(PollState);
    st.* = .{ .map = std.AutoHashMap(i32, i16).init(heap) };
    const d = Dynamic.initDict(heap);
    putRaw(d, "__bind_methods__", Dynamic.initBool(true));
    putRaw(d, "_pstate", Dynamic.initObject(st));
    putFn(d, "register", p_register);
    putFn(d, "modify", p_modify);
    putFn(d, "unregister", p_unregister);
    putFn(d, "poll", p_poll);
    return d;
}

fn getEpFd(self: Dynamic) !i32 {
    if (self.value != .dict_type) return error.TypeError;
    const fd_d = self.value.dict_type.get(Dynamic.initStr("_epfd")) orelse return error.ValueError;
    return try checkFd(try asI64(fd_d));
}

fn ep_fileno(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 1) return error.TypeError;
    return Dynamic.initInt(try getEpFd(args[0]));
}

fn ep_close(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 1 or args[0].value != .dict_type) return error.TypeError;
    if (args[0].value.dict_type.get(Dynamic.initStr("_epfd"))) |fd_d| {
        const fd_i = asI64(fd_d) catch -1;
        if (fd_i >= 0 and fd_i <= std.math.maxInt(i32)) _ = linux.close(@intCast(fd_i));
    }
    putRaw(args[0], "_epfd", Dynamic.initInt(-1));
    putRaw(args[0], "closed", Dynamic.initBool(true));
    return Dynamic.initNone();
}

fn ep_ctl_op(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic, op: u32) anyerror!Dynamic {
    if (args.len < 2) return error.TypeError;
    const epfd = try getEpFd(args[0]);
    const fd = try extractFd(alloc, args[1]);
    if (op == 2) { // EPOLL_CTL_DEL
        const rc = linux.epoll_ctl(epfd, 2, fd, null);
        if (@as(isize, @bitCast(rc)) < 0) return error.OSError;
        return Dynamic.initNone();
    }
    const mask_d = if (args.len > 2) args[2] else kwGet(kwargs, "eventmask") orelse Dynamic.initInt(EPOLLIN | EPOLLPRI | EPOLLOUT);
    const mask_u32: u32 = @truncate(@as(u64, @bitCast(try asI64(mask_d))));
    var ev = linux.epoll_event{ .events = mask_u32, .data = .{ .fd = fd } };
    const rc = linux.epoll_ctl(epfd, op, fd, &ev);
    if (@as(isize, @bitCast(rc)) < 0) return error.OSError;
    return Dynamic.initNone();
}

fn ep_register(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    return ep_ctl_op(alloc, args, kwargs, 1); // EPOLL_CTL_ADD
}

fn ep_modify(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    return ep_ctl_op(alloc, args, kwargs, 3); // EPOLL_CTL_MOD
}

fn ep_unregister(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    return ep_ctl_op(alloc, args, kwargs, 2); // EPOLL_CTL_DEL
}

fn ep_poll(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    if (args.len < 1) return error.TypeError;
    const epfd = try getEpFd(args[0]);
    const t_dyn = if (args.len > 1) args[1] else kwGet(kwargs, "timeout") orelse Dynamic.initNone();
    const max_d = if (args.len > 2) args[2] else kwGet(kwargs, "maxevents") orelse Dynamic.initInt(-1);
    const timeout_ms: i32 = if (t_dyn.isNone()) -1 else try secsToMs(try asF64(t_dyn), 1000.0, false);
    const max_i = try asI64(max_d);
    const max_ev: usize = if (max_i <= 0) 256 else @intCast(@min(max_i, 4096));
    const evs = try alloc.alloc(linux.epoll_event, max_ev);
    defer alloc.free(evs);

    var n_ready: usize = 0;
    while (true) {
        const rc = linux.epoll_wait(epfd, evs.ptr, @intCast(max_ev), timeout_ms);
        const s_rc = @as(isize, @bitCast(rc));
        if (s_rc >= 0) {
            n_ready = @intCast(s_rc);
            break;
        }
        if (-s_rc == 4) continue;
        return error.OSError;
    }

    var out = std.ArrayList(Dynamic).empty;
    try out.ensureTotalCapacity(alloc, n_ready);
    for (evs[0..n_ready]) |ev| {
        const pair = [_]Dynamic{ Dynamic.initInt(ev.data.fd), Dynamic.initInt(ev.events) };
        try out.append(alloc, Dynamic.initTuple(alloc, &pair));
    }
    return Dynamic.initList(out);
}

fn ep_enter(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 1) return error.TypeError;
    _ = try getEpFd(args[0]);
    return args[0];
}

fn ep_exit(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    _ = try ep_close(alloc, args[0..@min(args.len, 1)], null);
    return Dynamic.initBool(false);
}

fn fn_epoll(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const rc = linux.epoll_create1(0x80000);
    const rc_i: isize = @bitCast(rc);
    if (rc_i < 0 or rc_i > std.math.maxInt(i32)) return error.OSError;
    const epfd: i32 = @intCast(rc_i);
    const heap = std.heap.c_allocator;
    const d = Dynamic.initDict(heap);
    putRaw(d, "__bind_methods__", Dynamic.initBool(true));
    putRaw(d, "_epfd", Dynamic.initInt(epfd));
    putRaw(d, "closed", Dynamic.initBool(false));
    putFn(d, "fileno", ep_fileno);
    putFn(d, "close", ep_close);
    putFn(d, "register", ep_register);
    putFn(d, "modify", ep_modify);
    putFn(d, "unregister", ep_unregister);
    putFn(d, "poll", ep_poll);
    putFn(d, "__enter__", ep_enter);
    putFn(d, "__exit__", ep_exit);
    return d;
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "select")) return Dynamic{ .value = .{ .func_type_slice = fn_select } };
    if (std.mem.eql(u8, attr, "poll")) return Dynamic{ .value = .{ .func_type_slice = fn_poll } };
    if (std.mem.eql(u8, attr, "epoll")) return Dynamic{ .value = .{ .func_type_slice = fn_epoll } };
    if (std.mem.eql(u8, attr, "POLLIN")) return Dynamic.initInt(POLLIN);
    if (std.mem.eql(u8, attr, "POLLPRI")) return Dynamic.initInt(POLLPRI);
    if (std.mem.eql(u8, attr, "POLLOUT")) return Dynamic.initInt(POLLOUT);
    if (std.mem.eql(u8, attr, "POLLERR")) return Dynamic.initInt(POLLERR);
    if (std.mem.eql(u8, attr, "POLLHUP")) return Dynamic.initInt(POLLHUP);
    if (std.mem.eql(u8, attr, "POLLNVAL")) return Dynamic.initInt(POLLNVAL);
    if (std.mem.eql(u8, attr, "POLLRDNORM")) return Dynamic.initInt(POLLRDNORM);
    if (std.mem.eql(u8, attr, "POLLRDBAND")) return Dynamic.initInt(POLLRDBAND);
    if (std.mem.eql(u8, attr, "POLLWRNORM")) return Dynamic.initInt(POLLWRNORM);
    if (std.mem.eql(u8, attr, "POLLWRBAND")) return Dynamic.initInt(POLLWRBAND);
    if (std.mem.eql(u8, attr, "POLLRDHUP")) return Dynamic.initInt(POLLRDHUP);
    if (std.mem.eql(u8, attr, "EPOLLIN")) return Dynamic.initInt(EPOLLIN);
    if (std.mem.eql(u8, attr, "EPOLLPRI")) return Dynamic.initInt(EPOLLPRI);
    if (std.mem.eql(u8, attr, "EPOLLOUT")) return Dynamic.initInt(EPOLLOUT);
    if (std.mem.eql(u8, attr, "EPOLLERR")) return Dynamic.initInt(EPOLLERR);
    if (std.mem.eql(u8, attr, "EPOLLHUP")) return Dynamic.initInt(EPOLLHUP);
    if (std.mem.eql(u8, attr, "EPOLLRDHUP")) return Dynamic.initInt(EPOLLRDHUP);
    if (std.mem.eql(u8, attr, "EPOLLONESHOT")) return Dynamic.initInt(EPOLLONESHOT);
    if (std.mem.eql(u8, attr, "EPOLLET")) return Dynamic.initInt(EPOLLET);
    if (std.mem.eql(u8, attr, "EPOLL_CLOEXEC")) return Dynamic.initInt(EPOLL_CLOEXEC);
    if (std.mem.eql(u8, attr, "error")) return Dynamic.initStr("OSError");
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
