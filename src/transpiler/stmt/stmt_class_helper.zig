const std = @import("std");
const ast = @import("../../core/ast.zig");
const Transpiler = @import("../transpiler.zig").Transpiler;
const scope = @import("../transpiler_scope.zig");
const mro_mod = @import("stmt_class_mro.zig");
const closure = @import("stmt_closure.zig");

pub const unwrapTypedDictWrapper = @import("stmt_class_fields.zig").unwrapTypedDictWrapper;
pub const collectStrictFieldTypes = @import("stmt_class_fields.zig").collectStrictFieldTypes;

pub fn isShadow(self: *Transpiler, global_vars: *std.StringHashMap(bool), entries: []const mro_mod.MethodEntry, name: []const u8) bool {
    if (global_vars.contains(name)) return true;
    if (@import("../driver_helper.zig").isModuleBuiltinVar(name)) return true;
    if (@import("../driver_helper.zig").isModuleBuiltinConstant(name)) return true;
    if (@import("../driver_helper.zig").isModOrAlias(self, name)) return true;
    for (entries) |e| {
        if (e.node.* == .def_stmt and std.mem.eql(u8, e.node.def_stmt.name, name)) return true;
    }
    return false;
}

pub fn emitClassMetadata(self: *Transpiler, mro: []const []const u8, entries: []const mro_mod.MethodEntry, ordered_fields: []const []const u8, fields: *std.StringHashMap(bool)) !void {
    const tools = @import("../expr/expr_string_tools.zig");
    try self.emitIndent();
    try self.emit("pub const __sundapy_bases__: []const []const u8 = &[_][]const u8{{", .{});
    for (mro, 0..) |b, i| {
        if (i > 0) try self.emit(", ", .{});
        const eb = try tools.escapeForZig(self.allocator, b);
        try self.emit("\"{s}\"", .{eb});
    }
    try self.emit("}};\n", .{});

    if (mro_mod.extractMatchArgs(entries)) |ma_items| {
        try self.emitIndent();
        try self.emit("pub const __sundapy_match_args__: []const []const u8 = &[_][]const u8{{", .{});
        var first = true;
        for (ma_items) |item| {
            if (item.* == .string) {
                if (!first) try self.emit(", ", .{});
                first = false;
                const es = try tools.escapeForZig(self.allocator, item.string);
                try self.emit("\"{s}\"", .{es});
            }
        }
        try self.emit("}};\n", .{});
        if (!fields.contains("__match_args__")) {
            try self.emitIndent();
            try self.emit("pub const __match_args__ = __sundapy_match_args__;\n", .{});
        }
    }

    var any_field = false;
    for (ordered_fields) |fn_name| {
        if (fields.contains(fn_name)) { any_field = true; break; }
    }
    if (any_field) {
        try self.emitIndent();
        try self.emit("pub const __sundapy_field_names__: []const []const u8 = &[_][]const u8{{", .{});
        var first = true;
        for (ordered_fields) |fn_name| {
            if (!fields.contains(fn_name)) continue;
            if (!first) try self.emit(", ", .{});
            first = false;
            const ef = try tools.escapeForZig(self.allocator, fn_name);
            try self.emit("\"{s}\"", .{ef});
        }
        try self.emit("}};\n", .{});
    }
}

pub fn emitClassTypeParams(self: *Transpiler, raw_tp: ?[]const u8) !void {
    if (self.is_strict or raw_tp == null) return;
    const specs = try @import("stmt_def_strict.zig").parseStrictTypeParams(self.allocator, raw_tp);
    defer self.allocator.free(specs);
    if (specs.len == 0) return;
    const tools = @import("../expr/expr_string_tools.zig");
    try self.emitIndent();
    try self.emit("pub fn __sundapy_type_params__() Dynamic {{\n", .{});
    self.indent_level += 1;
    try self.emitIndent();
    try self.emit("const _tp_items = _sundapy_arena.alloc.alloc(Dynamic, {d}) catch return Dynamic.initNone();\n", .{specs.len});
    for (specs, 0..) |sp, idx| {
        const en = try tools.escapeForZig(self.allocator, sp.name);
        try self.emitIndent();
        try self.emit("var _tpd_{d} = Dynamic.initDict(_sundapy_arena.alloc); _tpd_{d}.setDynamicItem(Dynamic.initStr(\"__name__\"), Dynamic.initStr(\"{s}\")) catch {{}};", .{ idx, idx, en });
        if (sp.default_type) |dt| {
            const ed = try tools.escapeForZig(self.allocator, dt);
            try self.emit(" _tpd_{d}.setDynamicItem(Dynamic.initStr(\"__default__\"), Dynamic.initStr(\"{s}\")) catch {{}};", .{ idx, ed });
        }
        if (sp.bound) |bn| {
            const eb = try tools.escapeForZig(self.allocator, bn);
            try self.emit(" _tpd_{d}.setDynamicItem(Dynamic.initStr(\"__bound__\"), Dynamic.initStr(\"{s}\")) catch {{}};", .{ idx, eb });
        }
        try self.emit(" _tp_items[{d}] = _tpd_{d};\n", .{ idx, idx });
    }
    try self.emitIndent();
    try self.emit("return Dynamic{{ .value = .{{ .tuple_type = .{{ .items = _tp_items, .allocator = _sundapy_arena.alloc }} }} }};\n", .{});
    self.indent_level -= 1;
    try self.emitIndent();
    try self.emit("}}\n", .{});
}

pub fn methodHasVarargs(d: anytype) bool {
    for (d.params.items) |p| {
        if (p.is_vararg or p.is_varkw or p.default_value != null) return true;
    }
    return false;
}

pub fn emitMethodHeader(self: *Transpiler, d: anytype, zig_fn_name: []const u8, is_pub: bool, can_inline: bool, has_varargs: bool, contains_yield: bool, global_vars: *std.StringHashMap(bool), entries: []const mro_mod.MethodEntry) !void {
    const vis = if (is_pub) "pub " else "";
    const inl = if (can_inline and !has_varargs) "inline " else "";
    try self.emitIndent();
    try self.emit("{s}{s}fn {s}(", .{ vis, inl, zig_fn_name });
    if (has_varargs) {
        const has_self = d.params.items.len > 0 and std.mem.eql(u8, d.params.items[0].name, "self");
        if (has_self) try self.emit("self: *@This(), ", .{});
        try self.emit("_sp_args: []const Dynamic) anyerror!Dynamic {{\n", .{});
        return;
    }
    for (d.params.items, 0..) |p, idx| {
        const p_type = if (std.mem.eql(u8, p.name, "self"))
            "*@This()"
        else if (!self.is_strict)
            "Dynamic"
        else if (p.type_ann) |t|
            scope.mapStrictType(t)
        else {
            std.debug.print("Strict Mode Error: Parameter '{s}' requires explicit static type annotation.\n", .{p.name});
            return error.MissingTypeAnnotation;
        };
        const esc_p = try self.escapeKeyword(p.name);
        defer self.allocator.free(esc_p);
        const p_name = if (!std.mem.eql(u8, p.name, "self") and isShadow(self, global_vars, entries, p.name))
            try std.fmt.allocPrint(self.allocator, "__sundapy_p_{s}", .{p.name})
        else
            try self.allocator.dupe(u8, esc_p);
        defer self.allocator.free(p_name);
        try self.emit("{s}: {s}", .{ p_name, p_type });
        if (idx < d.params.items.len - 1) try self.emit(", ", .{});
    }
    try self.emit(") anyerror!", .{});
    if (!self.is_strict or contains_yield) {
        try self.emit("Dynamic {{\n", .{});
    } else if (d.return_type) |rt| {
        try self.emit("{s} {{\n", .{scope.mapStrictType(rt)});
    } else {
        std.debug.print("Strict Mode Error: Method '{s}' requires explicit return type annotation (use -> void if none).\n", .{d.name});
        return error.MissingTypeAnnotation;
    }
}

fn emitOneVarargParam(self: *Transpiler, p: ast.Param, idx: usize, pos_idx: usize, tmp: []const u8) !void {
    if (p.is_vararg) {
        try self.emit("const {s} = Dynamic.initTuple(_sundapy_arena.alloc, if (_sp_args.len > {d}) _sp_args[{d}..] else &[_]Dynamic{{}});\n", .{ tmp, pos_idx, pos_idx });
    } else if (p.is_varkw) {
        try self.emit("const {s} = if (_sp_kwargs) |__sp_kw| __sp_kw else Dynamic.initDict(_sundapy_arena.alloc);\n", .{tmp});
    } else {
        try self.emit("const {s} = blk_pa_{d}: {{\n", .{ tmp, idx });
        try self.emitIndent();
        try self.emit("    if (_sp_args.len > {d}) break :blk_pa_{d} _sp_args[{d}];\n", .{ pos_idx, idx, pos_idx });
        try self.emitIndent();
        try self.emit("    if (_sp_kwargs) |__sp_kw| {{ if (__sp_kw.getDynamicItem(Dynamic.initStr(\"{s}\"))) |kv| break :blk_pa_{d} kv else |_| {{}} }}\n", .{ p.name, idx });
        try self.emitIndent();
        if (p.default_value) |dv| {
            try self.emit("    break :blk_pa_{d} ", .{idx});
            try self.transpileExpr(dv);
            try self.emit(";\n", .{});
        } else {
            try self.emit("    break :blk_pa_{d} Dynamic.initNone();\n", .{idx});
        }
        try self.emitIndent();
        try self.emit("}};\n", .{});
    }
}

pub fn emitMethodGenSources(self: *Transpiler, d: anytype, has_varargs: bool, global_vars: *std.StringHashMap(bool), entries: []const mro_mod.MethodEntry, out_srcs: *std.ArrayList([]const u8)) !void {
    const has_self = d.params.items.len > 0 and std.mem.eql(u8, d.params.items[0].name, "self");
    if (has_varargs) {
        try self.emitIndent();
        try self.emit("const _sp_kwargs = _rt._sundapy_kw_arg; _rt._sundapy_kw_arg = null; _ = &_sp_args; _ = &_sp_kwargs;\n", .{});
    }
    for (d.params.items, 0..) |p, idx| {
        if (std.mem.eql(u8, p.name, "self")) continue;
        if (has_varargs) {
            const tmp = try std.fmt.allocPrint(self.allocator, "_sp_arg_{d}", .{idx});
            try self.emitIndent();
            try emitOneVarargParam(self, p, idx, if (has_self) idx - 1 else idx, tmp);
            try out_srcs.append(self.allocator, tmp);
        } else {
            const esc_p = try self.escapeKeyword(p.name);
            defer self.allocator.free(esc_p);
            const p_ident = if (isShadow(self, global_vars, entries, p.name))
                try std.fmt.allocPrint(self.allocator, "__sundapy_p_{s}", .{p.name})
            else
                try self.allocator.dupe(u8, esc_p);
            try out_srcs.append(self.allocator, p_ident);
        }
    }
}

fn extractMethodParamSrc(
    self: *Transpiler,
    p: ast.Param,
    idx: usize,
    has_self: bool,
    has_varargs: bool,
    is_sh: bool,
) ![]const u8 {
    if (has_varargs) {
        const tmp = try std.fmt.allocPrint(self.allocator, "_sp_arg_{d}", .{idx});
        try emitOneVarargParam(self, p, idx, if (has_self) idx - 1 else idx, tmp);
        return tmp;
    }
    const esc_p = try self.escapeKeyword(p.name);
    defer self.allocator.free(esc_p);
    const p_ident = if (is_sh) try std.fmt.allocPrint(self.allocator, "__sundapy_p_{s}", .{p.name}) else try self.allocator.dupe(u8, esc_p);
    try self.emit("_ = if (true) {s} else {{}};\n", .{p_ident});
    return p_ident;
}

pub fn emitMethodParamsAndHoist(
    self: *Transpiler,
    d: anytype,
    has_varargs: bool,
    has_nested_def: bool,
    global_vars: *std.StringHashMap(bool),
    entries: []const mro_mod.MethodEntry,
    declared_vars: *std.StringHashMap(bool),
    saved_aliases: *std.ArrayList(closure.SavedAlias),
) !bool {
    const has_self = d.params.items.len > 0 and std.mem.eql(u8, d.params.items[0].name, "self");
    if (has_varargs) {
        try self.emitIndent();
        try self.emit("const _sp_kwargs = _rt._sundapy_kw_arg; _rt._sundapy_kw_arg = null; _ = &_sp_args; _ = &_sp_kwargs;\n", .{});
    }

    var method_all_vars = std.StringHashMap(bool).init(self.allocator);
    defer method_all_vars.deinit();
    for (d.body.items) |stmt| try @import("stmt_def_vars.zig").collectVars(stmt, &method_all_vars);

    var opened_frame = false;
    if (has_nested_def and !self.is_strict) {
        var frame_fields: std.ArrayList(closure.FrameField) = .empty;
        defer frame_fields.deinit(self.allocator);
        var p_inits: std.ArrayList([]const u8) = .empty;
        defer { for (p_inits.items) |pi| self.allocator.free(pi); p_inits.deinit(self.allocator); }
        var seen_f = std.StringHashMap(bool).init(self.allocator);
        defer seen_f.deinit();

        for (d.params.items, 0..) |p, idx| {
            try declared_vars.put(p.name, true);
            try self.emitIndent();
            if (std.mem.eql(u8, p.name, "self")) {
                try self.emit("_ = if (true) self else {{}};\n", .{});
                continue;
            }
            const p_src = try extractMethodParamSrc(self, p, idx, has_self, has_varargs, isShadow(self, global_vars, entries, p.name));
            try p_inits.append(self.allocator, p_src);
            try frame_fields.append(self.allocator, .{ .name = p.name, .init_expr = p_src });
            try seen_f.put(p.name, true);
        }
        for (d.body.items) |stmt| {
            if (stmt.* == .def_stmt and !seen_f.contains(stmt.def_stmt.name)) {
                try frame_fields.append(self.allocator, .{ .name = stmt.def_stmt.name });
                try seen_f.put(stmt.def_stmt.name, true);
            }
        }
        var all_it = method_all_vars.keyIterator();
        while (all_it.next()) |k| {
            if (seen_f.contains(k.*) or self.scoped_aliases.contains(k.*) or global_vars.contains(k.*) or std.mem.eql(u8, k.*, "self")) continue;
            try frame_fields.append(self.allocator, .{ .name = k.* });
            try seen_f.put(k.*, true);
        }
        _ = try closure.openClosureFrame(self, frame_fields.items, saved_aliases);
        opened_frame = true;
    } else {
        for (d.params.items, 0..) |p, idx| {
            try declared_vars.put(p.name, true);
            try self.emitIndent();
            if (std.mem.eql(u8, p.name, "self")) {
                try self.emit("_ = if (true) self else {{}};\n", .{});
                continue;
            }
            const is_sh = isShadow(self, global_vars, entries, p.name);
            const p_src = try extractMethodParamSrc(self, p, idx, has_self, has_varargs, is_sh);
            defer self.allocator.free(p_src);
            if (is_sh or has_varargs) {
                const esc_p = try self.escapeKeyword(p.name);
                defer self.allocator.free(esc_p);
                const v_ident = if (is_sh) try std.fmt.allocPrint(self.allocator, "__sundapy_v_{s}", .{p.name}) else try self.allocator.dupe(u8, esc_p);
                try self.emitIndent();
                if (self.is_strict) try self.emit("var {s} = {s}; _ = &{s};\n", .{ v_ident, p_src, v_ident }) else try self.emit("var {s}: Dynamic = {s}; _ = &{s};\n", .{ v_ident, p_src, v_ident });
                if (is_sh) {
                    try saved_aliases.append(self.allocator, .{ .name = p.name, .old = self.scoped_aliases.get(p.name), .owned = v_ident });
                    try self.scoped_aliases.put(p.name, v_ident);
                } else self.allocator.free(v_ident);
            }
        }
    }

    var top_level_assigned = std.StringHashMap(bool).init(self.allocator);
    defer top_level_assigned.deinit();
    var inner_assigned = std.StringHashMap(bool).init(self.allocator);
    defer inner_assigned.deinit();
    for (d.body.items) |stmt| {
        if (stmt.* == .assign) {
            try top_level_assigned.put(stmt.assign.target, true);
        } else if (stmt.* == .tuple_assign or stmt.* == .chained_assign) {
            const targets = if (stmt.* == .tuple_assign) stmt.tuple_assign.targets.items else stmt.chained_assign.targets.items;
            for (targets) |tgt| try @import("stmt_def.zig").collectTargetVars(tgt, &top_level_assigned);
        } else switch (stmt.*) {
            .if_stmt, .while_stmt, .for_stmt, .try_stmt, .with_stmt, .match_stmt => try @import("stmt_def.zig").collectVars(stmt, &inner_assigned),
            else => {},
        }
    }

    var m_it = method_all_vars.keyIterator();
    while (m_it.next()) |v_ptr| {
        const v = v_ptr.*;
        if (self.scoped_aliases.contains(v)) continue;
        const is_sh = !self.is_strict and (global_vars.contains(v) or std.mem.eql(u8, v, d.name) or isShadow(self, global_vars, entries, v) or @import("../driver_helper.zig").isModuleBuiltinVar(v) or @import("../driver_helper.zig").isModuleBuiltinConstant(v));
        if (is_sh) {
            try declared_vars.put(v, true);
            const v_ident = try std.fmt.allocPrint(self.allocator, "__sundapy_v_{s}", .{v});
            try saved_aliases.append(self.allocator, .{ .name = v, .old = self.scoped_aliases.get(v), .owned = v_ident });
            try self.scoped_aliases.put(v, v_ident);
            try self.emitIndent();
            try self.emit("var {s}: Dynamic = undefined; _ = &{s};\n", .{ v_ident, v_ident });
            continue;
        }
        if (self.is_strict) continue;
        if (!declared_vars.contains(v) and (!top_level_assigned.contains(v) or inner_assigned.contains(v)) and !global_vars.contains(v)) {
            if (self.escape_analyzer.variables.getPtr(v)) |v_info| v_info.is_primitive = false;
            try declared_vars.put(v, true);
            const esc_v = try self.escapeKeyword(v);
            defer self.allocator.free(esc_v);
            try self.emitIndent();
            try self.emit("var {s}: Dynamic = undefined; _ = &{s};\n", .{ esc_v, esc_v });
        }
    }
    return opened_frame;
}
