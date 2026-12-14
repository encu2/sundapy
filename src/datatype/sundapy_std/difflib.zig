const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

const Block = struct { a: usize, b: usize, size: usize };
const Opcode = struct { tag: []const u8, a1: usize, a2: usize, b1: usize, b2: usize };

fn isStrLike(d: Dynamic) bool { return d.value == .str_type or d.value == .bytes_type; }
fn asBytes(d: Dynamic) []const u8 {
    return switch (d.value) { .str_type => |s| s, .bytes_type => |b| b, else => "" };
}
fn seqLen(d: Dynamic) usize { return if (isStrLike(d)) asBytes(d).len else d.len(); }
fn seqEq(a: Dynamic, i: usize, b: Dynamic, j: usize) bool {
    if (isStrLike(a) and isStrLike(b)) return asBytes(a)[i] == asBytes(b)[j];
    return a.getItem(i).eq(b.getItem(j)).toBool();
}
fn seqElem(a: Dynamic, i: usize) Dynamic {
    if (a.value == .str_type) return Dynamic.initStr(a.value.str_type[i .. i + 1]);
    if (a.value == .bytes_type) return Dynamic.initInt(a.value.bytes_type[i]);
    return a.getItem(i);
}
fn isJunkElem(alloc: std.mem.Allocator, isjunk: Dynamic, elem: Dynamic) bool {
    if (isjunk.isNone()) return false;
    const args = [_]Dynamic{elem};
    return (isjunk.builtin_call(alloc, &args, null) catch return false).toBool();
}

fn mInt(d: Dynamic, k: []const u8) ?i64 {
    return if (d.value.dict_type.get(Dynamic.initStr(k))) |v| v.toInt() else null;
}

fn makeMatchObj(alloc: std.mem.Allocator, b: Block) Dynamic {
    const d = Dynamic.initDict(alloc); const dt = d.value.dict_type;
    dt.put(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true)) catch {};
    dt.put(Dynamic.initStr("a"), Dynamic.initInt(@intCast(b.a))) catch {};
    dt.put(Dynamic.initStr("b"), Dynamic.initInt(@intCast(b.b))) catch {};
    dt.put(Dynamic.initStr("size"), Dynamic.initInt(@intCast(b.size))) catch {};
    dt.put(Dynamic.initStr("__len__"), .{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initInt(3); }
    }.f } }) catch {};
    dt.put(Dynamic.initStr("__getitem__"), .{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (ag.len < 2 or ag[0].value != .dict_type) return error.IndexError;
            var idx = ag[1].toInt(); if (idx < 0) idx += 3;
            const k = if (idx == 0) "a" else if (idx == 1) "b" else if (idx == 2) "size" else return error.IndexError;
            return ag[0].value.dict_type.get(Dynamic.initStr(k)) orelse Dynamic.initInt(0);
        }
    }.f } }) catch {};
    dt.put(Dynamic.initStr("__eq__"), .{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (ag.len < 2 or ag[0].value != .dict_type) return Dynamic.initBool(false);
            const ma = mInt(ag[0], "a") orelse return Dynamic.initBool(false);
            const mb = mInt(ag[0], "b") orelse return Dynamic.initBool(false);
            const ms = mInt(ag[0], "size") orelse return Dynamic.initBool(false);
            if (ag[1].value == .tuple_type and ag[1].value.tuple_type.items.len == 3) {
                const t = ag[1].value.tuple_type.items;
                return Dynamic.initBool(ma == t[0].toInt() and mb == t[1].toInt() and ms == t[2].toInt());
            }
            if (ag[1].value == .dict_type) {
                const oa = mInt(ag[1], "a") orelse return Dynamic.initBool(false);
                const ob = mInt(ag[1], "b") orelse return Dynamic.initBool(false);
                const os = mInt(ag[1], "size") orelse return Dynamic.initBool(false);
                return Dynamic.initBool(ma == oa and mb == ob and ms == os);
            }
            return Dynamic.initBool(false);
        }
    }.f } }) catch {};
    const str_fn = struct {
        fn f(a: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (ag.len < 1 or ag[0].value != .dict_type) return error.TypeError;
            return Dynamic.initStr(try std.fmt.allocPrint(a, "Match(a={d}, b={d}, size={d})", .{ mInt(ag[0], "a") orelse 0, mInt(ag[0], "b") orelse 0, mInt(ag[0], "size") orelse 0 }));
        }
    }.f;
    dt.put(Dynamic.initStr("__str__"), .{ .value = .{ .func_type_slice = str_fn } }) catch {};
    dt.put(Dynamic.initStr("__repr__"), .{ .value = .{ .func_type_slice = str_fn } }) catch {};
    return d;
}

fn findLongest(alloc: std.mem.Allocator, isjunk: Dynamic, a: Dynamic, b: Dynamic, alo: usize, ahi: usize, blo: usize, bhi: usize) !Block {
    if (alo >= ahi or blo >= bhi) return .{ .a = alo, .b = blo, .size = 0 };
    const span = bhi - blo;
    const b_junk = try alloc.alloc(bool, span); defer alloc.free(b_junk);
    if (isjunk.isNone()) @memset(b_junk, false) else for (0..span) |off| b_junk[off] = isJunkElem(alloc, isjunk, seqElem(b, blo + off));
    var prev = try alloc.alloc(usize, span + 1); defer alloc.free(prev);
    var curr = try alloc.alloc(usize, span + 1); defer alloc.free(curr);
    @memset(prev, 0);
    var bi = alo; var bj = blo; var bs: usize = 0;
    var i = alo;
    while (i < ahi) : (i += 1) {
        @memset(curr, 0);
        var j = blo;
        while (j < bhi) : (j += 1) {
            const off = j - blo;
            if (!b_junk[off] and seqEq(a, i, b, j)) {
                const k = prev[off] + 1;
                curr[off + 1] = k;
                if (k > bs) { bi = i + 1 - k; bj = j + 1 - k; bs = k; }
            }
        }
        std.mem.swap([]usize, &prev, &curr);
    }
    while (bi > alo and bj > blo and !b_junk[bj - 1 - blo] and seqEq(a, bi - 1, b, bj - 1)) { bi -= 1; bj -= 1; bs += 1; }
    while (bi + bs < ahi and bj + bs < bhi and !b_junk[bj + bs - blo] and seqEq(a, bi + bs, b, bj + bs)) bs += 1;
    while (bi > alo and bj > blo and b_junk[bj - 1 - blo] and seqEq(a, bi - 1, b, bj - 1)) { bi -= 1; bj -= 1; bs += 1; }
    while (bi + bs < ahi and bj + bs < bhi and b_junk[bj + bs - blo] and seqEq(a, bi + bs, b, bj + bs)) bs += 1;
    return .{ .a = bi, .b = bj, .size = bs };
}

fn computeBlocks(alloc: std.mem.Allocator, isjunk: Dynamic, a: Dynamic, b: Dynamic) ![]Block {
    const la = seqLen(a); const lb = seqLen(b);
    const R = struct { alo: usize, ahi: usize, blo: usize, bhi: usize };
    var stack = std.ArrayList(R).empty; defer stack.deinit(alloc);
    var raw = std.ArrayList(Block).empty; defer raw.deinit(alloc);
    try stack.append(alloc, .{ .alo = 0, .ahi = la, .blo = 0, .bhi = lb });
    while (stack.pop()) |r| {
        const m = try findLongest(alloc, isjunk, a, b, r.alo, r.ahi, r.blo, r.bhi);
        if (m.size > 0) {
            try raw.append(alloc, m);
            if (r.alo < m.a and r.blo < m.b) try stack.append(alloc, .{ .alo = r.alo, .ahi = m.a, .blo = r.blo, .bhi = m.b });
            if (m.a + m.size < r.ahi and m.b + m.size < r.bhi) try stack.append(alloc, .{ .alo = m.a + m.size, .ahi = r.ahi, .blo = m.b + m.size, .bhi = r.bhi });
        }
    }
    std.mem.sort(Block, raw.items, {}, struct {
        fn lt(_: void, x: Block, y: Block) bool { return if (x.a != y.a) x.a < y.a else x.b < y.b; }
    }.lt);
    var merged = std.ArrayList(Block).empty;
    var pa: usize = 0; var pb: usize = 0; var pk: usize = 0;
    for (raw.items) |blk| {
        if (pa + pk == blk.a and pb + pk == blk.b) pk += blk.size else {
            if (pk > 0) try merged.append(alloc, .{ .a = pa, .b = pb, .size = pk });
            pa = blk.a; pb = blk.b; pk = blk.size;
        }
    }
    if (pk > 0) try merged.append(alloc, .{ .a = pa, .b = pb, .size = pk });
    try merged.append(alloc, .{ .a = la, .b = lb, .size = 0 });
    return merged.toOwnedSlice(alloc);
}

fn computeOpcodes(alloc: std.mem.Allocator, isjunk: Dynamic, a: Dynamic, b: Dynamic) ![]Opcode {
    const blocks = try computeBlocks(alloc, isjunk, a, b); defer alloc.free(blocks);
    var ops = std.ArrayList(Opcode).empty;
    var i: usize = 0; var j: usize = 0;
    for (blocks) |blk| {
        if (i < blk.a and j < blk.b) try ops.append(alloc, .{ .tag = "replace", .a1 = i, .a2 = blk.a, .b1 = j, .b2 = blk.b })
        else if (i < blk.a) try ops.append(alloc, .{ .tag = "delete", .a1 = i, .a2 = blk.a, .b1 = j, .b2 = blk.b })
        else if (j < blk.b) try ops.append(alloc, .{ .tag = "insert", .a1 = i, .a2 = blk.a, .b1 = j, .b2 = blk.b });
        i = blk.a + blk.size; j = blk.b + blk.size;
        if (blk.size > 0) try ops.append(alloc, .{ .tag = "equal", .a1 = blk.a, .a2 = i, .b1 = blk.b, .b2 = j });
    }
    return ops.toOwnedSlice(alloc);
}

fn calcRatio(alloc: std.mem.Allocator, isjunk: Dynamic, a: Dynamic, b: Dynamic) !f64 {
    const tot = seqLen(a) + seqLen(b);
    if (tot == 0) return 1.0;
    const blocks = try computeBlocks(alloc, isjunk, a, b); defer alloc.free(blocks);
    var matches: usize = 0;
    for (blocks) |blk| matches += blk.size;
    return (2.0 * @as(f64, @floatFromInt(matches))) / @as(f64, @floatFromInt(tot));
}

fn calcQuickRatio(a: Dynamic, b: Dynamic) f64 {
    const la = seqLen(a); const lb = seqLen(b);
    if (la + lb == 0) return 1.0;
    if (isStrLike(a) and isStrLike(b)) {
        var counts: [256]usize = @splat(0);
        for (asBytes(b)) |c| counts[c] += 1;
        var m: usize = 0;
        for (asBytes(a)) |c| {
            if (counts[c] > 0) { counts[c] -= 1; m += 1; }
        }
        return (2.0 * @as(f64, @floatFromInt(m))) / @as(f64, @floatFromInt(la + lb));
    }
    var m: usize = 0;
    var used: std.bit_set.Static(1024) = .empty;
    for (0..la) |i| for (0..lb) |j| {
        if (j < 1024 and used.isSet(j)) continue;
        if (seqEq(a, i, b, j)) { if (j < 1024) used.set(j); m += 1; break; }
    };
    return (2.0 * @as(f64, @floatFromInt(m))) / @as(f64, @floatFromInt(la + lb));
}

const SM = struct {
    fn getF(self: Dynamic) struct { j: Dynamic, a: Dynamic, b: Dynamic } {
        const dt = self.value.dict_type;
        return .{ .j = dt.get(Dynamic.initStr("_isjunk")) orelse Dynamic.initNone(), .a = dt.get(Dynamic.initStr("_a")) orelse Dynamic.initStr(""), .b = dt.get(Dynamic.initStr("_b")) orelse Dynamic.initStr("") };
    }
    fn set_seqs(_: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        if (ag.len > 1) ag[0].value.dict_type.put(Dynamic.initStr("_a"), ag[1]) catch {};
        if (ag.len > 2) ag[0].value.dict_type.put(Dynamic.initStr("_b"), ag[2]) catch {};
        return Dynamic.initNone();
    }
    fn set_seq1(_: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        if (ag.len > 1) ag[0].value.dict_type.put(Dynamic.initStr("_a"), ag[1]) catch {};
        return Dynamic.initNone();
    }
    fn set_seq2(_: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        if (ag.len > 1) ag[0].value.dict_type.put(Dynamic.initStr("_b"), ag[1]) catch {};
        return Dynamic.initNone();
    }
    fn find_longest_match(al: std.mem.Allocator, ag: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
        const f = getF(ag[0]); const la = seqLen(f.a); const lb = seqLen(f.b);
        var alo: usize = if (ag.len > 1 and !ag[1].isNone()) @intCast(@max(0, ag[1].toInt())) else 0;
        var ahi: usize = if (ag.len > 2 and !ag[2].isNone()) @intCast(@max(0, ag[2].toInt())) else la;
        var blo: usize = if (ag.len > 3 and !ag[3].isNone()) @intCast(@max(0, ag[3].toInt())) else 0;
        var bhi: usize = if (ag.len > 4 and !ag[4].isNone()) @intCast(@max(0, ag[4].toInt())) else lb;
        if (kw) |k| if (k.value == .dict_type) {
            const dt = k.value.dict_type;
            if (dt.get(Dynamic.initStr("alo"))) |v| if (!v.isNone()) { alo = @intCast(@max(0, v.toInt())); };
            if (dt.get(Dynamic.initStr("ahi"))) |v| if (!v.isNone()) { ahi = @intCast(@max(0, v.toInt())); };
            if (dt.get(Dynamic.initStr("blo"))) |v| if (!v.isNone()) { blo = @intCast(@max(0, v.toInt())); };
            if (dt.get(Dynamic.initStr("bhi"))) |v| if (!v.isNone()) { bhi = @intCast(@max(0, v.toInt())); };
        };
        return makeMatchObj(al, try findLongest(al, f.j, f.a, f.b, @min(alo, la), @min(ahi, la), @min(blo, lb), @min(bhi, lb)));
    }
    fn get_matching_blocks(al: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        const f = getF(ag[0]);
        const blocks = try computeBlocks(al, f.j, f.a, f.b); defer al.free(blocks);
        var list = std.ArrayList(Dynamic).empty;
        for (blocks) |blk| try list.append(al, makeMatchObj(al, blk));
        return Dynamic.initList(list);
    }
    fn get_opcodes(al: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        const f = getF(ag[0]);
        const ops = try computeOpcodes(al, f.j, f.a, f.b); defer al.free(ops);
        var list = std.ArrayList(Dynamic).empty;
        for (ops) |op| try list.append(al, Dynamic.initTuple(al, &[_]Dynamic{ Dynamic.initStr(op.tag), Dynamic.initInt(@intCast(op.a1)), Dynamic.initInt(@intCast(op.a2)), Dynamic.initInt(@intCast(op.b1)), Dynamic.initInt(@intCast(op.b2)) }));
        return Dynamic.initList(list);
    }
    fn ratio(al: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { const f = getF(ag[0]); return Dynamic.initFloat(try calcRatio(al, f.j, f.a, f.b)); }
    fn quick_ratio(_: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { const f = getF(ag[0]); return Dynamic.initFloat(calcQuickRatio(f.a, f.b)); }
    fn real_quick_ratio(_: std.mem.Allocator, ag: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        const f = getF(ag[0]); const la = seqLen(f.a); const lb = seqLen(f.b);
        return Dynamic.initFloat(if (la + lb == 0) 1.0 else (2.0 * @as(f64, @floatFromInt(@min(la, lb)))) / @as(f64, @floatFromInt(la + lb)));
    }
};

fn fn_SequenceMatcher(alloc: std.mem.Allocator, args: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    var j: Dynamic = if (args.len > 0) args[0] else Dynamic.initNone();
    var a: Dynamic = if (args.len > 1) args[1] else Dynamic.initStr("");
    var b: Dynamic = if (args.len > 2) args[2] else Dynamic.initStr("");
    if (kw) |k| if (k.value == .dict_type) {
        const dt = k.value.dict_type;
        if (dt.get(Dynamic.initStr("isjunk"))) |v| j = v;
        if (dt.get(Dynamic.initStr("a"))) |v| a = v;
        if (dt.get(Dynamic.initStr("b"))) |v| b = v;
    };
    const d = Dynamic.initDict(alloc); const dt = d.value.dict_type;
    dt.put(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true)) catch {};
    dt.put(Dynamic.initStr("_isjunk"), j) catch {};
    dt.put(Dynamic.initStr("_a"), a) catch {};
    dt.put(Dynamic.initStr("_b"), b) catch {};
    const bind = [_]struct { []const u8, *const fn (std.mem.Allocator, []const Dynamic, ?Dynamic) anyerror!Dynamic }{
        .{ "set_seqs", SM.set_seqs }, .{ "set_seq1", SM.set_seq1 }, .{ "set_seq2", SM.set_seq2 },
        .{ "find_longest_match", SM.find_longest_match }, .{ "get_matching_blocks", SM.get_matching_blocks },
        .{ "get_opcodes", SM.get_opcodes }, .{ "ratio", SM.ratio }, .{ "quick_ratio", SM.quick_ratio }, .{ "real_quick_ratio", SM.real_quick_ratio },
    };
    for (bind) |e| dt.put(Dynamic.initStr(e[0]), .{ .value = .{ .func_type_slice = e[1] } }) catch {};
    return d;
}

fn lineStr(alloc: std.mem.Allocator, seq: Dynamic, idx: usize) []const u8 {
    return seqElem(seq, idx).builtin_str(alloc).value.str_type;
}

fn groupedHunks(alloc: std.mem.Allocator, ops_in: []const Opcode, n: usize) !std.ArrayList([]Opcode) {
    var groups = std.ArrayList([]Opcode).empty;
    if (ops_in.len == 0) return groups;
    var ops = try alloc.dupe(Opcode, ops_in); defer alloc.free(ops);
    if (ops.len == 1 and std.mem.eql(u8, ops[0].tag, "equal")) return groups;
    if (std.mem.eql(u8, ops[0].tag, "equal") and ops[0].a2 - ops[0].a1 > n) {
        ops[0].a1 = ops[0].a2 - n; ops[0].b1 = ops[0].b2 - n;
    }
    if (std.mem.eql(u8, ops[ops.len - 1].tag, "equal") and ops[ops.len - 1].a2 - ops[ops.len - 1].a1 > n) {
        ops[ops.len - 1].a2 = ops[ops.len - 1].a1 + n; ops[ops.len - 1].b2 = ops[ops.len - 1].b1 + n;
    }
    var cur = std.ArrayList(Opcode).empty;
    for (ops) |op| {
        if (std.mem.eql(u8, op.tag, "equal") and op.a2 - op.a1 > 2 * n) {
            try cur.append(alloc, .{ .tag = "equal", .a1 = op.a1, .a2 = op.a1 + n, .b1 = op.b1, .b2 = op.b1 + n });
            try groups.append(alloc, try cur.toOwnedSlice(alloc));
            cur = std.ArrayList(Opcode).empty;
            try cur.append(alloc, .{ .tag = "equal", .a1 = op.a2 - n, .a2 = op.a2, .b1 = op.b2 - n, .b2 = op.b2 });
        } else {
            try cur.append(alloc, op);
        }
    }
    if (cur.items.len > 0 and !(cur.items.len == 1 and std.mem.eql(u8, cur.items[0].tag, "equal"))) {
        try groups.append(alloc, try cur.toOwnedSlice(alloc));
    } else cur.deinit(alloc);
    return groups;
}

fn diffImpl(alloc: std.mem.Allocator, args: []const Dynamic, kw: ?Dynamic, unified: bool) !Dynamic {
    if (args.len < 2) return error.TypeError;
    const a = args[0]; const b = args[1];
    var ff: []const u8 = if (args.len > 2 and args[2].value == .str_type) args[2].value.str_type else "";
    var tf: []const u8 = if (args.len > 3 and args[3].value == .str_type) args[3].value.str_type else "";
    var ctx: usize = if (args.len > 6 and !args[6].isNone()) @intCast(@max(0, args[6].toInt())) else 3;
    var lt: []const u8 = if (args.len > 7 and args[7].value == .str_type) args[7].value.str_type else "\n";
    if (kw) |k| if (k.value == .dict_type) {
        const dt = k.value.dict_type;
        if (dt.get(Dynamic.initStr("fromfile"))) |v| if (v.value == .str_type) { ff = v.value.str_type; };
        if (dt.get(Dynamic.initStr("tofile"))) |v| if (v.value == .str_type) { tf = v.value.str_type; };
        if (dt.get(Dynamic.initStr("n"))) |v| if (!v.isNone()) { ctx = @intCast(@max(0, v.toInt())); };
        if (dt.get(Dynamic.initStr("lineterm"))) |v| if (v.value == .str_type) { lt = v.value.str_type; };
    };
    const ops = try computeOpcodes(alloc, Dynamic.initNone(), a, b); defer alloc.free(ops);
    var groups = try groupedHunks(alloc, ops, ctx);
    defer { for (groups.items) |g| alloc.free(g); groups.deinit(alloc); }
    var out = std.ArrayList(Dynamic).empty;
    if (groups.items.len == 0) return Dynamic.initList(out);

    try out.append(alloc, Dynamic.initStr(try std.fmt.allocPrint(alloc, "{s} {s}{s}", .{ if (unified) "---" else "***", ff, lt })));
    try out.append(alloc, Dynamic.initStr(try std.fmt.allocPrint(alloc, "{s} {s}{s}", .{ if (unified) "+++" else "---", tf, lt })));
    for (groups.items) |grp| {
        const ha1 = grp[0].a1; const ha2 = grp[grp.len - 1].a2;
        const hb1 = grp[0].b1; const hb2 = grp[grp.len - 1].b2;
        if (unified) {
            try out.append(alloc, Dynamic.initStr(try std.fmt.allocPrint(alloc, "@@ -{d},{d} +{d},{d} @@{s}", .{ if (ha2 > ha1) ha1 + 1 else ha1, ha2 - ha1, if (hb2 > hb1) hb1 + 1 else hb1, hb2 - hb1, lt })));
            for (grp) |op| {
                if (std.mem.eql(u8, op.tag, "equal")) for (op.a1..op.a2) |p| try out.append(alloc, Dynamic.initStr(try std.fmt.allocPrint(alloc, " {s}", .{lineStr(alloc, a, p)})));
                if (std.mem.eql(u8, op.tag, "replace") or std.mem.eql(u8, op.tag, "delete")) for (op.a1..op.a2) |p| try out.append(alloc, Dynamic.initStr(try std.fmt.allocPrint(alloc, "-{s}", .{lineStr(alloc, a, p)})));
                if (std.mem.eql(u8, op.tag, "replace") or std.mem.eql(u8, op.tag, "insert")) for (op.b1..op.b2) |p| try out.append(alloc, Dynamic.initStr(try std.fmt.allocPrint(alloc, "+{s}", .{lineStr(alloc, b, p)})));
            }
        } else {
            try out.append(alloc, Dynamic.initStr(try std.fmt.allocPrint(alloc, "***************{s}", .{lt})));
            try out.append(alloc, Dynamic.initStr(try std.fmt.allocPrint(alloc, "*** {d},{d} ****{s}", .{ ha1 + 1, ha2, lt })));
            for (grp) |op| {
                const pfx = if (std.mem.eql(u8, op.tag, "replace")) "! " else if (std.mem.eql(u8, op.tag, "delete")) "- " else "  ";
                for (op.a1..op.a2) |p| try out.append(alloc, Dynamic.initStr(try std.fmt.allocPrint(alloc, "{s}{s}", .{ pfx, lineStr(alloc, a, p) })));
            }
            try out.append(alloc, Dynamic.initStr(try std.fmt.allocPrint(alloc, "--- {d},{d} ----{s}", .{ hb1 + 1, hb2, lt })));
            for (grp) |op| {
                const pfx = if (std.mem.eql(u8, op.tag, "replace")) "! " else if (std.mem.eql(u8, op.tag, "insert")) "+ " else "  ";
                for (op.b1..op.b2) |p| try out.append(alloc, Dynamic.initStr(try std.fmt.allocPrint(alloc, "{s}{s}", .{ pfx, lineStr(alloc, b, p) })));
            }
        }
    }
    return Dynamic.initList(out);
}

fn fn_unified_diff(a: std.mem.Allocator, ag: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic { return diffImpl(a, ag, kw, true); }
fn fn_context_diff(a: std.mem.Allocator, ag: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic { return diffImpl(a, ag, kw, false); }

fn fn_ndiff(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 2) return error.TypeError;
    const a = args[0]; const b = args[1];
    const ops = try computeOpcodes(alloc, Dynamic.initNone(), a, b); defer alloc.free(ops);
    var out = std.ArrayList(Dynamic).empty;
    for (ops) |op| {
        if (std.mem.eql(u8, op.tag, "equal")) for (op.a1..op.a2) |p| try out.append(alloc, Dynamic.initStr(try std.fmt.allocPrint(alloc, "  {s}", .{lineStr(alloc, a, p)})));
        if (std.mem.eql(u8, op.tag, "replace") or std.mem.eql(u8, op.tag, "delete")) for (op.a1..op.a2) |p| try out.append(alloc, Dynamic.initStr(try std.fmt.allocPrint(alloc, "- {s}", .{lineStr(alloc, a, p)})));
        if (std.mem.eql(u8, op.tag, "replace") or std.mem.eql(u8, op.tag, "insert")) for (op.b1..op.b2) |p| try out.append(alloc, Dynamic.initStr(try std.fmt.allocPrint(alloc, "+ {s}", .{lineStr(alloc, b, p)})));
    }
    return Dynamic.initList(out);
}

fn fn_get_close_matches(alloc: std.mem.Allocator, args: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    if (args.len < 2) return error.TypeError;
    const word = args[0]; const poss = args[1];
    var n_max: i64 = if (args.len > 2 and !args[2].isNone()) args[2].toInt() else 3;
    var cutoff: f64 = if (args.len > 3 and !args[3].isNone()) args[3].toFloat() else 0.6;
    if (kw) |k| if (k.value == .dict_type) {
        if (k.value.dict_type.get(Dynamic.initStr("n"))) |v| n_max = v.toInt();
        if (k.value.dict_type.get(Dynamic.initStr("cutoff"))) |v| cutoff = v.toFloat();
    };
    if (n_max <= 0 or cutoff < 0.0 or cutoff > 1.0) return error.ValueError;
    const Scored = struct { score: f64, idx: usize, item: Dynamic };
    var scored = std.ArrayList(Scored).empty; defer scored.deinit(alloc);
    const wlen = seqLen(word); const plen = poss.len();
    for (0..plen) |i| {
        const cand = poss.getItem(i);
        const clen = seqLen(cand);
        const rqr = if (wlen + clen == 0) 1.0 else (2.0 * @as(f64, @floatFromInt(@min(wlen, clen)))) / @as(f64, @floatFromInt(wlen + clen));
        if (rqr >= cutoff and calcQuickRatio(cand, word) >= cutoff) {
            const r = try calcRatio(alloc, Dynamic.initNone(), cand, word);
            if (r >= cutoff) try scored.append(alloc, .{ .score = r, .idx = i, .item = cand });
        }
    }
    std.mem.sort(Scored, scored.items, {}, struct {
        fn gt(_: void, x: Scored, y: Scored) bool { return if (x.score != y.score) x.score > y.score else x.idx < y.idx; }
    }.gt);
    var res = std.ArrayList(Dynamic).empty;
    const take: usize = @intCast(@min(@as(u64, scored.items.len), @as(u64, @intCast(n_max))));
    for (scored.items[0..take]) |s| try res.append(alloc, s.item);
    return Dynamic.initList(res);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "SequenceMatcher")) return .{ .value = .{ .func_type_slice = fn_SequenceMatcher } };
    if (std.mem.eql(u8, attr, "unified_diff")) return .{ .value = .{ .func_type_slice = fn_unified_diff } };
    if (std.mem.eql(u8, attr, "context_diff")) return .{ .value = .{ .func_type_slice = fn_context_diff } };
    if (std.mem.eql(u8, attr, "ndiff")) return .{ .value = .{ .func_type_slice = fn_ndiff } };
    if (std.mem.eql(u8, attr, "get_close_matches")) return .{ .value = .{ .func_type_slice = fn_get_close_matches } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
