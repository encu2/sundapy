const std = @import("std");
const ast = @import("../../core/ast.zig");

pub const MethodEntry = struct {
    node: *ast.Node,
    owner: []const u8,
};

pub fn stripBaseName(raw: []const u8) []const u8 {
    const t = std.mem.trim(u8, raw, " \t\r\n");
    if (std.mem.indexOfScalar(u8, t, '[')) |idx| {
        return std.mem.trimEnd(u8, t[0..idx], " \t");
    }
    return t;
}

pub fn isBuiltinMarkerBase(name: []const u8) bool {
    return std.mem.eql(u8, name, "object") or
        std.mem.eql(u8, name, "Generic") or
        std.mem.eql(u8, name, "Protocol") or
        std.mem.eql(u8, name, "ABC") or
        std.mem.eql(u8, name, "typing.Generic") or
        std.mem.eql(u8, name, "typing.Protocol");
}

fn containsStr(slice: []const []const u8, needle: []const u8) bool {
    for (slice) |s| {
        if (std.mem.eql(u8, s, needle)) return true;
    }
    return false;
}

fn appendUnique(alloc: std.mem.Allocator, list: *std.ArrayList([]const u8), item: []const u8) !void {
    if (!containsStr(list.items, item)) {
        try list.append(alloc, item);
    }
}

fn getRawBases(c_node: anytype, tmp_single: *[1][]const u8) []const []const u8 {
    if (c_node.base_classes.items.len > 0) return c_node.base_classes.items;
    if (c_node.base_class) |bc| {
        tmp_single[0] = bc;
        return tmp_single[0..1];
    }
    return &.{};
}

fn linearizeClass(
    alloc: std.mem.Allocator,
    class_asts: *std.StringHashMap(*ast.Node),
    cls_name: []const u8,
    override_bases: ?[]const []const u8,
    visiting: *std.StringHashMap(bool),
    depth: usize,
) anyerror!std.ArrayList([]const u8) {
    var result: std.ArrayList([]const u8) = .empty;
    errdefer result.deinit(alloc);
    if (depth > 64 or visiting.contains(cls_name)) return result;

    try result.append(alloc, cls_name);

    var tmp_single: [1][]const u8 = undefined;
    const raw_bases: []const []const u8 = if (override_bases) |ob|
        ob
    else if (class_asts.get(cls_name)) |node|
        getRawBases(node.class_stmt, &tmp_single)
    else
        return result;

    var parents: std.ArrayList([]const u8) = .empty;
    defer parents.deinit(alloc);
    for (raw_bases) |rb| {
        const clean = stripBaseName(rb);
        if (clean.len == 0 or isBuiltinMarkerBase(clean)) continue;
        try appendUnique(alloc, &parents, clean);
    }
    if (parents.items.len == 0) return result;

    try visiting.put(cls_name, true);
    defer _ = visiting.remove(cls_name);

    var parent_mros: std.ArrayList(std.ArrayList([]const u8)) = .empty;
    defer {
        for (parent_mros.items) |*pm| pm.deinit(alloc);
        parent_mros.deinit(alloc);
    }
    for (parents.items) |p| {
        const pm = try linearizeClass(alloc, class_asts, p, null, visiting, depth + 1);
        try parent_mros.append(alloc, pm);
    }

    var seqs: std.ArrayList([]const []const u8) = .empty;
    defer seqs.deinit(alloc);
    for (parent_mros.items) |pm| {
        if (pm.items.len > 0) try seqs.append(alloc, pm.items);
    }
    try seqs.append(alloc, parents.items);

    while (true) {
        var any_nonempty = false;
        for (seqs.items) |s| {
            if (s.len > 0) {
                any_nonempty = true;
                break;
            }
        }
        if (!any_nonempty) break;

        var chosen: ?[]const u8 = null;
        for (seqs.items) |cand_seq| {
            if (cand_seq.len == 0) continue;
            const head = cand_seq[0];
            var in_tail = false;
            for (seqs.items) |other| {
                if (other.len > 1 and containsStr(other[1..], head)) {
                    in_tail = true;
                    break;
                }
            }
            if (!in_tail) {
                chosen = head;
                break;
            }
        }

        if (chosen == null) {
            for (seqs.items) |s| {
                if (s.len > 0) {
                    chosen = s[0];
                    break;
                }
            }
        }
        const head = chosen orelse break;
        try appendUnique(alloc, &result, head);
        for (seqs.items) |*s| {
            if (s.len > 0 and std.mem.eql(u8, s.*[0], head)) {
                s.* = s.*[1..];
            }
        }
    }
    return result;
}

pub fn computeClassMro(
    alloc: std.mem.Allocator,
    class_asts: *std.StringHashMap(*ast.Node),
    c: anytype,
    out_mro: *std.ArrayList([]const u8),
) !void {
    var tmp_single: [1][]const u8 = undefined;
    const raw_bases = getRawBases(c, &tmp_single);
    var visiting = std.StringHashMap(bool).init(alloc);
    defer visiting.deinit();
    var mro = try linearizeClass(alloc, class_asts, c.name, raw_bases, &visiting, 0);
    defer mro.deinit(alloc);
    for (mro.items) |name| {
        try appendUnique(alloc, out_mro, name);
    }
}

pub fn collectMroMembers(
    alloc: std.mem.Allocator,
    class_asts: *std.StringHashMap(*ast.Node),
    c: anytype,
    mro: []const []const u8,
    entries: *std.ArrayList(MethodEntry),
    fields: *std.StringHashMap(bool),
    ordered_fields: *std.ArrayList([]const u8),
) !void {
    for (mro, 0..) |cls_name, idx| {
        const stmts: []const *ast.Node = if (idx == 0)
            c.methods.items
        else if (class_asts.get(cls_name)) |pnode|
            pnode.class_stmt.methods.items
        else
            continue;
        for (stmts) |m| {
            try entries.append(alloc, .{ .node = m, .owner = cls_name });
            if (m.* == .ann_decl) {
                try fields.put(m.ann_decl.target, true);
                try appendUnique(alloc, ordered_fields, m.ann_decl.target);
            }
        }
    }
}

pub fn collectOrderedSelfFields(alloc: std.mem.Allocator, node: *ast.Node, fields: *std.StringHashMap(bool), ordered: *std.ArrayList([]const u8)) anyerror!void {
    switch (node.*) {
        .def_stmt => |d| for (d.body.items) |s| try collectOrderedSelfFields(alloc, s, fields, ordered),
        .setattr => |sa| {
            if (sa.target.* == .identifier and std.mem.eql(u8, sa.target.identifier.name, "self")) {
                if (!fields.contains(sa.attr)) {
                    try fields.put(sa.attr, true);
                }
                try appendUnique(alloc, ordered, sa.attr);
            }
        },
        .if_stmt => |ifs| {
            for (ifs.then_branch.items) |s| try collectOrderedSelfFields(alloc, s, fields, ordered);
            for (ifs.elifs.items) |eb| for (eb.then_branch.items) |s| try collectOrderedSelfFields(alloc, s, fields, ordered);
            if (ifs.else_branch) |eb| for (eb.items) |s| try collectOrderedSelfFields(alloc, s, fields, ordered);
        },
        .while_stmt => |w| for (w.body.items) |s| try collectOrderedSelfFields(alloc, s, fields, ordered),
        .for_stmt => |f| for (f.body.items) |s| try collectOrderedSelfFields(alloc, s, fields, ordered),
        .with_stmt => |w| for (w.body.items) |s| try collectOrderedSelfFields(alloc, s, fields, ordered),
        .try_stmt => |t| {
            for (t.body.items) |s| try collectOrderedSelfFields(alloc, s, fields, ordered);
            for (t.except_clauses.items) |ec| for (ec.body.items) |s| try collectOrderedSelfFields(alloc, s, fields, ordered);
            if (t.else_branch) |eb| for (eb.items) |s| try collectOrderedSelfFields(alloc, s, fields, ordered);
            if (t.finally_branch) |fb| for (fb.items) |s| try collectOrderedSelfFields(alloc, s, fields, ordered);
        },
        else => {},
    }
}

fn exprHasSuper(node: *ast.Node) bool {
    return switch (node.*) {
        .call => |call_n| blk: {
            if (call_n.callee.* == .identifier and std.mem.eql(u8, call_n.callee.identifier.name, "super")) break :blk true;
            if (exprHasSuper(call_n.callee)) break :blk true;
            for (call_n.args.items) |a| if (exprHasSuper(a)) break :blk true;
            for (call_n.kwargs.items) |kw| if (exprHasSuper(kw.value)) break :blk true;
            break :blk false;
        },
        .method_call => |m| blk: {
            if (exprHasSuper(m.target)) break :blk true;
            for (m.args.items) |a| if (exprHasSuper(a)) break :blk true;
            for (m.kwargs.items) |kw| if (exprHasSuper(kw.value)) break :blk true;
            break :blk false;
        },
        .getattr => |g| exprHasSuper(g.target),
        .binary => |b| exprHasSuper(b.left) or exprHasSuper(b.right),
        .unary => |u| exprHasSuper(u.right),
        .assign => |a| exprHasSuper(a.value),
        .return_stmt => |r| if (r.value) |v| exprHasSuper(v) else false,
        .def_stmt => |d| blk: {
            for (d.body.items) |s| if (exprHasSuper(s)) break :blk true;
            break :blk false;
        },
        .if_stmt => |ifs| blk: {
            for (ifs.then_branch.items) |s| if (exprHasSuper(s)) break :blk true;
            for (ifs.elifs.items) |eb| for (eb.then_branch.items) |s| if (exprHasSuper(s)) break :blk true;
            if (ifs.else_branch) |eb| for (eb.items) |s| if (exprHasSuper(s)) break :blk true;
            break :blk false;
        },
        .setattr => |sa| exprHasSuper(sa.value),
        else => false,
    };
}

pub fn entriesHaveSuper(entries: []const MethodEntry) bool {
    for (entries) |e| {
        if (exprHasSuper(e.node)) return true;
    }
    return false;
}

pub fn extractMatchArgs(entries: []const MethodEntry) ?[]const *ast.Node {
    for (entries) |e| {
        if (e.node.* == .assign and std.mem.eql(u8, e.node.assign.target, "__match_args__")) {
            const val = e.node.assign.value;
            if (val.* == .tuple_expr) return val.tuple_expr.items.items;
            if (val.* == .list_expr) return val.list_expr.items.items;
        }
    }
    return null;
}
