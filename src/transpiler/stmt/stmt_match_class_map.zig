const std = @import("std");
const ast = @import("../../core/ast.zig");
const Transpiler = @import("../transpiler.zig").Transpiler;
const pat = @import("stmt_match_pattern.zig");

fn isBuiltinMatchType(self: *Transpiler, name: []const u8) bool {
    if (self.classes.contains(name)) return false;
    return std.mem.eql(u8, name, "int") or
        std.mem.eql(u8, name, "str") or
        std.mem.eql(u8, name, "float") or
        std.mem.eql(u8, name, "bool") or
        std.mem.eql(u8, name, "list") or
        std.mem.eql(u8, name, "dict") or
        std.mem.eql(u8, name, "tuple");
}

fn getClassPatternName(callee: *ast.Node) ?[]const u8 {
    if (callee.* == .identifier) return callee.identifier.name;
    if (callee.* == .getattr) return callee.getattr.attr;
    return null;
}

pub fn emitMappingPattern(
    self: *Transpiler,
    subj_expr: []const u8,
    d: anytype,
    fail_lbl: []const u8,
    stage_names: []const []const u8,
    stage_prefix: []const u8,
    predeclared_stage: bool,
) !void {
    self.label_counter += 1;
    const lid = self.label_counter;
    try self.emitIndent();
    try self.emit("const _map_d_{d} = Dynamic.fromAny({s});\n", .{ lid, subj_expr });
    try self.emitIndent();
    try self.emit("if (_map_d_{d}.value != .dict_type and !(_map_d_{d}.value == .py_obj_type and _map_d_{d}.builtin_isinstance(\"dict\").toBool())) break :{s} false;\n", .{ lid, lid, lid, fail_lbl });

    var rest_target: ?*ast.Node = null;
    var key_vars: std.ArrayList([]const u8) = .empty;
    defer {
        for (key_vars.items) |kv| self.allocator.free(kv);
        key_vars.deinit(self.allocator);
    }

    for (d.keys.items, 0..) |k_node, i| {
        if (k_node.* == .unary and std.mem.eql(u8, k_node.unary.op, "**")) {
            rest_target = k_node.unary.right;
            continue;
        }
        if (i >= d.values.items.len) {
            try self.emitIndent();
            try self.emit("break :{s} false;\n", .{fail_lbl});
            return;
        }
        const kv_name = try std.fmt.allocPrint(self.allocator, "_mk_{d}_{d}", .{ lid, i });
        try key_vars.append(self.allocator, kv_name);
        try self.emitIndent();
        try self.emit("const {s} = Dynamic.fromAny(", .{kv_name});
        if (self.is_strict) try self.transpileExprStrict(k_node) else try self.transpileExpr(k_node);
        try self.emit(");\n", .{});
        const mv_name = try std.fmt.allocPrint(self.allocator, "_mv_{d}_{d}", .{ lid, i });
        defer self.allocator.free(mv_name);
        try self.emitIndent();
        try self.emit("const {s} = blk_mv_{d}_{d}: {{\n", .{ mv_name, lid, i });
        try self.emitIndent();
        try self.emit("    if (_map_d_{d}.value == .dict_type) break :blk_mv_{d}_{d} _map_d_{d}.value.dict_type.get({s}) orelse break :{s} false;\n", .{ lid, lid, i, lid, kv_name, fail_lbl });
        try self.emitIndent();
        try self.emit("    if (!_map_d_{d}.contains({s}).toBool()) break :{s} false;\n", .{ lid, kv_name, fail_lbl });
        try self.emitIndent();
        try self.emit("    break :blk_mv_{d}_{d} _map_d_{d}.getDynamicItem({s}) catch break :{s} false;\n", .{ lid, i, lid, kv_name, fail_lbl });
        try self.emitIndent();
        try self.emit("}};\n", .{});
        try pat.emitPatternCheck(self, mv_name, d.values.items[i], fail_lbl, stage_names, stage_prefix, predeclared_stage);
    }

    if (rest_target) |rt| {
        if (!(rt.* == .identifier and std.mem.eql(u8, rt.identifier.name, "_"))) {
            const rest_name = try std.fmt.allocPrint(self.allocator, "_mrest_{d}", .{lid});
            defer self.allocator.free(rest_name);
            try self.emitIndent();
            try self.emit("var {s} = Dynamic.initDict(_sundapy_arena.alloc);\n", .{rest_name});
            try self.emitIndent();
            try self.emit("if (_map_d_{d}.value == .dict_type) {{\n", .{lid});
            try self.emitIndent();
            try self.emit("    const _sd_{d} = _map_d_{d}.value.dict_type; _sd_{d}.lock(); defer _sd_{d}.unlock();\n", .{ lid, lid, lid, lid });
            try self.emitIndent();
            try self.emit("    var _mit_{d} = _sd_{d}.map.iterator();\n", .{ lid, lid });
            try self.emitIndent();
            try self.emit("    while (_mit_{d}.next()) |_me| {{\n", .{lid});
            try self.emitIndent();
            try self.emit("        var _skip = false;\n", .{});
            for (key_vars.items) |kv| {
                try self.emitIndent();
                try self.emit("        if (_me.value_ptr.key.eq({s}).toBool()) _skip = true;\n", .{kv});
            }
            try self.emitIndent();
            try self.emit("        if (!_skip) {s}.value.dict_type.put(_me.value_ptr.key, _me.value_ptr.value) catch {{}};\n", .{rest_name});
            try self.emitIndent();
            try self.emit("    }}\n", .{});
            try self.emitIndent();
            try self.emit("}} else {{\n", .{});
            try self.emitIndent();
            try self.emit("    const _kl_{d} = ", .{lid});
            try @import("../driver_helper.zig").emitPropagateOpen(self);
            try self.emit("Dynamic.builtin_list(_sundapy_arena.alloc, _map_d_{d})", .{lid});
            try @import("../driver_helper.zig").emitPropagateClose(self);
            try self.emit(";\n", .{});
            try self.emitIndent();
            try self.emit("    var _ki_{d}: usize = 0;\n", .{lid});
            try self.emitIndent();
            try self.emit("    while (_ki_{d} < _kl_{d}.len()) : (_ki_{d} += 1) {{\n", .{ lid, lid, lid });
            try self.emitIndent();
            try self.emit("        const _ek = _kl_{d}.getItem(_ki_{d}); var _skip = false;\n", .{ lid, lid });
            for (key_vars.items) |kv| {
                try self.emitIndent();
                try self.emit("        if (_ek.eq({s}).toBool()) _skip = true;\n", .{kv});
            }
            try self.emitIndent();
            try self.emit("        if (!_skip) {{ if (_map_d_{d}.getDynamicItem(_ek)) |_ev| {s}.value.dict_type.put(_ek, _ev) catch {{}} else |_| {{}} }}\n", .{ lid, rest_name });
            try self.emitIndent();
            try self.emit("    }}\n", .{});
            try self.emitIndent();
            try self.emit("}}\n", .{});
            try pat.emitPatternCheck(self, rest_name, rt, fail_lbl, stage_names, stage_prefix, predeclared_stage);
        }
    }
}

pub fn emitClassPattern(
    self: *Transpiler,
    subj_expr: []const u8,
    c: anytype,
    fail_lbl: []const u8,
    stage_names: []const []const u8,
    stage_prefix: []const u8,
    predeclared_stage: bool,
) !void {
    const cls_name = getClassPatternName(c.callee) orelse {
        try self.emitIndent();
        try self.emit("break :{s} false;\n", .{fail_lbl});
        return;
    };
    self.label_counter += 1;
    const lid = self.label_counter;

    if (isBuiltinMatchType(self, cls_name)) {
        try self.emitIndent();
        try self.emit("const _bc_d_{d} = Dynamic.fromAny({s});\n", .{ lid, subj_expr });
        try self.emitIndent();
        if (std.mem.eql(u8, cls_name, "bool")) {
            try self.emit("if (_bc_d_{d}.value != .bool_type) break :{s} false;\n", .{ lid, fail_lbl });
        } else {
            try self.emit("if (!_bc_d_{d}.builtin_isinstance(\"{s}\").toBool()) break :{s} false;\n", .{ lid, cls_name, fail_lbl });
        }
        if (c.args.items.len == 1) {
            try pat.emitPatternCheck(self, subj_expr, c.args.items[0], fail_lbl, stage_names, stage_prefix, predeclared_stage);
        } else if (c.args.items.len > 1) {
            try self.emitIndent();
            try self.emit("break :{s} false;\n", .{fail_lbl});
        }
        return;
    }

    try self.emitIndent();
    try self.emit("const _cp_T_{d} = @TypeOf({s});\n", .{ lid, subj_expr });
    try self.emitIndent();
    try self.emit("const _cp_Child_{d} = if (comptime @typeInfo(_cp_T_{d}) == .pointer and @typeInfo(_cp_T_{d}).pointer.size == .one) @typeInfo(_cp_T_{d}).pointer.child else _cp_T_{d};\n", .{ lid, lid, lid, lid, lid });
    try self.emitIndent();
    try self.emit("const _cp_val_{d} = if (comptime @typeInfo(_cp_T_{d}) == .pointer and @typeInfo(_cp_T_{d}).pointer.size == .one) {s}.* else {s};\n", .{ lid, lid, lid, subj_expr, subj_expr });
    try self.emitIndent();
    try self.emit("const _cp_ok_{d} = if (comptime _cp_T_{d} == Dynamic) {s}.builtin_isinstance(\"{s}\").toBool() else comptime blk_cp_{d}: {{\n", .{ lid, lid, subj_expr, cls_name, lid });
    try self.emitIndent();
    try self.emit("    if (@hasDecl(@This(), \"{s}\") and @TypeOf(@field(@This(), \"{s}\")) == type and _cp_Child_{d} == @field(@This(), \"{s}\")) break :blk_cp_{d} true;\n", .{ cls_name, cls_name, lid, cls_name, lid });
    try self.emitIndent();
    try self.emit("    if ((@typeInfo(_cp_Child_{d}) == .@\"struct\" or @typeInfo(_cp_Child_{d}) == .@\"union\") and @hasDecl(_cp_Child_{d}, \"__sundapy_bases__\")) {{ for (_cp_Child_{d}.__sundapy_bases__) |__b| if (std.mem.eql(u8, __b, \"{s}\")) break :blk_cp_{d} true; }}\n", .{ lid, lid, lid, lid, cls_name, lid });
    try self.emitIndent();
    try self.emit("    break :blk_cp_{d} false;\n", .{lid});
    try self.emitIndent();
    try self.emit("}};\n", .{});
    try self.emitIndent();
    try self.emit("if (!_cp_ok_{d}) break :{s} false;\n", .{ lid, fail_lbl });

    for (c.args.items, 0..) |pos_pat, pi| {
        const av = try std.fmt.allocPrint(self.allocator, "_cpa_{d}_{d}", .{ lid, pi });
        defer self.allocator.free(av);
        try self.emitIndent();
        try self.emit("const _ma_{d}_{d} = comptime blk_ma_{d}_{d}: {{\n", .{ lid, pi, lid, pi });
        try self.emitIndent();
        try self.emit("    const _CT = if (@typeInfo(_cp_Child_{d}) == .@\"struct\" and _cp_Child_{d} != Dynamic) _cp_Child_{d} else if (@hasDecl(@This(), \"{s}\") and @TypeOf(@field(@This(), \"{s}\")) == type) @field(@This(), \"{s}\") else void;\n", .{ lid, lid, lid, cls_name, cls_name, cls_name });
        try self.emitIndent();
        try self.emit("    if (_CT != void and @hasDecl(_CT, \"__sundapy_match_args__\")) {{ if ({d} < _CT.__sundapy_match_args__.len) break :blk_ma_{d}_{d} _CT.__sundapy_match_args__[{d}]; break :blk_ma_{d}_{d} \"__sp_oob__\"; }}\n", .{ pi, lid, pi, pi, lid, pi });
        try self.emitIndent();
        try self.emit("    if (_CT != void and @hasDecl(_CT, \"__sundapy_field_names__\")) {{ if ({d} < _CT.__sundapy_field_names__.len) break :blk_ma_{d}_{d} _CT.__sundapy_field_names__[{d}]; break :blk_ma_{d}_{d} \"__sp_oob__\"; }}\n", .{ pi, lid, pi, pi, lid, pi });
        try self.emitIndent();
        try self.emit("    break :blk_ma_{d}_{d} \"\";\n", .{ lid, pi });
        try self.emitIndent();
        try self.emit("}};\n", .{});
        try self.emitIndent();
        try self.emit("if (comptime std.mem.eql(u8, _ma_{d}_{d}, \"__sp_oob__\")) break :{s} false;\n", .{ lid, pi, fail_lbl });
        try self.emitIndent();
        try self.emit("const {s} = blk_fa_{d}_{d}: {{\n", .{ av, lid, pi });
        try self.emitIndent();
        try self.emit("    if (comptime _ma_{d}_{d}.len > 0) {{\n", .{ lid, pi });
        try self.emitIndent();
        try self.emit("        if (comptime _cp_T_{d} == Dynamic) {{\n", .{lid});
        try self.emitIndent();
        try self.emit("            if (!Dynamic.builtin_hasattr(_sundapy_arena.alloc, &[_]Dynamic{{ {s}, Dynamic.initStr(_ma_{d}_{d}) }}).toBool()) break :{s} false;\n", .{ subj_expr, lid, pi, fail_lbl });
        try self.emitIndent();
        try self.emit("            break :blk_fa_{d}_{d} {s}.builtin_getattr(_ma_{d}_{d});\n", .{ lid, pi, subj_expr, lid, pi });
        try self.emitIndent();
        try self.emit("        }} else if (comptime @hasField(_cp_Child_{d}, _ma_{d}_{d})) {{\n", .{ lid, lid, pi });
        try self.emitIndent();
        try self.emit("            break :blk_fa_{d}_{d} @field(_cp_val_{d}, _ma_{d}_{d});\n", .{ lid, pi, lid, lid, pi });
        try self.emitIndent();
        try self.emit("        }} else break :{s} false;\n", .{fail_lbl});
        try self.emitIndent();
        try self.emit("    }} else if (comptime _cp_T_{d} == Dynamic) {{\n", .{lid});
        try self.emitIndent();
        try self.emit("        if (!Dynamic.builtin_hasattr(_sundapy_arena.alloc, &[_]Dynamic{{ {s}, Dynamic.initStr(\"__match_args__\") }}).toBool()) break :{s} false;\n", .{ subj_expr, fail_lbl });
        try self.emitIndent();
        try self.emit("        const _dma = {s}.builtin_getattr(\"__match_args__\");\n", .{subj_expr});
        try self.emitIndent();
        try self.emit("        if (_dma.len() <= {d}) break :{s} false;\n", .{ pi, fail_lbl });
        try self.emitIndent();
        try self.emit("        const _dan = _dma.getItem({d});\n", .{pi});
        try self.emitIndent();
        try self.emit("        if (_dan.value != .str_type or !Dynamic.builtin_hasattr(_sundapy_arena.alloc, &[_]Dynamic{{ {s}, _dan }}).toBool()) break :{s} false;\n", .{ subj_expr, fail_lbl });
        try self.emitIndent();
        try self.emit("        break :blk_fa_{d}_{d} {s}.builtin_getattr(_dan.value.str_type);\n", .{ lid, pi, subj_expr });
        try self.emitIndent();
        try self.emit("    }} else break :{s} false;\n", .{fail_lbl});
        try self.emitIndent();
        try self.emit("}};\n", .{});
        try pat.emitPatternCheck(self, av, pos_pat, fail_lbl, stage_names, stage_prefix, predeclared_stage);
    }

    for (c.kwargs.items, 0..) |kw, ki| {
        const kv = try std.fmt.allocPrint(self.allocator, "_cpk_{d}_{d}", .{ lid, ki });
        defer self.allocator.free(kv);
        try self.emitIndent();
        try self.emit("const {s} = blk_fk_{d}_{d}: {{\n", .{ kv, lid, ki });
        try self.emitIndent();
        try self.emit("    if (comptime _cp_T_{d} == Dynamic) {{\n", .{lid});
        try self.emitIndent();
        try self.emit("        if (!Dynamic.builtin_hasattr(_sundapy_arena.alloc, &[_]Dynamic{{ {s}, Dynamic.initStr(\"{s}\") }}).toBool()) break :{s} false;\n", .{ subj_expr, kw.key, fail_lbl });
        try self.emitIndent();
        try self.emit("        break :blk_fk_{d}_{d} {s}.builtin_getattr(\"{s}\");\n", .{ lid, ki, subj_expr, kw.key });
        try self.emitIndent();
        try self.emit("    }} else if (comptime @hasField(_cp_Child_{d}, \"{s}\")) {{\n", .{ lid, kw.key });
        try self.emitIndent();
        try self.emit("        break :blk_fk_{d}_{d} @field(_cp_val_{d}, \"{s}\");\n", .{ lid, ki, lid, kw.key });
        try self.emitIndent();
        try self.emit("    }} else break :{s} false;\n", .{fail_lbl});
        try self.emitIndent();
        try self.emit("}};\n", .{});
        try pat.emitPatternCheck(self, kv, kw.value, fail_lbl, stage_names, stage_prefix, predeclared_stage);
    }
}
