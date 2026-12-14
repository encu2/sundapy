const std = @import("std");
const ast = @import("../../core/ast.zig");
const Transpiler = @import("../transpiler.zig").Transpiler;
const class_map = @import("stmt_match_class_map.zig");

pub fn collectPatternVars(node: *ast.Node, vars: *std.StringHashMap(bool)) anyerror!void {
    switch (node.*) {
        .identifier => |id| {
            if (!std.mem.eql(u8, id.name, "_") and
                !std.mem.eql(u8, id.name, "True") and
                !std.mem.eql(u8, id.name, "False") and
                !std.mem.eql(u8, id.name, "None"))
            {
                try vars.put(id.name, true);
            }
        },
        .starred => |s| try collectPatternVars(s.value, vars),
        .list_expr => |l| for (l.items.items) |it| try collectPatternVars(it, vars),
        .tuple_expr => |t| for (t.items.items) |it| try collectPatternVars(it, vars),
        .dict_expr => |d| {
            for (d.keys.items, 0..) |k, i| {
                if (k.* == .unary and std.mem.eql(u8, k.unary.op, "**")) {
                    try collectPatternVars(k.unary.right, vars);
                } else if (i < d.values.items.len) {
                    try collectPatternVars(d.values.items[i], vars);
                }
            }
        },
        .call => |c| {
            for (c.args.items) |a| try collectPatternVars(a, vars);
            for (c.kwargs.items) |kw| try collectPatternVars(kw.value, vars);
        },
        .binary => |b| {
            if (std.mem.eql(u8, b.op, "|")) {
                try collectPatternVars(b.left, vars);
                try collectPatternVars(b.right, vars);
            }
        },
        else => {},
    }
}

pub fn collectUniquePatternNames(alloc: std.mem.Allocator, node: *ast.Node, as_name: ?[]const u8, out: *std.ArrayList([]const u8)) !void {
    var seen = std.StringHashMap(bool).init(alloc);
    defer seen.deinit();
    var all_map = std.StringHashMap(bool).init(alloc);
    defer all_map.deinit();
    try collectPatternVars(node, &all_map);
    if (as_name) |an| {
        if (!std.mem.eql(u8, an, "_")) try all_map.put(an, true);
    }
    var it = all_map.keyIterator();
    while (it.next()) |k| {
        if (!seen.contains(k.*)) {
            try seen.put(k.*, true);
            try out.append(alloc, k.*);
        }
    }
}

pub fn hasOrPattern(node: *ast.Node) bool {
    return switch (node.*) {
        .binary => |b| std.mem.eql(u8, b.op, "|") or hasOrPattern(b.left) or hasOrPattern(b.right),
        .starred => |s| hasOrPattern(s.value),
        .list_expr => |l| blk: {
            for (l.items.items) |it| if (hasOrPattern(it)) break :blk true;
            break :blk false;
        },
        .tuple_expr => |t| blk: {
            for (t.items.items) |it| if (hasOrPattern(it)) break :blk true;
            break :blk false;
        },
        .dict_expr => |d| blk: {
            for (d.values.items) |v| if (hasOrPattern(v)) break :blk true;
            break :blk false;
        },
        .call => |c| blk: {
            for (c.args.items) |a| if (hasOrPattern(a)) break :blk true;
            for (c.kwargs.items) |kw| if (hasOrPattern(kw.value)) break :blk true;
            break :blk false;
        },
        else => false,
    };
}

fn findStageIndex(stage_names: []const []const u8, name: []const u8) ?usize {
    for (stage_names, 0..) |n, idx| {
        if (std.mem.eql(u8, n, name)) return idx;
    }
    return null;
}

pub fn emitPatternCheck(
    self: *Transpiler,
    subj_expr: []const u8,
    pattern: *ast.Node,
    fail_lbl: []const u8,
    stage_names: []const []const u8,
    stage_prefix: []const u8,
    predeclared_stage: bool,
) anyerror!void {
    switch (pattern.*) {
        .identifier => |id| {
            if (std.mem.eql(u8, id.name, "_")) return;
            if (std.mem.eql(u8, id.name, "None")) {
                try self.emitIndent();
                try self.emit("if (comptime @TypeOf({s}) == Dynamic) {{ if ({s}.value != .none_type) break :{s} false; }} else if (comptime @typeInfo(@TypeOf({s})) == .optional) {{ if ({s} != null) break :{s} false; }} else break :{s} false;\n", .{ subj_expr, subj_expr, fail_lbl, subj_expr, subj_expr, fail_lbl, fail_lbl });
                return;
            }
            if (std.mem.eql(u8, id.name, "True") or std.mem.eql(u8, id.name, "False")) {
                const want = if (std.mem.eql(u8, id.name, "True")) "true" else "false";
                try self.emitIndent();
                try self.emit("if (comptime @TypeOf({s}) == Dynamic) {{ if ({s}.value != .bool_type or {s}.value.bool_type != {s}) break :{s} false; }} else if (comptime @TypeOf({s}) == bool) {{ if ({s} != {s}) break :{s} false; }} else break :{s} false;\n", .{ subj_expr, subj_expr, subj_expr, want, fail_lbl, subj_expr, subj_expr, want, fail_lbl, fail_lbl });
                return;
            }
            if (findStageIndex(stage_names, id.name)) |s_idx| {
                try self.emitIndent();
                if (predeclared_stage) {
                    try self.emit("{s}_{d} = Dynamic.fromAny({s});\n", .{ stage_prefix, s_idx, subj_expr });
                } else {
                    try self.emit("const {s}_{d} = {s};\n", .{ stage_prefix, s_idx, subj_expr });
                }
            }
        },
        .binary => |b| {
            if (!std.mem.eql(u8, b.op, "|")) {
                try emitLiteralEqCheck(self, subj_expr, pattern, fail_lbl);
                return;
            }
            self.label_counter += 1;
            const lid = self.label_counter;
            try self.emitIndent();
            try self.emit("if (!blk_orl_{d}: {{\n", .{lid});
            self.indent_level += 1;
            const lbl_l = try std.fmt.allocPrint(self.allocator, "blk_orl_{d}", .{lid});
            defer self.allocator.free(lbl_l);
            try emitPatternCheck(self, subj_expr, b.left, lbl_l, stage_names, stage_prefix, predeclared_stage);
            try self.emitIndent();
            try self.emit("break :{s} true;\n", .{lbl_l});
            self.indent_level -= 1;
            try self.emitIndent();
            try self.emit("}}) {{\n", .{});
            self.indent_level += 1;
            try emitPatternCheck(self, subj_expr, b.right, fail_lbl, stage_names, stage_prefix, predeclared_stage);
            self.indent_level -= 1;
            try self.emitIndent();
            try self.emit("}}\n", .{});
        },
        .list_expr, .tuple_expr => {
            const items = if (pattern.* == .list_expr) pattern.list_expr.items.items else pattern.tuple_expr.items.items;
            try emitSequencePattern(self, subj_expr, items, fail_lbl, stage_names, stage_prefix, predeclared_stage);
        },
        .dict_expr => |d| {
            try class_map.emitMappingPattern(self, subj_expr, d, fail_lbl, stage_names, stage_prefix, predeclared_stage);
        },
        .call => |c| {
            try class_map.emitClassPattern(self, subj_expr, c, fail_lbl, stage_names, stage_prefix, predeclared_stage);
        },
        else => try emitLiteralEqCheck(self, subj_expr, pattern, fail_lbl),
    }
}

fn emitLiteralEqCheck(self: *Transpiler, subj_expr: []const u8, pat: *ast.Node, fail_lbl: []const u8) !void {
    self.label_counter += 1;
    const lid = self.label_counter;
    try self.emitIndent();
    try self.emit("const _lit_{d} = ", .{lid});
    if (self.is_strict) try self.transpileExprStrict(pat) else try self.transpileExpr(pat);
    try self.emit(";\n", .{});
    try self.emitIndent();
    try self.emit("if (comptime @TypeOf({s}) == Dynamic or @TypeOf(_lit_{d}) == Dynamic) {{\n", .{ subj_expr, lid });
    try self.emitIndent();
    try self.emit("    if (!Dynamic.fromAny({s}).eq(Dynamic.fromAny(_lit_{d})).toBool()) break :{s} false;\n", .{ subj_expr, lid, fail_lbl });
    try self.emitIndent();
    try self.emit("}} else if (comptime @TypeOf({s}) == []const u8 and @TypeOf(_lit_{d}) == []const u8) {{\n", .{ subj_expr, lid });
    try self.emitIndent();
    try self.emit("    if (!std.mem.eql(u8, {s}, _lit_{d})) break :{s} false;\n", .{ subj_expr, lid, fail_lbl });
    try self.emitIndent();
    try self.emit("}} else if (comptime (@typeInfo(@TypeOf({s})) == .int or @TypeOf({s}) == comptime_int or @typeInfo(@TypeOf({s})) == .float or @TypeOf({s}) == comptime_float or @TypeOf({s}) == bool) and (@typeInfo(@TypeOf(_lit_{d})) == .int or @TypeOf(_lit_{d}) == comptime_int or @typeInfo(@TypeOf(_lit_{d})) == .float or @TypeOf(_lit_{d}) == comptime_float or @TypeOf(_lit_{d}) == bool)) {{\n", .{ subj_expr, subj_expr, subj_expr, subj_expr, subj_expr, lid, lid, lid, lid, lid });
    try self.emitIndent();
    try self.emit("    if ({s} != _lit_{d}) break :{s} false;\n", .{ subj_expr, lid, fail_lbl });
    try self.emitIndent();
    try self.emit("}} else {{\n", .{});
    try self.emitIndent();
    try self.emit("    if (!Dynamic.fromAny({s}).eq(Dynamic.fromAny(_lit_{d})).toBool()) break :{s} false;\n", .{ subj_expr, lid, fail_lbl });
    try self.emitIndent();
    try self.emit("}}\n", .{});
}

fn emitSequencePattern(
    self: *Transpiler,
    subj_expr: []const u8,
    items: []const *ast.Node,
    fail_lbl: []const u8,
    stage_names: []const []const u8,
    stage_prefix: []const u8,
    predeclared_stage: bool,
) !void {
    self.label_counter += 1;
    const lid = self.label_counter;
    var star_idx: ?usize = null;
    for (items, 0..) |it, idx| {
        if (it.* == .starred) {
            star_idx = idx;
            break;
        }
    }
    const before_cnt: usize = star_idx orelse items.len;
    const after_cnt: usize = if (star_idx) |si| items.len - 1 - si else 0;
    const min_len: usize = before_cnt + after_cnt;

    try self.emitIndent();
    try self.emit("const _ST_{d} = @TypeOf({s});\n", .{ lid, subj_expr });
    try self.emitIndent();
    try self.emit("const _is_zig_seq_{d} = comptime (@typeInfo(_ST_{d}) == .array or (@typeInfo(_ST_{d}) == .pointer and @typeInfo(_ST_{d}).pointer.size == .slice and @typeInfo(_ST_{d}).pointer.child != u8));\n", .{ lid, lid, lid, lid, lid });
    try self.emitIndent();
    try self.emit("if (comptime _is_zig_seq_{d}) {{\n", .{lid});
    self.indent_level += 1;
    try self.emitIndent();
    try self.emit("const _zlen_{d} = {s}.len;\n", .{ lid, subj_expr });
    try self.emitIndent();
    if (star_idx == null) {
        try self.emit("if (_zlen_{d} != {d}) break :{s} false;\n", .{ lid, items.len, fail_lbl });
    } else {
        try self.emit("if (_zlen_{d} < {d}) break :{s} false;\n", .{ lid, min_len, fail_lbl });
    }
    for (items[0..before_cnt], 0..) |it, i| {
        if (it.* == .identifier and std.mem.eql(u8, it.identifier.name, "_")) continue;
        const elem_expr = try std.fmt.allocPrint(self.allocator, "_zse_{d}_{d}", .{ lid, i });
        defer self.allocator.free(elem_expr);
        try self.emitIndent();
        try self.emit("const {s} = {s}[{d}];\n", .{ elem_expr, subj_expr, i });
        try emitPatternCheck(self, elem_expr, it, fail_lbl, stage_names, stage_prefix, predeclared_stage);
    }
    if (star_idx) |si| {
        const star_target = items[si].starred.value;
        if (!(star_target.* == .identifier and std.mem.eql(u8, star_target.identifier.name, "_"))) {
            const rest_expr = try std.fmt.allocPrint(self.allocator, "_zsrest_{d}", .{lid});
            defer self.allocator.free(rest_expr);
            try self.emitIndent();
            try self.emit("const {s} = {s}[{d} .. _zlen_{d} - {d}];\n", .{ rest_expr, subj_expr, before_cnt, lid, after_cnt });
            try emitPatternCheck(self, rest_expr, star_target, fail_lbl, stage_names, stage_prefix, predeclared_stage);
        }
        for (items[si + 1 ..], 0..) |it, j| {
            if (it.* == .identifier and std.mem.eql(u8, it.identifier.name, "_")) continue;
            const elem_expr = try std.fmt.allocPrint(self.allocator, "_zsae_{d}_{d}", .{ lid, j });
            defer self.allocator.free(elem_expr);
            try self.emitIndent();
            try self.emit("const {s} = {s}[_zlen_{d} - {d} + {d}];\n", .{ elem_expr, subj_expr, lid, after_cnt, j });
            try emitPatternCheck(self, elem_expr, it, fail_lbl, stage_names, stage_prefix, predeclared_stage);
        }
    }
    self.indent_level -= 1;
    try self.emitIndent();
    try self.emit("}} else {{\n", .{});
    self.indent_level += 1;

    try self.emitIndent();
    try self.emit("const _seq_d_{d} = Dynamic.fromAny({s});\n", .{ lid, subj_expr });
    try self.emitIndent();
    try self.emit("if (_seq_d_{d}.value != .list_type and _seq_d_{d}.value != .tuple_type and !(_seq_d_{d}.value == .py_obj_type and (_seq_d_{d}.builtin_isinstance(\"list\").toBool() or _seq_d_{d}.builtin_isinstance(\"tuple\").toBool()))) break :{s} false;\n", .{ lid, lid, lid, lid, lid, fail_lbl });
    try self.emitIndent();
    try self.emit("const _seq_len_{d} = _seq_d_{d}.len();\n", .{ lid, lid });
    try self.emitIndent();
    if (star_idx == null) {
        try self.emit("if (_seq_len_{d} != {d}) break :{s} false;\n", .{ lid, items.len, fail_lbl });
    } else {
        try self.emit("if (_seq_len_{d} < {d}) break :{s} false;\n", .{ lid, min_len, fail_lbl });
    }

    for (items[0..before_cnt], 0..) |it, i| {
        if (it.* == .identifier and std.mem.eql(u8, it.identifier.name, "_")) continue;
        const elem_expr = try std.fmt.allocPrint(self.allocator, "_seq_e_{d}_{d}", .{ lid, i });
        defer self.allocator.free(elem_expr);
        try self.emitIndent();
        try self.emit("const {s} = _seq_d_{d}.getItem({d});\n", .{ elem_expr, lid, i });
        try emitPatternCheck(self, elem_expr, it, fail_lbl, stage_names, stage_prefix, predeclared_stage);
    }

    if (star_idx) |si| {
        const star_target = items[si].starred.value;
        if (!(star_target.* == .identifier and std.mem.eql(u8, star_target.identifier.name, "_"))) {
            const rest_expr = try std.fmt.allocPrint(self.allocator, "_seq_rest_{d}", .{lid});
            defer self.allocator.free(rest_expr);
            try self.emitIndent();
            try self.emit("var _star_l_{d}: std.ArrayList(Dynamic) = .empty;\n", .{lid});
            try self.emitIndent();
            try self.emit("var _si_{d}: usize = {d};\n", .{ lid, before_cnt });
            try self.emitIndent();
            try self.emit("while (_si_{d} < _seq_len_{d} - {d}) : (_si_{d} += 1) {{ ", .{ lid, lid, after_cnt, lid });
            if (!self.in_defer and self.try_depth == 0) try self.emit("try ", .{});
            try self.emit("_star_l_{d}.append(_sundapy_arena.alloc, _seq_d_{d}.getItem(_si_{d}))", .{ lid, lid, lid });
            if (self.in_defer) try self.emit(" catch {{}}", .{}) else if (self.try_depth > 0) try self.emit(" catch |_e_mp| break :try_blk_{d} _e_mp", .{self.try_depth});
            try self.emit("; }}\n", .{});
            try self.emitIndent();
            try self.emit("const {s} = if (comptime @hasDecl(Dynamic, \"tryInitListFrom\")) (", .{rest_expr});
            try @import("../driver_helper.zig").emitPropagateOpen(self);
            try self.emit("Dynamic.tryInitListFrom(_sundapy_arena.alloc, _star_l_{d})", .{lid});
            try @import("../driver_helper.zig").emitPropagateClose(self);
            try self.emit(") else Dynamic{{ .value = .{{ .list_type = .{{ .items = _star_l_{d}, .allocator = _sundapy_arena.alloc }} }} }};\n", .{lid});
            try emitPatternCheck(self, rest_expr, star_target, fail_lbl, stage_names, stage_prefix, predeclared_stage);
        }
        for (items[si + 1 ..], 0..) |it, j| {
            if (it.* == .identifier and std.mem.eql(u8, it.identifier.name, "_")) continue;
            const elem_expr = try std.fmt.allocPrint(self.allocator, "_seq_ae_{d}_{d}", .{ lid, j });
            defer self.allocator.free(elem_expr);
            try self.emitIndent();
            try self.emit("const {s} = _seq_d_{d}.getItem(_seq_len_{d} - {d} + {d});\n", .{ elem_expr, lid, lid, after_cnt, j });
            try emitPatternCheck(self, elem_expr, it, fail_lbl, stage_names, stage_prefix, predeclared_stage);
        }
    }
    self.indent_level -= 1;
    try self.emitIndent();
    try self.emit("}}\n", .{});
}
