const std = @import("std");
const ast = @import("../../core/ast.zig");
const Transpiler = @import("../transpiler.zig").Transpiler;
const mapType = @import("../transpiler.zig").Transpiler.mapType;

fn emitOptStrArg(self: *Transpiler, node: ?*ast.Node, default_lit: []const u8) !void {
    const n = node orelse return self.emit("{s}", .{default_lit});
    self.label_counter += 1;
    const id = self.label_counter;
    try self.emit("(_sp_{d}: {{ const _sv_{d} = Dynamic.fromAny(", .{ id, id });
    try self.transpileExpr(n);
    try self.emit("); break :_sp_{d} if (_sv_{d}.value == .str_type) _sv_{d}.value.str_type else {s}; }})", .{ id, id, id, default_lit });
}

pub fn transpileCall(self: *Transpiler, c: anytype, node: *ast.Node) !void {
    if (c.callee.* == .identifier and std.mem.eql(u8, c.callee.identifier.name, "print") and !self.isBuiltinShadowed("print")) {
        if (self.is_strict) {
            if (c.kwargs.items.len > 0) {
                try self.emit("_sundapy_strict_print_ex(.{{", .{});
            } else {
                try self.emit("_sundapy_strict_print(.{{", .{});
            }
            for (c.args.items, 0..) |arg, idx| {
                try self.transpileExprStrict(arg);
                if (idx < c.args.items.len - 1) try self.emit(", ", .{});
            }
            if (c.kwargs.items.len > 0) {
                var sep_n: ?*ast.Node = null;
                var end_n: ?*ast.Node = null;
                var flush_n: ?*ast.Node = null;
                for (c.kwargs.items) |kw| {
                    if (std.mem.eql(u8, kw.key, "sep")) sep_n = kw.value else if (std.mem.eql(u8, kw.key, "end")) end_n = kw.value else if (std.mem.eql(u8, kw.key, "flush")) flush_n = kw.value;
                }
                try self.emit("}}, ", .{});
                if (sep_n) |sn| try self.transpileExprStrict(sn) else try self.emit("\" \"", .{});
                try self.emit(", ", .{});
                if (end_n) |en| try self.transpileExprStrict(en) else try self.emit("\"\\n\"", .{});
                try self.emit(", ", .{});
                if (flush_n) |fn_n| try self.transpileExprStrict(fn_n) else try self.emit("false", .{});
                try self.emit(");\n", .{});
            } else {
                try self.emit("}});\n", .{});
            }
        } else if (c.kwargs.items.len > 0) {
            var sep_n: ?*ast.Node = null;
            var end_n: ?*ast.Node = null;
            var file_n: ?*ast.Node = null;
            var flush_n: ?*ast.Node = null;
            for (c.kwargs.items) |kw| {
                if (std.mem.eql(u8, kw.key, "sep")) sep_n = kw.value else if (std.mem.eql(u8, kw.key, "end")) end_n = kw.value else if (std.mem.eql(u8, kw.key, "file")) file_n = kw.value else if (std.mem.eql(u8, kw.key, "flush")) flush_n = kw.value;
            }
            try self.emit("if (comptime @hasDecl(dynamic, \"printEx\")) dynamic.printEx(.{{", .{});
            for (c.args.items, 0..) |arg, idx| {
                try self.transpileExpr(arg);
                if (idx < c.args.items.len - 1) try self.emit(", ", .{});
            }
            try self.emit("}}, ", .{});
            try emitOptStrArg(self, sep_n, "\" \"");
            try self.emit(", ", .{});
            try emitOptStrArg(self, end_n, "\"\\n\"");
            try self.emit(", ", .{});
            if (file_n) |fin| { try self.emit("Dynamic.fromAny(", .{}); try self.transpileExpr(fin); try self.emit(")", .{}); } else try self.emit("Dynamic.initNone()", .{});
            try self.emit(", ", .{});
            if (flush_n) |fn_n| { try self.emit("Dynamic.fromAny(", .{}); try self.transpileExpr(fn_n); try self.emit(").toBool()", .{}); } else try self.emit("false", .{});
            try self.emit(") else dynamic.print(.{{", .{});
            for (c.args.items, 0..) |arg, idx| {
                try self.transpileExpr(arg);
                if (idx < c.args.items.len - 1) try self.emit(", ", .{});
            }
            try self.emit("}});\n", .{});
        } else {
            try self.emit("dynamic.print(.{{", .{});
            for (c.args.items, 0..) |arg, idx| {
                try self.transpileExpr(arg);
                if (idx < c.args.items.len - 1) try self.emit(", ", .{});
            }
            try self.emit("}});\n", .{});
        }
    } else {
        try self.emit("_ = ", .{});
        if (self.is_strict) try self.transpileExprStrict(node) else try self.transpileExpr(node);
        try self.emit(";\n", .{});
    }
}

pub fn transpileMethodCall(self: *Transpiler, node: *ast.Node) !void {
    try self.emit("_ = ", .{});
    if (self.is_strict) try self.transpileExprStrict(node) else try self.transpileExpr(node);
    try self.emit(";\n", .{});
}

pub fn transpileReturn(self: *Transpiler, r: anytype) !void {
    if (self.in_gen_sm) {
        try self.emit("return error.StopIteration;\n", .{});
        return;
    }
    if (r.value) |v| {
        try self.emit("return ", .{});
        if (self.is_strict) {
            try self.transpileExprStrict(v);
        } else {
            try self.emit("dynamic.Dynamic.fromAny(", .{});
            try self.transpileExpr(v);
            try self.emit(")", .{});
        }
        try self.emit(";\n", .{});
    } else {
        if (!self.is_strict) {
            if (self.current_func_has_yield) {
                try self.emit("if (_has_yielded) return _yield_list else return Dynamic{{ .value = .none_type }};\n", .{});
            } else {
                try self.emit("return Dynamic{{ .value = .none_type }};\n", .{});
            }
        } else {
            try self.emit("return;\n", .{});
        }
    }
}

pub fn transpileRaise(self: *Transpiler, r: anytype) !void {
    const helper = @import("../driver_helper.zig");
    if (r.from_exc) |fe| {
        try self.emit("dynamic.last_exception_cause = ", .{});
        try helper.emitPropagateOpen(self);
        try self.emit("_sundapy_as_dyn(", .{});
        try self.transpileExpr(fe);
        try self.emit(")", .{});
        try helper.emitPropagateClose(self);
        try self.emit(";\n", .{});
        try self.emitIndent();
    }
    try self.emit("var _raise = true; _ = &_raise;\n", .{});
    try self.emitIndent();
    try self.emit("if (_raise) {{\n", .{});
    self.indent_level += 1;
    if (r.value == null) {
        if (self.current_except_err) |eid| {
            if (!self.is_strict) {
                try self.emitIndent();
                try self.emit("if (!_act_{d}.isNone()) Dynamic.setActiveException(_act_{d});\n", .{ eid, eid });
            }
            try self.emitIndent();
            if (self.try_depth > 0) {
                try self.emit("break :try_blk_{d} _err_{d};\n", .{ self.try_depth, eid });
            } else {
                try self.emit("return _err_{d};\n", .{eid});
            }
        } else {
            try self.emitIndent();
            if (self.try_depth > 0) {
                try self.emit("break :try_blk_{d} error.RuntimeError;\n", .{self.try_depth});
            } else {
                try self.emit("return error.RuntimeError;\n", .{});
            }
        }
        self.indent_level -= 1;
        try self.emitIndent();
        try self.emit("}}\n", .{});
        return;
    }

    const v = r.value.?;
    const is_ident_mod = @import("../expr/expr_ident.zig");
    const simple_strict = self.is_strict and ((v.* == .identifier and is_ident_mod.isBuiltinExceptionName(v.identifier.name)) or
        (v.* == .call and v.call.callee.* == .identifier and v.call.args.items.len == 0 and
            !std.mem.eql(u8, v.call.callee.identifier.name, "ExceptionGroup") and
            !std.mem.eql(u8, v.call.callee.identifier.name, "BaseExceptionGroup")));

    if (simple_strict) {
        const err_name = if (v.* == .identifier) v.identifier.name else v.call.callee.identifier.name;
        const esc_err = try self.escapeKeyword(err_name);
        defer self.allocator.free(esc_err);
        try self.emitIndent();
        if (self.try_depth > 0) try self.emit("break :try_blk_{d} error.{s};\n", .{ self.try_depth, esc_err }) else try self.emit("return error.{s};\n", .{esc_err});
    } else if (v.* == .string) {
        try self.emitIndent();
        try self.emit("Dynamic.setActiveException(Dynamic.makeException(_sundapy_arena.alloc, \"Exception\", &[_]Dynamic{{", .{});
        try self.transpileExpr(v);
        try self.emit("}}));\n", .{});
        try self.emitIndent();
        if (self.try_depth > 0) try self.emit("break :try_blk_{d} error.Exception;\n", .{self.try_depth}) else try self.emit("return error.Exception;\n", .{});
    } else if (v.* == .identifier and is_ident_mod.isBuiltinExceptionName(v.identifier.name) and !self.escape_analyzer.variables.contains(v.identifier.name) and !self.scoped_aliases.contains(v.identifier.name) and !self.classes.contains(v.identifier.name)) {
        const esc_err = try self.escapeKeyword(v.identifier.name);
        defer self.allocator.free(esc_err);
        try self.emitIndent();
        try self.emit("Dynamic.setActiveException(Dynamic.makeException(_sundapy_arena.alloc, \"{s}\", &.{{}}));\n", .{v.identifier.name});
        try self.emitIndent();
        if (self.try_depth > 0) try self.emit("break :try_blk_{d} error.{s};\n", .{ self.try_depth, esc_err }) else try self.emit("return error.{s};\n", .{esc_err});
    } else if (v.* == .call and v.call.callee.* == .identifier and !std.mem.eql(u8, v.call.callee.identifier.name, "ExceptionGroup") and !std.mem.eql(u8, v.call.callee.identifier.name, "BaseExceptionGroup")) {
        const cname = v.call.callee.identifier.name;
        const esc_err = try self.escapeKeyword(cname);
        defer self.allocator.free(esc_err);
        try self.emitIndent();
        try self.emit("Dynamic.setActiveException(", .{});
        try helper.emitPropagateOpen(self);
        try self.emit("_sundapy_as_dyn(", .{});
        try self.transpileExpr(v);
        try self.emit(")", .{});
        try helper.emitPropagateClose(self);
        try self.emit(");\n", .{});
        try self.emitIndent();
        if (self.try_depth > 0) try self.emit("break :try_blk_{d} error.{s};\n", .{ self.try_depth, esc_err }) else try self.emit("return error.{s};\n", .{esc_err});
    } else {
        self.label_counter += 1;
        const lid = self.label_counter;
        const rv_name = try std.fmt.allocPrint(self.allocator, "_re_{d}", .{lid});
        defer self.allocator.free(rv_name);
        try self.emitIndent();
        try self.emit("const _rr_{d} = ", .{lid});
        try helper.emitPropagateOpen(self);
        try self.emit("_sundapy_as_dyn(", .{});
        try self.transpileExpr(v);
        try self.emit(")", .{});
        try helper.emitPropagateClose(self);
        try self.emit(";\n", .{});
        try self.emitIndent();
        try self.emit("const {s} = if (_rr_{d}.value == .str_type) Dynamic.makeException(_sundapy_arena.alloc, _rr_{d}.value.str_type, &.{{}}) else _rr_{d};\n", .{ rv_name, lid, lid, lid });
        try self.emitIndent();
        try self.emit("Dynamic.setActiveException({s});\n", .{rv_name});
        try self.emitIndent();
        if (self.try_depth > 0) try self.emit("break :try_blk_{d} ", .{self.try_depth}) else try self.emit("return ", .{});
        try @import("stmt_try_group.zig").emitDynExcToZigError(self, rv_name);
        try self.emit(";\n", .{});
    }
    self.indent_level -= 1;
    try self.emitIndent();
    try self.emit("}}\n", .{});
}

pub fn transpileYield(self: *Transpiler, yield_node: anytype) anyerror!void {
    if (yield_node.is_from) {
        self.label_counter += 1;
        const lid = self.label_counter;
        try self.emit("_has_yielded = true;\n", .{});
        try self.emitIndent();
        try self.emit("var _subiter_{d} = ", .{lid});
        if (yield_node.value) |v| {
            try self.transpileExpr(v);
        } else {
            try self.emit("Dynamic.initNone()", .{});
        }
        try self.emit(";\n", .{});
        try self.emitIndent();
        try self.emit("var _subiter_idx_{d}: usize = 0;\n", .{lid});
        try self.emitIndent();
        try self.emit("while (_subiter_idx_{d} < _subiter_{d}.len()) : (_subiter_idx_{d} += 1) {{\n", .{ lid, lid, lid });
        self.indent_level += 1;
        try self.emitIndent();
        if (!self.in_defer and self.try_depth == 0) try self.emit("try ", .{});
        try self.emit("_yield_list.value.list_type.items.append(_sundapy_arena.alloc, _subiter_{d}.getItem(_subiter_idx_{d}))", .{ lid, lid });
        if (self.in_defer) try self.emit(" catch {{}};\n", .{}) else if (self.try_depth > 0) try self.emit(" catch |_e_y| break :try_blk_{d} _e_y;\n", .{self.try_depth}) else try self.emit(";\n", .{});
        self.indent_level -= 1;
        try self.emitIndent();
        try self.emit("}}\n", .{});
    } else {
        try self.emit("_has_yielded = true;\n", .{});
        try self.emitIndent();
        if (!self.in_defer and self.try_depth == 0) try self.emit("try ", .{});
        try self.emit("_yield_list.value.list_type.items.append(_sundapy_arena.alloc, ", .{});
        if (yield_node.value) |v| {
            try self.transpileExpr(v);
        } else {
            try self.emit("Dynamic.initNone()", .{});
        }
        try self.emit(")", .{});
        if (self.in_defer) try self.emit(" catch {{}};\n", .{}) else if (self.try_depth > 0) try self.emit(" catch |_e_y| break :try_blk_{d} _e_y;\n", .{self.try_depth}) else try self.emit(";\n", .{});
    }
}

pub fn transpileDel(self: *Transpiler, d: anytype) !void {
    switch (d.target.*) {
        .subscript => |s| {
            self.label_counter += 1;
            const lid = self.label_counter;
            const can_addr = s.target.* == .identifier;
            if (!can_addr) {
                try self.emit("{{ var _del_tgt_{d} = ", .{lid});
                try self.transpileExpr(s.target);
                try self.emit("; ", .{});
            }
            if (!self.in_defer and self.try_depth == 0) try self.emit("try ", .{});
            try self.emit("_sundapy_delitem(", .{});
            if (can_addr) {
                try self.emit("&(", .{});
                try self.transpileExpr(s.target);
                try self.emit(")", .{});
            } else {
                try self.emit("&_del_tgt_{d}", .{lid});
            }
            try self.emit(", ", .{});
            try self.transpileExpr(s.index);
            try self.emit(")", .{});
            if (self.in_defer) {
                try self.emit(" catch {{}}", .{});
            } else if (self.try_depth > 0) {
                self.label_counter += 1;
                try self.emit(" catch |_err_{d}| break :try_blk_{d} _err_{d}", .{ self.label_counter, self.try_depth, self.label_counter });
            }
            if (can_addr) try self.emit(";\n", .{}) else try self.emit("; }}\n", .{});
        },
        .identifier => |id| {
            const raw_name = self.scoped_aliases.get(id.name) orelse id.name;
            const name = try self.escapeKeyword(raw_name);
            defer self.allocator.free(name);
            var is_stack_primitive = false;
            if (self.escape_analyzer.variables.get(id.name)) |v_info| {
                if (v_info.class == .stack and v_info.is_primitive) {
                    is_stack_primitive = true;
                }
            }
            if (is_stack_primitive or self.is_strict) {
                try self.emit("if (comptime !@typeInfo(@TypeOf(&{s})).pointer.attrs.@\"const\") {s} = undefined;\n", .{ name, name });
            } else {
                const bare = @import("../driver_helper.zig").bareIdent(name);
                try self.emit("if (comptime @hasDecl(@This(), \"{s}_dyn\") and @TypeOf(@field(@This(), \"{s}_dyn\")) == Dynamic) @field(@This(), \"{s}_dyn\") = Dynamic.initNone();\n", .{ bare, bare, bare });
                try self.emitIndent();
                try self.emit("if (comptime !@typeInfo(@TypeOf(&{s})).pointer.attrs.@\"const\") {{ if (comptime @TypeOf({s}) == Dynamic) {s} = Dynamic.initNone() else {s} = undefined; }}\n", .{ name, name, name, name });
            }
        },
        .getattr => |g| {
            try self.emit("if (comptime @TypeOf(", .{});
            try self.transpileExpr(g.target);
            try self.emit(") == dynamic.Dynamic) {{\n", .{});
            try self.emit("    _ = (", .{});
            try self.transpileExpr(g.target);
            try self.emit(").setAbiAttribute(\"{s}\", Dynamic.initNone());\n", .{g.attr});
            try self.emit("}} else {{\n", .{});
            try self.emit("    (", .{});
            try self.transpileExpr(g.target);
            try self.emit(").{s} = Dynamic.initNone();\n", .{g.attr});
            try self.emit("}}\n", .{});
        },
        else => {
            try self.emit("// Unhandled del target\n", .{});
        },
    }
}

pub fn transpileSetattr(self: *Transpiler, s: anytype) anyerror!void {
    const helper = @import("../driver_helper.zig");
    const ident_expr = @import("../expr/expr_ident.zig");
    if (s.target.* == .identifier and helper.isModOrAlias(self, s.target.identifier.name)) {
        const esc_attr = try self.escapeKeyword(s.attr);
        defer self.allocator.free(esc_attr);
        try self.transpileExprStrict(s.target);
        try self.emit(".{s} = ", .{esc_attr});
        if (self.is_strict) try self.transpileExprStrict(s.value) else try self.transpileExpr(s.value);
        try self.emit(";\n", .{});
        return;
    }
    self.label_counter += 1;
    const lid = self.label_counter;
    try self.emit("{{\n", .{});
    try self.emitIndent();
    try self.emit("    const _set_val_{d} = ", .{lid});
    if (self.is_strict) try self.transpileExprStrict(s.value) else try self.transpileExpr(s.value);
    try self.emit(";\n", .{});
    const is_ident_lval = s.target.* == .identifier and !ident_expr.isBuiltinTypeName(s.target.identifier.name) and !ident_expr.isBuiltinExceptionName(s.target.identifier.name);
    const can_addr = is_ident_lval or (self.is_strict and s.target.* == .getattr);
    if (!can_addr) {
        try self.emitIndent();
        try self.emit("    var _set_tgt_{d} = ", .{lid});
        if (self.is_strict) try self.transpileExprStrict(s.target) else try self.transpileExpr(s.target);
        try self.emit(";\n", .{});
    }
    const fn_name = if (self.is_strict) "_sundapy_strict_setattr" else "_sundapy_setattr";
    try self.emitIndent();
    try self.emit("    ", .{});
    if (!self.in_defer and self.try_depth == 0) try self.emit("try ", .{});
    try self.emit("{s}(", .{fn_name});
    if (is_ident_lval) {
        try self.emit("&", .{});
        if (self.scoped_aliases.get(s.target.identifier.name)) |alias| {
            try self.emit("{s}", .{alias});
        } else {
            const esc_id = try self.escapeKeyword(s.target.identifier.name);
            defer self.allocator.free(esc_id);
            try self.emit("{s}", .{esc_id});
        }
    } else if (can_addr) {
        try self.emit("&(", .{});
        try self.transpileExprStrict(s.target);
        try self.emit(")", .{});
    } else {
        try self.emit("&_set_tgt_{d}", .{lid});
    }
    try self.emit(", \"{s}\", _set_val_{d})", .{ s.attr, lid });
    if (self.in_defer) {
        try self.emit(" catch {{}};\n", .{});
    } else if (self.try_depth > 0) {
        self.label_counter += 1;
        try self.emit(" catch |_err_{d}| break :try_blk_{d} _err_{d};\n", .{ self.label_counter, self.try_depth, self.label_counter });
    } else {
        try self.emit(";\n", .{});
    }
    try self.emitIndent();
    try self.emit("}}\n", .{});
}
