const std = @import("std");
const ast = @import("../../core/ast.zig");
const Transpiler = @import("../transpiler.zig").Transpiler;
const strict_expr = @import("expr_strict.zig");
const strict_types = @import("expr_strict_types.zig");

pub fn isStrictLiteral(n: *ast.Node) bool {
    return n.* == .integer or n.* == .float or n.* == .number or n.* == .string or
        (n.* == .identifier and (std.mem.eql(u8, n.identifier.name, "True") or std.mem.eql(u8, n.identifier.name, "False")));
}

fn isDunderBinop(op: []const u8) bool {
    const ops = [_][]const u8{ "+", "-", "*", "/", "//", "%", "**", "&", "|", "^", "<<", ">>", "<", "<=", ">", ">=" };
    for (ops) |candidate| {
        if (std.mem.eql(u8, op, candidate)) return true;
    }
    return false;
}

pub fn transpileStrictBinary(self: *Transpiler, node: *ast.Node, b: anytype) anyerror!void {
    if (try @import("expr_chain_cmp.zig").tryLowerChainedCompare(self, node, true)) {
        return;
    }
    const native_prim = self.is_strict and strict_types.canUseNativeStrictBinop(self, b.op, b.left, b.right);
    if (!self.is_strict or native_prim) {
        if (try @import("expr_idiom_bit.zig").tryLowerBitwiseIdiom(self, node)) {
            return;
        }
    }
    if (self.is_strict and std.mem.eql(u8, b.op, "*") and
        ((b.left.* == .list_expr and b.left.list_expr.items.items.len == 1) or
         (b.right.* == .list_expr and b.right.list_expr.items.items.len == 1)))
    {
        if (try @import("expr_idiom_lowering.zig").tryLowerMultidimListStrict(self, node)) return;
    }
    if (std.mem.eql(u8, b.op, "@")) {
        self.label_counter += 1;
        const lid = self.label_counter;
        try self.emit("(blk_{d}: {{ const _mr_{d} = _sundapy_strict_matmul(", .{ lid, lid });
        try self.transpileExprStrict(b.left);
        try self.emit(", ", .{});
        try self.transpileExprStrict(b.right);
        try strict_expr.emitStrictUnwrapTail(self, "_mr", lid);
    } else if (std.mem.eql(u8, b.op, "@=")) {
        self.label_counter += 1;
        const lid = self.label_counter;
        try self.emit("(blk_{d}: {{ const _br_{d} = _sundapy_strict_binop(\"@=\", ", .{ lid, lid });
        try self.transpileExprStrict(b.left);
        try self.emit(", ", .{});
        try self.transpileExprStrict(b.right);
        try strict_expr.emitStrictUnwrapTail(self, "_br", lid);
    } else if (self.is_strict and !native_prim and !(isStrictLiteral(b.left) and isStrictLiteral(b.right)) and
        ((self.classes.count() > 0 and isDunderBinop(b.op)) or
         std.mem.eql(u8, b.op, "+") or std.mem.eql(u8, b.op, "-") or std.mem.eql(u8, b.op, "*") or
         std.mem.eql(u8, b.op, "//") or std.mem.eql(u8, b.op, "%") or
         std.mem.eql(u8, b.op, "&") or std.mem.eql(u8, b.op, "|") or std.mem.eql(u8, b.op, "^") or
         std.mem.eql(u8, b.op, "<") or std.mem.eql(u8, b.op, "<=") or std.mem.eql(u8, b.op, ">") or std.mem.eql(u8, b.op, ">=")))
    {
        self.label_counter += 1;
        const lid = self.label_counter;
        const lt_opt = strict_types.inferStrictPrimType(self, b.left);
        const rt_opt = strict_types.inferStrictPrimType(self, b.right);
        const cast_l = lt_opt != null and rt_opt != null and std.mem.eql(u8, lt_opt.?, "comptime_int") and
            strict_types.isUnsignedIntPrim(rt_opt.?) and !strict_types.isNonNegIntLit(b.left);
        const cast_r = lt_opt != null and rt_opt != null and std.mem.eql(u8, rt_opt.?, "comptime_int") and
            strict_types.isUnsignedIntPrim(lt_opt.?) and !strict_types.isNonNegIntLit(b.right);
        try self.emit("(blk_{d}: {{ const _br_{d} = _sundapy_strict_binop(\"{s}\", ", .{ lid, lid, b.op });
        if (cast_l) try self.emit("@as(i64, ", .{});
        try self.transpileExprStrict(b.left);
        if (cast_l) try self.emit(")", .{});
        try self.emit(", ", .{});
        if (cast_r) try self.emit("@as(i64, ", .{});
        try self.transpileExprStrict(b.right);
        if (cast_r) try self.emit(")", .{});
        try strict_expr.emitStrictUnwrapTail(self, "_br", lid);
    } else if (std.mem.eql(u8, b.op, "%")) {
        try self.emit("@mod(", .{});
        try self.transpileExprStrict(b.left);
        try self.emit(", ", .{});
        try self.transpileExprStrict(b.right);
        try self.emit(")", .{});
    } else if (std.mem.eql(u8, b.op, "/")) {
        if (self.is_strict and strict_types.canUseDirectFloatDiv(self, b.left, b.right)) {
            try self.emit("(", .{});
            try self.transpileExprStrict(b.left);
            try self.emit(" / ", .{});
            try self.transpileExprStrict(b.right);
            try self.emit(")", .{});
        } else {
            try self.emit("_sundapy_div(", .{});
            try self.transpileExprStrict(b.left);
            try self.emit(", ", .{});
            try self.transpileExprStrict(b.right);
            try self.emit(")", .{});
        }
    } else if (std.mem.eql(u8, b.op, "//")) {
        try self.emit("@divFloor(", .{});
        try self.transpileExprStrict(b.left);
        try self.emit(", ", .{});
        try self.transpileExprStrict(b.right);
        try self.emit(")", .{});
    } else if (std.mem.eql(u8, b.op, "**")) {
        try self.emit("_sundapy_pow(", .{});
        try self.transpileExprStrict(b.left);
        try self.emit(", ", .{});
        try self.transpileExprStrict(b.right);
        try self.emit(")", .{});
    } else if (std.mem.eql(u8, b.op, "in") or std.mem.eql(u8, b.op, "not_in") or std.mem.eql(u8, b.op, "not in")) {
        const is_not_in = !std.mem.eql(u8, b.op, "in");
        self.label_counter += 1;
        const lid = self.label_counter;
        try self.emit("(blk_{d}: {{\n", .{lid});
        try self.emit("    const _l = ", .{});
        try self.transpileExprStrict(b.left);
        try self.emit(";\n    const _r = ", .{});
        try self.transpileExprStrict(b.right);
        try self.emit(";\n    var _found = false;\n", .{});
        try self.emit("    inline for (_r) |v| {{\n        if (_l == v) {{ _found = true; break; }}\n    }}\n", .{});
        try self.emit("    break :blk_{d} {s}_found;\n", .{ lid, if (is_not_in) "!" else "" });
        try self.emit("}})", .{});
    } else if (std.mem.eql(u8, b.op, "is") or std.mem.eql(u8, b.op, "==")) {
        if (native_prim and std.mem.eql(u8, b.op, "==")) {
            try self.emit("(", .{});
            try self.transpileExprStrict(b.left);
            try self.emit(" == ", .{});
            try self.transpileExprStrict(b.right);
            try self.emit(")", .{});
        } else {
            try self.emit("_sundapy_eq(", .{});
            try self.transpileExprStrict(b.left);
            try self.emit(", ", .{});
            try self.transpileExprStrict(b.right);
            try self.emit(")", .{});
        }
    } else if (std.mem.eql(u8, b.op, "is_not") or std.mem.eql(u8, b.op, "!=")) {
        if (native_prim and std.mem.eql(u8, b.op, "!=")) {
            try self.emit("(", .{});
            try self.transpileExprStrict(b.left);
            try self.emit(" != ", .{});
            try self.transpileExprStrict(b.right);
            try self.emit(")", .{});
        } else {
            try self.emit("_sundapy_ne(", .{});
            try self.transpileExprStrict(b.left);
            try self.emit(", ", .{});
            try self.transpileExprStrict(b.right);
            try self.emit(")", .{});
        }
    } else if (std.mem.eql(u8, b.op, "<<")) {
        try self.emit("_sundapy_shl(", .{});
        try self.transpileExprStrict(b.left);
        try self.emit(", ", .{});
        try self.transpileExprStrict(b.right);
        try self.emit(")", .{});
    } else if (std.mem.eql(u8, b.op, ">>")) {
        try self.emit("_sundapy_shr(", .{});
        try self.transpileExprStrict(b.left);
        try self.emit(", ", .{});
        try self.transpileExprStrict(b.right);
        try self.emit(")", .{});
    } else if (!self.is_strict and (std.mem.eql(u8, b.op, "+") or std.mem.eql(u8, b.op, "-") or std.mem.eql(u8, b.op, "*"))) {
        const lf = std.mem.eql(u8, self.escape_analyzer.primitiveTypeString(b.left), "f64");
        const rf = std.mem.eql(u8, self.escape_analyzer.primitiveTypeString(b.right), "f64");
        try self.emit("(", .{});
        if (!lf and rf) try self.emit("_sundapy_to_f64(", .{});
        try self.transpileExprStrict(b.left);
        if (!lf and rf) try self.emit(")", .{});
        try self.emit(" {s} ", .{b.op});
        if (lf and !rf) try self.emit("_sundapy_to_f64(", .{});
        try self.transpileExprStrict(b.right);
        if (lf and !rf) try self.emit(")", .{});
        try self.emit(")", .{});
    } else {
        try self.emit("(", .{});
        try self.transpileExprStrict(b.left);
        try self.emit(" {s} ", .{b.op});
        try self.transpileExprStrict(b.right);
        try self.emit(")", .{});
    }
}
