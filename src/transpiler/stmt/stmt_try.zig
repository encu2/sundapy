const std = @import("std");
const ast = @import("../../core/ast.zig");
const Transpiler = @import("../transpiler.zig").Transpiler;

pub fn validateFinallyNoExit(stmts: []const *ast.Node, in_loop: bool) anyerror!void {
    for (stmts) |s| {
        switch (s.*) {
            .return_stmt => {
                std.debug.print("SyntaxError: 'return' is not allowed to exit a 'finally' block (PEP 765)\n", .{});
                return error.FinallyControlFlowExit;
            },
            .break_stmt => if (!in_loop) {
                std.debug.print("SyntaxError: 'break' is not allowed to exit a 'finally' block (PEP 765)\n", .{});
                return error.FinallyControlFlowExit;
            },
            .continue_stmt => if (!in_loop) {
                std.debug.print("SyntaxError: 'continue' is not allowed to exit a 'finally' block (PEP 765)\n", .{});
                return error.FinallyControlFlowExit;
            },
            .if_stmt => |ifs| {
                try validateFinallyNoExit(ifs.then_branch.items, in_loop);
                for (ifs.elifs.items) |eb| try validateFinallyNoExit(eb.then_branch.items, in_loop);
                if (ifs.else_branch) |eb| try validateFinallyNoExit(eb.items, in_loop);
            },
            .while_stmt => |w| {
                try validateFinallyNoExit(w.body.items, true);
                if (w.else_body) |eb| try validateFinallyNoExit(eb.items, in_loop);
            },
            .for_stmt => |f| {
                try validateFinallyNoExit(f.body.items, true);
                if (f.else_body) |eb| try validateFinallyNoExit(eb.items, in_loop);
            },
            .with_stmt => |w| try validateFinallyNoExit(w.body.items, in_loop),
            .try_stmt => |t| {
                try validateFinallyNoExit(t.body.items, in_loop);
                for (t.except_clauses.items) |ec| try validateFinallyNoExit(ec.body.items, in_loop);
                if (t.except_branch) |eb| try validateFinallyNoExit(eb.items, in_loop);
                if (t.else_branch) |eb| try validateFinallyNoExit(eb.items, in_loop);
                if (t.finally_branch) |fb| try validateFinallyNoExit(fb.items, in_loop);
            },
            .match_stmt => |m| for (m.cases.items) |c| try validateFinallyNoExit(c.body.items, in_loop),
            .compound_stmt => |cs| try validateFinallyNoExit(cs.items.items, in_loop),
            .def_stmt, .class_stmt => {},
            else => {},
        }
    }
}

pub fn transpileTryStmt(self: *Transpiler, t: anytype, declared_vars: *std.StringHashMap(bool), strict_funcs: *std.StringHashMap(bool)) anyerror!void {
    if (t.finally_branch) |fb| try validateFinallyNoExit(fb.items, false);
    var has_star = t.is_star;
    if (!has_star) {
        for (t.except_clauses.items) |ec| {
            if (ec.is_star) { has_star = true; break; }
        }
    }
    if (has_star) {
        return @import("stmt_try_group.zig").transpileTryExceptStar(self, t, declared_vars, strict_funcs);
    }

    try self.emit("{{\n", .{});
    self.indent_level += 1;
    
    if (t.finally_branch) |fb| {
        try self.emitIndent();
        try self.emit("defer {{\n", .{});
        self.indent_level += 1;
        const orig_in_defer = self.in_defer;
        self.in_defer = true;
        for (fb.items) |stmt| {
            try self.transpileStmt(stmt, declared_vars, strict_funcs);
        }
        self.in_defer = orig_in_defer;
        self.indent_level -= 1;
        try self.emitIndent();
        try self.emit("}}\n", .{});
    }
    
    self.label_counter += 1;
    const try_id = self.label_counter;
    self.try_depth += 1;
    const current_depth = self.try_depth;
    
    try self.emitIndent();
    try self.emit("const _result_try_{d}: anyerror!void = try_blk_{d}: {{\n", .{ try_id, current_depth });
    self.indent_level += 1;
    
    try self.emitIndent();
    try self.emit("var _force_err_{d} = false; _ = &_force_err_{d};\n", .{ try_id, try_id });
    try self.emitIndent();
    try self.emit("if (_force_err_{d}) break :try_blk_{d} error.Exception;\n", .{ try_id, current_depth });
    
    for (t.body.items) |stmt| {
        try self.transpileStmt(stmt, declared_vars, strict_funcs);
    }
    if (t.body.items.len > 0) {
        const last_stmt = t.body.items[t.body.items.len - 1];
        const is_diverging = last_stmt.* == .return_stmt or last_stmt.* == .break_stmt or last_stmt.* == .continue_stmt or last_stmt.* == .raise_stmt;
        if (!is_diverging) {
            try self.emitIndent();
            try self.emit("break :try_blk_{d} {{}};\n", .{current_depth});
        }
    } else {
        try self.emitIndent();
        try self.emit("break :try_blk_{d} {{}};\n", .{current_depth});
    }

    self.indent_level -= 1;
    try self.emitIndent();
    try self.emit("}};\n", .{});
    
    self.try_depth -= 1;

    try self.emitIndent();
    try self.emit("if (_result_try_{d}) |_| {{\n", .{try_id});
    self.indent_level += 1;
    if (t.else_branch) |elb| {
        for (elb.items) |stmt| {
            try self.transpileStmt(stmt, declared_vars, strict_funcs);
        }
    }
    self.indent_level -= 1;
    try self.emitIndent();
    try self.emit("}} else |_err_{d}| {{\n", .{try_id});
    self.indent_level += 1;
    try self.emitIndent();
    try self.emit("_ = @errorName(_err_{d});\n", .{try_id});
    if (!self.is_strict) {
        try self.emitIndent();
        try self.emit("const _act_{d} = Dynamic.getActiveException(); Dynamic.clearActiveException(); _ = &_act_{d};\n", .{ try_id, try_id });
    }
    const orig_ee = self.current_except_err;
    self.current_except_err = try_id;
    defer self.current_except_err = orig_ee;

    if (t.except_clauses.items.len > 0) {
        var has_bare = false;
        for (t.except_clauses.items, 0..) |c, c_idx| {
            try self.emitIndent();
            if (c.except_type) |raw_et| {
                const et = std.mem.trim(u8, raw_et, " \t\r\n");
                if (c_idx > 0) try self.emit("else ", .{});
                if (et.len == 0 or std.mem.eql(u8, et, "BaseException")) {
                    has_bare = true;
                    try self.emit("if (true) {{\n", .{});
                } else if (std.mem.eql(u8, et, "Exception")) {
                    try self.emit("if (!std.mem.eql(u8, @errorName(_err_{d}), \"BaseExceptionGroup\") and !std.mem.eql(u8, @errorName(_err_{d}), \"KeyboardInterrupt\") and !std.mem.eql(u8, @errorName(_err_{d}), \"SystemExit\")) {{\n", .{ try_id, try_id, try_id });
                } else {
                    try self.emit("if (", .{});
                    var it_t = std.mem.splitScalar(u8, et, ',');
                    var first_t = true;
                    while (it_t.next()) |raw_t| {
                        const t_name = std.mem.trim(u8, raw_t, " ()\t\r\n");
                        if (t_name.len == 0) continue;
                        if (!first_t) try self.emit(" or ", .{});
                        first_t = false;
                        if (std.mem.eql(u8, t_name, "BaseException")) {
                            has_bare = true;
                            try self.emit("true", .{});
                        } else if (std.mem.eql(u8, t_name, "Exception")) {
                            try self.emit("(!std.mem.eql(u8, @errorName(_err_{d}), \"BaseExceptionGroup\") and !std.mem.eql(u8, @errorName(_err_{d}), \"KeyboardInterrupt\") and !std.mem.eql(u8, @errorName(_err_{d}), \"SystemExit\"))", .{ try_id, try_id, try_id });
                        } else {
                            const short_name = if (std.mem.lastIndexOfScalar(u8, t_name, '.')) |dot_idx| t_name[dot_idx + 1 ..] else t_name;
                            if (!self.is_strict) {
                                try self.emit("(std.mem.eql(u8, @errorName(_err_{d}), \"{s}\") or std.mem.eql(u8, @errorName(_err_{d}), \"{s}\") or _sundapy_exc_match(@errorName(_err_{d}), \"{s}\") or (!_act_{d}.isNone() and _act_{d}.builtin_isinstance(\"{s}\").toBool()))", .{ try_id, short_name, try_id, t_name, try_id, short_name, try_id, try_id, short_name });
                            } else if (std.mem.eql(u8, short_name, "MemoryError")) {
                                try self.emit("(std.mem.eql(u8, @errorName(_err_{d}), \"MemoryError\") or std.mem.eql(u8, @errorName(_err_{d}), \"OutOfMemory\"))", .{ try_id, try_id });
                            } else if (std.mem.eql(u8, short_name, t_name)) {
                                try self.emit("std.mem.eql(u8, @errorName(_err_{d}), \"{s}\")", .{ try_id, t_name });
                            } else {
                                try self.emit("(std.mem.eql(u8, @errorName(_err_{d}), \"{s}\") or std.mem.eql(u8, @errorName(_err_{d}), \"{s}\"))", .{ try_id, short_name, try_id, t_name });
                            }
                        }
                    }
                    if (first_t) try self.emit("true", .{});
                    try self.emit(") {{\n", .{});
                }
            } else {
                has_bare = true;
                if (c_idx > 0) {
                    try self.emit("else {{\n", .{});
                } else {
                    try self.emit("if (true) {{\n", .{});
                }
            }
            self.indent_level += 1;
            var added_to_declared = false;
            if (c.except_as) |as_name| {
                try self.emitIndent();
                const esc_as_name = try self.escapeKeyword(as_name);
                defer self.allocator.free(esc_as_name);
                const is_outer = declared_vars.contains(as_name) or self.scoped_aliases.contains(as_name);
                const target = if (self.scoped_aliases.get(as_name)) |alias| alias else esc_as_name;
                if (is_outer) {
                    if (self.is_strict) {
                        try self.emit("{s} = @errorName(_err_{d});\n", .{ target, try_id });
                    } else {
                        try self.emit("{s} = if (!_act_{d}.isNone()) _act_{d} else Dynamic.initStr(@errorName(_err_{d}));\n", .{ target, try_id, try_id, try_id });
                    }
                } else {
                    if (self.is_strict) {
                        try self.emit("var {s}: []const u8 = @errorName(_err_{d}); _ = &{s};\n", .{ esc_as_name, try_id, esc_as_name });
                    } else {
                        try self.emit("var {s} = if (!_act_{d}.isNone()) _act_{d} else Dynamic.initStr(@errorName(_err_{d})); _ = &{s};\n", .{ esc_as_name, try_id, try_id, try_id, esc_as_name });
                    }
                    try declared_vars.put(as_name, true);
                    added_to_declared = true;
                }
            }
            for (c.body.items) |stmt| {
                try self.transpileStmt(stmt, declared_vars, strict_funcs);
            }
            if (added_to_declared) {
                if (c.except_as) |as_name| _ = declared_vars.remove(as_name);
            }
            self.indent_level -= 1;
            try self.emitIndent();
            try self.emit("}}\n", .{});
            if (has_bare) break;
        }
        if (!has_bare and t.except_clauses.items.len > 0) {
            try self.emitIndent();
            if (self.in_defer) {
                try self.emit("else {{}}\n", .{});
            } else {
                try self.emit("else {{\n", .{});
                if (!self.is_strict) try self.emit("    if (!_act_{d}.isNone()) Dynamic.setActiveException(_act_{d});\n", .{ try_id, try_id });
                if (self.try_depth > 0) {
                    try self.emit("    break :try_blk_{d} _err_{d};\n}}\n", .{ self.try_depth, try_id });
                } else {
                    try self.emit("    return _err_{d};\n}}\n", .{try_id});
                }
            }
        }
    } else if (t.except_branch == null) {
        try self.emitIndent();
        if (self.in_defer) {
            try self.emit("_ = _err_{d};\n", .{try_id});
        } else {
            if (!self.is_strict) {
                try self.emit("if (!_act_{d}.isNone()) Dynamic.setActiveException(_act_{d});\n", .{ try_id, try_id });
                try self.emitIndent();
            }
            if (self.try_depth > 0) {
                try self.emit("break :try_blk_{d} _err_{d};\n", .{ self.try_depth, try_id });
            } else {
                try self.emit("return _err_{d};\n", .{try_id});
            }
        }
    } else {
        var added_to_declared = false;
        if (t.except_as) |as_name| {
            try self.emitIndent();
            const esc_as_name = try self.escapeKeyword(as_name);
            defer self.allocator.free(esc_as_name);
            const is_outer = declared_vars.contains(as_name) or self.scoped_aliases.contains(as_name);
            const target = if (self.scoped_aliases.get(as_name)) |alias| alias else esc_as_name;
            if (is_outer) {
                if (self.is_strict) {
                    try self.emit("{s} = @errorName(_err_{d});\n", .{ target, try_id });
                } else {
                    try self.emit("{s} = if (!_act_{d}.isNone()) _act_{d} else Dynamic.initStr(@errorName(_err_{d}));\n", .{ target, try_id, try_id, try_id });
                }
            } else {
                if (self.is_strict) {
                    try self.emit("var {s}: []const u8 = @errorName(_err_{d}); _ = &{s};\n", .{ esc_as_name, try_id, esc_as_name });
                } else {
                    try self.emit("var {s} = if (!_act_{d}.isNone()) _act_{d} else Dynamic.initStr(@errorName(_err_{d})); _ = &{s};\n", .{ esc_as_name, try_id, try_id, try_id, esc_as_name });
                }
                try declared_vars.put(as_name, true);
                added_to_declared = true;
            }
        }

        if (t.except_branch) |eb| {
            for (eb.items) |stmt| {
                try self.transpileStmt(stmt, declared_vars, strict_funcs);
            }
        }
        if (added_to_declared) {
            if (t.except_as) |as_name| _ = declared_vars.remove(as_name);
        }
    }
    self.indent_level -= 1;
    try self.emitIndent();
    try self.emit("}}\n", .{});
    self.indent_level -= 1;
    try self.emitIndent();
    try self.emit("}}\n", .{});
}
