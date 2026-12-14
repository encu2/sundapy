const std = @import("std");
const ast = @import("../../core/ast.zig");
const Transpiler = @import("../transpiler.zig").Transpiler;
const driver_runtime = @import("../driver_runtime.zig");
const strict_types = @import("../expr/expr_strict_types.zig");

pub const LocalVarInfo = struct {
    assign_count: usize = 0,
    top_level_decl: bool = false,
    has_read: bool = false,
    has_mutating_use: bool = false,
    has_addr_mut: bool = false,
    is_param: bool = false,
};

const WalkCtx = struct {
    map: *std.StringHashMap(LocalVarInfo),
    shadow: *std.ArrayList([]const u8),
    alloc: std.mem.Allocator,
    is_strict: bool,

    fn isShadowed(self: *const WalkCtx, name: []const u8) bool {
        for (self.shadow.items) |s| if (std.mem.eql(u8, s, name)) return true;
        return false;
    }

    fn getOrPut(self: *WalkCtx, name: []const u8) !?*LocalVarInfo {
        if (self.isShadowed(name)) return null;
        const res = try self.map.getOrPut(name);
        if (!res.found_existing) res.value_ptr.* = .{};
        return res.value_ptr;
    }

    fn markMutRead(self: *WalkCtx, node: *const ast.Node) !void {
        if (rootIdentName(node)) |rn| if (try self.getOrPut(rn)) |info| {
            info.has_mutating_use = true;
            info.has_read = true;
        };
    }

    fn bumpAssign(self: *WalkCtx, name: []const u8, depth: usize) !void {
        if (try self.getOrPut(name)) |info| {
            info.assign_count += 1;
            if (depth == 0 and info.assign_count == 1) info.top_level_decl = true;
        }
    }
};

fn markTargetAssign(ctx: *WalkCtx, target: *ast.Node, depth: usize) anyerror!void {
    switch (target.*) {
        .identifier => |id| try ctx.bumpAssign(id.name, depth),
        .starred => |s| try markTargetAssign(ctx, s.value, depth),
        .list_expr, .tuple_expr => |lt| for (lt.items.items) |it| try markTargetAssign(ctx, it, depth),
        else => {},
    }
}

fn walkMatchPattern(ctx: *WalkCtx, pat: *ast.Node) anyerror!void {
    switch (pat.*) {
        .identifier => |id| {
            if (std.mem.eql(u8, id.name, "_") or std.mem.eql(u8, id.name, "True") or
                std.mem.eql(u8, id.name, "False") or std.mem.eql(u8, id.name, "None")) return;
            try ctx.bumpAssign(id.name, 1);
        },
        .getattr => |g| try walkNode(ctx, g.target, 1),
        .starred => |s| try walkMatchPattern(ctx, s.value),
        .list_expr, .tuple_expr => |lt| for (lt.items.items) |it| try walkMatchPattern(ctx, it),
        .dict_expr => |d| {
            for (d.keys.items) |k| try walkNode(ctx, k, 1);
            for (d.values.items) |v| try walkMatchPattern(ctx, v);
        },
        .call => |c| {
            try walkNode(ctx, c.callee, 1);
            for (c.args.items) |a| try walkMatchPattern(ctx, a);
            for (c.kwargs.items) |kw| try walkMatchPattern(ctx, kw.value);
        },
        .binary => |b| { try walkMatchPattern(ctx, b.left); try walkMatchPattern(ctx, b.right); },
        .assign_expr => |ae| { try walkMatchPattern(ctx, ae.target); try walkMatchPattern(ctx, ae.value); },
        else => {},
    }
}

fn pushCommaNames(ctx: *WalkCtx, raw_list: []const u8) !void {
    var it = std.mem.splitSequence(u8, raw_list, ",");
    while (it.next()) |raw| {
        const nm = std.mem.trim(u8, raw, " ()[]*\t\r\n");
        if (nm.len > 0) try ctx.shadow.append(ctx.alloc, nm);
    }
}

fn collectInnerAssigned(stmts: []const *ast.Node, shadow: *std.ArrayList([]const u8), nonlocals: *std.StringHashMap(bool), alloc: std.mem.Allocator) anyerror!void {
    for (stmts) |s| if (s.* == .nonlocal_decl) {
        var it = std.mem.splitSequence(u8, s.nonlocal_decl.name, ",");
        while (it.next()) |raw| {
            const nm = std.mem.trim(u8, raw, " \t\r\n");
            if (nm.len > 0) try nonlocals.put(nm, true);
        }
    };
    for (stmts) |s| switch (s.*) {
        .assign => |a| if (!nonlocals.contains(a.target)) try shadow.append(alloc, a.target),
        .const_assign => |a| if (!nonlocals.contains(a.target)) try shadow.append(alloc, a.target),
        .ann_decl => |a| if (!nonlocals.contains(a.target)) try shadow.append(alloc, a.target),
        .def_stmt => |d| if (!nonlocals.contains(d.name)) try shadow.append(alloc, d.name),
        .if_stmt => |ifs| {
            try collectInnerAssigned(ifs.then_branch.items, shadow, nonlocals, alloc);
            for (ifs.elifs.items) |el| try collectInnerAssigned(el.then_branch.items, shadow, nonlocals, alloc);
            if (ifs.else_branch) |eb| try collectInnerAssigned(eb.items, shadow, nonlocals, alloc);
        },
        .while_stmt => |w| try collectInnerAssigned(w.body.items, shadow, nonlocals, alloc),
        .for_stmt => |f| try collectInnerAssigned(f.body.items, shadow, nonlocals, alloc),
        else => {},
    };
}

fn rootIdentName(node: *const ast.Node) ?[]const u8 {
    return switch (node.*) {
        .identifier => |id| id.name,
        .getattr => |g| rootIdentName(g.target),
        .subscript => |s| rootIdentName(s.target),
        else => null,
    };
}

fn scanInterpReads(ctx: *WalkCtx, raw: []const u8) !void {
    var i: usize = 0;
    while (i < raw.len) : (i += 1) {
        if (raw[i] != '{') continue;
        if (i + 1 < raw.len and raw[i + 1] == '{') { i += 1; continue; }
        i += 1;
        var depth: usize = 1;
        while (i < raw.len and depth > 0) : (i += 1) {
            const c = raw[i];
            if (c == '{') { depth += 1; continue; }
            if (c == '}') { depth -= 1; continue; }
            if ((c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z') or c == '_') {
                const start = i;
                while (i + 1 < raw.len) {
                    const nc = raw[i + 1];
                    if ((nc >= 'a' and nc <= 'z') or (nc >= 'A' and nc <= 'Z') or (nc >= '0' and nc <= '9') or nc == '_') i += 1 else break;
                }
                if (try ctx.getOrPut(raw[start .. i + 1])) |info| info.has_read = true;
            }
        }
    }
}

fn isReadOnlyDynBuiltin(name: []const u8) bool {
    const ro = [_][]const u8{ "print", "len", "range", "int", "float", "str", "bool", "abs", "min", "max", "type", "isinstance" };
    for (ro) |b| if (std.mem.eql(u8, name, b)) return true;
    return false;
}

fn walkCompClauses(ctx: *WalkCtx, clauses: []const ast.CompClause, depth: usize) anyerror!void {
    for (clauses) |cl| {
        try walkNode(ctx, cl.iterable, depth + 1);
        try pushCommaNames(ctx, cl.target);
        if (cl.condition) |cond| try walkNode(ctx, cond, depth + 1);
    }
}

fn walkNode(ctx: *WalkCtx, node: *ast.Node, depth: usize) anyerror!void {
    switch (node.*) {
        .identifier => |id| if (try ctx.getOrPut(id.name)) |info| { info.has_read = true; },
        .fstring => |fs| try scanInterpReads(ctx, fs.value),
        .tstring => |ts| try scanInterpReads(ctx, ts.value),
        .assign => |a| { try walkNode(ctx, a.value, depth); try ctx.bumpAssign(a.target, depth); },
        .ann_decl => |ad| try ctx.bumpAssign(ad.target, depth),
        .const_assign => |ca| { try walkNode(ctx, ca.value, depth); try ctx.bumpAssign(ca.target, 1); },
        .tuple_assign => |ta| { try walkNode(ctx, ta.value, depth); for (ta.targets.items) |t| try markTargetAssign(ctx, t, depth); },
        .chained_assign => |ca| { try walkNode(ctx, ca.value, depth); for (ca.targets.items) |t| try markTargetAssign(ctx, t, depth); },
        .assign_expr => |ae| { try walkNode(ctx, ae.value, depth); try markTargetAssign(ctx, ae.target, depth); },
        .subscript_assign => |sa| {
            if (sa.target.* == .identifier) {
                if (try ctx.getOrPut(sa.target.identifier.name)) |info| {
                    info.has_mutating_use = true; info.has_addr_mut = true; info.has_read = true;
                }
            } else try ctx.markMutRead(sa.target);
            try walkNode(ctx, sa.target, depth);
            try walkNode(ctx, sa.index, depth);
            try walkNode(ctx, sa.value, depth);
        },
        .slice_assign => |sa| {
            try ctx.markMutRead(sa.target);
            try walkNode(ctx, sa.target, depth);
            if (sa.start) |s| try walkNode(ctx, s, depth); if (sa.stop) |s| try walkNode(ctx, s, depth); if (sa.step) |s| try walkNode(ctx, s, depth);
            try walkNode(ctx, sa.value, depth);
        },
        .setattr => |sa| { try ctx.markMutRead(sa.target); try walkNode(ctx, sa.target, depth); try walkNode(ctx, sa.value, depth); },
        .del_stmt => |d| { try ctx.markMutRead(d.target); try walkNode(ctx, d.target, depth); },
        .method_call => |m| {
            try ctx.markMutRead(m.target);
            try walkNode(ctx, m.target, depth);
            for (m.args.items) |arg| {
                if (!ctx.is_strict and arg.* == .identifier) if (try ctx.getOrPut(arg.identifier.name)) |info| { info.has_mutating_use = true; };
                try walkNode(ctx, arg, depth);
            }
            for (m.kwargs.items) |kw| try walkNode(ctx, kw.value, depth);
        },
        .call => |c| {
            try walkNode(ctx, c.callee, depth);
            const is_borrow = c.callee.* == .identifier and
                (std.mem.eql(u8, c.callee.identifier.name, "borrow") or std.mem.eql(u8, c.callee.identifier.name, "borrow_mut"));
            const dyn_wb = !ctx.is_strict and !(c.callee.* == .identifier and isReadOnlyDynBuiltin(c.callee.identifier.name));
            for (c.args.items) |arg| {
                if (arg.* == .identifier and (is_borrow or dyn_wb)) {
                    if (try ctx.getOrPut(arg.identifier.name)) |info| {
                        info.has_mutating_use = true;
                        if (is_borrow) info.has_addr_mut = true;
                    }
                }
                try walkNode(ctx, arg, depth);
            }
            for (c.kwargs.items) |kw| try walkNode(ctx, kw.value, depth);
        },
        .unary => |u| try walkNode(ctx, u.right, depth),
        .binary => |b| { try walkNode(ctx, b.left, depth); try walkNode(ctx, b.right, depth); },
        .getattr => |g| try walkNode(ctx, g.target, depth),
        .safe_getattr => |g| try walkNode(ctx, g.target, depth),
        .coalesce_expr => |c| { try walkNode(ctx, c.left, depth); try walkNode(ctx, c.right, depth); },
        .subscript => |s| { try walkNode(ctx, s.target, depth); try walkNode(ctx, s.index, depth); },
        .slice => |s| {
            try walkNode(ctx, s.target, depth);
            if (s.start) |x| try walkNode(ctx, x, depth); if (s.stop) |x| try walkNode(ctx, x, depth); if (s.step) |x| try walkNode(ctx, x, depth);
        },
        .ternary_expr => |t| { try walkNode(ctx, t.condition, depth); try walkNode(ctx, t.true_expr, depth); try walkNode(ctx, t.false_expr, depth); },
        .list_expr, .tuple_expr, .compound_stmt => |l| for (l.items.items) |it| try walkNode(ctx, it, depth),
        .dict_expr => |d| { for (d.keys.items) |k| try walkNode(ctx, k, depth); for (d.values.items) |v| try walkNode(ctx, v, depth); },
        .list_comp, .set_comp => |sc| {
            const base = ctx.shadow.items.len;
            defer ctx.shadow.items.len = base;
            try walkCompClauses(ctx, sc.clauses.items, depth);
            try walkNode(ctx, sc.expression, depth + 1);
        },
        .dict_comp => |dc| {
            const base = ctx.shadow.items.len;
            defer ctx.shadow.items.len = base;
            try walkCompClauses(ctx, dc.clauses.items, depth);
            try walkNode(ctx, dc.key, depth + 1);
            try walkNode(ctx, dc.value, depth + 1);
        },
        .starred => |s| try walkNode(ctx, s.value, depth),
        .await_expr => |a| try walkNode(ctx, a.value, depth),
        .return_stmt => |r| if (r.value) |v| try walkNode(ctx, v, depth),
        .yield_stmt => |y| if (y.value) |v| try walkNode(ctx, v, depth),
        .yield_expr => |y| if (y.value) |v| try walkNode(ctx, v, depth),
        .assert_stmt => |a| { try walkNode(ctx, a.condition, depth); if (a.message) |m| try walkNode(ctx, m, depth); },
        .raise_stmt => |r| { if (r.value) |v| try walkNode(ctx, v, depth); if (r.from_exc) |f| try walkNode(ctx, f, depth); },
        .if_stmt => |ifs| {
            try walkNode(ctx, ifs.condition, depth);
            for (ifs.then_branch.items) |s| try walkNode(ctx, s, depth + 1);
            for (ifs.elifs.items) |el| {
                try walkNode(ctx, el.condition, depth + 1);
                for (el.then_branch.items) |s| try walkNode(ctx, s, depth + 1);
            }
            if (ifs.else_branch) |eb| for (eb.items) |s| try walkNode(ctx, s, depth + 1);
        },
        .while_stmt => |w| {
            try walkNode(ctx, w.condition, depth);
            for (w.body.items) |s| try walkNode(ctx, s, depth + 1);
            if (w.else_body) |eb| for (eb.items) |s| try walkNode(ctx, s, depth + 1);
        },
        .for_stmt => |f| {
            try walkNode(ctx, f.iterable, depth);
            var it = std.mem.splitSequence(u8, f.iterator, ",");
            while (it.next()) |raw| {
                const nm = std.mem.trim(u8, raw, " ()[]*\t\r\n");
                if (nm.len > 0) try ctx.bumpAssign(nm, 1);
            }
            for (f.body.items) |s| try walkNode(ctx, s, depth + 1);
            if (f.else_body) |eb| for (eb.items) |s| try walkNode(ctx, s, depth + 1);
        },
        .with_stmt => |w| {
            try walkNode(ctx, w.context_expr, depth);
            if (w.as_name) |an| try ctx.bumpAssign(an, 1);
            for (w.body.items) |s| try walkNode(ctx, s, depth + 1);
        },
        .try_stmt => |t| {
            for (t.body.items) |s| try walkNode(ctx, s, depth + 1);
            for (t.except_clauses.items) |ec| {
                if (ec.except_as) |ea| try ctx.bumpAssign(ea, 1);
                for (ec.body.items) |s| try walkNode(ctx, s, depth + 1);
            }
            if (t.except_as) |ea| try ctx.bumpAssign(ea, 1);
            if (t.except_branch) |eb| for (eb.items) |s| try walkNode(ctx, s, depth + 1);
            if (t.else_branch) |eb| for (eb.items) |s| try walkNode(ctx, s, depth + 1);
            if (t.finally_branch) |fb| for (fb.items) |s| try walkNode(ctx, s, depth + 1);
        },
        .match_stmt => |m| {
            try walkNode(ctx, m.subject, depth);
            for (m.cases.items) |c| {
                try walkMatchPattern(ctx, c.pattern);
                if (c.as_name) |an| try ctx.bumpAssign(an, 1);
                if (c.guard) |g| try walkNode(ctx, g, depth + 1);
                for (c.body.items) |s| try walkNode(ctx, s, depth + 1);
            }
        },
        .defer_stmt => |d| for (d.body.items) |s| try walkNode(ctx, s, depth + 1),
        .errdefer_stmt => |d| for (d.body.items) |s| try walkNode(ctx, s, depth + 1),
        .def_stmt => |d| {
            try ctx.bumpAssign(d.name, 1);
            const base = ctx.shadow.items.len;
            defer ctx.shadow.items.len = base;
            for (d.params.items) |p| try ctx.shadow.append(ctx.alloc, p.name);
            var nonlocals = std.StringHashMap(bool).init(ctx.alloc);
            defer nonlocals.deinit();
            try collectInnerAssigned(d.body.items, ctx.shadow, &nonlocals, ctx.alloc);
            for (d.body.items) |s| try walkNode(ctx, s, depth + 1);
        },
        .lambda_expr => |l| {
            const base = ctx.shadow.items.len;
            defer ctx.shadow.items.len = base;
            for (l.params.items) |p| try ctx.shadow.append(ctx.alloc, p.name);
            try walkNode(ctx, l.body, depth + 1);
        },
        .class_stmt => |c| for (c.methods.items) |s| try walkNode(ctx, s, depth + 1),
        else => {},
    }
}

pub fn analyzeFnBody(allocator: std.mem.Allocator, stmts: []const *ast.Node, params: []const ast.Param, is_strict: bool, local_deinit_vars: ?*const std.StringHashMap(bool)) !std.StringHashMap(LocalVarInfo) {
    var map = std.StringHashMap(LocalVarInfo).init(allocator);
    errdefer map.deinit();
    var shadow: std.ArrayList([]const u8) = .empty;
    defer shadow.deinit(allocator);
    var ctx = WalkCtx{ .map = &map, .shadow = &shadow, .alloc = allocator, .is_strict = is_strict };
    for (params) |p| if (try ctx.getOrPut(p.name)) |info| { info.is_param = true; };
    for (stmts) |s| try walkNode(&ctx, s, 0);
    if (local_deinit_vars) |ldv| {
        var it = ldv.keyIterator();
        while (it.next()) |k| if (try ctx.getOrPut(k.*)) |info| { info.has_mutating_use = true; };
    }
    return map;
}

pub fn isParamMutated(local_info: *const std.StringHashMap(LocalVarInfo), name: []const u8) bool {
    const info = local_info.get(name) orelse return false;
    return info.assign_count > 0 or info.has_mutating_use;
}

pub fn canEmitConstLocal(self: *const Transpiler, target_name: []const u8, mapped_type_opt: ?[]const u8) bool {
    const fli = self.fn_local_info orelse return false;
    if (!self.is_strict and self.local_deinit_vars != null and self.local_deinit_vars.?.contains(target_name)) return false;
    const info = fli.get(target_name) orelse return false;
    if (info.is_param or info.assign_count != 1 or info.has_mutating_use or !info.has_read) return false;
    if (self.is_strict) {
        const mt = mapped_type_opt orelse return false;
        return strict_types.isConstSafeStrictType(mt);
    }
    return true;
}

pub fn needsSuppressUnused(self: *const Transpiler, target_name: []const u8, is_const: bool) bool {
    const fli = self.fn_local_info orelse return true;
    const info = fli.get(target_name) orelse return true;
    if (is_const) return !info.has_read;
    const zig_mutated = (info.top_level_decl and info.assign_count >= 2) or info.has_addr_mut;
    return !(info.has_read and zig_mutated);
}

fn analyzeStmtsOne(allocator: std.mem.Allocator, stmts: []const *ast.Node, name: []const u8, is_strict: bool) !?LocalVarInfo {
    var map = std.StringHashMap(LocalVarInfo).init(allocator);
    defer map.deinit();
    var shadow: std.ArrayList([]const u8) = .empty;
    defer shadow.deinit(allocator);
    var ctx = WalkCtx{ .map = &map, .shadow = &shadow, .alloc = allocator, .is_strict = is_strict };
    for (stmts) |s| try walkNode(&ctx, s, 1);
    return map.get(name);
}

pub fn isVarMutatedInStmts(allocator: std.mem.Allocator, stmts: []const *ast.Node, name: []const u8, is_strict: bool) !bool {
    const info = (try analyzeStmtsOne(allocator, stmts, name, is_strict)) orelse return false;
    return info.assign_count > 0 or info.has_mutating_use;
}

pub fn canUseCaptureLoopVar(allocator: std.mem.Allocator, body: []const *ast.Node, name: []const u8, is_strict: bool) !bool {
    const info = (try analyzeStmtsOne(allocator, body, name, is_strict)) orelse return false;
    return info.has_read and info.assign_count == 0 and !info.has_mutating_use;
}

pub fn insertUnusedParamDiscards(allocator: std.mem.Allocator, out: *std.ArrayList(u8), insert_pos: usize, indent_level: usize, param_names: []const []const u8) !void {
    if (param_names.len == 0 or insert_pos > out.items.len) return;
    var prefix: std.ArrayList(u8) = .empty;
    defer prefix.deinit(allocator);
    const body = out.items[insert_pos..];
    for (param_names) |pn| {
        if (!driver_runtime.hasBareIdent(body, pn)) {
            for (0..indent_level) |_| try prefix.appendSlice(allocator, "    ");
            try prefix.print(allocator, "_ = {s};\n", .{pn});
        }
    }
    if (prefix.items.len > 0) try out.insertSlice(allocator, insert_pos, prefix.items);
}
