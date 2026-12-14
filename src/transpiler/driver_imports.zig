const std = @import("std");
const ast = @import("../core/ast.zig");
const Transpiler = @import("transpiler.zig").Transpiler;

fn recordImportName(self: *Transpiler, name: []const u8) !void {
    if (self.collect_fn_depth > 0) {
        try self.fn_local_imports.put(name, true);
    } else {
        try self.module_scope_imports.put(name, true);
    }
}

pub fn isImportActive(self: *const Transpiler, stmt: *const ast.Node) bool {
    switch (stmt.*) {
        .import_stmt => |i| {
            if (!i.is_lazy) return true;
            const base_name = if (i.alias) |a| a else (if (std.mem.endsWith(u8, i.name, ".zig") or std.mem.endsWith(u8, i.name, ".h") or std.mem.endsWith(u8, i.name, ".c")) std.fs.path.stem(i.name) else if (std.mem.indexOfScalar(u8, i.name, '.')) |dot_idx| i.name[0..dot_idx] else i.name);
            return self.used_lazy_imports.contains(base_name);
        },
        .from_import => |f| {
            if (!f.is_lazy) return true;
            if (std.mem.eql(u8, f.name, "*")) return true;
            const target_name = if (f.alias) |a| a else f.name;
            return self.used_lazy_imports.contains(target_name);
        },
        else => return true,
    }
}

pub fn scanUsedIdentifiers(node: *const ast.Node, used: *std.StringHashMap(bool)) anyerror!void {
    switch (node.*) {
        .identifier => |id| try used.put(id.name, true),
        .unary => |u| try scanUsedIdentifiers(u.right, used),
        .starred => |s| try scanUsedIdentifiers(s.value, used),
        .binary => |b| {
            try scanUsedIdentifiers(b.left, used);
            try scanUsedIdentifiers(b.right, used);
        },
        .call => |c| {
            try scanUsedIdentifiers(c.callee, used);
            for (c.args.items) |a| try scanUsedIdentifiers(a, used);
            for (c.kwargs.items) |kw| try scanUsedIdentifiers(kw.value, used);
        },
        .method_call => |m| {
            try scanUsedIdentifiers(m.target, used);
            for (m.args.items) |a| try scanUsedIdentifiers(a, used);
            for (m.kwargs.items) |kw| try scanUsedIdentifiers(kw.value, used);
        },
        .getattr => |g| try scanUsedIdentifiers(g.target, used),
        .safe_getattr => |g| try scanUsedIdentifiers(g.target, used),
        .setattr => |s| {
            try scanUsedIdentifiers(s.target, used);
            try scanUsedIdentifiers(s.value, used);
        },
        .subscript => |s| {
            try scanUsedIdentifiers(s.target, used);
            try scanUsedIdentifiers(s.index, used);
        },
        .subscript_assign => |s| {
            try scanUsedIdentifiers(s.target, used);
            try scanUsedIdentifiers(s.index, used);
            try scanUsedIdentifiers(s.value, used);
        },
        .slice => |s| {
            try scanUsedIdentifiers(s.target, used);
            if (s.start) |x| try scanUsedIdentifiers(x, used);
            if (s.stop) |x| try scanUsedIdentifiers(x, used);
            if (s.step) |x| try scanUsedIdentifiers(x, used);
        },
        .slice_assign => |s| {
            try scanUsedIdentifiers(s.target, used);
            if (s.start) |x| try scanUsedIdentifiers(x, used);
            if (s.stop) |x| try scanUsedIdentifiers(x, used);
            if (s.step) |x| try scanUsedIdentifiers(x, used);
            try scanUsedIdentifiers(s.value, used);
        },
        .assign => |a| try scanUsedIdentifiers(a.value, used),
        .const_assign => |a| try scanUsedIdentifiers(a.value, used),
        .tuple_assign => |ta| {
            for (ta.targets.items) |t| try scanUsedIdentifiers(t, used);
            try scanUsedIdentifiers(ta.value, used);
        },
        .chained_assign => |ca| {
            for (ca.targets.items) |t| try scanUsedIdentifiers(t, used);
            try scanUsedIdentifiers(ca.value, used);
        },
        .assign_expr => |ae| try scanUsedIdentifiers(ae.value, used),
        .ternary_expr => |t| {
            try scanUsedIdentifiers(t.condition, used);
            try scanUsedIdentifiers(t.true_expr, used);
            try scanUsedIdentifiers(t.false_expr, used);
        },
        .coalesce_expr => |c| {
            try scanUsedIdentifiers(c.left, used);
            try scanUsedIdentifiers(c.right, used);
        },
        .await_expr => |a| try scanUsedIdentifiers(a.value, used),
        .return_stmt => |r| if (r.value) |v| try scanUsedIdentifiers(v, used),
        .yield_stmt => |y| if (y.value) |v| try scanUsedIdentifiers(v, used),
        .yield_expr => |y| if (y.value) |v| try scanUsedIdentifiers(v, used),
        .assert_stmt => |a| {
            try scanUsedIdentifiers(a.condition, used);
            if (a.message) |m| try scanUsedIdentifiers(m, used);
        },
        .del_stmt => |d| try scanUsedIdentifiers(d.target, used),
        .raise_stmt => |r| {
            if (r.value) |v| try scanUsedIdentifiers(v, used);
            if (r.from_exc) |f| try scanUsedIdentifiers(f, used);
        },
        .list_expr, .tuple_expr, .compound_stmt => |l| for (l.items.items) |it| try scanUsedIdentifiers(it, used),
        .list_comp, .set_comp => |sc| {
            try scanUsedIdentifiers(sc.expression, used);
            for (sc.clauses.items) |cl| {
                try scanUsedIdentifiers(cl.iterable, used);
                if (cl.condition) |c| try scanUsedIdentifiers(c, used);
            }
        },
        .dict_comp => |dc| {
            try scanUsedIdentifiers(dc.key, used);
            try scanUsedIdentifiers(dc.value, used);
            for (dc.clauses.items) |cl| {
                try scanUsedIdentifiers(cl.iterable, used);
                if (cl.condition) |c| try scanUsedIdentifiers(c, used);
            }
        },
        .dict_expr => |d| {
            for (d.keys.items) |k| try scanUsedIdentifiers(k, used);
            for (d.values.items) |v| try scanUsedIdentifiers(v, used);
        },
        .if_stmt => |ifs| {
            try scanUsedIdentifiers(ifs.condition, used);
            for (ifs.then_branch.items) |s| try scanUsedIdentifiers(s, used);
            for (ifs.elifs.items) |e| {
                try scanUsedIdentifiers(e.condition, used);
                for (e.then_branch.items) |s| try scanUsedIdentifiers(s, used);
            }
            if (ifs.else_branch) |eb| for (eb.items) |s| try scanUsedIdentifiers(s, used);
        },
        .while_stmt => |w| {
            try scanUsedIdentifiers(w.condition, used);
            for (w.body.items) |s| try scanUsedIdentifiers(s, used);
            if (w.else_body) |eb| for (eb.items) |s| try scanUsedIdentifiers(s, used);
        },
        .for_stmt => |f| {
            try scanUsedIdentifiers(f.iterable, used);
            for (f.body.items) |s| try scanUsedIdentifiers(s, used);
            if (f.else_body) |eb| for (eb.items) |s| try scanUsedIdentifiers(s, used);
        },
        .with_stmt => |w| {
            try scanUsedIdentifiers(w.context_expr, used);
            for (w.body.items) |s| try scanUsedIdentifiers(s, used);
        },
        .try_stmt => |t| {
            for (t.body.items) |s| try scanUsedIdentifiers(s, used);
            for (t.except_clauses.items) |ec| for (ec.body.items) |s| try scanUsedIdentifiers(s, used);
            if (t.except_branch) |eb| for (eb.items) |s| try scanUsedIdentifiers(s, used);
            if (t.else_branch) |eb| for (eb.items) |s| try scanUsedIdentifiers(s, used);
            if (t.finally_branch) |fb| for (fb.items) |s| try scanUsedIdentifiers(s, used);
        },
        .match_stmt => |m| {
            try scanUsedIdentifiers(m.subject, used);
            for (m.cases.items) |c| {
                try scanUsedIdentifiers(c.pattern, used);
                if (c.guard) |g| try scanUsedIdentifiers(g, used);
                for (c.body.items) |s| try scanUsedIdentifiers(s, used);
            }
        },
        .def_stmt => |d| {
            for (d.decorators.items) |dec| try scanUsedIdentifiers(dec, used);
            for (d.params.items) |p| if (p.default_value) |dv| try scanUsedIdentifiers(dv, used);
            for (d.body.items) |s| try scanUsedIdentifiers(s, used);
        },
        .class_stmt => |c| {
            if (c.base_class) |bc| try used.put(bc, true);
            for (c.base_classes.items) |bc| try used.put(bc, true);
            for (c.decorators.items) |dec| try scanUsedIdentifiers(dec, used);
            for (c.methods.items) |s| try scanUsedIdentifiers(s, used);
        },
        .lambda_expr => |l| try scanUsedIdentifiers(l.body, used),
        .type_alias => |ta| try scanUsedIdentifiers(ta.value, used),
        .defer_stmt => |d| for (d.body.items) |s| try scanUsedIdentifiers(s, used),
        .errdefer_stmt => |d| for (d.body.items) |s| try scanUsedIdentifiers(s, used),
        else => {},
    }
}

pub fn collectImports(self: *Transpiler, stmt: *ast.Node) anyerror!void {
    switch (stmt.*) {
        .import_stmt => |i| {
            if (!isImportActive(self, stmt)) return;
            try self.imported_modules.append(self.allocator, i.name);
            const base_name = if (i.alias) |a| a else (if (std.mem.endsWith(u8, i.name, ".zig") or std.mem.endsWith(u8, i.name, ".h") or std.mem.endsWith(u8, i.name, ".c")) std.fs.path.stem(i.name) else if (std.mem.indexOfScalar(u8, i.name, '.')) |dot_idx| i.name[0..dot_idx] else i.name);
            if (i.is_lazy) try self.lazy_imports.put(base_name, true);
            try self.module_aliases.put(base_name, i.name);
            try recordImportName(self, i.name);
            try recordImportName(self, base_name);
            if (std.mem.endsWith(u8, i.name, ".h") or std.mem.endsWith(u8, i.name, ".c")) {
                try self.c_imported_modules.put(base_name, true);
            } else if (!i.is_lazy and self.collect_fn_depth == 0) {
                try self.direct_import_modules.put(base_name, true);
            }
        },
        .from_import => |f| {
            if (!isImportActive(self, stmt)) return;
            var is_all_dots = true;
            for (f.module) |c| {
                if (c != '.') { is_all_dots = false; break; }
            }
            const full_mod = if (is_all_dots and !std.mem.eql(u8, f.name, "*"))
                try std.fmt.allocPrint(self.allocator, "{s}{s}", .{ f.module, f.name })
            else
                f.module;
            try self.imported_modules.append(self.allocator, full_mod);
            if (f.alias) |a| try self.module_aliases.put(a, full_mod);
            const base_mod = if (std.mem.endsWith(u8, full_mod, ".zig") or std.mem.endsWith(u8, full_mod, ".h") or std.mem.endsWith(u8, full_mod, ".c")) std.fs.path.stem(full_mod) else (if (is_all_dots) f.name else full_mod);
            try self.module_aliases.put(base_mod, full_mod);
            const target_name = if (f.alias) |a| a else f.name;
            if (f.is_lazy) try self.lazy_imports.put(base_mod, true);
            if (!std.mem.eql(u8, target_name, "*")) {
                try self.module_aliases.put(target_name, full_mod);
                try recordImportName(self, target_name);
            }
            try recordImportName(self, full_mod);
            try recordImportName(self, base_mod);
            if (std.mem.endsWith(u8, full_mod, ".h") or std.mem.endsWith(u8, full_mod, ".c")) {
                try self.c_imported_modules.put(base_mod, true);
            }
        },
        .def_stmt => |d| {
            if (d.is_async) self.has_async_def = true;
            self.collect_fn_depth += 1;
            defer self.collect_fn_depth -= 1;
            for (d.body.items) |s| try collectImports(self, s);
        },
        .if_stmt => |ifs| {
            for (ifs.then_branch.items) |s| try collectImports(self, s);
            for (ifs.elifs.items) |e| for (e.then_branch.items) |s| try collectImports(self, s);
            if (ifs.else_branch) |eb| for (eb.items) |s| try collectImports(self, s);
        },
        .while_stmt => |w| {
            for (w.body.items) |s| try collectImports(self, s);
            if (w.else_body) |eb| for (eb.items) |s| try collectImports(self, s);
        },
        .for_stmt => |f| {
            for (f.body.items) |s| try collectImports(self, s);
            if (f.else_body) |eb| for (eb.items) |s| try collectImports(self, s);
        },
        .with_stmt => |w| for (w.body.items) |s| try collectImports(self, s),
        .try_stmt => |t| {
            for (t.body.items) |s| try collectImports(self, s);
            for (t.except_clauses.items) |ec| for (ec.body.items) |s| try collectImports(self, s);
            if (t.except_branch) |e| for (e.items) |s| try collectImports(self, s);
            if (t.else_branch) |eb| for (eb.items) |s| try collectImports(self, s);
            if (t.finally_branch) |fb| for (fb.items) |s| try collectImports(self, s);
        },
        .match_stmt => |m| for (m.cases.items) |c| for (c.body.items) |s| try collectImports(self, s),
        .class_stmt => |c| for (c.methods.items) |s| try collectImports(self, s),
        .compound_stmt => |cs| for (cs.items.items) |s| try collectImports(self, s),
        .defer_stmt => |d| for (d.body.items) |s| try collectImports(self, s),
        .errdefer_stmt => |d| for (d.body.items) |s| try collectImports(self, s),
        else => {},
    }
}
