const std = @import("std");
const ast = @import("../../core/ast.zig");
const driver_helper = @import("../driver_helper.zig");
const helpers = @import("escape_pass1_helpers.zig");
const EscapeAnalyzer = @import("escape.zig").EscapeAnalyzer;

fn markNonPrim(self: *EscapeAnalyzer, name: []const u8) !bool {
    if (self.variables.getPtr(name)) |v| {
        if (v.is_primitive) {
            v.is_primitive = false;
            return true;
        }
        return false;
    }
    try self.variables.put(name, .{ .name = name, .class = .stack, .is_primitive = false });
    return false;
}

fn demoteIfPresent(self: *EscapeAnalyzer, name: []const u8) bool {
    if (self.variables.getPtr(name)) |v| {
        if (v.is_primitive) {
            v.is_primitive = false;
            return true;
        }
    }
    return false;
}

fn demoteSplitNames(self: *EscapeAnalyzer, raw_names: []const u8) bool {
    var changed = false;
    var it = std.mem.splitScalar(u8, raw_names, ',');
    while (it.next()) |raw| {
        const nm = std.mem.trim(u8, raw, " ()[]*\t\r\n");
        if (nm.len > 0 and demoteIfPresent(self, nm)) changed = true;
    }
    return changed;
}

fn markTargetNonPrim(self: *EscapeAnalyzer, target: *ast.Node) anyerror!bool {
    var changed = false;
    switch (target.*) {
        .identifier => |id| {
            if (!std.mem.eql(u8, id.name, "_") and !std.mem.eql(u8, id.name, "True") and
                !std.mem.eql(u8, id.name, "False") and !std.mem.eql(u8, id.name, "None"))
            {
                if (try markNonPrim(self, id.name)) changed = true;
            }
        },
        .starred => |s| if (try markTargetNonPrim(self, s.value)) { changed = true; },
        .list_expr, .tuple_expr => |lt| for (lt.items.items) |it| if (try markTargetNonPrim(self, it)) { changed = true; },
        .dict_expr => |d| for (d.values.items) |v| if (try markTargetNonPrim(self, v)) { changed = true; },
        .call => |c| {
            for (c.args.items) |a| if (try markTargetNonPrim(self, a)) { changed = true; };
            for (c.kwargs.items) |kw| if (try markTargetNonPrim(self, kw.value)) { changed = true; };
        },
        .binary => |b| {
            if (try markTargetNonPrim(self, b.left)) changed = true;
            if (try markTargetNonPrim(self, b.right)) changed = true;
        },
        .assign_expr => |ae| {
            if (try markTargetNonPrim(self, ae.target)) changed = true;
            if (try markTargetNonPrim(self, ae.value)) changed = true;
        },
        else => {},
    }
    return changed;
}

const Pass1Ctx = struct {
    ea: *EscapeAnalyzer,
    top_globals: ?*const std.StringHashMap(bool),
    changed: bool = false,

    pub fn visit(self: *Pass1Ctx, node: *ast.Node, in_branch: bool, in_fn: bool) anyerror!void {
        if (try analyzeFirstPassScoped(self.ea, node, in_branch, in_fn, self.top_globals)) self.changed = true;
    }

    fn visitList(self: *Pass1Ctx, nodes: []const *ast.Node, in_branch: bool, in_fn: bool) anyerror!void {
        for (nodes) |n| try self.visit(n, in_branch, in_fn);
    }

    fn visitOpt(self: *Pass1Ctx, opt: ?*ast.Node, in_branch: bool, in_fn: bool) anyerror!void {
        if (opt) |n| try self.visit(n, in_branch, in_fn);
    }
};

pub fn analyzeProgramFirstPass(self: *EscapeAnalyzer, stmts: []const *ast.Node) anyerror!void {
    var top_globals = std.StringHashMap(bool).init(self.allocator);
    defer top_globals.deinit();
    for (stmts) |stmt| {
        switch (stmt.*) {
            .assign => |a| try top_globals.put(a.target, true),
            .ann_decl => |ad| try top_globals.put(ad.target, true),
            .def_stmt => |d| try top_globals.put(d.name, true),
            .class_stmt => |c| try top_globals.put(c.name, true),
            .type_alias => |ta| try top_globals.put(ta.name, true),
            else => {},
        }
        try helpers.collectImportShadows(stmt, &top_globals);
    }

    var round: usize = 0;
    while (true) : (round += 1) {
        var changed = false;
        for (stmts) |stmt| {
            if (try analyzeFirstPassScoped(self, stmt, false, false, &top_globals)) changed = true;
        }
        if (!changed or round > self.variables.count() + 2) break;
    }
}

pub fn analyzeFirstPass(self: *EscapeAnalyzer, node: *ast.Node) anyerror!void {
    _ = try analyzeFirstPassScoped(self, node, false, false, null);
}

pub fn analyzeFirstPassScoped(
    self: *EscapeAnalyzer,
    node: *ast.Node,
    in_branch: bool,
    in_fn: bool,
    top_globals: ?*const std.StringHashMap(bool),
) anyerror!bool {
    var ctx = Pass1Ctx{ .ea = self, .top_globals = top_globals };
    switch (node.*) {
        .assign => |a| {
            const is_builtin_shadow = in_fn and (driver_helper.isModuleBuiltinVar(a.target) or driver_helper.isModuleBuiltinConstant(a.target));
            if (in_branch or a.type_ann != null or is_builtin_shadow) {
                if (try markNonPrim(self, a.target)) ctx.changed = true;
            } else {
                const is_prim = self.isPrimitive(a.value);
                const prim_type = if (is_prim) self.primitiveTypeString(a.value) else "i64";
                if (self.variables.getPtr(a.target)) |v| {
                    if (v.is_primitive and (!is_prim or !std.mem.eql(u8, v.primitive_type, prim_type))) {
                        v.is_primitive = false;
                        ctx.changed = true;
                    }
                } else {
                    try self.variables.put(a.target, .{ .name = a.target, .class = .stack, .is_primitive = is_prim, .primitive_type = prim_type });
                }
            }
            try ctx.visit(a.value, in_branch, in_fn);
        },
        .const_assign => |c| {
            if (try markNonPrim(self, c.target)) ctx.changed = true;
            try ctx.visit(c.value, in_branch, in_fn);
        },
        .tuple_assign => |ta| {
            for (ta.targets.items) |tgt| if (try markTargetNonPrim(self, tgt)) { ctx.changed = true; };
            try ctx.visit(ta.value, in_branch, in_fn);
        },
        .chained_assign => |ca| {
            for (ca.targets.items) |tgt| if (try markTargetNonPrim(self, tgt)) { ctx.changed = true; };
            try ctx.visit(ca.value, in_branch, in_fn);
        },
        .assign_expr => |ae| {
            if (try markTargetNonPrim(self, ae.target)) ctx.changed = true;
            try ctx.visit(ae.value, in_branch, in_fn);
        },
        .import_stmt => |i| if (demoteIfPresent(self, helpers.importBaseName(i.name, i.alias))) { ctx.changed = true; },
        .from_import => |f| {
            const nm = if (f.alias) |a| a else f.name;
            if (!std.mem.eql(u8, nm, "*") and demoteIfPresent(self, nm)) ctx.changed = true;
        },
        .def_stmt => |d| {
            if (demoteIfPresent(self, d.name)) ctx.changed = true;
            try ctx.visitList(d.decorators.items, in_branch, in_fn);
            for (d.params.items) |p| {
                if (try markNonPrim(self, p.name)) ctx.changed = true;
                try ctx.visitOpt(p.default_value, in_branch, in_fn);
            }
            var fn_globals = std.StringHashMap(bool).init(self.allocator);
            defer fn_globals.deinit();
            try helpers.collectDefGlobals(d.body.items, &fn_globals);
            const nested_branch = in_fn;
            for (d.body.items) |stmt| {
                if (stmt.* == .assign) {
                    const tgt = stmt.assign.target;
                    const shadows_outer = (top_globals != null and top_globals.?.contains(tgt) and !fn_globals.contains(tgt)) or std.mem.eql(u8, tgt, d.name);
                    if (shadows_outer and try markNonPrim(self, tgt)) ctx.changed = true;
                }
                try ctx.visit(stmt, nested_branch, true);
            }
        },
        .class_stmt => |cs| {
            if (demoteIfPresent(self, cs.name)) ctx.changed = true;
            try ctx.visitList(cs.decorators.items, in_branch, in_fn);
            for (cs.methods.items) |m| {
                const sub_branch = if (m.* == .def_stmt) false else true;
                try ctx.visit(m, sub_branch, in_fn);
            }
        },
        .if_stmt => |ifs| {
            try ctx.visit(ifs.condition, in_branch, in_fn);
            try ctx.visitList(ifs.then_branch.items, true, in_fn);
            for (ifs.elifs.items) |elif| {
                try ctx.visit(elif.condition, in_branch, in_fn);
                try ctx.visitList(elif.then_branch.items, true, in_fn);
            }
            if (ifs.else_branch) |eb| try ctx.visitList(eb.items, true, in_fn);
        },
        .while_stmt => |w| {
            try ctx.visit(w.condition, in_branch, in_fn);
            try ctx.visitList(w.body.items, true, in_fn);
            if (w.else_body) |eb| try ctx.visitList(eb.items, true, in_fn);
        },
        .with_stmt => |w| {
            try ctx.visit(w.context_expr, in_branch, in_fn);
            if (w.as_name) |name| {
                if (std.mem.indexOfScalar(u8, name, '.') == null and try markNonPrim(self, name)) ctx.changed = true;
            }
            try ctx.visitList(w.body.items, true, in_fn);
        },
        .for_stmt => |f| {
            var it = std.mem.splitScalar(u8, f.iterator, ',');
            while (it.next()) |raw| {
                const nm = std.mem.trim(u8, raw, " ()[]*\t\r\n");
                if (nm.len > 0 and try markNonPrim(self, nm)) ctx.changed = true;
            }
            try ctx.visit(f.iterable, in_branch, in_fn);
            try ctx.visitList(f.body.items, true, in_fn);
            if (f.else_body) |eb| try ctx.visitList(eb.items, true, in_fn);
        },
        .try_stmt => |t| {
            if (t.except_as) |ea| if (try markNonPrim(self, ea)) { ctx.changed = true; };
            try ctx.visitList(t.body.items, true, in_fn);
            for (t.except_clauses.items) |c| {
                if (c.except_as) |ea| if (try markNonPrim(self, ea)) { ctx.changed = true; };
                try ctx.visitList(c.body.items, true, in_fn);
            }
            if (t.except_branch) |eb| try ctx.visitList(eb.items, true, in_fn);
            if (t.else_branch) |elb| try ctx.visitList(elb.items, true, in_fn);
            if (t.finally_branch) |fb| try ctx.visitList(fb.items, true, in_fn);
        },
        .match_stmt => |m| {
            try ctx.visit(m.subject, in_branch, in_fn);
            for (m.cases.items) |c| {
                if (try markTargetNonPrim(self, c.pattern)) ctx.changed = true;
                if (c.as_name) |an| if (try markNonPrim(self, an)) { ctx.changed = true; };
                try ctx.visitOpt(c.guard, true, in_fn);
                try ctx.visitList(c.body.items, true, in_fn);
            }
        },
        .del_stmt => |d| if (d.target.* == .identifier and try markNonPrim(self, d.target.identifier.name)) { ctx.changed = true; },
        .defer_stmt => |d| try ctx.visitList(d.body.items, true, in_fn),
        .errdefer_stmt => |d| try ctx.visitList(d.body.items, true, in_fn),
        .compound_stmt => |cs| try ctx.visitList(cs.items.items, in_branch, in_fn),
        .ann_decl => |ad| if (try markNonPrim(self, ad.target)) { ctx.changed = true; },
        .type_alias => |ta| {
            if (demoteIfPresent(self, ta.name)) ctx.changed = true;
            try ctx.visit(ta.value, in_branch, in_fn);
        },
        .list_expr, .tuple_expr => |l| try ctx.visitList(l.items.items, in_branch, in_fn),
        .list_comp, .set_comp => |sc| {
            for (sc.clauses.items) |cl| {
                if (demoteSplitNames(self, cl.target)) ctx.changed = true;
                try ctx.visit(cl.iterable, true, in_fn);
                try ctx.visitOpt(cl.condition, true, in_fn);
            }
            try ctx.visit(sc.expression, true, in_fn);
        },
        .dict_comp => |dc| {
            for (dc.clauses.items) |cl| {
                if (demoteSplitNames(self, cl.target)) ctx.changed = true;
                try ctx.visit(cl.iterable, true, in_fn);
                try ctx.visitOpt(cl.condition, true, in_fn);
            }
            try ctx.visit(dc.key, true, in_fn);
            try ctx.visit(dc.value, true, in_fn);
        },
        .lambda_expr => |l| {
            for (l.params.items) |p| {
                if (demoteIfPresent(self, p.name)) ctx.changed = true;
                try ctx.visitOpt(p.default_value, in_branch, in_fn);
            }
            try ctx.visit(l.body, true, in_fn);
        },
        .dict_expr => |d| {
            try ctx.visitList(d.keys.items, in_branch, in_fn);
            try ctx.visitList(d.values.items, in_branch, in_fn);
        },
        .binary => |b| { try ctx.visit(b.left, in_branch, in_fn); try ctx.visit(b.right, in_branch, in_fn); },
        .unary => |u| try ctx.visit(u.right, in_branch, in_fn),
        .starred => |s| try ctx.visit(s.value, in_branch, in_fn),
        .ternary_expr => |t| { try ctx.visit(t.condition, in_branch, in_fn); try ctx.visit(t.true_expr, in_branch, in_fn); try ctx.visit(t.false_expr, in_branch, in_fn); },
        .call => |c| {
            try ctx.visit(c.callee, in_branch, in_fn);
            try ctx.visitList(c.args.items, in_branch, in_fn);
            for (c.kwargs.items) |kw| try ctx.visit(kw.value, in_branch, in_fn);
        },
        .method_call => |m| {
            try ctx.visit(m.target, in_branch, in_fn);
            try ctx.visitList(m.args.items, in_branch, in_fn);
            for (m.kwargs.items) |kw| try ctx.visit(kw.value, in_branch, in_fn);
        },
        .getattr => |g| try ctx.visit(g.target, in_branch, in_fn),
        .safe_getattr => |g| try ctx.visit(g.target, in_branch, in_fn),
        .coalesce_expr => |c| { try ctx.visit(c.left, in_branch, in_fn); try ctx.visit(c.right, in_branch, in_fn); },
        .subscript => |s| { try ctx.visit(s.target, in_branch, in_fn); try ctx.visit(s.index, in_branch, in_fn); },
        .subscript_assign => |s| { try ctx.visit(s.target, in_branch, in_fn); try ctx.visit(s.index, in_branch, in_fn); try ctx.visit(s.value, in_branch, in_fn); },
        .slice => |s| { try ctx.visit(s.target, in_branch, in_fn); try ctx.visitOpt(s.start, in_branch, in_fn); try ctx.visitOpt(s.stop, in_branch, in_fn); try ctx.visitOpt(s.step, in_branch, in_fn); },
        .slice_assign => |s| { try ctx.visit(s.target, in_branch, in_fn); try ctx.visitOpt(s.start, in_branch, in_fn); try ctx.visitOpt(s.stop, in_branch, in_fn); try ctx.visitOpt(s.step, in_branch, in_fn); try ctx.visit(s.value, in_branch, in_fn); },
        .setattr => |s| { try ctx.visit(s.target, in_branch, in_fn); try ctx.visit(s.value, in_branch, in_fn); },
        .return_stmt => |r| try ctx.visitOpt(r.value, in_branch, in_fn),
        .yield_stmt => |y| try ctx.visitOpt(y.value, in_branch, in_fn),
        .yield_expr => |y| try ctx.visitOpt(y.value, in_branch, in_fn),
        .raise_stmt => |r| { try ctx.visitOpt(r.value, in_branch, in_fn); try ctx.visitOpt(r.from_exc, in_branch, in_fn); },
        .assert_stmt => |a| { try ctx.visit(a.condition, in_branch, in_fn); try ctx.visitOpt(a.message, in_branch, in_fn); },
        .await_expr => |aw| try ctx.visit(aw.value, in_branch, in_fn),
        .fstring => |fs| try helpers.scanFStringWalrus(self.allocator, fs.value, &ctx, in_fn),
        .tstring => |ts| try helpers.scanFStringWalrus(self.allocator, ts.value, &ctx, in_fn),
        else => {},
    }
    return ctx.changed;
}
