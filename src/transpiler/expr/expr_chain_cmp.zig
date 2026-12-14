const std = @import("std");
const ast = @import("../../core/ast.zig");
const Transpiler = @import("../transpiler.zig").Transpiler;
const helper = @import("../driver_helper.zig");
const mapOpToMethod = @import("expr_op_map.zig").mapOpToMethod;

pub fn isChainableCmp(op: []const u8) bool {
    return std.mem.eql(u8, op, "==") or
        std.mem.eql(u8, op, "!=") or
        std.mem.eql(u8, op, "<") or
        std.mem.eql(u8, op, ">") or
        std.mem.eql(u8, op, "<=") or
        std.mem.eql(u8, op, ">=") or
        std.mem.eql(u8, op, "is") or
        std.mem.eql(u8, op, "is_not") or
        std.mem.eql(u8, op, "in") or
        std.mem.eql(u8, op, "not_in") or
        std.mem.eql(u8, op, "not in");
}

fn emitStrictPair(self: *Transpiler, op: []const u8, lhs_node: ?*ast.Node, lhs_tmp: ?[]const u8, rhs_node: ?*ast.Node, rhs_tmp: ?[]const u8) anyerror!void {
    if (std.mem.eql(u8, op, "in") or std.mem.eql(u8, op, "not_in") or std.mem.eql(u8, op, "not in")) {
        self.label_counter += 1;
        const lid = self.label_counter;
        const neg = !std.mem.eql(u8, op, "in");
        try self.emit("(blk_{d}: {{ const _l = ", .{lid});
        if (lhs_tmp) |t| try self.emit("{s}", .{t}) else try self.transpileExprStrict(lhs_node.?);
        try self.emit("; const _r = ", .{});
        if (rhs_tmp) |t| try self.emit("{s}", .{t}) else try self.transpileExprStrict(rhs_node.?);
        try self.emit("; var _found = false; inline for (_r) |v| {{ if (_l == v) {{ _found = true; break; }} }} break :blk_{d} {s}_found; }})", .{ lid, if (neg) "!" else "" });
        return;
    }
    const use_fn = std.mem.eql(u8, op, "==") or std.mem.eql(u8, op, "is") or std.mem.eql(u8, op, "!=") or std.mem.eql(u8, op, "is_not");
    if (use_fn) {
        const fn_name = if (std.mem.eql(u8, op, "!=") or std.mem.eql(u8, op, "is_not")) "_sundapy_ne" else "_sundapy_eq";
        try self.emit("{s}(", .{fn_name});
        if (lhs_tmp) |t| try self.emit("{s}", .{t}) else try self.transpileExprStrict(lhs_node.?);
        try self.emit(", ", .{});
        if (rhs_tmp) |t| try self.emit("{s}", .{t}) else try self.transpileExprStrict(rhs_node.?);
        try self.emit(")", .{});
    } else {
        try self.emit("(", .{});
        if (lhs_tmp) |t| try self.emit("{s}", .{t}) else try self.transpileExprStrict(lhs_node.?);
        try self.emit(" {s} ", .{op});
        if (rhs_tmp) |t| try self.emit("{s}", .{t}) else try self.transpileExprStrict(rhs_node.?);
        try self.emit(")", .{});
    }
}

fn emitDynPair(self: *Transpiler, op: []const u8, lhs_node: ?*ast.Node, lhs_tmp: ?[]const u8, rhs_node: ?*ast.Node, rhs_tmp: ?[]const u8) anyerror!void {
    if (std.mem.eql(u8, op, "in") or std.mem.eql(u8, op, "not_in") or std.mem.eql(u8, op, "not in")) {
        const method = if (std.mem.eql(u8, op, "in")) "contains" else "notContains";
        try helper.emitPropagateOpen(self);
        try self.emit("_sundapy_binop(\"{s}\", ", .{method});
        if (rhs_tmp) |t| try self.emit("{s}", .{t}) else try self.transpileExpr(rhs_node.?);
        try self.emit(", ", .{});
        if (lhs_tmp) |t| try self.emit("{s}", .{t}) else try self.transpileExpr(lhs_node.?);
        try self.emit(")", .{});
        try helper.emitPropagateClose(self);
        return;
    }
    const method = mapOpToMethod(op) orelse "eq";
    try helper.emitPropagateOpen(self);
    try self.emit("_sundapy_binop(\"{s}\", ", .{method});
    if (lhs_tmp) |t| try self.emit("{s}", .{t}) else try self.transpileExpr(lhs_node.?);
    try self.emit(", ", .{});
    if (rhs_tmp) |t| try self.emit("{s}", .{t}) else try self.transpileExpr(rhs_node.?);
    try self.emit(")", .{});
    try helper.emitPropagateClose(self);
}

pub fn tryLowerChainedCompare(self: *Transpiler, node: *ast.Node, is_strict: bool) anyerror!bool {
    if (node.* != .binary) return false;
    const b = node.binary;
    if (b.is_parenthesized or !isChainableCmp(b.op)) return false;
    if (b.left.* != .binary or b.left.binary.is_parenthesized or !isChainableCmp(b.left.binary.op)) return false;

    var rev_ops: std.ArrayList([]const u8) = .empty;
    defer rev_ops.deinit(self.allocator);
    var rev_operands: std.ArrayList(*ast.Node) = .empty;
    defer rev_operands.deinit(self.allocator);

    var cur: *ast.Node = node;
    while (cur.* == .binary and !cur.binary.is_parenthesized and isChainableCmp(cur.binary.op)) {
        try rev_ops.append(self.allocator, cur.binary.op);
        try rev_operands.append(self.allocator, cur.binary.right);
        cur = cur.binary.left;
    }
    try rev_operands.append(self.allocator, cur);

    const num_ops = rev_ops.items.len;
    if (num_ops < 2) return false;

    self.label_counter += 1;
    const lid = self.label_counter;
    try self.emit("(blk_{d}: {{\n", .{lid});

    // Reverse indices: leftmost operand is rev_operands[num_ops], rightmost is rev_operands[0]
    var prev_tmp: ?[]u8 = null;
    defer if (prev_tmp) |p| self.allocator.free(p);

    var idx: usize = 0;
    while (idx < num_ops) : (idx += 1) {
        const op_str = rev_ops.items[num_ops - 1 - idx];
        const left_node: ?*ast.Node = if (idx == 0) rev_operands.items[num_ops] else null;
        const right_node = rev_operands.items[num_ops - 1 - idx];
        const is_last = (idx == num_ops - 1);

        var cur_tmp: ?[]u8 = null;
        if (!is_last) {
            cur_tmp = try std.fmt.allocPrint(self.allocator, "_cmp_{d}_{d}", .{ lid, idx });
            try self.emit("    const {s} = ", .{cur_tmp.?});
            if (is_strict) try self.transpileExprStrict(right_node) else try self.transpileExpr(right_node);
            try self.emit(";\n", .{});
        }

        if (is_last) {
            try self.emit("    break :blk_{d} ", .{lid});
            if (is_strict) {
                try emitStrictPair(self, op_str, left_node, prev_tmp, right_node, null);
            } else {
                try emitDynPair(self, op_str, left_node, prev_tmp, right_node, null);
            }
            try self.emit(";\n", .{});
        } else {
            try self.emit("    if (!(", .{});
            if (is_strict) {
                try emitStrictPair(self, op_str, left_node, prev_tmp, null, cur_tmp);
            } else {
                try emitDynPair(self, op_str, left_node, prev_tmp, null, cur_tmp);
                try self.emit(").toBool(", .{});
            }
            if (is_strict) {
                try self.emit(")) break :blk_{d} false;\n", .{lid});
            } else {
                try self.emit(")) break :blk_{d} dynamic.False;\n", .{lid});
            }
        }

        if (prev_tmp) |p| self.allocator.free(p);
        prev_tmp = cur_tmp;
    }

    try self.emit("}})", .{});
    return true;
}
