const std = @import("std");
const ast = @import("../../core/ast.zig");
const diag = @import("diagnostic.zig");

const RegionInfo = struct {
    declared_region: usize,
    origin_region: usize,
    is_copy: bool,
    moved: bool = false,
    moved_span: ast.Span = .{},
    imm_borrows: usize = 0,
    mut_borrowed: bool = false,
    borrow_of: ?[]const u8 = null,
    is_mut_borrow: bool = false,
    is_arena_handle: bool = false,
};

fn isCopyPrimitiveType(raw: []const u8) bool {
    const t = std.mem.trim(u8, raw, " \t");
    if (std.mem.eql(u8, t, "int") or std.mem.eql(u8, t, "float") or
        std.mem.eql(u8, t, "bool") or std.mem.eql(u8, t, "f32") or
        std.mem.eql(u8, t, "f64") or std.mem.eql(u8, t, "void") or
        std.mem.eql(u8, t, "None")) return true;
    if (t.len >= 2 and (t[0] == 'i' or t[0] == 'u')) {
        for (t[1..]) |ch| if (ch < '0' or ch > '9') return false;
        return true;
    }
    return false;
}

fn isArenaContextExpr(node: *const ast.Node) bool {
    if (node.* != .call or node.call.callee.* != .identifier) return false;
    const nm = node.call.callee.identifier.name;
    return std.mem.eql(u8, nm, "arena") or std.mem.eql(u8, nm, "fixed_arena") or std.mem.eql(u8, nm, "py_scope");
}

fn exprAllocatesInArena(node: *const ast.Node) bool {
    return switch (node.*) {
        .fstring, .list_expr, .dict_expr, .list_comp, .dict_comp, .set_comp => true,
        .binary => |b| std.mem.eql(u8, b.op, "*") and (b.left.* == .list_expr or b.right.* == .list_expr),
        .call => |c| blk: {
            if (c.callee.* == .identifier) {
                const nm = c.callee.identifier.name;
                if (std.mem.eql(u8, nm, "list") or std.mem.eql(u8, nm, "dict") or
                    std.mem.eql(u8, nm, "set") or std.mem.eql(u8, nm, "str")) break :blk true;
            }
            break :blk false;
        },
        else => false,
    };
}

pub const OwnershipChecker = struct {
    allocator: std.mem.Allocator,
    file_path: []const u8,
    source: []const u8,
    is_global_strict: bool,
    next_region_id: usize = 1,

    pub fn init(allocator: std.mem.Allocator, file_path: []const u8, source: []const u8, is_global_strict: bool) OwnershipChecker {
        return .{
            .allocator = allocator,
            .file_path = file_path,
            .source = source,
            .is_global_strict = is_global_strict,
        };
    }

    pub fn checkProgram(self: *OwnershipChecker, stmts: []const *ast.Node) anyerror!void {
        var vars = std.StringHashMap(RegionInfo).init(self.allocator);
        defer vars.deinit();
        var cur_strict = self.is_global_strict;
        for (stmts) |s| {
            if (s.* == .directive_strict) {
                cur_strict = true;
                continue;
            }
            try self.checkStmt(s, &vars, cur_strict, 0);
        }
    }

    fn checkBlock(self: *OwnershipChecker, stmts: []const *ast.Node, vars: *std.StringHashMap(RegionInfo), in_strict: bool, cur_region: usize) anyerror!void {
        for (stmts) |s| try self.checkStmt(s, vars, in_strict, cur_region);
    }

    fn releaseBorrowsOfRegion(vars: *std.StringHashMap(RegionInfo), ending_region: usize) void {
        var it = vars.iterator();
        while (it.next()) |e| {
            if (e.value_ptr.declared_region == ending_region) {
                if (e.value_ptr.borrow_of) |owner| {
                    if (vars.getPtr(owner)) |ov| {
                        if (e.value_ptr.is_mut_borrow) ov.mut_borrowed = false
                        else if (ov.imm_borrows > 0) ov.imm_borrows -= 1;
                    }
                }
            }
        }
    }

    fn checkStmt(self: *OwnershipChecker, stmt: *const ast.Node, vars: *std.StringHashMap(RegionInfo), in_strict: bool, cur_region: usize) anyerror!void {
        switch (stmt.*) {
            .def_stmt => |d| {
                const fn_strict = in_strict or d.is_strict;
                var fn_vars = std.StringHashMap(RegionInfo).init(self.allocator);
                defer fn_vars.deinit();
                for (d.params.items) |p| {
                    const is_cp = if (p.type_ann) |ta| isCopyPrimitiveType(ta) else false;
                    try fn_vars.put(p.name, .{ .declared_region = 0, .origin_region = 0, .is_copy = is_cp });
                }
                try self.checkBlock(d.body.items, &fn_vars, fn_strict, 0);
            },
            .class_stmt => |c| {
                for (c.methods.items) |m| {
                    if (m.* == .def_stmt) try self.checkStmt(m, vars, in_strict, 0);
                }
            },
            .with_stmt => |w| {
                try self.checkExprUse(w.context_expr, vars, in_strict, cur_region);
                const is_arena = isArenaContextExpr(w.context_expr);
                const child_region = if (is_arena) blk: {
                    const rid = self.next_region_id;
                    self.next_region_id += 1;
                    break :blk rid;
                } else cur_region;

                var child_vars = try vars.clone();
                defer child_vars.deinit();
                if (w.as_name) |an| {
                    try child_vars.put(an, .{
                        .declared_region = child_region,
                        .origin_region = child_region,
                        .is_copy = false,
                        .is_arena_handle = is_arena,
                    });
                }
                try self.checkBlock(w.body.items, &child_vars, in_strict, child_region);
                releaseBorrowsOfRegion(&child_vars, child_region);
            },
            .assign => |a| {
                if (!in_strict) return;
                // Check affine move(x), borrow(x), borrow_mut(x)
                if (a.value.* == .call and a.value.call.callee.* == .identifier and a.value.call.args.items.len == 1) {
                    const cname = a.value.call.callee.identifier.name;
                    const arg0 = a.value.call.args.items[0];
                    if (std.mem.eql(u8, cname, "move") and arg0.* == .identifier) {
                        const src_name = arg0.identifier.name;
                        const src_info = vars.getPtr(src_name) orelse return;
                        if (src_info.moved) {
                            var mbuf: [160]u8 = undefined;
                            const msg = std.fmt.bufPrint(&mbuf, "use of moved value '{s}'", .{src_name}) catch "use of moved value";
                            diag.emit(self.file_path, self.source, a.span, .err, "E0382", msg, "value was already moved; clone or borrow instead");
                            return error.UseAfterMove;
                        }
                        if (src_info.mut_borrowed or src_info.imm_borrows > 0) {
                            diag.emit(self.file_path, self.source, a.span, .err, "E0502", "cannot move value while it is borrowed", "end active borrows before moving");
                            return error.BorrowConflict;
                        }
                        const src_origin = src_info.origin_region;
                        const src_copy = src_info.is_copy;
                        src_info.moved = true;
                        src_info.moved_span = a.span;
                        try self.bindAssignTarget(a.target, a.type_ann, src_origin, src_copy, null, false, vars, cur_region, a.span);
                        return;
                    }
                    if ((std.mem.eql(u8, cname, "borrow") or std.mem.eql(u8, cname, "borrow_mut")) and arg0.* == .identifier) {
                        const is_mut = std.mem.eql(u8, cname, "borrow_mut");
                        const src_name = arg0.identifier.name;
                        const src_info = vars.getPtr(src_name) orelse return;
                        if (src_info.moved) {
                            diag.emit(self.file_path, self.source, a.span, .err, "E0382", "cannot borrow moved value", "value was already moved");
                            return error.UseAfterMove;
                        }
                        if (is_mut and (src_info.mut_borrowed or src_info.imm_borrows > 0)) {
                            diag.emit(self.file_path, self.source, a.span, .err, "E0502", "cannot borrow as mutable while already borrowed", "drop existing borrows before taking a mutable borrow");
                            return error.BorrowConflict;
                        }
                        if (!is_mut and src_info.mut_borrowed) {
                            diag.emit(self.file_path, self.source, a.span, .err, "E0502", "cannot borrow as immutable while mutably borrowed", "end the mutable borrow first");
                            return error.BorrowConflict;
                        }
                        if (is_mut) src_info.mut_borrowed = true else src_info.imm_borrows += 1;
                        try self.bindAssignTarget(a.target, a.type_ann, src_info.origin_region, false, src_name, is_mut, vars, cur_region, a.span);
                        return;
                    }
                }

                try self.checkExprUse(a.value, vars, in_strict, cur_region);
                if (vars.getPtr(a.target)) |existing| {
                    if (existing.mut_borrowed or existing.imm_borrows > 0) {
                        diag.emit(self.file_path, self.source, a.span, .err, "E0502", "cannot reassign variable while it is borrowed", null);
                        return error.BorrowConflict;
                    }
                }
                const is_cp = if (a.type_ann) |ta| isCopyPrimitiveType(ta) else blk: {
                    if (vars.get(a.target)) |ex| break :blk ex.is_copy;
                    break :blk false;
                };
                const rhs_origin = self.exprOriginRegion(a.value, vars, cur_region, is_cp);
                try self.bindAssignTarget(a.target, a.type_ann, rhs_origin, is_cp, null, false, vars, cur_region, a.span);
            },
            .return_stmt => |r| {
                if (!in_strict) return;
                if (r.value) |v| {
                    try self.checkExprUse(v, vars, in_strict, cur_region);
                    const origin = self.exprOriginRegion(v, vars, cur_region, false);
                    if (origin > 0) {
                        diag.emit(self.file_path, self.source, r.span, .err, "E0597", "cannot return arena-scoped value: borrowed/allocated data does not live long enough", "copy into an outer buffer or return a primitive value instead");
                        return error.DanglingArenaReference;
                    }
                }
            },
            .if_stmt => |ifs| {
                try self.checkExprUse(ifs.condition, vars, in_strict, cur_region);
                var t_vars = try vars.clone();
                defer t_vars.deinit();
                try self.checkBlock(ifs.then_branch.items, &t_vars, in_strict, cur_region);
                for (ifs.elifs.items) |eb| {
                    try self.checkExprUse(eb.condition, vars, in_strict, cur_region);
                    var e_vars = try vars.clone();
                    defer e_vars.deinit();
                    try self.checkBlock(eb.then_branch.items, &e_vars, in_strict, cur_region);
                }
                if (ifs.else_branch) |eb| {
                    var el_vars = try vars.clone();
                    defer el_vars.deinit();
                    try self.checkBlock(eb.items, &el_vars, in_strict, cur_region);
                }
            },
            .while_stmt => |w| {
                try self.checkExprUse(w.condition, vars, in_strict, cur_region);
                try self.checkBlock(w.body.items, vars, in_strict, cur_region);
                if (w.else_body) |eb| try self.checkBlock(eb.items, vars, in_strict, cur_region);
            },
            .for_stmt => |f| {
                try self.checkExprUse(f.iterable, vars, in_strict, cur_region);
                var l_vars = try vars.clone();
                defer l_vars.deinit();
                try self.checkBlock(f.body.items, &l_vars, in_strict, cur_region);
            },
            .try_stmt => |t| {
                try self.checkBlock(t.body.items, vars, in_strict, cur_region);
                for (t.except_clauses.items) |ec| try self.checkBlock(ec.body.items, vars, in_strict, cur_region);
                if (t.finally_branch) |fb| try self.checkBlock(fb.items, vars, in_strict, cur_region);
            },
            .match_stmt => |m| {
                try self.checkExprUse(m.subject, vars, in_strict, cur_region);
                for (m.cases.items) |cb| try self.checkBlock(cb.body.items, vars, in_strict, cur_region);
            },
            .defer_stmt => |ds| try self.checkBlock(ds.body.items, vars, in_strict, cur_region),
            .errdefer_stmt => |eds| try self.checkBlock(eds.body.items, vars, in_strict, cur_region),
            .compound_stmt => |cs| try self.checkBlock(cs.items.items, vars, in_strict, cur_region),
            else => try self.checkExprUse(stmt, vars, in_strict, cur_region),
        }
    }

    fn bindAssignTarget(
        self: *const OwnershipChecker,
        target: []const u8,
        type_ann: ?[]const u8,
        rhs_origin: usize,
        is_copy: bool,
        borrow_of: ?[]const u8,
        is_mut_borrow: bool,
        vars: *std.StringHashMap(RegionInfo),
        cur_region: usize,
        span: ast.Span,
    ) !void {
        _ = type_ann;
        if (vars.getPtr(target)) |existing| {
            if (!is_copy and rhs_origin > existing.declared_region) {
                diag.emit(self.file_path, self.source, span, .err, "E0597", "arena-scoped reference escapes into an outer lifetime", "keep arena references inside the `with arena():` block");
                return error.DanglingArenaReference;
            }
            existing.origin_region = if (is_copy) 0 else rhs_origin;
            existing.moved = false;
            existing.borrow_of = borrow_of;
            existing.is_mut_borrow = is_mut_borrow;
        } else {
            try vars.put(target, .{
                .declared_region = cur_region,
                .origin_region = if (is_copy) 0 else rhs_origin,
                .is_copy = is_copy,
                .borrow_of = borrow_of,
                .is_mut_borrow = is_mut_borrow,
            });
        }
    }

    fn exprOriginRegion(self: *const OwnershipChecker, node: *const ast.Node, vars: *const std.StringHashMap(RegionInfo), cur_region: usize, target_is_copy: bool) usize {
        if (target_is_copy) return 0;
        return switch (node.*) {
            .number, .integer, .float, .string, .bytes_lit, .none, .ellipsis => 0,
            .binary => |b| blk: {
                if (cur_region > 0 and exprAllocatesInArena(node)) break :blk cur_region;
                const lr = self.exprOriginRegion(b.left, vars, cur_region, false);
                const rr = self.exprOriginRegion(b.right, vars, cur_region, false);
                // Arithmetic on primitives produces a copy value
                if (lr == 0 and rr == 0) break :blk 0;
                break :blk @max(lr, rr);
            },
            .subscript => 0, // indexing a primitive slice yields a copyable element
            .method_call => 0, // primitive query methods like fa.query_capacity()
            .identifier => |id| blk: {
                if (vars.get(id.name)) |info| {
                    if (info.is_copy) break :blk 0;
                    break :blk info.origin_region;
                }
                break :blk 0;
            },
            else => if (cur_region > 0 and exprAllocatesInArena(node)) cur_region else 0,
        };
    }

    fn checkExprUse(self: *const OwnershipChecker, node: *const ast.Node, vars: *std.StringHashMap(RegionInfo), in_strict: bool, cur_region: usize) anyerror!void {
        if (!in_strict) return;
        switch (node.*) {
            .identifier => |id| {
                if (vars.get(id.name)) |info| {
                    if (info.moved) {
                        var mbuf: [160]u8 = undefined;
                        const msg = std.fmt.bufPrint(&mbuf, "use of moved value '{s}'", .{id.name}) catch "use of moved value";
                        diag.emit(self.file_path, self.source, id.span, .err, "E0382", msg, "value was moved earlier and can no longer be used");
                        return error.UseAfterMove;
                    }
                }
            },
            .call => |c| {
                if (c.callee.* == .identifier and std.mem.eql(u8, c.callee.identifier.name, "move") and c.args.items.len == 1 and c.args.items[0].* == .identifier) {
                    const src_name = c.args.items[0].identifier.name;
                    if (vars.getPtr(src_name)) |src_info| {
                        if (src_info.moved) {
                            var mbuf: [160]u8 = undefined;
                            const msg = std.fmt.bufPrint(&mbuf, "use of moved value '{s}'", .{src_name}) catch "use of moved value";
                            diag.emit(self.file_path, self.source, c.args.items[0].identifier.span, .err, "E0382", msg, "value was already moved; clone or borrow instead");
                            return error.UseAfterMove;
                        }
                        if (src_info.mut_borrowed or src_info.imm_borrows > 0) {
                            diag.emit(self.file_path, self.source, c.span, .err, "E0502", "cannot move value while it is borrowed", "end active borrows before moving");
                            return error.BorrowConflict;
                        }
                        if (!src_info.is_copy) {
                            src_info.moved = true;
                            src_info.moved_span = c.span;
                        }
                    }
                    return;
                }
                try self.checkSendSyncCall(c, vars);
                try self.checkExprUse(c.callee, vars, in_strict, cur_region);
                for (c.args.items) |a| try self.checkExprUse(a, vars, in_strict, cur_region);
                for (c.kwargs.items) |kw| try self.checkExprUse(kw.value, vars, in_strict, cur_region);
            },
            .method_call => |m| {
                if (m.target.* == .identifier and (std.mem.eql(u8, m.method, "Thread") or std.mem.eql(u8, m.method, "start_new_thread"))) {
                    for (m.args.items) |a| try self.checkSendArg(a, vars, m.span);
                    for (m.kwargs.items) |kw| if (std.mem.eql(u8, kw.key, "args")) try self.checkSendArg(kw.value, vars, m.span);
                }
                try self.checkExprUse(m.target, vars, in_strict, cur_region);
                for (m.args.items) |a| try self.checkExprUse(a, vars, in_strict, cur_region);
                for (m.kwargs.items) |kw| try self.checkExprUse(kw.value, vars, in_strict, cur_region);
            },
            .binary => |b| { try self.checkExprUse(b.left, vars, in_strict, cur_region); try self.checkExprUse(b.right, vars, in_strict, cur_region); },
            .unary => |u| try self.checkExprUse(u.right, vars, in_strict, cur_region),
            .getattr => |g| try self.checkExprUse(g.target, vars, in_strict, cur_region),
            .subscript => |s| { try self.checkExprUse(s.target, vars, in_strict, cur_region); try self.checkExprUse(s.index, vars, in_strict, cur_region); },
            .list_expr, .tuple_expr => |l| for (l.items.items) |it| try self.checkExprUse(it, vars, in_strict, cur_region),
            else => {},
        }
    }

    fn checkSendSyncCall(self: *const OwnershipChecker, c: anytype, vars: *const std.StringHashMap(RegionInfo)) anyerror!void {
        const is_spawn = (c.callee.* == .identifier and (std.mem.eql(u8, c.callee.identifier.name, "Thread") or std.mem.eql(u8, c.callee.identifier.name, "start_new_thread"))) or
            (c.callee.* == .getattr and (std.mem.eql(u8, c.callee.getattr.attr, "Thread") or std.mem.eql(u8, c.callee.getattr.attr, "start_new_thread")));
        if (!is_spawn) return;
        for (c.args.items) |a| try self.checkSendArg(a, vars, c.span);
        for (c.kwargs.items) |kw| if (std.mem.eql(u8, kw.key, "args")) try self.checkSendArg(kw.value, vars, c.span);
    }

    fn checkSendArg(self: *const OwnershipChecker, node: *const ast.Node, vars: *const std.StringHashMap(RegionInfo), span: ast.Span) anyerror!void {
        switch (node.*) {
            .tuple_expr, .list_expr => |l| for (l.items.items) |it| try self.checkSendArg(it, vars, span),
            .identifier => |id| {
                if (vars.get(id.name)) |info| {
                    if (info.is_arena_handle or info.origin_region > 0 or info.is_mut_borrow) {
                        var mbuf: [192]u8 = undefined;
                        const msg = std.fmt.bufPrint(&mbuf, "'{s}' is not Send and cannot be shared across thread boundary", .{id.name}) catch "value is not Send";
                        diag.emit(self.file_path, self.source, span, .err, "E0277", msg, "copy into thread-owned memory or pass an immutable primitive");
                        return error.NotSend;
                    }
                }
            },
            else => {},
        }
    }
};
