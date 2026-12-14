const std = @import("std");
const ast = @import("../../core/ast.zig");
const Transpiler = @import("../transpiler.zig").Transpiler;
const local_analysis = @import("stmt_local_analysis.zig");

pub fn tryLowerForStmt(
    self: *Transpiler,
    f: anytype,
    declared_vars: *std.StringHashMap(bool),
    strict_funcs: *std.StringHashMap(bool),
) anyerror!bool {
    if (f.iterable.* != .call) return false;
    const call_node = f.iterable.call;
    if (call_node.callee.* != .identifier) return false;
    const callee_name = call_node.callee.identifier.name;

    if (std.mem.eql(u8, callee_name, "range")) {
        return tryLowerRangeStrict(self, f, call_node, declared_vars, strict_funcs);
    } else if (f.else_body == null and std.mem.eql(u8, callee_name, "enumerate")) {
        return tryLowerEnumerate(self, f, call_node, declared_vars, strict_funcs);
    } else if (f.else_body == null and std.mem.eql(u8, callee_name, "zip")) {
        return @import("stmt_for_zip.zig").tryLowerZip(self, f, call_node, declared_vars, strict_funcs);
    }

    return false;
}

fn tryLowerRangeStrict(
    self: *Transpiler,
    f: anytype,
    call_node: anytype,
    declared_vars: *std.StringHashMap(bool),
    strict_funcs: *std.StringHashMap(bool),
) anyerror!bool {
    if (!self.is_strict) return false;
    const argc = call_node.args.items.len;
    if (argc < 1 or argc > 3) return false;
    const iter_name = std.mem.trim(u8, f.iterator, " ()[]\t\r\n");
    if (iter_name.len == 0 or std.mem.indexOfAny(u8, iter_name, ",()[]*") != null) return false;

    if (argc == 1 and try @import("stmt_for_simd.zig").tryLowerRangeSimd(self, f, call_node, iter_name, declared_vars)) return true;

    self.label_counter += 1;
    const lid = self.label_counter;
    const esc_iter = try self.escapeKeyword(iter_name);
    defer self.allocator.free(esc_iter);
    const already_decl = declared_vars.contains(iter_name) or self.scoped_aliases.contains(iter_name);
    const dest = if (self.scoped_aliases.get(iter_name)) |a| a else esc_iter;
    const direct_loop_var = !already_decl and argc <= 2 and !std.mem.eql(u8, iter_name, "_") and
        !(try local_analysis.isVarMutatedInStmts(self.allocator, f.body.items, iter_name, true));

    try self.emit("{{\n", .{});
    self.indent_level += 1;

    if (direct_loop_var) {
        try self.emitIndent();
        if (argc == 1) {
            try self.emit("var {s}: i64 = 0;\n", .{dest});
            const stop_node = call_node.args.items[0];
            if (stop_node.* == .integer) {
                try self.emitIndent();
                try self.emit("while ({s} < {s}) : ({s} += 1) {{\n", .{ dest, stop_node.integer, dest });
            } else {
                try self.emitIndent();
                try self.emit("const _r_stop_{d}: i64 = @intCast(", .{lid});
                try self.transpileExprStrict(stop_node);
                try self.emit(");\n", .{});
                try self.emitIndent();
                try self.emit("while ({s} < _r_stop_{d}) : ({s} += 1) {{\n", .{ dest, lid, dest });
            }
        } else {
            try self.emit("var {s}: i64 = @intCast(", .{dest});
            try self.transpileExprStrict(call_node.args.items[0]);
            try self.emit(");\n", .{});
            const stop_node = call_node.args.items[1];
            if (stop_node.* == .integer) {
                try self.emitIndent();
                try self.emit("while ({s} < {s}) : ({s} += 1) {{\n", .{ dest, stop_node.integer, dest });
            } else {
                try self.emitIndent();
                try self.emit("const _r_stop_{d}: i64 = @intCast(", .{lid});
                try self.transpileExprStrict(stop_node);
                try self.emit(");\n", .{});
                try self.emitIndent();
                try self.emit("while ({s} < _r_stop_{d}) : ({s} += 1) {{\n", .{ dest, lid, dest });
            }
        }
        self.indent_level += 1;
        try declared_vars.put(iter_name, true);
    } else {
        try self.emitIndent();
        if (argc == 1) {
            try self.emit("const _r_stop_{d}: i64 = @intCast(", .{lid});
            try self.transpileExprStrict(call_node.args.items[0]);
            try self.emit(");\n", .{});
            try self.emitIndent();
            try self.emit("var _r_idx_{d}: i64 = 0;\n", .{lid});
            try self.emitIndent();
            try self.emit("while (_r_idx_{d} < _r_stop_{d}) : (_r_idx_{d} += 1) {{\n", .{ lid, lid, lid });
        } else if (argc == 2) {
            try self.emit("var _r_idx_{d}: i64 = @intCast(", .{lid});
            try self.transpileExprStrict(call_node.args.items[0]);
            try self.emit(");\n", .{});
            try self.emitIndent();
            try self.emit("const _r_stop_{d}: i64 = @intCast(", .{lid});
            try self.transpileExprStrict(call_node.args.items[1]);
            try self.emit(");\n", .{});
            try self.emitIndent();
            try self.emit("while (_r_idx_{d} < _r_stop_{d}) : (_r_idx_{d} += 1) {{\n", .{ lid, lid, lid });
        } else {
            try self.emit("var _r_idx_{d}: i64 = @intCast(", .{lid});
            try self.transpileExprStrict(call_node.args.items[0]);
            try self.emit(");\n", .{});
            try self.emitIndent();
            try self.emit("const _r_stop_{d}: i64 = @intCast(", .{lid});
            try self.transpileExprStrict(call_node.args.items[1]);
            try self.emit(");\n", .{});
            try self.emitIndent();
            try self.emit("const _r_step_{d}: i64 = @intCast(", .{lid});
            try self.transpileExprStrict(call_node.args.items[2]);
            try self.emit(");\n", .{});
            try self.emitIndent();
            try self.emit("if (_r_step_{d} == 0) return error.ValueError;\n", .{lid});
            try self.emitIndent();
            try self.emit("while (if (_r_step_{d} > 0) _r_idx_{d} < _r_stop_{d} else _r_idx_{d} > _r_stop_{d}) : (_r_idx_{d} += _r_step_{d}) {{\n", .{ lid, lid, lid, lid, lid, lid, lid });
        }
        self.indent_level += 1;

        if (!std.mem.eql(u8, iter_name, "_")) {
            try self.emitIndent();
            if (already_decl) {
                try self.emit("{s} = _r_idx_{d};\n", .{ dest, lid });
            } else {
                try self.emit("var {s}: i64 = _r_idx_{d};\n", .{ dest, lid });
                try self.emitIndent();
                try self.emit("_ = &{s};\n", .{dest});
                try declared_vars.put(iter_name, true);
            }
        }
    }
    defer if (!already_decl and !std.mem.eql(u8, iter_name, "_")) {
        _ = declared_vars.remove(iter_name);
    };

    const type_map = self.strict_local_types orelse &self.strict_var_types;
    const prev_type = type_map.get(iter_name);
    if (!already_decl and !std.mem.eql(u8, iter_name, "_")) try type_map.put(iter_name, "i64");
    defer if (!already_decl and !std.mem.eql(u8, iter_name, "_")) {
        if (prev_type) |pt| type_map.put(iter_name, pt) catch {} else _ = type_map.remove(iter_name);
    };

    for (f.body.items) |stmt| {
        try self.transpileStmt(stmt, declared_vars, strict_funcs);
    }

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
    self.indent_level -= 1;
    try self.emitIndent();
    try self.emit("}}\n", .{});
    return true;
}

fn tryLowerEnumerate(
    self: *Transpiler,
    f: anytype,
    call_node: anytype,
    declared_vars: *std.StringHashMap(bool),
    strict_funcs: *std.StringHashMap(bool),
) anyerror!bool {
    if (call_node.args.items.len < 1 or call_node.args.items.len > 2) return false;

    const iter_str = std.mem.trim(u8, f.iterator, " ");
    const idx_pos = std.mem.indexOfScalar(u8, iter_str, ',') orelse return false;
    const target_idx_raw = std.mem.trim(u8, iter_str[0..idx_pos], " ");
    const target_item_raw = std.mem.trim(u8, iter_str[idx_pos + 1 ..], " ");
    if (target_idx_raw.len == 0 or target_item_raw.len == 0) return false;
    if (std.mem.indexOfAny(u8, target_idx_raw, ",()[]") != null or std.mem.indexOfAny(u8, target_item_raw, ",()[]") != null) return false;

    const target_idx = try self.escapeKeyword(target_idx_raw);
    defer self.allocator.free(target_idx);
    const target_item = try self.escapeKeyword(target_item_raw);
    defer self.allocator.free(target_item);

    self.label_counter += 1;
    const lid = self.label_counter;

    try self.emit("{{\n", .{});
    self.indent_level += 1;

    try self.emitIndent();
    try self.emit("var _it_{d} = _sundapy_iter(", .{lid});
    try self.transpileExpr(call_node.args.items[0]);
    try self.emit(");\n", .{});

    try self.emitIndent();
    if (call_node.args.items.len == 2) {
        try self.emit("var _ei_{d}: i64 = Dynamic.fromAny(", .{lid});
        try self.transpileExpr(call_node.args.items[1]);
        try self.emit(").asInt();\n", .{});
    } else {
        try self.emit("var _ei_{d}: i64 = 0;\n", .{lid});
    }

    try self.escape_analyzer.variables.put(target_idx, .{ .name = target_idx, .class = .stack, .is_primitive = false });
    try self.escape_analyzer.variables.put(target_item, .{ .name = target_item, .class = .stack, .is_primitive = false });

    const is_idx_decl = declared_vars.contains(target_idx_raw) or self.scoped_aliases.contains(target_idx_raw);
    const idx_dest = if (self.scoped_aliases.get(target_idx_raw)) |a| a else target_idx;
    const is_item_decl = declared_vars.contains(target_item_raw) or self.scoped_aliases.contains(target_item_raw);
    const item_dest = if (self.scoped_aliases.get(target_item_raw)) |a| a else target_item;

    try self.emitIndent();
    try @import("stmt_gen_for.zig").emitIterWhileHead(self, lid, "_ev_");
    try self.emit(" : (_ei_{d} += 1) {{\n", .{lid});
    self.indent_level += 1;

    try self.emitIndent();
    if (is_idx_decl) {
        try self.emit("{s} = Dynamic.initInt(_ei_{d});\n", .{ idx_dest, lid });
    } else {
        try self.emit("var {s} = Dynamic.initInt(_ei_{d}); _ = &{s};\n", .{ idx_dest, lid, idx_dest });
        try declared_vars.put(target_idx_raw, true);
    }
    defer if (!is_idx_decl) { _ = declared_vars.remove(target_idx_raw); };

    try self.emitIndent();
    if (is_item_decl) {
        try self.emit("{s} = _ev_{d};\n", .{ item_dest, lid });
    } else {
        try self.emit("var {s} = _ev_{d}; _ = &{s};\n", .{ item_dest, lid, item_dest });
        try declared_vars.put(target_item_raw, true);
    }
    defer if (!is_item_decl) { _ = declared_vars.remove(target_item_raw); };

    for (f.body.items) |stmt| {
        try self.transpileStmt(stmt, declared_vars, strict_funcs);
    }

    self.indent_level -= 1;
    try self.emitIndent();
    try self.emit("}}\n", .{});
    self.indent_level -= 1;
    try self.emitIndent();
    try self.emit("}}\n", .{});
    return true;
}
