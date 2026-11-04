const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;
const linux = std.os.linux;

pub const EVENT_READ: i64 = 1;
pub const EVENT_WRITE: i64 = 2;

inline fn kwGet(kwargs: ?Dynamic, key: []const u8) ?Dynamic {
    if (kwargs) |kw| {
        if (kw.value == .dict_type) return kw.value.dict_type.get(Dynamic.initStr(key));
    }
    return null;
}

inline fn asI64(d: Dynamic) !i64 {
    return switch (d.value) {
        .i64_type => |v| v,
        .i32_type => |v| v,
        .i16_type => |v| v,
        .i8_type => |v| v,
        .u64_type => |v| @intCast(v),
        .u32_type => |v| v,
        .u16_type => |v| v,
        .u8_type => |v| v,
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

inline fn putRaw(d: Dynamic, key: []const u8, val: Dynamic) void {
    d.value.dict_type.put(Dynamic.initStr(key), val) catch {};
}

inline fn putFn(d: Dynamic, key: []const u8, f: *const fn (std.mem.Allocator, []const Dynamic, ?Dynamic) anyerror!Dynamic) void {
    putRaw(d, key, Dynamic{ .value = .{ .func_type_slice = f } });
}

fn extractFd(alloc: std.mem.Allocator, obj: Dynamic) !i32 {
    if (asI64(obj)) |v| {
        if (v < 0) return error.ValueError;
        return @intCast(v);
    } else |_| {}
    if (obj.value == .dict_type) {
        if (obj.value.dict_type.get(Dynamic.initStr("fileno"))) |fn_v| {
            if (fn_v.isFunction()) {
                const res = try obj.builtin_getattr("fileno").builtin_call(alloc, &.{}, null);
                const fd = try asI64(res);
                if (fd < 0) return error.ValueError;
                return @intCast(fd);
            } else if (asI64(fn_v)) |fd| {
                if (fd < 0) return error.ValueError;
                return @intCast(fd);
            } else |_| {}
        }
        if (obj.value.dict_type.get(Dynamic.initStr("fd"))) |fd_v| {
            const fd = try asI64(fd_v);
            if (fd < 0) return error.ValueError;
            return @intCast(fd);
        }
    }
    const f_attr = obj.builtin_getattr("fileno");
    if (!f_attr.isNone() and f_attr.isFunction()) {
        const res = try f_attr.builtin_call(alloc, &.{}, null);
        const fd = try asI64(res);
        if (fd < 0) return error.ValueError;
        return @intCast(fd);
    }
    const fd_attr = obj.builtin_getattr("fd");
    if (!fd_attr.isNone()) {
        const fd = try asI64(fd_attr);
        if (fd < 0) return error.ValueError;
        return @intCast(fd);
    }
    return error.TypeError;
}

fn sk_len(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    return Dynamic.initInt(4);
}

fn sk_getitem(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 2 or args[0].value != .dict_type) return error.TypeError;
    const d = args[0].value.dict_type;
    if (args[1].value == .str_type) {
        return d.get(args[1]) orelse error.KeyError;
    }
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

fn makeSelectorKey(alloc: std.mem.Allocator, fileobj: Dynamic, fd: i32, events: i64, data: Dynamic) Dynamic {
    const d = Dynamic.initDict(alloc);
    putRaw(d, "__bind_methods__", Dynamic.initBool(true));
    putRaw(d, "fileobj", fileobj);
    putRaw(d, "fd", Dynamic.initInt(fd));
    putRaw(d, "events", Dynamic.initInt(events));
    putRaw(d, "data", data);
    putFn(d, "__len__", sk_len);
    putFn(d, "__getitem__", sk_getitem);
    return d;
}

fn fn_SelectorKey(_: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    const fileobj = if (args.len > 0) args[0] else kwGet(kwargs, "fileobj") orelse return error.TypeError;
    const fd_d = if (args.len > 1) args[1] else kwGet(kwargs, "fd") orelse return error.TypeError;
    const ev_d = if (args.len > 2) args[2] else kwGet(kwargs, "events") orelse return error.TypeError;
    const data_d = if (args.len > 3) args[3] else kwGet(kwargs, "data") orelse Dynamic.initNone();
    return makeSelectorKey(std.heap.c_allocator, fileobj, @intCast(try asI64(fd_d)), try asI64(ev_d), data_d);
}

const KeyEntry = struct {
    fd: i32,
    events: i64,
    key: Dynamic,
};

const SelectorState = struct {
    map: std.AutoHashMap(i32, KeyEntry),
    closed: bool,
};

fn getState(self: Dynamic) !*SelectorState {
    if (self.value != .dict_type) return error.TypeError;
    const raw = self.value.dict_type.get(Dynamic.initStr("_sstate")) orelse return error.ValueError;
    const ptr: usize = @bitCast(try asI64(raw));
    if (ptr == 0) return error.ValueError;
    const st: *SelectorState = @ptrFromInt(ptr);
    if (st.closed) return error.RuntimeError;
    return st;
}

fn validateEvents(ev: i64) !void {
    if (ev == 0 or (ev & ~(EVENT_READ | EVENT_WRITE)) != 0) return error.ValueError;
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
    const key = makeSelectorKey(std.heap.c_allocator, fileobj, fd, events, data);
    try st.map.put(fd, .{ .fd = fd, .events = events, .key = key });
    return key;
}

fn s_unregister(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    if (args.len < 1) return error.TypeError;
    const st = try getState(args[0]);
    const fileobj = if (args.len > 1) args[1] else kwGet(kwargs, "fileobj") orelse return error.TypeError;
    const fd = try extractFd(alloc, fileobj);
    const kv = st.map.fetchRemove(fd) orelse return error.KeyError;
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
    if (!st.map.contains(fd)) return error.KeyError;
    const key = makeSelectorKey(std.heap.c_allocator, fileobj, fd, events, data);
    try st.map.put(fd, .{ .fd = fd, .events = events, .key = key });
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
    const raw = args[0].value.dict_type.get(Dynamic.initStr("_sstate")) orelse return Dynamic.initNone();
    const ptr: usize = @bitCast(asI64(raw) catch 0);
    if (ptr == 0) return Dynamic.initNone();
    const st: *SelectorState = @ptrFromInt(ptr);
    if (st.closed) return Dynamic.initNone();
    const m = Dynamic.initDict(alloc);
    var it = st.map.iterator();
    while (it.next()) |e| {
        m.value.dict_type.put(Dynamic.initInt(e.key_ptr.*), e.value_ptr.key) catch {};
    }
    return m;
}

fn s_select(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    if (args.len < 1) return error.TypeError;
    const st = try getState(args[0]);
    const t_dyn = if (args.len > 1) args[1] else kwGet(kwargs, "timeout") orelse Dynamic.initNone();
    const timeout_ms: i32 = if (t_dyn.isNone()) -1 else blk: {
        const secs = try asF64(t_dyn);
        if (secs <= 0.0) break :blk 0;
        const ms = @ceil(secs * 1000.0);
        if (ms > @as(f64, @floatFromInt(std.math.maxInt(i32)))) break :blk std.math.maxInt(i32);
        break :blk @intFromFloat(ms);
    };

    const count = st.map.count();
    var pfds = std.ArrayList(linux.pollfd).empty;
    defer pfds.deinit(alloc);
    var entries = std.ArrayList(KeyEntry).empty;
    defer entries.deinit(alloc);
    try pfds.ensureTotalCapacity(alloc, count);
    try entries.ensureTotalCapacity(alloc, count);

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
        const s_rc = @as(isize, @bitCast(rc));
        if (s_rc >= 0) break;
        if (-s_rc == 4) continue;
        return error.OSError;
    }

    var ready = std.ArrayList(Dynamic).empty;
    for (pfds.items, 0..) |pfd, i| {
        if (pfd.revents != 0) {
            var ev: i64 = 0;
            if ((pfd.revents & (linux.POLL.IN | linux.POLL.HUP | linux.POLL.ERR)) != 0) ev |= EVENT_READ;
            if ((pfd.revents & (linux.POLL.OUT | linux.POLL.ERR)) != 0) ev |= EVENT_WRITE;
            ev &= entries.items[i].events;
            if (ev != 0) {
                const pair = [_]Dynamic{ entries.items[i].key, Dynamic.initInt(ev) };
                try ready.append(alloc, Dynamic.initTuple(alloc, &pair));
            }
        }
    }
    return Dynamic.initList(ready);
}

fn s_close(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 1 or args[0].value != .dict_type) return error.TypeError;
    if (args[0].value.dict_type.get(Dynamic.initStr("_sstate"))) |raw| {
        const ptr: usize = @bitCast(asI64(raw) catch 0);
        if (ptr != 0) {
            const st: *SelectorState = @ptrFromInt(ptr);
            if (!st.closed) {
                st.map.deinit();
                st.closed = true;
            }
            std.heap.c_allocator.destroy(st);
            putRaw(args[0], "_sstate", Dynamic.initInt(0));
        }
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
    const heap = std.heap.c_allocator;
    const st = try heap.create(SelectorState);
    st.* = .{ .map = std.AutoHashMap(i32, KeyEntry).init(heap), .closed = false };
    const d = Dynamic.initDict(heap);
    putRaw(d, "__bind_methods__", Dynamic.initBool(true));
    putRaw(d, "_sstate", Dynamic.initInt(@bitCast(@intFromPtr(st))));
    putFn(d, "register", s_register);
    putFn(d, "unregister", s_unregister);
    putFn(d, "modify", s_modify);
    putFn(d, "select", s_select);
    putFn(d, "get_key", s_get_key);
    putFn(d, "get_map", s_get_map);
    putFn(d, "close", s_close);
    putFn(d, "__enter__", s_enter);
    putFn(d, "__exit__", s_exit);
    return d;
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "EVENT_READ")) return Dynamic.initInt(EVENT_READ);
    if (std.mem.eql(u8, attr, "EVENT_WRITE")) return Dynamic.initInt(EVENT_WRITE);
    if (std.mem.eql(u8, attr, "SelectorKey")) return Dynamic{ .value = .{ .func_type_slice = fn_SelectorKey } };
    if (std.mem.eql(u8, attr, "DefaultSelector") or
        std.mem.eql(u8, attr, "EpollSelector") or
        std.mem.eql(u8, attr, "PollSelector") or
        std.mem.eql(u8, attr, "SelectSelector") or
        std.mem.eql(u8, attr, "BaseSelector"))
    {
        return Dynamic{ .value = .{ .func_type_slice = fn_DefaultSelector } };
    }
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
