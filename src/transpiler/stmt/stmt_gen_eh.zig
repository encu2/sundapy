const std = @import("std");
const Transpiler = @import("../transpiler.zig").Transpiler;
const gen = @import("stmt_gen.zig");
const ga = @import("stmt_gen_analysis.zig");
const cf = @import("stmt_gen_cf.zig");
const pat = @import("stmt_match_pattern.zig");

pub fn unwindExitsInline(ctx: *gen.GenCtx, self: *Transpiler, base: usize, is_return: bool) anyerror!void {
    if (ctx.exits.items.len <= base) return;
    var i: usize = ctx.exits.items.len;
    while (i > base) {
        i -= 1;
        switch (ctx.exits.items[i]) {
            .with_exit => |we| {
                try self.emitIndent();
                try self.emit("_ = _st._popHandler();\n", .{});
                try emitWithExitCall(self, we.wi, we.exit_method, false);
            },
            .fin_exit => |fe| {
                if (is_return) {
                    if (fe.has_yield) {
                        try self.emitIndent();
                        try self.emit("_ = _st._popHandler();\n", .{});
                        try self.emitIndent();
                        try self.emit("_st._tf_ret_{d} = true; _st._tf_rethrow_{d} = false; _st._tf_next_{d} = {d};\n", .{ fe.tid, fe.tid, fe.tid, fe.ret_target_pc });
                        try ctx.gotoState(self, fe.fin_body_pc);
                        return;
                    } else if (fe.stmts) |fstmts| {
                        try self.emitIndent();
                        try self.emit("_ = _st._popHandler();\n", .{});
                        for (fstmts) |fs| try self.transpileStmt(fs, ctx.declared_vars, ctx.strict_funcs);
                    }
                }
            },
        }
    }
}

fn emitWithExitCall(self: *Transpiler, wi: usize, exit_method: []const u8, with_err: bool) !void {
    self.label_counter += 1;
    const lid = self.label_counter;
    try self.emitIndent();
    if (with_err) {
        try self.emit("const _we_res_{d} = blk_we_{d}: {{\n", .{ lid, lid });
        try self.emitIndent();
        try self.emit("    var _ed_{d} = Dynamic.getActiveException();\n", .{lid});
        try self.emitIndent();
        try self.emit("    if (_ed_{d}.isNone()) _ed_{d} = Dynamic.makeException(_sundapy_arena.alloc, @errorName(_st._getErr(_st._caught_err_code)), &.{{}});\n", .{ lid, lid });
        try self.emitIndent();
        try self.emit("    const _et_{d} = Dynamic.initStr(@errorName(_st._getErr(_st._caught_err_code)));\n", .{lid});
        try self.emitIndent();
        try self.emit("    var _wa_{d} = [_]Dynamic{{ _et_{d}, _ed_{d}, Dynamic.initNone() }};\n", .{ lid, lid, lid });
        try self.emitIndent();
        try self.emit("    break :blk_we_{d} _st._wi_{d}.builtin_getattr(\"{s}\").builtin_call(_sundapy_arena.alloc, &_wa_{d}, null) catch Dynamic.initNone();\n", .{ lid, wi, exit_method, lid });
        try self.emitIndent();
        try self.emit("}};\n", .{});
    } else {
        try self.emit("{{ var _wa_{d} = [_]Dynamic{{ Dynamic.initNone(), Dynamic.initNone(), Dynamic.initNone() }}; _ = _st._wi_{d}.builtin_getattr(\"{s}\").builtin_call(_sundapy_arena.alloc, &_wa_{d}, null) catch Dynamic.initNone(); }}\n", .{ lid, wi, exit_method, lid });
    }
}

pub fn emitGenWith(ctx: *gen.GenCtx, self: *Transpiler, w: anytype) anyerror!void {
    try cf.emitExprYields(ctx, self, w.context_expr);
    const wi = ctx.with_slots;
    ctx.with_slots += 1;
    const s_body = ctx.allocPc();
    const s_norm = ctx.allocPc();
    const s_err = ctx.allocPc();
    const s_after = ctx.allocPc();
    const enter_m = if (w.is_async) "__aenter__" else "__enter__";
    const exit_m = if (w.is_async) "__aexit__" else "__exit__";

    self.label_counter += 1;
    const lid = self.label_counter;
    try self.emitIndent();
    try self.emit("const _wc_{d} = ", .{lid});
    try self.transpileExpr(w.context_expr);
    try self.emit(";\n", .{});
    try self.emitIndent();
    try self.emit("const _WcT_{d} = @TypeOf(_wc_{d});\n", .{ lid, lid });
    try self.emitIndent();
    try self.emit("_st._wi_{d} = if (comptime _WcT_{d} == Dynamic) _wc_{d} else if (comptime @typeInfo(_WcT_{d}) == .@\"struct\" and !@typeInfo(_WcT_{d}).@\"struct\".is_tuple) blk_wp_{d}: {{ const _wp = try _sundapy_arena.alloc.create(_WcT_{d}); _wp.* = _wc_{d}; break :blk_wp_{d} Dynamic.fromAny(_wp); }} else Dynamic.fromAny(_wc_{d});\n", .{ wi, lid, lid, lid, lid, lid, lid, lid, lid, lid });
    try self.emitIndent();
    try self.emit("var _wea_{d} = [_]Dynamic{{}};\n", .{lid});
    try self.emitIndent();
    try self.emit("const _wres_{d} = try _st._wi_{d}.builtin_getattr(\"{s}\").builtin_call(_sundapy_arena.alloc, &_wea_{d}, null);\n", .{ lid, wi, enter_m, lid });

    if (w.as_name) |as_n| {
        const tgt = self.scoped_aliases.get(as_n) orelse as_n;
        const esc = try self.escapeKeyword(tgt);
        defer self.allocator.free(esc);
        try self.emitIndent();
        try self.emit("{s} = _wres_{d};\n", .{ esc, lid });
    } else {
        try self.emitIndent();
        try self.emit("_ = _wres_{d};\n", .{lid});
    }

    try self.emitIndent();
    try self.emit("_st._pushHandler({d});\n", .{s_err});
    try ctx.exits.append(self.allocator, .{ .with_exit = .{ .wi = wi, .exit_method = exit_m } });
    try ctx.gotoState(self, s_body);

    try ctx.startState(self, s_body);
    try cf.emitGenStmts(ctx, self, w.body.items);
    _ = ctx.exits.pop();
    if (!ctx.ended) try ctx.gotoState(self, s_norm);

    try ctx.startState(self, s_norm);
    try self.emitIndent();
    try self.emit("_ = _st._popHandler();\n", .{});
    try emitWithExitCall(self, wi, exit_m, false);
    try ctx.gotoState(self, s_after);

    try ctx.startState(self, s_err);
    try emitWithExitCall(self, wi, exit_m, true);
    try self.emitIndent();
    try self.emit("if (_we_res_{d}.isTruthy()) {{ Dynamic.clearActiveException(); _st._pc = {d}; return null; }}\n", .{ self.label_counter, s_after });
    try self.emitIndent();
    try self.emit("return _st._getErr(_st._caught_err_code);\n", .{});
    ctx.ended = true;

    try ctx.startState(self, s_after);
}

pub fn emitGenMatch(ctx: *gen.GenCtx, self: *Transpiler, m: anytype) anyerror!void {
    try cf.emitExprYields(ctx, self, m.subject);
    self.label_counter += 1;
    const mid = self.label_counter;
    const s_after = ctx.allocPc();
    var case_pcs = std.ArrayList(usize).empty;
    defer case_pcs.deinit(self.allocator);
    for (m.cases.items) |_| try case_pcs.append(self.allocator, ctx.allocPc());

    try self.emitIndent();
    try self.emit("const _gm_subj_{d} = ", .{mid});
    if (self.is_strict) try self.transpileExprStrict(m.subject) else try self.transpileExpr(m.subject);
    try self.emit(";\n", .{});
    try self.emitIndent();
    try self.emit("_ = if (false) _gm_subj_{d} else {{}};\n", .{mid});

    for (m.cases.items, 0..) |cb, ci| {
        var stage_names: std.ArrayList([]const u8) = .empty;
        defer stage_names.deinit(self.allocator);
        try pat.collectUniquePatternNames(self.allocator, cb.pattern, cb.as_name, &stage_names);

        const predecl = !self.is_strict or (pat.hasOrPattern(cb.pattern) and stage_names.items.len > 0);
        const stage_prefix = try std.fmt.allocPrint(self.allocator, "_gms_{d}_{d}", .{ mid, ci });
        defer self.allocator.free(stage_prefix);
        const fail_lbl = try std.fmt.allocPrint(self.allocator, "blk_gmc_{d}_{d}", .{ mid, ci });
        defer self.allocator.free(fail_lbl);
        const subj_var = try std.fmt.allocPrint(self.allocator, "_gm_subj_{d}", .{mid});
        defer self.allocator.free(subj_var);

        try self.emitIndent();
        try self.emit("if ({s}: {{\n", .{fail_lbl});
        self.indent_level += 1;
        if (predecl) {
            for (stage_names.items, 0..) |_, si| {
                try self.emitIndent();
                try self.emit("var {s}_{d}: Dynamic = undefined;\n", .{ stage_prefix, si });
            }
        }
        try pat.emitPatternCheck(self, subj_var, cb.pattern, fail_lbl, stage_names.items, stage_prefix, predecl);
        if (cb.as_name) |as_n| {
            if (!std.mem.eql(u8, as_n, "_")) {
                for (stage_names.items, 0..) |sn, si| {
                    if (std.mem.eql(u8, sn, as_n)) {
                        try self.emitIndent();
                        if (predecl) try self.emit("{s}_{d} = Dynamic.fromAny({s});\n", .{ stage_prefix, si, subj_var }) else try self.emit("const {s}_{d} = {s};\n", .{ stage_prefix, si, subj_var });
                        break;
                    }
                }
            }
        }
        for (stage_names.items, 0..) |sn, si| {
            const tgt = self.scoped_aliases.get(sn) orelse sn;
            const esc = try self.escapeKeyword(tgt);
            defer self.allocator.free(esc);
            try self.emitIndent();
            try self.emit("{s} = try _sundapy_as_dyn({s}_{d});\n", .{ esc, stage_prefix, si });
        }
        if (cb.guard) |g| {
            try self.emitIndent();
            try self.emit("if (!_sundapy_bool(", .{});
            try self.transpileExpr(g);
            try self.emit(")) break :{s} false;\n", .{fail_lbl});
        }
        try self.emitIndent();
        try self.emit("break :{s} true;\n", .{fail_lbl});
        self.indent_level -= 1;
        try self.emitIndent();
        try self.emit("}}) {{ _st._pc = {d}; return null; }}\n", .{case_pcs.items[ci]});
    }
    try ctx.gotoState(self, s_after);

    for (m.cases.items, 0..) |cb, ci| {
        try ctx.startState(self, case_pcs.items[ci]);
        try cf.emitGenStmts(ctx, self, cb.body.items);
        if (!ctx.ended) try ctx.gotoState(self, s_after);
    }
    try ctx.startState(self, s_after);
    _ = ga.hasGenYield;
}
