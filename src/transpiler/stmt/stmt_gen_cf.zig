const std = @import("std");
const ast = @import("../../core/ast.zig");
const Transpiler = @import("../transpiler.zig").Transpiler;
const gen = @import("stmt_gen.zig");
const ga = @import("stmt_gen_analysis.zig");
const eh = @import("stmt_gen_eh.zig");
const gtry = @import("stmt_gen_try.zig");

pub fn emitExprYields(ctx: *gen.GenCtx, self: *Transpiler, expr_node: *ast.Node) anyerror!void {
    if (!ga.hasGenYield(expr_node)) return;
    var ynodes: std.ArrayList(*ast.Node) = .empty;
    defer ynodes.deinit(self.allocator);
    try ga.collectExprYieldNodes(expr_node, &ynodes, self.allocator);
    for (ynodes.items) |yn| {
        const slot = ctx.yv_slots;
        ctx.yv_slots += 1;
        const yv = try std.fmt.allocPrint(self.allocator, "_st._yv_{d}", .{slot});
        try emitOneYield(ctx, self, yn.yield_expr, yv);
        try ctx.y_aliases.put(yn, yv);
    }
}

fn emitAssignFromDyn(self: *Transpiler, dst: []const u8, src: []const u8) !void {
    try self.emitIndent();
    if (!self.is_strict) {
        try self.emit("{s} = {s};\n", .{ dst, src });
        return;
    }
    try self.emit("if (comptime @TypeOf({s}) == Dynamic) {s} = {s} else if (comptime @TypeOf({s}) == f64 or @TypeOf({s}) == f32) {s} = @floatCast({s}.asFloat()) else if (comptime @TypeOf({s}) == []const u8) {s} = {s}.value.str_type else if (comptime @TypeOf({s}) == bool) {s} = {s}.isTruthy() else {s} = @intCast({s}.value.i64_type);\n", .{ dst, dst, src, dst, dst, dst, src, dst, dst, src, dst, dst, src, dst, src });
}

fn emitOneYield(ctx: *gen.GenCtx, self: *Transpiler, y: anytype, store_dest: ?[]const u8) anyerror!void {
    if (y.is_from) {
        const sf = ctx.sf_slots;
        ctx.sf_slots += 1;
        const s_loop = ctx.allocPc();
        const s_after = ctx.allocPc();
        try self.emitIndent();
        try self.emit("Dynamic.clearActiveException();\n", .{});
        try self.emitIndent();
        try self.emit("_st._sf_{d} = Dynamic.builtin_iter(_sundapy_arena.alloc, &[_]Dynamic{{", .{sf});
        try gen.emitExprAsDyn(self, y.value);
        try self.emit("}});\n", .{});
        try self.emitIndent();
        try self.emit("_st._active_sub = _st._sf_{d};\n", .{sf});
        try ctx.gotoState(self, s_loop);

        try ctx.startState(self, s_loop);
        try self.emitIndent();
        try self.emit("if (Dynamic.builtin_next_try(_sundapy_arena.alloc, &[_]Dynamic{{_st._sf_{d}}})) |__sp_yi| return __sp_yi else |__sp_ye| {{\n", .{sf});
        try self.emitIndent();
        try self.emit("    _st._active_sub = Dynamic.initNone();\n", .{});
        try self.emitIndent();
        try self.emit("    if (comptime @hasDecl(Dynamic, \"deinit\")) _st._sf_{d}.deinit();\n", .{sf});
        try self.emitIndent();
        try self.emit("    _st._sf_{d} = Dynamic.initNone();\n", .{sf});
        try self.emitIndent();
        try self.emit("    if (__sp_ye != error.StopIteration) return __sp_ye;\n", .{});
        if (store_dest) |dst| {
            try self.emitIndent();
            try self.emit("    const _sae = Dynamic.getActiveException();\n", .{});
            try self.emitIndent();
            try self.emit("    const _sval = if (_sae.value == .dict_type) blk_sv: {{ if (_sae.value.dict_type.get(Dynamic.initStr(\"args\"))) |ar| {{ if (ar.value == .tuple_type and ar.value.tuple_type.items.len > 0) break :blk_sv ar.value.tuple_type.items[0]; }} break :blk_sv Dynamic.initNone(); }} else Dynamic.initNone();\n", .{});
            try self.emitIndent();
            try self.emit("    Dynamic.clearActiveException();\n", .{});
            self.indent_level += 1;
            try emitAssignFromDyn(self, dst, "_sval");
            self.indent_level -= 1;
        } else {
            try self.emitIndent();
            try self.emit("    Dynamic.clearActiveException();\n", .{});
        }
        try self.emitIndent();
        try self.emit("    _st._pc = {d}; return null;\n", .{s_after});
        try self.emitIndent();
        try self.emit("}}\n", .{});
        ctx.ended = true;
        try ctx.startState(self, s_after);
    } else {
        const next_pc = ctx.allocPc();
        self.label_counter += 1;
        const lid = self.label_counter;
        try self.emitIndent();
        try self.emit("const _yval_{d} = ", .{lid});
        try gen.emitExprAsDyn(self, y.value);
        try self.emit(";\n", .{});
        try self.emitIndent();
        try self.emit("_st._pc = {d}; return _yval_{d};\n", .{ next_pc, lid });
        ctx.ended = true;
        try ctx.startState(self, next_pc);
        if (store_dest) |dst| try emitAssignFromDyn(self, dst, "_st._sent");
    }
}

pub fn emitGenStmts(ctx: *gen.GenCtx, self: *Transpiler, stmts: []const *ast.Node) anyerror!void {
    for (stmts) |stmt| {
        if (ctx.ended) break;
        try emitGenStmt(ctx, self, stmt);
    }
}

pub fn emitGenStmt(ctx: *gen.GenCtx, self: *Transpiler, stmt: *ast.Node) anyerror!void {
    if (!ga.hasGenCtrl(stmt)) {
        try self.transpileStmt(stmt, ctx.declared_vars, ctx.strict_funcs);
        return;
    }
    switch (stmt.*) {
        .compound_stmt => |cs| try emitGenStmts(ctx, self, cs.items.items),
        .yield_stmt => |y| {
            if (y.value) |v| try emitExprYields(ctx, self, v);
            try emitOneYield(ctx, self, y, null);
        },
        .return_stmt => |r| try emitGenReturn(ctx, self, r),
        .break_stmt => try emitLoopJump(ctx, self, true),
        .continue_stmt => try emitLoopJump(ctx, self, false),
        .raise_stmt => |r| {
            if (r.value == null and ctx.active_exc_tid != null) {
                const tid = ctx.active_exc_tid.?;
                try self.emitIndent();
                try self.emit("Dynamic.setActiveException(_st._td_{d});\n", .{tid});
                try self.emitIndent();
                try self.emit("return _st._getErr(_st._te_{d}_code);\n", .{tid});
                ctx.ended = true;
            } else {
                if (r.value) |v| try emitExprYields(ctx, self, v);
                if (r.from_exc) |fe| try emitExprYields(ctx, self, fe);
                try self.transpileStmt(stmt, ctx.declared_vars, ctx.strict_funcs);
            }
        },
        .if_stmt => |ifs| try emitGenIf(ctx, self, ifs),
        .while_stmt => |w| try emitGenWhile(ctx, self, w),
        .for_stmt => |f| try emitGenFor(ctx, self, f),
        .with_stmt => |w| try eh.emitGenWith(ctx, self, w),
        .try_stmt => |t| try gtry.emitGenTry(ctx, self, t),
        .match_stmt => |m| try eh.emitGenMatch(ctx, self, m),
        else => try emitLeafStmtWithYield(ctx, self, stmt),
    }
}

fn emitLeafStmtWithYield(ctx: *gen.GenCtx, self: *Transpiler, stmt: *ast.Node) anyerror!void {
    switch (stmt.*) {
        .assign => |a| {
            if (a.value.* == .yield_expr) {
                const y = a.value.yield_expr;
                if (y.value) |v| try emitExprYields(ctx, self, v);
                const tgt = self.scoped_aliases.get(a.target) orelse a.target;
                const esc = try self.escapeKeyword(tgt);
                defer self.allocator.free(esc);
                try emitOneYield(ctx, self, y, esc);
                return;
            }
            try emitExprYields(ctx, self, a.value);
        },
        .const_assign => |ca| try emitExprYields(ctx, self, ca.value),
        .tuple_assign => |t| try emitExprYields(ctx, self, t.value),
        .chained_assign => |ca| try emitExprYields(ctx, self, ca.value),
        .subscript_assign => |s| {
            try emitExprYields(ctx, self, s.target);
            try emitExprYields(ctx, self, s.index);
            try emitExprYields(ctx, self, s.value);
        },
        .slice_assign => |s| {
            try emitExprYields(ctx, self, s.target);
            if (s.start) |v| try emitExprYields(ctx, self, v);
            if (s.stop) |v| try emitExprYields(ctx, self, v);
            if (s.step) |v| try emitExprYields(ctx, self, v);
            try emitExprYields(ctx, self, s.value);
        },
        .setattr => |s| {
            try emitExprYields(ctx, self, s.target);
            try emitExprYields(ctx, self, s.value);
        },
        .assert_stmt => |a| {
            try emitExprYields(ctx, self, a.condition);
            if (a.message) |m| try emitExprYields(ctx, self, m);
        },
        else => try emitExprYields(ctx, self, stmt),
    }
    try self.transpileStmt(stmt, ctx.declared_vars, ctx.strict_funcs);
}

fn emitGenReturn(ctx: *gen.GenCtx, self: *Transpiler, r: anytype) anyerror!void {
    if (r.value) |v| {
        try emitExprYields(ctx, self, v);
        try self.emitIndent();
        try self.emit("Dynamic.setActiveException(Dynamic.makeException(_sundapy_arena.alloc, \"StopIteration\", &[_]Dynamic{{", .{});
        try gen.emitExprAsDyn(self, v);
        try self.emit("}}));\n", .{});
    }
    try eh.unwindExitsInline(ctx, self, 0, true);
    if (!ctx.ended) {
        try self.emitIndent();
        try self.emit("_st._done = true; return error.StopIteration;\n", .{});
        ctx.ended = true;
    }
}

fn emitLoopJump(ctx: *gen.GenCtx, self: *Transpiler, is_break: bool) anyerror!void {
    if (ctx.loops.items.len == 0) {
        try self.emitIndent();
        try self.emit("return error.SyntaxError;\n", .{});
        ctx.ended = true;
        return;
    }
    const lf = ctx.loops.items[ctx.loops.items.len - 1];
    try eh.unwindExitsInline(ctx, self, lf.exit_base, false);
    if (!ctx.ended) try ctx.gotoState(self, if (is_break) lf.break_pc else lf.continue_pc);
}

fn emitGenIf(ctx: *gen.GenCtx, self: *Transpiler, ifs: anytype) anyerror!void {
    try emitExprYields(ctx, self, ifs.condition);
    const s_then = ctx.allocPc();
    const s_after = ctx.allocPc();
    var next_cond_pc = if (ifs.elifs.items.len > 0) ctx.allocPc() else if (ifs.else_branch != null) ctx.allocPc() else s_after;

    try self.emitIndent();
    try self.emit("if (", .{});
    try gen.emitCondBool(self, ifs.condition);
    try self.emit(") {{ _st._pc = {d}; return null; }} else {{ _st._pc = {d}; return null; }}\n", .{ s_then, next_cond_pc });
    ctx.ended = true;

    try ctx.startState(self, s_then);
    try emitGenStmts(ctx, self, ifs.then_branch.items);
    if (!ctx.ended) try ctx.gotoState(self, s_after);

    for (ifs.elifs.items, 0..) |eb, ei| {
        try ctx.startState(self, next_cond_pc);
        try emitExprYields(ctx, self, eb.condition);
        const s_ethen = ctx.allocPc();
        next_cond_pc = if (ei + 1 < ifs.elifs.items.len) ctx.allocPc() else if (ifs.else_branch != null) ctx.allocPc() else s_after;
        try self.emitIndent();
        try self.emit("if (", .{});
        try gen.emitCondBool(self, eb.condition);
        try self.emit(") {{ _st._pc = {d}; return null; }} else {{ _st._pc = {d}; return null; }}\n", .{ s_ethen, next_cond_pc });
        ctx.ended = true;

        try ctx.startState(self, s_ethen);
        try emitGenStmts(ctx, self, eb.then_branch.items);
        if (!ctx.ended) try ctx.gotoState(self, s_after);
    }

    if (ifs.else_branch) |eb| {
        try ctx.startState(self, next_cond_pc);
        try emitGenStmts(ctx, self, eb.items);
        if (!ctx.ended) try ctx.gotoState(self, s_after);
    }
    try ctx.startState(self, s_after);
}

fn emitGenWhile(ctx: *gen.GenCtx, self: *Transpiler, w: anytype) anyerror!void {
    const s_hdr = ctx.allocPc();
    const s_body = ctx.allocPc();
    const s_after = ctx.allocPc();
    const s_else = if (w.else_body != null) ctx.allocPc() else s_after;
    try ctx.gotoState(self, s_hdr);

    try ctx.startState(self, s_hdr);
    try emitExprYields(ctx, self, w.condition);
    try self.emitIndent();
    try self.emit("if (", .{});
    try gen.emitCondBool(self, w.condition);
    try self.emit(") {{ _st._pc = {d}; return null; }} else {{ _st._pc = {d}; return null; }}\n", .{ s_body, s_else });
    ctx.ended = true;

    try ctx.loops.append(self.allocator, .{ .continue_pc = s_hdr, .break_pc = s_after, .exit_base = ctx.exits.items.len });
    try ctx.startState(self, s_body);
    try emitGenStmts(ctx, self, w.body.items);
    _ = ctx.loops.pop();
    if (!ctx.ended) try ctx.gotoState(self, s_hdr);

    if (w.else_body) |eb| {
        try ctx.startState(self, s_else);
        try emitGenStmts(ctx, self, eb.items);
        if (!ctx.ended) try ctx.gotoState(self, s_after);
    }
    try ctx.startState(self, s_after);
}

fn emitGenFor(ctx: *gen.GenCtx, self: *Transpiler, f: anytype) anyerror!void {
    try emitExprYields(ctx, self, f.iterable);
    const fi = ctx.for_slots;
    ctx.for_slots += 1;
    const s_hdr = ctx.allocPc();
    const s_after = ctx.allocPc();
    const s_else = if (f.else_body != null) ctx.allocPc() else s_after;

    try self.emitIndent();
    try self.emit("_st._fi_{d}_obj = ", .{fi});
    try gen.emitExprAsDyn(self, f.iterable);
    try self.emit(";\n", .{});
    try self.emitIndent();
    try self.emit("_st._fi_{d}_idx = 0;\n", .{fi});
    try self.emitIndent();
    try self.emit("_st._fi_{d}_seq = switch (_st._fi_{d}_obj.value) {{ .list_type, .tuple_type, .range_type, .str_type, .bytes_type => true, .dict_type => _st._fi_{d}_obj.value.dict_type.map.get(\"__iter_kind__\") == null, else => false }};\n", .{ fi, fi, fi });
    try self.emitIndent();
    try self.emit("_st._fi_{d}_it = if (_st._fi_{d}_seq) Dynamic.initNone() else Dynamic.builtin_iter(_sundapy_arena.alloc, &[_]Dynamic{{_st._fi_{d}_obj}});\n", .{ fi, fi, fi });
    try ctx.gotoState(self, s_hdr);

    try ctx.startState(self, s_hdr);
    try self.emitIndent();
    try self.emit("var _fitem_{d}: Dynamic = Dynamic.initNone();\n", .{fi});
    try self.emitIndent();
    try self.emit("if (_st._fi_{d}_seq) {{\n", .{fi});
    try self.emitIndent();
    try self.emit("    if (_st._fi_{d}_idx >= _st._fi_{d}_obj.len()) {{ _st._pc = {d}; return null; }}\n", .{ fi, fi, s_else });
    try self.emitIndent();
    try self.emit("    _fitem_{d} = _st._fi_{d}_obj.getItem(_st._fi_{d}_idx); _st._fi_{d}_idx += 1;\n", .{ fi, fi, fi, fi });
    try self.emitIndent();
    try self.emit("}} else {{\n", .{});
    try self.emitIndent();
    try self.emit("    _fitem_{d} = Dynamic.builtin_next_try(_sundapy_arena.alloc, &[_]Dynamic{{_st._fi_{d}_it}}) catch |e| if (e == error.StopIteration) {{ _st._pc = {d}; return null; }} else return e;\n", .{ fi, fi, s_else });
    try self.emitIndent();
    try self.emit("}}\n", .{});

    try emitGenForTargetAssign(self, fi, f.iterator);

    try ctx.loops.append(self.allocator, .{ .continue_pc = s_hdr, .break_pc = s_after, .exit_base = ctx.exits.items.len });
    try emitGenStmts(ctx, self, f.body.items);
    _ = ctx.loops.pop();
    if (!ctx.ended) try ctx.gotoState(self, s_hdr);

    if (f.else_body) |eb| {
        try ctx.startState(self, s_else);
        try emitGenStmts(ctx, self, eb.items);
        if (!ctx.ended) try ctx.gotoState(self, s_after);
    }
    try ctx.startState(self, s_after);
}

fn emitGenForTargetAssign(self: *Transpiler, fi: usize, iterator_raw: []const u8) !void {
    const raw = std.mem.trim(u8, iterator_raw, " ()[]\t\r\n");
    var has_comma = false;
    for (raw) |c| if (c == ',') { has_comma = true; break; };
    if (!has_comma) {
        const tgt = self.scoped_aliases.get(raw) orelse raw;
        const esc = try self.escapeKeyword(tgt);
        defer self.allocator.free(esc);
        const src_expr = try std.fmt.allocPrint(self.allocator, "_fitem_{d}", .{fi});
        defer self.allocator.free(src_expr);
        try emitAssignFromDyn(self, esc, src_expr);
        return;
    }
    var it = std.mem.splitSequence(u8, raw, ",");
    var idx: usize = 0;
    while (it.next()) |part_raw| {
        const part = std.mem.trim(u8, part_raw, " ()[]*\t\r\n");
        if (part.len == 0) continue;
        const tgt = self.scoped_aliases.get(part) orelse part;
        const esc = try self.escapeKeyword(tgt);
        defer self.allocator.free(esc);
        try self.emitIndent();
        try self.emit("{s} = try _fitem_{d}.getDynamicItem(Dynamic{{ .value = .{{ .i64_type = {d} }} }});\n", .{ esc, fi, idx });
        idx += 1;
    }
}
