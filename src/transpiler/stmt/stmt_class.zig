const std = @import("std");
const ast = @import("../../core/ast.zig");
const Transpiler = @import("../transpiler.zig").Transpiler;
const isRecursive = @import("../analysis/analysis.zig").isRecursive;
const mro_mod = @import("stmt_class_mro.zig");
const cls_helper = @import("stmt_class_helper.zig");
const closure = @import("stmt_closure.zig");
const def_strict = @import("stmt_def_strict.zig");

fn isTypedDictClass(c: anytype) bool {
    if (c.base_class) |bc| {
        if (std.mem.eql(u8, bc, "TypedDict") or std.mem.eql(u8, bc, "typing.TypedDict")) return true;
    }
    for (c.base_classes.items) |bc| {
        if (std.mem.eql(u8, bc, "TypedDict") or std.mem.eql(u8, bc, "typing.TypedDict")) return true;
    }
    return false;
}

pub fn transpileClassStmt(self: *Transpiler, c: anytype, global_vars: *std.StringHashMap(bool), strict_funcs: *std.StringHashMap(bool)) !void {
    const esc_class_name = try self.escapeKeyword(c.name);
    defer self.allocator.free(esc_class_name);
    const is_td = isTypedDictClass(c);
    const is_generic_strict = self.is_strict and c.type_params != null and !is_td;

    if (is_generic_strict) {
        const specs = try def_strict.parseStrictTypeParams(self.allocator, c.type_params);
        defer self.allocator.free(specs);
        const vis = if (self.indent_level > 0) "" else "pub ";
        try self.emit("{s}fn {s}(", .{ vis, esc_class_name });
        for (specs, 0..) |sp, idx| {
            if (idx > 0) try self.emit(", ", .{});
            try self.emit("comptime {s}: type", .{sp.name});
        }
        try self.emit(") type {{\n", .{});
        self.indent_level += 1;
        try self.emitIndent();
        try self.emit("return struct {{\n", .{});
    } else if (self.indent_level > 0) {
        try self.emit("const {s} = struct {{\n", .{esc_class_name});
    } else {
        try self.emit("pub const {s} = struct {{\n", .{esc_class_name});
    }
    self.indent_level += 1;

    var mro: std.ArrayList([]const u8) = .empty;
    defer mro.deinit(self.allocator);
    try mro_mod.computeClassMro(self.allocator, &self.class_asts, c, &mro);

    var entries: std.ArrayList(mro_mod.MethodEntry) = .empty;
    defer entries.deinit(self.allocator);
    var fields = std.StringHashMap(bool).init(self.allocator);
    defer fields.deinit();
    var ordered_fields: std.ArrayList([]const u8) = .empty;
    defer ordered_fields.deinit(self.allocator);

    try mro_mod.collectMroMembers(self.allocator, &self.class_asts, c, mro.items, &entries, &fields, &ordered_fields);
    for (entries.items) |entry| try mro_mod.collectOrderedSelfFields(self.allocator, entry.node, &fields, &ordered_fields);
    for (entries.items) |entry| {
        if (entry.node.* == .def_stmt) _ = fields.remove(entry.node.def_stmt.name);
    }

    var field_types = std.StringHashMap([]const u8).init(self.allocator);
    defer field_types.deinit();
    try cls_helper.collectStrictFieldTypes(self.allocator, entries.items, self.is_strict, &field_types);

    var opt_fields = std.StringHashMap(bool).init(self.allocator);
    defer opt_fields.deinit();
    if (is_td) {
        for (entries.items) |e| {
            if (e.node.* == .ann_decl and e.node.ann_decl.type_ann != null) {
                const uw = cls_helper.unwrapTypedDictWrapper(e.node.ann_decl.type_ann.?);
                if (uw.optional) try opt_fields.put(e.node.ann_decl.target, true);
            }
        }
    }

    for (ordered_fields.items) |f_name| {
        if (!fields.contains(f_name)) continue;
        const esc_field = try self.escapeKeyword(f_name);
        defer self.allocator.free(esc_field);
        const ft = field_types.get(f_name) orelse if (self.is_strict) "i64" else "Dynamic";
        try self.emitIndent();
        if (opt_fields.contains(f_name) and !std.mem.eql(u8, ft, "Dynamic")) {
            try self.emit("{s}: ?{s} = null,\n", .{ esc_field, ft });
        } else {
            try self.emit("{s}: {s} = undefined,\n", .{ esc_field, ft });
        }
    }

    const capture_env = self.indent_level > 0 and self.closure_frames.items.len > 0 and !self.is_strict;
    const cap_top_fid: usize = if (capture_env) self.closure_frames.items[self.closure_frames.items.len - 1] else 0;
    const cap_outer_uid: usize = self.current_frame_uid;
    if (capture_env) {
        try self.emitIndent();
        try self.emit("_sp_env: ?*_ClFrame_{d} = null,\n", .{cap_top_fid});
        try self.emitIndent();
        try self.emit("pub threadlocal var _sp_cur_env: ?*_ClFrame_{d} = null;\n", .{cap_top_fid});
    }

    if (is_td) {
        try self.emitIndent();
        try self.emit("pub const __sundapy_typed_dict__: bool = true;\n", .{});
    }
    try cls_helper.emitClassMetadata(self, mro.items, entries.items, ordered_fields.items, &fields);
    try cls_helper.emitClassTypeParams(self, c.type_params);
    if (self.uses_annotations) try @import("stmt_annotations.zig").emitClassAnnotations(self, mro.items);

    var emitted_props = std.StringHashMap(bool).init(self.allocator);
    defer emitted_props.deinit();
    for (entries.items) |entry| {
        if (entry.node.* != .def_stmt) continue;
        const d = entry.node.def_stmt;
        for (d.decorators.items) |dec| {
            if (dec.* == .identifier and std.mem.eql(u8, dec.identifier.name, "property")) {
                if (!emitted_props.contains(d.name)) {
                    try emitted_props.put(d.name, true);
                    self.has_properties = true;
                    try self.emitIndent();
                    try self.emit("pub const __sundapy_prop_{s}: bool = true;\n", .{d.name});
                }
                break;
            }
        }
    }

    const has_super = mro_mod.entriesHaveSuper(entries.items);
    const orig_mro = self.current_class_mro;
    const orig_owner = self.current_method_owner;
    self.current_class_mro = mro.items;
    defer {
        self.current_class_mro = orig_mro;
        self.current_method_owner = orig_owner;
    }

    var has_init = false;
    var emitted_methods = std.StringHashMap(usize).init(self.allocator);
    defer {
        var em_it = emitted_methods.keyIterator();
        while (em_it.next()) |k| self.allocator.free(k.*);
        emitted_methods.deinit();
    }
    var emitted_supers = std.StringHashMap(bool).init(self.allocator);
    defer {
        var es_it = emitted_supers.keyIterator();
        while (es_it.next()) |k| self.allocator.free(k.*);
        emitted_supers.deinit();
    }

    for (entries.items) |entry| {
        if (entry.node.* != .def_stmt) continue;
        const d = entry.node.def_stmt;
        if (@import("../analysis/analysis.zig").hasOverloadDecorator(d.decorators.items)) continue;
        if (std.mem.eql(u8, d.name, "__init__")) has_init = true;

        const orig_strict = self.is_strict;
        if (d.is_strict) self.is_strict = true;
        defer self.is_strict = orig_strict;

        var is_rec = false;
        for (d.body.items) |body_node| if (isRecursive(body_node, d.name)) { is_rec = true; };
        const contains_yield = !d.is_async and @import("stmt_gen.zig").bodyHasYield(d.body.items);
        const can_inline = !is_rec and d.body.items.len <= 2 and self.is_strict and !contains_yield;

        var is_setter = false;
        for (d.decorators.items) |dec| {
            if (dec.* == .getattr and std.mem.eql(u8, dec.getattr.attr, "setter")) { is_setter = true; break; }
        }
        const method_name = if (is_setter)
            try std.fmt.allocPrint(self.allocator, "set_{s}", .{d.name})
        else
            try self.allocator.dupe(u8, d.name);
        defer self.allocator.free(method_name);

        const esc_method_name = try self.escapeKeyword(method_name);
        defer self.allocator.free(esc_method_name);

        var zig_fn_name_owned: ?[]const u8 = null;
        defer if (zig_fn_name_owned) |zn| self.allocator.free(zn);

        if (emitted_methods.contains(method_name)) {
            if (!has_super) continue;
            const super_key = try std.fmt.allocPrint(self.allocator, "__sp_super_{s}_{s}", .{ entry.owner, esc_method_name });
            if (emitted_supers.contains(super_key)) { self.allocator.free(super_key); continue; }
            try emitted_supers.put(super_key, true);
            zig_fn_name_owned = try self.allocator.dupe(u8, super_key);
        } else {
            try emitted_methods.put(try self.allocator.dupe(u8, method_name), 1);
            zig_fn_name_owned = try self.allocator.dupe(u8, esc_method_name);
        }

        self.current_method_owner = entry.owner;
        const has_varargs = !self.is_strict and cls_helper.methodHasVarargs(d);
        try cls_helper.emitMethodHeader(self, d, zig_fn_name_owned.?, true, can_inline, has_varargs, contains_yield, global_vars, entries.items);

        self.indent_level += 1;
        try def_strict.emitSafetyDirective(self);
        const orig_td = self.try_depth;
        self.try_depth = 0;
        defer self.try_depth = orig_td;
        const orig_ee = self.current_except_err;
        self.current_except_err = null;
        defer self.current_except_err = orig_ee;
        const orig_id = self.in_defer;
        self.in_defer = false;
        defer self.in_defer = orig_id;

        if (contains_yield) {
            var p_srcs = std.ArrayList([]const u8).empty;
            defer { for (p_srcs.items) |s| self.allocator.free(s); p_srcs.deinit(self.allocator); }
            try cls_helper.emitMethodGenSources(self, d, has_varargs, global_vars, entries.items, &p_srcs);
            try @import("stmt_gen.zig").transpileGenDefBody(self, d, global_vars, strict_funcs, true, false, 0, p_srcs.items);
            self.indent_level -= 1;
            try self.emitIndent();
            try self.emit("}}\n", .{});
            continue;
        }

        var declared_vars = std.StringHashMap(bool).init(self.allocator);
        defer declared_vars.deinit();
        var saved_aliases: std.ArrayList(closure.SavedAlias) = .empty;
        defer closure.restoreAliases(self, &saved_aliases);
        var prev_cls_uid = self.current_frame_uid;
        if (capture_env) {
            self.label_counter += 1;
            const m_uid = self.label_counter;
            const has_self_p = d.params.items.len > 0 and std.mem.eql(u8, d.params.items[0].name, "self");
            if (has_self_p and std.mem.eql(u8, d.name, "__init__")) {
                try self.emitIndent();
                try self.emit("self._sp_env = @This()._sp_cur_env;\n", .{});
            }
            const env_expr = if (has_self_p) "(self._sp_env orelse @This()._sp_cur_env.?)" else "@This()._sp_cur_env.?";
            try closure.emitFrameUnpack(self, env_expr, m_uid);
            prev_cls_uid = try closure.remapFrameAliases(self, m_uid, &saved_aliases);
        }
        defer self.current_frame_uid = prev_cls_uid;

        var has_nested_def = false;
        for (d.body.items) |stmt| {
            if (@import("stmt_def_vars.zig").hasNestedClosures(stmt)) { has_nested_def = true; break; }
        }

        const opened_frame = try cls_helper.emitMethodParamsAndHoist(self, d, has_varargs, has_nested_def, global_vars, entries.items, &declared_vars, &saved_aliases);
        defer if (opened_frame) { _ = self.closure_frames.pop(); };

        const orig_has_yield = self.current_func_has_yield;
        self.current_func_has_yield = false;
        defer self.current_func_has_yield = orig_has_yield;

        for (d.body.items) |body_stmt| try self.transpileStmt(body_stmt, &declared_vars, strict_funcs);

        const last_is_term = d.body.items.len > 0 and (d.body.items[d.body.items.len - 1].* == .return_stmt or d.body.items[d.body.items.len - 1].* == .raise_stmt);
        if ((!self.is_strict or d.return_type == null) and !last_is_term) {
            try self.emitIndent();
            if (!self.is_strict) try self.emit("return Dynamic{{ .value = .none_type }};\n", .{}) else try self.emit("return;\n", .{});
        }

        self.indent_level -= 1;
        try self.emitIndent();
        try self.emit("}}\n", .{});
    }

    if (!has_init) {
        try self.emitIndent();
        if (self.is_strict) {
            try self.emit("pub inline fn __init__(self: *@This()) anyerror!void {{ _ = self; }}\n", .{});
        } else if (capture_env) {
            try self.emit("pub inline fn __init__(self: *@This()) anyerror!Dynamic {{ self._sp_env = @This()._sp_cur_env; return Dynamic{{ .value = .none_type }}; }}\n", .{});
        } else {
            try self.emit("pub inline fn __init__(self: *@This()) anyerror!Dynamic {{ _ = self; return Dynamic{{ .value = .none_type }}; }}\n", .{});
        }
    }

    self.indent_level -= 1;
    try self.emitIndent();
    try self.emit("}};\n", .{});
    if (is_generic_strict) {
        self.indent_level -= 1;
        try self.emitIndent();
        try self.emit("}}\n", .{});
    }
    if (capture_env) {
        self.label_counter += 1;
        const cl_id = self.label_counter;
        try self.emitIndent();
        try self.emit("const _prev_cenv_{d} = {s}._sp_cur_env; {s}._sp_cur_env = _frame_{d}_{d}; defer {s}._sp_cur_env = _prev_cenv_{d};\n", .{ cl_id, esc_class_name, esc_class_name, cap_outer_uid, cap_top_fid, esc_class_name, cl_id });
    } else if (self.indent_level > 0) {
        try self.emitIndent();
        try self.emit("_ = if (false) {s} else {{}};\n", .{esc_class_name});
    }
    try self.emit("\n", .{});
}
