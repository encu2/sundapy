const std = @import("std");
const ast = @import("../../core/ast.zig");
const Transpiler = @import("../transpiler.zig").Transpiler;
const helper = @import("../driver_helper.zig");
const strict_bin = @import("expr_strict_binary.zig");

pub fn transpileExprStrict(self: *Transpiler, node: *ast.Node) anyerror!void {
    switch (node.*) {
        .number => |n| try self.emit("{d}", .{n}),
        .integer => |i| try self.emit("{s}", .{i}),
        .float => |f| try self.emit("{s}", .{f}),
        .string, .bytes_lit => |s| {
            const escaped = try @import("expr_string_tools.zig").escapeDoubleQuotesForZig(self.allocator, s);
            try self.emit("\"{s}\"", .{escaped});
        },
        .none => try self.emit("null", .{}),
        .ellipsis => try self.emit("{{}}", .{}),
        .identifier => |i| {
            if (std.mem.eql(u8, i.name, "True")) {
                try self.emit("true", .{});
            } else if (std.mem.eql(u8, i.name, "False")) {
                try self.emit("false", .{});
            } else if (std.mem.eql(u8, i.name, "None")) {
                try self.emit("null", .{});
            } else if (std.mem.eql(u8, i.name, "Ellipsis")) {
                try self.emit("{{}}", .{});
            } else if (std.mem.eql(u8, i.name, "NotImplemented")) {
                try self.emit("{{}}", .{});
            } else if (self.scoped_aliases.get(i.name)) |alias| {
                try self.emit("{s}", .{alias});
                return;
            } else if (self.uses_annotations and std.mem.eql(u8, i.name, "__annotations__") and !self.isBuiltinShadowed("__annotations__")) {
                try self.emit("_sundapy_mod.__sundapy_mod_annotations()", .{});
            } else if (std.mem.eql(u8, i.name, "__name__")) {
                try self.emit("__name__", .{});
            } else {
                const escaped = try self.escapeKeyword(i.name);
                defer self.allocator.free(escaped);
                try self.emit("{s}", .{escaped});
            }
        },
        .unary => |u| {
            if (try @import("expr_idiom_bit.zig").tryLowerBitUnary(self, node)) {
                return;
            }
            if (self.is_strict and self.classes.count() > 0 and !strict_bin.isStrictLiteral(u.right) and
                @import("expr_strict_types.zig").inferStrictPrimType(self, u.right) == null and
                (std.mem.eql(u8, u.op, "-") or std.mem.eql(u8, u.op, "+") or std.mem.eql(u8, u.op, "~") or std.mem.eql(u8, u.op, "not")))
            {
                self.label_counter += 1;
                const lid = self.label_counter;
                try self.emit("(blk_{d}: {{ const _ur_{d} = _sundapy_strict_unary(\"{s}\", ", .{ lid, lid, u.op });
                try self.transpileExprStrict(u.right);
                try emitStrictUnwrapTail(self, "_ur", lid);
            } else if (std.mem.eql(u8, u.op, "not")) {
                try self.emit("!", .{});
                if (u.right.* == .unary) try self.emit("(", .{});
                try self.transpileExprStrict(u.right);
                if (u.right.* == .unary) try self.emit(")", .{});
            } else if (std.mem.eql(u8, u.op, "+")) {
                try self.transpileExprStrict(u.right);
            } else if (std.mem.eql(u8, u.op, "~") and
                @import("expr_strict_types.zig").inferStrictPrimType(self, u.right) != null and
                std.mem.eql(u8, @import("expr_strict_types.zig").inferStrictPrimType(self, u.right).?, "comptime_int"))
            {
                try self.emit("~@as(i64, ", .{});
                try self.transpileExprStrict(u.right);
                try self.emit(")", .{});
            } else {
                try self.emit("{s}", .{u.op});
                if (u.right.* == .unary) try self.emit("(", .{});
                try self.transpileExprStrict(u.right);
                if (u.right.* == .unary) try self.emit(")", .{});
            }
        },
        .starred => |s| {
            try self.transpileExprStrict(s.value);
        },
        .binary => |b| try strict_bin.transpileStrictBinary(self, node, b),
        .list_expr => |l| {
            try self.emit(".{{", .{});
            for (l.items.items, 0..) |item, idx| {
                try self.transpileExprStrict(item);
                if (idx < l.items.items.len - 1) try self.emit(", ", .{});
            }
            try self.emit("}}", .{});
        },
        .tuple_expr => |t| {
            if (self.is_strict) {
                try self.emit(".{{", .{});
                for (t.items.items, 0..) |item, idx| {
                    try self.transpileExprStrict(item);
                    if (idx < t.items.items.len - 1) try self.emit(", ", .{});
                }
                try self.emit("}}", .{});
            } else {
                self.label_counter += 1;
                const lid = self.label_counter;
                try helper.emitPropagateOpen(self);
                try self.emit("(blk_{d}: {{\n", .{lid});
                try self.emit("    const _t_{d} = _sundapy_arena.alloc.alloc(Dynamic, {d}) catch |_e| break :blk_{d} @as(anyerror!Dynamic, _e);\n", .{ lid, t.items.items.len, lid });
                try self.emit("    errdefer _sundapy_arena.alloc.free(_t_{d});\n", .{lid});
                for (t.items.items, 0..) |item, i| {
                    try self.emit("    _t_{d}[{d}] = dynamic.Dynamic.fromAny(", .{ lid, i });
                    try self.transpileExpr(item);
                    try self.emit(");\n", .{});
                }
                try self.emit("    break :blk_{d} @as(anyerror!Dynamic, Dynamic{{ .value = .{{ .tuple_type = .{{ .items = _t_{d}, .allocator = _sundapy_arena.alloc }} }} }});\n", .{ lid, lid });
                try self.emit("}})", .{});
                try helper.emitPropagateClose(self);
            }
        },
        .list_comp => {
            if (try @import("expr_idiom_lowering.zig").tryLowerMultidimListStrict(self, node)) {
                return;
            }
            try self.emit("@compileError(\"List comprehensions are dynamic by nature and not yet supported in #strict mode without an allocator.\")", .{});
        },
        .dict_comp, .set_comp => {
            try self.emit("@compileError(\"Dict/set comprehensions are not supported in #strict mode without Dynamic.\")", .{});
        },
        .dict_expr => |d| {
            try self.emit(".{{ ", .{});
            if (d.values.items.len < d.keys.items.len) {
                for (d.keys.items, 0..) |k, i| {
                    try self.transpileExprStrict(k);
                    if (i < d.keys.items.len - 1) try self.emit(", ", .{});
                }
            } else {
                for (d.keys.items, 0..) |k, i| {
                    if (k.* == .string) {
                        try self.emit(".{s} = ", .{k.string});
                    } else {
                        try self.emit(".unknown_key = ", .{});
                    }
                    try self.transpileExprStrict(d.values.items[i]);
                    if (i < d.keys.items.len - 1) try self.emit(", ", .{});
                }
            }
            try self.emit(" }}", .{});
        },
        .ternary_expr => |t| {
            const st = @import("expr_strict_types.zig");
            const cast_ty: ?[]const u8 = if (self.is_strict) blk: {
                const tt = st.inferStrictPrimType(self, t.true_expr) orelse break :blk null;
                const ft = st.inferStrictPrimType(self, t.false_expr) orelse break :blk null;
                if (std.mem.eql(u8, tt, "comptime_int") and std.mem.eql(u8, ft, "comptime_int")) break :blk "i64";
                if (std.mem.eql(u8, tt, "comptime_float") and std.mem.eql(u8, ft, "comptime_float")) break :blk "f64";
                break :blk null;
            } else null;
            try self.emit("(if (", .{});
            try self.transpileExprStrict(t.condition);
            try self.emit(") ", .{});
            if (cast_ty) |ct| try self.emit("@as({s}, ", .{ct});
            try self.transpileExprStrict(t.true_expr);
            if (cast_ty != null) try self.emit(")", .{});
            try self.emit(" else ", .{});
            if (cast_ty) |ct| try self.emit("@as({s}, ", .{ct});
            try self.transpileExprStrict(t.false_expr);
            if (cast_ty != null) try self.emit(")", .{});
            try self.emit(")", .{});
        },
        .call => |c| {
            try @import("expr_strict_call.zig").transpileStrictCall(self, c);
        },
        .method_call => |m| {
            try @import("expr_strict_method.zig").transpileStrictMethodCall(self, m);
        },
        .subscript => |s| {
            if (self.is_strict) {
                self.label_counter += 1;
                const lid = self.label_counter;
                if (s.index.* == .integer) {
                    try self.emit("(blk_{d}: {{ const _it_{d} = ", .{ lid, lid });
                    try self.transpileExprStrict(s.target);
                    try self.emit("; if (comptime @typeInfo(@TypeOf(_it_{d})) == .@\"struct\" and @typeInfo(@TypeOf(_it_{d})).@\"struct\".is_tuple) break :blk_{d} _it_{d}[{s}]; const _ir_{d} = _sundapy_strict_index(_it_{d}, {s}", .{ lid, lid, lid, lid, s.index.integer, lid, lid, s.index.integer });
                    try emitStrictUnwrapTail(self, "_ir", lid);
                } else {
                    try self.emit("(blk_{d}: {{ const _ir_{d} = _sundapy_strict_index(", .{ lid, lid });
                    try self.transpileExprStrict(s.target);
                    try self.emit(", ", .{});
                    try self.transpileExprStrict(s.index);
                    try emitStrictUnwrapTail(self, "_ir", lid);
                }
            } else {
                if (self.in_defer or self.try_depth > 0) try self.emit("(_sundapy_getitem(", .{}) else try self.emit("(try _sundapy_getitem(", .{});
                try self.transpileExpr(s.target);
                try self.emit(", ", .{});
                try self.transpileExpr(s.index);
                try emitDynamicCallClose(self);
            }
        },
        .slice => |s| {
            if (self.is_strict and s.target.* != .dummy_expr and s.step == null) {
                self.label_counter += 1;
                const lid = self.label_counter;
                try self.emit("(blk_{d}: {{ const _sr_{d} = _sundapy_strict_slice(", .{ lid, lid });
                try self.transpileExprStrict(s.target);
                try self.emit(", ", .{});
                if (s.start) |n| try self.transpileExprStrict(n) else try self.emit("null", .{});
                try self.emit(", ", .{});
                if (s.stop) |n| try self.transpileExprStrict(n) else try self.emit("null", .{});
                try emitStrictUnwrapTail(self, "_sr", lid);
                return;
            }
            if (s.target.* == .dummy_expr) {
                try self.emit("dynamic.Dynamic.initSlice(", .{});
                if (s.start) |n| {
                    try self.transpileExpr(n);
                } else {
                    try self.emit("Dynamic.initNone()", .{});
                }
                try self.emit(", ", .{});
                if (s.stop) |n| {
                    try self.transpileExpr(n);
                } else {
                    try self.emit("Dynamic.initNone()", .{});
                }
                try self.emit(", ", .{});
                if (s.step) |n| {
                    try self.transpileExpr(n);
                } else {
                    try self.emit("Dynamic.initNone()", .{});
                }
                try self.emit(")", .{});
                return;
            }
            if (self.in_defer or self.try_depth > 0) try self.emit("((", .{}) else try self.emit("(try (", .{});
            try self.transpileExpr(s.target);
            try self.emit(").getDynamicSlice(", .{});
            if (s.start) |n| {
                try self.transpileExpr(n);
            } else {
                try self.emit("Dynamic.initNone()", .{});
            }
            try self.emit(", ", .{});
            if (s.stop) |n| {
                try self.transpileExpr(n);
            } else {
                try self.emit("Dynamic.initNone()", .{});
            }
            try self.emit(", ", .{});
            if (s.step) |n| {
                try self.transpileExpr(n);
            } else {
                try self.emit("Dynamic.initNone()", .{});
            }
            try emitDynamicCallClose(self);
        },
        .getattr => |g| {
            if (self.uses_annotations and try @import("../stmt/stmt_annotations.zig").emitAttrAnnotation(self, g, false)) return;
            if (try @import("expr_math_intrinsics.zig").tryLowerMathAttr(self, g)) return;
            const is_mod = g.target.* == .identifier and helper.isModOrAlias(self, g.target.identifier.name);
            if (self.is_strict and self.has_properties and !is_mod) {
                self.label_counter += 1;
                const lid = self.label_counter;
                try self.emit("(blk_{d}: {{ const _pr_{d} = _sundapy_strict_getattr(", .{ lid, lid });
                try self.transpileExprStrict(g.target);
                try self.emit(", \"{s}\"", .{g.attr});
                try emitStrictUnwrapTail(self, "_pr", lid);
                return;
            }
            const esc_attr = try self.escapeKeyword(g.attr);
            defer self.allocator.free(esc_attr);
            try self.transpileExprStrict(g.target);
            try self.emit(".{s}", .{esc_attr});
        },
        .assign_expr => |a| {
            self.label_counter += 1;
            const lid = self.label_counter;
            try self.emit("(blk_{d}: {{\n", .{lid});
            if (!self.is_strict) {
                try self.emit("    const _res_{d} = dynamic.Dynamic.fromAny(", .{lid});
                try self.transpileExpr(a.value);
                try self.emit(");\n", .{});
            } else {
                try self.emit("    const _res_{d} = ", .{lid});
                try self.transpileExprStrict(a.value);
                try self.emit(";\n", .{});
            }
            if (a.target.* == .identifier) {
                const raw_t = self.scoped_aliases.get(a.target.identifier.name) orelse a.target.identifier.name;
                const esc = try self.escapeKeyword(raw_t);
                defer self.allocator.free(esc);
                try self.emit("    {s} = _res_{d};\n", .{ esc, lid });
            } else {
                try self.emit("    ", .{});
                if (!self.is_strict) try self.transpileExpr(a.target) else try self.transpileExprStrict(a.target);
                try self.emit(" = _res_{d};\n", .{lid});
            }
            try self.emit("    break :blk_{d} _res_{d};\n", .{ lid, lid });
            try self.emit("}})", .{});
        },
        .safe_getattr => |g| {
            try self.emit("(if (", .{});
            try self.transpileExprStrict(g.target);
            try self.emit(") |_v| _v.{s} else null)", .{g.attr});
        },
        .coalesce_expr => |c| {
            try self.emit("((", .{});
            try self.transpileExprStrict(c.left);
            try self.emit(") orelse (", .{});
            try self.transpileExprStrict(c.right);
            try self.emit("))", .{});
        },
        .dstring => |d| {
            const dedented = try @import("expr_string_tools.zig").dedentString(self.allocator, d.value);
            const escaped = try @import("expr_string_tools.zig").escapeForZig(self.allocator, dedented);
            try self.emit("\"{s}\"", .{escaped});
        },
        .fstring => |f| try @import("expr_fstring.zig").transpileFString(self, f, true),
        .tstring => |t| try @import("expr_tstring.zig").transpileTString(self, t, true),
        .lambda_expr => |l| try @import("expr_lambda.zig").transpileLambda(self, l),
        .dummy_expr => try self.emit("dynamic.Dynamic.initNone()", .{}),
        .yield_expr => blk: {
            if (self.yield_expr_aliases) |ymap| {
                if (ymap.get(node)) |alias| {
                    try self.emit("{s}", .{alias});
                    break :blk;
                }
            }
            try self.emit("dynamic.Dynamic.initNone()", .{});
        },
        else => try self.emit("/* unhandled expr */", .{}),
    }
}

pub fn emitStrictUnwrapTail(self: *Transpiler, name_prefix: []const u8, lid: usize) !void {
    if (self.in_defer) {
        try self.emit("); break :blk_{d} if (comptime @typeInfo(@TypeOf({s}_{d})) == .error_union) ({s}_{d} catch std.mem.zeroes(@typeInfo(@TypeOf({s}_{d})).error_union.payload)) else {s}_{d}; }})", .{ lid, name_prefix, lid, name_prefix, lid, name_prefix, lid, name_prefix, lid });
    } else if (self.try_depth > 0) {
        self.label_counter += 1;
        const eid = self.label_counter;
        try self.emit("); break :blk_{d} if (comptime @typeInfo(@TypeOf({s}_{d})) == .error_union) ({s}_{d} catch |err_{d}| break :try_blk_{d} err_{d}) else {s}_{d}; }})", .{ lid, name_prefix, lid, name_prefix, lid, eid, self.try_depth, eid, name_prefix, lid });
    } else {
        try self.emit("); break :blk_{d} if (comptime @typeInfo(@TypeOf({s}_{d})) == .error_union) try {s}_{d} else {s}_{d}; }})", .{ lid, name_prefix, lid, name_prefix, lid, name_prefix, lid });
    }
}

fn emitDynamicCallClose(self: *Transpiler) !void {
    try self.emit(")", .{});
    if (self.in_defer) {
        try self.emit(" catch Dynamic.initNone())", .{});
    } else if (self.try_depth > 0) {
        self.label_counter += 1;
        try self.emit(" catch |err_{d}| break :try_blk_{d} err_{d})", .{ self.label_counter, self.try_depth, self.label_counter });
    } else {
        try self.emit(")", .{});
    }
}

