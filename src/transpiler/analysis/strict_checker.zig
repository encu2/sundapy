const std = @import("std");
const ast = @import("../../core/ast.zig");
const diag = @import("diagnostic.zig");
const cls = @import("strict_checker_class.zig");

const VarState = cls.VarState;

pub const StrictChecker = struct {
    allocator: std.mem.Allocator,
    file_path: []const u8,
    source: []const u8,
    is_global_strict: bool,
    current_return_type: ?[]const u8 = null,
    classes: std.StringHashMap(*ast.Node),
    deprecated_syms: std.StringHashMap(bool),
    disjoint_classes: std.StringHashMap(bool),
    readonly_td_fields: std.StringHashMap(bool),
    type_guards: std.StringHashMap([]const u8),
    module_globals: std.StringHashMap(VarState),

    pub fn init(allocator: std.mem.Allocator, file_path: []const u8, source: []const u8, is_global_strict: bool) StrictChecker {
        return .{
            .allocator = allocator,
            .file_path = file_path,
            .source = source,
            .is_global_strict = is_global_strict,
            .classes = std.StringHashMap(*ast.Node).init(allocator),
            .deprecated_syms = std.StringHashMap(bool).init(allocator),
            .disjoint_classes = std.StringHashMap(bool).init(allocator),
            .readonly_td_fields = std.StringHashMap(bool).init(allocator),
            .type_guards = std.StringHashMap([]const u8).init(allocator),
            .module_globals = std.StringHashMap(VarState).init(allocator),
        };
    }

    pub fn deinit(self: *StrictChecker) void {
        self.classes.deinit();
        self.deprecated_syms.deinit();
        self.disjoint_classes.deinit();
        var ro_it = self.readonly_td_fields.keyIterator();
        while (ro_it.next()) |k| self.allocator.free(k.*);
        self.readonly_td_fields.deinit();
        self.type_guards.deinit();
        self.module_globals.deinit();
    }

    pub fn checkProgram(self: *StrictChecker, stmts: []const *ast.Node) anyerror!void {
        for (stmts) |s| try self.collectTopDecl(s);
        for (stmts) |s| {
            if (s.* == .class_stmt) {
                try cls.validateClass(self.file_path, self.source, &self.classes, &self.disjoint_classes, s.class_stmt);
            }
        }

        var env = std.StringHashMap(VarState).init(self.allocator);
        defer env.deinit();
        var cur_strict = self.is_global_strict;
        for (stmts) |s| {
            if (s.* == .directive_strict) {
                cur_strict = true;
                continue;
            }
            try self.checkStmt(s, &env, cur_strict, false);
        }
    }

    fn collectTopDecl(self: *StrictChecker, s: *ast.Node) !void {
        switch (s.*) {
            .class_stmt => |c| {
                try self.classes.put(c.name, s);
                if (cls.hasDecorator(c.decorators.items, "deprecated")) try self.deprecated_syms.put(c.name, true);
                if (cls.hasDecorator(c.decorators.items, "disjoint_base")) try self.disjoint_classes.put(c.name, true);
                if (cls.isTypedDictBase(c)) {
                    for (c.methods.items) |m| {
                        if (m.* == .ann_decl and m.ann_decl.type_ann != null) {
                            const ta = std.mem.trim(u8, m.ann_decl.type_ann.?, " \t");
                            if (std.mem.indexOf(u8, ta, "ReadOnly[") != null) {
                                const key = try std.fmt.allocPrint(self.allocator, "{s}.{s}", .{ c.name, m.ann_decl.target });
                                try self.readonly_td_fields.put(key, true);
                            }
                        }
                    }
                }
            },
            .def_stmt => |d| {
                if (cls.hasDecorator(d.decorators.items, "deprecated")) try self.deprecated_syms.put(d.name, true);
                if (d.return_type) |rt| {
                    const tr = std.mem.trim(u8, rt, " \t");
                    if (cls.extractGuardTarget(tr)) |tgt| try self.type_guards.put(d.name, tgt);
                }
            },
            .assign => |a| {
                if (!self.module_globals.contains(a.target)) {
                    try self.module_globals.put(a.target, .{ .ty = a.type_ann orelse "Dynamic", .assigned = true });
                }
            },
            .const_assign => |ca| {
                if (!self.module_globals.contains(ca.target)) {
                    try self.module_globals.put(ca.target, .{ .ty = ca.type_ann orelse "Dynamic", .assigned = true, .readonly = true });
                }
            },
            .ann_decl => |ad| {
                if (!self.module_globals.contains(ad.target)) {
                    try self.module_globals.put(ad.target, .{ .ty = ad.type_ann orelse "Dynamic", .assigned = false });
                }
            },
            else => {},
        }
    }

    fn checkBlock(self: *StrictChecker, stmts: []const *ast.Node, env: *std.StringHashMap(VarState), in_strict: bool, in_fn: bool) anyerror!void {
        for (stmts) |s| try self.checkStmt(s, env, in_strict, in_fn);
    }

    fn checkStmt(self: *StrictChecker, stmt: *ast.Node, env: *std.StringHashMap(VarState), in_strict: bool, in_fn: bool) anyerror!void {
        switch (stmt.*) {
            .try_stmt => |t| {
                if (t.finally_branch) |fb| try cls.checkFinallyPep765(self.file_path, self.source, fb.items, false);
                try self.checkBlock(t.body.items, env, in_strict, in_fn);
                for (t.except_clauses.items) |ec| {
                    var e_env = try env.clone();
                    defer e_env.deinit();
                    if (ec.except_as) |an| try e_env.put(an, .{ .ty = "Exception", .assigned = true });
                    try self.checkBlock(ec.body.items, &e_env, in_strict, in_fn);
                }
                if (t.else_branch) |eb| try self.checkBlock(eb.items, env, in_strict, in_fn);
                if (t.finally_branch) |fb| try self.checkBlock(fb.items, env, in_strict, in_fn);
            },
            .def_stmt => |d| {
                const fn_strict = in_strict or d.is_strict;
                var fn_env = std.StringHashMap(VarState).init(self.allocator);
                defer fn_env.deinit();
                var m_it = self.module_globals.iterator();
                while (m_it.next()) |e| try fn_env.put(e.key_ptr.*, e.value_ptr.*);
                var it = env.iterator();
                while (it.next()) |e| try fn_env.put(e.key_ptr.*, e.value_ptr.*);
                for (d.params.items) |p| {
                    const is_self_cls = std.mem.eql(u8, p.name, "self") or std.mem.eql(u8, p.name, "cls");
                    if (fn_strict and p.type_ann == null and !is_self_cls) {
                        var mbuf: [160]u8 = undefined;
                        const msg = std.fmt.bufPrint(&mbuf, "parameter '{s}' in #strict function '{s}' requires an explicit type annotation", .{ p.name, d.name }) catch "missing parameter type annotation";
                        diag.emit(self.file_path, self.source, p.span, .err, "E0101", msg, "add a static type annotation, e.g. `x: i64`");
                        return error.MissingTypeAnnotation;
                    }
                    if (self.is_global_strict and p.type_ann != null and cls.isImplicitDynamicType(p.type_ann.?)) {
                        diag.emit(self.file_path, self.source, p.span, .err, "E0102", "implicit Dynamic/Any type is forbidden in global #strict mode", "use a concrete static type such as `i64`, `f64`, `str`, or `list[i64]`");
                        return error.DynamicLeakInStrict;
                    }
                    try fn_env.put(p.name, .{ .ty = p.type_ann orelse "Dynamic", .assigned = true });
                }
                if (fn_strict and d.return_type == null and !std.mem.eql(u8, d.name, "__init__")) {
                    var mbuf: [160]u8 = undefined;
                    const msg = std.fmt.bufPrint(&mbuf, "#strict function '{s}' requires an explicit return type annotation", .{d.name}) catch "missing return type annotation";
                    diag.emit(self.file_path, self.source, d.span, .err, "E0101", msg, "add `-> void` or an explicit return type");
                    return error.MissingTypeAnnotation;
                }
                if (self.is_global_strict and d.return_type != null and cls.isImplicitDynamicType(d.return_type.?)) {
                    diag.emit(self.file_path, self.source, d.span, .err, "E0102", "Dynamic/Any return type is forbidden in global #strict mode", "specify a concrete static return type");
                    return error.DynamicLeakInStrict;
                }
                const prev_ret_ty = self.current_return_type;
                self.current_return_type = d.return_type;
                defer self.current_return_type = prev_ret_ty;
                try self.checkBlock(d.body.items, &fn_env, fn_strict, true);
            },
            .class_stmt => |c| {
                for (c.methods.items) |m| {
                    if (m.* == .def_stmt) try self.checkStmt(m, env, in_strict, true);
                }
            },
            .ann_decl => |ad| {
                if (self.is_global_strict and ad.type_ann != null and cls.isImplicitDynamicType(ad.type_ann.?)) {
                    diag.emit(self.file_path, self.source, ad.span, .err, "E0102", "implicit Dynamic/Any type is forbidden in global #strict mode", "use a concrete static type");
                    return error.DynamicLeakInStrict;
                }
                if (!env.contains(ad.target)) {
                    try env.put(ad.target, .{ .ty = ad.type_ann orelse "Dynamic", .assigned = false });
                }
            },
            .assign => |a| {
                try self.checkExpr(a.value, env, in_strict);
                if (in_strict) {
                    if (a.type_ann) |ta| {
                        if (self.is_global_strict and cls.isImplicitDynamicType(ta)) {
                            diag.emit(self.file_path, self.source, a.span, .err, "E0102", "implicit Dynamic/Any type is forbidden in global #strict mode", "use a concrete static type");
                            return error.DynamicLeakInStrict;
                        }
                        try cls.checkNarrowing(self.file_path, self.source, ta, a.value, env, a.span);
                        try env.put(a.target, .{ .ty = ta, .assigned = true });
                    } else if (env.getPtr(a.target)) |vs| {
                        try cls.checkNarrowing(self.file_path, self.source, vs.ty, a.value, env, a.span);
                        vs.assigned = true;
                    } else {
                        var mbuf: [160]u8 = undefined;
                        const msg = std.fmt.bufPrint(&mbuf, "variable '{s}' requires explicit static type annotation in #strict mode", .{a.target}) catch "missing type annotation";
                        diag.emit(self.file_path, self.source, a.span, .err, "E0101", msg, "annotate the declaration, e.g. `x: i64 = ...`");
                        return error.MissingTypeAnnotation;
                    }
                } else {
                    try env.put(a.target, .{ .ty = a.type_ann orelse "Dynamic", .assigned = true });
                }
            },
            .const_assign => |ca| {
                try self.checkExpr(ca.value, env, in_strict);
                if (in_strict and ca.type_ann != null) {
                    if (self.is_global_strict and cls.isImplicitDynamicType(ca.type_ann.?)) {
                        diag.emit(self.file_path, self.source, ca.span, .err, "E0102", "implicit Dynamic/Any type is forbidden in global #strict mode", "use a concrete static type");
                        return error.DynamicLeakInStrict;
                    }
                    try cls.checkNarrowing(self.file_path, self.source, ca.type_ann.?, ca.value, env, ca.span);
                }
                try env.put(ca.target, .{ .ty = ca.type_ann orelse "Dynamic", .assigned = true, .readonly = true });
            },
            .setattr => |sa| {
                try self.checkExpr(sa.target, env, in_strict);
                try self.checkExpr(sa.value, env, in_strict);
                if (sa.target.* == .identifier) {
                    if (env.get(sa.target.identifier.name)) |vs| {
                        const key = try std.fmt.allocPrint(self.allocator, "{s}.{s}", .{ vs.ty, sa.attr });
                        defer self.allocator.free(key);
                        if (self.readonly_td_fields.contains(key)) {
                            diag.emit(self.file_path, self.source, sa.span, .err, "E0705", "cannot mutate ReadOnly TypedDict field (PEP 705)", "remove the write or drop ReadOnly[...] on the field");
                            return error.ReadOnlyViolation;
                        }
                    }
                }
            },
            .subscript_assign => |sa| {
                try self.checkExpr(sa.target, env, in_strict);
                try self.checkExpr(sa.index, env, in_strict);
                try self.checkExpr(sa.value, env, in_strict);
                if (sa.target.* == .identifier and sa.index.* == .string) {
                    if (env.get(sa.target.identifier.name)) |vs| {
                        const key = try std.fmt.allocPrint(self.allocator, "{s}.{s}", .{ vs.ty, sa.index.string });
                        defer self.allocator.free(key);
                        if (self.readonly_td_fields.contains(key)) {
                            diag.emit(self.file_path, self.source, sa.span, .err, "E0705", "cannot mutate ReadOnly TypedDict item (PEP 705)", "ReadOnly fields cannot be reassigned");
                            return error.ReadOnlyViolation;
                        }
                    }
                }
            },
            .if_stmt => |ifs| try self.checkIfStmt(ifs, env, in_strict, in_fn),
            .match_stmt => |m| try self.checkMatchStmt(m, env, in_strict, in_fn),
            .while_stmt => |w| {
                try self.checkExpr(w.condition, env, in_strict);
                var loop_env = try env.clone();
                defer loop_env.deinit();
                try self.checkBlock(w.body.items, &loop_env, in_strict, in_fn);
                if (w.else_body) |eb| try self.checkBlock(eb.items, env, in_strict, in_fn);
            },
            .for_stmt => |f| {
                try self.checkExpr(f.iterable, env, in_strict);
                var loop_env = try env.clone();
                defer loop_env.deinit();
                const it_nm = std.mem.trim(u8, f.iterator, " ()[]\t");
                if (it_nm.len > 0 and std.mem.indexOfScalar(u8, it_nm, ',') == null) {
                    try loop_env.put(it_nm, .{ .ty = if (in_strict) "i64" else "Dynamic", .assigned = true });
                }
                try self.checkBlock(f.body.items, &loop_env, in_strict, in_fn);
                if (f.else_body) |eb| try self.checkBlock(eb.items, env, in_strict, in_fn);
            },
            .with_stmt => |w| {
                try self.checkExpr(w.context_expr, env, in_strict);
                var w_env = try env.clone();
                defer w_env.deinit();
                if (w.as_name) |an| try w_env.put(an, .{ .ty = "ArenaHandle", .assigned = true });
                try self.checkBlock(w.body.items, &w_env, in_strict, in_fn);
            },
            .defer_stmt => |ds| try self.checkBlock(ds.body.items, env, in_strict, in_fn),
            .errdefer_stmt => |eds| try self.checkBlock(eds.body.items, env, in_strict, in_fn),
            .return_stmt => |r| if (r.value) |v| {
                try self.checkExpr(v, env, in_strict);
                if (in_strict) if (self.current_return_type) |rt| try cls.checkNarrowing(self.file_path, self.source, rt, v, env, r.span);
            },
            .assert_stmt => |a| {
                try self.checkExpr(a.condition, env, in_strict);
                if (a.message) |m| try self.checkExpr(m, env, in_strict);
            },
            .compound_stmt => |cs| try self.checkBlock(cs.items.items, env, in_strict, in_fn),
            else => try self.checkExpr(stmt, env, in_strict),
        }
    }

    fn checkIfStmt(self: *StrictChecker, ifs: anytype, env: *std.StringHashMap(VarState), in_strict: bool, in_fn: bool) anyerror!void {
        try self.checkExpr(ifs.condition, env, in_strict);
        var then_env = try env.clone();
        defer then_env.deinit();
        if (ifs.condition.* == .call and ifs.condition.call.callee.* == .identifier and ifs.condition.call.args.items.len >= 1) {
            if (self.type_guards.get(ifs.condition.call.callee.identifier.name)) |narrow_ty| {
                if (ifs.condition.call.args.items[0].* == .identifier) {
                    try then_env.put(ifs.condition.call.args.items[0].identifier.name, .{ .ty = narrow_ty, .assigned = true });
                }
            }
        }
        try self.checkBlock(ifs.then_branch.items, &then_env, in_strict, in_fn);

        var all_assigned = std.StringHashMap(bool).init(self.allocator);
        defer all_assigned.deinit();
        if (ifs.else_branch != null) {
            var it = then_env.iterator();
            while (it.next()) |e| if (e.value_ptr.assigned) try all_assigned.put(e.key_ptr.*, true);
        }
        for (ifs.elifs.items) |eb| {
            try self.checkExpr(eb.condition, env, in_strict);
            var e_env = try env.clone();
            defer e_env.deinit();
            try self.checkBlock(eb.then_branch.items, &e_env, in_strict, in_fn);
            if (ifs.else_branch != null) {
                var a_it = all_assigned.keyIterator();
                while (a_it.next()) |k| {
                    if (e_env.get(k.*)) |vs| {
                        if (!vs.assigned) try all_assigned.put(k.*, false);
                    } else try all_assigned.put(k.*, false);
                }
            }
        }
        if (ifs.else_branch) |eb| {
            var else_env = try env.clone();
            defer else_env.deinit();
            try self.checkBlock(eb.items, &else_env, in_strict, in_fn);
            var a_it = all_assigned.iterator();
            while (a_it.next()) |e| {
                if (!e.value_ptr.*) continue;
                if (else_env.get(e.key_ptr.*)) |vs| {
                    if (vs.assigned) {
                        if (env.getPtr(e.key_ptr.*)) |outer_vs| outer_vs.assigned = true;
                    }
                }
            }
        }
    }

    fn checkMatchStmt(self: *StrictChecker, m: anytype, env: *std.StringHashMap(VarState), in_strict: bool, in_fn: bool) anyerror!void {
        try self.checkExpr(m.subject, env, in_strict);
        var has_wildcard = false;
        var seen_true = false;
        var seen_false = false;
        for (m.cases.items) |cb| {
            if (cb.guard == null and cb.pattern.* == .identifier) {
                const nm = cb.pattern.identifier.name;
                if (std.mem.eql(u8, nm, "True")) seen_true = true
                else if (std.mem.eql(u8, nm, "False")) seen_false = true
                else has_wildcard = true;
            }
            var c_env = try env.clone();
            defer c_env.deinit();
            try self.checkBlock(cb.body.items, &c_env, in_strict, in_fn);
        }
        if (in_strict and !has_wildcard and !(seen_true and seen_false)) {
            diag.emit(self.file_path, self.source, m.span, .err, "E0004", "non-exhaustive match expression in #strict mode", "add a catch-all arm `case _:` to handle all remaining cases");
            return error.NonExhaustiveMatch;
        }
    }

    fn checkExpr(self: *const StrictChecker, node: *const ast.Node, env: *const std.StringHashMap(VarState), in_strict: bool) anyerror!void {
        switch (node.*) {
            .identifier => |id| {
                if (in_strict) {
                    if (env.get(id.name)) |vs| {
                        if (!vs.assigned) {
                            var mbuf: [160]u8 = undefined;
                            const msg = std.fmt.bufPrint(&mbuf, "use of possibly-uninitialized variable '{s}' in #strict mode", .{id.name}) catch "use of uninitialized variable";
                            diag.emit(self.file_path, self.source, id.span, .err, "E0381", msg, "assign a value on every control-flow path before reading");
                            return error.UninitializedVariable;
                        }
                    }
                }
            },
            .call => |c| {
                if (c.callee.* == .identifier and self.deprecated_syms.contains(c.callee.identifier.name)) {
                    var mbuf: [160]u8 = undefined;
                    const msg = std.fmt.bufPrint(&mbuf, "call to @deprecated symbol '{s}' (PEP 702)", .{c.callee.identifier.name}) catch "use of deprecated symbol";
                    diag.emit(self.file_path, self.source, c.span, .warn, "W0702", msg, null);
                }
                try self.checkExpr(c.callee, env, in_strict);
                for (c.args.items) |a| try self.checkExpr(a, env, in_strict);
                for (c.kwargs.items) |kw| try self.checkExpr(kw.value, env, in_strict);
            },
            .method_call => |m| {
                try self.checkExpr(m.target, env, in_strict);
                for (m.args.items) |a| try self.checkExpr(a, env, in_strict);
                for (m.kwargs.items) |kw| try self.checkExpr(kw.value, env, in_strict);
            },
            .binary => |b| { try self.checkExpr(b.left, env, in_strict); try self.checkExpr(b.right, env, in_strict); },
            .unary => |u| try self.checkExpr(u.right, env, in_strict),
            .getattr => |g| try self.checkExpr(g.target, env, in_strict),
            .subscript => |s| { try self.checkExpr(s.target, env, in_strict); try self.checkExpr(s.index, env, in_strict); },
            .ternary_expr => |t| { try self.checkExpr(t.condition, env, in_strict); try self.checkExpr(t.true_expr, env, in_strict); try self.checkExpr(t.false_expr, env, in_strict); },
            .list_expr, .tuple_expr => |l| for (l.items.items) |it| try self.checkExpr(it, env, in_strict),
            else => {},
        }
    }
};
