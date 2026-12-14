const std = @import("std");
const ast = @import("../../core/ast.zig");
const Transpiler = @import("../transpiler.zig").Transpiler;

pub fn getRootId(node: *ast.Node) ?[]const u8 {
    return switch (node.*) {
        .identifier => |i| i.name,
        .getattr => |g| getRootId(g.target),
        else => null,
    };
}

pub fn emitDirectTarget(self: *Transpiler, node: *ast.Node) anyerror!void {
    switch (node.*) {
        .identifier => |i| {
            if (self.scoped_aliases.get(i.name)) |alias| {
                try self.emit("{s}", .{alias});
                return;
            }
            var is_mod = false;
            for (self.imported_modules.items) |mod| {
                if (std.mem.eql(u8, i.name, mod)) { is_mod = true; break; }
            }
            if (!is_mod and self.module_aliases.get(i.name) != null) is_mod = true;
            const esc = try self.escapeKeyword(i.name);
            defer self.allocator.free(esc);
            if (is_mod and !self.isFnLocalImport(i.name)) {
                try self.emit("_sundapy_mod.{s}", .{esc});
            } else {
                try self.emit("{s}", .{esc});
            }
        },
        .getattr => |g| {
            try emitDirectTarget(self, g.target);
            const esc = try self.escapeKeyword(g.attr);
            defer self.allocator.free(esc);
            try self.emit(".{s}", .{esc});
        },
        else => try self.transpileExpr(node),
    }
}

pub fn isModifiableLocalVar(self: *Transpiler, nm: []const u8) bool {
    if (std.mem.eql(u8, nm, "True") or std.mem.eql(u8, nm, "False") or std.mem.eql(u8, nm, "None") or std.mem.eql(u8, nm, "Ellipsis") or std.mem.eql(u8, nm, "NotImplemented")) return false;
    if (@import("expr_ident.zig").isBuiltinExceptionName(nm) or @import("expr_ident.zig").isBuiltinTypeName(nm)) return false;
    return self.escape_analyzer.variables.contains(nm);
}

pub fn emitTargetWriteback(self: *Transpiler, name: []const u8, target_var: []const u8) anyerror!void {
    if (!isModifiableLocalVar(self, name) and !self.scoped_aliases.contains(name)) return;
    const nm = if (self.scoped_aliases.get(name)) |alias|
        alias
    else
        try self.escapeKeyword(name);
    const needs_free = !self.scoped_aliases.contains(name);
    defer if (needs_free) self.allocator.free(nm);
    try self.emit("        if (comptime !@typeInfo(@TypeOf(&{s})).pointer.attrs.@\"const\" and @typeInfo(@TypeOf({s})) != .pointer) {s} = {s};\n", .{ nm, nm, nm, target_var });
}

pub fn isModifiableArgIdent(self: *Transpiler, nm: []const u8) bool {
    if (self.is_strict) return false;
    if (!isModifiableLocalVar(self, nm) and !self.scoped_aliases.contains(nm)) return false;
    if (self.classes.contains(nm) or self.fn_local_imports.contains(nm) or self.module_scope_imports.contains(nm) or self.c_imported_modules.contains(nm)) return false;
    if (self.module_aliases.get(nm) != null) return false;
    for (self.imported_modules.items) |m| {
        if (std.mem.eql(u8, nm, m)) return false;
    }
    if (self.strict_funcs) |sf| if (sf.contains(nm)) return false;
    if (self.safe_funcs) |sf| if (sf.contains(nm)) return false;
    return true;
}

pub fn hasModifiableArg(self: *Transpiler, args: []const *ast.Node) bool {
    if (self.is_strict) return false;
    for (args) |arg| {
        if (arg.* == .identifier and isModifiableArgIdent(self, arg.identifier.name)) return true;
    }
    return false;
}

pub fn emitArgPtrTuple(self: *Transpiler, args: []const *ast.Node) anyerror!void {
    if (!hasModifiableArg(self, args)) {
        try self.emit(".{{}}", .{});
        return;
    }
    try self.emit(".{{", .{});
    for (args, 0..) |arg, idx| {
        if (idx > 0) try self.emit(", ", .{});
        if (arg.* == .identifier and isModifiableArgIdent(self, arg.identifier.name)) {
            const name = arg.identifier.name;
            const nm = if (self.scoped_aliases.get(name)) |alias| alias else try self.escapeKeyword(name);
            const needs_free = !self.scoped_aliases.contains(name);
            defer if (needs_free) self.allocator.free(nm);
            try self.emit("&{s}", .{nm});
        } else {
            try self.emit("null", .{});
        }
    }
    try self.emit("}}", .{});
}

pub fn emitSliceArgWritebacks(self: *Transpiler, args: []const *ast.Node, indent: []const u8, slice_expr: []const u8) anyerror!void {
    if (self.is_strict) return;
    for (args, 0..) |arg, idx| {
        if (arg.* != .identifier or !isModifiableArgIdent(self, arg.identifier.name)) continue;
        const name = arg.identifier.name;
        const nm = if (self.scoped_aliases.get(name)) |alias| alias else try self.escapeKeyword(name);
        const needs_free = !self.scoped_aliases.contains(name);
        defer if (needs_free) self.allocator.free(nm);
        try self.emit("{s}if (comptime !@typeInfo(@TypeOf(&{s})).pointer.attrs.@\"const\" and @TypeOf({s}) == Dynamic) {s} = {s}[{d}];\n", .{ indent, nm, nm, nm, slice_expr, idx });
    }
}

const list_methods = [_][]const u8{ "append", "insert", "extend", "copy", "pop", "sort", "remove", "reverse", "count", "index", "clear" };
const str_methods = [_][]const u8{ "split", "replace", "join", "upper", "lower", "startswith", "endswith", "find", "strip", "lstrip", "rstrip" };

fn isIn(comptime set: []const []const u8, name: []const u8) bool {
    for (set) |s| if (std.mem.eql(u8, s, name)) return true;
    return false;
}

/// For `module.attr.method(...)` where `module.attr` turns out (at Zig comptime) to be a
/// `Dynamic` value such as `sys.path`, route list/str methods through the native Dynamic
/// helpers (`list_insert`, `str_split`, ...) operating in place on the module variable.
/// `Dynamic.builtin_getattr("insert")` does not yield a bound method, so the generic
/// struct path would fail at runtime with `TypeErrorNotCallable`.
pub fn isListOrStrAttrName(name: []const u8) bool {
    return isIn(&list_methods, name) or isIn(&str_methods, name);
}

pub fn emitDynamicAttrMethodBranch(self: *Transpiler, m: anytype, lid: usize) anyerror!void {
    if (m.target.* != .getattr) return;
    if (m.kwargs.items.len > 0) return;
    const is_list = isIn(&list_methods, m.method);
    const is_str = !is_list and isIn(&str_methods, m.method);
    if (!is_list and !is_str) return;
    if (@import("expr_splat.zig").hasSplatOrKwSplat(m.args.items)) return;

    if (is_str) {
        // Strings are immutable: operate on a boxed copy. Also covers Zig string constants such
        // as `sys.version` (`pub const version = "..."`).
        try self.emit("    if (comptime @TypeOf(_target_{d}) == Dynamic or (@typeInfo(@TypeOf(_target_{d})) == .pointer and (@typeInfo(@TypeOf(_target_{d})).pointer.child == u8 or (@typeInfo(@typeInfo(@TypeOf(_target_{d})).pointer.child) == .array and @typeInfo(@typeInfo(@TypeOf(_target_{d})).pointer.child).array.child == u8)))) {{\n", .{ lid, lid, lid, lid, lid });
        try self.emit("        var _dcopy_{d} = Dynamic.fromAny(_target_{d}); _ = &_dcopy_{d};\n", .{ lid, lid, lid });
        try self.emit("        const _dp_{d} = &_dcopy_{d};\n", .{ lid, lid });
    } else {
        try self.emit("    if (comptime @TypeOf(_target_{d}) == Dynamic) {{\n", .{lid});
        try self.emit("        var _dcopy_{d} = _target_{d}; _ = &_dcopy_{d};\n", .{ lid, lid, lid });
        try self.emit("        const _dp_{d} = if (comptime !@typeInfo(@TypeOf(&", .{lid});
        try emitDirectTarget(self, m.target);
        try self.emit(")).pointer.attrs.@\"const\") &", .{});
        try emitDirectTarget(self, m.target);
        try self.emit(" else &_dcopy_{d};\n", .{lid});
    }
    try self.emit("        const _dres_{d} = _dp_{d}", .{ lid, lid });
    const n = m.args.items.len;
    var leading_alloc = false;
    if (is_str) {
        if (std.mem.eql(u8, m.method, "split")) {
            if (n == 0) try self.emit(".str_split(_sundapy_arena.alloc, null", .{}) else if (n == 1) try self.emit(".str_split(_sundapy_arena.alloc", .{}) else try self.emit(".str_split_max(_sundapy_arena.alloc", .{});
        } else if ((std.mem.eql(u8, m.method, "strip") or std.mem.eql(u8, m.method, "lstrip") or std.mem.eql(u8, m.method, "rstrip")) and n == 0) {
            try self.emit(".str_{s}(_sundapy_arena.alloc, null", .{m.method});
        } else {
            try self.emit(".str_{s}(_sundapy_arena.alloc", .{m.method});
        }
        leading_alloc = true;
    } else if (std.mem.eql(u8, m.method, "append") or std.mem.eql(u8, m.method, "insert") or std.mem.eql(u8, m.method, "extend") or std.mem.eql(u8, m.method, "copy")) {
        try self.emit(".list_{s}(_sundapy_arena.alloc", .{m.method});
        leading_alloc = true;
    } else if (std.mem.eql(u8, m.method, "pop") and n > 0) {
        try self.emit(".list_pop_at(", .{});
    } else {
        try self.emit(".list_{s}(", .{m.method});
    }
    for (m.args.items, 0..) |arg, idx| {
        if (idx > 0 or leading_alloc) try self.emit(", ", .{});
        if (self.is_strict) {
            try self.emit("Dynamic.fromAny(", .{});
            try self.transpileExprStrict(arg);
            try self.emit(")", .{});
        } else {
            try self.transpileExpr(arg);
        }
    }
    try self.emit(");\n", .{});
    if (self.in_defer) {
        try self.emit("        break :blk_{d} (if (@typeInfo(@TypeOf(_dres_{d})) == .error_union) (_dres_{d} catch Dynamic.initNone()) else _dres_{d});\n", .{ lid, lid, lid, lid });
    } else if (self.try_depth > 0) {
        self.label_counter += 1;
        const eid = self.label_counter;
        try self.emit("        break :blk_{d} (if (@typeInfo(@TypeOf(_dres_{d})) == .error_union) (_dres_{d} catch |err_{d}| break :try_blk_{d} err_{d}) else _dres_{d});\n", .{ lid, lid, lid, eid, self.try_depth, eid, lid });
    } else {
        try self.emit("        break :blk_{d} (if (@typeInfo(@TypeOf(_dres_{d})) == .error_union) try _dres_{d} else _dres_{d});\n", .{ lid, lid, lid, lid });
    }
    try self.emit("    }}\n", .{});
}

pub fn emitUnwrapRaw(self: *Transpiler, indent: []const u8, out_var: []const u8, raw_var: []const u8) anyerror!void {
    if (self.in_defer) {
        try self.emit("{s}const {s} = if (@typeInfo(@TypeOf({s})) == .error_union) ({s} catch if (comptime @typeInfo(@TypeOf({s})).error_union.payload == Dynamic) Dynamic.initNone() else if (comptime @typeInfo(@TypeOf({s})).error_union.payload == void) {{}} else @panic(\"Unhandled exception in finally block\")) else {s};\n", .{ indent, out_var, raw_var, raw_var, raw_var, raw_var, raw_var });
    } else if (self.try_depth > 0) {
        self.label_counter += 1;
        const eid = self.label_counter;
        try self.emit("{s}const {s} = if (@typeInfo(@TypeOf({s})) == .error_union) ({s} catch |err_{d}| break :try_blk_{d} err_{d}) else {s};\n", .{ indent, out_var, raw_var, raw_var, eid, self.try_depth, eid, raw_var });
    } else {
        try self.emit("{s}const {s} = if (@typeInfo(@TypeOf({s})) == .error_union) try {s} else {s};\n", .{ indent, out_var, raw_var, raw_var, raw_var });
    }
}

pub fn emitBuiltinGetattrCall(self: *Transpiler, lid: usize, method_name: []const u8, args_expr: []const u8, kwargs_expr: []const u8) anyerror!void {
    try self.emit("        const _raw_fn_{d} = _target_{d}.builtin_getattr(\"{s}\");\n", .{ lid, lid, method_name });
    const fn_var = try std.fmt.allocPrint(self.allocator, "_fn_{d}", .{lid});
    defer self.allocator.free(fn_var);
    const raw_fn_var = try std.fmt.allocPrint(self.allocator, "_raw_fn_{d}", .{lid});
    defer self.allocator.free(raw_fn_var);
    try emitUnwrapRaw(self, "        ", fn_var, raw_fn_var);
    try self.emit("        const _raw_res_{d} = {s}.builtin_call(_sundapy_arena.alloc, {s}, {s});\n", .{ lid, fn_var, args_expr, kwargs_expr });
    const res_var = try std.fmt.allocPrint(self.allocator, "_call_res_{d}", .{lid});
    defer self.allocator.free(res_var);
    const raw_res_var = try std.fmt.allocPrint(self.allocator, "_raw_res_{d}", .{lid});
    defer self.allocator.free(raw_res_var);
    try emitUnwrapRaw(self, "        ", res_var, raw_res_var);
}
