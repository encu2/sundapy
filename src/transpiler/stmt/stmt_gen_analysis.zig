const std = @import("std");
const ast = @import("../../core/ast.zig");
const Transpiler = @import("../transpiler.zig").Transpiler;
const def_vars = @import("stmt_def_vars.zig");

pub fn hasGenYield(node: *ast.Node) bool {
    switch (node.*) {
        .yield_stmt, .yield_expr => return true,
        .def_stmt, .class_stmt, .lambda_expr => return false,
        .unary => |u| return hasGenYield(u.right),
        .binary => |b| return hasGenYield(b.left) or hasGenYield(b.right),
        .ternary_expr => |t| return hasGenYield(t.condition) or hasGenYield(t.true_expr) or hasGenYield(t.false_expr),
        .call => |c| {
            if (hasGenYield(c.callee)) return true;
            for (c.args.items) |a| if (hasGenYield(a)) return true;
            for (c.kwargs.items) |k| if (hasGenYield(k.value)) return true;
            return false;
        },
        .method_call => |m| {
            if (hasGenYield(m.target)) return true;
            for (m.args.items) |a| if (hasGenYield(a)) return true;
            for (m.kwargs.items) |k| if (hasGenYield(k.value)) return true;
            return false;
        },
        .getattr => |g| return hasGenYield(g.target),
        .safe_getattr => |g| return hasGenYield(g.target),
        .coalesce_expr => |c| return hasGenYield(c.left) or hasGenYield(c.right),
        .await_expr => |aw| return hasGenYield(aw.value),
        .assign_expr => |ae| return hasGenYield(ae.value),
        .starred => |s| return hasGenYield(s.value),
        .subscript => |s| return hasGenYield(s.target) or hasGenYield(s.index),
        .slice => |s| return hasGenYield(s.target) or optYield(s.start) or optYield(s.stop) or optYield(s.step),
        .list_expr, .tuple_expr, .compound_stmt => |l| return sliceHasGenYield(l.items.items),
        .dict_expr => |d| return sliceHasGenYield(d.keys.items) or sliceHasGenYield(d.values.items),
        .assign => |a| return hasGenYield(a.value),
        .const_assign => |ca| return hasGenYield(ca.value),
        .tuple_assign => |t| return hasGenYield(t.value),
        .chained_assign => |ca| return hasGenYield(ca.value),
        .subscript_assign => |s| return hasGenYield(s.target) or hasGenYield(s.index) or hasGenYield(s.value),
        .slice_assign => |s| return hasGenYield(s.target) or hasGenYield(s.value) or optYield(s.start) or optYield(s.stop) or optYield(s.step),
        .setattr => |s| return hasGenYield(s.target) or hasGenYield(s.value),
        .return_stmt => |r| return optYield(r.value),
        .raise_stmt => |r| return optYield(r.value) or optYield(r.from_exc),
        .assert_stmt => |a| return hasGenYield(a.condition) or optYield(a.message),
        .if_stmt => |ifs| {
            if (hasGenYield(ifs.condition) or sliceHasGenYield(ifs.then_branch.items)) return true;
            for (ifs.elifs.items) |eb| if (hasGenYield(eb.condition) or sliceHasGenYield(eb.then_branch.items)) return true;
            return if (ifs.else_branch) |eb| sliceHasGenYield(eb.items) else false;
        },
        .while_stmt => |w| return hasGenYield(w.condition) or sliceHasGenYield(w.body.items) or (if (w.else_body) |eb| sliceHasGenYield(eb.items) else false),
        .for_stmt => |f| return hasGenYield(f.iterable) or sliceHasGenYield(f.body.items) or (if (f.else_body) |eb| sliceHasGenYield(eb.items) else false),
        .with_stmt => |w| return hasGenYield(w.context_expr) or sliceHasGenYield(w.body.items),
        .try_stmt => |t| {
            if (sliceHasGenYield(t.body.items)) return true;
            for (t.except_clauses.items) |c| if (sliceHasGenYield(c.body.items)) return true;
            if (t.except_branch) |eb| if (sliceHasGenYield(eb.items)) return true;
            if (t.else_branch) |elb| if (sliceHasGenYield(elb.items)) return true;
            return if (t.finally_branch) |fb| sliceHasGenYield(fb.items) else false;
        },
        .match_stmt => |m| {
            if (hasGenYield(m.subject)) return true;
            for (m.cases.items) |c| if (sliceHasGenYield(c.body.items)) return true;
            return false;
        },
        else => return false,
    }
}

fn optYield(n: ?*ast.Node) bool {
    return if (n) |v| hasGenYield(v) else false;
}

pub fn sliceHasGenYield(stmts: []const *ast.Node) bool {
    for (stmts) |s| if (hasGenYield(s)) return true;
    return false;
}

pub fn sliceHasGenCtrl(stmts: []const *ast.Node) bool {
    for (stmts) |s| if (hasGenCtrl(s)) return true;
    return false;
}

pub fn hasGenCtrl(node: *ast.Node) bool {
    if (hasGenYield(node)) return true;
    return switch (node.*) {
        .return_stmt, .break_stmt, .continue_stmt => true,
        .raise_stmt => |r| r.value == null,
        .compound_stmt => |cs| sliceHasGenCtrl(cs.items.items),
        .if_stmt => |ifs| blk: {
            if (sliceHasGenCtrl(ifs.then_branch.items)) break :blk true;
            for (ifs.elifs.items) |eb| if (sliceHasGenCtrl(eb.then_branch.items)) break :blk true;
            break :blk if (ifs.else_branch) |eb| sliceHasGenCtrl(eb.items) else false;
        },
        .while_stmt => |w| sliceHasReturn(w.body.items) or (if (w.else_body) |eb| sliceHasGenCtrl(eb.items) else false),
        .for_stmt => |f| sliceHasReturn(f.body.items) or (if (f.else_body) |eb| sliceHasGenCtrl(eb.items) else false),
        .with_stmt => |w| sliceHasGenCtrl(w.body.items),
        .try_stmt => |t| blk: {
            if (sliceHasGenCtrl(t.body.items)) break :blk true;
            for (t.except_clauses.items) |c| if (sliceHasGenCtrl(c.body.items)) break :blk true;
            if (t.except_branch) |eb| if (sliceHasGenCtrl(eb.items)) break :blk true;
            if (t.else_branch) |elb| if (sliceHasGenCtrl(elb.items)) break :blk true;
            break :blk if (t.finally_branch) |fb| sliceHasGenCtrl(fb.items) else false;
        },
        .match_stmt => |m| blk: {
            for (m.cases.items) |c| if (sliceHasGenCtrl(c.body.items)) break :blk true;
            break :blk false;
        },
        else => false,
    };
}

fn sliceHasReturn(stmts: []const *ast.Node) bool {
    for (stmts) |s| switch (s.*) {
        .return_stmt => return true,
        .compound_stmt => |cs| if (sliceHasReturn(cs.items.items)) return true,
        .if_stmt => |ifs| {
            if (sliceHasReturn(ifs.then_branch.items)) return true;
            for (ifs.elifs.items) |eb| if (sliceHasReturn(eb.then_branch.items)) return true;
            if (ifs.else_branch) |eb| if (sliceHasReturn(eb.items)) return true;
        },
        .while_stmt => |w| if (sliceHasReturn(w.body.items) or (if (w.else_body) |eb| sliceHasReturn(eb.items) else false)) return true,
        .for_stmt => |f| if (sliceHasReturn(f.body.items) or (if (f.else_body) |eb| sliceHasReturn(eb.items) else false)) return true,
        .with_stmt => |w| if (sliceHasReturn(w.body.items)) return true,
        .try_stmt => |t| {
            if (sliceHasReturn(t.body.items)) return true;
            for (t.except_clauses.items) |c| if (sliceHasReturn(c.body.items)) return true;
            if (t.except_branch) |eb| if (sliceHasReturn(eb.items)) return true;
            if (t.else_branch) |elb| if (sliceHasReturn(elb.items)) return true;
            if (t.finally_branch) |fb| if (sliceHasReturn(fb.items)) return true;
        },
        .match_stmt => |m| for (m.cases.items) |c| if (sliceHasReturn(c.body.items)) return true,
        else => {},
    };
    return false;
}

pub fn collectExprYieldNodes(node: *ast.Node, list: *std.ArrayList(*ast.Node), alloc: std.mem.Allocator) !void {
    switch (node.*) {
        .def_stmt, .class_stmt, .lambda_expr => {},
        .yield_expr => |y| {
            if (y.value) |v| try collectExprYieldNodes(v, list, alloc);
            try list.append(alloc, node);
        },
        .unary => |u| try collectExprYieldNodes(u.right, list, alloc),
        .binary => |b| {
            try collectExprYieldNodes(b.left, list, alloc);
            try collectExprYieldNodes(b.right, list, alloc);
        },
        .ternary_expr => |t| {
            try collectExprYieldNodes(t.condition, list, alloc);
            try collectExprYieldNodes(t.true_expr, list, alloc);
            try collectExprYieldNodes(t.false_expr, list, alloc);
        },
        .call => |c| {
            try collectExprYieldNodes(c.callee, list, alloc);
            for (c.args.items) |a| try collectExprYieldNodes(a, list, alloc);
            for (c.kwargs.items) |k| try collectExprYieldNodes(k.value, list, alloc);
        },
        .method_call => |m| {
            try collectExprYieldNodes(m.target, list, alloc);
            for (m.args.items) |a| try collectExprYieldNodes(a, list, alloc);
            for (m.kwargs.items) |k| try collectExprYieldNodes(k.value, list, alloc);
        },
        .getattr => |g| try collectExprYieldNodes(g.target, list, alloc),
        .safe_getattr => |g| try collectExprYieldNodes(g.target, list, alloc),
        .coalesce_expr => |c| {
            try collectExprYieldNodes(c.left, list, alloc);
            try collectExprYieldNodes(c.right, list, alloc);
        },
        .await_expr => |aw| try collectExprYieldNodes(aw.value, list, alloc),
        .assign_expr => |ae| try collectExprYieldNodes(ae.value, list, alloc),
        .starred => |s| try collectExprYieldNodes(s.value, list, alloc),
        .subscript => |s| {
            try collectExprYieldNodes(s.target, list, alloc);
            try collectExprYieldNodes(s.index, list, alloc);
        },
        .slice => |s| {
            try collectExprYieldNodes(s.target, list, alloc);
            if (s.start) |v| try collectExprYieldNodes(v, list, alloc);
            if (s.stop) |v| try collectExprYieldNodes(v, list, alloc);
            if (s.step) |v| try collectExprYieldNodes(v, list, alloc);
        },
        .list_expr, .tuple_expr => |l| for (l.items.items) |it| try collectExprYieldNodes(it, list, alloc),
        .dict_expr => |d| for (d.keys.items, d.values.items) |k, v| {
            try collectExprYieldNodes(k, list, alloc);
            try collectExprYieldNodes(v, list, alloc);
        },
        else => {},
    }
}

pub fn collectGenVars(stmts: []const *ast.Node, vars: *std.StringHashMap(bool), var_types: *std.StringHashMap([]const u8), is_strict: bool) anyerror!void {
    for (stmts) |s| try def_vars.collectVars(s, vars);
    try collectGenExtraVars(stmts, vars, var_types, is_strict);
}

fn collectGenExtraVars(stmts: []const *ast.Node, vars: *std.StringHashMap(bool), var_types: *std.StringHashMap([]const u8), is_strict: bool) anyerror!void {
    for (stmts) |s| {
        switch (s.*) {
            .assign => |a| {
                try vars.put(a.target, true);
                if (is_strict) {
                    if (a.type_ann) |ta| if (!var_types.contains(a.target)) try var_types.put(a.target, Transpiler.mapType(ta));
                }
            },
            .ann_decl => |ad| {
                try vars.put(ad.target, true);
                if (is_strict) if (ad.type_ann) |ta| try var_types.put(ad.target, Transpiler.mapType(ta));
            },
            .for_stmt => |f| {
                const trim_f = std.mem.trim(u8, f.iterator, " ()[]\t\r\n");
                var has_c = false;
                for (trim_f) |c| if (c == ',') { has_c = true; break; };
                var it = std.mem.splitSequence(u8, trim_f, ",");
                while (it.next()) |p| {
                    const clean = std.mem.trim(u8, p, " ()[]*\t\r\n");
                    if (clean.len > 0) {
                        try vars.put(clean, true);
                        if (is_strict and !has_c and !var_types.contains(clean)) try var_types.put(clean, "i64");
                    }
                }
                try collectGenExtraVars(f.body.items, vars, var_types, is_strict);
                if (f.else_body) |eb| try collectGenExtraVars(eb.items, vars, var_types, is_strict);
            },
            .if_stmt => |ifs| {
                try collectGenExtraVars(ifs.then_branch.items, vars, var_types, is_strict);
                for (ifs.elifs.items) |eb| try collectGenExtraVars(eb.then_branch.items, vars, var_types, is_strict);
                if (ifs.else_branch) |eb| try collectGenExtraVars(eb.items, vars, var_types, is_strict);
            },
            .while_stmt => |w| {
                try collectGenExtraVars(w.body.items, vars, var_types, is_strict);
                if (w.else_body) |eb| try collectGenExtraVars(eb.items, vars, var_types, is_strict);
            },
            .with_stmt => |w| try collectGenExtraVars(w.body.items, vars, var_types, is_strict),
            .try_stmt => |t| {
                try collectGenExtraVars(t.body.items, vars, var_types, is_strict);
                for (t.except_clauses.items) |c| try collectGenExtraVars(c.body.items, vars, var_types, is_strict);
                if (t.except_branch) |eb| try collectGenExtraVars(eb.items, vars, var_types, is_strict);
                if (t.else_branch) |eb| try collectGenExtraVars(eb.items, vars, var_types, is_strict);
                if (t.finally_branch) |fb| try collectGenExtraVars(fb.items, vars, var_types, is_strict);
            },
            .match_stmt => |m| for (m.cases.items) |cb| try collectGenExtraVars(cb.body.items, vars, var_types, is_strict),
            else => {},
        }
    }
}
