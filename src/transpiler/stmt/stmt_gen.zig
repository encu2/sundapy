const std = @import("std");
const ast = @import("../../core/ast.zig");
const Transpiler = @import("../transpiler.zig").Transpiler;
const ga = @import("stmt_gen_analysis.zig");
const cf = @import("stmt_gen_cf.zig");
const closure = @import("stmt_closure.zig");

pub const hasGenYield = ga.hasGenYield;
pub const bodyHasYield = ga.sliceHasGenYield;

pub const LoopFrame = struct { continue_pc: usize, break_pc: usize, exit_base: usize };

pub const ActiveExit = union(enum) {
    with_exit: struct { wi: usize, exit_method: []const u8 },
    fin_exit: struct { tid: usize, fin_body_pc: usize, ret_target_pc: usize, has_yield: bool, stmts: ?[]const *ast.Node },
};

pub const GenCtx = struct {
    gid: usize,
    alloc: std.mem.Allocator,
    next_pc: usize = 1,
    cur_pc: usize = 0,
    state_open: bool = false,
    ended: bool = false,
    for_slots: usize = 0,
    with_slots: usize = 0,
    try_slots: usize = 0,
    sf_slots: usize = 0,
    yv_slots: usize = 0,
    active_exc_tid: ?usize = null,
    ret_done_pc: usize = 0,
    declared_vars: *std.StringHashMap(bool),
    strict_funcs: *std.StringHashMap(bool),
    loops: std.ArrayList(LoopFrame) = .empty,
    exits: std.ArrayList(ActiveExit) = .empty,
    y_aliases: std.AutoHashMap(*ast.Node, []const u8),

    pub fn allocPc(self: *GenCtx) usize {
        const p = self.next_pc;
        self.next_pc += 1;
        return p;
    }

    pub fn currentReturnTargetPc(self: *const GenCtx) usize {
        var i: usize = self.exits.items.len;
        while (i > 0) {
            i -= 1;
            if (self.exits.items[i] == .fin_exit) return self.exits.items[i].fin_exit.fin_body_pc;
        }
        return self.ret_done_pc;
    }

    pub fn startState(self: *GenCtx, t: *Transpiler, pc: usize) !void {
        if (self.state_open) {
            if (!self.ended) try self.gotoState(t, pc);
            t.indent_level -= 1;
            try t.emitIndent();
            try t.emit("}},\n", .{});
        }
        try t.emitIndent();
        try t.emit("{d} => {{\n", .{pc});
        t.indent_level += 1;
        self.cur_pc = pc;
        self.state_open = true;
        self.ended = false;
    }

    pub fn gotoState(self: *GenCtx, t: *Transpiler, target_pc: usize) !void {
        try t.emitIndent();
        try t.emit("_st._pc = {d}; return null;\n", .{target_pc});
        self.ended = true;
    }

    pub fn closeArm(self: *GenCtx, t: *Transpiler) !void {
        if (self.state_open) {
            t.indent_level -= 1;
            try t.emitIndent();
            try t.emit("}},\n", .{});
            self.state_open = false;
        }
    }
};

pub fn emitExprAsDyn(self: *Transpiler, opt_node: ?*ast.Node) anyerror!void {
    const node = opt_node orelse {
        try self.emit("Dynamic.initNone()", .{});
        return;
    };
    if (self.is_strict) {
        try self.emit("Dynamic.fromAny(", .{});
        try self.transpileExprStrict(node);
        try self.emit(")", .{});
    } else {
        try self.transpileExpr(node);
    }
}

pub fn emitCondBool(self: *Transpiler, cond: *ast.Node) anyerror!void {
    if (self.is_strict) {
        try self.emit("(blk_cb: {{ const _cv = ", .{});
        try self.transpileExprStrict(cond);
        try self.emit("; break :blk_cb if (comptime @TypeOf(_cv) == Dynamic) _cv.isTruthy() else _cv; }})", .{});
    } else {
        try self.emit("_sundapy_bool(", .{});
        try self.transpileExpr(cond);
        try self.emit(")", .{});
    }
}

pub fn transpileGenDefBody(
    self: *Transpiler,
    d: anytype,
    global_vars: ?*std.StringHashMap(bool),
    strict_funcs: *std.StringHashMap(bool),
    is_method: bool,
    is_nested: bool,
    closure_lid: usize,
    param_sources: []const []const u8,
) anyerror!void {
    self.label_counter += 1;
    const gid = self.label_counter;

    var all_vars = std.StringHashMap(bool).init(self.allocator);
    defer all_vars.deinit();
    var var_types = std.StringHashMap([]const u8).init(self.allocator);
    defer var_types.deinit();
    try ga.collectGenVars(d.body.items, &all_vars, &var_types, self.is_strict);

    for (d.params.items) |p| {
        if (is_method and std.mem.eql(u8, p.name, "self")) continue;
        try all_vars.put(p.name, true);
        if (self.is_strict) if (p.type_ann) |ta| try var_types.put(p.name, self.mapTypeCtx(d.type_params, ta));
    }
    for (d.body.items) |s| {
        if (s.* == .global_decl) {
            var it = std.mem.splitScalar(u8, s.global_decl.name, ',');
            while (it.next()) |p| _ = all_vars.remove(std.mem.trim(u8, p, " \t\r\n"));
        } else if (s.* == .nonlocal_decl) {
            var it = std.mem.splitScalar(u8, s.nonlocal_decl.name, ',');
            while (it.next()) |p| _ = all_vars.remove(std.mem.trim(u8, p, " \t\r\n"));
        }
    }

    var state_vars: std.ArrayList([]const u8) = .empty;
    defer state_vars.deinit(self.allocator);
    var vit = all_vars.keyIterator();
    while (vit.next()) |kp| {
        const nm = kp.*;
        if (self.scoped_aliases.contains(nm)) continue;
        if (global_vars) |gv| {
            var is_param = false;
            for (d.params.items) |p| if (std.mem.eql(u8, p.name, nm)) { is_param = true; break; };
            if (!is_param and gv.contains(nm)) {
                var was_gl = false;
                for (d.body.items) |s| if (s.* == .global_decl and std.mem.indexOf(u8, s.global_decl.name, nm) != null) { was_gl = true; break; };
                if (was_gl) continue;
            }
        }
        try state_vars.append(self.allocator, nm);
    }

    if (is_method) {
        try self.emitIndent();
        try self.emit("const _OuterSelf_{d} = @This();\n", .{gid});
    }

    var saved_aliases: std.ArrayList(closure.SavedAlias) = .empty;
    defer closure.restoreAliases(self, &saved_aliases);
    const prev_frame_uid = try closure.remapFrameAliases(self, gid, &saved_aliases);
    defer self.current_frame_uid = prev_frame_uid;
    if (is_method) {
        const s_al = try self.allocator.dupe(u8, "_st._cls_self");
        try saved_aliases.append(self.allocator, .{ .name = "self", .old = self.scoped_aliases.get("self"), .owned = s_al });
        try self.scoped_aliases.put("self", s_al);
    }
    var gen_declared = std.StringHashMap(bool).init(self.allocator);
    defer gen_declared.deinit();
    for (d.body.items) |s| {
        if (s.* == .global_decl or s.* == .nonlocal_decl) {
            const raw_nm = if (s.* == .global_decl) s.global_decl.name else s.nonlocal_decl.name;
            var git = std.mem.splitScalar(u8, raw_nm, ',');
            while (git.next()) |gp| {
                const cn = std.mem.trim(u8, gp, " \t\r\n");
                if (cn.len > 0) try gen_declared.put(cn, true);
            }
        }
    }
    for (state_vars.items) |sv| {
        const al = try std.fmt.allocPrint(self.allocator, "_st._v_{s}", .{sv});
        try saved_aliases.append(self.allocator, .{ .name = sv, .old = self.scoped_aliases.get(sv), .owned = al });
        try self.scoped_aliases.put(sv, al);
        try gen_declared.put(sv, true);
    }

    var ctx = GenCtx{
        .gid = gid,
        .alloc = self.allocator,
        .declared_vars = &gen_declared,
        .strict_funcs = strict_funcs,
        .y_aliases = std.AutoHashMap(*ast.Node, []const u8).init(self.allocator),
    };
    defer {
        var yit = ctx.y_aliases.valueIterator();
        while (yit.next()) |vp| self.allocator.free(vp.*);
        ctx.y_aliases.deinit();
        ctx.loops.deinit(self.allocator);
        ctx.exits.deinit(self.allocator);
    }
    ctx.ret_done_pc = ctx.allocPc();

    const orig_has_y = self.current_func_has_yield;
    const orig_in_sm = self.in_gen_sm;
    const orig_ymap = self.yield_expr_aliases;
    const orig_td = self.try_depth;
    const orig_ee = self.current_except_err;
    const orig_id = self.in_defer;
    self.current_func_has_yield = true;
    self.in_gen_sm = true;
    self.yield_expr_aliases = &ctx.y_aliases;
    self.try_depth = 0;
    self.current_except_err = null;
    self.in_defer = false;
    defer {
        self.current_func_has_yield = orig_has_y;
        self.in_gen_sm = orig_in_sm;
        self.yield_expr_aliases = orig_ymap;
        self.try_depth = orig_td;
        self.current_except_err = orig_ee;
        self.in_defer = orig_id;
    }

    const saved_out = self.out;
    self.out = .empty;
    errdefer {
        self.out.deinit(self.allocator);
        self.out = saved_out;
    }
    const base_indent = self.indent_level;
    self.indent_level += 3;
    try ctx.startState(self, 0);
    try cf.emitGenStmts(&ctx, self, d.body.items);
    if (!ctx.ended) {
        try self.emitIndent();
        try self.emit("_st._done = true; return error.StopIteration;\n", .{});
        ctx.ended = true;
    }
    try ctx.startState(self, ctx.ret_done_pc);
    try self.emitIndent();
    try self.emit("_st._done = true; return error.StopIteration;\n", .{});
    ctx.ended = true;
    try ctx.closeArm(self);
    self.indent_level = base_indent;
    const step_body = try self.out.toOwnedSlice(self.allocator);
    defer self.allocator.free(step_body);
    self.out = saved_out;

    try emitGenStructHeader(self, &ctx, d, state_vars.items, &var_types, is_method);
    try self.out.appendSlice(self.allocator, step_body);
    try emitGenStructFooter(self, &ctx, d, is_method, is_nested, closure_lid, prev_frame_uid, param_sources);
}

fn isGenParam(params: []const ast.Param, name: []const u8) bool {
    for (params) |p| if (std.mem.eql(u8, p.name, name)) return true;
    return false;
}

fn isFreshGenLocal(stmts: []const *ast.Node, name: []const u8) bool {
    for (stmts) |s| {
        switch (s.*) {
            .assign => |a| if (std.mem.eql(u8, a.target, name)) return a.value.* == .list_expr or a.value.* == .list_comp or a.value.* == .dict_expr or a.value.* == .dict_comp or a.value.* == .set_comp,
            .try_stmt => |t| if (isFreshGenLocal(t.body.items, name)) return true,
            .with_stmt => |w| if (isFreshGenLocal(w.body.items, name)) return true,
            else => {},
        }
    }
    return false;
}

fn emitGenStructHeader(self: *Transpiler, ctx: *const GenCtx, d: anytype, state_vars: []const []const u8, var_types: *const std.StringHashMap([]const u8), is_method: bool) !void {
    const gen_name = d.name;
    const has_env = self.closure_frames.items.len > 0;
    const top_fid: usize = if (has_env) self.closure_frames.items[self.closure_frames.items.len - 1] else 0;
    try self.emitIndent();
    try self.emit("const _GenState_{d} = struct {{\n", .{ctx.gid});
    self.indent_level += 1;
    try self.emitIndent();
    try self.emit("pub const __sundapy_class_name__ = \"generator\";\n", .{});
    try self.emitIndent();
    try self.emit("_alloc: std.mem.Allocator = undefined, _pc: usize = 0, _done: bool = false, _sent: Dynamic = Dynamic.initNone(), _active_sub: Dynamic = Dynamic.initNone(), _caught_err_code: u16 = 0, _handlers: [32]usize = undefined, _hsp: usize = 0,\n", .{});
    if (is_method) {
        try self.emitIndent();
        try self.emit("_cls_self: *_OuterSelf_{d},\n", .{ctx.gid});
    }
    if (has_env) {
        try self.emitIndent();
        try self.emit("_env: *_ClFrame_{d},\n", .{top_fid});
    }
    for (state_vars) |sv| {
        try self.emitIndent();
        const zt = if (self.is_strict) (var_types.get(sv) orelse "Dynamic") else "Dynamic";
        if (std.mem.eql(u8, zt, "Dynamic")) try self.emit("_v_{s}: Dynamic = Dynamic.initNone(),\n", .{sv}) else try self.emit("_v_{s}: {s} = undefined,\n", .{ sv, zt });
    }
    for (0..ctx.sf_slots) |i| { try self.emitIndent(); try self.emit("_sf_{d}: Dynamic = Dynamic.initNone(),\n", .{i}); }
    for (0..ctx.yv_slots) |i| { try self.emitIndent(); try self.emit("_yv_{d}: Dynamic = Dynamic.initNone(),\n", .{i}); }
    for (0..ctx.with_slots) |i| { try self.emitIndent(); try self.emit("_wi_{d}: Dynamic = Dynamic.initNone(),\n", .{i}); }
    for (0..ctx.for_slots) |i| { try self.emitIndent(); try self.emit("_fi_{d}_seq: bool = false, _fi_{d}_idx: usize = 0, _fi_{d}_obj: Dynamic = Dynamic.initNone(), _fi_{d}_it: Dynamic = Dynamic.initNone(),\n", .{ i, i, i, i }); }
    for (0..ctx.try_slots) |i| { try self.emitIndent(); try self.emit("_te_{d}_code: u16 = 0, _td_{d}: Dynamic = Dynamic.initNone(), _tf_ret_{d}: bool = false, _tf_rethrow_{d}: bool = false, _tf_next_{d}: usize = 0,\n", .{ i, i, i, i, i }); }

    try self.emitIndent();
    try self.emit("pub fn deinit(_st: *@This()) void {{ _ = _st.close() catch {{}}; ", .{});
    if (!self.is_strict) {
        var fresh_locals = std.StringHashMap(bool).init(self.allocator);
        defer fresh_locals.deinit();
        if (self.module_globals) |mg| {
            @import("../analysis/escape_pass2.zig").analyzeFunctionDeinitCandidates(self.allocator, d.body.items, d.params.items, mg, &self.scoped_aliases, &self.gen_funcs, &fresh_locals) catch {};
        }
        try self.emit("if (comptime @hasDecl(Dynamic, \"deinit\")) {{ ", .{});
        for (state_vars) |sv| {
            if (isGenParam(d.params.items, sv)) continue;
            if (fresh_locals.contains(sv) or isFreshGenLocal(d.body.items, sv)) {
                try self.emit("_st._v_{s}.deinit(); ", .{sv});
            }
        }
        try self.emit("}} ", .{});
    }
    try self.emit("_st._alloc.destroy(_st); }}\n", .{});
    try self.emitIndent();
    try self.emit("pub fn __iter__(_st: *@This()) Dynamic {{ return Dynamic.fromAny(_st); }}\n", .{});
    try self.emitIndent();
    try self.emit("pub fn __next__(_st: *@This()) anyerror!Dynamic {{ return _st.send(Dynamic.initNone()); }}\n", .{});
    try self.emitIndent();
    // PEP 342 / PEP 380: close() delegates to active yield-from subgen, injects GeneratorExit into active try/finally/with handlers, raises RuntimeError if generator yields!
    try self.emit("pub fn close(_st: *@This()) anyerror!Dynamic {{ if (_st._done) return Dynamic.initNone(); if (!_st._active_sub.isNone()) {{ var _sub = _st._active_sub; _st._active_sub = Dynamic.initNone(); defer if (comptime @hasDecl(Dynamic, \"deinit\")) _sub.deinit(); if (_sub.value == .zig_obj_type) {{ if (_sub.value.zig_obj_type.vtable.get_attr(_sub.value.zig_obj_type.ptr, _sub, \"close\")) |_cf| {{ _ = try _cf.builtin_call(_sundapy_arena.alloc, &.{{}}, null); }} }} }} if (_st._pc == 0) {{ _st._done = true; return Dynamic.initNone(); }} if (_st._popHandler()) |hpc| {{ const _Gex = struct {{ threadlocal var v: ?Dynamic = null; }}; if (_Gex.v == null) _Gex.v = Dynamic.makeException(_sundapy_arena.default_alloc, \"GeneratorExit\", &.{{}}); Dynamic.setActiveException(_Gex.v.?); _st._caught_err_code = @intFromError(error.GeneratorExit); _st._pc = hpc; if (_st._run()) |_| {{ _st._done = true; Dynamic.clearActiveException(); return error.RuntimeError; }} else |e| {{ _st._done = true; if (e == error.GeneratorExit or e == error.StopIteration) {{ Dynamic.clearActiveException(); return Dynamic.initNone(); }} return e; }} }} _st._done = true; return Dynamic.initNone(); }}\n", .{});
    try self.emitIndent();
    try self.emit("pub fn throw(_st: *@This(), _exc: Dynamic) anyerror!Dynamic {{ if (_st._done) return error.StopIteration; Dynamic.setActiveException(_exc); if (_st._popHandler()) |hpc| {{ _st._caught_err_code = @intFromError(error.Exception); _st._pc = hpc; return _st._run() catch |e| {{ _st._done = true; return e; }}; }} _st._done = true; return error.Exception; }}\n", .{});
    try self.emitIndent();
    try self.emit("pub fn __repr__(_st: *@This()) Dynamic {{ _ = _st; return Dynamic.initStr(\"<generator object {s}>\"); }}\n", .{gen_name});
    try self.emitIndent();
    try self.emit("pub fn __str__(_st: *@This()) Dynamic {{ return _st.__repr__(); }}\n", .{});
    try self.emitIndent();
    try self.emit("fn _pushHandler(_st: *@This(), hpc: usize) void {{ if (_st._hsp < _st._handlers.len) {{ _st._handlers[_st._hsp] = hpc; _st._hsp += 1; }} }}\n", .{});
    try self.emitIndent();
    try self.emit("fn _popHandler(_st: *@This()) ?usize {{ if (_st._hsp == 0) return null; _st._hsp -= 1; return _st._handlers[_st._hsp]; }}\n", .{});
    try self.emitIndent();
    try self.emit("pub fn send(_st: *@This(), _val: Dynamic) anyerror!Dynamic {{ if (_st._done) return error.StopIteration; if (_st._pc == 0 and !_val.isNone()) return error.TypeError; _st._sent = _val; return _st._run() catch |e| {{ _st._done = true; return e; }}; }}\n", .{});
    try self.emitIndent();
    try self.emit("fn _getErr(_: *@This(), c: u16) anyerror {{ return if (c == 0) error.RuntimeError else @errorFromInt(c); }}\n", .{});
    try self.emitIndent();
    try self.emit("fn _run(_st: *@This()) anyerror!Dynamic {{ while (true) {{ if (_st._done) return error.StopIteration; if (_st._step_one()) |mv| {{ if (mv) |v| return v; }} else |err| {{ if (_st._popHandler()) |hpc| {{ _st._caught_err_code = @intFromError(err); _st._pc = hpc; continue; }} return err; }} }} }}\n", .{});
    try self.emitIndent();
    try self.emit("fn _step_one(_st: *@This()) anyerror!?Dynamic {{\n", .{});
    self.indent_level += 1;
    if (has_env) try closure.emitFrameUnpack(self, "_st._env", ctx.gid);
    try self.emitIndent();
    try self.emit("_ = &_st; switch (_st._pc) {{\n", .{});
    self.indent_level += 1;
}

fn emitGenStructFooter(self: *Transpiler, ctx: *const GenCtx, d: anytype, is_method: bool, is_nested: bool, closure_lid: usize, outer_frame_uid: usize, param_sources: []const []const u8) !void {
    const has_env = self.closure_frames.items.len > 0;
    const top_fid: usize = if (has_env) self.closure_frames.items[self.closure_frames.items.len - 1] else 0;
    try self.emitIndent();
    try self.emit("else => {{ _st._done = true; return error.StopIteration; }},\n", .{});
    self.indent_level -= 1;
    try self.emitIndent();
    try self.emit("}}\n", .{});
    self.indent_level -= 1;
    try self.emitIndent();
    try self.emit("}}\n", .{});
    self.indent_level -= 1;
    try self.emitIndent();
    try self.emit("}};\n", .{});
    try self.emitIndent();
    try self.emit("const _st_alloc_{d} = _sundapy_arena.alloc;\n", .{ctx.gid});
    try self.emitIndent();
    try self.emit("const _st_ptr_{d} = ", .{ctx.gid});
    try @import("../driver_helper.zig").emitPropagateOpen(self);
    try self.emit("_st_alloc_{d}.create(_GenState_{d})", .{ ctx.gid, ctx.gid });
    try @import("../driver_helper.zig").emitPropagateClose(self);
    try self.emit(";\n", .{});
    try self.emitIndent();
    try self.emit("_st_ptr_{d}.* = .{{ ._alloc = _st_alloc_{d}", .{ ctx.gid, ctx.gid });
    if (is_method) try self.emit(", ._cls_self = self", .{});
    if (has_env) try self.emit(", ._env = _frame_{d}_{d}", .{ outer_frame_uid, top_fid });
    var src_idx: usize = 0;
    for (d.params.items, 0..) |p, pi| {
        if (is_method and std.mem.eql(u8, p.name, "self")) continue;
        if (is_nested) try self.emit(", ._v_{s} = __cl_p_{d}_{d}", .{ p.name, closure_lid, pi }) else try self.emit(", ._v_{s} = {s}", .{ p.name, param_sources[src_idx] });
        src_idx += 1;
    }
    try self.emit(" }};\n", .{});
    try self.emitIndent();
    try self.emit("return Dynamic.fromAny(_st_ptr_{d});\n", .{ctx.gid});
}
