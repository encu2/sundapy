const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;
const linux = std.os.linux;

pub const PROT_NONE: i64 = 0;
pub const PROT_READ: i64 = 1;
pub const PROT_WRITE: i64 = 2;
pub const PROT_EXEC: i64 = 4;
pub const MAP_SHARED: i64 = 1;
pub const MAP_PRIVATE: i64 = 2;
pub const MAP_ANON: i64 = 0x20;
pub const MAP_ANONYMOUS: i64 = 0x20;
pub const ACCESS_DEFAULT: i64 = 0;
pub const ACCESS_READ: i64 = 1;
pub const ACCESS_WRITE: i64 = 2;
pub const ACCESS_COPY: i64 = 3;
pub const PAGESIZE: i64 = 4096;
pub const ALLOCATIONGRANULARITY: i64 = 4096;

const MmapState = struct { addr: [*]u8, len: usize, pos: usize, fd: i32, prot: u32, closed: bool };

inline fn kwGet(kwargs: ?Dynamic, key: []const u8) ?Dynamic {
    if (kwargs) |kw| if (kw.value == .dict_type) return kw.value.dict_type.get(Dynamic.initStr(key));
    return null;
}
inline fn asI64(d: Dynamic) !i64 {
    return switch (d.value) {
        .i64_type => |v| v, .i32_type => |v| v, .i16_type => |v| v, .i8_type => |v| v,
        .u64_type => |v| if (v <= std.math.maxInt(i64)) @intCast(v) else error.Overflow,
        .u32_type => |v| v, .u16_type => |v| v, .u8_type => |v| v,
        .bool_type => |v| if (v) 1 else 0,
        else => error.TypeError,
    };
}
inline fn parseByte(d: Dynamic) !u8 {
    if (asI64(d)) |v| {
        if (v < 0 or v > 255) return error.ValueError;
        return @intCast(v);
    } else |_| {
        const s = try asBytes(d);
        if (s.len != 1) return error.ValueError;
        return s[0];
    }
}
inline fn asBytes(d: Dynamic) ![]const u8 {
    return switch (d.value) { .bytes_type => |b| b, .bytearray_type => |ba| ba.list.items, .str_type => |s| s, else => error.TypeError };
}
inline fn putRaw(d: Dynamic, key: []const u8, val: Dynamic) void { d.value.dict_type.put(Dynamic.initStr(key), val) catch {}; }
inline fn putFn(d: Dynamic, key: []const u8, f: *const fn (std.mem.Allocator, []const Dynamic, ?Dynamic) anyerror!Dynamic) void { putRaw(d, key, Dynamic{ .value = .{ .func_type_slice = f } }); }

fn getState(self: Dynamic) !*MmapState {
    if (self.value != .dict_type) return error.TypeError;
    const raw = self.value.dict_type.get(Dynamic.initStr("_state")) orelse return error.ValueError;
    if (raw.value != .py_obj_type or raw.value.py_obj_type == null) return error.ValueError;
    const st: *MmapState = @ptrCast(@alignCast(raw.value.py_obj_type));
    if (st.closed) return error.ValueError;
    return st;
}
fn clampBound(idx: i64, len: usize) usize {
    const l: i64 = @intCast(@min(len, @as(usize, std.math.maxInt(isize))));
    var v = idx;
    if (v < 0) v = std.math.add(i64, v, l) catch return 0;
    if (v < 0) return 0;
    if (v > l) return @intCast(l);
    return @intCast(v);
}

fn m_read(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    if (args.len < 1) return error.TypeError;
    const st = try getState(args[0]);
    const n_arg = if (args.len > 1) args[1] else kwGet(kwargs, "n") orelse Dynamic.initNone();
    const rem = st.len - st.pos;
    const count: usize = if (n_arg.isNone()) rem else blk: {
        const n = try asI64(n_arg);
        if (n < 0 or n > @as(i64, @intCast(@min(rem, @as(usize, std.math.maxInt(isize)))))) break :blk rem;
        break :blk @intCast(n);
    };
    const out = try alloc.dupe(u8, st.addr[st.pos .. st.pos + count]);
    st.pos += count;
    return Dynamic{ .value = .{ .bytes_type = out } };
}
fn m_read_byte(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 1) return error.TypeError;
    const st = try getState(args[0]);
    if (st.pos >= st.len) return error.ValueError;
    const b = st.addr[st.pos];
    st.pos += 1;
    return Dynamic.initInt(b);
}
fn m_readline(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 1) return error.TypeError;
    const st = try getState(args[0]);
    if (st.pos >= st.len) return Dynamic{ .value = .{ .bytes_type = "" } };
    const tail = st.addr[st.pos..st.len];
    const end_rel = if (std.mem.indexOfScalar(u8, tail, '\n')) |nl| nl + 1 else tail.len;
    const out = try alloc.dupe(u8, tail[0..end_rel]);
    st.pos += end_rel;
    return Dynamic{ .value = .{ .bytes_type = out } };
}
fn m_write(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 2) return error.TypeError;
    const st = try getState(args[0]);
    if ((st.prot & 2) == 0) return error.TypeError;
    const src = try asBytes(args[1]);
    if (src.len > st.len - st.pos) return error.ValueError;
    @memcpy(st.addr[st.pos .. st.pos + src.len], src);
    st.pos += src.len;
    return Dynamic.initInt(@intCast(src.len));
}
fn m_write_byte(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 2) return error.TypeError;
    const st = try getState(args[0]);
    if ((st.prot & 2) == 0) return error.TypeError;
    if (st.pos >= st.len) return error.ValueError;
    st.addr[st.pos] = try parseByte(args[1]);
    st.pos += 1;
    return Dynamic.initNone();
}
fn m_seek(_: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    if (args.len < 2) return error.TypeError;
    const st = try getState(args[0]);
    const pos = try asI64(args[1]);
    const whence = try asI64(if (args.len > 2) args[2] else kwGet(kwargs, "whence") orelse Dynamic.initInt(0));
    const len_i: i64 = @intCast(st.len);
    const cur_i: i64 = @intCast(st.pos);
    const target: i64 = switch (whence) {
        0 => pos,
        1 => std.math.add(i64, cur_i, pos) catch return error.ValueError,
        2 => std.math.add(i64, len_i, pos) catch return error.ValueError,
        else => return error.ValueError,
    };
    if (target < 0 or target > len_i) return error.ValueError;
    st.pos = @intCast(target);
    return Dynamic.initInt(target);
}
fn m_tell(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 1) return error.TypeError;
    return Dynamic.initInt(@intCast((try getState(args[0])).pos));
}
fn m_size(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 1) return error.TypeError;
    const st = try getState(args[0]);
    if (st.fd >= 0) {
        var sx: linux.Statx = undefined;
        if (@as(isize, @bitCast(linux.statx(st.fd, "", 0x1000, linux.STATX.BASIC_STATS, &sx))) == 0) {
            return Dynamic.initInt(@intCast(@min(sx.size, @as(u64, @intCast(std.math.maxInt(i64))))));
        }
    }
    return Dynamic.initInt(@intCast(st.len));
}
fn m_flush(_: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    if (args.len < 1) return error.TypeError;
    const st = try getState(args[0]);
    const off_i = try asI64(if (args.len > 1) args[1] else kwGet(kwargs, "offset") orelse Dynamic.initInt(0));
    const has_sz = args.len > 2 or kwGet(kwargs, "size") != null;
    const sz_i = try asI64(if (args.len > 2) args[2] else kwGet(kwargs, "size") orelse Dynamic.initInt(0));
    if (off_i < 0 or sz_i < 0 or off_i > @as(i64, @intCast(st.len))) return error.ValueError;
    const off: usize = @intCast(off_i);
    if (sz_i > @as(i64, @intCast(st.len - off))) return error.ValueError;
    const sz: usize = if (!has_sz) st.len - off else @intCast(sz_i);
    if (sz > 0) while (true) {
        const rc = @as(isize, @bitCast(linux.msync(st.addr + off, sz, 4)));
        if (rc < 0) { if (-rc == 4) continue; return error.OSError; }
        break;
    };
    return Dynamic.initNone();
}
fn findImpl(args: []const Dynamic, kwargs: ?Dynamic, rev: bool) anyerror!Dynamic {
    if (args.len < 2) return error.TypeError;
    const st = try getState(args[0]);
    const sub = try asBytes(args[1]);
    const start = clampBound(try asI64(if (args.len > 2) args[2] else kwGet(kwargs, "start") orelse Dynamic.initInt(0)), st.len);
    const end = clampBound(try asI64(if (args.len > 3) args[3] else kwGet(kwargs, "end") orelse Dynamic.initInt(@intCast(st.len))), st.len);
    if (start > end) return Dynamic.initInt(-1);
    if (sub.len == 0) return Dynamic.initInt(@intCast(if (rev) end else start));
    const hit = if (rev) std.mem.lastIndexOf(u8, st.addr[start..end], sub) else std.mem.indexOf(u8, st.addr[start..end], sub);
    return if (hit) |rel| Dynamic.initInt(@intCast(start + rel)) else Dynamic.initInt(-1);
}
fn m_find(_: std.mem.Allocator, args: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic { return findImpl(args, kw, false); }
fn m_rfind(_: std.mem.Allocator, args: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic { return findImpl(args, kw, true); }

fn m_close(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 1 or args[0].value != .dict_type) return error.TypeError;
    if (args[0].value.dict_type.get(Dynamic.initStr("_state"))) |raw| {
        if (raw.value == .py_obj_type and raw.value.py_obj_type != null) {
            const st: *MmapState = @ptrCast(@alignCast(raw.value.py_obj_type));
            if (!st.closed) { _ = linux.munmap(st.addr, st.len); st.closed = true; }
            std.heap.c_allocator.destroy(st);
            putRaw(args[0], "_state", Dynamic.initNone());
        }
    }
    putRaw(args[0], "closed", Dynamic.initBool(true));
    return Dynamic.initNone();
}
fn m_len(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 1) return error.TypeError;
    return Dynamic.initInt(@intCast((try getState(args[0])).len));
}
fn m_getitem(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 2) return error.TypeError;
    const st = try getState(args[0]);
    if (args[1].value == .tuple_type or args[1].value == .list_type) {
        const s = if (args[1].len() > 0 and !args[1].getItem(0).isNone()) clampBound(try asI64(args[1].getItem(0)), st.len) else 0;
        const e = if (args[1].len() > 1 and !args[1].getItem(1).isNone()) clampBound(try asI64(args[1].getItem(1)), st.len) else st.len;
        if (s >= e) return Dynamic{ .value = .{ .bytes_type = "" } };
        return Dynamic{ .value = .{ .bytes_type = try alloc.dupe(u8, st.addr[s..e]) } };
    }
    var idx = try asI64(args[1]);
    const l: i64 = @intCast(st.len);
    if (idx < 0) idx = std.math.add(i64, idx, l) catch return error.IndexError;
    if (idx < 0 or idx >= l) return error.IndexError;
    return Dynamic.initInt(st.addr[@intCast(idx)]);
}
fn m_setitem(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 3) return error.TypeError;
    const st = try getState(args[0]);
    if ((st.prot & 2) == 0) return error.TypeError;
    if (args[1].value == .tuple_type or args[1].value == .list_type) {
        const s = if (args[1].len() > 0 and !args[1].getItem(0).isNone()) clampBound(try asI64(args[1].getItem(0)), st.len) else 0;
        const e = if (args[1].len() > 1 and !args[1].getItem(1).isNone()) clampBound(try asI64(args[1].getItem(1)), st.len) else st.len;
        const src = try asBytes(args[2]);
        if (e < s or (e - s) != src.len) return error.IndexError;
        @memcpy(st.addr[s..e], src);
        return Dynamic.initNone();
    }
    var idx = try asI64(args[1]);
    const l: i64 = @intCast(st.len);
    if (idx < 0) idx = std.math.add(i64, idx, l) catch return error.IndexError;
    if (idx < 0 or idx >= l) return error.IndexError;
    st.addr[@intCast(idx)] = try parseByte(args[2]);
    return Dynamic.initNone();
}
fn m_enter(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 1) return error.TypeError;
    _ = try getState(args[0]);
    return args[0];
}
fn m_exit(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    _ = try m_close(alloc, args[0..@min(args.len, 1)], null);
    return Dynamic.initBool(false);
}

fn fn_mmap(_: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    const fd_i = try asI64(if (args.len > 0) args[0] else kwGet(kwargs, "fileno") orelse return error.TypeError);
    if (fd_i < -1 or fd_i > std.math.maxInt(i32)) return error.ValueError;
    const fd: i32 = @intCast(fd_i);
    const req_len = try asI64(if (args.len > 1) args[1] else kwGet(kwargs, "length") orelse return error.TypeError);
    if (req_len < 0) return error.ValueError;
    if (req_len > std.math.maxInt(isize)) return error.Overflow;
    const offset: i64 = if (if (args.len > 5) args[5] else kwGet(kwargs, "offset")) |o| try asI64(o) else 0;
    if (offset < 0) return error.ValueError;

    const flags_opt = if (args.len > 2) args[2] else kwGet(kwargs, "flags");
    const prot_opt = if (args.len > 3) args[3] else kwGet(kwargs, "prot");
    const access_opt = if (args.len > 4) args[4] else kwGet(kwargs, "access");
    const flags_raw: i64 = if (flags_opt) |f| try asI64(f) else MAP_SHARED;
    const prot_raw: i64 = if (prot_opt) |p| try asI64(p) else (PROT_READ | PROT_WRITE);
    if (flags_raw < 0 or flags_raw > std.math.maxInt(u32) or prot_raw < 0 or prot_raw > std.math.maxInt(u32)) return error.ValueError;
    var flags: u32 = @intCast(flags_raw);
    var prot: u32 = @intCast(prot_raw);

    if (access_opt) |acc_d| {
        const acc = try asI64(acc_d);
        if (acc == ACCESS_READ) { prot = @intCast(PROT_READ); if (flags_opt == null) flags = @intCast(MAP_SHARED); }
        else if (acc == ACCESS_WRITE) { prot = @intCast(PROT_READ | PROT_WRITE); if (flags_opt == null) flags = @intCast(MAP_SHARED); }
        else if (acc == ACCESS_COPY) { prot = @intCast(PROT_READ | PROT_WRITE); flags = @intCast(MAP_PRIVATE); }
        else if (acc != ACCESS_DEFAULT) return error.ValueError;
    }

    var map_len: usize = @intCast(req_len);
    if (fd == -1) {
        if (map_len == 0) return error.ValueError;
        flags |= 0x20;
    } else if (map_len == 0) {
        var sx: linux.Statx = undefined;
        if (@as(isize, @bitCast(linux.statx(fd, "", 0x1000, linux.STATX.BASIC_STATS, &sx))) < 0) return error.OSError;
        if (sx.size == 0 or @as(u64, @intCast(offset)) >= sx.size) return error.ValueError;
        const rem_sz = sx.size - @as(u64, @intCast(offset));
        if (rem_sz > std.math.maxInt(isize)) return error.Overflow;
        map_len = @intCast(rem_sz);
    }

    const rc = linux.mmap(null, map_len, @bitCast(prot), @bitCast(flags), fd, offset);
    if (@as(isize, @bitCast(rc)) < 0) return error.OSError;

    const heap_alloc = std.heap.c_allocator;
    const state = heap_alloc.create(MmapState) catch |e| { _ = linux.munmap(@ptrFromInt(rc), map_len); return e; };
    state.* = .{ .addr = @ptrFromInt(rc), .len = map_len, .pos = 0, .fd = fd, .prot = prot, .closed = false };

    const d = Dynamic.initDict(heap_alloc);
    putRaw(d, "__bind_methods__", Dynamic.initBool(true));
    putRaw(d, "_state", Dynamic.initObject(state));
    putRaw(d, "closed", Dynamic.initBool(false));
    putFn(d, "read", m_read); putFn(d, "read_byte", m_read_byte); putFn(d, "readline", m_readline);
    putFn(d, "write", m_write); putFn(d, "write_byte", m_write_byte); putFn(d, "seek", m_seek);
    putFn(d, "tell", m_tell); putFn(d, "size", m_size); putFn(d, "flush", m_flush);
    putFn(d, "find", m_find); putFn(d, "rfind", m_rfind); putFn(d, "close", m_close);
    putFn(d, "__len__", m_len); putFn(d, "__getitem__", m_getitem); putFn(d, "__setitem__", m_setitem);
    putFn(d, "__enter__", m_enter); putFn(d, "__exit__", m_exit);
    return d;
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    const pg: i64 = @intCast(std.heap.pageSize());
    if (std.mem.eql(u8, attr, "mmap")) return Dynamic{ .value = .{ .func_type_slice = fn_mmap } };
    if (std.mem.eql(u8, attr, "PROT_NONE")) return Dynamic.initInt(PROT_NONE);
    if (std.mem.eql(u8, attr, "PROT_READ")) return Dynamic.initInt(PROT_READ);
    if (std.mem.eql(u8, attr, "PROT_WRITE")) return Dynamic.initInt(PROT_WRITE);
    if (std.mem.eql(u8, attr, "PROT_EXEC")) return Dynamic.initInt(PROT_EXEC);
    if (std.mem.eql(u8, attr, "MAP_SHARED")) return Dynamic.initInt(MAP_SHARED);
    if (std.mem.eql(u8, attr, "MAP_PRIVATE")) return Dynamic.initInt(MAP_PRIVATE);
    if (std.mem.eql(u8, attr, "MAP_ANON")) return Dynamic.initInt(MAP_ANON);
    if (std.mem.eql(u8, attr, "MAP_ANONYMOUS")) return Dynamic.initInt(MAP_ANONYMOUS);
    if (std.mem.eql(u8, attr, "ACCESS_DEFAULT")) return Dynamic.initInt(ACCESS_DEFAULT);
    if (std.mem.eql(u8, attr, "ACCESS_READ")) return Dynamic.initInt(ACCESS_READ);
    if (std.mem.eql(u8, attr, "ACCESS_WRITE")) return Dynamic.initInt(ACCESS_WRITE);
    if (std.mem.eql(u8, attr, "ACCESS_COPY")) return Dynamic.initInt(ACCESS_COPY);
    if (std.mem.eql(u8, attr, "PAGESIZE") or std.mem.eql(u8, attr, "ALLOCATIONGRANULARITY")) return Dynamic.initInt(pg);
    if (std.mem.eql(u8, attr, "error")) return Dynamic.initStr("OSError");
    return Dynamic.initNone();
}
pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
