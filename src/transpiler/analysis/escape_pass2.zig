const std = @import("std");
const ast = @import("../../core/ast.zig");
const EscapeAnalyzer = @import("escape.zig").EscapeAnalyzer;

pub fn analyzeSecondPass(self: *EscapeAnalyzer, node: *ast.Node) anyerror!void {
    switch (node.*) {
        .return_stmt => |r| {
            if (r.value) |v| {
                if (v.* == .identifier) try self.markEscape(v.identifier.name);
                try analyzeSecondPass(self, v);
            }
        },
        .call => |c| {
            for (c.args.items) |arg| {
                if (arg.* == .identifier) try self.markEscape(arg.identifier.name);
                try analyzeSecondPass(self, arg);
            }
            try analyzeSecondPass(self, c.callee);
        },
        .method_call => |m| {
            for (m.args.items) |arg| {
                if (arg.* == .identifier) try self.markEscape(arg.identifier.name);
                try analyzeSecondPass(self, arg);
            }
            try analyzeSecondPass(self, m.target);
        },
        .assign => |a| try analyzeSecondPass(self, a.value),
        .def_stmt => |d| for (d.body.items) |stmt| try analyzeSecondPass(self, stmt),
        .if_stmt => |ifs| {
            try analyzeSecondPass(self, ifs.condition);
            for (ifs.then_branch.items) |stmt| try analyzeSecondPass(self, stmt);
            for (ifs.elifs.items) |elif| {
                try analyzeSecondPass(self, elif.condition);
                for (elif.then_branch.items) |stmt| try analyzeSecondPass(self, stmt);
            }
            if (ifs.else_branch) |eb| for (eb.items) |stmt| try analyzeSecondPass(self, stmt);
        },
        .while_stmt => |w| {
            try analyzeSecondPass(self, w.condition);
            for (w.body.items) |stmt| try analyzeSecondPass(self, stmt);
        },
        .with_stmt => |w| {
            try analyzeSecondPass(self, w.context_expr);
            for (w.body.items) |stmt| try analyzeSecondPass(self, stmt);
        },
        .for_stmt => |f| {
            try analyzeSecondPass(self, f.iterable);
            for (f.body.items) |stmt| try analyzeSecondPass(self, stmt);
        },
        .try_stmt => |t| {
            for (t.body.items) |stmt| try analyzeSecondPass(self, stmt);
            for (t.except_clauses.items) |c| for (c.body.items) |stmt| try analyzeSecondPass(self, stmt);
            if (t.except_branch) |eb| for (eb.items) |stmt| try analyzeSecondPass(self, stmt);
            if (t.else_branch) |elb| for (elb.items) |stmt| try analyzeSecondPass(self, stmt);
            if (t.finally_branch) |fb| for (fb.items) |stmt| try analyzeSecondPass(self, stmt);
        },
        .list_expr, .tuple_expr => |l| {
            for (l.items.items) |item| {
                if (item.* == .identifier) try self.markEscape(item.identifier.name);
                try analyzeSecondPass(self, item);
            }
        },
        .dict_expr => |d| {
            for (d.keys.items) |key| {
                if (key.* == .identifier) try self.markEscape(key.identifier.name);
                try analyzeSecondPass(self, key);
            }
            for (d.values.items) |val| {
                if (val.* == .identifier) try self.markEscape(val.identifier.name);
                try analyzeSecondPass(self, val);
            }
        },
        .binary => |b| {
            try analyzeSecondPass(self, b.left);
            try analyzeSecondPass(self, b.right);
        },
        .unary => |u| try analyzeSecondPass(self, u.right),
        .starred => |s| try analyzeSecondPass(self, s.value),
        .compound_stmt => |cs| for (cs.items.items) |item| try analyzeSecondPass(self, item),
        else => {},
    }
}

fn isFreshContainerOrGen(node: *const ast.Node, gen_funcs: *const std.StringHashMap(bool)) bool {
    return switch (node.*) {
        .list_expr, .dict_expr, .list_comp, .dict_comp, .set_comp => true,
        .call => |c| blk: {
            if (c.callee.* != .identifier) break :blk false;
            const nm = c.callee.identifier.name;
            if (std.mem.eql(u8, nm, "list") or std.mem.eql(u8, nm, "dict") or
                std.mem.eql(u8, nm, "set") or std.mem.eql(u8, nm, "tuple")) break :blk true;
            break :blk gen_funcs.contains(nm);
        },
        else => false,
    };
}

fn isNonEscapingBuiltin(name: []const u8) bool {
    const safe = [_][]const u8{
        "len", "print", "sum", "min", "max", "all", "any", "sorted", "reversed",
        "enumerate", "next", "iter", "isinstance", "type", "bool", "str", "repr", "hash",
    };
    for (safe) |s| if (std.mem.eql(u8, name, s)) return true;
    return false;
}

fn markEscapingIdents(node: *const ast.Node, escaped: *std.StringHashMap(bool), assign_counts: *std.StringHashMap(usize)) anyerror!void {
    switch (node.*) {
        .identifier => |id| try escaped.put(id.name, true),
        .unary => |u| try markEscapingIdents(u.right, escaped, assign_counts),
        .starred => |s| try markEscapingIdents(s.value, escaped, assign_counts),
        .binary => |b| {
            try markEscapingIdents(b.left, escaped, assign_counts);
            try markEscapingIdents(b.right, escaped, assign_counts);
        },
        .ternary_expr => |t| {
            try markEscapingIdents(t.true_expr, escaped, assign_counts);
            try markEscapingIdents(t.false_expr, escaped, assign_counts);
        },
        .list_expr, .tuple_expr => |l| for (l.items.items) |it| try markEscapingIdents(it, escaped, assign_counts),
        .dict_expr => |d| {
            for (d.keys.items) |k| try markEscapingIdents(k, escaped, assign_counts);
            for (d.values.items) |v| try markEscapingIdents(v, escaped, assign_counts);
        },
        else => {},
    }
}

fn scanFnEscapes(stmts: []const *ast.Node, escaped: *std.StringHashMap(bool), assign_counts: *std.StringHashMap(usize), in_nested_block: bool) anyerror!void {
    for (stmts) |stmt| {
        switch (stmt.*) {
            .assign => |a| {
                const prev = assign_counts.get(a.target) orelse 0;
                try assign_counts.put(a.target, prev + 1);
                if (in_nested_block) try escaped.put(a.target, true);
                if (a.value.* == .identifier) try escaped.put(a.value.identifier.name, true);
                try scanExprEscapes(a.value, escaped, assign_counts);
            },
            .tuple_assign => |ta| {
                try markEscapingIdents(ta.value, escaped, assign_counts);
                for (ta.targets.items) |t| if (t.* == .identifier) try escaped.put(t.identifier.name, true);
                try scanExprEscapes(ta.value, escaped, assign_counts);
            },
            .chained_assign => |ca| {
                try markEscapingIdents(ca.value, escaped, assign_counts);
                for (ca.targets.items) |t| if (t.* == .identifier) try escaped.put(t.identifier.name, true);
                try scanExprEscapes(ca.value, escaped, assign_counts);
            },
            .return_stmt => |r| if (r.value) |v| {
                try markEscapingIdents(v, escaped, assign_counts);
                try scanExprEscapes(v, escaped, assign_counts);
            },
            .yield_stmt => |y| if (y.value) |v| {
                try markEscapingIdents(v, escaped, assign_counts);
                try scanExprEscapes(v, escaped, assign_counts);
            },
            .raise_stmt => |r| if (r.value) |v| {
                try markEscapingIdents(v, escaped, assign_counts);
                try scanExprEscapes(v, escaped, assign_counts);
            },
            .setattr => |s| {
                try markEscapingIdents(s.value, escaped, assign_counts);
                try scanExprEscapes(s.target, escaped, assign_counts);
                try scanExprEscapes(s.value, escaped, assign_counts);
            },
            .subscript_assign => |s| {
                try markEscapingIdents(s.value, escaped, assign_counts);
                try scanExprEscapes(s.target, escaped, assign_counts);
                try scanExprEscapes(s.index, escaped, assign_counts);
                try scanExprEscapes(s.value, escaped, assign_counts);
            },
            .del_stmt => |d| if (d.target.* == .identifier) try escaped.put(d.target.identifier.name, true),
            .def_stmt, .class_stmt => {
                try @import("../driver_imports.zig").scanUsedIdentifiers(stmt, escaped);
            },
            .if_stmt => |ifs| {
                try scanExprEscapes(ifs.condition, escaped, assign_counts);
                try scanFnEscapes(ifs.then_branch.items, escaped, assign_counts, true);
                for (ifs.elifs.items) |e| {
                    try scanExprEscapes(e.condition, escaped, assign_counts);
                    try scanFnEscapes(e.then_branch.items, escaped, assign_counts, true);
                }
                if (ifs.else_branch) |eb| try scanFnEscapes(eb.items, escaped, assign_counts, true);
            },
            .while_stmt => |w| {
                try scanExprEscapes(w.condition, escaped, assign_counts);
                try scanFnEscapes(w.body.items, escaped, assign_counts, true);
                if (w.else_body) |eb| try scanFnEscapes(eb.items, escaped, assign_counts, true);
            },
            .for_stmt => |f| {
                try scanExprEscapes(f.iterable, escaped, assign_counts);
                try scanFnEscapes(f.body.items, escaped, assign_counts, true);
                if (f.else_body) |eb| try scanFnEscapes(eb.items, escaped, assign_counts, true);
            },
            .with_stmt => |w| {
                try scanExprEscapes(w.context_expr, escaped, assign_counts);
                try scanFnEscapes(w.body.items, escaped, assign_counts, true);
            },
            .try_stmt => |t| {
                try scanFnEscapes(t.body.items, escaped, assign_counts, true);
                for (t.except_clauses.items) |ec| try scanFnEscapes(ec.body.items, escaped, assign_counts, true);
                if (t.except_branch) |eb| try scanFnEscapes(eb.items, escaped, assign_counts, true);
                if (t.else_branch) |eb| try scanFnEscapes(eb.items, escaped, assign_counts, true);
                if (t.finally_branch) |fb| try scanFnEscapes(fb.items, escaped, assign_counts, true);
            },
            .match_stmt => |m| {
                try scanExprEscapes(m.subject, escaped, assign_counts);
                for (m.cases.items) |c| try scanFnEscapes(c.body.items, escaped, assign_counts, true);
            },
            else => try scanExprEscapes(stmt, escaped, assign_counts),
        }
    }
}

fn scanExprEscapes(node: *const ast.Node, escaped: *std.StringHashMap(bool), assign_counts: *std.StringHashMap(usize)) anyerror!void {
    switch (node.*) {
        .call => |c| {
            const safe_builtin = c.callee.* == .identifier and isNonEscapingBuiltin(c.callee.identifier.name);
            for (c.args.items) |arg| {
                if (!safe_builtin) try markEscapingIdents(arg, escaped, assign_counts);
                try scanExprEscapes(arg, escaped, assign_counts);
            }
            for (c.kwargs.items) |kw| {
                if (!safe_builtin) try markEscapingIdents(kw.value, escaped, assign_counts);
                try scanExprEscapes(kw.value, escaped, assign_counts);
            }
            try scanExprEscapes(c.callee, escaped, assign_counts);
        },
        .method_call => |m| {
            for (m.args.items) |arg| {
                try markEscapingIdents(arg, escaped, assign_counts);
                try scanExprEscapes(arg, escaped, assign_counts);
            }
            try scanExprEscapes(m.target, escaped, assign_counts);
        },
        .list_expr, .tuple_expr => |l| {
            for (l.items.items) |it| {
                try markEscapingIdents(it, escaped, assign_counts);
                try scanExprEscapes(it, escaped, assign_counts);
            }
        },
        .dict_expr => |d| {
            for (d.keys.items) |k| { try markEscapingIdents(k, escaped, assign_counts); try scanExprEscapes(k, escaped, assign_counts); }
            for (d.values.items) |v| { try markEscapingIdents(v, escaped, assign_counts); try scanExprEscapes(v, escaped, assign_counts); }
        },
        .lambda_expr => try @import("../driver_imports.zig").scanUsedIdentifiers(node, escaped),
        .binary => |b| {
            try scanExprEscapes(b.left, escaped, assign_counts);
            try scanExprEscapes(b.right, escaped, assign_counts);
        },
        .unary => |u| try scanExprEscapes(u.right, escaped, assign_counts),
        .subscript => |s| {
            try scanExprEscapes(s.target, escaped, assign_counts);
            try scanExprEscapes(s.index, escaped, assign_counts);
        },
        else => {},
    }
}

/// Identifies function-local container & `_GenState` variables safe for compile-time `defer v.deinit()`.
pub fn analyzeFunctionDeinitCandidates(
    allocator: std.mem.Allocator,
    body: []const *ast.Node,
    params: []const ast.Param,
    global_vars: *const std.StringHashMap(bool),
    scoped_aliases: *const std.StringHashMap([]const u8),
    gen_funcs: *const std.StringHashMap(bool),
    out_candidates: *std.StringHashMap(bool),
) !void {
    var escaped = std.StringHashMap(bool).init(allocator);
    defer escaped.deinit();
    var assign_counts = std.StringHashMap(usize).init(allocator);
    defer assign_counts.deinit();

    for (params) |p| try escaped.put(p.name, true);
    try scanFnEscapes(body, &escaped, &assign_counts, false);

    for (body) |stmt| {
        if (stmt.* != .assign) continue;
        const a = stmt.assign;
        if (a.type_ann != null) continue;
        if (global_vars.contains(a.target) or scoped_aliases.contains(a.target)) continue;
        if (escaped.contains(a.target)) continue;
        if ((assign_counts.get(a.target) orelse 0) != 1) continue;
        if (isFreshContainerOrGen(a.value, gen_funcs)) {
            try out_candidates.put(a.target, true);
        }
    }
}

fn hasClassOrLambda(node: *const ast.Node) bool {
    return switch (node.*) {
        .class_stmt, .lambda_expr, .yield_stmt, .yield_expr => true,
        .def_stmt => |d| blk: {
            for (d.body.items) |s| if (hasClassOrLambda(s)) break :blk true;
            break :blk false;
        },
        .if_stmt => |ifs| blk: {
            if (hasClassOrLambda(ifs.condition)) break :blk true;
            for (ifs.then_branch.items) |s| if (hasClassOrLambda(s)) break :blk true;
            for (ifs.elifs.items) |e| {
                if (hasClassOrLambda(e.condition)) break :blk true;
                for (e.then_branch.items) |s| if (hasClassOrLambda(s)) break :blk true;
            }
            if (ifs.else_branch) |eb| for (eb.items) |s| if (hasClassOrLambda(s)) break :blk true;
            break :blk false;
        },
        .while_stmt => |w| blk: {
            for (w.body.items) |s| if (hasClassOrLambda(s)) break :blk true;
            break :blk false;
        },
        .for_stmt => |f| blk: {
            for (f.body.items) |s| if (hasClassOrLambda(s)) break :blk true;
            break :blk false;
        },
        .with_stmt => |w| blk: {
            for (w.body.items) |s| if (hasClassOrLambda(s)) break :blk true;
            break :blk false;
        },
        .try_stmt => |t| blk: {
            for (t.body.items) |s| if (hasClassOrLambda(s)) break :blk true;
            for (t.except_clauses.items) |ec| for (ec.body.items) |s| if (hasClassOrLambda(s)) break :blk true;
            if (t.finally_branch) |fb| for (fb.items) |s| if (hasClassOrLambda(s)) break :blk true;
            break :blk false;
        },
        .return_stmt => |r| if (r.value) |v| hasClassOrLambda(v) else false,
        .assign => |a| hasClassOrLambda(a.value),
        .call => |c| blk: {
            if (hasClassOrLambda(c.callee)) break :blk true;
            for (c.args.items) |a| if (hasClassOrLambda(a)) break :blk true;
            break :blk false;
        },
        .method_call => |m| blk: {
            if (hasClassOrLambda(m.target)) break :blk true;
            for (m.args.items) |a| if (hasClassOrLambda(a)) break :blk true;
            break :blk false;
        },
        else => false,
    };
}

fn scanNonEscapingDefs(stmts: []const *ast.Node, escaped: *std.StringHashMap(bool), assign_counts: *std.StringHashMap(usize), in_branch: bool) anyerror!void {
    for (stmts) |stmt| {
        if (stmt.* == .def_stmt) {
            try scanNonEscapingDefs(stmt.def_stmt.body.items, escaped, assign_counts, true);
        } else {
            try scanFnEscapes(&.{stmt}, escaped, assign_counts, in_branch);
        }
    }
}

/// Returns true if closure frames & objects in `body` never escape the enclosing function,
/// and populates `out_frame_deinits` with frame-stored fresh containers safe to deinit on exit.
pub fn analyzeNonEscapingClosureFrame(
    allocator: std.mem.Allocator,
    body: []const *ast.Node,
    params: []const ast.Param,
    global_vars: *const std.StringHashMap(bool),
    gen_funcs: *const std.StringHashMap(bool),
    out_frame_deinits: *std.StringHashMap(bool),
) !bool {
    var def_names: std.ArrayList([]const u8) = .empty;
    defer def_names.deinit(allocator);
    for (body) |s| {
        if (hasClassOrLambda(s)) return false;
        if (s.* == .def_stmt) {
            if (s.def_stmt.decorators.items.len > 0 or s.def_stmt.is_async) return false;
            try def_names.append(allocator, s.def_stmt.name);
        }
    }
    if (def_names.items.len == 0) return false;
    var escaped = std.StringHashMap(bool).init(allocator);
    defer escaped.deinit();
    var assign_counts = std.StringHashMap(usize).init(allocator);
    defer assign_counts.deinit();
    for (params) |p| try escaped.put(p.name, true);
    try scanNonEscapingDefs(body, &escaped, &assign_counts, false);
    for (def_names.items) |dn| if (escaped.contains(dn)) return false;
    for (body) |stmt| {
        if (stmt.* != .assign) continue;
        const a = stmt.assign;
        if (a.type_ann != null or global_vars.contains(a.target) or escaped.contains(a.target)) continue;
        if ((assign_counts.get(a.target) orelse 0) != 1) continue;
        if (isFreshContainerOrGen(a.value, gen_funcs)) try out_frame_deinits.put(a.target, true);
    }
    return true;
}
