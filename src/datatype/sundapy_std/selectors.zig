const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;
const arena = @import("datatype/arena.zig");
const linux = std.os.linux;

pub const EVENT_READ: i64 = 1;
pub const EVENT_WRITE: i64 = 2;

inline fn kwGet(kwargs: ?Dynamic, key: []const u8) ?Dynamic {
    if (kwargs) |kw| if (kw.value == .dict_type) return kw.value.dict_type.get(Dynamic.initStr(key));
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

inline fn asF64(d: Dynamic) !f64 {
    return switch (d.value) {
        .float_type => |v| v,
        else => @floatFromInt(try asI64(d)),
    };
}

inline fn checkFd(v: i64) !i32 {
    if (v < 0 or v > std.math.maxInt(i32)) return error.ValueError;
    return @intCast(v);
}

fn extractFd(alloc: std.mem.Allocator, obj: Dynamic) !i32 {
    if (asI64(obj)) |v| return checkFd(v) else |_| {}
    if (obj.value == .zig_obj_type) {
        const zo = obj.value.zig_obj_type;
        if (zo.vtable.get_attr(zo.ptr, obj, "fileno")) |fn_v| {
            const res = try fn_v.builtin_call(alloc, &.{}, null);
            return checkFd(try asI64(res));
        }
    }
    if (obj.value == .dict_type) {
        if (obj.value.dict_type.get(Dynamic.initStr("fileno"))) |fn_v| {
            if (fn_v.isFunction()) {
                const res = try obj.builtin_getattr("fileno").builtin_call(alloc, &.{}, null);
                return checkFd(try asI64(res));
            } else if (asI64(fn_v)) |fd| return checkFd(fd) else |_| {}
        }
        if (obj.value.dict_type.get(Dynamic.initStr("fd"))) |fd_v| return checkFd(try asI64(fd_v));
    }
    const f_attr = obj.builtin_getattr("fileno");
    if (!f_attr.isNone() and f_attr.isFunction()) {
        const res = try f_attr.builtin_call(alloc, &.{}, null);
        return checkFd(try asI64(res));
    }
    const fd_attr = obj.builtin_getattr("fd");
    if (!fd_attr.isNone()) return checkFd(try asI64(fd_attr));
    return error.TypeError;
}

fn sk_len(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initInt(4); }

fn sk_getitem(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 2 or args[0].value != .dict_type) return error.TypeError;
    const d = args[0].value.dict_type;
    if (args[1].value == .str_type) return d.get(args[1]) orelse error.KeyError;
    var idx = try asI64(args[1]);
    if (idx < 0) idx += 4;
    return switch (idx) {
        0 => d.get(Dynamic.initStr("fileobj")) orelse Dynamic.initNone(),
        1 => d.get(Dynamic.initStr("fd")) orelse Dynamic.initNone(),
        2 => d.get(Dynamic.initStr("events")) orelse Dynamic.initNone(),
        3 => d.get(Dynamic.initStr("data")) orelse Dynamic.initNone(),
        else => error.IndexError,
    };
}

fn makeSelectorKey(alloc: std.mem.Allocator, fileobj: Dynamic, fd: i32, events: i64, data: Dynamic) !Dynamic {
    const d = try Dynamic.tryInitDict(alloc);
    try d.dictSet(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    try d.dictSet(Dynamic.initStr("fileobj"), fileobj);
    try d.dictSet(Dynamic.initStr("fd"), Dynamic.initInt(fd));
    try d.dictSet(Dynamic.initStr("events"), Dynamic.initInt(events));
    try d.dictSet(Dynamic.initStr("data"), data);
    try d.dictSet(Dynamic.initStr("__len__"), .{ .value = .{ .func_type_slice = sk_len } });
    try d.dictSet(Dynamic.initStr("__getitem__"), .{ .value = .{ .func_type_slice = sk_getitem } });
    return d;
}

fn fn_SelectorKey(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    const fileobj = if (args.len > 0) args[0] else kwGet(kwargs, "fileobj") orelse return error.TypeError;
    const fd_d = if (args.len > 1) args[1] else kwGet(kwargs, "fd") orelse return error.TypeError;
    const ev_d = if (args.len > 2) args[2] else kwGet(kwargs, "events") orelse return error.TypeError;
    const data_d = if (args.len > 3) args[3] else kwGet(kwargs, "data") orelse Dynamic.initNone();
    return makeSelectorKey(alloc, fileobj, try checkFd(try asI64(fd_d)), try asI64(ev_d), data_d);
}

const KeyEntry = struct {
    fd: i32,
    events: i64,
    key: Dynamic,
    in_epoll: bool = false,
};

const SelectorState = struct {
    map: std.AutoHashMap(i32, KeyEntry),
    epoll_fd: i32,
    closed: bool,
};

fn getStateRaw(self: Dynamic) ?*SelectorState {
    if (self.value != .dict_type) return null;
    const raw = self.value.dict_type.get(Dynamic.initStr("_sstate")) orelse return null;
    if (raw.value != .py_obj_type or raw.value.py_obj_type == null) return null;
    return @ptrCast(@alignCast(raw.value.py_obj_type.?));
}

fn getState(self: Dynamic) !*SelectorState {
    if (self.value != .dict_type) return error.TypeError;
    const st = getStateRaw(self) orelse return error.ValueError;
    if (st.closed) return error.RuntimeError;
    return st;
}

fn validateEvents(ev: i64) !void {
    if (ev == 0 or (ev & ~(EVENT_READ | EVENT_WRITE)) != 0) return error.ValueError;
}

fn epollMask(ev: i64) u32 {
    var m: u32 = 0;
    if ((ev & EVENT_READ) != 0) m |= linux.EPOLL.IN;
    if ((ev & EVENT_WRITE) != 0) m |= linux.EPOLL.OUT;
    return m;
}

fn s_register(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    if (args.len < 1) return error.TypeError;
    const st = try getState(args[0]);
    const fileobj = if (args.len > 1) args[1] else kwGet(kwargs, "fileobj") orelse return error.TypeError;
    const ev_d = if (args.len > 2) args[2] else kwGet(kwargs, "events") orelse return error.TypeError;
    const data = if (args.len > 3) args[3] else kwGet(kwargs, "data") orelse Dynamic.initNone();
    const events = try asI64(ev_d);
    try validateEvents(events);
    const fd = try extractFd(alloc, fileobj);
    if (st.map.contains(fd)) return error.KeyError;
    var in_ep = false;
    if (st.epoll_fd >= 0) {
        var ev = linux.epoll_event{ .events = epollMask(events), .data = .{ .fd = fd } };
        const rc = linux.epoll_ctl(st.epoll_fd, linux.EPOLL.CTL_ADD, fd, &ev);
        if (@as(isize, @bitCast(rc)) >= 0) in_ep = true;
    }
    const key = try makeSelectorKey(arena.default_alloc, fileobj, fd, events, data);
    try st.map.put(fd, .{ .fd = fd, .events = events, .key = key, .in_epoll = in_ep });
    return key;
}

fn s_unregister(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    if (args.len < 1) return error.TypeError;
    const st = try getState(args[0]);
    const fileobj = if (args.len > 1) args[1] else kwGet(kwargs, "fileobj") orelse return error.TypeError;
    const fd = try extractFd(alloc, fileobj);
    const kv = st.map.fetchRemove(fd) orelse return error.KeyError;
    if (st.epoll_fd >= 0 and kv.value.in_epoll) {
        _ = linux.epoll_ctl(st.epoll_fd, linux.EPOLL.CTL_DEL, fd, null);
    }
    return kv.value.key;
}

fn s_modify(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    if (args.len < 1) return error.TypeError;
    const st = try getState(args[0]);
    const fileobj = if (args.len > 1) args[1] else kwGet(kwargs, "fileobj") orelse return error.TypeError;
    const ev_d = if (args.len > 2) args[2] else kwGet(kwargs, "events") orelse return error.TypeError;
    const data = if (args.len > 3) args[3] else kwGet(kwargs, "data") orelse Dynamic.initNone();
    const events = try asI64(ev_d);
    try validateEvents(events);
    const fd = try extractFd(alloc, fileobj);
    const prev = st.map.get(fd) orelse return error.KeyError;
    if (st.epoll_fd >= 0 and prev.in_epoll) {
        var ev = linux.epoll_event{ .events = epollMask(events), .data = .{ .fd = fd } };
        _ = linux.epoll_ctl(st.epoll_fd, linux.EPOLL.CTL_MOD, fd, &ev);
    }
    const key = try makeSelectorKey(arena.default_alloc, fileobj, fd, events, data);
    try st.map.put(fd, .{ .fd = fd, .events = events, .key = key, .in_epoll = prev.in_epoll });
    return key;
}

fn s_get_key(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    if (args.len < 1) return error.TypeError;
    const st = try getState(args[0]);
    const fileobj = if (args.len > 1) args[1] else kwGet(kwargs, "fileobj") orelse return error.TypeError;
    const fd = try extractFd(alloc, fileobj);
    const entry = st.map.get(fd) orelse return error.KeyError;
    return entry.key;
}

fn s_get_map(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 1 or args[0].value != .dict_type) return error.TypeError;
    const st = getStateRaw(args[0]) orelse return Dynamic.initNone();
    if (st.closed) return Dynamic.initNone();
    const m = try Dynamic.tryInitDict(alloc);
    var it = st.map.iterator();
    while (it.next()) |e| try m.value.dict_type.put(Dynamic.initInt(e.key_ptr.*), e.value_ptr.key);
    return m;
}

fn s_select(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    if (args.len < 1) return error.TypeError;
    const st = try getState(args[0]);
    const t_dyn = if (args.len > 1) args[1] else kwGet(kwargs, "timeout") orelse Dynamic.initNone();
    const timeout_ms: i32 = if (t_dyn.isNone()) -1 else blk: {
        const secs = try asF64(t_dyn);
        if (std.math.isNan(secs)) return error.ValueError;
        if (secs <= 0.0) break :blk 0;
        const ms = @ceil(secs * 1000.0);
        if (!std.math.isFinite(ms) or ms >= @as(f64, @floatFromInt(std.math.maxInt(i32)))) break :blk std.math.maxInt(i32);
        break :blk @intFromFloat(ms);
    };

    var all_in_epoll = st.epoll_fd >= 0;
    if (all_in_epoll) {
        var check_it = st.map.valueIterator();
        while (check_it.next()) |e| {
            if (!e.in_epoll) { all_in_epoll = false; break; }
        }
    }

    var ready = std.ArrayList(Dynamic).empty;
    errdefer ready.deinit(alloc);

    if (all_in_epoll) {
        var evs: [64]linux.epoll_event = undefined;
        while (true) {
            const rc = linux.epoll_wait(st.epoll_fd, &evs, evs.len, timeout_ms);
            const s_rc: isize = @bitCast(rc);
            if (s_rc < 0) {
                if (-s_rc == 4) continue;
                return error.OSError;
            }
            const n: usize = @intCast(s_rc);
            for (evs[0..n]) |ev| {
                if (st.map.get(ev.data.fd)) |entry| {
                    var mask: i64 = 0;
                    if ((ev.events & (linux.EPOLL.IN | linux.EPOLL.HUP | linux.EPOLL.ERR)) != 0) mask |= EVENT_READ;
                    if ((ev.events & (linux.EPOLL.OUT | linux.EPOLL.ERR)) != 0) mask |= EVENT_WRITE;
                    mask &= entry.events;
                    if (mask != 0) {
                        const pair = [_]Dynamic{ entry.key, Dynamic.initInt(mask) };
                        try ready.append(alloc, try Dynamic.tryInitTuple(alloc, &pair));
                    }
                }
            }
            break;
        }
        return Dynamic.initListWith(alloc, ready);
    }

    var pfds = std.ArrayList(linux.pollfd).empty;
    defer pfds.deinit(alloc);
    var entries = std.ArrayList(KeyEntry).empty;
    defer entries.deinit(alloc);
    var it = st.map.iterator();
    while (it.next()) |e| {
        var pe: i16 = 0;
        if ((e.value_ptr.events & EVENT_READ) != 0) pe |= linux.POLL.IN;
        if ((e.value_ptr.events & EVENT_WRITE) != 0) pe |= linux.POLL.OUT;
        try pfds.append(alloc, .{ .fd = e.key_ptr.*, .events = pe, .revents = 0 });
        try entries.append(alloc, e.value_ptr.*);
    }
    while (true) {
        const rc = linux.poll(pfds.items.ptr, pfds.items.len, timeout_ms);
        const s_rc: isize = @bitCast(rc);
        if (s_rc >= 0) break;
        if (-s_rc == 4) continue;
        return error.OSError;
    }
    for (pfds.items, 0..) |pfd, i| {
        if (pfd.revents != 0) {
            var ev: i64 = 0;
            if ((pfd.revents & (linux.POLL.IN | linux.POLL.HUP | linux.POLL.ERR)) != 0) ev |= EVENT_READ;
            if ((pfd.revents & (linux.POLL.OUT | linux.POLL.ERR)) != 0) ev |= EVENT_WRITE;
            ev &= entries.items[i].events;
            if (ev != 0) {
                const pair = [_]Dynamic{ entries.items[i].key, Dynamic.initInt(ev) };
                try ready.append(alloc, try Dynamic.tryInitTuple(alloc, &pair));
            }
        }
    }
    return Dynamic.initListWith(alloc, ready);
}

fn s_close(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 1 or args[0].value != .dict_type) return error.TypeError;
    if (getStateRaw(args[0])) |st| {
        if (!st.closed) {
            if (st.epoll_fd >= 0) _ = linux.close(st.epoll_fd);
            st.map.deinit();
            st.closed = true;
        }
        arena.default_alloc.destroy(st);
        try args[0].dictSet(Dynamic.initStr("_sstate"), Dynamic.initNone());
    }
    return Dynamic.initNone();
}

fn s_enter(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 1) return error.TypeError;
    _ = try getState(args[0]);
    return args[0];
}

fn s_exit(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    _ = try s_close(alloc, args[0..@min(args.len, 1)], null);
    return Dynamic.initBool(false);
}

fn fn_DefaultSelector(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const heap = arena.default_alloc;
    const ep_rc = linux.epoll_create1(linux.EPOLL.CLOEXEC);
    const ep_i: isize = @bitCast(ep_rc);
    const st = try heap.create(SelectorState);
    errdefer heap.destroy(st);
    st.* = .{
        .map = std.AutoHashMap(i32, KeyEntry).init(heap),
        .epoll_fd = if (ep_i >= 0) @intCast(ep_i) else -1,
        .closed = false,
    };
    const d = try Dynamic.tryInitDict(heap);
    try d.dictSet(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    try d.dictSet(Dynamic.initStr("_sstate"), Dynamic.initObject(st));
    try d.dictSet(Dynamic.initStr("register"), .{ .value = .{ .func_type_slice = s_register } });
    try d.dictSet(Dynamic.initStr("unregister"), .{ .value = .{ .func_type_slice = s_unregister } });
    try d.dictSet(Dynamic.initStr("modify"), .{ .value = .{ .func_type_slice = s_modify } });
    try d.dictSet(Dynamic.initStr("select"), .{ .value = .{ .func_type_slice = s_select } });
    try d.dictSet(Dynamic.initStr("get_key"), .{ .value = .{ .func_type_slice = s_get_key } });
    try d.dictSet(Dynamic.initStr("get_map"), .{ .value = .{ .func_type_slice = s_get_map } });
    try d.dictSet(Dynamic.initStr("close"), .{ .value = .{ .func_type_slice = s_close } });
    try d.dictSet(Dynamic.initStr("__enter__"), .{ .value = .{ .func_type_slice = s_enter } });
    try d.dictSet(Dynamic.initStr("__exit__"), .{ .value = .{ .func_type_slice = s_exit } });
    return d;
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "EVENT_READ")) return Dynamic.initInt(EVENT_READ);
    if (std.mem.eql(u8, attr, "EVENT_WRITE")) return Dynamic.initInt(EVENT_WRITE);
    if (std.mem.eql(u8, attr, "SelectorKey")) return .{ .value = .{ .func_type_slice = fn_SelectorKey } };
    if (std.mem.eql(u8, attr, "DefaultSelector") or std.mem.eql(u8, attr, "EpollSelector") or
        std.mem.eql(u8, attr, "PollSelector") or std.mem.eql(u8, attr, "SelectSelector") or
        std.mem.eql(u8, attr, "BaseSelector"))
    {
        return .{ .value = .{ .func_type_slice = fn_DefaultSelector } };
    }
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
