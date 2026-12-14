const std = @import("std");
const ast = @import("../../core/ast.zig");
const Transpiler = @import("../transpiler.zig").Transpiler;
const helper = @import("../driver_helper.zig");
const strict_types = @import("expr_strict_types.zig");

pub fn transpileExpr(self: *Transpiler, node: *ast.Node) anyerror!void {
    if (!self.is_strict) {
        switch (node.*) {
            .number => |n| try self.emit("Dynamic.initFloat({d})", .{n}),
            .integer => |i| {
                var clean_buf: [64]u8 = undefined;
                var n: usize = 0;
                var ok_len = true;
                for (i) |ch| {
                    if (ch == '_') continue;
                    if (n >= clean_buf.len) { ok_len = false; break; }
                    clean_buf[n] = ch;
                    n += 1;
                }
                if (ok_len and (std.fmt.parseInt(i64, clean_buf[0..n], 0) catch null) != null) {
                    try self.emit("Dynamic.initInt({s})", .{i});
                } else {
                    try self.emit("Dynamic.fromAny({s})", .{i});
                }
            },
            .float => |f| try self.emit("Dynamic.initFloat({s})", .{f}),
            .string => |s| {
                const escaped = try @import("expr_string_tools.zig").escapeDoubleQuotesForZig(self.allocator, s);
                try self.emit("Dynamic.initStr(\"{s}\")", .{escaped});
            },
            .bytes_lit => |b| {
                const escaped = try @import("expr_string_tools.zig").escapeDoubleQuotesForZig(self.allocator, b);
                try self.emit("(Dynamic{{ .value = .{{ .bytes_type = \"{s}\" }} }})", .{escaped});
            },
            .dstring => |d| {
                const dedented = try @import("expr_string_tools.zig").dedentString(self.allocator, d.value);
                const escaped = try @import("expr_string_tools.zig").escapeForZig(self.allocator, dedented);
                try self.emit("Dynamic.initStr(\"{s}\")", .{escaped});
            },
            .tstring => |t| try @import("expr_tstring.zig").transpileTString(self, t, false),
            .await_expr => |aw| {
            try self.emit("(", .{});
            try self.transpileExpr(aw.value);
            try self.emit(").awaitResult()", .{});
        },
        .fstring => |f| try @import("expr_fstring.zig").transpileFString(self, f, false),
            .none => try self.emit("Dynamic.initNone()", .{}),
            .ellipsis => try self.emit("Dynamic.initEllipsis()", .{}),
            .identifier => |i| try @import("expr_ident.zig").transpileIdentifier(self, i.name),
            .list_expr => |l| {
                var has_star = false;
                for (l.items.items) |item| { if (item.* == .starred) { has_star = true; break; } }
                try helper.emitPropagateOpen(self);
                if (!has_star) {
                    try self.emit("_sundapy_list(.{{", .{});
                    for (l.items.items, 0..) |item, idx| {
                        if (idx > 0) try self.emit(", ", .{});
                        try strict_types.emitDynLitOrExpr(self, item);
                    }
                    try self.emit("}})", .{});
                    try helper.emitPropagateClose(self);
                    return;
                }
                self.label_counter += 1;
                const lid = self.label_counter;
                try self.emit("(blk_{d}: {{\n", .{lid});
                try self.emit("    var _l_{d}: std.ArrayList(Dynamic) = .empty;\n", .{lid});
                try self.emit("    errdefer _l_{d}.deinit(_sundapy_arena.alloc);\n", .{lid});
                if (l.items.items.len > 0) {
                    try self.emit("    _l_{d}.ensureTotalCapacity(_sundapy_arena.alloc, {d}) catch |_e| break :blk_{d} @as(anyerror!Dynamic, _e);\n", .{ lid, l.items.items.len, lid });
                }
                for (l.items.items) |item| {
                    if (item.* == .starred) {
                        try self.emit("    {{\n", .{});
                        try self.emit("        const _it_obj = dynamic.Dynamic.fromAny(", .{});
                        try self.transpileExpr(item.starred.value);
                        try self.emit(");\n", .{});
                        try self.emit("        var _it_i: usize = 0;\n", .{});
                        try self.emit("        while (_it_i < _it_obj.len()) : (_it_i += 1) _l_{d}.append(_sundapy_arena.alloc, _it_obj.getItem(_it_i)) catch |_e| {{ _l_{d}.deinit(_sundapy_arena.alloc); break :blk_{d} @as(anyerror!Dynamic, _e); }};\n", .{ lid, lid, lid });
                        try self.emit("    }}\n", .{});
                    } else {
                        try self.emit("    _l_{d}.append(_sundapy_arena.alloc, dynamic.Dynamic.fromAny(", .{lid});
                        try self.transpileExpr(item);
                        try self.emit(")) catch |_e| {{ _l_{d}.deinit(_sundapy_arena.alloc); break :blk_{d} @as(anyerror!Dynamic, _e); }};\n", .{ lid, lid });
                    }
                }
                try self.emit("    break :blk_{d} (if (comptime @hasDecl(Dynamic, \"tryInitListFrom\")) Dynamic.tryInitListFrom(_sundapy_arena.alloc, _l_{d}) else @as(anyerror!Dynamic, Dynamic{{ .value = .{{ .list_type = .{{ .items = _l_{d}, .allocator = _sundapy_arena.alloc }} }} }}));\n", .{ lid, lid, lid });
                try self.emit("}})", .{});
                try helper.emitPropagateClose(self);
            },
            .tuple_expr => |t| {
                var has_star = false;
                for (t.items.items) |item| { if (item.* == .starred) { has_star = true; break; } }
                try helper.emitPropagateOpen(self);
                if (!has_star) {
                    try self.emit("_sundapy_tuple(.{{", .{});
                    for (t.items.items, 0..) |item, idx| {
                        if (idx > 0) try self.emit(", ", .{});
                        try strict_types.emitDynLitOrExpr(self, item);
                    }
                    try self.emit("}})", .{});
                    try helper.emitPropagateClose(self);
                    return;
                }
                self.label_counter += 1;
                const lid = self.label_counter;
                try self.emit("(blk_{d}: {{\n", .{lid});
                try self.emit("    var _tl_{d}: std.ArrayList(Dynamic) = .empty;\n", .{lid});
                try self.emit("    errdefer _tl_{d}.deinit(_sundapy_arena.alloc);\n", .{lid});
                for (t.items.items) |item| {
                    if (item.* == .starred) {
                        try self.emit("    {{\n", .{});
                        try self.emit("        const _it_obj = dynamic.Dynamic.fromAny(", .{});
                        try self.transpileExpr(item.starred.value);
                        try self.emit(");\n", .{});
                        try self.emit("        var _it_i: usize = 0;\n", .{});
                        try self.emit("        while (_it_i < _it_obj.len()) : (_it_i += 1) _tl_{d}.append(_sundapy_arena.alloc, _it_obj.getItem(_it_i)) catch |_e| {{ _tl_{d}.deinit(_sundapy_arena.alloc); break :blk_{d} @as(anyerror!Dynamic, _e); }};\n", .{ lid, lid, lid });
                        try self.emit("    }}\n", .{});
                    } else {
                        try self.emit("    _tl_{d}.append(_sundapy_arena.alloc, dynamic.Dynamic.fromAny(", .{lid});
                        try self.transpileExpr(item);
                        try self.emit(")) catch |_e| {{ _tl_{d}.deinit(_sundapy_arena.alloc); break :blk_{d} @as(anyerror!Dynamic, _e); }};\n", .{ lid, lid });
                    }
                }
                try self.emit("    const _ts_{d} = _tl_{d}.toOwnedSlice(_sundapy_arena.alloc) catch |_e| {{ _tl_{d}.deinit(_sundapy_arena.alloc); break :blk_{d} @as(anyerror!Dynamic, _e); }};\n", .{ lid, lid, lid, lid });
                try self.emit("    break :blk_{d} @as(anyerror!Dynamic, Dynamic{{ .value = .{{ .tuple_type = .{{ .items = _ts_{d}, .allocator = _sundapy_arena.alloc }} }} }});\n", .{ lid, lid });
                try self.emit("}})", .{});
                try helper.emitPropagateClose(self);
            },
            .list_comp => |l| {
                if (try @import("expr_idiom_lowering.zig").tryLowerMultidimList(self, node)) {
                    return;
                }
                try @import("expr_comp.zig").transpileComprehension(self, .list, l.expression, null, l.clauses.items);
            },
            .dict_comp => |dc| {
                try @import("expr_comp.zig").transpileComprehension(self, .dict, dc.key, dc.value, dc.clauses.items);
            },
            .set_comp => |sc| {
                try @import("expr_comp.zig").transpileComprehension(self, .set, sc.expression, null, sc.clauses.items);
            },
            .dict_expr => |d| {
                try helper.emitPropagateOpen(self);
                if (d.keys.items.len > 0 and d.values.items.len == 0) {
                    try self.emit("_sundapy_set(.{{", .{});
                    for (d.keys.items, 0..) |k, idx| {
                        if (idx > 0) try self.emit(", ", .{});
                        try strict_types.emitDynLitOrExpr(self, k);
                    }
                    try self.emit("}})", .{});
                    try helper.emitPropagateClose(self);
                    return;
                }
                var has_unpack = false;
                for (d.keys.items) |k| {
                    if (k.* == .unary and std.mem.eql(u8, k.unary.op, "**")) { has_unpack = true; break; }
                }
                if (!has_unpack) {
                    try self.emit("_sundapy_dict(.{{", .{});
                    for (d.keys.items, 0..) |k, i| {
                        if (i > 0) try self.emit(", ", .{});
                        try self.emit(".{{", .{});
                        try strict_types.emitDynLitOrExpr(self, k);
                        try self.emit(", ", .{});
                        try strict_types.emitDynLitOrExpr(self, d.values.items[i]);
                        try self.emit("}}", .{});
                    }
                    try self.emit("}})", .{});
                    try helper.emitPropagateClose(self);
                    return;
                }
                self.label_counter += 1;
                const lid = self.label_counter;
                try self.emit("(blk_{d}: {{\n", .{lid});
                try self.emit("    var _d_{d} = dynamic.mapping.Dict.init(_sundapy_arena.alloc) catch |_e| break :blk_{d} @as(anyerror!Dynamic, _e);\n", .{ lid, lid });
                try self.emit("    errdefer _d_{d}.deinit();\n", .{lid});
                for (d.keys.items, 0..) |k, i| {
                    if (k.* == .unary and std.mem.eql(u8, k.unary.op, "**")) {
                        try self.emit("    _d_{d}.update(dynamic.Dynamic.fromAny(", .{lid});
                        try self.transpileExpr(k.unary.right);
                        try self.emit(")) catch |_e| {{ _d_{d}.deinit(); break :blk_{d} @as(anyerror!Dynamic, _e); }};\n", .{ lid, lid });
                    } else {
                        try self.emit("    _d_{d}.put(", .{lid});
                        try self.transpileExpr(k);
                        try self.emit(", ", .{});
                        try self.transpileExpr(d.values.items[i]);
                        try self.emit(") catch |_e| {{ _d_{d}.deinit(); break :blk_{d} @as(anyerror!Dynamic, _e); }};\n", .{ lid, lid });
                    }
                }
                try self.emit("    break :blk_{d} @as(anyerror!Dynamic, Dynamic{{ .value = .{{ .dict_type = _d_{d} }} }});\n", .{ lid, lid });
                try self.emit("}})", .{});
                try helper.emitPropagateClose(self);
            },
            .ternary_expr => |t| {
                try self.emit("if (_sundapy_bool(", .{});
                try self.transpileExpr(t.condition);
                try self.emit(")) ", .{});
                try self.transpileExpr(t.true_expr);
                try self.emit(" else ", .{});
                try self.transpileExpr(t.false_expr);
            },
            .binary => |b| {
                if (try @import("expr_chain_cmp.zig").tryLowerChainedCompare(self, node, false)) {
                    return;
                }
                if (try @import("expr_idiom_cmp.zig").tryLowerBinaryIdiom(self, node)) {
                    return;
                }
                if (try @import("expr_idiom_bit.zig").tryLowerBitwiseIdiom(self, node)) {
                    return;
                }
                if (std.mem.eql(u8, b.op, "*")) {
                    if (try @import("expr_idiom_lowering.zig").tryLowerMultidimList(self, node)) {
                        return;
                    }
                }
                if (std.mem.eql(u8, b.op, "and")) {
                    self.label_counter += 1;
                    const lid = self.label_counter;
                    try self.emit("(blk_{d}: {{ const _sc_{d} = ", .{ lid, lid });
                    try self.transpileExpr(b.left);
                    try self.emit("; break :blk_{d} if (_sundapy_bool(_sc_{d})) ", .{ lid, lid });
                    try helper.emitPropagateOpen(self);
                    try self.emit("_sundapy_as_dyn(", .{});
                    try self.transpileExpr(b.right);
                    try self.emit(")", .{});
                    try helper.emitPropagateClose(self);
                    try self.emit(" else ", .{});
                    try helper.emitPropagateOpen(self);
                    try self.emit("_sundapy_as_dyn(_sc_{d})", .{lid});
                    try helper.emitPropagateClose(self);
                    try self.emit("; }})", .{});
                } else if (std.mem.eql(u8, b.op, "or")) {
                    self.label_counter += 1;
                    const lid = self.label_counter;
                    try self.emit("(blk_{d}: {{ const _sc_{d} = ", .{ lid, lid });
                    try self.transpileExpr(b.left);
                    try self.emit("; break :blk_{d} if (_sundapy_bool(_sc_{d})) ", .{ lid, lid });
                    try helper.emitPropagateOpen(self);
                    try self.emit("_sundapy_as_dyn(_sc_{d})", .{lid});
                    try helper.emitPropagateClose(self);
                    try self.emit(" else ", .{});
                    try helper.emitPropagateOpen(self);
                    try self.emit("_sundapy_as_dyn(", .{});
                    try self.transpileExpr(b.right);
                    try self.emit(")", .{});
                    try helper.emitPropagateClose(self);
                    try self.emit("; }})", .{});
                } else if (std.mem.eql(u8, b.op, "in")) {
                    try helper.emitPropagateOpen(self);
                    try self.emit("_sundapy_binop(\"contains\", ", .{});
                    try self.transpileExpr(b.right);
                    try self.emit(", ", .{});
                    try self.transpileExpr(b.left);
                    try self.emit(")", .{});
                    try helper.emitPropagateClose(self);
                } else if (std.mem.eql(u8, b.op, "not_in") or std.mem.eql(u8, b.op, "not in")) {
                    try helper.emitPropagateOpen(self);
                    try self.emit("_sundapy_binop(\"notContains\", ", .{});
                    try self.transpileExpr(b.right);
                    try self.emit(", ", .{});
                    try self.transpileExpr(b.left);
                    try self.emit(")", .{});
                    try helper.emitPropagateClose(self);
                } else if (mapOpToMethod(b.op)) |m| {
                    try helper.emitPropagateOpen(self);
                    try self.emit("_sundapy_binop(\"{s}\", ", .{m});
                    try self.transpileExpr(b.left);
                    try self.emit(", ", .{});
                    try self.transpileExpr(b.right);
                    try self.emit(")", .{});
                    try helper.emitPropagateClose(self);
                } else {
                    try self.transpileExprStrict(node);
                }
            },
            .unary => |u| {
                if (try @import("expr_idiom_bit.zig").tryLowerBitUnary(self, node)) {
                    return;
                }
                if (std.mem.eql(u8, u.op, "~")) {
                    try self.emit("_sundapy_unary(\"bitNot\", ", .{});
                    try self.transpileExpr(u.right);
                    try self.emit(")", .{});
                } else if (std.mem.eql(u8, u.op, "not")) {
                    try self.emit("_sundapy_unary(\"logicNot\", ", .{});
                    try self.transpileExpr(u.right);
                    try self.emit(")", .{});
                } else if (std.mem.eql(u8, u.op, "-")) {
                    try self.emit("_sundapy_unary(\"neg\", ", .{});
                    try self.transpileExpr(u.right);
                    try self.emit(")", .{});
                } else if (std.mem.eql(u8, u.op, "+")) {
                    try self.emit("_sundapy_unary(\"pos\", ", .{});
                    try self.transpileExpr(u.right);
                    try self.emit(")", .{});
                } else if (std.mem.eql(u8, u.op, "*")) {
                    try self.emit("(", .{});
                    try self.transpileExpr(u.right);
                    try self.emit(")", .{});
                } else {
                    try self.emit("({s}(", .{u.op});
                    try self.transpileExpr(u.right);
                    try self.emit("))", .{});
                }
            },
            .getattr => |g| try @import("expr_access.zig").transpileGetattr(self, g),
            .safe_getattr => |g| try @import("expr_access.zig").transpileSafeGetattr(self, g),
            .coalesce_expr => |c| try @import("expr_access.zig").transpileCoalesceExpr(self, c),
            .yield_expr => |y| {
                if (self.yield_expr_aliases) |ymap| {
                    if (ymap.get(node)) |alias| {
                        try self.emit("{s}", .{alias});
                        return;
                    }
                }
                if (y.is_from) {
                    self.label_counter += 1;
                    const lid = self.label_counter;
                    try helper.emitPropagateOpen(self);
                    try self.emit("(blk_{d}: {{\n", .{lid});
                    try self.emit("    _has_yielded = true;\n", .{});
                    try self.emit("    var _subiter_{d} = ", .{lid});
                    if (y.value) |v| {
                        try self.transpileExpr(v);
                    } else {
                        try self.emit("Dynamic.initNone()", .{});
                    }
                    try self.emit(";\n", .{});
                    try self.emit("    var _subiter_idx_{d}: usize = 0;\n", .{lid});
                    try self.emit("    while (_subiter_idx_{d} < _subiter_{d}.len()) : (_subiter_idx_{d} += 1) {{\n", .{ lid, lid, lid });
                    try self.emit("        _yield_list.value.list_type.items.append(_sundapy_arena.alloc, _subiter_{d}.getItem(_subiter_idx_{d})) catch |_e| break :blk_{d} @as(anyerror!Dynamic, _e);\n", .{ lid, lid, lid });
                    try self.emit("    }}\n", .{});
                    try self.emit("    break :blk_{d} @as(anyerror!Dynamic, Dynamic.initNone());\n", .{lid});
                    try self.emit("}})", .{});
                    try helper.emitPropagateClose(self);
                } else {
                    self.label_counter += 1;
                    const lid = self.label_counter;
                    try helper.emitPropagateOpen(self);
                    try self.emit("(blk_{d}: {{\n", .{lid});
                    try self.emit("    _has_yielded = true;\n", .{});
                    try self.emit("    _yield_list.value.list_type.items.append(_sundapy_arena.alloc, ", .{});
                    if (y.value) |v| {
                        try self.transpileExpr(v);
                    } else {
                        try self.emit("Dynamic.initNone()", .{});
                    }
                    try self.emit(") catch |_e| break :blk_{d} @as(anyerror!Dynamic, _e);\n", .{lid});
                    try self.emit("    break :blk_{d} @as(anyerror!Dynamic, Dynamic.initNone());\n", .{lid});
                    try self.emit("}})", .{});
                    try helper.emitPropagateClose(self);
                }
            },
            else => try self.transpileExprStrict(node),
        }
    } else {
        try self.transpileExprStrict(node);
    }
}

pub const mapOpToMethod = @import("expr_op_map.zig").mapOpToMethod;
