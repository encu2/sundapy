const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

const FnSlice = *const fn (std.mem.Allocator, []const Dynamic, ?Dynamic) anyerror!Dynamic;
inline fn dget(d: Dynamic, k: []const u8) ?Dynamic { return if (d.value == .dict_type) d.value.dict_type.get(Dynamic.initStr(k)) else null; }
inline fn dset(d: Dynamic, k: []const u8, v: Dynamic) void { d.dictSet(Dynamic.initStr(k), v) catch {}; }
inline fn dsetFn(d: Dynamic, k: []const u8, f: FnSlice) void { d.dictSet(Dynamic.initStr(k), Dynamic{ .value = .{ .func_type_slice = f } }) catch {}; }
inline fn mkFn(f: FnSlice) Dynamic { return Dynamic{ .value = .{ .func_type_slice = f } }; }
inline fn kwGet(kw: ?Dynamic, k: []const u8) ?Dynamic { return if (kw) |d| dget(d, k) else null; }
inline fn toStr(d: Dynamic) []const u8 { return if (d.value == .str_type) d.value.str_type else ""; }
inline fn isInternalKey(k: []const u8) bool { return k.len > 0 and k[0] == '_'; }

fn ns_repr(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0 or args[0].value != .dict_type) return Dynamic.initStr("Namespace()");
    var keys = std.ArrayList([]const u8).empty; defer keys.deinit(alloc);
    {
        args[0].value.dict_type.lock(); defer args[0].value.dict_type.unlock();
        var it = args[0].value.dict_type.map.iterator();
        while (it.next()) |e| if (e.value_ptr.key.value == .str_type and !isInternalKey(e.value_ptr.key.value.str_type)) try keys.append(alloc, e.value_ptr.key.value.str_type);
    }
    std.mem.sort([]const u8, keys.items, {}, struct { fn lt(_: void, a: []const u8, b: []const u8) bool { return std.mem.lessThan(u8, a, b); } }.lt);
    var out = std.ArrayList(u8).empty; try out.appendSlice(alloc, "Namespace(");
    for (keys.items, 0..) |k, idx| {
        if (idx > 0) try out.appendSlice(alloc, ", ");
        try out.appendSlice(alloc, k); try out.append(alloc, '=');
        try out.appendSlice(alloc, toStr((dget(args[0], k) orelse Dynamic.initNone()).builtin_repr(alloc)));
    }
    try out.append(alloc, ')'); return Dynamic.initStr(try out.toOwnedSlice(alloc));
}

fn ns_eq(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 2 or args[0].value != .dict_type or args[1].value != .dict_type) return Dynamic.initBool(false);
    const a = args[0].value.dict_type; const b = args[1].value.dict_type;
    if (a.lock_state == b.lock_state) return Dynamic.initBool(true);
    const f_d = if (@intFromPtr(a.lock_state) < @intFromPtr(b.lock_state)) a else b;
    const s_d = if (@intFromPtr(a.lock_state) < @intFromPtr(b.lock_state)) b else a;
    f_d.lock(); defer f_d.unlock(); s_d.lock(); defer s_d.unlock();
    var ca: usize = 0; var it_a = a.map.iterator();
    while (it_a.next()) |e| if (e.value_ptr.key.value == .str_type and !isInternalKey(e.value_ptr.key.value.str_type)) {
        ca += 1;
        const bv = b.getNoLock(e.value_ptr.key) orelse return Dynamic.initBool(false);
        if (!e.value_ptr.value.eq(bv).toBool()) return Dynamic.initBool(false);
    };
    var cb: usize = 0; var it_b = b.map.iterator();
    while (it_b.next()) |e| if (e.value_ptr.key.value == .str_type and !isInternalKey(e.value_ptr.key.value.str_type)) { cb += 1; };
    return Dynamic.initBool(ca == cb);
}

fn ns_contains(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 2 or args[0].value != .dict_type) return Dynamic.initBool(false);
    if (args[1].value == .str_type and isInternalKey(args[1].value.str_type)) return Dynamic.initBool(false);
    return Dynamic.initBool(args[0].value.dict_type.get(args[1]) != null);
}

fn makeNamespace(alloc: std.mem.Allocator) Dynamic {
    const ns = Dynamic.initDict(alloc); dset(ns, "__bind_methods__", Dynamic.initBool(true));
    for ([_]struct { []const u8, FnSlice }{ .{ "__repr__", ns_repr }, .{ "__str__", ns_repr }, .{ "__eq__", ns_eq }, .{ "__contains__", ns_contains } }) |p| dsetFn(ns, p[0], p[1]);
    return ns;
}

fn fn_Namespace(alloc: std.mem.Allocator, args: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    const ns = makeNamespace(alloc);
    if (args.len > 0 and args[0].value == .dict_type) {
        args[0].value.dict_type.lock(); defer args[0].value.dict_type.unlock();
        var it = args[0].value.dict_type.map.iterator();
        while (it.next()) |e| dset(ns, toStr(e.value_ptr.key), e.value_ptr.value);
    }
    if (kw) |k| if (k.value == .dict_type) {
        k.value.dict_type.lock(); defer k.value.dict_type.unlock();
        var it = k.value.dict_type.map.iterator();
        while (it.next()) |e| dset(ns, toStr(e.value_ptr.key), e.value_ptr.value);
    };
    return ns;
}

fn cleanDest(alloc: std.mem.Allocator, raw: []const u8) ![]const u8 {
    const out = try alloc.dupe(u8, std.mem.trimStart(u8, raw, "-"));
    for (out) |*c| if (c.* == '-') { c.* = '_'; };
    return out;
}

fn convertValue(alloc: std.mem.Allocator, spec: Dynamic, raw: []const u8) !Dynamic {
    const t = dget(spec, "type") orelse Dynamic.initNone();
    var val = Dynamic.initStr(raw);
    if (!t.isNone()) {
        if (t.value == .str_type) {
            const ts = t.value.str_type;
            if (std.mem.eql(u8, ts, "int")) val = Dynamic.initInt(std.fmt.parseInt(i64, std.mem.trim(u8, raw, " \t\r\n"), 10) catch return error.SystemExit)
            else if (std.mem.eql(u8, ts, "float")) val = Dynamic.initFloat(std.fmt.parseFloat(f64, std.mem.trim(u8, raw, " \t\r\n")) catch return error.SystemExit)
            else if (std.mem.eql(u8, ts, "bool")) val = Dynamic.initBool(raw.len > 0)
            else if (!std.mem.eql(u8, ts, "str")) val = t.builtin_call(alloc, &[_]Dynamic{val}, null) catch return error.SystemExit;
        } else val = t.builtin_call(alloc, &[_]Dynamic{val}, null) catch return error.SystemExit;
    }
    if (dget(spec, "choices")) |ch| if (!ch.isNone() and !ch.contains(val).toBool()) return error.SystemExit;
    return val;
}

fn ap_add_argument(alloc: std.mem.Allocator, args: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    if (args.len < 2 or args[0].value != .dict_type) return error.TypeError;
    var flags = std.ArrayList(Dynamic).empty;
    var first_long: ?[]const u8 = null;
    var first_any: []const u8 = "";
    for (args[1..]) |a| {
        const s = toStr(a);
        if (first_any.len == 0) first_any = s;
        if (std.mem.startsWith(u8, s, "--") and first_long == null) first_long = s;
        try flags.append(alloc, a);
    }
    const is_opt = first_any.len > 0 and first_any[0] == '-';
    const action_d = kwGet(kw, "action") orelse Dynamic.initStr("store");
    const dest_d = kwGet(kw, "dest") orelse Dynamic.initNone();
    const dest_str = if (!dest_d.isNone()) toStr(dest_d) else try cleanDest(alloc, first_long orelse first_any);
    const def_val = if (kwGet(kw, "default")) |dv| dv else if (std.mem.eql(u8, toStr(action_d), "store_true")) Dynamic.initBool(false) else if (std.mem.eql(u8, toStr(action_d), "store_false")) Dynamic.initBool(true) else Dynamic.initNone();

    const spec = Dynamic.initDict(alloc);
    dset(spec, "flags", Dynamic.initList(flags)); dset(spec, "is_opt", Dynamic.initBool(is_opt));
    dset(spec, "action", action_d); dset(spec, "dest", Dynamic.initStr(dest_str));
    dset(spec, "default", def_val); dset(spec, "required", kwGet(kw, "required") orelse Dynamic.initBool(false));
    dset(spec, "help", kwGet(kw, "help") orelse Dynamic.initStr(""));
    for ([_][]const u8{ "nargs", "const", "type", "choices" }) |k| dset(spec, k, kwGet(kw, k) orelse Dynamic.initNone());

    const sp_d = dget(args[0], "_specs") orelse return error.TypeError;
    if (sp_d.value != .list_type) return error.TypeError;
    var l = sp_d.value.list_type;
    try l.items.append(std.heap.c_allocator, spec);
    dset(args[0], "_specs", Dynamic{ .value = .{ .list_type = l } });
    return spec;
}

fn findOptSpec(specs: []const Dynamic, flag: []const u8) ?Dynamic {
    for (specs) |sp| if ((dget(sp, "is_opt") orelse Dynamic.initBool(false)).toBool()) {
        if (dget(sp, "flags")) |fd| if (fd.value == .list_type) for (fd.value.list_type.items.items) |f| if (std.mem.eql(u8, toStr(f), flag)) return sp;
    };
    return null;
}

fn applyOpt(alloc: std.mem.Allocator, ns: Dynamic, sp: Dynamic, tokens: []const []const u8, idx: *usize, inline_val: ?[]const u8) !void {
    const dest = toStr(dget(sp, "dest") orelse Dynamic.initStr(""));
    const act = toStr(dget(sp, "action") orelse Dynamic.initStr("store"));
    if (std.mem.eql(u8, act, "help")) return error.SystemExit;
    if (std.mem.eql(u8, act, "store_true")) { dset(ns, dest, Dynamic.initBool(true)); return; }
    if (std.mem.eql(u8, act, "store_false")) { dset(ns, dest, Dynamic.initBool(false)); return; }
    if (std.mem.eql(u8, act, "store_const")) { dset(ns, dest, dget(sp, "const") orelse Dynamic.initNone()); return; }
    if (std.mem.eql(u8, act, "count")) {
        const cur = dget(ns, dest) orelse Dynamic.initNone();
        dset(ns, dest, Dynamic.initInt((if (cur.isNone()) @as(i64, 0) else cur.toInt()) + 1));
        return;
    }
    const nargs = dget(sp, "nargs") orelse Dynamic.initNone();
    if (nargs.isNone()) {
        const raw = if (inline_val) |iv| iv else blk: { if (idx.* + 1 >= tokens.len) return error.SystemExit; idx.* += 1; break :blk tokens[idx.*]; };
        const cv = try convertValue(alloc, sp, raw);
        if (std.mem.eql(u8, act, "append")) {
            var ld = dget(ns, dest) orelse Dynamic.initNone();
            if (ld.isNone() or ld.value != .list_type) ld = Dynamic.initList(std.ArrayList(Dynamic).empty);
            var l = ld.value.list_type; try l.items.append(alloc, cv);
            dset(ns, dest, Dynamic{ .value = .{ .list_type = l } });
        } else dset(ns, dest, cv);
        return;
    }
    if (nargs.value == .str_type) {
        const ns_s = nargs.value.str_type;
        if (std.mem.eql(u8, ns_s, "?")) {
            if (inline_val) |iv| dset(ns, dest, try convertValue(alloc, sp, iv)) else if (idx.* + 1 < tokens.len and (tokens[idx.* + 1].len == 0 or tokens[idx.* + 1][0] != '-')) {
                idx.* += 1; dset(ns, dest, try convertValue(alloc, sp, tokens[idx.*]));
            } else dset(ns, dest, dget(sp, "const") orelse Dynamic.initNone());
            return;
        }
        var items = std.ArrayList(Dynamic).empty;
        if (inline_val) |iv| try items.append(alloc, try convertValue(alloc, sp, iv));
        while (idx.* + 1 < tokens.len and (tokens[idx.* + 1].len == 0 or tokens[idx.* + 1][0] != '-')) { idx.* += 1; try items.append(alloc, try convertValue(alloc, sp, tokens[idx.*])); }
        if (std.mem.eql(u8, ns_s, "+") and items.items.len == 0) return error.SystemExit;
        dset(ns, dest, Dynamic.initList(items)); return;
    }
    const count_n = std.math.cast(usize, @max(0, nargs.toInt())) orelse return error.SystemExit;
    var n_items = std.ArrayList(Dynamic).empty;
    var k: usize = 0;
    while (k < count_n) : (k += 1) {
        if (k == 0 and inline_val != null) try n_items.append(alloc, try convertValue(alloc, sp, inline_val.?)) else {
            if (idx.* + 1 >= tokens.len) return error.SystemExit;
            idx.* += 1; try n_items.append(alloc, try convertValue(alloc, sp, tokens[idx.*]));
        }
    }
    dset(ns, dest, Dynamic.initList(n_items));
}

fn parseInternal(alloc: std.mem.Allocator, self: Dynamic, arg_list: Dynamic, strict: bool) anyerror!Dynamic {
    var tokens = std.ArrayList([]const u8).empty; defer tokens.deinit(alloc);
    if (!arg_list.isNone()) { var ti: usize = 0; while (ti < arg_list.len()) : (ti += 1) try tokens.append(alloc, toStr(arg_list.getItem(ti))); }
    const ns = makeNamespace(alloc);
    const sp_d = dget(self, "_specs") orelse return error.TypeError;
    const specs = if (sp_d.value == .list_type) sp_d.value.list_type.items.items else &.{};
    var pos_specs = std.ArrayList(Dynamic).empty; defer pos_specs.deinit(alloc);
    for (specs) |sp| {
        const dest = toStr(dget(sp, "dest") orelse Dynamic.initStr(""));
        const def_v = dget(sp, "default") orelse Dynamic.initNone();
        if (def_v.value == .list_type) {
            var cp = std.ArrayList(Dynamic).empty; try cp.appendSlice(alloc, def_v.value.list_type.items.items);
            dset(ns, dest, Dynamic.initList(cp));
        } else dset(ns, dest, def_v);
        if (!(dget(sp, "is_opt") orelse Dynamic.initBool(false)).toBool()) try pos_specs.append(alloc, sp);
    }
    if (dget(self, "_defaults")) |defs| if (defs.value == .dict_type) {
        defs.value.dict_type.lock(); defer defs.value.dict_type.unlock();
        var it = defs.value.dict_type.map.iterator();
        while (it.next()) |e| dset(ns, toStr(e.value_ptr.key), e.value_ptr.value);
    };
    var seen_opts = std.StringHashMap(bool).init(alloc); defer seen_opts.deinit();
    var pos_vals = std.ArrayList([]const u8).empty; defer pos_vals.deinit(alloc);
    var unknown = std.ArrayList(Dynamic).empty;
    const sub_grp = dget(self, "_subparsers") orelse Dynamic.initNone();

    var i: usize = 0; var end_opts = false;
    while (i < tokens.items.len) : (i += 1) {
        const tok = tokens.items[i];
        if (!end_opts and std.mem.eql(u8, tok, "--")) { end_opts = true; continue; }
        if (!end_opts and tok.len > 1 and tok[0] == '-' and !std.ascii.isDigit(tok[1])) {
            if (std.mem.startsWith(u8, tok, "--")) {
                const eq_idx = std.mem.indexOfScalar(u8, tok, '=');
                const fname = if (eq_idx) |ei| tok[0..ei] else tok;
                if (findOptSpec(specs, fname)) |sp| {
                    try seen_opts.put(toStr(dget(sp, "dest") orelse Dynamic.initStr("")), true);
                    try applyOpt(alloc, ns, sp, tokens.items, &i, if (eq_idx) |ei| tok[ei + 1 ..] else null);
                } else if (strict) return error.SystemExit else try unknown.append(alloc, Dynamic.initStr(tok));
            } else {
                var ci: usize = 1;
                while (ci < tok.len) : (ci += 1) {
                    const short_buf = [2]u8{ '-', tok[ci] };
                    if (findOptSpec(specs, &short_buf)) |sp| {
                        try seen_opts.put(toStr(dget(sp, "dest") orelse Dynamic.initStr("")), true);
                        const act = toStr(dget(sp, "action") orelse Dynamic.initStr("store"));
                        const no_v = std.mem.eql(u8, act, "store_true") or std.mem.eql(u8, act, "store_false") or std.mem.eql(u8, act, "store_const") or std.mem.eql(u8, act, "count") or std.mem.eql(u8, act, "help");
                        if (!no_v and ci + 1 < tok.len) { try applyOpt(alloc, ns, sp, tokens.items, &i, tok[ci + 1 ..]); break; }
                        try applyOpt(alloc, ns, sp, tokens.items, &i, null);
                    } else if (strict) return error.SystemExit else { try unknown.append(alloc, Dynamic.initStr(tok)); break; }
                }
            }
        } else if (!sub_grp.isNone() and pos_vals.items.len == pos_specs.items.len) {
            if (dget(dget(sub_grp, "_parsers") orelse Dynamic.initNone(), tok)) |sub_p| {
                const sdest = toStr(dget(sub_grp, "dest") orelse Dynamic.initStr(""));
                if (sdest.len > 0) dset(ns, sdest, Dynamic.initStr(tok));
                var rem = std.ArrayList(Dynamic).empty;
                for (tokens.items[i + 1 ..]) |rt| try rem.append(alloc, Dynamic.initStr(rt));
                const sub_res = try parseInternal(alloc, sub_p, Dynamic.initList(rem), strict);
                const sub0 = sub_res.getItem(0);
                if (sub0.value == .dict_type) {
                    sub0.value.dict_type.lock(); defer sub0.value.dict_type.unlock();
                    var sit = sub0.value.dict_type.map.iterator();
                    while (sit.next()) |e| if (e.value_ptr.key.value == .str_type and !isInternalKey(e.value_ptr.key.value.str_type)) dset(ns, e.value_ptr.key.value.str_type, e.value_ptr.value);
                }
                const sub1 = sub_res.getItem(1);
                if (sub1.value == .list_type) try unknown.appendSlice(alloc, sub1.value.list_type.items.items);
                break;
            } else if (strict) return error.SystemExit else try unknown.append(alloc, Dynamic.initStr(tok));
        } else try pos_vals.append(alloc, tok);
    }

    for (specs) |sp| if ((dget(sp, "is_opt") orelse Dynamic.initBool(false)).toBool() and (dget(sp, "required") orelse Dynamic.initBool(false)).toBool()) {
        if (!seen_opts.contains(toStr(dget(sp, "dest") orelse Dynamic.initStr("")))) return error.SystemExit;
    };

    var pi: usize = 0;
    for (pos_specs.items) |sp| {
        const dest = toStr(dget(sp, "dest") orelse Dynamic.initStr(""));
        const nargs = dget(sp, "nargs") orelse Dynamic.initNone();
        if (nargs.isNone()) {
            if (pi >= pos_vals.items.len) return error.SystemExit;
            dset(ns, dest, try convertValue(alloc, sp, pos_vals.items[pi])); pi += 1;
        } else if (nargs.value == .str_type) {
            const s = nargs.value.str_type;
            if (std.mem.eql(u8, s, "?")) {
                if (pi < pos_vals.items.len) { dset(ns, dest, try convertValue(alloc, sp, pos_vals.items[pi])); pi += 1; }
            } else {
                if (std.mem.eql(u8, s, "+") and pi >= pos_vals.items.len) return error.SystemExit;
                var lst = std.ArrayList(Dynamic).empty;
                while (pi < pos_vals.items.len) : (pi += 1) try lst.append(alloc, try convertValue(alloc, sp, pos_vals.items[pi]));
                dset(ns, dest, Dynamic.initList(lst));
            }
        } else {
            const cnt = std.math.cast(usize, @max(0, nargs.toInt())) orelse return error.SystemExit;
            if (pi + cnt > pos_vals.items.len) return error.SystemExit;
            var lst = std.ArrayList(Dynamic).empty; var k: usize = 0;
            while (k < cnt) : (k += 1) { try lst.append(alloc, try convertValue(alloc, sp, pos_vals.items[pi])); pi += 1; }
            dset(ns, dest, Dynamic.initList(lst));
        }
    }
    while (pi < pos_vals.items.len) : (pi += 1) {
        if (strict) return error.SystemExit else try unknown.append(alloc, Dynamic.initStr(pos_vals.items[pi]));
    }
    return Dynamic.initTuple(alloc, &[_]Dynamic{ ns, Dynamic.initList(unknown) });
}

fn ap_parse_args(alloc: std.mem.Allocator, a: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    if (a.len == 0) return error.TypeError;
    return (try parseInternal(alloc, a[0], if (a.len > 1) a[1] else (kwGet(kw, "args") orelse Dynamic.initNone()), true)).getItem(0);
}
fn ap_parse_known_args(alloc: std.mem.Allocator, a: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    if (a.len == 0) return error.TypeError;
    return parseInternal(alloc, a[0], if (a.len > 1) a[1] else (kwGet(kw, "args") orelse Dynamic.initNone()), false);
}
fn ap_set_defaults(_: std.mem.Allocator, a: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    if (a.len > 0 and kw != null and kw.?.value == .dict_type) if (dget(a[0], "_defaults")) |defs| {
        kw.?.value.dict_type.lock(); defer kw.?.value.dict_type.unlock();
        var it = kw.?.value.dict_type.map.iterator();
        while (it.next()) |e| dset(defs, toStr(e.value_ptr.key), e.value_ptr.value);
    };
    return Dynamic.initNone();
}
fn ap_get_default(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 2) return Dynamic.initNone();
    if (dget(a[0], "_defaults")) |df| if (df.value == .dict_type) if (df.value.dict_type.get(a[1])) |v| return v;
    if (dget(a[0], "_specs")) |sp_d| if (sp_d.value == .list_type) for (sp_d.value.list_type.items.items) |sp| {
        if ((dget(sp, "dest") orelse Dynamic.initNone()).eq(a[1]).toBool()) return dget(sp, "default") orelse Dynamic.initNone();
    };
    return Dynamic.initNone();
}

fn ap_format_usage(alloc: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len == 0) return error.TypeError;
    const prog = toStr(dget(a[0], "prog") orelse Dynamic.initStr("prog"));
    var out = std.ArrayList(u8).empty; try out.appendSlice(alloc, "usage: "); try out.appendSlice(alloc, if (prog.len > 0) prog else "prog");
    if (dget(a[0], "_specs")) |sp_d| if (sp_d.value == .list_type) for (sp_d.value.list_type.items.items) |sp| {
        const fd = dget(sp, "flags") orelse continue; if (fd.value != .list_type or fd.value.list_type.items.items.len == 0) continue;
        const is_opt = (dget(sp, "is_opt") orelse Dynamic.initBool(false)).toBool();
        try out.appendSlice(alloc, if (is_opt) " [" else " "); try out.appendSlice(alloc, toStr(fd.value.list_type.items.items[0]));
        if (is_opt) try out.append(alloc, ']');
    };
    try out.append(alloc, '\n'); return Dynamic.initStr(try out.toOwnedSlice(alloc));
}

fn ap_format_help(alloc: std.mem.Allocator, a: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    if (a.len == 0) return error.TypeError;
    var out = std.ArrayList(u8).empty; try out.appendSlice(alloc, toStr(try ap_format_usage(alloc, a, kw)));
    const desc = toStr(dget(a[0], "description") orelse Dynamic.initNone());
    if (desc.len > 0) { try out.append(alloc, '\n'); try out.appendSlice(alloc, desc); try out.append(alloc, '\n'); }
    if (dget(a[0], "_specs")) |sp_d| if (sp_d.value == .list_type and sp_d.value.list_type.items.items.len > 0) {
        try out.appendSlice(alloc, "\noptions:\n");
        for (sp_d.value.list_type.items.items) |sp| {
            const fd = dget(sp, "flags") orelse continue; if (fd.value != .list_type or fd.value.list_type.items.items.len == 0) continue;
            try out.appendSlice(alloc, "  ");
            for (fd.value.list_type.items.items, 0..) |f, fi| { if (fi > 0) try out.appendSlice(alloc, ", "); try out.appendSlice(alloc, toStr(f)); }
            const h = toStr(dget(sp, "help") orelse Dynamic.initStr(""));
            if (h.len > 0) { try out.appendSlice(alloc, "  "); try out.appendSlice(alloc, h); }
            try out.append(alloc, '\n');
        }
    };
    const ep = toStr(dget(a[0], "epilog") orelse Dynamic.initNone());
    if (ep.len > 0) { try out.append(alloc, '\n'); try out.appendSlice(alloc, ep); try out.append(alloc, '\n'); }
    return Dynamic.initStr(try out.toOwnedSlice(alloc));
}

fn sp_add_parser(alloc: std.mem.Allocator, a: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    if (a.len < 2 or a[0].value != .dict_type) return error.TypeError;
    const p = try fn_ArgumentParser(alloc, &.{}, kw); dset(p, "prog", a[1]);
    if (dget(a[0], "_parsers")) |pd| dset(pd, toStr(a[1]), p);
    return p;
}

fn ap_add_subparsers(_: std.mem.Allocator, a: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    if (a.len == 0) return error.TypeError;
    const c_alloc = std.heap.c_allocator;
    const grp = Dynamic.initDict(c_alloc); dset(grp, "__bind_methods__", Dynamic.initBool(true));
    dset(grp, "dest", kwGet(kw, "dest") orelse Dynamic.initStr("")); dset(grp, "_parsers", Dynamic.initDict(c_alloc));
    dsetFn(grp, "add_parser", sp_add_parser); dset(a[0], "_subparsers", grp);
    return grp;
}

fn fn_ArgumentParser(_: std.mem.Allocator, a: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    const c_alloc = std.heap.c_allocator;
    const d = Dynamic.initDict(c_alloc);
    dset(d, "__bind_methods__", Dynamic.initBool(true));
    dset(d, "prog", if (a.len > 0 and !a[0].isNone()) a[0] else (kwGet(kw, "prog") orelse Dynamic.initStr("prog")));
    dset(d, "description", if (a.len > 1) a[1] else (kwGet(kw, "description") orelse Dynamic.initNone()));
    dset(d, "epilog", if (a.len > 2) a[2] else (kwGet(kw, "epilog") orelse Dynamic.initNone()));
    dset(d, "add_help", Dynamic.initBool((kwGet(kw, "add_help") orelse Dynamic.initBool(true)).toBool()));
    dset(d, "_specs", Dynamic.initList(std.ArrayList(Dynamic).empty));
    dset(d, "_defaults", Dynamic.initDict(c_alloc)); dset(d, "_subparsers", Dynamic.initNone());
    for ([_]struct { []const u8, FnSlice }{
        .{ "add_argument", ap_add_argument }, .{ "parse_args", ap_parse_args }, .{ "parse_known_args", ap_parse_known_args },
        .{ "set_defaults", ap_set_defaults }, .{ "get_default", ap_get_default }, .{ "format_usage", ap_format_usage },
        .{ "format_help", ap_format_help }, .{ "add_subparsers", ap_add_subparsers },
    }) |p| dsetFn(d, p[0], p[1]);
    if ((kwGet(kw, "add_help") orelse Dynamic.initBool(true)).toBool()) {
        const hkw = Dynamic.initDict(c_alloc);
        dset(hkw, "action", Dynamic.initStr("help")); dset(hkw, "help", Dynamic.initStr("show this help message and exit"));
        _ = try ap_add_argument(c_alloc, &[_]Dynamic{ d, Dynamic.initStr("-h"), Dynamic.initStr("--help") }, hkw);
    }
    return d;
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "ArgumentParser")) return mkFn(fn_ArgumentParser);
    if (std.mem.eql(u8, attr, "Namespace")) return mkFn(fn_Namespace);
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
