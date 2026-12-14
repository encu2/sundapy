const std = @import("std");
const ast = @import("../core/ast.zig");
const Transpiler = @import("transpiler.zig").Transpiler;

pub fn isModuleBuiltinVar(name: []const u8) bool {
    return std.mem.eql(u8, name, "__name__") or
        std.mem.eql(u8, name, "__file__") or
        std.mem.eql(u8, name, "__package__") or
        std.mem.eql(u8, name, "__loader__") or
        std.mem.eql(u8, name, "__spec__") or
        std.mem.eql(u8, name, "__doc__");
}

pub fn isModuleBuiltinConstant(name: []const u8) bool {
    return std.mem.eql(u8, name, "int") or
        std.mem.eql(u8, name, "float") or
        std.mem.eql(u8, name, "str") or
        std.mem.eql(u8, name, "bytes") or
        std.mem.eql(u8, name, "list") or
        std.mem.eql(u8, name, "tuple") or
        std.mem.eql(u8, name, "dict") or
        std.mem.eql(u8, name, "set") or
        std.mem.eql(u8, name, "bool") or
        std.mem.eql(u8, name, "Ellipsis") or
        std.mem.eql(u8, name, "NotImplemented");
}

/// Strips the `@"..."` quoting that `escapeKeyword` adds, for identifiers that get a
/// prefix/suffix glued on (`_sundapy_is_abi_<name>`, `<name>_dyn`): `_sundapy_is_abi_@"error"`
/// is a parse error, while `_sundapy_is_abi_error` is a plain valid identifier.
pub fn bareIdent(esc: []const u8) []const u8 {
    if (esc.len >= 3 and esc[0] == '@' and esc[1] == '"' and esc[esc.len - 1] == '"') return esc[2 .. esc.len - 1];
    return esc;
}

/// Opens an error-propagating call inside an expression block. A bare `try` there returns from
/// the *enclosing Zig function*, silently skipping an active Python `try:`/`except` (and is a
/// compile error inside `defer`). Pair with `emitPropagateClose`.
pub fn emitPropagateOpen(self: *Transpiler) !void {
    if (self.try_depth > 0 or self.in_defer) try self.emit("(", .{}) else try self.emit("try ", .{});
}

pub fn emitPropagateCloseOr(self: *Transpiler, defer_fallback: []const u8) !void {
    if (self.in_defer) {
        try self.emit(" catch {s})", .{defer_fallback});
    } else if (self.try_depth > 0) {
        self.label_counter += 1;
        try self.emit(" catch |_e_prop_{d}| break :try_blk_{d} _e_prop_{d})", .{ self.label_counter, self.try_depth, self.label_counter });
    }
}

pub fn emitPropagateClose(self: *Transpiler) !void {
    try emitPropagateCloseOr(self, "Dynamic.initNone()");
}

pub fn isModOrAlias(self: *Transpiler, name: []const u8) bool {
    if (self.module_aliases.get(name) != null) return true;
    for (self.imported_modules.items) |mod| {
        if (std.mem.eql(u8, name, mod)) return true;
        if (std.mem.startsWith(u8, mod, name) and mod.len > name.len and mod[name.len] == '.') return true;
    }
    return false;
}

pub fn isFromImport(program: std.ArrayList(*ast.Node), name: []const u8) bool {
    for (program.items) |stmt| {
        if (stmt.* == .from_import and std.mem.eql(u8, if (stmt.from_import.alias) |a| a else stmt.from_import.name, name)) return true;
    }
    return false;
}

pub fn resolveStructTypeName(self: *Transpiler, program: std.ArrayList(*ast.Node), node: *ast.Node) ?[]const u8 {
    return resolveTypePath(self, program, node, true);
}

/// `is_leaf` is true for the callee itself (must name a type) and false for a dotted prefix
/// (must name a module/namespace). A from-imported *leaf* name such as `add_i32` or a Python
/// function is a value, not a type, even though `collectImports` registers it as an alias.
fn resolveTypePath(self: *Transpiler, program: std.ArrayList(*ast.Node), node: *ast.Node, is_leaf: bool) ?[]const u8 {
    return switch (node.*) {
        .identifier => |i| blk: {
            const capital = i.name.len > 0 and i.name[0] >= 'A' and i.name[0] <= 'Z';
            const from_imported = isFromImport(program, i.name);
            if (is_leaf and from_imported) break :blk if (capital) i.name else null;
            break :blk if (isModOrAlias(self, i.name) or ((self.classes.contains(i.name) or from_imported) and capital)) i.name else null;
        },
        .getattr => |g| blk: {
            const parent = resolveTypePath(self, program, g.target, false) orelse break :blk null;
            break :blk std.fmt.allocPrint(self.allocator, "{s}.{s}", .{ parent, g.attr }) catch null;
        },
        else => null,
    };
}

pub fn emitGlobalTupleTarget(self: *Transpiler, tgt: *ast.Node, global_vars: *std.StringHashMap(bool)) anyerror!void {
    switch (tgt.*) {
        .identifier => |id| {
            if (!global_vars.contains(id.name)) {
                try global_vars.put(id.name, true);
                const esc_id = try self.escapeKeyword(id.name);
                defer self.allocator.free(esc_id);
                try self.emit("pub var {s}: Dynamic = undefined;\n", .{esc_id});
            }
        },
        .starred => |s| try emitGlobalTupleTarget(self, s.value, global_vars),
        .list_expr, .tuple_expr => |lt| {
            for (lt.items.items) |item| try emitGlobalTupleTarget(self, item, global_vars);
        },
        else => {},
    }
}

/// Emits `pub const <ident> = @import("<prefix>__cimport/<stem>.zig");` for a C header import.
/// Zig 0.17 removed `@cImport`; the header is translated by `core/cimport.zig` at transpile time.
pub fn emitCHeaderImport(self: *Transpiler, ident: []const u8, header: []const u8, prefix: []const u8) !void {
    const cimport = @import("../core/cimport.zig");
    const stem = try cimport.moduleStem(self.allocator, header);
    defer self.allocator.free(stem);
    try self.emit("pub const {s} = @import(\"{s}{s}/{s}.zig\");\n", .{ ident, prefix, cimport.out_subdir, stem });
}

fn collectBlockTarget(target: *ast.Node, vars: *std.StringHashMap(bool)) anyerror!void {
    switch (target.*) {
        .identifier => |id| try vars.put(id.name, true),
        .starred => |s| try collectBlockTarget(s.value, vars),
        .list_expr, .tuple_expr => |lt| for (lt.items.items) |it| try collectBlockTarget(it, vars),
        else => {},
    }
}

/// Collects module-scope variables assigned inside top-level control-flow blocks
/// (`with`, `if`, `for`, `while`, `try`, `match`) so they stay in scope after the block.
/// Does not descend into nested `def` or `class` bodies and never hoists `class` names.
pub fn collectTopLevelBlockVars(node: *ast.Node, vars: *std.StringHashMap(bool)) anyerror!void {
    switch (node.*) {
        .assign => |a| {
            try vars.put(a.target, true);
            try collectTopLevelBlockVars(a.value, vars);
        },
        .ann_decl => |ad| try vars.put(ad.target, true),
        .const_assign => |ca| {
            try vars.put(ca.target, true);
            try collectTopLevelBlockVars(ca.value, vars);
        },
        .tuple_assign => |ta| {
            for (ta.targets.items) |tgt| try collectBlockTarget(tgt, vars);
            try collectTopLevelBlockVars(ta.value, vars);
        },
        .chained_assign => |ca| {
            for (ca.targets.items) |tgt| try collectBlockTarget(tgt, vars);
            try collectTopLevelBlockVars(ca.value, vars);
        },
        .assign_expr => |ae| {
            if (ae.target.* == .identifier) try vars.put(ae.target.identifier.name, true);
            try collectTopLevelBlockVars(ae.value, vars);
        },
        .def_stmt => |d| try vars.put(d.name, true),
        .class_stmt => {},
        .type_alias => |ta| try vars.put(ta.name, true),
        .compound_stmt => |cs| for (cs.items.items) |s| try collectTopLevelBlockVars(s, vars),
        .with_stmt => |w| {
            try collectTopLevelBlockVars(w.context_expr, vars);
            if (w.as_name) |an| if (std.mem.indexOfScalar(u8, an, '.') == null) try vars.put(an, true);
            for (w.body.items) |s| try collectTopLevelBlockVars(s, vars);
        },
        .if_stmt => |ifs| {
            try collectTopLevelBlockVars(ifs.condition, vars);
            for (ifs.then_branch.items) |s| try collectTopLevelBlockVars(s, vars);
            for (ifs.elifs.items) |eb| {
                try collectTopLevelBlockVars(eb.condition, vars);
                for (eb.then_branch.items) |s| try collectTopLevelBlockVars(s, vars);
            }
            if (ifs.else_branch) |eb| for (eb.items) |s| try collectTopLevelBlockVars(s, vars);
        },
        .while_stmt => |w| {
            try collectTopLevelBlockVars(w.condition, vars);
            for (w.body.items) |s| try collectTopLevelBlockVars(s, vars);
            if (w.else_body) |eb| for (eb.items) |s| try collectTopLevelBlockVars(s, vars);
        },
        .for_stmt => |f| {
            var it = std.mem.splitScalar(u8, f.iterator, ',');
            while (it.next()) |raw| {
                const nm = std.mem.trim(u8, raw, " ()[]*\t\r\n");
                if (nm.len > 0) try vars.put(nm, true);
            }
            for (f.body.items) |s| try collectTopLevelBlockVars(s, vars);
            if (f.else_body) |eb| for (eb.items) |s| try collectTopLevelBlockVars(s, vars);
        },
        .try_stmt => |t| {
            for (t.body.items) |s| try collectTopLevelBlockVars(s, vars);
            for (t.except_clauses.items) |ec| {
                if (ec.except_as) |ea| try vars.put(ea, true);
                for (ec.body.items) |s| try collectTopLevelBlockVars(s, vars);
            }
            if (t.except_as) |ea| try vars.put(ea, true);
            if (t.except_branch) |eb| for (eb.items) |s| try collectTopLevelBlockVars(s, vars);
            if (t.else_branch) |eb| for (eb.items) |s| try collectTopLevelBlockVars(s, vars);
            if (t.finally_branch) |fb| for (fb.items) |s| try collectTopLevelBlockVars(s, vars);
        },
        .match_stmt => |m| {
            try collectTopLevelBlockVars(m.subject, vars);
            for (m.cases.items) |cb| {
                try @import("stmt/stmt_match_pattern.zig").collectPatternVars(cb.pattern, vars);
                if (cb.as_name) |an| if (!std.mem.eql(u8, an, "_")) try vars.put(an, true);
                if (cb.guard) |g| try collectTopLevelBlockVars(g, vars);
                for (cb.body.items) |s| try collectTopLevelBlockVars(s, vars);
            }
        },
        .call => |c| {
            try collectTopLevelBlockVars(c.callee, vars);
            for (c.args.items) |a| try collectTopLevelBlockVars(a, vars);
            for (c.kwargs.items) |kw| try collectTopLevelBlockVars(kw.value, vars);
        },
        .method_call => |m| {
            try collectTopLevelBlockVars(m.target, vars);
            for (m.args.items) |a| try collectTopLevelBlockVars(a, vars);
            for (m.kwargs.items) |kw| try collectTopLevelBlockVars(kw.value, vars);
        },
        .binary => |b| {
            try collectTopLevelBlockVars(b.left, vars);
            try collectTopLevelBlockVars(b.right, vars);
        },
        .unary => |u| try collectTopLevelBlockVars(u.right, vars),
        .ternary_expr => |t| {
            try collectTopLevelBlockVars(t.condition, vars);
            try collectTopLevelBlockVars(t.true_expr, vars);
            try collectTopLevelBlockVars(t.false_expr, vars);
        },
        else => {},
    }
}
