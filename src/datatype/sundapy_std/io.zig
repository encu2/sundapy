const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

pub const DEFAULT_BUFFER_SIZE: i64 = 8192;
pub const SEEK_SET: i64 = 0;
pub const SEEK_CUR: i64 = 1;
pub const SEEK_END: i64 = 2;

const MemStream = struct {
    buf: std.ArrayList(u8),
    pos: usize,
    closed: bool,
    is_bytes: bool,
    alloc: std.mem.Allocator,
};

inline fn dset(d: Dynamic, k: []const u8, v: Dynamic) void { d.dictSet(Dynamic.initStr(k), v) catch {}; }
inline fn dsetFn(d: Dynamic, k: []const u8, f: *const fn (std.mem.Allocator, []const Dynamic, ?Dynamic) anyerror!Dynamic) void {
    d.dictSet(Dynamic.initStr(k), Dynamic{ .value = .{ .func_type_slice = f } }) catch {};
}
inline fn mkFn(f: *const fn (std.mem.Allocator, []const Dynamic, ?Dynamic) anyerror!Dynamic) Dynamic {
    return Dynamic{ .value = .{ .func_type_slice = f } };
}
inline fn kwGet(kw: ?Dynamic, k: []const u8) ?Dynamic {
    if (kw) |d| if (d.value == .dict_type) return d.value.dict_type.get(Dynamic.initStr(k));
    return null;
}

fn toBytes(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        .bytearray_type => |ba| ba.list.items,
        else => "",
    };
}

fn makeOut(alloc: std.mem.Allocator, is_bytes: bool, data: []const u8) !Dynamic {
    const copy = try alloc.dupe(u8, data);
    return if (is_bytes) Dynamic{ .value = .{ .bytes_type = copy } } else Dynamic.initStr(copy);
}

fn getStream(args: []const Dynamic) !*MemStream {
    if (args.len == 0 or args[0].value != .dict_type) return error.TypeError;
    if (args[0].value.dict_type.get(Dynamic.initStr("closed"))) |c| if (c.toBool()) return error.ValueError;
    const p = args[0].value.dict_type.get(Dynamic.initStr("_ptr")) orelse return error.ValueError;
    if (p.value != .py_obj_type or p.value.py_obj_type == null) return error.ValueError;
    const s: *MemStream = @ptrCast(@alignCast(p.value.py_obj_type.?));
    if (s.closed) return error.ValueError;
    return s;
}

const MAX_MEM_STREAM: usize = 256 * 1024 * 1024;

fn ms_read(alloc: std.mem.Allocator, args: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    const s = try getStream(args);
    const sz_arg = if (args.len > 1) args[1] else (kwGet(kw, "size") orelse Dynamic.initInt(-1));
    const total = s.buf.items.len;
    const start = @min(s.pos, total);
    const avail = total - start;
    var take = avail;
    if (!sz_arg.isNone()) {
        const n = sz_arg.toInt();
        if (n >= 0) {
            const clamped: usize = @intCast(@min(n, @as(i64, @intCast(std.math.maxInt(isize)))));
            take = @min(avail, clamped);
        }
    }
    const end = start + take;
    s.pos = end;
    return makeOut(alloc, s.is_bytes, s.buf.items[start..end]);
}

fn readLineInternal(s: *MemStream, limit: i64) []const u8 {
    const total = s.buf.items.len;
    const start = @min(s.pos, total);
    if (start >= total) return "";
    const avail = total - start;
    const max_take = if (limit >= 0) @min(avail, @as(usize, @intCast(@min(limit, @as(i64, @intCast(std.math.maxInt(isize))))))) else avail;
    const max_end = start + max_take;
    var i = start;
    while (i < max_end) : (i += 1) {
        if (s.buf.items[i] == '\n') { i += 1; break; }
    }
    s.pos = i;
    return s.buf.items[start..i];
}

fn ms_readline(alloc: std.mem.Allocator, args: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    const s = try getStream(args);
    const sz_arg = if (args.len > 1) args[1] else (kwGet(kw, "size") orelse Dynamic.initInt(-1));
    return makeOut(alloc, s.is_bytes, readLineInternal(s, if (sz_arg.isNone()) -1 else sz_arg.toInt()));
}

fn ms_readlines(alloc: std.mem.Allocator, args: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    const s = try getStream(args);
    const hint_arg = if (args.len > 1) args[1] else (kwGet(kw, "hint") orelse Dynamic.initInt(-1));
    const hint: i64 = if (hint_arg.isNone()) -1 else hint_arg.toInt();
    var list = std.ArrayList(Dynamic).empty;
    errdefer list.deinit(alloc);
    var count_bytes: i64 = 0;
    while (true) {
        const line = readLineInternal(s, -1);
        if (line.len == 0) break;
        try list.append(alloc, try makeOut(alloc, s.is_bytes, line));
        count_bytes +|= @as(i64, @intCast(@min(line.len, @as(usize, @intCast(std.math.maxInt(isize))))));
        if (hint > 0 and count_bytes >= hint) break;
    }
    return Dynamic.initList(list);
}

fn writeRaw(s: *MemStream, data: []const u8) !usize {
    if (data.len == 0) return 0;
    if (s.pos > MAX_MEM_STREAM or data.len > MAX_MEM_STREAM - s.pos) return error.OutOfMemory;
    if (s.pos > s.buf.items.len) {
        const gap = s.pos - s.buf.items.len;
        try s.buf.ensureTotalCapacity(s.alloc, s.pos + data.len);
        var z: usize = 0;
        while (z < gap) : (z += 1) try s.buf.append(s.alloc, 0);
    }
    const overlap = @min(data.len, s.buf.items.len - s.pos);
    if (overlap > 0) @memcpy(s.buf.items[s.pos .. s.pos + overlap], data[0..overlap]);
    if (data.len > overlap) try s.buf.appendSlice(s.alloc, data[overlap..]);
    s.pos += data.len;
    return data.len;
}

fn ms_write(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const s = try getStream(args);
    if (args.len < 2) return error.TypeError;
    if (s.is_bytes) {
        if (args[1].value != .bytes_type and args[1].value != .bytearray_type) return error.TypeError;
    } else if (args[1].value != .str_type) return error.TypeError;
    return Dynamic.initInt(@intCast(try writeRaw(s, toBytes(args[1]))));
}

fn ms_writelines(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const s = try getStream(args);
    if (args.len < 2) return error.TypeError;
    const n = args[1].len();
    var i: usize = 0;
    while (i < n) : (i += 1) _ = try writeRaw(s, toBytes(args[1].getItem(i)));
    return Dynamic.initNone();
}

fn ms_getvalue(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const s = try getStream(args);
    return makeOut(alloc, s.is_bytes, s.buf.items);
}
fn ms_getbuffer(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const s = try getStream(args);
    return makeOut(alloc, true, s.buf.items);
}

fn ms_seek(_: std.mem.Allocator, args: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    const s = try getStream(args);
    if (args.len < 2) return error.TypeError;
    const off = args[1].toInt();
    const whence = (if (args.len > 2) args[2] else (kwGet(kw, "whence") orelse Dynamic.initInt(0))).toInt();
    var new_pos: i64 = 0;
    if (whence == SEEK_SET) {
        if (off < 0) return error.ValueError;
        new_pos = off;
    } else if (whence == SEEK_CUR) {
        if (!s.is_bytes and off != 0) return error.UnsupportedOperation;
        const sum = std.math.add(i64, @as(i64, @intCast(s.pos)), off) catch return error.OverflowError;
        new_pos = @max(0, sum);
    } else if (whence == SEEK_END) {
        if (!s.is_bytes and off != 0) return error.UnsupportedOperation;
        const sum = std.math.add(i64, @as(i64, @intCast(s.buf.items.len)), off) catch return error.OverflowError;
        new_pos = @max(0, sum);
    } else return error.ValueError;
    if (new_pos > @as(i64, @intCast(MAX_MEM_STREAM))) return error.OverflowError;
    s.pos = @intCast(new_pos);
    return Dynamic.initInt(new_pos);
}

fn ms_tell(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const s = try getStream(args);
    return Dynamic.initInt(@intCast(s.pos));
}

fn ms_truncate(_: std.mem.Allocator, args: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    const s = try getStream(args);
    const sz_arg = if (args.len > 1) args[1] else (kwGet(kw, "size") orelse Dynamic.initNone());
    const target: usize = if (sz_arg.isNone()) s.pos else blk: {
        const v = sz_arg.toInt();
        if (v < 0) return error.ValueError;
        if (v > @as(i64, @intCast(std.math.maxInt(isize)))) return error.OverflowError;
        break :blk @intCast(v);
    };
    if (target < s.buf.items.len) s.buf.shrinkRetainingCapacity(target);
    return Dynamic.initInt(@intCast(target));
}

fn ms_flush(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { _ = try getStream(args); return Dynamic.initNone(); }

fn ms_close(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0 or args[0].value != .dict_type) return Dynamic.initNone();
    dset(args[0], "closed", Dynamic.initBool(true));
    if (args[0].value.dict_type.get(Dynamic.initStr("_ptr"))) |p| {
        if (p.value == .py_obj_type and p.value.py_obj_type != null) {
            const s: *MemStream = @ptrCast(@alignCast(p.value.py_obj_type.?));
            dset(args[0], "_ptr", Dynamic.initNone());
            if (!s.closed) { s.closed = true; s.buf.deinit(s.alloc); }
            s.alloc.destroy(s);
        }
    }
    return Dynamic.initNone();
}

fn ms_true(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { _ = try getStream(args); return Dynamic.initBool(true); }
fn ms_false(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { _ = try getStream(args); return Dynamic.initBool(false); }
fn ms_enter(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { _ = try getStream(args); return args[0]; }
fn ms_exit(alloc: std.mem.Allocator, args: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic { _ = try ms_close(alloc, args, kw); return Dynamic.initBool(false); }

fn makeMemStream(is_bytes: bool, init_slice: []const u8) !Dynamic {
    const c_alloc = std.heap.c_allocator;
    const s = try c_alloc.create(MemStream);
    errdefer c_alloc.destroy(s);
    s.* = .{ .buf = .empty, .pos = 0, .closed = false, .is_bytes = is_bytes, .alloc = c_alloc };
    errdefer s.buf.deinit(c_alloc);
    if (init_slice.len > 0) try s.buf.appendSlice(c_alloc, init_slice);

    const d = Dynamic.initDict(c_alloc);
    dset(d, "__bind_methods__", Dynamic.initBool(true));
    dset(d, "_ptr", Dynamic.initObject(s));
    dset(d, "closed", Dynamic.initBool(false));
    dsetFn(d, "read", ms_read);
    dsetFn(d, "readline", ms_readline);
    dsetFn(d, "readlines", ms_readlines);
    dsetFn(d, "write", ms_write);
    dsetFn(d, "writelines", ms_writelines);
    dsetFn(d, "getvalue", ms_getvalue);
    if (is_bytes) dsetFn(d, "getbuffer", ms_getbuffer);
    dsetFn(d, "seek", ms_seek);
    dsetFn(d, "tell", ms_tell);
    dsetFn(d, "truncate", ms_truncate);
    dsetFn(d, "flush", ms_flush);
    dsetFn(d, "close", ms_close);
    dsetFn(d, "readable", ms_true);
    dsetFn(d, "writable", ms_true);
    dsetFn(d, "seekable", ms_true);
    dsetFn(d, "isatty", ms_false);
    dsetFn(d, "__enter__", ms_enter);
    dsetFn(d, "__exit__", ms_exit);
    return d;
}

fn fn_StringIO(_: std.mem.Allocator, args: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    const v = if (args.len > 0) args[0] else (kwGet(kw, "initial_value") orelse Dynamic.initStr(""));
    if (!v.isNone() and v.value != .str_type) return error.TypeError;
    return makeMemStream(false, if (v.isNone()) "" else v.value.str_type);
}

fn fn_BytesIO(_: std.mem.Allocator, args: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    const v = if (args.len > 0) args[0] else (kwGet(kw, "initial_bytes") orelse Dynamic{ .value = .{ .bytes_type = "" } });
    if (!v.isNone() and v.value != .bytes_type and v.value != .bytearray_type and v.value != .str_type) return error.TypeError;
    return makeMemStream(true, if (v.isNone()) "" else toBytes(v));
}

fn wrapDelegate(alloc: std.mem.Allocator, self: Dynamic, method: []const u8, call_args: []const Dynamic, is_text: bool) !Dynamic {
    const inner = self.value.dict_type.get(Dynamic.initStr("raw")) orelse self.value.dict_type.get(Dynamic.initStr("buffer")) orelse return error.ValueError;
    const res = try inner.builtin_getattr(method).builtin_call(alloc, call_args, null);
    if (is_text and res.value == .bytes_type) return Dynamic.initStr(res.value.bytes_type);
    return res;
}

fn wr_read(alloc: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len == 0 or a[0].value != .dict_type) return error.TypeError;
    return wrapDelegate(alloc, a[0], "read", if (a.len > 1) a[1..] else &.{}, (a[0].value.dict_type.get(Dynamic.initStr("_text")) orelse Dynamic.initBool(false)).toBool());
}
fn wr_readline(alloc: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len == 0 or a[0].value != .dict_type) return error.TypeError;
    return wrapDelegate(alloc, a[0], "readline", if (a.len > 1) a[1..] else &.{}, (a[0].value.dict_type.get(Dynamic.initStr("_text")) orelse Dynamic.initBool(false)).toBool());
}
fn wr_write(alloc: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 2 or a[0].value != .dict_type) return error.TypeError;
    const is_t = (a[0].value.dict_type.get(Dynamic.initStr("_text")) orelse Dynamic.initBool(false)).toBool();
    const payload = if (is_t and a[1].value == .str_type) Dynamic{ .value = .{ .bytes_type = a[1].value.str_type } } else a[1];
    return wrapDelegate(alloc, a[0], "write", &[_]Dynamic{payload}, false);
}
fn wr_seek(alloc: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0 or a[0].value != .dict_type) return error.TypeError; return wrapDelegate(alloc, a[0], "seek", if (a.len > 1) a[1..] else &.{}, false); }
fn wr_tell(alloc: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0 or a[0].value != .dict_type) return error.TypeError; return wrapDelegate(alloc, a[0], "tell", &.{}, false); }
fn wr_flush(alloc: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0 or a[0].value != .dict_type) return error.TypeError; return wrapDelegate(alloc, a[0], "flush", &.{}, false); }
fn wr_close(alloc: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0 or a[0].value != .dict_type) return error.TypeError; dset(a[0], "closed", Dynamic.initBool(true)); return wrapDelegate(alloc, a[0], "close", &.{}, false); }
fn wr_detach(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0 or a[0].value != .dict_type) return error.TypeError; return a[0].value.dict_type.get(Dynamic.initStr("buffer")) orelse a[0].value.dict_type.get(Dynamic.initStr("raw")) orelse Dynamic.initNone(); }
fn wr_enter(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return a[0]; }
fn wr_exit(alloc: std.mem.Allocator, a: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic { _ = try wr_close(alloc, a, kw); return Dynamic.initBool(false); }

fn makeWrapper(raw: Dynamic, is_text: bool, enc: []const u8) Dynamic {
    const d = Dynamic.initDict(std.heap.c_allocator);
    dset(d, "__bind_methods__", Dynamic.initBool(true));
    dset(d, if (is_text) "buffer" else "raw", raw);
    dset(d, "_text", Dynamic.initBool(is_text));
    dset(d, "closed", Dynamic.initBool(false));
    if (is_text) dset(d, "encoding", Dynamic.initStr(enc));
    dsetFn(d, "read", wr_read);
    dsetFn(d, "readline", wr_readline);
    dsetFn(d, "write", wr_write);
    dsetFn(d, "seek", wr_seek);
    dsetFn(d, "tell", wr_tell);
    dsetFn(d, "flush", wr_flush);
    dsetFn(d, "close", wr_close);
    dsetFn(d, "detach", wr_detach);
    dsetFn(d, "__enter__", wr_enter);
    dsetFn(d, "__exit__", wr_exit);
    return d;
}

fn fn_Buffered(_: std.mem.Allocator, a: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    return makeWrapper(if (a.len > 0) a[0] else (kwGet(kw, "raw") orelse return error.TypeError), false, "");
}
fn fn_TextIOWrapper(_: std.mem.Allocator, a: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    const buf = if (a.len > 0) a[0] else (kwGet(kw, "buffer") orelse return error.TypeError);
    const enc_d = if (a.len > 1) a[1] else (kwGet(kw, "encoding") orelse Dynamic.initStr("utf-8"));
    return makeWrapper(buf, true, if (enc_d.value == .str_type) enc_d.value.str_type else "utf-8");
}
fn fn_BaseInit(alloc: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const d = Dynamic.initDict(alloc);
    dset(d, "__bind_methods__", Dynamic.initBool(true));
    dset(d, "closed", Dynamic.initBool(false));
    return d;
}
fn fn_UnsupportedOperation(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return error.UnsupportedOperation; }
fn fn_open(alloc: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.builtin_open(alloc, a); }

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "DEFAULT_BUFFER_SIZE")) return Dynamic.initInt(DEFAULT_BUFFER_SIZE);
    if (std.mem.eql(u8, attr, "SEEK_SET")) return Dynamic.initInt(SEEK_SET);
    if (std.mem.eql(u8, attr, "SEEK_CUR")) return Dynamic.initInt(SEEK_CUR);
    if (std.mem.eql(u8, attr, "SEEK_END")) return Dynamic.initInt(SEEK_END);
    if (std.mem.eql(u8, attr, "StringIO")) return mkFn(fn_StringIO);
    if (std.mem.eql(u8, attr, "BytesIO")) return mkFn(fn_BytesIO);
    if (std.mem.eql(u8, attr, "BufferedReader") or std.mem.eql(u8, attr, "BufferedWriter")) return mkFn(fn_Buffered);
    if (std.mem.eql(u8, attr, "TextIOWrapper")) return mkFn(fn_TextIOWrapper);
    if (std.mem.eql(u8, attr, "IOBase") or std.mem.eql(u8, attr, "RawIOBase") or
        std.mem.eql(u8, attr, "BufferedIOBase") or std.mem.eql(u8, attr, "TextIOBase")) return mkFn(fn_BaseInit);
    if (std.mem.eql(u8, attr, "UnsupportedOperation")) return mkFn(fn_UnsupportedOperation);
    if (std.mem.eql(u8, attr, "open")) return mkFn(fn_open);
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
