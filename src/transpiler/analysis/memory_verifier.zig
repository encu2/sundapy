const std = @import("std");
const ast = @import("../../core/ast.zig");
const diag = @import("diagnostic.zig");
const lat = @import("memory_lattice.zig");
const ex_mod = @import("memory_verifier_expr.zig");
const cf_mod = @import("memory_verifier_cf.zig");

const Env = lat.Env;
pub const FlowResult = struct { diverges: bool = false };

// ============================================================================
// SundaPy Pre-Transpile Ruthless Memory & Flow Verifier
// Flow-sensitive abstract interpretation run BEFORE Zig codegen.
// Rejects leaks, double-free, use-after-free, branch/loop moves, uninit reads,
// call aliasing conflicts, arena escapes, quadratic loop string concat (#strict),
// negative alloc sizes, and trivial infinite recursion. Bypass with `--unsafe`.
// ============================================================================

pub const ActiveFinally = struct { stmts: []const *ast.Node, loop_depth: usize, simulated: bool = false };

pub const MemoryVerifier = struct {
    allocator: std.mem.Allocator,
    file_path: []const u8,
    source: []const u8,
    is_global_strict: bool,
    next_region: usize = 1,
    next_alias_id: u32 = 1,
    loop_depth: usize = 0,
    arena_depth: usize = 0,
    in_defer: bool = false,
    in_errdefer: bool = false,
    in_fn: bool = false,
    try_except_depth: usize = 0,
    cont_envs: ?*std.ArrayList(Env) = null,
    break_envs: ?*std.ArrayList(Env) = null,
    user_defs: ?*std.StringHashMap(void) = null,
    active_finallies: std.ArrayList(ActiveFinally) = .empty,

    pub fn init(allocator: std.mem.Allocator, file_path: []const u8, source: []const u8, is_global_strict: bool) MemoryVerifier {
        return .{ .allocator = allocator, .file_path = file_path, .source = source, .is_global_strict = is_global_strict };
    }

    pub fn checkProgram(self: *MemoryVerifier, stmts: []const *ast.Node) anyerror!void {
        var env = Env.init(self.allocator);
        defer env.deinit();
        var udefs = std.StringHashMap(void).init(self.allocator);
        defer udefs.deinit();
        for (stmts) |s| if (s.* == .def_stmt) try udefs.put(s.def_stmt.name, {});
        self.user_defs = &udefs;
        defer {
            self.user_defs = null;
            self.active_finallies.deinit(self.allocator);
            self.active_finallies = .empty;
        }
        var cur_strict = self.is_global_strict;
        for (stmts) |s| {
            if (s.* == .directive_strict) {
                cur_strict = true;
                continue;
            }
            _ = try self.checkStmt(s, &env, cur_strict, 0);
        }
    }

    pub fn flowOk(_: *const MemoryVerifier) FlowResult {
        return .{};
    }

    pub fn checkBlock(self: *MemoryVerifier, stmts: []const *ast.Node, env: *Env, in_strict: bool, region: usize) anyerror!FlowResult {
        for (stmts) |s| {
            const r = try self.checkStmt(s, env, in_strict, region);
            if (r.diverges) return r;
        }
        return .{};
    }

    pub fn checkLeaks(self: *const MemoryVerifier, env: *const Env, min_region: usize, skip_outer: ?*const Env, span: ast.Span) anyerror!void {
        var it = env.iterator();
        while (it.next()) |e| {
            if (skip_outer) |so| if (so.contains(e.key_ptr.*)) continue;
            const v = e.value_ptr.*;
            if (v.declared_region < min_region or !lat.isTrackLiveLeak(v)) continue;
            if (self.loop_depth == 0 and v.kind == .gpu_alloc) continue;
            const sp = if (v.alloc_span.line > 0) v.alloc_span else span;
            const code = if (self.loop_depth > 0) "E0601" else "E0603";
            ex_mod.failVar(self, sp, code, "memory/resource leak: '{s}' is not freed/closed on all exit paths", e.key_ptr.*, "release with free()/gpu.free()/close(), wrap in `with`/`defer`, return it, or pass --unsafe");
            return if (self.loop_depth > 0) error.LoopMemoryLeak else error.ResourceLeak;
        }
    }

    fn checkTrivialInfiniteRecursion(self: *const MemoryVerifier, fn_name: []const u8, body: []const *ast.Node, span: ast.Span) anyerror!void {
        for (body) |s| {
            switch (s.*) {
                .if_stmt, .match_stmt, .while_stmt, .for_stmt, .try_stmt => return,
                .return_stmt => |r| {
                    if (r.value) |v| if (lat.callsSelf(v, fn_name)) {
                        ex_mod.failVar(self, span, "E0606", "unconditional infinite recursion in #strict function '{s}'", fn_name, "add a terminating base case before calling recursively (or pass --unsafe)");
                        return error.UnboundedRecursion;
                    };
                    return;
                },
                else => if (lat.callsSelf(s, fn_name)) {
                    ex_mod.failVar(self, span, "E0606", "unconditional infinite recursion in #strict function '{s}'", fn_name, "add a terminating base case before calling recursively (or pass --unsafe)");
                    return error.UnboundedRecursion;
                },
            }
        }
    }

    fn runActiveFinallies(self: *MemoryVerifier, env: *Env, in_strict: bool, region: usize, min_loop_depth: ?usize) anyerror!void {
        var popped: std.ArrayList(ActiveFinally) = .empty;
        defer {
            while (popped.items.len > 0) {
                const it = popped.pop().?;
                self.active_finallies.append(self.allocator, it) catch {};
            }
            popped.deinit(self.allocator);
        }
        while (self.active_finallies.items.len > 0) {
            const top = self.active_finallies.items[self.active_finallies.items.len - 1];
            if (min_loop_depth) |mld| if (top.loop_depth < mld) break;
            var item = self.active_finallies.pop().?;
            item.simulated = true;
            try popped.append(self.allocator, item);
            _ = try self.checkBlock(item.stmts, env, in_strict, region);
        }
    }

    fn checkStmt(self: *MemoryVerifier, stmt: *const ast.Node, env: *Env, in_strict: bool, region: usize) anyerror!FlowResult {
        switch (stmt.*) {
            .def_stmt => |d| {
                if (self.user_defs) |ud| try ud.put(d.name, {});
                const fn_strict = in_strict or d.is_strict;
                if (fn_strict) try self.checkTrivialInfiniteRecursion(d.name, d.body.items, d.span);
                var fn_env = Env.init(self.allocator);
                defer fn_env.deinit();
                for (d.params.items) |p| {
                    try fn_env.put(p.name, .{
                        .life = .alive,
                        .is_copy = if (p.type_ann) |ta| lat.isCopyType(ta) else false,
                        .is_str = if (p.type_ann) |ta| lat.isStrType(ta) else false,
                    });
                }
                const saved = .{ self.in_fn, self.loop_depth, self.arena_depth, self.try_except_depth, self.cont_envs, self.break_envs, self.active_finallies };
                self.in_fn = true;
                self.loop_depth = 0;
                self.arena_depth = 0;
                self.try_except_depth = 0;
                self.cont_envs = null;
                self.break_envs = null;
                self.active_finallies = .empty;
                defer {
                    self.active_finallies.deinit(self.allocator);
                    self.in_fn = saved[0];
                    self.loop_depth = saved[1];
                    self.arena_depth = saved[2];
                    self.try_except_depth = saved[3];
                    self.cont_envs = saved[4];
                    self.break_envs = saved[5];
                    self.active_finallies = saved[6];
                }
                const res = try self.checkBlock(d.body.items, &fn_env, fn_strict, 0);
                if (fn_strict and !res.diverges) try self.checkLeaks(&fn_env, 0, null, d.span);
            },
            .class_stmt => |c| for (c.methods.items) |m| if (m.* == .def_stmt) {
                _ = try self.checkStmt(m, env, in_strict, 0);
            },
            .ann_decl => |ad| if (!env.contains(ad.target)) {
                try env.put(ad.target, .{
                    .life = .uninit,
                    .is_copy = if (ad.type_ann) |ta| lat.isCopyType(ta) else false,
                    .is_str = if (ad.type_ann) |ta| lat.isStrType(ta) else false,
                    .declared_region = region,
                });
            },
            .assign => |a| try self.checkAssign(a, env, in_strict, region),
            .const_assign => |ca| {
                try ex_mod.checkExpr(self, ca.value, env, in_strict, region);
                const ak = lat.classifyAlloc(ca.value);
                const aid: u32 = if (ak != .none) blk: { const id = self.next_alias_id; self.next_alias_id += 1; break :blk id; } else 0;
                try env.put(ca.target, .{
                    .life = .alive,
                    .kind = ak,
                    .alias_id = aid,
                    .is_copy = if (ca.type_ann) |ta| lat.isCopyType(ta) else false,
                    .is_str = if (ca.type_ann) |ta| lat.isStrType(ta) else false,
                    .declared_region = region,
                    .alloc_span = ca.span,
                });
            },
            .tuple_assign => |ta| {
                try ex_mod.checkExpr(self, ta.value, env, in_strict, region);
                lat.markEscaped(ta.value, env);
                for (ta.targets.items) |t| if (t.* == .identifier) try env.put(t.identifier.name, .{ .life = .alive, .declared_region = region });
            },
            .chained_assign => |ca| {
                try ex_mod.checkExpr(self, ca.value, env, in_strict, region);
                lat.markEscaped(ca.value, env);
                for (ca.targets.items) |t| if (t.* == .identifier) try env.put(t.identifier.name, .{ .life = .alive, .declared_region = region });
            },
            .setattr => |sa| {
                try ex_mod.checkExpr(self, sa.target, env, in_strict, region);
                try ex_mod.checkExpr(self, sa.value, env, in_strict, region);
                lat.markEscaped(sa.value, env);
                if (in_strict) try ex_mod.checkArenaEscapeStore(self, sa.target, sa.value, env, region, sa.span, "arena-scoped value escapes via attribute assignment");
            },
            .subscript_assign => |sa| {
                try ex_mod.checkExpr(self, sa.target, env, in_strict, region);
                try ex_mod.checkExpr(self, sa.index, env, in_strict, region);
                try ex_mod.checkExpr(self, sa.value, env, in_strict, region);
                lat.markEscaped(sa.value, env);
                if (in_strict) try ex_mod.checkArenaEscapeStore(self, sa.target, sa.value, env, region, sa.span, "arena-scoped value escapes via container store");
            },
            .slice_assign => |sa| {
                try ex_mod.checkExpr(self, sa.target, env, in_strict, region);
                if (sa.start) |st| try ex_mod.checkExpr(self, st, env, in_strict, region);
                if (sa.stop) |sp| try ex_mod.checkExpr(self, sp, env, in_strict, region);
                if (sa.step) |sk| try ex_mod.checkExpr(self, sk, env, in_strict, region);
                try ex_mod.checkExpr(self, sa.value, env, in_strict, region);
                lat.markEscaped(sa.value, env);
                if (in_strict) try ex_mod.checkArenaEscapeStore(self, sa.target, sa.value, env, region, sa.span, "arena-scoped value escapes via slice store");
            },
            .del_stmt => |ds| {
                if (ds.target.* == .identifier) {
                    if (in_strict) {
                        if (env.getPtr(ds.target.identifier.name)) |info| {
                            if (info.kind == .none) info.life = .freed;
                        }
                    }
                } else try ex_mod.checkExpr(self, ds.target, env, in_strict, region);
            },
            .assert_stmt => |as| {
                try ex_mod.checkExpr(self, as.condition, env, in_strict, region);
                if (as.message) |m| try ex_mod.checkExpr(self, m, env, in_strict, region);
            },
            .yield_stmt => |ys| if (ys.value) |yv| {
                try ex_mod.checkExpr(self, yv, env, in_strict, region);
                lat.markEscaped(yv, env);
            },
            .return_stmt => |r| {
                if (r.value) |v| {
                    try ex_mod.checkExpr(self, v, env, in_strict, region);
                    if (in_strict and lat.exprRegion(v, env, region) > 0) {
                        diag.emit(self.file_path, self.source, r.span, .err, "E0597", "cannot return arena-scoped reference (including inside tuple/list)", "copy to an outer buffer or return a primitive value (or pass --unsafe)");
                        return error.DanglingArenaReference;
                    }
                    lat.markEscaped(v, env);
                }
                if (self.active_finallies.items.len > 0) {
                    var ret_env = try env.clone();
                    defer ret_env.deinit();
                    try self.runActiveFinallies(&ret_env, in_strict, region, null);
                    if (in_strict and self.in_fn) try self.checkLeaks(&ret_env, 0, null, r.span);
                } else if (in_strict and self.in_fn) {
                    try self.checkLeaks(env, 0, null, r.span);
                }
                return .{ .diverges = true };
            },
            .raise_stmt => |rs| {
                if (rs.value) |rv| try ex_mod.checkExpr(self, rv, env, in_strict, region);
                if (rs.from_exc) |fe| try ex_mod.checkExpr(self, fe, env, in_strict, region);
                if (self.try_except_depth == 0 and self.active_finallies.items.len > 0) {
                    var re_env = try env.clone();
                    defer re_env.deinit();
                    try self.runActiveFinallies(&re_env, in_strict, region, null);
                }
                return .{ .diverges = true };
            },
            .break_stmt => {
                if (self.break_envs) |be| {
                    var be_env = try env.clone();
                    errdefer be_env.deinit();
                    try self.runActiveFinallies(&be_env, in_strict, region, self.loop_depth);
                    try be.append(self.allocator, be_env);
                }
                return .{ .diverges = true };
            },
            .continue_stmt => {
                if (self.cont_envs) |ce| {
                    var ce_env = try env.clone();
                    errdefer ce_env.deinit();
                    try self.runActiveFinallies(&ce_env, in_strict, region, self.loop_depth);
                    try ce.append(self.allocator, ce_env);
                }
                return .{ .diverges = true };
            },
            .if_stmt => |ifs| return cf_mod.checkIf(self, ifs, env, in_strict, region),
            .while_stmt => |w| {
                try ex_mod.checkExpr(self, w.condition, env, in_strict, region);
                try cf_mod.checkLoopBody(self, w.body.items, env, in_strict, region, w.span);
                if (w.else_body) |eb| _ = try self.checkBlock(eb.items, env, in_strict, region);
            },
            .for_stmt => |f| {
                try ex_mod.checkExpr(self, f.iterable, env, in_strict, region);
                var body_env = try env.clone();
                defer body_env.deinit();
                try ex_mod.bindIterNames(f.iterator, &body_env, region);
                try cf_mod.checkLoopBody(self, f.body.items, &body_env, in_strict, region, f.span);
                var oit = env.iterator();
                while (oit.next()) |e| if (body_env.get(e.key_ptr.*)) |bv| { e.value_ptr.* = bv; };
                if (f.else_body) |eb| _ = try self.checkBlock(eb.items, env, in_strict, region);
            },
            .with_stmt => |w| return cf_mod.checkWith(self, w, env, in_strict, region),
            .defer_stmt => |ds| {
                const prev = self.in_defer;
                self.in_defer = true;
                defer self.in_defer = prev;
                _ = try self.checkBlock(ds.body.items, env, in_strict, region);
            },
            .errdefer_stmt => |eds| {
                const prev = self.in_errdefer;
                self.in_errdefer = true;
                defer self.in_errdefer = prev;
                _ = try self.checkBlock(eds.body.items, env, in_strict, region);
            },
            .try_stmt => |t| return cf_mod.checkTry(self, t, env, in_strict, region),
            .match_stmt => |m| return cf_mod.checkMatch(self, m, env, in_strict, region),
            .compound_stmt => |cs| return self.checkBlock(cs.items.items, env, in_strict, region),
            else => {
                try ex_mod.checkExpr(self, stmt, env, in_strict, region);
                if (lat.isRawAllocator(lat.classifyAlloc(stmt)) and (self.loop_depth > 0 or (in_strict and self.in_fn))) {
                    const code = if (self.loop_depth > 0) "E0601" else "E0603";
                    diag.emit(self.file_path, self.source, ast.nodeSpan(stmt), .err, code, "discarded raw allocation leaks memory immediately", "assign the handle and free it (or pass --unsafe)");
                    return if (self.loop_depth > 0) error.LoopMemoryLeak else error.ResourceLeak;
                }
            },
        }
        return .{};
    }

    fn checkAssign(self: *MemoryVerifier, a: anytype, env: *Env, in_strict: bool, region: usize) anyerror!void {
        if (in_strict and a.value.* == .call and a.value.call.callee.* == .identifier and
            a.value.call.args.items.len == 1 and a.value.call.args.items[0].* == .identifier and
            std.mem.eql(u8, a.value.call.callee.identifier.name, "move"))
        {
            const sn = a.value.call.args.items[0].identifier.name;
            try ex_mod.checkReadVar(self, sn, a.span, env, in_strict);
            if (env.getPtr(sn)) |sv| {
                const sk = sv.kind;
                const sr = sv.region;
                const said = sv.alias_id;
                if (!std.mem.eql(u8, a.target, sn)) if (env.get(a.target)) |prev| {
                    if (lat.isRawAllocator(prev.kind) and lat.isTrackLiveLeak(prev) and self.in_fn and prev.alias_id != said and !lat.hasOtherLiveAlias(env, a.target, prev.alias_id)) {
                        ex_mod.failVar(self, a.span, "E0604", "overwriting live allocated handle '{s}' without freeing it first", a.target, "free the previous handle before reassigning, or pass --unsafe");
                        return error.OverwriteOwnedHandle;
                    }
                };
                sv.life = .moved;
                sv.escaped = true;
                try env.put(a.target, .{ .life = .alive, .kind = sk, .alias_id = said, .region = sr, .declared_region = region, .alloc_span = a.span });
                return;
            }
        }
        try ex_mod.checkExpr(self, a.value, env, in_strict, region);
        var alloc_kind = lat.classifyAlloc(a.value);
        var new_alias: u32 = 0;
        if (alloc_kind != .none) {
            new_alias = self.next_alias_id;
            self.next_alias_id += 1;
        } else if (a.value.* == .identifier) {
            if (env.get(a.value.identifier.name)) |sv| if (sv.alias_id != 0) {
                alloc_kind = sv.kind;
                new_alias = sv.alias_id;
            };
        }
        if (env.get(a.target)) |prev| {
            if (lat.isRawAllocator(prev.kind) and lat.isTrackLiveLeak(prev) and self.in_fn and
                (new_alias == 0 or new_alias != prev.alias_id) and !lat.hasOtherLiveAlias(env, a.target, prev.alias_id))
            {
                ex_mod.failVar(self, a.span, "E0604", "overwriting live allocated handle '{s}' without freeing it first", a.target, "free the previous handle before reassigning, or pass --unsafe");
                return error.OverwriteOwnedHandle;
            }
        }
        const cp = if (a.type_ann) |ta| lat.isCopyType(ta) else (if (env.get(a.target)) |ex| ex.is_copy else false);
        const is_s = if (a.type_ann) |ta| lat.isStrType(ta) else (if (env.get(a.target)) |ex| ex.is_str else false);
        if (in_strict and self.loop_depth > 0 and self.arena_depth == 0 and is_s and a.value.* == .binary and std.mem.eql(u8, a.value.binary.op, "+")) {
            const self_ref = (a.value.binary.left.* == .identifier and std.mem.eql(u8, a.value.binary.left.identifier.name, a.target)) or
                (a.value.binary.right.* == .identifier and std.mem.eql(u8, a.value.binary.right.identifier.name, a.target));
            if (self_ref) {
                diag.emit(self.file_path, self.source, a.span, .err, "E0602", "quadratic heap allocation: string concat inside #strict loop without arena", "wrap the loop in `with arena():`, preallocate a buffer, or pass --unsafe");
                return error.LoopQuadraticAlloc;
            }
        }
        const rhs_reg = if (cp) 0 else lat.exprRegion(a.value, env, region);
        if (env.getPtr(a.target)) |ex| {
            if (in_strict and !cp and rhs_reg > ex.declared_region) {
                diag.emit(self.file_path, self.source, a.span, .err, "E0597", "arena-scoped reference escapes into outer variable", "keep arena references inside `with arena():` (or pass --unsafe)");
                return error.DanglingArenaReference;
            }
            ex.* = .{ .life = .alive, .kind = alloc_kind, .alias_id = new_alias, .region = rhs_reg, .declared_region = ex.declared_region, .is_copy = cp, .is_str = is_s, .alloc_span = a.span };
        } else {
            try env.put(a.target, .{ .life = .alive, .kind = alloc_kind, .alias_id = new_alias, .region = rhs_reg, .declared_region = region, .is_copy = cp, .is_str = is_s, .alloc_span = a.span });
        }
    }
};
