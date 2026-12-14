const std = @import("std");
const ast = @import("../../core/ast.zig");
const Transpiler = @import("../transpiler.zig").Transpiler;

pub fn transpileTupleAssign(self: *Transpiler, t: anytype, declared_vars: *std.StringHashMap(bool)) anyerror!void {
    const targets = t.targets.items;
    self.label_counter += 1;
    const lid = self.label_counter;

    var star_idx: ?usize = null;
    for (targets, 0..) |tgt, i| {
        if (tgt.* == .starred) { star_idx = i; break; }
    }

    const has_star = (star_idx != null);
    const is_direct_rhs = !has_star and ((t.value.* == .list_expr and t.value.list_expr.items.items.len == targets.len) or (t.value.* == .tuple_expr and t.value.tuple_expr.items.items.len == targets.len));
    if (is_direct_rhs) {
        const rhs_items = if (t.value.* == .list_expr) t.value.list_expr.items.items else t.value.tuple_expr.items.items;
        for (rhs_items, 0..) |item, idx| {
            if (idx > 0) try self.emitIndent();
            try self.emit("const _tmp_{d}_{d} = Dynamic.fromAny(", .{ lid, idx });
            try self.transpileExpr(item);
            try self.emit(");\n", .{});
        }
        for (targets, 0..) |tgt, idx| {
            try self.emitIndent();
            try emitTargetAssign(self, tgt, lid, idx, declared_vars);
        }
    } else {
        try self.emit("var _tup_{d} = Dynamic.fromAny(", .{lid});
        try self.transpileExpr(t.value);
        try self.emit(");\n", .{});

        if (star_idx) |s_idx| {
            const suffix_count = targets.len - 1 - s_idx;
            const min_len = targets.len - 1;
            try self.emitIndent();
            try self.emit("const _tup_len_{d} = _tup_{d}.len();\n", .{ lid, lid });
            try self.emitIndent();
            if (self.try_depth > 0) {
                try self.emit("if (_tup_len_{d} < {d}) break :try_blk_{d} error.ValueError;\n", .{ lid, min_len, self.try_depth });
            } else {
                try self.emit("if (_tup_len_{d} < {d}) return error.ValueError;\n", .{ lid, min_len });
            }
            for (targets[0..s_idx], 0..) |tgt, idx| {
                try self.emitIndent();
                try self.emit("const _tmp_{d}_{d} = _tup_{d}.getItem({d});\n", .{ lid, idx, lid, idx });
                try self.emitIndent();
                try emitTargetAssign(self, tgt, lid, idx, declared_vars);
            }
            try self.emitIndent();
            try self.emit("var _star_list_{d} = if (comptime @hasDecl(Dynamic, \"tryInitList\")) (", .{lid});
            try @import("../driver_helper.zig").emitPropagateOpen(self);
            try self.emit("Dynamic.tryInitList(_sundapy_arena.alloc)", .{});
            try @import("../driver_helper.zig").emitPropagateClose(self);
            try self.emit(") else Dynamic{{ .value = .{{ .list_type = .{{ .items = .empty, .allocator = _sundapy_arena.alloc }} }} }};\n", .{});
            try self.emitIndent();
            try self.emit("const _star_end_{d} = _tup_len_{d} - {d};\n", .{ lid, lid, suffix_count });
            try self.emitIndent();
            try self.emit("var _star_i_{d}: usize = {d};\n", .{ lid, s_idx });
            try self.emitIndent();
            try self.emit("while (_star_i_{d} < _star_end_{d}) : (_star_i_{d} += 1) {{\n", .{ lid, lid, lid });
            try self.emitIndent();
            if (!self.in_defer and self.try_depth == 0) try self.emit("    try ", .{}) else try self.emit("    ", .{});
            try self.emit("_star_list_{d}.value.list_type.items.append(_sundapy_arena.alloc, _tup_{d}.getItem(_star_i_{d}))", .{ lid, lid, lid });
            if (self.in_defer) try self.emit(" catch {{}};\n", .{}) else if (self.try_depth > 0) try self.emit(" catch |_e_star| break :try_blk_{d} _e_star;\n", .{self.try_depth}) else try self.emit(";\n", .{});
            try self.emitIndent();
            try self.emit("}}\n", .{});
            try self.emitIndent();
            try self.emit("const _tmp_{d}_{d} = _star_list_{d};\n", .{ lid, s_idx, lid });
            try self.emitIndent();
            try emitTargetAssign(self, targets[s_idx], lid, s_idx, declared_vars);

            for (targets[s_idx + 1 ..], 0..) |tgt, k| {
                const actual_idx = s_idx + 1 + k;
                const from_end = suffix_count - k;
                try self.emitIndent();
                try self.emit("const _tmp_{d}_{d} = _tup_{d}.getItem(_tup_len_{d} - {d});\n", .{ lid, actual_idx, lid, lid, from_end });
                try self.emitIndent();
                try emitTargetAssign(self, tgt, lid, actual_idx, declared_vars);
            }
        } else {
            try self.emitIndent();
            try self.emit("const _tup_len_{d} = _tup_{d}.len();\n", .{ lid, lid });
            try self.emitIndent();
            if (self.try_depth > 0) {
                try self.emit("if (_tup_len_{d} != {d}) break :try_blk_{d} error.ValueError;\n", .{ lid, targets.len, self.try_depth });
            } else {
                try self.emit("if (_tup_len_{d} != {d}) return error.ValueError;\n", .{ lid, targets.len });
            }
            for (targets, 0..) |tgt, idx| {
                try self.emitIndent();
                try self.emit("const _tmp_{d}_{d} = _tup_{d}.getItem({d});\n", .{ lid, idx, lid, idx });
                try self.emitIndent();
                try emitTargetAssign(self, tgt, lid, idx, declared_vars);
            }
        }
    }
}

fn emitTargetAssign(self: *Transpiler, tgt: *ast.Node, lid: usize, idx: usize, declared_vars: *std.StringHashMap(bool)) anyerror!void {
    var buf: [64]u8 = undefined;
    const val_expr = try std.fmt.bufPrint(&buf, "_tmp_{d}_{d}", .{ lid, idx });
    try emitTargetAssignFrom(self, tgt, val_expr, declared_vars);
}

pub fn emitTargetAssignFrom(self: *Transpiler, tgt: *ast.Node, val_expr: []const u8, declared_vars: *std.StringHashMap(bool)) anyerror!void {
    switch (tgt.*) {
        .starred => |s| try emitTargetAssignFrom(self, s.value, val_expr, declared_vars),
        .identifier => |id| {
            if (self.scoped_aliases.get(id.name)) |alias| {
                try self.emit("{s} = {s};\n", .{ alias, val_expr });
                return;
            }
            const name = try self.escapeKeyword(id.name);
            defer self.allocator.free(name);
            if (!declared_vars.contains(id.name)) {
                try declared_vars.put(id.name, true);
                try self.emit("var {s} = {s};\n", .{ name, val_expr });
                try self.emitIndent();
                try self.emit("_ = &{s};\n", .{name});
            } else {
                try self.emit("{s} = {s};\n", .{ name, val_expr });
            }
        },
        .getattr => |g| {
            try self.emit("if (comptime @TypeOf(", .{});
            try self.transpileExpr(g.target);
            try self.emit(") == dynamic.Dynamic) {{\n", .{});
            try self.emitIndent();
            try self.emit("    _ = (", .{});
            try self.transpileExpr(g.target);
            try self.emit(").setAbiAttribute(\"{s}\", dynamic.Dynamic.fromAny({s}));\n", .{ g.attr, val_expr });
            try self.emitIndent();
            try self.emit("}} else {{\n", .{});
            const esc_attr = try self.escapeKeyword(g.attr);
            defer self.allocator.free(esc_attr);
            try self.emitIndent();
            try self.emit("    ", .{});
            try self.transpileExpr(g.target);
            try self.emit(".{s} = {s};\n", .{ esc_attr, val_expr });
            try self.emitIndent();
            try self.emit("}}\n", .{});
        },
        .subscript => |s| {
            if (self.try_depth == 0) try self.emit("try ", .{});
            try self.transpileExpr(s.target);
            try self.emit(".setDynamicItem(", .{});
            try self.transpileExpr(s.index);
            try self.emit(", {s});\n", .{val_expr});
        },
        else => try self.emit("// Unhandled tuple assign target\n", .{}),
    }
}

pub fn transpileChainedAssign(self: *Transpiler, ca: anytype, declared_vars: *std.StringHashMap(bool)) anyerror!void {
    self.label_counter += 1;
    const lid = self.label_counter;
    try self.emit("const _tmp_chain_{d} = Dynamic.fromAny(", .{lid});
    try self.transpileExpr(ca.value);
    try self.emit(");\n", .{});
    var buf: [64]u8 = undefined;
    const val_expr = try std.fmt.bufPrint(&buf, "_tmp_chain_{d}", .{lid});
    for (ca.targets.items) |tgt| {
        try self.emitIndent();
        try emitTargetAssignFrom(self, tgt, val_expr, declared_vars);
    }
}
