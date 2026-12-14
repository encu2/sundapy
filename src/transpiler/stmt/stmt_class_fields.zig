const std = @import("std");
const ast = @import("../../core/ast.zig");
const Transpiler = @import("../transpiler.zig").Transpiler;
const mapType = Transpiler.mapType;
const scope = @import("../transpiler_scope.zig");
const mro_mod = @import("stmt_class_mro.zig");

fn inferNodeType(node: *ast.Node, param_types: *std.StringHashMap([]const u8)) ?[]const u8 {
    return switch (node.*) {
        .integer => "i64",
        .float, .number => "f64",
        .string, .bytes_lit, .fstring, .dstring => "[]const u8",
        .identifier => |id| blk: {
            if (std.mem.eql(u8, id.name, "True") or std.mem.eql(u8, id.name, "False")) break :blk "bool";
            break :blk param_types.get(id.name);
        },
        .unary => |u| blk: {
            if (std.mem.eql(u8, u.op, "not")) break :blk "bool";
            break :blk inferNodeType(u.right, param_types);
        },
        .binary => |b| blk: {
            if (std.mem.eql(u8, b.op, "/")) break :blk "f64";
            if (std.mem.eql(u8, b.op, "@") or std.mem.eql(u8, b.op, "@=")) break :blk null;
            if (std.mem.eql(u8, b.op, "==") or std.mem.eql(u8, b.op, "!=") or
                std.mem.eql(u8, b.op, "<") or std.mem.eql(u8, b.op, ">") or
                std.mem.eql(u8, b.op, "<=") or std.mem.eql(u8, b.op, ">=")) break :blk "bool";
            const lt = inferNodeType(b.left, param_types);
            const rt = inferNodeType(b.right, param_types);
            if (lt != null and std.mem.eql(u8, lt.?, "f64")) break :blk "f64";
            if (rt != null and std.mem.eql(u8, rt.?, "f64")) break :blk "f64";
            if (lt != null and rt != null and std.mem.eql(u8, lt.?, rt.?)) break :blk lt;
            break :blk lt orelse rt;
        },
        else => null,
    };
}

fn scanStmtsForSelfSetattr(stmts: []const *ast.Node, param_types: *std.StringHashMap([]const u8), field_types: *std.StringHashMap([]const u8)) !void {
    for (stmts) |s| {
        switch (s.*) {
            .setattr => |sa| {
                if (sa.target.* == .identifier and std.mem.eql(u8, sa.target.identifier.name, "self")) {
                    if (!field_types.contains(sa.attr)) {
                        if (inferNodeType(sa.value, param_types)) |t| try field_types.put(sa.attr, t);
                    }
                }
            },
            .if_stmt => |ifs| {
                try scanStmtsForSelfSetattr(ifs.then_branch.items, param_types, field_types);
                for (ifs.elifs.items) |eb| try scanStmtsForSelfSetattr(eb.then_branch.items, param_types, field_types);
                if (ifs.else_branch) |eb| try scanStmtsForSelfSetattr(eb.items, param_types, field_types);
            },
            .while_stmt => |w| try scanStmtsForSelfSetattr(w.body.items, param_types, field_types),
            .for_stmt => |f| try scanStmtsForSelfSetattr(f.body.items, param_types, field_types),
            else => {},
        }
    }
}

pub fn unwrapTypedDictWrapper(raw: []const u8) struct { inner: []const u8, optional: bool } {
    var cur = std.mem.trim(u8, raw, " \t");
    var optional = false;
    var changed = true;
    while (changed) {
        changed = false;
        const wrappers = [_]struct { pre: []const u8, is_opt: bool }{
            .{ .pre = "NotRequired[", .is_opt = true },
            .{ .pre = "typing.NotRequired[", .is_opt = true },
            .{ .pre = "Required[", .is_opt = false },
            .{ .pre = "typing.Required[", .is_opt = false },
            .{ .pre = "ReadOnly[", .is_opt = false },
            .{ .pre = "typing.ReadOnly[", .is_opt = false },
        };
        for (wrappers) |w| {
            if (std.mem.startsWith(u8, cur, w.pre) and std.mem.endsWith(u8, cur, "]")) {
                cur = std.mem.trim(u8, cur[w.pre.len .. cur.len - 1], " \t");
                if (w.is_opt) optional = true;
                changed = true;
                break;
            }
        }
    }
    return .{ .inner = cur, .optional = optional };
}

pub fn collectStrictFieldTypes(allocator: std.mem.Allocator, entries: []const mro_mod.MethodEntry, class_strict: bool, field_types: *std.StringHashMap([]const u8)) !void {
    for (entries) |e| {
        const m = e.node;
        if (m.* == .ann_decl and m.ann_decl.type_ann != null) {
            if (!field_types.contains(m.ann_decl.target)) {
                const uw = unwrapTypedDictWrapper(m.ann_decl.type_ann.?);
                const mapped = if (class_strict) scope.mapStrictType(uw.inner) else mapType(uw.inner);
                try field_types.put(m.ann_decl.target, mapped);
            }
        }
    }
    for (entries) |e| {
        const m = e.node;
        if (m.* == .def_stmt and std.mem.eql(u8, m.def_stmt.name, "__init__")) {
            const d = m.def_stmt;
            if (!class_strict and !d.is_strict) continue;
            var param_types = std.StringHashMap([]const u8).init(allocator);
            defer param_types.deinit();
            for (d.params.items) |p| {
                if (p.type_ann) |ta| try param_types.put(p.name, if (class_strict) scope.mapStrictType(ta) else mapType(ta));
            }
            try scanStmtsForSelfSetattr(d.body.items, &param_types, field_types);
        }
    }
}
