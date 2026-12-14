const std = @import("std");
const Transpiler = @import("../transpiler.zig").Transpiler;
const gen_for = @import("stmt_gen_for.zig");

pub fn tryLowerZip(
    self: *Transpiler,
    f: anytype,
    call_node: anytype,
    declared_vars: *std.StringHashMap(bool),
    strict_funcs: *std.StringHashMap(bool),
) anyerror!bool {
    const num_args = call_node.args.items.len;
    if (num_args < 2) return false;

    var target_list: std.ArrayList([]const u8) = .empty;
    defer target_list.deinit(self.allocator);

    const iter_str = std.mem.trim(u8, f.iterator, " ");
    var split = std.mem.splitSequence(u8, iter_str, ",");
    while (split.next()) |item| {
        const trimmed = std.mem.trim(u8, item, " ");
        if (trimmed.len > 0) try target_list.append(self.allocator, trimmed);
    }
    if (target_list.items.len != num_args) return false;

    try self.emit("{{\n", .{});
    self.indent_level += 1;
    const lid = self.indent_level;

    for (call_node.args.items, 0..) |arg, idx| {
        try self.emitIndent();
        try self.emit("var _zip_{d}_{d} = Dynamic.fromAny(", .{ idx, lid });
        try self.transpileExpr(arg);
        try self.emit("); _ = &_zip_{d}_{d};\n", .{ idx, lid });
    }

    try self.emitIndent();
    try self.emit("const _zip_seq_{d} = ", .{lid});
    for (0..num_args) |idx| {
        if (idx > 0) try self.emit(" and ", .{});
        try self.emit("(switch (_zip_{d}_{d}.value) {{ .list_type, .tuple_type, .range_type, .str_type, .bytes_type => true, else => false }})", .{ idx, lid });
    }
    try self.emit(";\n", .{});

    try self.emitIndent();
    try self.emit("var _min_len_{d}: usize = 0;\n", .{lid});
    try self.emitIndent();
    try self.emit("var _zits_{d}: [{d}]Dynamic = undefined;\n", .{ lid, num_args });
    try self.emitIndent();
    try self.emit("var _zvals_{d}: [{d}]Dynamic = undefined;\n", .{ lid, num_args });
    try self.emitIndent();
    try self.emit("if (_zip_seq_{d}) {{\n", .{lid});
    try self.emitIndent();
    try self.emit("    _min_len_{d} = @min(", .{lid});
    for (0..num_args) |i| {
        if (i > 0) try self.emit(", ", .{});
        try self.emit("_zip_{d}_{d}.len()", .{ i, lid });
    }
    try self.emit(");\n", .{});
    try self.emitIndent();
    try self.emit("}} else {{\n", .{});
    for (0..num_args) |idx| {
        try self.emitIndent();
        try self.emit("    _zits_{d}[{d}] = Dynamic.builtin_iter(_sundapy_arena.alloc, &[_]Dynamic{{_zip_{d}_{d}}});\n", .{ lid, idx, idx, lid });
    }
    try self.emitIndent();
    try self.emit("}}\n", .{});
    try self.emitIndent();
    try self.emit("_ = &_zits_{d}; _ = &_zvals_{d}; _ = &_min_len_{d};\n", .{ lid, lid, lid });
    try self.emitIndent();
    try self.emit("var iter_idx_{d}: usize = 0;\n", .{lid});

    var declared_here: std.ArrayList([]const u8) = .empty;
    defer {
        for (declared_here.items) |n| _ = declared_vars.remove(n);
        declared_here.deinit(self.allocator);
    }
    for (target_list.items) |t_raw| {
        try self.escape_analyzer.variables.put(t_raw, .{ .name = t_raw, .class = .stack, .is_primitive = false });
        const is_decl = declared_vars.contains(t_raw) or self.scoped_aliases.contains(t_raw);
        const t_dest = if (self.scoped_aliases.get(t_raw)) |a| a else try self.escapeKeyword(t_raw);
        defer if (self.scoped_aliases.get(t_raw) == null) self.allocator.free(t_dest);
        try self.emitIndent();
        if (is_decl) {
            try self.emit("{s} = dynamic.Dynamic.initNone();\n", .{t_dest});
        } else {
            try self.emit("var {s} = dynamic.Dynamic.initNone(); _ = &{s};\n", .{ t_dest, t_dest });
            try declared_vars.put(t_raw, true);
            try declared_here.append(self.allocator, t_raw);
        }
    }

    try self.emitIndent();
    try self.emit("while (blk_zp_{d}: {{\n", .{lid});
    try self.emitIndent();
    try self.emit("    if (_zip_seq_{d}) {{\n", .{lid});
    try self.emitIndent();
    try self.emit("        if (iter_idx_{d} >= _min_len_{d}) break :blk_zp_{d} false;\n", .{ lid, lid, lid });
    try self.emitIndent();
    try self.emit("        iter_idx_{d} += 1; break :blk_zp_{d} true;\n", .{ lid, lid });
    try self.emitIndent();
    try self.emit("    }} else {{\n", .{});
    const ez_var = try std.fmt.allocPrint(self.allocator, "ez_{d}", .{lid});
    defer self.allocator.free(ez_var);
    for (0..num_args) |idx| {
        try self.emitIndent();
        try self.emit("        _zvals_{d}[{d}] = Dynamic.builtin_next_try(_sundapy_arena.alloc, &[_]Dynamic{{_zits_{d}[{d}]}}) catch |ez_{d}| {{ if (ez_{d} == error.StopIteration) break :blk_zp_{d} false; ", .{ lid, idx, lid, idx, lid, lid, lid });
        try gen_for.emitNextErrPropagate(self, "blk_zp_", lid, ez_var);
        try self.emit(" }};\n", .{});
    }
    try self.emitIndent();
    try self.emit("        break :blk_zp_{d} true;\n", .{lid});
    try self.emitIndent();
    try self.emit("    }}\n", .{});
    try self.emitIndent();
    try self.emit("}}) {{\n", .{});
    self.indent_level += 1;

    for (target_list.items, 0..) |t_raw, idx| {
        const t_dest = if (self.scoped_aliases.get(t_raw)) |a| a else try self.escapeKeyword(t_raw);
        defer if (self.scoped_aliases.get(t_raw) == null) self.allocator.free(t_dest);
        try self.emitIndent();
        try self.emit("{s} = if (_zip_seq_{d}) _zip_{d}_{d}.getItem(iter_idx_{d} - 1) else _zvals_{d}[{d}];\n", .{ t_dest, lid, idx, lid, lid, lid, idx });
    }

    for (f.body.items) |stmt| try self.transpileStmt(stmt, declared_vars, strict_funcs);

    self.indent_level -= 1;
    try self.emitIndent();
    try self.emit("}}\n", .{});
    self.indent_level -= 1;
    try self.emitIndent();
    try self.emit("}}\n", .{});
    return true;
}
