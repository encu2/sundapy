const std = @import("std");
const ast = @import("../../core/ast.zig");
const Transpiler = @import("../transpiler.zig").Transpiler;

pub fn defHasVarargs(self: *const Transpiler, d: anytype) bool {
    if (self.is_strict or d.is_async) return false;
    for (d.params.items) |p| {
        if (p.is_vararg or p.is_varkw) return true;
    }
    return false;
}

pub fn emitVarargHeader(self: *Transpiler, esc_def_name: []const u8) !void {
    try self.emit("pub fn {s}(_sp_alloc: std.mem.Allocator, _sp_args: []const Dynamic, _sp_kwargs: ?Dynamic) anyerror!Dynamic {{\n", .{esc_def_name});
}

pub fn extractVarargParams(self: *Transpiler, d: anytype, out_tmps: *std.ArrayList([]const u8)) !void {
    try self.emitIndent();
    try self.emit("_ = _sp_alloc; _ = &_sp_args; _ = &_sp_kwargs;\n", .{});
    var pos_idx: usize = 0;
    var seen_vararg = false;
    for (d.params.items, 0..) |p, idx| {
        const tmp = try std.fmt.allocPrint(self.allocator, "__sundapy_vp_{d}", .{idx});
        try out_tmps.append(self.allocator, tmp);
        try self.emitIndent();
        if (p.is_vararg) {
            seen_vararg = true;
            try self.emit("const {s} = Dynamic.initTuple(_sundapy_arena.alloc, if (_sp_args.len > {d}) _sp_args[{d}..] else &[_]Dynamic{{}});\n", .{ tmp, pos_idx, pos_idx });
        } else if (p.is_varkw) {
            try self.emit("const {s} = if (_sp_kwargs) |__sp_kw| __sp_kw else Dynamic.initDict(_sundapy_arena.alloc);\n", .{tmp});
        } else {
            try self.emit("const {s} = blk_vp_{d}: {{\n", .{ tmp, idx });
            if (!seen_vararg) {
                try self.emitIndent();
                try self.emit("    if (_sp_args.len > {d}) break :blk_vp_{d} _sp_args[{d}];\n", .{ pos_idx, idx, pos_idx });
                pos_idx += 1;
            }
            try self.emitIndent();
            try self.emit("    if (_sp_kwargs) |__sp_kw| {{ if (__sp_kw.getDynamicItem(Dynamic.initStr(\"{s}\"))) |kv| break :blk_vp_{d} kv else |_| {{}} }}\n", .{ p.name, idx });
            try self.emitIndent();
            if (p.default_value) |dv| {
                try self.emit("    break :blk_vp_{d} ", .{idx});
                try self.transpileExpr(dv);
                try self.emit(";\n", .{});
            } else {
                try self.emit("    break :blk_vp_{d} Dynamic.initNone();\n", .{idx});
            }
            try self.emitIndent();
            try self.emit("}};\n", .{});
        }
    }
}

pub fn emitAsyncDefHeader(
    self: *Transpiler,
    d: anytype,
    esc_def_name: []const u8,
    global_vars: *std.StringHashMap(bool),
    has_nested_def: bool,
) !void {
    const isParamShadow = @import("stmt_def.zig").isParamShadow;
    try self.emit("pub fn {s}(", .{esc_def_name});
    for (d.params.items, 0..) |p, idx| {
        const esc_p = try self.escapeKeyword(p.name);
        defer self.allocator.free(esc_p);
        const p_name = if (isParamShadow(self, global_vars, d.name, p.name))
            try std.fmt.allocPrint(self.allocator, "__sundapy_p_{s}", .{p.name})
        else
            try self.allocator.dupe(u8, esc_p);
        defer self.allocator.free(p_name);
        try self.emit("{s}: Dynamic", .{p_name});
        if (idx < d.params.items.len - 1) try self.emit(", ", .{});
    }
    try self.emit(") anyerror!Dynamic {{\n", .{});
    self.indent_level += 1;
    try self.emitIndent();
    try self.emit("var _args = std.ArrayList(Dynamic).empty; _ = &_args;\n", .{});
    for (d.params.items) |p| {
        try self.emitIndent();
        const esc_p = try self.escapeKeyword(p.name);
        defer self.allocator.free(esc_p);
        const p_name = if (isParamShadow(self, global_vars, d.name, p.name))
            try std.fmt.allocPrint(self.allocator, "__sundapy_p_{s}", .{p.name})
        else
            try self.allocator.dupe(u8, esc_p);
        defer self.allocator.free(p_name);
        try self.emit("try _args.append(_sundapy_arena.alloc, {s});\n", .{p_name});
    }
    const asyncio_slash = try self.getModSlash("asyncio");
    defer self.allocator.free(asyncio_slash);
    try self.emitIndent();
    try self.emit("return try @import(\"{s}.zig\").createTask({s}_async_impl, _args.items);\n", .{ asyncio_slash, d.name });
    self.indent_level -= 1;
    try self.emit("}}\n", .{});

    try self.emit("pub fn {s}_async_impl(_args: []const Dynamic) anyerror!Dynamic {{\n", .{d.name});
    self.indent_level += 1;
    if (d.params.items.len == 0) {
        try self.emitIndent();
        try self.emit("_ = _args;\n", .{});
    }
    if (!has_nested_def) for (d.params.items, 0..) |p, idx| {
        try self.emitIndent();
        if (global_vars.contains(p.name) or std.mem.eql(u8, p.name, d.name)) {
            const v_ident = try std.fmt.allocPrint(self.allocator, "__sundapy_v_{s}", .{p.name});
            defer self.allocator.free(v_ident);
            try self.emit("var {s} = _args[{d}]; _ = &{s};\n", .{ v_ident, idx, v_ident });
            try self.scoped_aliases.put(p.name, try self.allocator.dupe(u8, v_ident));
        } else {
            try self.emit("var {s} = _args[{d}]; _ = &{s};\n", .{ p.name, idx, p.name });
        }
    };
}
