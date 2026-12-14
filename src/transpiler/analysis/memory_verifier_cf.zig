const std = @import("std");
const ast = @import("../../core/ast.zig");
const lat = @import("memory_lattice.zig");
const ex_mod = @import("memory_verifier_expr.zig");

const Lifecycle = lat.Lifecycle;
const Env = lat.Env;

// ============================================================================
// Control-Flow Lattice Rules for Pre-Transpile MemoryVerifier
// Handles `with`, `if`/`elif`/`else`, `try`/`except`/`else`/`finally`,
// `match`/`case`, and loop back-edges (`continue`) + exits (`break`).
// ============================================================================

pub fn checkWith(self: anytype, w: anytype, env: *Env, in_strict: bool, region: usize) anyerror!@TypeOf(self.flowOk()) {
    try ex_mod.checkExpr(self, w.context_expr, env, in_strict, region);
    const managed_res = lat.classifyAlloc(w.context_expr);
    const is_ar = lat.isArenaCtx(w.context_expr);
    const child_reg = if (is_ar) blk: {
        const id = self.next_region;
        self.next_region += 1;
        break :blk id;
    } else region;
    if (is_ar) self.arena_depth += 1;
    defer if (is_ar) {
        self.arena_depth -= 1;
    };

    var child = try env.clone();
    defer child.deinit();
    if (w.as_name) |an| {
        try child.put(an, .{
            .life = .alive,
            .kind = managed_res,
            .deferred = (managed_res != .none),
            .region = child_reg,
            .declared_region = child_reg,
        });
    }
    const res = try self.checkBlock(w.body.items, &child, in_strict, child_reg);
    if (in_strict and is_ar and !res.diverges) try self.checkLeaks(&child, child_reg, env, w.span);
    var cit = child.iterator();
    while (cit.next()) |e| {
        const k = e.key_ptr.*;
        if (env.contains(k)) {
            try env.put(k, e.value_ptr.*);
        } else if (!is_ar) {
            if (w.as_name) |an| if (std.mem.eql(u8, k, an) and managed_res != .none) continue;
            try env.put(k, e.value_ptr.*);
        }
    }
    return res;
}

pub fn checkIf(self: anytype, ifs: anytype, env: *Env, in_strict: bool, region: usize) anyerror!@TypeOf(self.flowOk()) {
    try ex_mod.checkExpr(self, ifs.condition, env, in_strict, region);
    var live: std.ArrayList(Env) = .empty;
    defer {
        for (live.items) |*le| le.deinit();
        live.deinit(self.allocator);
    }
    var te = try env.clone();
    if (!(try self.checkBlock(ifs.then_branch.items, &te, in_strict, region)).diverges) try live.append(self.allocator, te) else te.deinit();
    for (ifs.elifs.items) |eb| {
        try ex_mod.checkExpr(self, eb.condition, env, in_strict, region);
        var ee = try env.clone();
        if (!(try self.checkBlock(eb.then_branch.items, &ee, in_strict, region)).diverges) try live.append(self.allocator, ee) else ee.deinit();
    }
    if (ifs.else_branch) |eb| {
        var ele = try env.clone();
        if (!(try self.checkBlock(eb.items, &ele, in_strict, region)).diverges) try live.append(self.allocator, ele) else ele.deinit();
    } else try live.append(self.allocator, try env.clone());
    if (live.items.len == 0) return .{ .diverges = true };
    try lat.joinEnvs(self.allocator, env, live.items);
    return .{};
}

pub fn checkTry(self: anytype, t: anytype, env: *Env, in_strict: bool, region: usize) anyerror!@TypeOf(self.flowOk()) {
    var pre = try env.clone();
    defer pre.deinit();
    var live: std.ArrayList(Env) = .empty;
    defer {
        for (live.items) |*le| le.deinit();
        live.deinit(self.allocator);
    }
    const pushed_fin = t.finally_branch != null;
    if (t.finally_branch) |fb| try self.active_finallies.append(self.allocator, .{ .stmts = fb.items, .loop_depth = self.loop_depth });
    const has_except = t.except_clauses.items.len > 0 or t.except_branch != null;
    var try_env = try pre.clone();
    var try_res: @TypeOf(self.flowOk()) = .{};
    {
        if (has_except) self.try_except_depth += 1;
        defer if (has_except) {
            self.try_except_depth -= 1;
        };
        try_res = try self.checkBlock(t.body.items, &try_env, in_strict, region);
    }
    if (!try_res.diverges) {
        if (t.else_branch) |eb| try_res = try self.checkBlock(eb.items, &try_env, in_strict, region);
    }
    if (!try_res.diverges) try live.append(self.allocator, try_env) else try_env.deinit();
    for (t.except_clauses.items) |ec| {
        var ee = try pre.clone();
        if (ec.except_as) |ea| try ee.put(ea, .{ .life = .alive, .declared_region = region });
        if (!(try self.checkBlock(ec.body.items, &ee, in_strict, region)).diverges) try live.append(self.allocator, ee) else ee.deinit();
    }
    if (t.except_clauses.items.len == 0) if (t.except_branch) |eb| {
        var ee = try pre.clone();
        if (t.except_as) |ea| try ee.put(ea, .{ .life = .alive, .declared_region = region });
        if (!(try self.checkBlock(eb.items, &ee, in_strict, region)).diverges) try live.append(self.allocator, ee) else ee.deinit();
    };
    const fin_entry = if (pushed_fin) self.active_finallies.pop() else null;
    if (live.items.len > 0) {
        try lat.joinEnvs(self.allocator, env, live.items);
        if (t.finally_branch) |fb| return self.checkBlock(fb.items, env, in_strict, region);
        return .{};
    }
    if (t.finally_branch) |fb| if (!(fin_entry != null and fin_entry.?.simulated)) {
        _ = try self.checkBlock(fb.items, &pre, in_strict, region);
    };
    return .{ .diverges = true };
}

pub fn checkMatch(self: anytype, m: anytype, env: *Env, in_strict: bool, region: usize) anyerror!@TypeOf(self.flowOk()) {
    try ex_mod.checkExpr(self, m.subject, env, in_strict, region);
    var live: std.ArrayList(Env) = .empty;
    defer {
        for (live.items) |*le| le.deinit();
        live.deinit(self.allocator);
    }
    var has_wildcard = false;
    for (m.cases.items) |cb| {
        if (cb.guard == null and lat.isWildcardPattern(cb.pattern)) has_wildcard = true;
        var ce = try env.clone();
        if (cb.as_name) |an| try ce.put(an, .{ .life = .alive, .declared_region = region });
        if (cb.guard) |g| try ex_mod.checkExpr(self, g, &ce, in_strict, region);
        if (!(try self.checkBlock(cb.body.items, &ce, in_strict, region)).diverges) try live.append(self.allocator, ce) else ce.deinit();
    }
    if (!has_wildcard) try live.append(self.allocator, try env.clone());
    if (live.items.len == 0) return .{ .diverges = true };
    try lat.joinEnvs(self.allocator, env, live.items);
    return .{};
}

fn checkLoopLocalLeaks(self: anytype, pre: *const std.StringHashMap(Lifecycle), snap: *const Env, in_strict: bool, span: ast.Span) anyerror!void {
    var lit = snap.iterator();
    while (lit.next()) |e| {
        if (pre.contains(e.key_ptr.*)) continue;
        const v = e.value_ptr.*;
        if (!lat.isTrackLiveLeak(v)) continue;
        if (!in_strict and !lat.isRawAllocator(v.kind)) continue;
        const sp = if (v.alloc_span.line > 0) v.alloc_span else span;
        ex_mod.failVar(self, sp, "E0601", "unbounded loop allocation leak: '{s}' allocated per iteration without release", e.key_ptr.*, "hoist allocation outside the loop, free/defer inside the loop, or pass --unsafe");
        return error.LoopMemoryLeak;
    }
}

pub fn checkLoopBody(self: anytype, body: []const *ast.Node, env: *Env, in_strict: bool, region: usize, span: ast.Span) anyerror!void {
    self.loop_depth += 1;
    var conts: std.ArrayList(Env) = .empty;
    var breaks: std.ArrayList(Env) = .empty;
    const prev_c = self.cont_envs;
    const prev_b = self.break_envs;
    self.cont_envs = &conts;
    self.break_envs = &breaks;
    defer {
        self.loop_depth -= 1;
        self.cont_envs = prev_c;
        self.break_envs = prev_b;
        for (conts.items) |*ce| ce.deinit();
        conts.deinit(self.allocator);
        for (breaks.items) |*be| be.deinit();
        breaks.deinit(self.allocator);
    }

    var pre = std.StringHashMap(Lifecycle).init(self.allocator);
    defer pre.deinit();
    var pit = env.iterator();
    while (pit.next()) |e| try pre.put(e.key_ptr.*, e.value_ptr.life);

    var zero_iter = try env.clone();
    defer zero_iter.deinit();
    var iter_env = try env.clone();
    defer iter_env.deinit();
    const r = try self.checkBlock(body, &iter_env, in_strict, region);

    var back_edges: std.ArrayList(Env) = .empty;
    defer back_edges.deinit(self.allocator);
    if (!r.diverges) try back_edges.append(self.allocator, iter_env);
    for (conts.items) |ce| try back_edges.append(self.allocator, ce);

    for (back_edges.items) |*be| {
        var oit = pre.iterator();
        while (oit.next()) |e| {
            if (e.value_ptr.* != .alive) continue;
            if (be.get(e.key_ptr.*)) |after| {
                if (after.life == .moved or after.life == .maybe_moved) {
                    ex_mod.failVar(self, span, "E0382", "value '{s}' moved in loop without reinitialization", e.key_ptr.*, "borrow inside the loop or clone per iteration (or pass --unsafe)");
                    return error.UseAfterMove;
                }
                if (lat.isRawAllocator(after.kind) and (after.life == .freed or after.life == .maybe_freed)) {
                    ex_mod.failVar(self, span, "E0384", "handle '{s}' freed inside loop without reinitialization (double-free on next iteration)", e.key_ptr.*, "free after the loop or break immediately after freeing (or pass --unsafe)");
                    return error.DoubleFree;
                }
            }
        }
        try checkLoopLocalLeaks(self, &pre, be, in_strict, span);
    }
    for (breaks.items) |*br| try checkLoopLocalLeaks(self, &pre, br, in_strict, span);

    var exits: std.ArrayList(Env) = .empty;
    defer exits.deinit(self.allocator);
    try exits.append(self.allocator, zero_iter);
    for (back_edges.items) |be| try exits.append(self.allocator, be);
    for (breaks.items) |br| try exits.append(self.allocator, br);
    try lat.joinEnvs(self.allocator, env, exits.items);
}
