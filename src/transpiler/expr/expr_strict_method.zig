const std = @import("std");
const ast = @import("../../core/ast.zig");
const Transpiler = @import("../transpiler.zig").Transpiler;
const helper = @import("expr_method_helper.zig");
const dyn_helper = @import("../driver_helper.zig");
const splat = @import("expr_splat.zig");
const getRootId = helper.getRootId;
const emitDirectTarget = helper.emitDirectTarget;
const isModifiableLocalVar = helper.isModifiableLocalVar;

fn emitArgsTuple(self: *Transpiler, args: []const *ast.Node) anyerror!void {
    try self.emit(".{{", .{});
    for (args, 0..) |arg, idx| {
        if (idx > 0) try self.emit(", ", .{});
        if (self.is_strict) try self.transpileExprStrict(arg) else try self.transpileExpr(arg);
    }
    try self.emit("}}", .{});
}

fn emitDeferOrPropagateClose(self: *Transpiler, fallback_dyn: bool) anyerror!void {
    if (self.in_defer) {
        if (fallback_dyn) try self.emit(" catch Dynamic.initNone())", .{}) else try self.emit(" catch undefined)", .{});
    } else {
        try dyn_helper.emitPropagateClose(self);
    }
}

fn tryEmitSuperMethodCall(self: *Transpiler, m: anytype) anyerror!bool {
    if (!(m.target.* == .call and m.target.call.callee.* == .identifier and std.mem.eql(u8, m.target.call.callee.identifier.name, "super") and !self.isBuiltinShadowed("super"))) return false;
    const next_owner = self.findNextSuperOwner(m.method) orelse return false;
    self.label_counter += 1;
    const lid = self.label_counter;
    const meth_fn = if (self.is_strict) "_sundapy_strict_method_call" else "_sundapy_method_call";
    const esc_m = try self.escapeKeyword(m.method);
    defer self.allocator.free(esc_m);
    const super_method = try std.fmt.allocPrint(self.allocator, "__sp_super_{s}_{s}", .{ next_owner, esc_m });
    defer self.allocator.free(super_method);
    try self.emit("((blk_{d}: {{\n    const _ca_{d} = ", .{ lid, lid });
    try emitArgsTuple(self, m.args.items);
    try self.emit(";\n    break :blk_{d} ", .{lid});
    try dyn_helper.emitPropagateOpen(self);
    try self.emit("{s}(self, \"{s}\", _ca_{d}", .{ meth_fn, super_method, lid });
    if (!self.is_strict) {
        try self.emit(", ", .{});
        try helper.emitArgPtrTuple(self, m.args.items);
    }
    try self.emit(")", .{});
    try emitDeferOrPropagateClose(self, !self.is_strict);
    try self.emit(";\n}}))", .{});
    return true;
}

fn emitModOrMethodDirect(self: *Transpiler, m: anytype) anyerror!void {
    const mod_fn = if (self.is_strict) "_sundapy_strict_mod_call" else "_sundapy_mod_call";
    if (m.target.* == .identifier) {
        const nm = m.target.identifier.name;
        const shadowed = self.scoped_aliases.contains(nm) or self.classes.contains(nm) or self.fn_local_imports.contains(nm) or
            (self.module_globals != null and self.module_globals.?.contains(nm)) or
            (self.current_declared_vars != null and self.current_declared_vars.?.contains(nm));
        if (!shadowed and self.direct_import_modules.contains(nm) and !self.lazy_imports.contains(nm)) {
            const need_paren = self.try_depth == 0 and !self.in_defer;
            if (need_paren) try self.emit("(", .{});
            try dyn_helper.emitPropagateOpen(self);
            try self.emit("{s}(", .{mod_fn});
            try emitDirectTarget(self, m.target);
            try self.emit(", \"{s}\", ", .{m.method});
            try emitArgsTuple(self, m.args.items);
            if (!self.is_strict) {
                try self.emit(", ", .{});
                try helper.emitArgPtrTuple(self, m.args.items);
            }
            try self.emit(")", .{});
            try emitDeferOrPropagateClose(self, !self.is_strict);
            if (need_paren) try self.emit(")", .{});
            return;
        }
    }
    self.label_counter += 1;
    const lid = self.label_counter;
    const meth_fn = if (self.is_strict) "_sundapy_strict_method_call" else "_sundapy_method_call";
    const needs_attr_branch = m.target.* == .getattr and helper.isListOrStrAttrName(m.method);
    try self.emit("((blk_{d}: {{\n    const _ca_{d} = ", .{ lid, lid });
    try emitArgsTuple(self, m.args.items);
    try self.emit(";\n", .{});
    if (needs_attr_branch) {
        try self.emit("    const _target_{d} = ", .{lid});
        try emitDirectTarget(self, m.target);
        try self.emit(";\n", .{});
        try helper.emitDynamicAttrMethodBranch(self, m, lid);
    }
    if (m.target.* == .identifier or m.target.* == .getattr) {
        if (getRootId(m.target)) |rn| {
            if (self.lazy_imports.contains(rn)) {
                const esc_r = try self.escapeKeyword(rn);
                defer self.allocator.free(esc_r);
                try self.emit("    if (comptime @hasDecl(_sundapy_mod.{s}, \"__sundapy_module_init\")) ", .{esc_r});
                try dyn_helper.emitPropagateOpen(self);
                try self.emit("_sundapy_mod.{s}.__sundapy_module_init()", .{esc_r});
                try dyn_helper.emitPropagateCloseOr(self, "{}");
                try self.emit(";\n", .{});
            }
        }
        try self.emit("    if (comptime @TypeOf(", .{});
        try emitDirectTarget(self, m.target);
        try self.emit(") == type) break :blk_{d} ", .{lid});
        try dyn_helper.emitPropagateOpen(self);
        try self.emit("{s}(", .{mod_fn});
        try emitDirectTarget(self, m.target);
        try self.emit(", \"{s}\", _ca_{d}", .{ m.method, lid });
        if (!self.is_strict) {
            try self.emit(", ", .{});
            try helper.emitArgPtrTuple(self, m.args.items);
        }
        try self.emit(")", .{});
        try emitDeferOrPropagateClose(self, !self.is_strict);
        try self.emit(" else {{\n        var _mt_{d} = ", .{lid});
        try emitDirectTarget(self, m.target);
        try self.emit("; _ = &_mt_{d}; break :blk_{d} ", .{ lid, lid });
        try dyn_helper.emitPropagateOpen(self);
        try self.emit("{s}(&_mt_{d}, \"{s}\", _ca_{d}", .{ meth_fn, lid, m.method, lid });
        if (!self.is_strict) {
            try self.emit(", ", .{});
            try helper.emitArgPtrTuple(self, m.args.items);
        }
        try self.emit(")", .{});
        try emitDeferOrPropagateClose(self, !self.is_strict);
        try self.emit(";\n    }}\n}}))", .{});
    } else {
        try self.emit("    var _mt_{d} = ", .{lid});
        if (self.is_strict) try self.transpileExprStrict(m.target) else try self.transpileExpr(m.target);
        try self.emit("; _ = &_mt_{d}; break :blk_{d} ", .{ lid, lid });
        try dyn_helper.emitPropagateOpen(self);
        try self.emit("{s}(&_mt_{d}, \"{s}\", _ca_{d}", .{ meth_fn, lid, m.method, lid });
        if (!self.is_strict) {
            try self.emit(", ", .{});
            try helper.emitArgPtrTuple(self, m.args.items);
        }
        try self.emit(")", .{});
        try emitDeferOrPropagateClose(self, !self.is_strict);
        try self.emit(";\n}}))", .{});
    }
}

fn emitDynGetattrBuiltinCall(
    self: *Transpiler,
    indent: []const u8,
    target_var: []const u8,
    method_name: []const u8,
    args: []const *ast.Node,
    has_splat: bool,
    lid: usize,
) anyerror!void {
    const need_wb = !has_splat and helper.hasModifiableArg(self, args);
    if (need_wb) {
        try self.emit("{s}const _kwres_{d} = ", .{ indent, lid });
    } else {
        try self.emit("{s}break :blk_{d} ", .{ indent, lid });
    }
    try dyn_helper.emitPropagateOpen(self);
    try self.emit("{s}_{d}.builtin_getattr(\"{s}\").builtin_call(_sundapy_arena.alloc, _args_list_{d}.items, _kwargs_dict_{d})", .{ target_var, lid, method_name, lid, lid });
    try emitDeferOrPropagateClose(self, true);
    try self.emit(";\n", .{});
    if (need_wb) {
        const sl = try std.fmt.allocPrint(self.allocator, "_args_list_{d}.items", .{lid});
        defer self.allocator.free(sl);
        try helper.emitSliceArgWritebacks(self, args, indent, sl);
        try self.emit("{s}break :blk_{d} _kwres_{d};\n", .{ indent, lid, lid });
    }
}

pub fn transpileStrictMethodCall(self: *Transpiler, m: anytype) anyerror!void {
    if (try @import("../stmt/stmt_annotations.zig").emitAnnotationlibGetCall(self, m)) return;
    if (try @import("expr_idiom_bit.zig").tryLowerBitMethodCall(self, m)) return;
    if (try @import("expr_math_intrinsics.zig").tryLowerMathIntrinsic(self, m)) return;
    const has_splat = splat.hasSplatOrKwSplat(m.args.items);
    if (!has_splat and m.kwargs.items.len == 0 and try tryEmitSuperMethodCall(self, m)) return;
    if (m.method.len > 0 and m.method[0] >= 'A' and m.method[0] <= 'Z') {
        return @import("expr_strict_method_class.zig").transpileClassMethodCall(self, m);
    }

    var target_is_module = false;
    if (m.target.* == .identifier) {
        const root_id = m.target.identifier.name;
        for (self.imported_modules.items) |mod| {
            if (std.mem.eql(u8, root_id, mod)) { target_is_module = true; break; }
        }
        if (!target_is_module and (self.module_aliases.get(root_id) != null or self.classes.contains(root_id) or (root_id.len > 0 and root_id[0] >= 'A' and root_id[0] <= 'Z'))) {
            target_is_module = true;
        }
    } else if (m.target.* == .getattr) {
        if (getRootId(m.target)) |root_name| {
            for (self.imported_modules.items) |mod| {
                if (std.mem.eql(u8, root_name, mod)) { target_is_module = true; break; }
            }
            if (!target_is_module and (self.c_imported_modules.contains(root_name) or self.module_aliases.get(root_name) != null)) {
                target_is_module = true;
            }
        }
        if (!target_is_module and m.target.getattr.attr.len > 0 and m.target.getattr.attr[0] >= 'A' and m.target.getattr.attr[0] <= 'Z') target_is_module = true;
    }

    const is_string_method = !target_is_module and (std.mem.eql(u8, m.method, "split") or std.mem.eql(u8, m.method, "replace") or (std.mem.eql(u8, m.method, "join") and m.args.items.len == 1) or std.mem.eql(u8, m.method, "upper") or std.mem.eql(u8, m.method, "lower") or std.mem.eql(u8, m.method, "startswith") or std.mem.eql(u8, m.method, "endswith") or std.mem.eql(u8, m.method, "find") or std.mem.eql(u8, m.method, "strip") or std.mem.eql(u8, m.method, "lstrip") or std.mem.eql(u8, m.method, "rstrip"));
    const is_list_method = !target_is_module and (std.mem.eql(u8, m.method, "append") or std.mem.eql(u8, m.method, "pop") or std.mem.eql(u8, m.method, "sort") or std.mem.eql(u8, m.method, "insert") or std.mem.eql(u8, m.method, "remove") or std.mem.eql(u8, m.method, "reverse") or std.mem.eql(u8, m.method, "count") or std.mem.eql(u8, m.method, "index") or std.mem.eql(u8, m.method, "clear") or std.mem.eql(u8, m.method, "copy") or std.mem.eql(u8, m.method, "extend"));
    const is_general_method = !target_is_module and !(is_string_method or is_list_method);

    if (target_is_module) {
        var is_c_import = false;
        if (getRootId(m.target)) |root_name| {
            if (self.c_imported_modules.contains(root_name)) {
                is_c_import = true;
            } else if (self.module_aliases.get(root_name)) |orig| {
                if (std.mem.endsWith(u8, orig, ".h") or std.mem.endsWith(u8, orig, ".c")) is_c_import = true;
            }
        }
        if (is_c_import) {
            self.label_counter += 1;
            const lid = self.label_counter;
            try self.emit("((blk_{d}: {{\n    const _c_fn = ", .{lid});
            try emitDirectTarget(self, m.target);
            try self.emit(".{s};\n", .{m.method});
            if (m.args.items.len > 0) try self.emit("    const _c_fn_info = @typeInfo(@TypeOf(_c_fn)).@\"fn\";\n", .{});
            try self.emit("    const _c_ret = _c_fn(", .{});
            for (m.args.items, 0..) |arg, idx| {
                if (idx > 0) try self.emit(", ", .{});
                try self.emit("_sundapy_cast_param(_sundapy_param_type(_c_fn_info, {d}), ", .{idx});
                if (self.is_strict) try self.transpileExprStrict(arg) else try self.transpileExpr(arg);
                try self.emit(")", .{});
            }
            if (self.is_strict) try self.emit(");\n    break :blk_{d} _c_ret;\n}}))", .{lid}) else try self.emit(");\n    break :blk_{d} Dynamic.fromAny(_c_ret);\n}}))", .{lid});
            return;
        }

        if (!has_splat and m.kwargs.items.len == 0) {
            try emitModOrMethodDirect(self, m);
            return;
        }

        self.label_counter += 1;
        const lid = self.label_counter;
        try self.emit("((blk_{d}: {{\n", .{lid});
        if (getRootId(m.target)) |rn| {
            if (self.lazy_imports.contains(rn)) {
                const esc_r = try self.escapeKeyword(rn);
                defer self.allocator.free(esc_r);
                try self.emit("    if (comptime @hasDecl(_sundapy_mod.{s}, \"__sundapy_module_init\")) ", .{esc_r});
                try dyn_helper.emitPropagateOpen(self);
                try self.emit("_sundapy_mod.{s}.__sundapy_module_init()", .{esc_r});
                try dyn_helper.emitPropagateCloseOr(self, "{}");
                try self.emit(";\n", .{});
            }
        }
        try self.emit("    const _target_{d} = ", .{lid});
        try emitDirectTarget(self, m.target);
        try self.emit(";\n    const _T_target_{d} = if (comptime @TypeOf(_target_{d}) == type) _target_{d} else @TypeOf(_target_{d});\n", .{ lid, lid, lid, lid });
        try self.emit("    const _T_info_{d} = @typeInfo(_T_target_{d});\n", .{ lid, lid });
        try splat.emitSplatUnpack(self, lid, m.args.items, m.kwargs.items);
        try self.emit("    if (comptime (_T_info_{d} == .@\"struct\" or _T_info_{d} == .@\"union\" or _T_info_{d} == .@\"enum\" or _T_info_{d} == .@\"opaque\") and @hasDecl(_T_target_{d}, \"builtin_getattr\")) {{\n", .{ lid, lid, lid, lid, lid });
        const args_s = try std.fmt.allocPrint(self.allocator, "_args_list_{d}.items", .{lid});
        defer self.allocator.free(args_s);
        const kw_s = try std.fmt.allocPrint(self.allocator, "_kwargs_dict_{d}", .{lid});
        defer self.allocator.free(kw_s);
        try helper.emitBuiltinGetattrCall(self, lid, m.method, args_s, kw_s);
        if (!has_splat) try helper.emitSliceArgWritebacks(self, m.args.items, "        ", args_s);
        try self.emit("        break :blk_{d} _call_res_{d};\n", .{ lid, lid });
        try self.emit("    }} else if (comptime @TypeOf(_target_{d}) == Dynamic) {{\n", .{lid});
        try emitDynGetattrBuiltinCall(self, "        ", "_target", m.method, m.args.items, has_splat, lid);
        try self.emit("    }} else {{\n        break :blk_{d} Dynamic{{ .value = .none_type }};\n    }}\n}}))", .{lid});
        return;
    }

    if (is_general_method) {
        if (!has_splat and m.kwargs.items.len == 0) {
            self.label_counter += 1;
            const lid = self.label_counter;
            const meth_fn = if (self.is_strict) "_sundapy_strict_method_call" else "_sundapy_method_call";
            const is_ident_lval = m.target.* == .identifier and isModifiableLocalVar(self, m.target.identifier.name);
            const is_direct_lval = is_ident_lval or (self.is_strict and (m.target.* == .identifier or m.target.* == .getattr));
            if (is_direct_lval) {
                try self.emit("(", .{});
                try dyn_helper.emitPropagateOpen(self);
                try self.emit("{s}(&", .{meth_fn});
                if (self.is_strict) {
                    try self.transpileExprStrict(m.target);
                } else if (self.scoped_aliases.get(m.target.identifier.name)) |alias| {
                    try self.emit("{s}", .{alias});
                } else {
                    const esc_id = try self.escapeKeyword(m.target.identifier.name);
                    defer self.allocator.free(esc_id);
                    try self.emit("{s}", .{esc_id});
                }
                try self.emit(", \"{s}\", ", .{m.method});
                try emitArgsTuple(self, m.args.items);
                if (!self.is_strict) {
                    try self.emit(", ", .{});
                    try helper.emitArgPtrTuple(self, m.args.items);
                }
                try self.emit(")", .{});
                try emitDeferOrPropagateClose(self, !self.is_strict);
                try self.emit(")", .{});
            } else {
                try self.emit("((blk_{d}: {{ var _mt_{d} = ", .{ lid, lid });
                if (self.is_strict) try self.transpileExprStrict(m.target) else try self.transpileExpr(m.target);
                try self.emit("; _ = &_mt_{d}; break :blk_{d} ", .{ lid, lid });
                try dyn_helper.emitPropagateOpen(self);
                try self.emit("{s}(&_mt_{d}, \"{s}\", ", .{ meth_fn, lid, m.method });
                try emitArgsTuple(self, m.args.items);
                if (!self.is_strict) {
                    try self.emit(", ", .{});
                    try helper.emitArgPtrTuple(self, m.args.items);
                }
                try self.emit(")", .{});
                try emitDeferOrPropagateClose(self, !self.is_strict);
                try self.emit("; }}))", .{});
            }
            return;
        }
        self.label_counter += 1;
        const lid = self.label_counter;
        try self.emit("((blk_{d}: {{\n    var _target_{d} = ", .{ lid, lid });
        try self.transpileExpr(m.target);
        try self.emit(";\n    _ = &_target_{d};\n    const T_target_{d} = @TypeOf(_target_{d});\n", .{ lid, lid, lid });
        try splat.emitSplatUnpack(self, lid, m.args.items, m.kwargs.items);
        try self.emit("    const _dyn_t_{d} = if (T_target_{d} == dynamic.Dynamic) _target_{d} else dynamic.Dynamic.fromAny(_target_{d});\n", .{ lid, lid, lid, lid });
        try emitDynGetattrBuiltinCall(self, "    ", "_dyn_t", m.method, m.args.items, has_splat, lid);
        try self.emit("}}))", .{});
        return;
    }

    self.label_counter += 1;
    const lid = self.label_counter;
    try self.emit("((blk_{d}: {{\n", .{lid});
    if (is_list_method) {
        try self.emit("    var _target_{d} = ", .{lid});
        try self.transpileExpr(m.target);
        try self.emit(";\n    _ = &_target_{d};\n", .{lid});
    } else {
        try self.emit("    const _target_{d} = ", .{lid});
        try self.transpileExpr(m.target);
        try self.emit(";\n", .{});
    }
    if (self.try_depth > 0 or self.in_defer) try self.emit("    const _res_{d} = _target_{d}", .{ lid, lid }) else try self.emit("    const _res_{d} = try _target_{d}", .{ lid, lid });
    if (is_string_method) {
        if (std.mem.eql(u8, m.method, "split")) {
            if (m.args.items.len == 0) try self.emit(".str_split(_sundapy_arena.alloc, null", .{}) else if (m.args.items.len == 1) try self.emit(".str_split(_sundapy_arena.alloc", .{}) else try self.emit(".str_split_max(_sundapy_arena.alloc", .{});
        } else if ((std.mem.eql(u8, m.method, "strip") or std.mem.eql(u8, m.method, "lstrip") or std.mem.eql(u8, m.method, "rstrip")) and m.args.items.len == 0) {
            try self.emit(".str_{s}(_sundapy_arena.alloc, null", .{m.method});
        } else {
            try self.emit(".str_{s}(_sundapy_arena.alloc", .{m.method});
        }
    } else if (is_list_method) {
        if (std.mem.eql(u8, m.method, "append") or std.mem.eql(u8, m.method, "insert") or std.mem.eql(u8, m.method, "extend") or std.mem.eql(u8, m.method, "copy")) {
            try self.emit(".list_{s}(_sundapy_arena.alloc", .{m.method});
        } else if (std.mem.eql(u8, m.method, "pop") and m.args.items.len > 0) {
            try self.emit(".list_pop_at(", .{});
        } else {
            try self.emit(".list_{s}(", .{m.method});
        }
    }
    if (m.args.items.len > 0) {
        if (is_string_method or (is_list_method and (std.mem.eql(u8, m.method, "append") or std.mem.eql(u8, m.method, "insert") or std.mem.eql(u8, m.method, "extend") or std.mem.eql(u8, m.method, "copy")))) {
            try self.emit(", ", .{});
        }
        for (m.args.items, 0..) |arg, idx| {
            if (self.is_strict) try self.transpileExprStrict(arg) else try self.transpileExpr(arg);
            if (idx < m.args.items.len - 1) try self.emit(", ", .{});
        }
    }
    if (self.in_defer) try self.emit(") catch Dynamic.initNone();\n", .{}) else if (self.try_depth > 0) try self.emit(") catch |err_{d}| break :try_blk_{d} err_{d};\n", .{ lid, self.try_depth, lid }) else try self.emit(");\n", .{});
    if (m.target.* == .identifier and !is_string_method) {
        const tvar = try std.fmt.allocPrint(self.allocator, "_target_{d}", .{lid});
        defer self.allocator.free(tvar);
        try helper.emitTargetWriteback(self, m.target.identifier.name, tvar);
    }
    try self.emit("    break :blk_{d} _res_{d};\n}}))", .{ lid, lid });
}
