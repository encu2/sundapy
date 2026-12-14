const std = @import("std");
const ast = @import("../../core/ast.zig");
const diag = @import("diagnostic.zig");
const lat = @import("memory_lattice.zig");

const Env = lat.Env;

// ============================================================================
// Expression, Release, Aliasing & Read Checks for MemoryVerifier
// ============================================================================

pub fn failVar(v: anytype, span: ast.Span, code: []const u8, comptime fmt: []const u8, name: []const u8, hint: []const u8) void {
    var buf: [192]u8 = undefined;
    const msg = std.fmt.bufPrint(&buf, fmt, .{name}) catch fmt;
    diag.emit(v.file_path, v.source, span, .err, code, msg, hint);
}

pub fn handleRelease(v: anytype, target: []const u8, idempotent: bool, only_known_res: bool, span: ast.Span, env: *Env, in_strict: bool) anyerror!void {
    const info = env.getPtr(target) orelse return;
    if (only_known_res and info.kind == .none) return;
    if (in_strict and info.life == .uninit) {
        failVar(v, span, "E0381", "cannot free/close uninitialized variable '{s}'", target, "initialize before releasing (or pass --unsafe)");
        return error.UninitializedRead;
    }
    if (in_strict and (info.life == .moved or info.life == .maybe_moved)) {
        failVar(v, span, "E0382", "cannot free/close moved value '{s}'", target, "ownership was transferred (or pass --unsafe)");
        return error.UseAfterMove;
    }
    if (info.borrowed_mut or info.borrowed_imm > 0) {
        diag.emit(v.file_path, v.source, span, .err, "E0502", "cannot free/close value while it is borrowed", "end active borrows before releasing, or pass --unsafe");
        return error.BorrowConflict;
    }
    const aid = info.alias_id;
    if (v.in_errdefer) {
        if (!idempotent and (info.life == .freed or info.life == .maybe_freed)) {
            failVar(v, span, "E0384", "double-free detected on '{s}'", target, "ensure the handle is freed exactly once (or pass --unsafe)");
            return error.DoubleFree;
        }
        return;
    }
    if (v.in_defer) {
        info.deferred = true;
        if (aid != 0) lat.setAliasDeferred(env, aid);
        return;
    }
    if (!idempotent and (info.life == .freed or info.life == .maybe_freed)) {
        failVar(v, span, "E0384", "double-free detected on '{s}'", target, "ensure the handle is freed exactly once (or pass --unsafe)");
        return error.DoubleFree;
    }
    info.life = .freed;
    if (aid != 0) lat.setAliasLife(env, aid, .freed);
}

inline fn isIdentStart(c: u8) bool {
    return (c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z') or c == '_';
}
inline fn isIdentCont(c: u8) bool {
    return isIdentStart(c) or (c >= '0' and c <= '9');
}

fn checkFStringExpr(v: anytype, expr: []const u8, span: ast.Span, env: *const Env, in_strict: bool) anyerror!void {
    var i: usize = 0;
    var quote: u8 = 0;
    while (i < expr.len) {
        const c = expr[i];
        if (quote != 0) {
            if (c == '\\' and i + 1 < expr.len) i += 2 else { if (c == quote) quote = 0; i += 1; }
            continue;
        }
        if (c == '"' or c == '\'') { quote = c; i += 1; continue; }
        if (isIdentStart(c)) {
            const start = i;
            i += 1;
            while (i < expr.len and isIdentCont(expr[i])) : (i += 1) {}
            if (start > 0 and expr[start - 1] == '.') continue;
            const tok = expr[start..i];
            if (std.mem.startsWith(u8, expr[i..], ".closed") and (i + 7 == expr.len or !isIdentCont(expr[i + 7]))) {
                if (env.get(tok)) |ti| if (ti.life == .freed or ti.life == .maybe_freed) continue;
            }
            try checkReadVar(v, tok, span, env, in_strict);
            continue;
        }
        i += 1;
    }
}

fn checkFString(v: anytype, raw: []const u8, span: ast.Span, env: *const Env, in_strict: bool) anyerror!void {
    var i: usize = 0;
    while (i < raw.len) : (i += 1) {
        if (raw[i] == '{') {
            if (i + 1 < raw.len and raw[i + 1] == '{') { i += 1; continue; }
            const start = i + 1;
            var depth: usize = 1;
            var end = start;
            var expr_end: ?usize = null;
            var quote: u8 = 0;
            while (end < raw.len and depth > 0) : (end += 1) {
                const ch = raw[end];
                if (quote != 0) {
                    if (ch == '\\' and end + 1 < raw.len) end += 1 else if (ch == quote) quote = 0;
                    continue;
                }
                if (ch == '"' or ch == '\'') { quote = ch; continue; }
                if (ch == '{' or ch == '(' or ch == '[') depth += 1
                else if (ch == '}' or ch == ')' or ch == ']') {
                    depth -= 1;
                    if (depth == 0 and ch == '}') break;
                } else if (depth == 1 and expr_end == null) {
                    if (ch == ':' or (ch == '!' and (end + 1 >= raw.len or raw[end + 1] != '='))) expr_end = end;
                }
            }
            const seg = raw[start..(expr_end orelse end)];
            // Avoid false positives on comprehension-local target names inside `{[x for x in xs]}`
            if (std.mem.indexOf(u8, seg, " for ") == null) try checkFStringExpr(v, seg, span, env, in_strict);
            i = end;
        } else if (raw[i] == '}' and i + 1 < raw.len and raw[i + 1] == '}') {
            i += 1;
        }
    }
}

pub fn bindIterNames(target: []const u8, env: *Env, region: usize) !void {
    var it = std.mem.splitScalar(u8, target, ',');
    while (it.next()) |part| {
        const nm = std.mem.trim(u8, part, " \t()[]*");
        if (nm.len > 0) try env.put(nm, .{ .life = .alive, .is_copy = true, .declared_region = region });
    }
}

fn checkCompClauses(v: anytype, clauses: []const ast.CompClause, comp_env: *Env, in_strict: bool, region: usize) anyerror!void {
    for (clauses) |cl| {
        try checkExpr(v, cl.iterable, comp_env, in_strict, region);
        try bindIterNames(cl.target, comp_env, region);
        if (cl.condition) |cond| try checkExpr(v, cond, comp_env, in_strict, region);
    }
}

pub fn checkArenaEscapeStore(v: anytype, target: *const ast.Node, value: *const ast.Node, env: *const Env, region: usize, span: ast.Span, msg: []const u8) anyerror!void {
    if (region == 0 or target.* != .identifier) return;
    const tgt_reg = if (env.get(target.identifier.name)) |info| info.declared_region else 0;
    if (lat.exprRegion(value, env, region) > tgt_reg) {
        diag.emit(v.file_path, v.source, span, .err, "E0597", msg, "keep arena references inside `with arena():` (or pass --unsafe)");
        return error.DanglingArenaReference;
    }
}

fn isKnownFreeReceiver(name: []const u8) bool {
    return std.mem.eql(u8, name, "ffi") or std.mem.eql(u8, name, "gpu") or
        std.mem.eql(u8, name, "libc") or std.mem.eql(u8, name, "c") or std.mem.eql(u8, name, "stdlib");
}

pub fn checkReadVar(v: anytype, name: []const u8, span: ast.Span, env: *const Env, in_strict: bool) anyerror!void {
    const info = env.get(name) orelse return;
    if (info.life == .freed or info.life == .maybe_freed) {
        if (info.life == .maybe_freed and info.kind == .none) return;
        if (v.try_except_depth > 0 and (info.kind == .file_handle or info.kind == .socket_handle)) return;
        failVar(v, span, "E0383", "use-after-free/close detected on '{s}'", name, "do not use a handle after freeing/closing it (or pass --unsafe)");
        return error.UseAfterFree;
    }
    if (in_strict and (info.life == .moved or info.life == .maybe_moved)) {
        failVar(v, span, "E0382", "use of moved value '{s}'", name, "value may have been moved on a preceding branch (or pass --unsafe)");
        return error.UseAfterMove;
    }
    if (in_strict and info.life == .uninit) {
        failVar(v, span, "E0381", "use of possibly uninitialized variable '{s}'", name, "initialize on every branch before reading (or pass --unsafe)");
        return error.UninitializedRead;
    }
}

fn checkCallAliasing(v: anytype, args: []const *ast.Node, span: ast.Span) anyerror!void {
    var muts: [16][]const u8 = undefined;
    var mn: usize = 0;
    for (args) |arg| {
        if (arg.* == .call and arg.call.callee.* == .identifier and
            std.mem.eql(u8, arg.call.callee.identifier.name, "borrow_mut") and
            arg.call.args.items.len == 1 and arg.call.args.items[0].* == .identifier)
        {
            const nm = arg.call.args.items[0].identifier.name;
            for (muts[0..mn]) |prev| if (std.mem.eql(u8, prev, nm)) {
                diag.emit(v.file_path, v.source, span, .err, "E0502", "multiple mutable borrows of the same variable in a single call", "pass only one `borrow_mut(x)` at a time (or pass --unsafe)");
                return error.BorrowConflict;
            };
            if (mn < muts.len) {
                muts[mn] = nm;
                mn += 1;
            }
        }
    }
    if (mn == 0) return;
    for (args) |arg| {
        const nm: ?[]const u8 = if (arg.* == .identifier)
            arg.identifier.name
        else if (arg.* == .call and arg.call.callee.* == .identifier and
            std.mem.eql(u8, arg.call.callee.identifier.name, "borrow") and
            arg.call.args.items.len == 1 and arg.call.args.items[0].* == .identifier)
            arg.call.args.items[0].identifier.name
        else
            null;
        if (nm) |n| for (muts[0..mn]) |prev| if (std.mem.eql(u8, prev, n)) {
            diag.emit(v.file_path, v.source, span, .err, "E0502", "cannot mix immutable and mutable borrow of the same variable in one call", "split the accesses across separate statements (or pass --unsafe)");
            return error.BorrowConflict;
        };
    }
}

pub fn checkExpr(v: anytype, node: *const ast.Node, env: *Env, in_strict: bool, region: usize) anyerror!void {
    switch (node.*) {
        .identifier => |id| try checkReadVar(v, id.name, id.span, env, in_strict),
        .getattr => |g| {
            if (std.mem.eql(u8, g.attr, "closed") and g.target.* == .identifier) {
                if (env.get(g.target.identifier.name)) |info| {
                    if (info.life == .freed or info.life == .maybe_freed) return;
                }
            }
            try checkExpr(v, g.target, env, in_strict, region);
        },
        .call => |c| {
            if (lat.hasNegativeAllocSize(node, c.args.items)) {
                diag.emit(v.file_path, v.source, c.span, .err, "E0605", "negative allocation size rejected at compile time", "pass a non-negative size (or pass --unsafe)");
                return error.NegativeAllocationSize;
            }
            if (c.callee.* == .identifier and c.args.items.len == 1 and c.args.items[0].* == .identifier) {
                const cn = c.callee.identifier.name;
                const is_user = if (v.user_defs) |ud| ud.contains(cn) else false;
                if (!is_user and (std.mem.eql(u8, cn, "free") or std.mem.eql(u8, cn, "deinit"))) {
                    return handleRelease(v, c.args.items[0].identifier.name, false, !in_strict, c.span, env, in_strict);
                }
                if (in_strict and std.mem.eql(u8, cn, "move")) {
                    const sn = c.args.items[0].identifier.name;
                    try checkReadVar(v, sn, c.span, env, in_strict);
                    if (env.getPtr(sn)) |sv| if (!sv.is_copy) {
                        sv.life = .moved;
                        sv.escaped = true;
                        if (sv.alias_id != 0) lat.setAliasEscaped(env, sv.alias_id);
                    };
                    return;
                }
            }
            if (c.callee.* == .getattr and c.callee.getattr.target.* == .identifier and
                isKnownFreeReceiver(c.callee.getattr.target.identifier.name) and
                !env.contains(c.callee.getattr.target.identifier.name) and
                (std.mem.eql(u8, c.callee.getattr.attr, "free") or std.mem.eql(u8, c.callee.getattr.attr, "dealloc")) and
                c.args.items.len == 1 and c.args.items[0].* == .identifier)
            {
                return handleRelease(v, c.args.items[0].identifier.name, false, false, c.span, env, in_strict);
            }
            if (in_strict) try checkCallAliasing(v, c.args.items, c.span);
            try checkExpr(v, c.callee, env, in_strict, region);
            for (c.args.items) |a| try checkExpr(v, a, env, in_strict, region);
            for (c.kwargs.items) |kw| try checkExpr(v, kw.value, env, in_strict, region);
        },
        .method_call => |m| {
            if (lat.hasNegativeAllocSize(node, m.args.items)) {
                diag.emit(v.file_path, v.source, m.span, .err, "E0605", "negative allocation size rejected at compile time", "pass a non-negative size (or pass --unsafe)");
                return error.NegativeAllocationSize;
            }
            if (m.target.* == .identifier and isKnownFreeReceiver(m.target.identifier.name) and
                !env.contains(m.target.identifier.name) and
                (std.mem.eql(u8, m.method, "free") or std.mem.eql(u8, m.method, "dealloc")) and
                m.args.items.len == 1 and m.args.items[0].* == .identifier)
            {
                return handleRelease(v, m.args.items[0].identifier.name, false, false, m.span, env, in_strict);
            }
            if (m.target.* == .identifier and m.args.items.len == 0) {
                if (std.mem.eql(u8, m.method, "deinit")) return handleRelease(v, m.target.identifier.name, false, !in_strict, m.span, env, in_strict);
                // Only treat `.close()` as releasing an OS/memory handle (generators may call next() after close per PEP 342)
                if (std.mem.eql(u8, m.method, "close")) return handleRelease(v, m.target.identifier.name, true, true, m.span, env, in_strict);
                // Closed socket/file `.fileno()` safely returns -1 in Python
                if (std.mem.eql(u8, m.method, "fileno")) {
                    if (env.get(m.target.identifier.name)) |info| {
                        if ((info.kind == .socket_handle or info.kind == .file_handle) and (info.life == .freed or info.life == .maybe_freed)) return;
                    }
                }
            }
            if (std.mem.eql(u8, m.method, "append") or std.mem.eql(u8, m.method, "extend") or
                std.mem.eql(u8, m.method, "insert") or std.mem.eql(u8, m.method, "add"))
            {
                for (m.args.items) |a| {
                    lat.markEscaped(a, env);
                    if (in_strict) try checkArenaEscapeStore(v, m.target, a, env, region, m.span, "arena-scoped value escapes into outer container");
                }
            }
            try checkExpr(v, m.target, env, in_strict, region);
            for (m.args.items) |a| try checkExpr(v, a, env, in_strict, region);
            for (m.kwargs.items) |kw| try checkExpr(v, kw.value, env, in_strict, region);
        },
        .binary => |b| {
            try checkExpr(v, b.left, env, in_strict, region);
            try checkExpr(v, b.right, env, in_strict, region);
        },
        .unary => |u| try checkExpr(v, u.right, env, in_strict, region),
        .subscript => |s| {
            try checkExpr(v, s.target, env, in_strict, region);
            try checkExpr(v, s.index, env, in_strict, region);
        },
        .slice => |sl| {
            try checkExpr(v, sl.target, env, in_strict, region);
            if (sl.start) |st| try checkExpr(v, st, env, in_strict, region);
            if (sl.stop) |sp| try checkExpr(v, sp, env, in_strict, region);
            if (sl.step) |sk| try checkExpr(v, sk, env, in_strict, region);
        },
        .list_expr, .tuple_expr => |l| for (l.items.items) |it| try checkExpr(v, it, env, in_strict, region),
        .dict_expr => |d| {
            for (d.keys.items) |k| try checkExpr(v, k, env, in_strict, region);
            for (d.values.items) |val| try checkExpr(v, val, env, in_strict, region);
        },
        .ternary_expr => |t| {
            try checkExpr(v, t.condition, env, in_strict, region);
            try checkExpr(v, t.true_expr, env, in_strict, region);
            try checkExpr(v, t.false_expr, env, in_strict, region);
        },
        .await_expr => |a| try checkExpr(v, a.value, env, in_strict, region),
        .starred => |s| try checkExpr(v, s.value, env, in_strict, region),
        .safe_getattr => |g| try checkExpr(v, g.target, env, in_strict, region),
        .coalesce_expr => |c| {
            try checkExpr(v, c.left, env, in_strict, region);
            try checkExpr(v, c.right, env, in_strict, region);
        },
        .yield_expr => |y| if (y.value) |yv| {
            try checkExpr(v, yv, env, in_strict, region);
            lat.markEscaped(yv, env);
        },
        .assign_expr => |ae| {
            try checkExpr(v, ae.value, env, in_strict, region);
            if (ae.target.* == .identifier) {
                const ak = lat.classifyAlloc(ae.value);
                try env.put(ae.target.identifier.name, .{ .life = .alive, .kind = ak, .declared_region = region, .alloc_span = ae.span });
            }
        },
        .list_comp, .set_comp => |sc| {
            var ce = try env.clone();
            defer ce.deinit();
            try checkCompClauses(v, sc.clauses.items, &ce, in_strict, region);
            try checkExpr(v, sc.expression, &ce, in_strict, region);
        },
        .dict_comp => |dc| {
            var ce = try env.clone();
            defer ce.deinit();
            try checkCompClauses(v, dc.clauses.items, &ce, in_strict, region);
            try checkExpr(v, dc.key, &ce, in_strict, region);
            try checkExpr(v, dc.value, &ce, in_strict, region);
        },
        .lambda_expr => |lm| {
            var le = try env.clone();
            defer le.deinit();
            for (lm.params.items) |p| try le.put(p.name, .{ .life = .alive, .declared_region = region });
            try checkExpr(v, lm.body, &le, in_strict, region);
        },
        .fstring => |fs| try checkFString(v, fs.value, fs.span, env, in_strict),
        .tstring => |ts| try checkFString(v, ts.value, ts.span, env, in_strict),
        else => {},
    }
}
