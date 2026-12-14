const std = @import("std");
const ast = @import("../../core/ast.zig");
const Transpiler = @import("../transpiler.zig").Transpiler;

pub fn emitDynExcToZigError(self: *Transpiler, dyn_var: []const u8) !void {
    try self.emit("(blk_ex_{s}: {{\n", .{dyn_var});
    try self.emit("    const _et_{s}: []const u8 = switch ({s}.value) {{\n", .{ dyn_var, dyn_var });
    try self.emit("        .dict_type => |d| if (d.get(Dynamic.initStr(\"_exc_type\"))) |t| (if (t.value == .str_type) t.value.str_type else \"Exception\") else \"Exception\",\n", .{});
    try self.emit("        .zig_obj_type => |z| z.vtable.class_name,\n", .{});
    try self.emit("        else => \"Exception\",\n", .{});
    try self.emit("    }};\n", .{});
    const tags = [_][]const u8{
        "ExceptionGroup", "BaseExceptionGroup", "ValueError", "TypeError", "KeyError",
        "IndexError", "RuntimeError", "ZeroDivisionError", "AttributeError", "NameError",
        "LookupError", "ArithmeticError", "OSError", "FileNotFoundError", "PermissionError",
        "TimeoutError", "AssertionError", "NotImplementedError", "StopIteration", "OverflowError",
        "KeyboardInterrupt", "SystemExit", "GeneratorExit", "EOFError", "ImportError",
        "MemoryError",
    };
    for (tags) |tag| {
        try self.emit("    if (std.mem.eql(u8, _et_{s}, \"{s}\")) break :blk_ex_{s} error.{s};\n", .{ dyn_var, tag, dyn_var, tag });
    }
    try self.emit("    break :blk_ex_{s} error.Exception;\n}})", .{dyn_var});
}

fn emitPropagateErr(self: *Transpiler, err_expr: []const u8) !void {
    try self.emitIndent();
    if (self.in_defer) {
        try self.emit("_ = {s};\n", .{err_expr});
    } else if (self.try_depth > 0) {
        try self.emit("break :try_blk_{d} {s};\n", .{ self.try_depth, err_expr });
    } else {
        try self.emit("return {s};\n", .{err_expr});
    }
}

fn emitBindExceptVar(self: *Transpiler, declared_vars: *std.StringHashMap(bool), as_name: []const u8, val_expr: []const u8) !bool {
    try self.emitIndent();
    const esc = try self.escapeKeyword(as_name);
    defer self.allocator.free(esc);
    const is_outer = declared_vars.contains(as_name) or self.scoped_aliases.contains(as_name);
    const target = if (self.scoped_aliases.get(as_name)) |alias| alias else esc;
    if (is_outer) {
        try self.emit("{s} = {s};\n", .{ target, val_expr });
        return false;
    }
    try self.emit("var {s} = {s}; _ = &{s};\n", .{ esc, val_expr, esc });
    try declared_vars.put(as_name, true);
    return true;
}

pub fn transpileTryExceptStar(self: *Transpiler, t: anytype, declared_vars: *std.StringHashMap(bool), strict_funcs: *std.StringHashMap(bool)) anyerror!void {
    try self.emit("{{\n", .{});
    self.indent_level += 1;

    if (t.finally_branch) |fb| {
        try self.emitIndent();
        try self.emit("defer {{\n", .{});
        self.indent_level += 1;
        const orig_in_defer = self.in_defer;
        self.in_defer = true;
        for (fb.items) |stmt| try self.transpileStmt(stmt, declared_vars, strict_funcs);
        self.in_defer = orig_in_defer;
        self.indent_level -= 1;
        try self.emitIndent();
        try self.emit("}}\n", .{});
    }

    self.label_counter += 1;
    const tid = self.label_counter;
    self.try_depth += 1;
    const depth = self.try_depth;

    try self.emitIndent();
    try self.emit("const _result_try_{d}: anyerror!void = try_blk_{d}: {{\n", .{ tid, depth });
    self.indent_level += 1;
    try self.emitIndent();
    try self.emit("var _force_err_{d} = false; _ = &_force_err_{d};\n", .{ tid, tid });
    try self.emitIndent();
    try self.emit("if (_force_err_{d}) break :try_blk_{d} error.Exception;\n", .{ tid, depth });
    for (t.body.items) |stmt| try self.transpileStmt(stmt, declared_vars, strict_funcs);
    const last_div = if (t.body.items.len > 0) blk: {
        const ls = t.body.items[t.body.items.len - 1];
        break :blk ls.* == .return_stmt or ls.* == .break_stmt or ls.* == .continue_stmt or ls.* == .raise_stmt;
    } else false;
    if (!last_div) {
        try self.emitIndent();
        try self.emit("break :try_blk_{d} {{}};\n", .{depth});
    }
    self.indent_level -= 1;
    try self.emitIndent();
    try self.emit("}};\n", .{});
    self.try_depth -= 1;

    try self.emitIndent();
    try self.emit("if (_result_try_{d}) |_| {{\n", .{tid});
    self.indent_level += 1;
    if (t.else_branch) |elb| {
        for (elb.items) |stmt| try self.transpileStmt(stmt, declared_vars, strict_funcs);
    }
    self.indent_level -= 1;
    try self.emitIndent();
    try self.emit("}} else |_err_{d}| {{\n", .{tid});
    self.indent_level += 1;
    try self.emitIndent();
    try self.emit("const _act_{d} = Dynamic.getActiveException(); Dynamic.clearActiveException();\n", .{tid});
    try self.emitIndent();
    try self.emit("var _eg_rem_{d}: Dynamic = if (!_act_{d}.isNone()) _act_{d} else Dynamic.makeException(_sundapy_arena.alloc, @errorName(_err_{d}), &.{{}});\n", .{ tid, tid, tid, tid });
    try self.emitIndent();
    try self.emit("var _raised_list_{d} = std.ArrayList(Dynamic).empty; defer _raised_list_{d}.deinit(_sundapy_arena.alloc);\n", .{ tid, tid });
    try self.emitIndent();
    try self.emit("var _had_bare_reraise_{d} = false; _ = &_had_bare_reraise_{d};\n", .{ tid, tid });
    try self.emitIndent();
    try self.emit("var _last_err_{d}: anyerror = _err_{d}; _ = &_last_err_{d};\n", .{ tid, tid, tid });

    for (t.except_clauses.items, 0..) |c, c_idx| {
        self.label_counter += 1;
        const cid = self.label_counter;
        try self.emitIndent();
        try self.emit("if (!_eg_rem_{d}.isNone()) {{\n", .{tid});
        self.indent_level += 1;
        try self.emitIndent();
        try self.emit("const _targets_{d} = [_][]const u8{{", .{cid});
        if (c.except_type) |raw_et| {
            var it_t = std.mem.splitScalar(u8, raw_et, ',');
            var first = true;
            while (it_t.next()) |raw_t| {
                const tn = std.mem.trim(u8, raw_t, " ()\t\r\n");
                if (tn.len == 0) continue;
                const short_n = if (std.mem.lastIndexOfScalar(u8, tn, '.')) |dot| tn[dot + 1 ..] else tn;
                if (!first) try self.emit(", ", .{});
                first = false;
                try self.emit("\"{s}\"", .{short_n});
            }
            if (first) try self.emit("\"Exception\"", .{});
        } else {
            try self.emit("\"Exception\"", .{});
        }
        try self.emit("}};\n", .{});
        try self.emitIndent();
        try self.emit("const _sp_{d} = Dynamic.splitExceptionForExceptStar(_sundapy_arena.alloc, _eg_rem_{d}, @errorName(_err_{d}), &_targets_{d});\n", .{ cid, tid, tid, cid });
        try self.emitIndent();
        try self.emit("_eg_rem_{d} = _sp_{d}.rest;\n", .{ tid, cid });
        try self.emitIndent();
        try self.emit("if (!_sp_{d}.matched.isNone()) {{\n", .{cid});
        self.indent_level += 1;

        try self.emitIndent();
        try self.emit("const _act_{d} = _sp_{d}.matched; _ = &_act_{d};\n", .{ cid, cid, cid });
        try self.emitIndent();
        try self.emit("const _err_{d}: anyerror = error.ExceptionGroup; _ = &_err_{d};\n", .{ cid, cid });

        var added_var = false;
        if (c.except_as) |as_name| {
            const val_s = try std.fmt.allocPrint(self.allocator, "_sp_{d}.matched", .{cid});
            defer self.allocator.free(val_s);
            added_var = try emitBindExceptVar(self, declared_vars, as_name, val_s);
        }

        const orig_ee = self.current_except_err;
        self.current_except_err = cid;
        self.try_depth += 1;
        const sub_depth = self.try_depth;

        try self.emitIndent();
        try self.emit("const _sub_res_{d}: anyerror!void = try_blk_{d}: {{\n", .{ cid, sub_depth });
        self.indent_level += 1;
        try self.emitIndent();
        try self.emit("var _sub_f_{d} = false; _ = &_sub_f_{d};\n", .{ cid, cid });
        try self.emitIndent();
        try self.emit("if (_sub_f_{d}) break :try_blk_{d} error.Exception;\n", .{ cid, sub_depth });
        for (c.body.items) |stmt| try self.transpileStmt(stmt, declared_vars, strict_funcs);
        const sub_div = if (c.body.items.len > 0) blk: {
            const ls = c.body.items[c.body.items.len - 1];
            break :blk ls.* == .return_stmt or ls.* == .break_stmt or ls.* == .continue_stmt or ls.* == .raise_stmt;
        } else false;
        if (!sub_div) {
            try self.emitIndent();
            try self.emit("break :try_blk_{d} {{}};\n", .{sub_depth});
        }
        self.indent_level -= 1;
        try self.emitIndent();
        try self.emit("}};\n", .{});
        self.try_depth -= 1;
        self.current_except_err = orig_ee;

        if (added_var) {
            if (c.except_as) |as_name| _ = declared_vars.remove(as_name);
        }

        try self.emitIndent();
        try self.emit("if (_sub_res_{d}) |_| {{ Dynamic.clearActiveException(); }} else |_sub_err| {{\n", .{cid});
        self.indent_level += 1;
        try self.emitIndent();
        try self.emit("_last_err_{d} = _sub_err;\n", .{tid});
        try self.emitIndent();
        try self.emit("const _sa = Dynamic.getActiveException(); Dynamic.clearActiveException();\n", .{});
        try self.emitIndent();
        try self.emit("if (_sub_err == _err_{d}) _had_bare_reraise_{d} = true;\n", .{ cid, tid });
        try self.emitIndent();
        try self.emit("const _se = if (!_sa.isNone()) _sa else if (_sub_err == _err_{d}) _sp_{d}.matched else Dynamic.makeException(_sundapy_arena.alloc, @errorName(_sub_err), &.{{}});\n", .{ cid, cid });
        try self.emitIndent();
        try self.emit("_raised_list_{d}.append(_sundapy_arena.alloc, _se) catch {{}};\n", .{tid});
        self.indent_level -= 1;
        try self.emitIndent();
        try self.emit("}}\n", .{});

        self.indent_level -= 1;
        try self.emitIndent();
        try self.emit("}}\n", .{});
        self.indent_level -= 1;
        try self.emitIndent();
        try self.emit("}}\n", .{});
        _ = c_idx;
    }

    try self.emitIndent();
    try self.emit("if (_raised_list_{d}.items.len > 0) {{\n", .{tid});
    self.indent_level += 1;
    try self.emitIndent();
    try self.emit("if (!_eg_rem_{d}.isNone()) _raised_list_{d}.append(_sundapy_arena.alloc, _eg_rem_{d}) catch {{}};\n", .{ tid, tid, tid });
    try self.emitIndent();
    try self.emit("const _comb_{d} = if (_raised_list_{d}.items.len == 1 and _had_bare_reraise_{d}) _raised_list_{d}.items[0] else (Dynamic.makeExceptionGroup(_sundapy_arena.alloc, \"ExceptionGroup\", Dynamic.initStr(\"\"), Dynamic.initTuple(_sundapy_arena.alloc, _raised_list_{d}.items)) catch (Dynamic.makeExceptionGroup(_sundapy_arena.alloc, \"BaseExceptionGroup\", Dynamic.initStr(\"\"), Dynamic.initTuple(_sundapy_arena.alloc, _raised_list_{d}.items)) catch _raised_list_{d}.items[0]));\n", .{ tid, tid, tid, tid, tid, tid, tid });
    try self.emitIndent();
    try self.emit("Dynamic.setActiveException(_comb_{d});\n", .{tid});
    const comb_err = try std.fmt.allocPrint(self.allocator, "_comb_err_{d}", .{tid});
    defer self.allocator.free(comb_err);
    const comb_dyn = try std.fmt.allocPrint(self.allocator, "_comb_{d}", .{tid});
    defer self.allocator.free(comb_dyn);
    try self.emitIndent();
    try self.emit("const {s}: anyerror = ", .{comb_err});
    try emitDynExcToZigError(self, comb_dyn);
    try self.emit(";\n", .{});
    try emitPropagateErr(self, comb_err);
    self.indent_level -= 1;
    try self.emitIndent();
    try self.emit("}} else if (!_eg_rem_{d}.isNone()) {{\n", .{tid});
    self.indent_level += 1;
    try self.emitIndent();
    try self.emit("Dynamic.setActiveException(_eg_rem_{d});\n", .{tid});
    const rem_err = try std.fmt.allocPrint(self.allocator, "_last_err_{d}", .{tid});
    defer self.allocator.free(rem_err);
    try emitPropagateErr(self, rem_err);
    self.indent_level -= 1;
    try self.emitIndent();
    try self.emit("}}\n", .{});

    self.indent_level -= 1;
    try self.emitIndent();
    try self.emit("}}\n", .{});
    self.indent_level -= 1;
    try self.emitIndent();
    try self.emit("}}\n", .{});
}
