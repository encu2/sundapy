const std = @import("std");
const ast = @import("../../core/ast.zig");
const Transpiler = @import("../transpiler.zig").Transpiler;
const strict_types = @import("../expr/expr_strict_types.zig");

fn transpileBranchBody(self: *Transpiler, stmts: []const *ast.Node, declared_vars: *std.StringHashMap(bool), strict_funcs: *std.StringHashMap(bool)) anyerror!void {
    if (!self.is_strict) {
        for (stmts) |stmt| try self.transpileStmt(stmt, declared_vars, strict_funcs);
        return;
    }
    var b_decl = try declared_vars.clone();
    defer b_decl.deinit();
    var b_slt = if (self.strict_local_types) |slt| try slt.clone() else null;
    defer if (b_slt) |*s| s.deinit();
    const orig_slt = self.strict_local_types;
    if (b_slt) |*s| self.strict_local_types = s;
    defer self.strict_local_types = orig_slt;
    for (stmts) |stmt| try self.transpileStmt(stmt, &b_decl, strict_funcs);
}

pub fn transpileIfStmt(self: *Transpiler, ifs: anytype, declared_vars: *std.StringHashMap(bool), strict_funcs: *std.StringHashMap(bool)) anyerror!void {
        try self.emit("if (", .{});
        if (self.is_strict or self.escape_analyzer.isPrimitiveBoolCond(ifs.condition, &self.scoped_aliases)) {
            const cond_start = self.out.items.len;
            try self.transpileExprStrict(ifs.condition);
            strict_types.stripOuterParens(&self.out, cond_start);
            try self.emit(") {{\n", .{});
        } else {
            try self.emit("_sundapy_bool(", .{});
            try self.transpileExpr(ifs.condition);
            try self.emit(")) {{\n", .{});
        }
        
        self.indent_level += 1;
        try transpileBranchBody(self, ifs.then_branch.items, declared_vars, strict_funcs);
        self.indent_level -= 1;
        try self.emitIndent();
        try self.emit("}}", .{});
        
        for (ifs.elifs.items) |elif_branch| {
            try self.emit(" else if (", .{});
            if (self.is_strict or self.escape_analyzer.isPrimitiveBoolCond(elif_branch.condition, &self.scoped_aliases)) {
                const cond_start = self.out.items.len;
                try self.transpileExprStrict(elif_branch.condition);
                strict_types.stripOuterParens(&self.out, cond_start);
                try self.emit(") {{\n", .{});
            } else {
                try self.emit("_sundapy_bool(", .{});
                try self.transpileExpr(elif_branch.condition);
                try self.emit(")) {{\n", .{});
            }
            self.indent_level += 1;
            try transpileBranchBody(self, elif_branch.then_branch.items, declared_vars, strict_funcs);
            self.indent_level -= 1;
            try self.emitIndent();
            try self.emit("}}", .{});
        }
        
        if (ifs.else_branch) |eb| {
            try self.emit(" else {{\n", .{});
            self.indent_level += 1;
            try transpileBranchBody(self, eb.items, declared_vars, strict_funcs);
            self.indent_level -= 1;
            try self.emitIndent();
            try self.emit("}}", .{});
        }
        try self.emit("\n", .{});
    }

pub const transpileTryStmt = @import("stmt_try.zig").transpileTryStmt;

pub fn transpileWhileStmt(self: *Transpiler, w: anytype, declared_vars: *std.StringHashMap(bool), strict_funcs: *std.StringHashMap(bool)) anyerror!void {
        try self.emit("while (", .{});
        if (self.is_strict or self.escape_analyzer.isPrimitiveBoolCond(w.condition, &self.scoped_aliases)) {
            const cond_start = self.out.items.len;
            try self.transpileExprStrict(w.condition);
            strict_types.stripOuterParens(&self.out, cond_start);
            try self.emit(") {{\n", .{});
        } else {
            try self.emit("_sundapy_bool(", .{});
            try self.transpileExpr(w.condition);
            try self.emit(")) {{\n", .{});
        }
        self.indent_level += 1;
        for (w.body.items) |stmt| {
            try self.transpileStmt(stmt, declared_vars, strict_funcs);
        }
        self.indent_level -= 1;
        try self.emitIndent();
        if (w.else_body) |eb| {
            try self.emit("}} else {{\n", .{});
            self.indent_level += 1;
            for (eb.items) |stmt| {
                try self.transpileStmt(stmt, declared_vars, strict_funcs);
            }
            self.indent_level -= 1;
            try self.emitIndent();
        }
        try self.emit("}}\n", .{});
    }

pub fn transpileForStmt(self: *Transpiler, f: anytype, declared_vars: *std.StringHashMap(bool), strict_funcs: *std.StringHashMap(bool)) anyerror!void {
    if (try @import("stmt_for_idiom.zig").tryLowerForStmt(self, f, declared_vars, strict_funcs)) {
        return;
    }
    try @import("stmt_gen_for.zig").transpileDynForLoop(self, f, declared_vars, strict_funcs);
}


fn emitWithExitCall(self: *Transpiler, with_id: usize, ctx_var: []const u8, exit_method: []const u8, exc_args: ?[]const u8, out_res: ?[]const u8) !void {
    if (out_res) |r| {
        try self.emit("const {s}: bool = (blk_exit_{d}: {{\n", .{ r, with_id });
    } else {
        try self.emit("_ = (blk_exit_{d}: {{\n", .{with_id});
    }
    try self.emit("    const T_target = @TypeOf({s});\n", .{ctx_var});
    try self.emit("    const _TargetS = if (comptime @typeInfo(T_target) == .pointer and @typeInfo(T_target).pointer.size == .one) @typeInfo(T_target).pointer.child else T_target;\n", .{});
    if (exc_args) |ea| {
        try self.emit("    var _args_arr_{d} = [_]dynamic.Dynamic{{{s}}};\n", .{ with_id, ea });
    } else {
        try self.emit("    var _args_arr_{d} = [_]dynamic.Dynamic{{dynamic.Dynamic.initNone(), dynamic.Dynamic.initNone(), dynamic.Dynamic.initNone()}};\n", .{with_id});
    }
    try self.emit("    if (comptime T_target == dynamic.Dynamic) {{\n", .{});
    if (out_res != null) {
        try self.emit("        const _r_{d} = {s}.builtin_getattr(\"{s}\").builtin_call(_sundapy_arena.alloc, &_args_arr_{d}, null) catch dynamic.None;\n", .{ with_id, ctx_var, exit_method, with_id });
        try self.emit("        break :blk_exit_{d} _r_{d}.toBool();\n", .{ with_id, with_id });
    } else {
        try self.emit("        break :blk_exit_{d} {s}.builtin_getattr(\"{s}\").builtin_call(_sundapy_arena.alloc, &_args_arr_{d}, null) catch dynamic.None;\n", .{ with_id, ctx_var, exit_method, with_id });
    }
    try self.emit("    }} else if (comptime (@typeInfo(_TargetS) == .@\"struct\" or @typeInfo(_TargetS) == .@\"union\") and @hasDecl(_TargetS, \"{s}\")) {{\n", .{exit_method});
    try self.emit("        const _exit_fi = @typeInfo(@TypeOf(@field(_TargetS, \"{s}\"))).@\"fn\";\n", .{exit_method});
    try self.emit("        const _exit_r = blk_ec_{d}: {{\n", .{with_id});
    try self.emit("            if (comptime _exit_fi.param_types.len == 2 and _exit_fi.param_types[1] == []const dynamic.Dynamic) {{\n", .{});
    try self.emit("                break :blk_ec_{d} {s}.{s}(&_args_arr_{d});\n", .{ with_id, ctx_var, exit_method, with_id });
    try self.emit("            }} else if (comptime _exit_fi.param_types.len == 2) {{\n", .{});
    try self.emit("                break :blk_ec_{d} {s}.{s}(dynamic.Dynamic.initTuple(_sundapy_arena.alloc, &_args_arr_{d}));\n", .{ with_id, ctx_var, exit_method, with_id });
    try self.emit("            }} else if (comptime _exit_fi.param_types.len == 1) {{\n", .{});
    try self.emit("                break :blk_ec_{d} {s}.{s}();\n", .{ with_id, ctx_var, exit_method });
    try self.emit("            }} else {{\n", .{});
    try self.emit("                break :blk_ec_{d} {s}.{s}(_args_arr_{d}[0], _args_arr_{d}[1], _args_arr_{d}[2]);\n", .{ with_id, ctx_var, exit_method, with_id, with_id, with_id });
    try self.emit("            }}\n", .{});
    try self.emit("        }};\n", .{});
    if (out_res != null) {
        try self.emit("        const _exit_v = if (comptime @typeInfo(@TypeOf(_exit_r)) == .error_union) (_exit_r catch dynamic.None) else _exit_r;\n", .{});
        try self.emit("        break :blk_exit_{d} if (comptime @TypeOf(_exit_v) == bool) _exit_v else if (comptime @TypeOf(_exit_v) == dynamic.Dynamic) _exit_v.toBool() else false;\n", .{with_id});
    } else {
        try self.emit("        if (comptime @typeInfo(@TypeOf(_exit_r)) == .error_union) _ = _exit_r catch {{}} else _ = &_exit_r;\n", .{});
        try self.emit("        break :blk_exit_{d} dynamic.None;\n", .{with_id});
    }
    try self.emit("    }} else {{\n", .{});
    try self.emit("        break :blk_exit_{d} {s};\n", .{ with_id, if (out_res != null) "false" else "dynamic.None" });
    try self.emit("    }}\n", .{});
    try self.emit("}});\n", .{});
}

pub fn transpileWithStmt(self: *Transpiler, w: anytype, declared_vars: *std.StringHashMap(bool), strict_funcs: *std.StringHashMap(bool)) anyerror!void {
    if (try @import("stmt_with_arena.zig").tryTranspileArenaWith(self, w, declared_vars, strict_funcs)) {
        return;
    }
    if (w.as_name) |name| {
        if (!std.mem.eql(u8, name, "_") and std.mem.indexOfScalar(u8, name, '.') == null and !declared_vars.contains(name) and !self.scoped_aliases.contains(name)) {
            try declared_vars.put(name, true);
            const esc_name = try self.escapeKeyword(name);
            defer self.allocator.free(esc_name);
            try self.emit("var {s}: Dynamic = Dynamic.initNone(); _ = &{s};\n", .{ esc_name, esc_name });
            try self.emitIndent();
        }
    }

    self.label_counter += 1;
    const with_id = self.label_counter;
    const ctx_var = try std.fmt.allocPrint(self.allocator, "__with_ctx_{d}", .{with_id});
    defer self.allocator.free(ctx_var);
    const enter_res = try std.fmt.allocPrint(self.allocator, "__with_res_{d}", .{with_id});
    defer self.allocator.free(enter_res);

    try self.emit("var _with_run_{d} = true; _ = &_with_run_{d};\n", .{ with_id, with_id });
    try self.emitIndent();
    try self.emit("if (_with_run_{d}) {{\n", .{with_id});
    self.indent_level += 1;

    try self.emitIndent();
    try self.emit("var {s} = ", .{ctx_var});
    try self.transpileExpr(w.context_expr);
    try self.emit(";\n", .{});
    
    // Call __enter__
    try self.emitIndent();
    const enter_m = if (w.is_async) "__aenter__" else "__enter__";
    try self.emit("const _raw_ent_{d} = if (comptime @TypeOf({s}) == dynamic.Dynamic) blk_{d}: {{\n", .{ with_id, ctx_var, with_id });
    try self.emit("    var _args_arr_{d} = [_]dynamic.Dynamic{{}};\n", .{with_id});
    try self.emit("    break :blk_{d} {s}.builtin_getattr(\"{s}\").builtin_call(_sundapy_arena.alloc, &_args_arr_{d}, null);\n", .{ with_id, ctx_var, enter_m, with_id });
    try self.emit("}} else {s}.{s}();\n", .{ ctx_var, enter_m });
    try self.emitIndent();
    if (self.in_defer) {
        try self.emit("const {s} = if (comptime @typeInfo(@TypeOf(_raw_ent_{d})) == .error_union) (_raw_ent_{d} catch dynamic.None) else _raw_ent_{d};\n", .{ enter_res, with_id, with_id, with_id });
    } else if (self.try_depth > 0) {
        try self.emit("const {s} = if (comptime @typeInfo(@TypeOf(_raw_ent_{d})) == .error_union) (_raw_ent_{d} catch |_we_ent_{d}| break :try_blk_{d} _we_ent_{d}) else _raw_ent_{d};\n", .{ enter_res, with_id, with_id, with_id, self.try_depth, with_id, with_id });
    } else {
        try self.emit("const {s} = if (comptime @typeInfo(@TypeOf(_raw_ent_{d})) == .error_union) try _raw_ent_{d} else _raw_ent_{d};\n", .{ enter_res, with_id, with_id, with_id });
    }
    
    // Call __exit__ via defer on early return/break/continue, and explicitly on body exit/error for suppression
    const exit_method = if (w.is_async) "__aexit__" else "__exit__";
    try self.emitIndent();
    try self.emit("var _with_done_{d} = false; _ = &_with_done_{d};\n", .{ with_id, with_id });
    try self.emitIndent();
    try self.emit("defer if (!_with_done_{d}) {{\n", .{with_id});
    self.indent_level += 1;
    try self.emitIndent();
    try emitWithExitCall(self, with_id, ctx_var, exit_method, null, null);
    self.indent_level -= 1;
    try self.emitIndent();
    try self.emit("}};\n", .{});

    if (w.as_name) |name| {
        try self.emitIndent();
        if (std.mem.eql(u8, name, "_")) {
            try self.emit("_ = &{s};\n", .{enter_res});
        } else if (self.scoped_aliases.get(name)) |alias| {
            if (self.is_strict) try self.emit("{s} = {s};\n", .{ alias, enter_res }) else try self.emit("{s} = Dynamic.fromAny({s});\n", .{ alias, enter_res });
        } else {
            const esc_name = try self.escapeKeyword(name);
            defer self.allocator.free(esc_name);
            if (self.is_strict) try self.emit("{s} = {s};\n", .{ esc_name, enter_res }) else try self.emit("{s} = Dynamic.fromAny({s});\n", .{ esc_name, enter_res });
        }
    } else {
        try self.emitIndent();
        try self.emit("_ = &{s};\n", .{enter_res});
    }

    const outer_try_depth = self.try_depth;
    self.try_depth += 1;
    const w_depth = self.try_depth;
    try self.emitIndent();
    try self.emit("const _with_try_{d}: anyerror!void = try_blk_{d}: {{\n", .{ with_id, w_depth });
    self.indent_level += 1;
    try self.emitIndent();
    try self.emit("var _wfe_{d} = false; _ = &_wfe_{d};\n", .{ with_id, with_id });
    try self.emitIndent();
    try self.emit("if (_wfe_{d}) break :try_blk_{d} error.Exception;\n", .{ with_id, w_depth });
    for (w.body.items) |stmt| {
        try self.transpileStmt(stmt, declared_vars, strict_funcs);
    }
    const last_div = if (w.body.items.len > 0) blk_ld: {
        const ls = w.body.items[w.body.items.len - 1];
        break :blk_ld ls.* == .return_stmt or ls.* == .break_stmt or ls.* == .continue_stmt or ls.* == .raise_stmt;
    } else false;
    if (!last_div) {
        try self.emitIndent();
        try self.emit("break :try_blk_{d} {{}};\n", .{w_depth});
    }
    self.indent_level -= 1;
    try self.emitIndent();
    try self.emit("}};\n", .{});
    self.try_depth -= 1;

    try self.emitIndent();
    try self.emit("_with_done_{d} = true;\n", .{with_id});
    try self.emitIndent();
    try self.emit("if (_with_try_{d}) |_| {{\n", .{with_id});
    self.indent_level += 1;
    try self.emitIndent();
    try emitWithExitCall(self, with_id, ctx_var, exit_method, null, null);
    self.indent_level -= 1;
    try self.emitIndent();
    try self.emit("}} else |_we_{d}| {{\n", .{with_id});
    self.indent_level += 1;
    try self.emitIndent();
    try self.emit("var _ed_{d} = if (comptime dynamic.Dynamic != void) dynamic.Dynamic.getActiveException() else dynamic.Dynamic.initNone();\n", .{with_id});
    try self.emitIndent();
    try self.emit("if (comptime dynamic.Dynamic != void) {{ if (_ed_{d}.isNone()) _ed_{d} = dynamic.Dynamic.makeException(_sundapy_arena.alloc, @errorName(_we_{d}), &.{{}}); }}\n", .{ with_id, with_id, with_id });
    try self.emitIndent();
    try self.emit("const _et_{d} = dynamic.Dynamic.initStr(@errorName(_we_{d}));\n", .{ with_id, with_id });
    var ea_buf: [64]u8 = undefined;
    const ea_str = try std.fmt.bufPrint(&ea_buf, "_et_{d}, _ed_{d}, dynamic.Dynamic.initNone()", .{ with_id, with_id });
    var res_buf: [64]u8 = undefined;
    const res_str = try std.fmt.bufPrint(&res_buf, "_supp_{d}", .{with_id});
    try self.emitIndent();
    try emitWithExitCall(self, with_id, ctx_var, exit_method, ea_str, res_str);
    try self.emitIndent();
    try self.emit("if ({s}) {{\n", .{res_str});
    try self.emitIndent();
    try self.emit("    if (comptime dynamic.Dynamic != void) dynamic.Dynamic.clearActiveException();\n", .{});
    try self.emitIndent();
    try self.emit("}} else {{\n", .{});
    try self.emitIndent();
    try self.emit("    if (comptime dynamic.Dynamic != void) dynamic.Dynamic.setActiveException(_ed_{d});\n", .{with_id});
    try self.emitIndent();
    if (outer_try_depth > 0) {
        try self.emit("    break :try_blk_{d} _we_{d};\n", .{ outer_try_depth, with_id });
    } else {
        try self.emit("    return _we_{d};\n", .{with_id});
    }
    try self.emitIndent();
    try self.emit("}}\n", .{});
    self.indent_level -= 1;
    try self.emitIndent();
    try self.emit("}}\n", .{});

    self.indent_level -= 1;
    try self.emitIndent();
    try self.emit("}}\n", .{});
}

pub fn transpileYieldStmt(self: *Transpiler, y: anytype) anyerror!void {
    try self.emit("_ = ", .{});
    if (y.value) |v| {
        try self.transpileExpr(v);
    } else {
        try self.emit("dynamic.None", .{});
    }
    try self.emit("; // NOTE: yield not fully supported natively\n", .{});
}
