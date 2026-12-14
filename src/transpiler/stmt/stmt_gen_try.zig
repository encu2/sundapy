const std = @import("std");
const Transpiler = @import("../transpiler.zig").Transpiler;
const gen = @import("stmt_gen.zig");
const ga = @import("stmt_gen_analysis.zig");
const cf = @import("stmt_gen_cf.zig");
const try_grp = @import("stmt_try_group.zig");

pub fn emitGenTry(ctx: *gen.GenCtx, self: *Transpiler, t: anytype) anyerror!void {
    if (t.finally_branch) |fb| try @import("stmt_try.zig").validateFinallyNoExit(fb.items, false);
    const tid = ctx.try_slots;
    ctx.try_slots += 1;
    const has_except = t.except_clauses.items.len > 0 or t.except_branch != null;
    const has_else = t.else_branch != null;
    const has_fin = t.finally_branch != null;

    const s_body = ctx.allocPc();
    const s_after = ctx.allocPc();
    const s_fin_norm = if (has_fin) ctx.allocPc() else s_after;
    const s_fin_err = if (has_fin) ctx.allocPc() else 0;
    const s_fin_body = if (has_fin) ctx.allocPc() else 0;
    const s_else = if (has_else) ctx.allocPc() else s_fin_norm;
    const s_exc_disp = if (has_except) ctx.allocPc() else s_fin_err;

    if (has_fin) {
        const ret_target = ctx.currentReturnTargetPc();
        const f_has_y = ga.sliceHasGenCtrl(t.finally_branch.?.items);
        try ctx.exits.append(self.allocator, .{ .fin_exit = .{
            .tid = tid,
            .fin_body_pc = s_fin_body,
            .ret_target_pc = ret_target,
            .has_yield = f_has_y,
            .stmts = t.finally_branch.?.items,
        } });
    }
    try self.emitIndent();
    try self.emit("_st._pushHandler({d});\n", .{s_exc_disp});
    try ctx.gotoState(self, s_body);

    try ctx.startState(self, s_body);
    try cf.emitGenStmts(ctx, self, t.body.items);
    if (!ctx.ended) {
        try self.emitIndent();
        try self.emit("_ = _st._popHandler();\n", .{});
        try ctx.gotoState(self, s_else);
    }

    if (has_else) {
        try ctx.startState(self, s_else);
        if (has_fin) {
            try self.emitIndent();
            try self.emit("_st._pushHandler({d});\n", .{s_fin_err});
        }
        try cf.emitGenStmts(ctx, self, t.else_branch.?.items);
        if (!ctx.ended) {
            if (has_fin) {
                try self.emitIndent();
                try self.emit("_ = _st._popHandler();\n", .{});
            }
            try ctx.gotoState(self, s_fin_norm);
        }
    }

    if (has_except) {
        try emitExceptDispatch(ctx, self, t, tid, s_exc_disp, s_fin_norm, s_fin_err, has_fin);
    }

    if (has_fin) {
        _ = ctx.exits.pop();
        try ctx.startState(self, s_fin_norm);
        try self.emitIndent();
        try self.emit("_st._tf_rethrow_{d} = false; _st._tf_ret_{d} = false; _st._tf_next_{d} = {d};\n", .{ tid, tid, tid, s_after });
        try ctx.gotoState(self, s_fin_body);

        try ctx.startState(self, s_fin_err);
        try self.emitIndent();
        try self.emit("_st._tf_rethrow_{d} = true; _st._tf_ret_{d} = false; _st._tf_next_{d} = {d};\n", .{ tid, tid, tid, s_after });
        try ctx.gotoState(self, s_fin_body);

        try ctx.startState(self, s_fin_body);
        try cf.emitGenStmts(ctx, self, t.finally_branch.?.items);
        if (!ctx.ended) {
            try self.emitIndent();
            try self.emit("if (_st._tf_rethrow_{d}) return _st._getErr(_st._caught_err_code);\n", .{tid});
            try self.emitIndent();
            try self.emit("if (_st._tf_ret_{d}) {{ _st._pc = _st._tf_next_{d}; return null; }}\n", .{ tid, tid });
            try self.emitIndent();
            try self.emit("_st._pc = _st._tf_next_{d}; return null;\n", .{tid});
            ctx.ended = true;
        }
    }
    try ctx.startState(self, s_after);
}

fn emitExceptDispatch(ctx: *gen.GenCtx, self: *Transpiler, t: anytype, tid: usize, s_exc_disp: usize, s_fin_norm: usize, s_fin_err: usize, has_fin: bool) anyerror!void {
    try ctx.startState(self, s_exc_disp);
    if (has_fin) {
        try self.emitIndent();
        try self.emit("_st._pushHandler({d});\n", .{s_fin_err});
    }
    try self.emitIndent();
    try self.emit("_st._te_{d}_code = _st._caught_err_code;\n", .{tid});
    try self.emitIndent();
    try self.emit("var _ed_{d} = Dynamic.getActiveException();\n", .{tid});
    try self.emitIndent();
    try self.emit("if (_ed_{d}.isNone()) _ed_{d} = Dynamic.makeException(_sundapy_arena.alloc, @errorName(_st._getErr(_st._te_{d}_code)), &.{{}});\n", .{ tid, tid, tid });
    try self.emitIndent();
    try self.emit("_st._td_{d} = _ed_{d};\n", .{ tid, tid });

    const orig_tid = ctx.active_exc_tid;
    ctx.active_exc_tid = tid;
    defer ctx.active_exc_tid = orig_tid;

    if (t.except_clauses.items.len > 0) {
        var c_pcs = std.ArrayList(usize).empty;
        defer c_pcs.deinit(self.allocator);
        for (t.except_clauses.items) |_| try c_pcs.append(self.allocator, ctx.allocPc());

        for (t.except_clauses.items, 0..) |c, ci| {
            if (t.is_star and c.except_type != null) {
                try emitStarMatchJump(self, tid, c.except_type.?, c.except_as, c_pcs.items[ci]);
                continue;
            }
            try emitNormalExceptCheck(self, tid, c.except_type, c.except_as, c_pcs.items[ci]);
        }
        if (has_fin) {
            try self.emitIndent();
            try self.emit("_ = _st._popHandler();\n", .{});
            try ctx.gotoState(self, s_fin_err);
        } else {
            try self.emitIndent();
            try self.emit("return _st._getErr(_st._te_{d}_code);\n", .{tid});
            ctx.ended = true;
        }
        for (t.except_clauses.items, 0..) |c, ci| {
            try ctx.startState(self, c_pcs.items[ci]);
            try cf.emitGenStmts(ctx, self, c.body.items);
            if (!ctx.ended) {
                try self.emitIndent();
                try self.emit("Dynamic.clearActiveException();\n", .{});
                if (has_fin) {
                    try self.emitIndent();
                    try self.emit("_ = _st._popHandler();\n", .{});
                }
                if (t.is_star) {
                    try self.emitIndent();
                    try self.emit("if (!_st._td_{d}.isNone() and _st._td_{d}.value == .dict_type and _st._td_{d}.value.dict_type.get(Dynamic.initStr(\"_is_eg\")) != null) {{ Dynamic.setActiveException(_st._td_{d}); return ", .{ tid, tid, tid, tid });
                    const td_nm = try std.fmt.allocPrint(self.allocator, "_st._td_{d}", .{tid});
                    defer self.allocator.free(td_nm);
                    try try_grp.emitDynExcToZigError(self, td_nm);
                    try self.emit("; }}\n", .{});
                }
                try ctx.gotoState(self, s_fin_norm);
            }
        }
    } else if (t.except_branch) |eb| {
        const c_pc = ctx.allocPc();
        try emitNormalExceptCheck(self, tid, t.except_type, t.except_as, c_pc);
        if (has_fin) {
            try self.emitIndent();
            try self.emit("_ = _st._popHandler();\n", .{});
            try ctx.gotoState(self, s_fin_err);
        } else {
            try self.emitIndent();
            try self.emit("return _st._getErr(_st._te_{d}_code);\n", .{tid});
            ctx.ended = true;
        }
        try ctx.startState(self, c_pc);
        try cf.emitGenStmts(ctx, self, eb.items);
        if (!ctx.ended) {
            try self.emitIndent();
            try self.emit("Dynamic.clearActiveException();\n", .{});
            if (has_fin) {
                try self.emitIndent();
                try self.emit("_ = _st._popHandler();\n", .{});
            }
            try ctx.gotoState(self, s_fin_norm);
        }
    }
}

fn emitNormalExceptCheck(self: *Transpiler, tid: usize, except_type: ?[]const u8, except_as: ?[]const u8, target_pc: usize) !void {
    try self.emitIndent();
    if (except_type) |raw_et| {
        const clean_et = std.mem.trim(u8, raw_et, " ()\t\r\n");
        try self.emit("if (", .{});
        var it = std.mem.splitScalar(u8, clean_et, ',');
        var first = true;
        while (it.next()) |part_raw| {
            const part = std.mem.trim(u8, part_raw, " \t\r\n");
            if (part.len == 0) continue;
            if (!first) try self.emit(" or ", .{});
            first = false;
            const short = if (std.mem.lastIndexOfScalar(u8, part, '.')) |dot| part[dot + 1 ..] else part;
            if (std.mem.eql(u8, short, "Exception")) {
                try self.emit("(!std.mem.eql(u8, @errorName(_st._getErr(_st._te_{d}_code)), \"BaseExceptionGroup\") and !std.mem.eql(u8, @errorName(_st._getErr(_st._te_{d}_code)), \"KeyboardInterrupt\") and !std.mem.eql(u8, @errorName(_st._getErr(_st._te_{d}_code)), \"SystemExit\"))", .{ tid, tid, tid });
            } else {
                try self.emit("(std.mem.eql(u8, @errorName(_st._getErr(_st._te_{d}_code)), \"{s}\") or _sundapy_exc_match(@errorName(_st._getErr(_st._te_{d}_code)), \"{s}\") or _st._td_{d}.builtin_isinstance(\"{s}\").toBool())", .{ tid, short, tid, short, tid, short });
            }
        }
        try self.emit(") {{ ", .{});
    } else {
        try self.emit("{{ ", .{});
    }
    if (except_as) |as_n| {
        const tgt = self.scoped_aliases.get(as_n) orelse as_n;
        const esc = try self.escapeKeyword(tgt);
        defer self.allocator.free(esc);
        try self.emit("{s} = _st._td_{d}; ", .{ esc, tid });
    }
    try self.emit("_st._pc = {d}; return null; }}\n", .{target_pc});
}

fn emitStarMatchJump(self: *Transpiler, tid: usize, raw_et: []const u8, except_as: ?[]const u8, target_pc: usize) !void {
    try self.emitIndent();
    try self.emit("{{ var _tn_{d} = [_][]const u8{{", .{tid});
    var it = std.mem.splitScalar(u8, std.mem.trim(u8, raw_et, " ()\t\r\n"), ',');
    var first = true;
    while (it.next()) |part_raw| {
        const part = std.mem.trim(u8, part_raw, " \t\r\n");
        if (part.len == 0) continue;
        const short = if (std.mem.lastIndexOfScalar(u8, part, '.')) |dot| part[dot + 1 ..] else part;
        if (!first) try self.emit(", ", .{});
        first = false;
        try self.emit("\"{s}\"", .{short});
    }
    try self.emit("}}; const _sp_{d} = Dynamic.splitExceptionForExceptStar(_sundapy_arena.alloc, _st._td_{d}, &_tn_{d});\n", .{ tid, tid, tid });
    try self.emitIndent();
    try self.emit("if (!_sp_{d}.matched.isNone()) {{ _st._td_{d} = _sp_{d}.rest; ", .{ tid, tid, tid });
    if (except_as) |as_n| {
        const tgt = self.scoped_aliases.get(as_n) orelse as_n;
        const esc = try self.escapeKeyword(tgt);
        defer self.allocator.free(esc);
        try self.emit("{s} = _sp_{d}.matched; ", .{ esc, tid });
    }
    try self.emit("_st._pc = {d}; return null; }} }}\n", .{target_pc});
}
