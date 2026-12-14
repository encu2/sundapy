const std = @import("std");
const ast = @import("../../core/ast.zig");
const Transpiler = @import("../transpiler.zig").Transpiler;
const tools = @import("../expr/expr_string_tools.zig");

const TypeParamSpec = struct {
    name: []const u8,
    bound: ?[]const u8,
};

fn parseTypeParams(allocator: std.mem.Allocator, raw_tp: ?[]const u8) ![]TypeParamSpec {
    const tp = raw_tp orelse return &.{};
    var res: std.ArrayList(TypeParamSpec) = .empty;
    var depth: usize = 0;
    var start: usize = 0;
    for (tp, 0..) |ch, idx| {
        if (ch == '[' or ch == '(' or ch == '{') depth += 1 else if ((ch == ']' or ch == ')' or ch == '}') and depth > 0) depth -= 1 else if (ch == ',' and depth == 0) {
            try appendParamSpec(allocator, &res, tp[start..idx]);
            start = idx + 1;
        }
    }
    if (start < tp.len) try appendParamSpec(allocator, &res, tp[start..]);
    return res.toOwnedSlice(allocator);
}

fn appendParamSpec(allocator: std.mem.Allocator, out: *std.ArrayList(TypeParamSpec), raw: []const u8) !void {
    var part = std.mem.trim(u8, raw, " \t\r\n");
    if (part.len == 0) return;
    if (std.mem.indexOfScalar(u8, part, '=')) |eq_idx| part = std.mem.trim(u8, part[0..eq_idx], " \t");
    var bound: ?[]const u8 = null;
    if (std.mem.indexOfScalar(u8, part, ':')) |c_idx| {
        const b = std.mem.trim(u8, part[c_idx + 1 ..], " \t");
        if (b.len > 0) bound = b;
        part = std.mem.trim(u8, part[0..c_idx], " \t");
    }
    while (part.len > 0 and part[0] == '*') part = part[1..];
    part = std.mem.trim(u8, part, " \t");
    if (part.len > 0) try out.append(allocator, .{ .name = part, .bound = bound });
}

fn findParamIndex(specs: []const TypeParamSpec, name: []const u8) ?usize {
    for (specs, 0..) |s, idx| {
        if (std.mem.eql(u8, s.name, name)) return idx;
    }
    return null;
}

fn flattenUnion(node: *ast.Node, out: *std.ArrayList(*ast.Node), allocator: std.mem.Allocator) !void {
    if (node.* == .binary and std.mem.eql(u8, node.binary.op, "|")) {
        try flattenUnion(node.binary.left, out, allocator);
        try flattenUnion(node.binary.right, out, allocator);
    } else {
        try out.append(allocator, node);
    }
}

fn emitTypeExpr(self: *Transpiler, node: *ast.Node, specs: []const TypeParamSpec, lid: usize) anyerror!void {
    switch (node.*) {
        .none => try self.emit("Dynamic.initNone()", .{}),
        .string => |s| try self.emit("Dynamic.initStr(\"{s}\")", .{try tools.escapeForZig(self.allocator, s)}),
        .bytes_lit => |b| try self.emit("Dynamic{{ .value = .{{ .bytes_type = \"{s}\" }} }}", .{try tools.escapeForZig(self.allocator, b)}),
        .identifier => |id| {
            if (findParamIndex(specs, id.name)) |pi| {
                try self.emit("_tp_{d}_{d}", .{ lid, pi });
            } else if (std.mem.eql(u8, id.name, "None")) {
                try self.emit("Dynamic.initNone()", .{});
            } else if (self.type_aliases.contains(id.name)) {
                const esc = try self.escapeKeyword(id.name);
                defer self.allocator.free(esc);
                try self.emit("{s}", .{esc});
            } else {
                try self.emit("Dynamic.initStr(\"{s}\")", .{try tools.escapeForZig(self.allocator, id.name)});
            }
        },
        .getattr => |g| {
            if (g.target.* == .identifier) {
                try self.emit("Dynamic.initStr(\"{s}.{s}\")", .{ try tools.escapeForZig(self.allocator, g.target.identifier.name), try tools.escapeForZig(self.allocator, g.attr) });
            } else {
                try self.emit("Dynamic.initStr(\"{s}\")", .{try tools.escapeForZig(self.allocator, g.attr)});
            }
        },
        .binary => |b| {
            if (std.mem.eql(u8, b.op, "|")) {
                var arms: std.ArrayList(*ast.Node) = .empty;
                defer arms.deinit(self.allocator);
                try flattenUnion(node, &arms, self.allocator);
                self.label_counter += 1;
                const ulid = self.label_counter;
                try self.emit("(blk_{d}: {{ var _ud_{d} = Dynamic.initDict(_sundapy_arena.alloc); _ = _ud_{d}.dictSet(Dynamic.initStr(\"__type_name__\"), Dynamic.initStr(\"UnionType\")) catch {{}}; _ = _ud_{d}.dictSet(Dynamic.initStr(\"__args__\"), Dynamic.initTuple(_sundapy_arena.alloc, &[_]Dynamic{{", .{ ulid, ulid, ulid, ulid });
                for (arms.items, 0..) |arm, i| {
                    if (i > 0) try self.emit(", ", .{});
                    try emitTypeExpr(self, arm, specs, lid);
                }
                try self.emit("}})) catch {{}}; break :blk_{d} _ud_{d}; }})", .{ ulid, ulid });
            } else {
                try self.emit("Dynamic.initNone()", .{});
            }
        },
        .subscript => |s| {
            const args: []const *ast.Node = if (s.index.* == .tuple_expr) s.index.tuple_expr.items.items else &.{s.index};
            self.label_counter += 1;
            const glid = self.label_counter;
            try self.emit("(blk_{d}: {{ var _gd_{d} = Dynamic.initDict(_sundapy_arena.alloc); _ = _gd_{d}.dictSet(Dynamic.initStr(\"__type_name__\"), Dynamic.initStr(\"GenericAlias\")) catch {{}}; _ = _gd_{d}.dictSet(Dynamic.initStr(\"__origin__\"), ", .{ glid, glid, glid, glid });
            try emitTypeExpr(self, s.target, specs, lid);
            try self.emit(") catch {{}}; _ = _gd_{d}.dictSet(Dynamic.initStr(\"__args__\"), Dynamic.initTuple(_sundapy_arena.alloc, &[_]Dynamic{{", .{glid});
            for (args, 0..) |arg, i| {
                if (i > 0) try self.emit(", ", .{});
                try emitTypeExpr(self, arg, specs, lid);
            }
            try self.emit("}})) catch {{}}; break :blk_{d} _gd_{d}; }})", .{ glid, glid });
        },
        .tuple_expr => |t| {
            try self.emit("Dynamic.initTuple(_sundapy_arena.alloc, &[_]Dynamic{{", .{});
            for (t.items.items, 0..) |item, i| {
                if (i > 0) try self.emit(", ", .{});
                try emitTypeExpr(self, item, specs, lid);
            }
            try self.emit("}})", .{});
        },
        .list_expr => |l| {
            self.label_counter += 1;
            const llid = self.label_counter;
            try self.emit("(blk_{d}: {{ var _lst_{d} = std.ArrayList(Dynamic).empty; ", .{ llid, llid });
            for (l.items.items) |item| {
                try @import("../driver_helper.zig").emitPropagateOpen(self);
                try self.emit("_lst_{d}.append(_sundapy_arena.alloc, ", .{llid});
                try emitTypeExpr(self, item, specs, lid);
                try self.emit(")", .{});
                try @import("../driver_helper.zig").emitPropagateCloseOr(self, "{}");
                try self.emit("; ", .{});
            }
            try self.emit("break :blk_{d} Dynamic.initList(_lst_{d}); }})", .{ llid, llid });
        },
        else => try self.emit("Dynamic.initNone()", .{}),
    }
}

pub fn transpileTypeAlias(self: *Transpiler, ta: anytype, declared_vars: *std.StringHashMap(bool)) !void {
    try self.type_aliases.put(ta.name, true);
    const esc_name = try self.escapeKeyword(ta.name);
    defer self.allocator.free(esc_name);
    const already = declared_vars.contains(ta.name);
    if (!already) {
        try declared_vars.put(ta.name, true);
        try self.emit("var {s}: Dynamic = ", .{esc_name});
    } else {
        try self.emit("{s} = ", .{esc_name});
    }
    const specs = try parseTypeParams(self.allocator, ta.type_params);
    defer self.allocator.free(specs);
    self.label_counter += 1;
    const lid = self.label_counter;
    try self.emit("(blk_{d}: {{\n", .{lid});
    self.indent_level += 1;
    for (specs, 0..) |spec, i| {
        try self.emitIndent();
        try self.emit("var _tp_{d}_{d} = Dynamic.initDict(_sundapy_arena.alloc);\n", .{ lid, i });
        try self.emitIndent();
        try self.emit("_ = _tp_{d}_{d}.dictSet(Dynamic.initStr(\"__type_name__\"), Dynamic.initStr(\"TypeVar\")) catch {{}};\n", .{ lid, i });
        try self.emitIndent();
        try self.emit("_ = _tp_{d}_{d}.dictSet(Dynamic.initStr(\"__name__\"), Dynamic.initStr(\"{s}\")) catch {{}};\n", .{ lid, i, try tools.escapeForZig(self.allocator, spec.name) });
        if (spec.bound) |bnd| {
            try self.emitIndent();
            try self.emit("_ = _tp_{d}_{d}.dictSet(Dynamic.initStr(\"__bound__\"), Dynamic.initStr(\"{s}\")) catch {{}};\n", .{ lid, i, try tools.escapeForZig(self.allocator, bnd) });
        }
    }
    try self.emitIndent();
    try self.emit("const _tp_arr_{d} = [_]Dynamic{{", .{lid});
    for (specs, 0..) |_, i| {
        if (i > 0) try self.emit(", ", .{});
        try self.emit("_tp_{d}_{d}", .{ lid, i });
    }
    try self.emit("}};\n", .{});
    try self.emitIndent();
    try self.emit("const _ta_val_{d} = ", .{lid});
    try emitTypeExpr(self, ta.value, specs, lid);
    try self.emit(";\n", .{});
    try self.emitIndent();
    try self.emit("break :blk_{d} Dynamic.makeTypeAliasType(_sundapy_arena.alloc, \"{s}\", _ta_val_{d}, &_tp_arr_{d});\n", .{ lid, try tools.escapeForZig(self.allocator, ta.name), lid, lid });
    self.indent_level -= 1;
    try self.emitIndent();
    try self.emit("}});\n", .{});
    if (!already) {
        try self.emitIndent();
        try self.emit("_ = &{s};\n", .{esc_name});
    }
}
