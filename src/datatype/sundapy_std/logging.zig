const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

pub const CRITICAL: i64 = 50; pub const FATAL: i64 = 50; pub const ERROR: i64 = 40;
pub const WARNING: i64 = 30; pub const WARN: i64 = 30; pub const INFO: i64 = 20;
pub const DEBUG: i64 = 10; pub const NOTSET: i64 = 0;

const sync = @import("datatype/dynamic/sync.zig");
var reg_mtx: sync.Mutex = .{};
var loggers_map: ?std.StringHashMap(Dynamic) = null;
var global_disable_lvl: i64 = 0;

const FnSlice = *const fn (std.mem.Allocator, []const Dynamic, ?Dynamic) anyerror!Dynamic;
fn lockReg() void { reg_mtx.lock(); }
inline fn unlockReg() void { reg_mtx.unlock(); }
inline fn dget(d: Dynamic, k: []const u8) ?Dynamic { return if (d.value == .dict_type) d.value.dict_type.get(Dynamic.initStr(k)) else null; }
inline fn dset(d: Dynamic, k: []const u8, v: Dynamic) void { d.dictSet(Dynamic.initStr(k), v) catch {}; }
inline fn dsetFn(d: Dynamic, k: []const u8, f: FnSlice) void { d.dictSet(Dynamic.initStr(k), Dynamic{ .value = .{ .func_type_slice = f } }) catch {}; }
inline fn mkFn(f: FnSlice) Dynamic { return Dynamic{ .value = .{ .func_type_slice = f } }; }
inline fn kwGet(kw: ?Dynamic, k: []const u8) ?Dynamic { return if (kw) |d| dget(d, k) else null; }
inline fn toStr(d: Dynamic) []const u8 { return if (d.value == .str_type) d.value.str_type else ""; }
fn writeStderr(msg: []const u8) void { var th = std.Io.Threaded.init(std.heap.c_allocator, .{}); defer th.deinit(); std.Io.File.stderr().writeStreamingAll(th.io(), msg) catch {}; }
fn fileWrite(path: []const u8, msg: ?[]const u8) void {
    if (path.len == 0 or std.mem.indexOfScalar(u8, path, 0) != null) return;
    var th = std.Io.Threaded.init(std.heap.c_allocator, .{}); defer th.deinit(); const io = th.io();
    const f = std.Io.Dir.cwd().createFile(io, path, .{ .truncate = msg == null }) catch return; defer f.close(io);
    if (msg) |m| f.writePositionalAll(io, m, f.length(io) catch 0) catch {};
}

fn parseLevel(d: Dynamic) i64 {
    if (d.value == .str_type) {
        const s = d.value.str_type;
        if (std.ascii.eqlIgnoreCase(s, "DEBUG")) return DEBUG;
        if (std.ascii.eqlIgnoreCase(s, "INFO")) return INFO;
        if (std.ascii.eqlIgnoreCase(s, "WARNING") or std.ascii.eqlIgnoreCase(s, "WARN")) return WARNING;
        if (std.ascii.eqlIgnoreCase(s, "ERROR")) return ERROR;
        if (std.ascii.eqlIgnoreCase(s, "CRITICAL") or std.ascii.eqlIgnoreCase(s, "FATAL")) return CRITICAL;
        if (std.ascii.eqlIgnoreCase(s, "NOTSET")) return NOTSET;
    }
    return d.toInt();
}

fn levelToName(lvl: i64) []const u8 {
    return if (lvl >= CRITICAL) "CRITICAL" else if (lvl >= ERROR) "ERROR" else if (lvl >= WARNING) "WARNING" else if (lvl >= INFO) "INFO" else if (lvl >= DEBUG) "DEBUG" else "NOTSET";
}

fn percentFormat(alloc: std.mem.Allocator, tmpl: []const u8, fmt_args: []const Dynamic) ![]const u8 {
    if (fmt_args.len == 0) return alloc.dupe(u8, tmpl);
    var out = std.ArrayList(u8).empty;
    var i: usize = 0;
    var ai: usize = 0;
    while (i < tmpl.len) {
        if (tmpl[i] == '%' and i + 1 < tmpl.len) {
            const spec = tmpl[i + 1];
            if (spec == '%') { try out.append(alloc, '%'); i += 2; continue; }
            if (ai < fmt_args.len) {
                const arg = fmt_args[ai];
                ai += 1;
                if (spec == 'd' or spec == 'i') try out.appendSlice(alloc, try std.fmt.allocPrint(alloc, "{d}", .{arg.toInt()}))
                else if (spec == 'f') try out.appendSlice(alloc, try std.fmt.allocPrint(alloc, "{d}", .{arg.toFloat()}))
                else if (spec == 'r') try out.appendSlice(alloc, arg.builtin_repr(alloc).value.str_type)
                else try out.appendSlice(alloc, arg.builtin_str(alloc).value.str_type);
                i += 2;
                continue;
            }
        }
        try out.append(alloc, tmpl[i]);
        i += 1;
    }
    return out.toOwnedSlice(alloc);
}

fn lr_getMessage(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    return if (a.len > 0) (dget(a[0], "message") orelse Dynamic.initStr("")) else Dynamic.initStr("");
}

fn fn_LogRecord(alloc: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const c_alloc = std.heap.c_allocator;
    const name = if (a.len > 0) a[0] else Dynamic.initStr("root");
    const lvl = if (a.len > 1) parseLevel(a[1]) else INFO;
    const path = if (a.len > 2) a[2] else Dynamic.initStr("");
    const line = if (a.len > 3) a[3] else Dynamic.initInt(0);
    const msg_d = if (a.len > 4) a[4] else Dynamic.initStr("");
    const fargs_d = if (a.len > 5) a[5] else Dynamic.initNone();

    var fslice: []const Dynamic = &.{};
    if (fargs_d.value == .list_type) fslice = fargs_d.value.list_type.items.items
    else if (fargs_d.value == .tuple_type) fslice = fargs_d.value.tuple_type.items;
    const formatted = try percentFormat(c_alloc, msg_d.builtin_str(alloc).value.str_type, fslice);

    const rec = Dynamic.initDict(c_alloc);
    dset(rec, "__bind_methods__", Dynamic.initBool(true));
    dset(rec, "name", name); dset(rec, "levelno", Dynamic.initInt(lvl));
    dset(rec, "levelname", Dynamic.initStr(levelToName(lvl))); dset(rec, "pathname", path);
    dset(rec, "lineno", line); dset(rec, "msg", msg_d); dset(rec, "args", fargs_d);
    dset(rec, "message", Dynamic.initStr(formatted)); dsetFn(rec, "getMessage", lr_getMessage);
    return rec;
}

fn formatRecordStr(alloc: std.mem.Allocator, fmt: []const u8, rec: Dynamic) ![]const u8 {
    var out = std.ArrayList(u8).empty;
    var i: usize = 0;
    while (i < fmt.len) {
        if (fmt[i] == '%' and i + 1 < fmt.len and fmt[i + 1] == '(') {
            if (std.mem.indexOfScalarPos(u8, fmt, i + 2, ')')) |close_idx| if (close_idx + 1 < fmt.len) {
                const v = dget(rec, fmt[i + 2 .. close_idx]) orelse Dynamic.initStr("");
                try out.appendSlice(alloc, v.builtin_str(alloc).value.str_type);
                i = close_idx + 2;
                continue;
            };
        }
        try out.append(alloc, fmt[i]);
        i += 1;
    }
    return out.toOwnedSlice(alloc);
}

fn fmt_format(alloc: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 2) return Dynamic.initStr("");
    const f = toStr(dget(a[0], "_fmt") orelse Dynamic.initStr("%(levelname)s:%(name)s:%(message)s"));
    return Dynamic.initStr(try formatRecordStr(alloc, f, a[1]));
}

fn fn_Formatter(_: std.mem.Allocator, a: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    const d = Dynamic.initDict(std.heap.c_allocator);
    dset(d, "__bind_methods__", Dynamic.initBool(true));
    dset(d, "_fmt", if (a.len > 0 and !a[0].isNone()) a[0] else (kwGet(kw, "fmt") orelse Dynamic.initStr("%(levelname)s:%(name)s:%(message)s")));
    dsetFn(d, "format", fmt_format);
    return d;
}

fn hd_setLevel(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len > 1) dset(a[0], "level", Dynamic.initInt(parseLevel(a[1]))); return Dynamic.initNone(); }
fn hd_setFormatter(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len > 1) dset(a[0], "formatter", a[1]); return Dynamic.initNone(); }
fn hd_noop(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initNone(); }

fn hd_format(alloc: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 2) return Dynamic.initStr("");
    const fm = dget(a[0], "formatter") orelse Dynamic.initNone();
    if (!fm.isNone()) return fm.builtin_getattr("format").builtin_call(alloc, &[_]Dynamic{a[1]}, null);
    return Dynamic.initStr(try formatRecordStr(alloc, "%(levelname)s:%(name)s:%(message)s", a[1]));
}
fn hd_handle(alloc: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 2) return Dynamic.initBool(false);
    if ((a[1].value.dict_type.get(Dynamic.initStr("levelno")) orelse Dynamic.initInt(0)).toInt() >= (a[0].value.dict_type.get(Dynamic.initStr("level")) orelse Dynamic.initInt(0)).toInt()) {
        _ = try a[0].builtin_getattr("emit").builtin_call(alloc, &[_]Dynamic{a[1]}, null);
        return Dynamic.initBool(true);
    }
    return Dynamic.initBool(false);
}

fn sh_emit(alloc: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 2) return Dynamic.initNone();
    const line = try std.fmt.allocPrint(alloc, "{s}\n", .{toStr(try hd_format(alloc, a, null))});
    const stream = dget(a[0], "stream") orelse Dynamic.initNone();
    if (!stream.isNone()) _ = try stream.builtin_getattr("write").builtin_call(alloc, &[_]Dynamic{Dynamic.initStr(line)}, null) else writeStderr(line);
    return Dynamic.initNone();
}

fn fh_emit(alloc: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 2) return Dynamic.initNone();
    const line = try std.fmt.allocPrint(alloc, "{s}\n", .{toStr(try hd_format(alloc, a, null))});
    fileWrite(toStr(dget(a[0], "baseFilename") orelse Dynamic.initStr("")), line);
    return Dynamic.initNone();
}

fn makeBaseHandler(lvl: i64) Dynamic {
    const d = Dynamic.initDict(std.heap.c_allocator);
    dset(d, "__bind_methods__", Dynamic.initBool(true));
    dset(d, "level", Dynamic.initInt(lvl));
    dset(d, "formatter", Dynamic.initNone());
    for ([_]struct { []const u8, FnSlice }{
        .{ "setLevel", hd_setLevel }, .{ "setFormatter", hd_setFormatter }, .{ "format", hd_format },
        .{ "handle", hd_handle }, .{ "emit", hd_noop }, .{ "flush", hd_noop }, .{ "close", hd_noop },
    }) |p| dsetFn(d, p[0], p[1]);
    return d;
}

fn fn_Handler(_: std.mem.Allocator, a: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    return makeBaseHandler(if (a.len > 0) parseLevel(a[0]) else if (kwGet(kw, "level")) |l| parseLevel(l) else NOTSET);
}
fn fn_NullHandler(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return makeBaseHandler(NOTSET); }
fn fn_StreamHandler(_: std.mem.Allocator, a: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    const d = makeBaseHandler(NOTSET);
    dset(d, "stream", if (a.len > 0) a[0] else (kwGet(kw, "stream") orelse Dynamic.initNone()));
    dsetFn(d, "emit", sh_emit);
    return d;
}
fn fn_FileHandler(_: std.mem.Allocator, a: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    if (a.len == 0) return error.TypeError;
    const d = makeBaseHandler(NOTSET);
    const fname = toStr(a[0]);
    const mode = toStr(if (a.len > 1) a[1] else (kwGet(kw, "mode") orelse Dynamic.initStr("a")));
    dset(d, "baseFilename", a[0]);
    dset(d, "mode", Dynamic.initStr(mode));
    if (std.mem.indexOfScalar(u8, mode, 'w') != null) fileWrite(fname, null);
    dsetFn(d, "emit", fh_emit);
    return d;
}

fn ensureMap() *std.StringHashMap(Dynamic) {
    if (loggers_map == null) loggers_map = std.StringHashMap(Dynamic).init(std.heap.c_allocator);
    return &loggers_map.?;
}

fn effectiveLevelUnlocked(self: Dynamic) i64 {
    const own = (dget(self, "level") orelse Dynamic.initInt(0)).toInt();
    if (own != NOTSET) return own;
    const name = toStr(dget(self, "name") orelse Dynamic.initStr("root"));
    if (std.mem.eql(u8, name, "root")) return WARNING;
    const map = ensureMap();
    var cur = name;
    while (std.mem.lastIndexOfScalar(u8, cur, '.')) |dot| {
        cur = cur[0..dot];
        if (map.get(cur)) |p| {
            const pl = (dget(p, "level") orelse Dynamic.initInt(0)).toInt();
            if (pl != NOTSET) return pl;
        }
    }
    if (map.get("root")) |r| {
        const rl = (dget(r, "level") orelse Dynamic.initInt(WARNING)).toInt();
        if (rl != NOTSET) return rl;
    }
    return WARNING;
}

fn lg_setLevel(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len > 1) dset(a[0], "level", Dynamic.initInt(parseLevel(a[1]))); return Dynamic.initNone(); }
fn lg_getEffectiveLevel(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return Dynamic.initInt(WARNING); lockReg(); defer unlockReg(); return Dynamic.initInt(effectiveLevelUnlocked(a[0])); }
fn lg_isEnabledFor(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 2 or (dget(a[0], "disabled") orelse Dynamic.initBool(false)).toBool()) return Dynamic.initBool(false);
    const lvl = parseLevel(a[1]);
    lockReg(); defer unlockReg();
    return Dynamic.initBool(lvl > global_disable_lvl and lvl >= effectiveLevelUnlocked(a[0]));
}
fn lg_addHandler(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 2) return Dynamic.initNone();
    const hd = dget(a[0], "handlers") orelse return Dynamic.initNone();
    if (hd.value != .list_type) return Dynamic.initNone();
    var h = hd.value.list_type;
    for (h.items.items) |ex| if (ex.value == .dict_type and a[1].value == .dict_type and ex.value.dict_type.map == a[1].value.dict_type.map) return Dynamic.initNone();
    try h.items.append(std.heap.c_allocator, a[1]);
    dset(a[0], "handlers", Dynamic{ .value = .{ .list_type = h } });
    return Dynamic.initNone();
}
fn lg_removeHandler(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 2) return Dynamic.initNone();
    const hd = dget(a[0], "handlers") orelse return Dynamic.initNone();
    if (hd.value != .list_type) return Dynamic.initNone();
    var h = hd.value.list_type;
    var i: usize = 0;
    while (i < h.items.items.len) {
        const ex = h.items.items[i];
        if (ex.value == .dict_type and a[1].value == .dict_type and ex.value.dict_type.map == a[1].value.dict_type.map) _ = h.items.orderedRemove(i) else i += 1;
    }
    dset(a[0], "handlers", Dynamic{ .value = .{ .list_type = h } });
    return Dynamic.initNone();
}
fn lg_hasHandlers(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len == 0) return Dynamic.initBool(false);
    lockReg(); defer unlockReg();
    const map = ensureMap();
    var cur_opt: ?Dynamic = a[0];
    while (cur_opt) |cur| {
        if (dget(cur, "handlers")) |hs| if (hs.len() > 0) return Dynamic.initBool(true);
        if (!(dget(cur, "propagate") orelse Dynamic.initBool(true)).toBool()) break;
        const nm = toStr(dget(cur, "name") orelse Dynamic.initStr("root"));
        if (std.mem.eql(u8, nm, "root")) break;
        cur_opt = if (std.mem.lastIndexOfScalar(u8, nm, '.')) |dot| (map.get(nm[0..dot]) orelse map.get("root")) else map.get("root");
    }
    return Dynamic.initBool(false);
}

fn dispatchLog(alloc: std.mem.Allocator, logger: Dynamic, lvl: i64, msg: Dynamic, fargs: []const Dynamic) !void {
    if (!(try lg_isEnabledFor(alloc, &[_]Dynamic{ logger, Dynamic.initInt(lvl) }, null)).toBool()) return;
    const rec = try fn_LogRecord(alloc, &[_]Dynamic{
        dget(logger, "name") orelse Dynamic.initStr("root"),
        Dynamic.initInt(lvl), Dynamic.initStr(""), Dynamic.initInt(0), msg, Dynamic.initTuple(alloc, fargs),
    }, null);

    var chain = std.ArrayList(Dynamic).empty;
    defer chain.deinit(alloc);
    {
        lockReg(); defer unlockReg();
        const map = ensureMap();
        var cur_opt: ?Dynamic = logger;
        while (cur_opt) |cur| {
            try chain.append(alloc, cur);
            if (!(dget(cur, "propagate") orelse Dynamic.initBool(true)).toBool()) break;
            const nm = toStr(dget(cur, "name") orelse Dynamic.initStr("root"));
            if (std.mem.eql(u8, nm, "root")) break;
            var next_p: ?Dynamic = null;
            var search = nm;
            while (std.mem.lastIndexOfScalar(u8, search, '.')) |dot| {
                search = search[0..dot];
                if (map.get(search)) |found| { next_p = found; break; }
            }
            cur_opt = next_p orelse map.get("root");
        }
    }
    var found_h = false;
    for (chain.items) |lg| if (dget(lg, "handlers")) |hd| if (hd.value == .list_type) for (hd.value.list_type.items.items) |h| {
        found_h = true;
        _ = try h.builtin_getattr("handle").builtin_call(alloc, &[_]Dynamic{rec}, null);
    };
    if (!found_h and lvl >= WARNING) {
        const line = try std.fmt.allocPrint(alloc, "{s}\n", .{toStr(dget(rec, "message") orelse Dynamic.initStr(""))});
        writeStderr(line);
    }
}

fn lgMethod(comptime lvl: i64) FnSlice {
    return struct { fn f(alloc: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len > 1) try dispatchLog(alloc, a[0], lvl, a[1], a[2..]); return Dynamic.initNone(); } }.f;
}
fn lg_log(alloc: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len > 2) try dispatchLog(alloc, a[0], parseLevel(a[1]), a[2], a[3..]); return Dynamic.initNone(); }

fn makeLoggerObj(name: []const u8, lvl: i64) Dynamic {
    const d = Dynamic.initDict(std.heap.c_allocator);
    dset(d, "__bind_methods__", Dynamic.initBool(true));
    dset(d, "name", Dynamic.initStr(name)); dset(d, "level", Dynamic.initInt(lvl));
    dset(d, "handlers", Dynamic.initList(std.ArrayList(Dynamic).empty));
    dset(d, "propagate", Dynamic.initBool(true)); dset(d, "disabled", Dynamic.initBool(false));
    for ([_]struct { []const u8, FnSlice }{
        .{ "setLevel", lg_setLevel }, .{ "getEffectiveLevel", lg_getEffectiveLevel }, .{ "isEnabledFor", lg_isEnabledFor },
        .{ "addHandler", lg_addHandler }, .{ "removeHandler", lg_removeHandler }, .{ "hasHandlers", lg_hasHandlers },
        .{ "debug", lgMethod(DEBUG) }, .{ "info", lgMethod(INFO) }, .{ "warning", lgMethod(WARNING) }, .{ "warn", lgMethod(WARNING) },
        .{ "error", lgMethod(ERROR) }, .{ "exception", lgMethod(ERROR) }, .{ "critical", lgMethod(CRITICAL) }, .{ "log", lg_log },
    }) |p| dsetFn(d, p[0], p[1]);
    return d;
}

fn getOrCreateLogger(raw_name: []const u8) Dynamic {
    const name = if (raw_name.len == 0) "root" else raw_name;
    lockReg(); defer unlockReg();
    const map = ensureMap();
    if (map.get(name)) |existing| return existing;
    const key = std.heap.c_allocator.dupe(u8, name) catch name;
    const is_root = std.mem.eql(u8, key, "root");
    if (!is_root and !map.contains("root")) map.put("root", makeLoggerObj("root", WARNING)) catch {};
    const lg = makeLoggerObj(key, if (is_root) WARNING else NOTSET);
    map.put(key, lg) catch {};
    return lg;
}

fn fn_getLogger(_: std.mem.Allocator, a: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    const nd = if (a.len > 0) a[0] else (kwGet(kw, "name") orelse Dynamic.initStr("root"));
    return getOrCreateLogger(if (nd.isNone()) "root" else toStr(nd));
}

fn fn_basicConfig(alloc: std.mem.Allocator, _: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    const root = getOrCreateLogger("root");
    if ((kwGet(kw, "force") orelse Dynamic.initBool(false)).toBool()) dset(root, "handlers", Dynamic.initList(std.ArrayList(Dynamic).empty));
    const root_hs = dget(root, "handlers") orelse Dynamic.initNone();
    if (root_hs.len() == 0) {
        const fm = try fn_Formatter(alloc, &[_]Dynamic{kwGet(kw, "format") orelse Dynamic.initStr("%(levelname)s:%(name)s:%(message)s")}, null);
        if (kwGet(kw, "handlers")) |hs| {
            var i: usize = 0;
            while (i < hs.len()) : (i += 1) {
                const h = hs.getItem(i);
                if ((dget(h, "formatter") orelse Dynamic.initNone()).isNone()) dset(h, "formatter", fm);
                _ = try lg_addHandler(alloc, &[_]Dynamic{ root, h }, null);
            }
        } else {
            const h = if (kwGet(kw, "filename")) |fn_d| try fn_FileHandler(alloc, &[_]Dynamic{ fn_d, kwGet(kw, "filemode") orelse Dynamic.initStr("a") }, null)
            else try fn_StreamHandler(alloc, &[_]Dynamic{kwGet(kw, "stream") orelse Dynamic.initNone()}, null);
            dset(h, "formatter", fm);
            _ = try lg_addHandler(alloc, &[_]Dynamic{ root, h }, null);
        }
        if (kwGet(kw, "level")) |lv| dset(root, "level", Dynamic.initInt(parseLevel(lv)));
    }
    return Dynamic.initNone();
}

fn rootLog(alloc: std.mem.Allocator, lvl: i64, a: []const Dynamic) !Dynamic {
    const root = getOrCreateLogger("root");
    if ((dget(root, "handlers") orelse Dynamic.initNone()).len() == 0) _ = try fn_basicConfig(alloc, &.{}, null);
    if (a.len > 0) try dispatchLog(alloc, root, lvl, a[0], a[1..]);
    return Dynamic.initNone();
}
fn rootFn(comptime lvl: i64) FnSlice {
    return struct { fn f(alloc: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return rootLog(alloc, lvl, a); } }.f;
}
fn fn_r_log(alloc: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return if (a.len < 2) Dynamic.initNone() else rootLog(alloc, parseLevel(a[0]), a[1..]); }
fn fn_disable(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { lockReg(); defer unlockReg(); global_disable_lvl = if (a.len > 0) parseLevel(a[0]) else CRITICAL; return Dynamic.initNone(); }

pub fn builtin_getattr(attr: []const u8) Dynamic {
    for ([_]struct { []const u8, i64 }{ .{ "DEBUG", DEBUG }, .{ "INFO", INFO }, .{ "WARNING", WARNING }, .{ "WARN", WARN }, .{ "ERROR", ERROR }, .{ "CRITICAL", CRITICAL }, .{ "FATAL", FATAL }, .{ "NOTSET", NOTSET } }) |c| if (std.mem.eql(u8, attr, c[0])) return Dynamic.initInt(c[1]);
    for ([_]struct { []const u8, FnSlice }{
        .{ "getLogger", fn_getLogger }, .{ "basicConfig", fn_basicConfig }, .{ "Handler", fn_Handler }, .{ "StreamHandler", fn_StreamHandler },
        .{ "FileHandler", fn_FileHandler }, .{ "NullHandler", fn_NullHandler }, .{ "Formatter", fn_Formatter }, .{ "LogRecord", fn_LogRecord },
        .{ "debug", rootFn(DEBUG) }, .{ "info", rootFn(INFO) }, .{ "warning", rootFn(WARNING) }, .{ "warn", rootFn(WARNING) },
        .{ "error", rootFn(ERROR) }, .{ "exception", rootFn(ERROR) }, .{ "critical", rootFn(CRITICAL) }, .{ "log", fn_r_log }, .{ "disable", fn_disable },
    }) |p| if (std.mem.eql(u8, attr, p[0])) return mkFn(p[1]);
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
