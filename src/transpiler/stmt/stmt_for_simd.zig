const std = @import("std");
const ast = @import("../../core/ast.zig");
const Transpiler = @import("../transpiler.zig").Transpiler;

fn isIdentSubscriptBy(node: *const ast.Node, idx_name: []const u8) ?[]const u8 {
    if (node.* != .subscript) return null;
    if (node.subscript.target.* != .identifier) return null;
    if (node.subscript.index.* != .identifier) return null;
    if (!std.mem.eql(u8, node.subscript.index.identifier.name, idx_name)) return null;
    return node.subscript.target.identifier.name;
}

fn isSimdBinOp(op: []const u8) bool {
    return std.mem.eql(u8, op, "+") or std.mem.eql(u8, op, "-") or
        std.mem.eql(u8, op, "*") or std.mem.eql(u8, op, "/");
}

fn exprMentionsIdent(node: *const ast.Node, name: []const u8) bool {
    return switch (node.*) {
        .identifier => |id| std.mem.eql(u8, id.name, name),
        .unary => |u| exprMentionsIdent(u.right, name),
        .binary => |b| exprMentionsIdent(b.left, name) or exprMentionsIdent(b.right, name),
        .subscript => |s| exprMentionsIdent(s.target, name) or exprMentionsIdent(s.index, name),
        .getattr => |g| exprMentionsIdent(g.target, name),
        .call => true,
        .method_call => true,
        else => false,
    };
}

pub fn tryLowerRangeSimd(
    self: *Transpiler,
    f: anytype,
    call_node: anytype,
    iter_name: []const u8,
    declared_vars: *std.StringHashMap(bool),
) anyerror!bool {
    if (!self.is_strict or f.else_body != null) return false;
    if (call_node.args.items.len != 1 or f.body.items.len != 1) return false;
    if (declared_vars.contains(iter_name) or self.scoped_aliases.contains(iter_name)) return false;

    const body_stmt = f.body.items[0];
    // Pattern A & B: c[i] = a[i] <op> b[i]  OR  c[i] = a[i] <op> scalar
    if (body_stmt.* == .subscript_assign) {
        const sa = body_stmt.subscript_assign;
        if (sa.target.* != .identifier or sa.index.* != .identifier) return false;
        if (!std.mem.eql(u8, sa.index.identifier.name, iter_name)) return false;
        if (sa.value.* != .binary or !isSimdBinOp(sa.value.binary.op)) return false;
        const c_name = sa.target.identifier.name;
        const bin = sa.value.binary;
        const a_name = isIdentSubscriptBy(bin.left, iter_name) orelse return false;
        if (isIdentSubscriptBy(bin.right, iter_name)) |b_name| {
            return try emitSimdBinElemwise(self, call_node.args.items[0], c_name, a_name, b_name, bin.op);
        }
        if (!exprMentionsIdent(bin.right, iter_name)) {
            return try emitSimdScalarBroadcast(self, call_node.args.items[0], c_name, a_name, bin.right, bin.op);
        }
        return false;
    }

    // Pattern C: acc = acc + a[i] * b[i]  OR  acc = acc + a[i]
    if (body_stmt.* == .assign and body_stmt.assign.type_ann == null) {
        const asg = body_stmt.assign;
        if (!declared_vars.contains(asg.target)) return false;
        if (asg.value.* != .binary or !std.mem.eql(u8, asg.value.binary.op, "+")) return false;
        if (asg.value.binary.left.* != .identifier or !std.mem.eql(u8, asg.value.binary.left.identifier.name, asg.target)) return false;
        const rhs = asg.value.binary.right;
        if (isIdentSubscriptBy(rhs, iter_name)) |a_name| {
            return try emitSimdReduction(self, call_node.args.items[0], asg.target, a_name, null);
        }
        if (rhs.* == .binary and std.mem.eql(u8, rhs.binary.op, "*")) {
            const a_name = isIdentSubscriptBy(rhs.binary.left, iter_name) orelse return false;
            const b_name = isIdentSubscriptBy(rhs.binary.right, iter_name) orelse return false;
            return try emitSimdReduction(self, call_node.args.items[0], asg.target, a_name, b_name);
        }
    }
    return false;
}

fn emitSimdBinElemwise(self: *Transpiler, stop_node: *ast.Node, c_raw: []const u8, a_raw: []const u8, b_raw: []const u8, op: []const u8) !bool {
    const c_esc = try self.escapeKeyword(self.scoped_aliases.get(c_raw) orelse c_raw);
    defer self.allocator.free(c_esc);
    const a_esc = try self.escapeKeyword(self.scoped_aliases.get(a_raw) orelse a_raw);
    defer self.allocator.free(a_esc);
    const b_esc = try self.escapeKeyword(self.scoped_aliases.get(b_raw) orelse b_raw);
    defer self.allocator.free(b_esc);

    self.label_counter += 1;
    const lid = self.label_counter;
    const is_div = std.mem.eql(u8, op, "/");
    try self.emit("{{\n", .{});
    self.indent_level += 1;
    try self.emitIndent();
    try self.emit("const _sv_n_{d}: usize = @intCast(@max(@as(i64, 0), @as(i64, @intCast(", .{lid});
    try self.transpileExprStrict(stop_node);
    try self.emit("))));\n", .{});
    try self.emitIndent();
    try self.emit("const _sv_c_{d} = _sundapy_simd_slice(&{s});\n", .{ lid, c_esc });
    try self.emitIndent();
    try self.emit("const _sv_a_{d} = _sundapy_simd_slice(&{s});\n", .{ lid, a_esc });
    try self.emitIndent();
    try self.emit("const _sv_b_{d} = _sundapy_simd_slice(&{s});\n", .{ lid, b_esc });
    try self.emitIndent();
    try self.emit("const _SV_ET_{d} = @typeInfo(@TypeOf(_sv_c_{d})).pointer.child;\n", .{ lid, lid });
    try self.emitIndent();
    if (is_div) {
        try self.emit("if (comptime (!@typeInfo(@TypeOf(_sv_c_{d})).pointer.attrs.@\"const\" and @typeInfo(_SV_ET_{d}) == .float and @typeInfo(@TypeOf(_sv_a_{d})).pointer.child == _SV_ET_{d} and @typeInfo(@TypeOf(_sv_b_{d})).pointer.child == _SV_ET_{d})) {{\n", .{ lid, lid, lid, lid, lid, lid });
    } else {
        try self.emit("if (comptime (!@typeInfo(@TypeOf(_sv_c_{d})).pointer.attrs.@\"const\" and _sundapy_simd_is_num(_SV_ET_{d}) and @typeInfo(@TypeOf(_sv_a_{d})).pointer.child == _SV_ET_{d} and @typeInfo(@TypeOf(_sv_b_{d})).pointer.child == _SV_ET_{d})) {{\n", .{ lid, lid, lid, lid, lid, lid });
    }
    try self.emitIndent();
    try self.emit("    const _VLen = comptime (std.simd.suggestVectorLength(_SV_ET_{d}) orelse 4);\n", .{lid});
    try self.emitIndent();
    try self.emit("    const _Vec = @Vector(_VLen, _SV_ET_{d});\n", .{lid});
    try self.emitIndent();
    try self.emit("    var _vi: usize = 0;\n", .{});
    try self.emitIndent();
    try self.emit("    if (_sv_n_{d} <= _sv_c_{d}.len and _sv_n_{d} <= _sv_a_{d}.len and _sv_n_{d} <= _sv_b_{d}.len) {{\n", .{ lid, lid, lid, lid, lid, lid });
    try self.emitIndent();
    try self.emit("        while (_vi + _VLen <= _sv_n_{d}) : (_vi += _VLen) {{\n", .{lid});
    try self.emitIndent();
    try self.emit("            const _va: _Vec = _sv_a_{d}[_vi..][0.._VLen].*;\n", .{lid});
    try self.emitIndent();
    try self.emit("            const _vb: _Vec = _sv_b_{d}[_vi..][0.._VLen].*;\n", .{lid});
    try self.emitIndent();
    try self.emit("            _sv_c_{d}[_vi..][0.._VLen].* = _va {s} _vb;\n", .{ lid, op });
    try self.emitIndent();
    try self.emit("        }}\n", .{});
    try self.emitIndent();
    try self.emit("    }}\n", .{});
    try self.emitIndent();
    try self.emit("    while (_vi < _sv_n_{d}) : (_vi += 1) _sv_c_{d}[_vi] = _sv_a_{d}[_vi] {s} _sv_b_{d}[_vi];\n", .{ lid, lid, lid, op, lid });
    try self.emitIndent();
    try self.emit("}} else {{\n", .{});
    try self.emitIndent();
    try self.emit("    var _si: usize = 0;\n", .{});
    try self.emitIndent();
    try self.emit("    while (_si < _sv_n_{d}) : (_si += 1) try _sundapy_strict_setitem(&{s}, _si, _sundapy_strict_index({s}, _si) {s} _sundapy_strict_index({s}, _si));\n", .{ lid, c_esc, a_esc, op, b_esc });
    try self.emitIndent();
    try self.emit("}}\n", .{});
    self.indent_level -= 1;
    try self.emitIndent();
    try self.emit("}}\n", .{});
    return true;
}

fn emitSimdScalarBroadcast(self: *Transpiler, stop_node: *ast.Node, c_raw: []const u8, a_raw: []const u8, scalar_node: *ast.Node, op: []const u8) !bool {
    const c_esc = try self.escapeKeyword(self.scoped_aliases.get(c_raw) orelse c_raw);
    defer self.allocator.free(c_esc);
    const a_esc = try self.escapeKeyword(self.scoped_aliases.get(a_raw) orelse a_raw);
    defer self.allocator.free(a_esc);

    self.label_counter += 1;
    const lid = self.label_counter;
    const is_div = std.mem.eql(u8, op, "/");
    try self.emit("{{\n", .{});
    self.indent_level += 1;
    try self.emitIndent();
    try self.emit("const _sv_n_{d}: usize = @intCast(@max(@as(i64, 0), @as(i64, @intCast(", .{lid});
    try self.transpileExprStrict(stop_node);
    try self.emit("))));\n", .{});
    try self.emitIndent();
    try self.emit("const _sv_c_{d} = _sundapy_simd_slice(&{s});\n", .{ lid, c_esc });
    try self.emitIndent();
    try self.emit("const _sv_a_{d} = _sundapy_simd_slice(&{s});\n", .{ lid, a_esc });
    try self.emitIndent();
    try self.emit("const _SV_ET_{d} = @typeInfo(@TypeOf(_sv_c_{d})).pointer.child;\n", .{ lid, lid });
    try self.emitIndent();
    try self.emit("const _sv_k_{d} = ", .{lid});
    try self.transpileExprStrict(scalar_node);
    try self.emit(";\n", .{});
    try self.emitIndent();
    if (is_div) {
        try self.emit("if (comptime (!@typeInfo(@TypeOf(_sv_c_{d})).pointer.attrs.@\"const\" and @typeInfo(_SV_ET_{d}) == .float and @typeInfo(@TypeOf(_sv_a_{d})).pointer.child == _SV_ET_{d} and (@TypeOf(_sv_k_{d}) == _SV_ET_{d} or @TypeOf(_sv_k_{d}) == comptime_int or @TypeOf(_sv_k_{d}) == comptime_float))) {{\n", .{ lid, lid, lid, lid, lid, lid, lid, lid });
    } else {
        try self.emit("if (comptime (!@typeInfo(@TypeOf(_sv_c_{d})).pointer.attrs.@\"const\" and _sundapy_simd_is_num(_SV_ET_{d}) and @typeInfo(@TypeOf(_sv_a_{d})).pointer.child == _SV_ET_{d} and (@TypeOf(_sv_k_{d}) == _SV_ET_{d} or @TypeOf(_sv_k_{d}) == comptime_int or @TypeOf(_sv_k_{d}) == comptime_float))) {{\n", .{ lid, lid, lid, lid, lid, lid, lid, lid });
    }
    try self.emitIndent();
    try self.emit("    const _VLen = comptime (std.simd.suggestVectorLength(_SV_ET_{d}) orelse 4);\n", .{lid});
    try self.emitIndent();
    try self.emit("    const _Vec = @Vector(_VLen, _SV_ET_{d});\n", .{lid});
    try self.emitIndent();
    try self.emit("    const _kv: _SV_ET_{d} = _sv_k_{d};\n", .{ lid, lid });
    try self.emitIndent();
    try self.emit("    const _vk: _Vec = @splat(_kv);\n", .{});
    try self.emitIndent();
    try self.emit("    var _vi: usize = 0;\n", .{});
    try self.emitIndent();
    try self.emit("    if (_sv_n_{d} <= _sv_c_{d}.len and _sv_n_{d} <= _sv_a_{d}.len) {{\n", .{ lid, lid, lid, lid });
    try self.emitIndent();
    try self.emit("        while (_vi + _VLen <= _sv_n_{d}) : (_vi += _VLen) {{\n", .{lid});
    try self.emitIndent();
    try self.emit("            const _va: _Vec = _sv_a_{d}[_vi..][0.._VLen].*;\n", .{lid});
    try self.emitIndent();
    try self.emit("            _sv_c_{d}[_vi..][0.._VLen].* = _va {s} _vk;\n", .{ lid, op });
    try self.emitIndent();
    try self.emit("        }}\n", .{});
    try self.emitIndent();
    try self.emit("    }}\n", .{});
    try self.emitIndent();
    try self.emit("    while (_vi < _sv_n_{d}) : (_vi += 1) _sv_c_{d}[_vi] = _sv_a_{d}[_vi] {s} _kv;\n", .{ lid, lid, lid, op });
    try self.emitIndent();
    try self.emit("}} else {{\n", .{});
    try self.emitIndent();
    try self.emit("    var _si: usize = 0;\n", .{});
    try self.emitIndent();
    try self.emit("    while (_si < _sv_n_{d}) : (_si += 1) try _sundapy_strict_setitem(&{s}, _si, _sundapy_strict_index({s}, _si) {s} _sv_k_{d});\n", .{ lid, c_esc, a_esc, op, lid });
    try self.emitIndent();
    try self.emit("}}\n", .{});
    self.indent_level -= 1;
    try self.emitIndent();
    try self.emit("}}\n", .{});
    return true;
}

fn emitSimdReduction(self: *Transpiler, stop_node: *ast.Node, acc_raw: []const u8, a_raw: []const u8, b_opt: ?[]const u8) !bool {
    const acc_esc = try self.escapeKeyword(self.scoped_aliases.get(acc_raw) orelse acc_raw);
    defer self.allocator.free(acc_esc);
    const a_esc = try self.escapeKeyword(self.scoped_aliases.get(a_raw) orelse a_raw);
    defer self.allocator.free(a_esc);
    const b_esc: ?[]const u8 = if (b_opt) |br| try self.escapeKeyword(self.scoped_aliases.get(br) orelse br) else null;
    defer if (b_esc) |be| self.allocator.free(be);

    self.label_counter += 1;
    const lid = self.label_counter;
    try self.emit("{{\n", .{});
    self.indent_level += 1;
    try self.emitIndent();
    try self.emit("const _sv_n_{d}: usize = @intCast(@max(@as(i64, 0), @as(i64, @intCast(", .{lid});
    try self.transpileExprStrict(stop_node);
    try self.emit("))));\n", .{});
    try self.emitIndent();
    try self.emit("const _sv_a_{d} = _sundapy_simd_slice(&{s});\n", .{ lid, a_esc });
    if (b_esc) |be| {
        try self.emitIndent();
        try self.emit("const _sv_b_{d} = _sundapy_simd_slice(&{s});\n", .{ lid, be });
    }
    try self.emitIndent();
    try self.emit("const _SV_ET_{d} = @TypeOf({s});\n", .{ lid, acc_esc });
    try self.emitIndent();
    if (b_esc != null) {
        try self.emit("if (comptime (_sundapy_simd_is_num(_SV_ET_{d}) and @typeInfo(@TypeOf(_sv_a_{d})).pointer.child == _SV_ET_{d} and @typeInfo(@TypeOf(_sv_b_{d})).pointer.child == _SV_ET_{d})) {{\n", .{ lid, lid, lid, lid, lid });
    } else {
        try self.emit("if (comptime (_sundapy_simd_is_num(_SV_ET_{d}) and @typeInfo(@TypeOf(_sv_a_{d})).pointer.child == _SV_ET_{d})) {{\n", .{ lid, lid, lid });
    }
    try self.emitIndent();
    try self.emit("    const _VLen = comptime (std.simd.suggestVectorLength(_SV_ET_{d}) orelse 4);\n", .{lid});
    try self.emitIndent();
    try self.emit("    const _Vec = @Vector(_VLen, _SV_ET_{d});\n", .{lid});
    try self.emitIndent();
    try self.emit("    var _vacc: _Vec = @splat(0);\n", .{});
    try self.emitIndent();
    try self.emit("    var _vi: usize = 0;\n", .{});
    if (b_esc != null) {
        try self.emitIndent();
        try self.emit("    if (_sv_n_{d} <= _sv_a_{d}.len and _sv_n_{d} <= _sv_b_{d}.len) {{\n", .{ lid, lid, lid, lid });
        try self.emitIndent();
        try self.emit("        while (_vi + _VLen <= _sv_n_{d}) : (_vi += _VLen) {{\n", .{lid});
        try self.emitIndent();
        try self.emit("            const _va: _Vec = _sv_a_{d}[_vi..][0.._VLen].*;\n", .{lid});
        try self.emitIndent();
        try self.emit("            const _vb: _Vec = _sv_b_{d}[_vi..][0.._VLen].*;\n", .{lid});
        try self.emitIndent();
        try self.emit("            _vacc += _va * _vb;\n", .{});
        try self.emitIndent();
        try self.emit("        }}\n", .{});
        try self.emitIndent();
        try self.emit("    }}\n", .{});
        try self.emitIndent();
        try self.emit("    {s} += @reduce(.Add, _vacc);\n", .{acc_esc});
        try self.emitIndent();
        try self.emit("    while (_vi < _sv_n_{d}) : (_vi += 1) {s} += _sv_a_{d}[_vi] * _sv_b_{d}[_vi];\n", .{ lid, acc_esc, lid, lid });
    } else {
        try self.emitIndent();
        try self.emit("    if (_sv_n_{d} <= _sv_a_{d}.len) {{\n", .{ lid, lid });
        try self.emitIndent();
        try self.emit("        while (_vi + _VLen <= _sv_n_{d}) : (_vi += _VLen) {{\n", .{lid});
        try self.emitIndent();
        try self.emit("            const _va: _Vec = _sv_a_{d}[_vi..][0.._VLen].*;\n", .{lid});
        try self.emitIndent();
        try self.emit("            _vacc += _va;\n", .{});
        try self.emitIndent();
        try self.emit("        }}\n", .{});
        try self.emitIndent();
        try self.emit("    }}\n", .{});
        try self.emitIndent();
        try self.emit("    {s} += @reduce(.Add, _vacc);\n", .{acc_esc});
        try self.emitIndent();
        try self.emit("    while (_vi < _sv_n_{d}) : (_vi += 1) {s} += _sv_a_{d}[_vi];\n", .{ lid, acc_esc, lid });
    }
    try self.emitIndent();
    try self.emit("}} else {{\n", .{});
    try self.emitIndent();
    try self.emit("    var _si: usize = 0;\n", .{});
    try self.emitIndent();
    if (b_esc) |be| {
        try self.emit("    while (_si < _sv_n_{d}) : (_si += 1) {s} += _sundapy_strict_index({s}, _si) * _sundapy_strict_index({s}, _si);\n", .{ lid, acc_esc, a_esc, be });
    } else {
        try self.emit("    while (_si < _sv_n_{d}) : (_si += 1) {s} += _sundapy_strict_index({s}, _si);\n", .{ lid, acc_esc, a_esc });
    }
    try self.emitIndent();
    try self.emit("}}\n", .{});
    self.indent_level -= 1;
    try self.emitIndent();
    try self.emit("}}\n", .{});
    return true;
}
