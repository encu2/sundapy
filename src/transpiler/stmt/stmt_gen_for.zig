const std = @import("std");
const ast = @import("../../core/ast.zig");
const Transpiler = @import("../transpiler.zig").Transpiler;
const scope = @import("../transpiler_scope.zig");
const strict_types = @import("../expr/expr_strict_types.zig");
const local_analysis = @import("stmt_local_analysis.zig");

pub fn emitIterWhileHead(self: *Transpiler, lid: usize, capture_prefix: []const u8) !void {
    if (self.in_defer) {
        try self.emit("while (_it_{d}.next() catch null) |{s}{d}|", .{ lid, capture_prefix, lid });
    } else if (self.try_depth > 0) {
        try self.emit("while (_it_{d}.next() catch |_err_{d}| break :try_blk_{d} _err_{d}) |{s}{d}|", .{ lid, lid, self.try_depth, lid, capture_prefix, lid });
    } else {
        try self.emit("while (try _it_{d}.next()) |{s}{d}|", .{ lid, capture_prefix, lid });
    }
}

pub fn emitIterWhileNamed(self: *Transpiler, lid: usize, capture_name: []const u8) !void {
    if (self.in_defer) {
        try self.emit("while (_it_{d}.next() catch null) |{s}|", .{ lid, capture_name });
    } else if (self.try_depth > 0) {
        try self.emit("while (_it_{d}.next() catch |_err_{d}| break :try_blk_{d} _err_{d}) |{s}|", .{ lid, lid, self.try_depth, lid, capture_name });
    } else {
        try self.emit("while (try _it_{d}.next()) |{s}|", .{ lid, capture_name });
    }
}

pub fn emitNextErrPropagate(self: *Transpiler, lbl_prefix: []const u8, false_blk: usize, err_var: []const u8) !void {
    if (self.in_defer) {
        try self.emit("break :{s}{d} false;", .{ lbl_prefix, false_blk });
    } else if (self.try_depth > 0) {
        try self.emit("break :try_blk_{d} {s};", .{ self.try_depth, err_var });
    } else {
        try self.emit("return {s};", .{err_var});
    }
}

pub fn transpileDynForLoop(
    self: *Transpiler,
    f: anytype,
    declared_vars: *std.StringHashMap(bool),
    strict_funcs: *std.StringHashMap(bool),
) anyerror!void {
    self.label_counter += 1;
    const lid = self.label_counter;

    try self.emit("{{\n", .{});
    self.indent_level += 1;

    const pre_iter_str_raw = std.mem.trim(u8, f.iterator, " ()[]\t\r\n");
    var pre_has_comma = false;
    for (pre_iter_str_raw) |c| {
        if (c == ',') {
            pre_has_comma = true;
            break;
        }
    }

    var declared_here: std.ArrayList([]const u8) = .empty;
    defer {
        for (declared_here.items) |n| _ = declared_vars.remove(n);
        declared_here.deinit(self.allocator);
    }

    if (self.is_strict) {
        if (try tryEmitStrictSliceFor(self, f, pre_iter_str_raw, pre_has_comma, declared_vars, strict_funcs)) {
            self.indent_level -= 1;
            try self.emitIndent();
            try self.emit("}}\n", .{});
            return;
        }
        try self.emitIndent();
        try self.emit("var _iter_raw_{d} = ", .{lid});
        try self.transpileExpr(f.iterable);
        try self.emit(";\n", .{});
        try emitStrictForLoop(self, lid, f, pre_iter_str_raw, pre_has_comma, declared_vars, &declared_here, strict_funcs);
    } else {
        try emitDynForLoopBody(self, lid, f, pre_iter_str_raw, pre_has_comma, declared_vars, &declared_here, strict_funcs);
    }

    self.indent_level -= 1;
    try self.emitIndent();
    try self.emit("}}\n", .{});
}

fn declareLoopTargets(
    self: *Transpiler,
    pre_iter_str_raw: []const u8,
    pre_has_comma: bool,
    type_expr: []const u8,
    declared_vars: *std.StringHashMap(bool),
    declared_here: *std.ArrayList([]const u8),
) !void {
    var it_decl = std.mem.splitSequence(u8, pre_iter_str_raw, ",");
    while (it_decl.next()) |item_raw| {
        var item = std.mem.trim(u8, item_raw, " ()[]\t\r\n");
        while (item.len > 0 and (item[0] == '*' or item[0] == ' ')) item = item[1..];
        if (item.len == 0) continue;
        if (!declared_vars.contains(item) and !self.scoped_aliases.contains(item)) {
            try declared_vars.put(item, true);
            try declared_here.append(self.allocator, item);
            const esc_item = try self.escapeKeyword(item);
            defer self.allocator.free(esc_item);
            try self.emitIndent();
            try self.emit("var {s}: {s} = undefined; _ = &{s};\n", .{ esc_item, type_expr, esc_item });
        }
        if (!pre_has_comma) break;
    }
}

fn emitStrictForLoop(
    self: *Transpiler,
    lid: usize,
    f: anytype,
    pre_iter_str_raw: []const u8,
    pre_has_comma: bool,
    declared_vars: *std.StringHashMap(bool),
    declared_here: *std.ArrayList([]const u8),
    strict_funcs: *std.StringHashMap(bool),
) anyerror!void {
    try self.emitIndent();
    try self.emit("const _ItT_{d} = @TypeOf(_iter_raw_{d}); const _it_ti_{d} = @typeInfo(_ItT_{d});\n", .{ lid, lid, lid, lid });
    try self.emitIndent();
    try self.emit("const _is_dyn_{d} = comptime (_it_ti_{d} == .@\"struct\" and @hasDecl(_ItT_{d}, \"builtin_iter\") and @hasDecl(_ItT_{d}, \"builtin_next_try\"));\n", .{ lid, lid, lid, lid });

    if (pre_has_comma) {
        try declareLoopTargets(self, pre_iter_str_raw, true, "i64", declared_vars, declared_here);
    } else if (!declared_vars.contains(pre_iter_str_raw) and !self.scoped_aliases.contains(pre_iter_str_raw)) {
        try self.emitIndent();
        try self.emit("const _StrictElemT_{d} = if (comptime _it_ti_{d} == .array) _it_ti_{d}.array.child else if (comptime _it_ti_{d} == .pointer and _it_ti_{d}.pointer.size == .slice) _it_ti_{d}.pointer.child else i64;\n", .{ lid, lid, lid, lid, lid, lid });
        const te = try std.fmt.allocPrint(self.allocator, "_StrictElemT_{d}", .{lid});
        defer self.allocator.free(te);
        try declareLoopTargets(self, pre_iter_str_raw, false, te, declared_vars, declared_here);
    }

    try self.emitIndent();
    try self.emit("var iter_idx_{d}: usize = 0;\n", .{lid});
    try self.emitIndent();
    try self.emit("const _is_seq_{d} = if (comptime _is_dyn_{d}) switch (_iter_raw_{d}.value) {{ .list_type, .tuple_type, .range_type, .str_type, .bytes_type, .bytearray_type => true, else => false }} else false;\n", .{ lid, lid, lid });
    try self.emitIndent();
    try self.emit("var _dyn_it_{d} = if (comptime _is_dyn_{d}) (if (_is_seq_{d}) _ItT_{d}.initNone() else _ItT_{d}.builtin_iter(_sundapy_arena.alloc, &[_]_ItT_{d}{{_iter_raw_{d}}})) else {{}}; _ = &_dyn_it_{d}; _ = &iter_idx_{d};\n", .{ lid, lid, lid, lid, lid, lid, lid, lid, lid });
    try self.emitIndent();
    try self.emit("var _cur_item_{d}: if (_is_dyn_{d}) _ItT_{d} else i64 = undefined;\n", .{ lid, lid, lid });

    try self.emitIndent();
    try self.emit("while (blk_{d}: {{\n", .{lid});
    self.indent_level += 1;
    try self.emitIndent();
    try self.emit("if (comptime _is_dyn_{d}) {{\n", .{lid});
    try self.emitIndent();
    try self.emit("    if (_is_seq_{d}) {{\n", .{lid});
    try self.emitIndent();
    try self.emit("        if (iter_idx_{d} >= _iter_raw_{d}.len()) break :blk_{d} false;\n", .{ lid, lid, lid });
    try self.emitIndent();
    try self.emit("        _cur_item_{d} = _iter_raw_{d}.getItem(iter_idx_{d}); iter_idx_{d} += 1; break :blk_{d} true;\n", .{ lid, lid, lid, lid, lid });
    try self.emitIndent();
    try self.emit("    }} else {{\n", .{});
    try self.emitIndent();
    try self.emit("        _cur_item_{d} = _ItT_{d}.builtin_next_try(_sundapy_arena.alloc, &[_]_ItT_{d}{{_dyn_it_{d}}}) catch |err_{d}| {{ if (err_{d} == error.StopIteration) break :blk_{d} false; ", .{ lid, lid, lid, lid, lid, lid, lid });
    const err_var = try std.fmt.allocPrint(self.allocator, "err_{d}", .{lid});
    defer self.allocator.free(err_var);
    try emitNextErrPropagate(self, "blk_", lid, err_var);
    try self.emit(" }}; break :blk_{d} true;\n", .{lid});
    try self.emitIndent();
    try self.emit("    }}\n", .{});
    try self.emitIndent();
    try self.emit("}} else {{ if (iter_idx_{d} >= _iter_raw_{d}.len) break :blk_{d} false; iter_idx_{d} += 1; break :blk_{d} true; }}\n", .{ lid, lid, lid, lid, lid });
    self.indent_level -= 1;
    try self.emitIndent();
    try self.emit("}}) {{\n", .{});
    self.indent_level += 1;

    if (pre_has_comma) {
        try self.emitIndent();
        try self.emit("if (comptime _is_dyn_{d}) {{\n", .{lid});
        self.indent_level += 1;
        try emitTargetUnpack(self, lid, "_cur_item_", pre_iter_str_raw, true);
        self.indent_level -= 1;
        try self.emitIndent();
        try self.emit("}}\n", .{});
    } else {
        const esc_iter = try self.escapeKeyword(pre_iter_str_raw);
        defer self.allocator.free(esc_iter);
        const target = if (self.scoped_aliases.get(pre_iter_str_raw)) |alias| alias else esc_iter;
        try self.emitIndent();
        try self.emit("if (comptime _is_dyn_{d}) {{\n", .{lid});
        try self.emitIndent();
        try self.emit("    const _TgtT_{d} = @TypeOf({s});\n", .{ lid, target });
        try self.emitIndent();
        try self.emit("    if (comptime _TgtT_{d} == _ItT_{d}) {s} = _cur_item_{d} else if (comptime _TgtT_{d} == f64 or _TgtT_{d} == f32) {s} = @floatCast(_cur_item_{d}.asFloat()) else if (comptime _TgtT_{d} == []const u8) {s} = _cur_item_{d}.value.str_type else if (comptime _TgtT_{d} == bool) {s} = _cur_item_{d}.isTruthy() else {s} = @intCast(_cur_item_{d}.value.i64_type);\n", .{ lid, lid, target, lid, lid, lid, target, lid, lid, target, lid, lid, target, lid, target, lid });
        try self.emitIndent();
        try self.emit("}} else {{ {s} = _iter_raw_{d}[iter_idx_{d} - 1]; }}\n", .{ target, lid, lid });
    }

    for (f.body.items) |stmt| try self.transpileStmt(stmt, declared_vars, strict_funcs);
    try finishWhileWithElse(self, f, declared_vars, strict_funcs);
}

fn tryEmitStrictSliceFor(
    self: *Transpiler,
    f: anytype,
    iter_name: []const u8,
    has_comma: bool,
    declared_vars: *std.StringHashMap(bool),
    strict_funcs: *std.StringHashMap(bool),
) anyerror!bool {
    if (has_comma or f.else_body != null or f.iterable.* != .identifier) return false;
    const raw_ty = strict_types.lookupStrictVarRawType(self, f.iterable.identifier.name) orelse return false;
    const mapped = scope.mapStrictType(raw_ty);
    if (!std.mem.startsWith(u8, mapped, "[]") or std.mem.startsWith(u8, mapped, "[]const ")) return false;
    const elem_ty = mapped[2..];
    if (!strict_types.isKnownScalarPrim(elem_ty)) return false;

    const already_decl = declared_vars.contains(iter_name) or self.scoped_aliases.contains(iter_name);
    const is_discard = std.mem.eql(u8, iter_name, "_");
    const direct_cap = !already_decl and !is_discard and try local_analysis.canUseCaptureLoopVar(self.allocator, f.body.items, iter_name, true);
    const esc_iter = try self.escapeKeyword(iter_name);
    defer self.allocator.free(esc_iter);
    const dest = if (self.scoped_aliases.get(iter_name)) |a| a else esc_iter;

    try self.emitIndent();
    try self.emit("for (", .{});
    try self.transpileExprStrict(f.iterable);
    if (is_discard) {
        try self.emit(") |_| {{\n", .{});
    } else if (direct_cap) {
        try self.emit(") |{s}| {{\n", .{dest});
        try declared_vars.put(iter_name, true);
    } else {
        self.label_counter += 1;
        const cid = self.label_counter;
        try self.emit(") |_ev_{d}| {{\n", .{cid});
        self.indent_level += 1;
        try self.emitIndent();
        if (already_decl) {
            try self.emit("{s} = _ev_{d};\n", .{ dest, cid });
        } else {
            try self.emit("var {s}: {s} = _ev_{d}; _ = &{s};\n", .{ dest, elem_ty, cid, dest });
            try declared_vars.put(iter_name, true);
        }
        self.indent_level -= 1;
    }
    defer if (!already_decl and !is_discard) { _ = declared_vars.remove(iter_name); };

    const type_map = self.strict_local_types orelse &self.strict_var_types;
    const prev_ty = type_map.get(iter_name);
    if (!already_decl and !is_discard) try type_map.put(iter_name, elem_ty);
    defer if (!already_decl and !is_discard) {
        if (prev_ty) |pt| type_map.put(iter_name, pt) catch {} else _ = type_map.remove(iter_name);
    };

    self.indent_level += 1;
    for (f.body.items) |stmt| try self.transpileStmt(stmt, declared_vars, strict_funcs);
    self.indent_level -= 1;
    try self.emitIndent();
    try self.emit("}}\n", .{});
    return true;
}

fn emitDynForLoopBody(
    self: *Transpiler,
    lid: usize,
    f: anytype,
    pre_iter_str_raw: []const u8,
    pre_has_comma: bool,
    declared_vars: *std.StringHashMap(bool),
    declared_here: *std.ArrayList([]const u8),
    strict_funcs: *std.StringHashMap(bool),
) anyerror!void {
    try self.emitIndent();
    try self.emit("var _it_{d} = _sundapy_iter(", .{lid});
    try self.transpileExpr(f.iterable);
    try self.emit(");\n", .{});

    const is_discard = !pre_has_comma and std.mem.eql(u8, pre_iter_str_raw, "_");
    const already_decl = !pre_has_comma and (declared_vars.contains(pre_iter_str_raw) or self.scoped_aliases.contains(pre_iter_str_raw));
    const direct_cap = !pre_has_comma and !is_discard and !already_decl and f.else_body == null and
        try local_analysis.canUseCaptureLoopVar(self.allocator, f.body.items, pre_iter_str_raw, false);

    if (direct_cap) {
        const esc_iter = try self.escapeKeyword(pre_iter_str_raw);
        defer self.allocator.free(esc_iter);
        try declared_vars.put(pre_iter_str_raw, true);
        try declared_here.append(self.allocator, pre_iter_str_raw);
        try self.emitIndent();
        try emitIterWhileNamed(self, lid, esc_iter);
        try self.emit(" {{\n", .{});
        self.indent_level += 1;
        for (f.body.items) |stmt| try self.transpileStmt(stmt, declared_vars, strict_funcs);
        try finishWhileWithElse(self, f, declared_vars, strict_funcs);
        return;
    }

    if (is_discard) {
        try self.emitIndent();
        try emitIterWhileNamed(self, lid, "_");
        try self.emit(" {{\n", .{});
        self.indent_level += 1;
        for (f.body.items) |stmt| try self.transpileStmt(stmt, declared_vars, strict_funcs);
        try finishWhileWithElse(self, f, declared_vars, strict_funcs);
        return;
    }

    try declareLoopTargets(self, pre_iter_str_raw, pre_has_comma, "Dynamic", declared_vars, declared_here);
    try self.emitIndent();
    try emitIterWhileHead(self, lid, "_cur_item_");
    try self.emit(" {{\n", .{});
    self.indent_level += 1;

    try emitTargetUnpack(self, lid, "_cur_item_", pre_iter_str_raw, pre_has_comma);
    for (f.body.items) |stmt| try self.transpileStmt(stmt, declared_vars, strict_funcs);
    try finishWhileWithElse(self, f, declared_vars, strict_funcs);
}

fn finishWhileWithElse(self: *Transpiler, f: anytype, declared_vars: *std.StringHashMap(bool), strict_funcs: *std.StringHashMap(bool)) anyerror!void {
    self.indent_level -= 1;
    try self.emitIndent();
    if (f.else_body) |eb| {
        try self.emit("}} else {{\n", .{});
        self.indent_level += 1;
        for (eb.items) |stmt| try self.transpileStmt(stmt, declared_vars, strict_funcs);
        self.indent_level -= 1;
        try self.emitIndent();
    }
    try self.emit("}}\n", .{});
}

fn emitTargetUnpack(self: *Transpiler, lid: usize, item_prefix: []const u8, iter_str_raw: []const u8, has_comma: bool) !void {
    if (!has_comma) {
        const esc_iter = try self.escapeKeyword(iter_str_raw);
        defer self.allocator.free(esc_iter);
        const target = if (self.scoped_aliases.get(iter_str_raw)) |alias| alias else esc_iter;
        try self.emitIndent();
        try self.emit("{s} = {s}{d};\n", .{ target, item_prefix, lid });
        return;
    }
    const unpack_var = try std.fmt.allocPrint(self.allocator, "_unpack_{d}", .{lid});
    defer self.allocator.free(unpack_var);
    try self.emitIndent();
    try self.emit("var {s} = switch ({s}{d}.value) {{ .list_type, .tuple_type, .range_type, .str_type, .bytes_type, .dict_type => {s}{d}, else => ", .{ unpack_var, item_prefix, lid, item_prefix, lid });
    try @import("../driver_helper.zig").emitPropagateOpen(self);
    try self.emit("Dynamic.builtin_list(_sundapy_arena.alloc, {s}{d})", .{ item_prefix, lid });
    try @import("../driver_helper.zig").emitPropagateClose(self);
    try self.emit(" }};\n", .{});

    var it_count = std.mem.splitSequence(u8, iter_str_raw, ",");
    var total_targets: usize = 0;
    var star_idx: ?usize = null;
    while (it_count.next()) |part_raw| {
        const part = std.mem.trim(u8, part_raw, " ()[]\t\r\n");
        if (part.len == 0) continue;
        if (std.mem.startsWith(u8, part, "*")) star_idx = total_targets;
        total_targets += 1;
    }

    var it_decl = std.mem.splitSequence(u8, iter_str_raw, ",");
    var item_idx: usize = 0;
    while (it_decl.next()) |item_raw| {
        const item = std.mem.trim(u8, item_raw, " ()[]\t\r\n");
        if (item.len == 0) continue;
        const esc_item = try self.escapeKeyword(item);
        defer self.allocator.free(esc_item);
        const target = if (self.scoped_aliases.get(item)) |alias| alias else esc_item;
        try self.emitIndent();
        if (star_idx) |s_idx| {
            const suffix_count = total_targets - 1 - s_idx;
            if (item_idx < s_idx) {
                try self.emit("{s} = {s}.getItem({d});\n", .{ target, unpack_var, item_idx });
            } else if (item_idx == s_idx) {
                const star_name = std.mem.trimStart(u8, item, "* ");
                const esc_star = try self.escapeKeyword(star_name);
                defer self.allocator.free(esc_star);
                const star_target = if (self.scoped_aliases.get(star_name)) |alias| alias else esc_star;
                try self.emit("var _star_list_{d} = if (comptime @hasDecl(Dynamic, \"tryInitList\")) (", .{lid});
                try @import("../driver_helper.zig").emitPropagateOpen(self);
                try self.emit("Dynamic.tryInitList(_sundapy_arena.alloc)", .{});
                try @import("../driver_helper.zig").emitPropagateClose(self);
                try self.emit(") else Dynamic{{ .value = .{{ .list_type = .{{ .items = .empty, .allocator = _sundapy_arena.alloc }} }} }}; const _star_end_{d} = if ({s}.len() >= {d}) {s}.len() - {d} else {d}; var _star_i_{d}: usize = {d}; while (_star_i_{d} < _star_end_{d}) : (_star_i_{d} += 1) {{ ", .{ lid, unpack_var, suffix_count, unpack_var, suffix_count, s_idx, lid, s_idx, lid, lid, lid });
                if (!self.in_defer and self.try_depth == 0) try self.emit("try ", .{});
                try self.emit("_star_list_{d}.value.list_type.items.append(_sundapy_arena.alloc, {s}.getItem(_star_i_{d}))", .{ lid, unpack_var, lid });
                if (self.in_defer) try self.emit(" catch {{}}", .{}) else if (self.try_depth > 0) try self.emit(" catch |_e_star| break :try_blk_{d} _e_star", .{self.try_depth});
                try self.emit("; }} {s} = _star_list_{d};\n", .{ star_target, lid });
            } else {
                try self.emit("{s} = {s}.getItem({s}.len() - {d});\n", .{ target, unpack_var, unpack_var, total_targets - item_idx });
            }
        } else {
            try self.emit("{s} = ", .{target});
            try @import("../driver_helper.zig").emitPropagateOpen(self);
            try self.emit("{s}.getDynamicItem(Dynamic{{ .value = .{{ .i64_type = {d} }} }})", .{ unpack_var, item_idx });
            try @import("../driver_helper.zig").emitPropagateClose(self);
            try self.emit(";\n", .{});
        }
        item_idx += 1;
    }
}
