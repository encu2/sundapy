const std = @import("std");
const ast = @import("../../core/ast.zig");
const Transpiler = @import("../transpiler.zig").Transpiler;

fn emitBreakGetattrRes(self: *Transpiler, lid: usize, pad: []const u8, comptime wrap_any: bool) !void {
    const o = if (wrap_any) "Dynamic.fromAny(" else "";
    const c = if (wrap_any) ")" else "";
    if (self.in_defer) {
        try self.emit("{s}break :blk_{d} if (@typeInfo(@TypeOf(_res_{d})) == .error_union) {s}(_res_{d} catch break :blk_{d} Dynamic.initNone()){s} else {s}_res_{d}{s};\n", .{ pad, lid, lid, o, lid, lid, c, o, lid, c });
    } else if (self.try_depth > 0) {
        self.label_counter += 1;
        const eid = self.label_counter;
        try self.emit("{s}break :blk_{d} if (@typeInfo(@TypeOf(_res_{d})) == .error_union) {s}(_res_{d} catch |err_{d}| break :try_blk_{d} err_{d}){s} else {s}_res_{d}{s};\n", .{ pad, lid, lid, o, lid, eid, self.try_depth, eid, c, o, lid, c });
    } else {
        try self.emit("{s}break :blk_{d} if (@typeInfo(@TypeOf(_res_{d})) == .error_union) {s}(try _res_{d}){s} else {s}_res_{d}{s};\n", .{ pad, lid, lid, o, lid, c, o, lid, c });
    }
}

pub fn transpileGetattr(self: *Transpiler, g: anytype) anyerror!void {
    const esc_attr = try self.escapeKeyword(g.attr);
    defer self.allocator.free(esc_attr);
    if (g.target.* == .identifier) {
        const id = g.target.identifier.name;
        var is_mod = false;
        for (self.imported_modules.items) |mod| {
            if (std.mem.eql(u8, id, mod)) { is_mod = true; break; }
        }
        if (!is_mod and self.module_aliases.get(id) != null) is_mod = true;
        if (is_mod) {
            const esc_id_raw = try self.escapeKeyword(id);
            defer self.allocator.free(esc_id_raw);
            // Function-local imports are plain local `const`s, not `_sundapy_mod` decls.
            const esc_id = if (self.isFnLocalImport(id))
                try self.allocator.dupe(u8, esc_id_raw)
            else
                try std.fmt.allocPrint(self.allocator, "_sundapy_mod.{s}", .{esc_id_raw});
            defer self.allocator.free(esc_id);
            const is_lazy_mod = self.lazy_imports.contains(id);
            if (is_lazy_mod) {
                self.label_counter += 1;
                const lz_id = self.label_counter;
                const dh = @import("../driver_helper.zig");
                try self.emit("(blk_lz_{d}: {{ if (comptime @hasDecl({s}, \"__sundapy_module_init\")) ", .{ lz_id, esc_id });
                try dh.emitPropagateOpen(self);
                try self.emit("{s}.__sundapy_module_init()", .{esc_id});
                try dh.emitPropagateCloseOr(self, "{}");
                try self.emit("; break :blk_lz_{d} ", .{lz_id});
            }
            if (self.uses_annotations and std.mem.eql(u8, g.attr, "__annotations__")) {
                try self.emit("(if (comptime @hasDecl({s}, \"__sundapy_mod_annotations\")) {s}.__sundapy_mod_annotations() else Dynamic.initDict(_sundapy_arena.alloc))", .{ esc_id, esc_id });
            } else if (self.is_strict) {
                try self.emit("{s}.{s}", .{ esc_id, esc_attr });
            } else {
                try self.emit("(if (comptime @hasDecl({s}, \"{s}\")) (if (comptime @TypeOf({s}.{s}) == type) {s}.{s} else Dynamic.fromAny({s}.{s})) else if (comptime @hasDecl({s}, \"builtin_getattr\")) {s}.builtin_getattr(\"{s}\") else {s}.{s})", .{
                    esc_id, g.attr, esc_id, esc_attr, esc_id, esc_attr, esc_id, esc_attr,
                    esc_id, esc_id, g.attr,
                    esc_id, esc_attr,
                });
            }
            if (is_lazy_mod) try self.emit("; }})", .{});
            return;
        }
    }

    if (self.uses_annotations and try @import("../stmt/stmt_annotations.zig").emitAttrAnnotation(self, g, true)) {
        return;
    }

    if (self.in_defer) {
        try self.emit("(_sundapy_getattr(", .{});
        try self.transpileExpr(g.target);
        try self.emit(", \"{s}\") catch Dynamic.initNone())", .{g.attr});
    } else if (self.try_depth > 0) {
        self.label_counter += 1;
        const eid = self.label_counter;
        try self.emit("(_sundapy_getattr(", .{});
        try self.transpileExpr(g.target);
        try self.emit(", \"{s}\") catch |err_{d}| break :try_blk_{d} err_{d})", .{ g.attr, eid, self.try_depth, eid });
    } else {
        try self.emit("(try _sundapy_getattr(", .{});
        try self.transpileExpr(g.target);
        try self.emit(", \"{s}\"))", .{g.attr});
    }
}

pub fn transpileSafeGetattr(self: *Transpiler, g: anytype) anyerror!void {
    self.label_counter += 1;
    const lid = self.label_counter;
    try self.emit("((blk_{d}: {{\n", .{lid});
    try self.emit("    const _target_{d} = ", .{lid});
    try self.transpileExpr(g.target);
    try self.emit(";\n", .{});
    try self.emit("    const T_{d} = @TypeOf(_target_{d});\n", .{ lid, lid });
    try self.emit("    if (T_{d} == @TypeOf(null)) break :blk_{d} Dynamic.initNone();\n", .{ lid, lid });
    try self.emit("    if (T_{d} == Dynamic and _target_{d}.isNone()) break :blk_{d} Dynamic.initNone();\n", .{ lid, lid, lid });
    try self.emit("    if (@typeInfo(T_{d}) == .optional and _target_{d} == null) break :blk_{d} Dynamic.initNone();\n", .{ lid, lid, lid });
    try self.emit("    if (T_{d} == Dynamic) break :blk_{d} _target_{d}.builtin_getattr(\"{s}\");\n", .{ lid, lid, lid, g.attr });
    try self.emit("    if (@hasField(T_{d}, \"{s}\")) break :blk_{d} Dynamic.fromAny(@field(_target_{d}, \"{s}\"));\n", .{ lid, g.attr, lid, lid, g.attr });
    try self.emit("    if (@typeInfo(T_{d}) == .pointer and @hasField(@typeInfo(T_{d}).pointer.child, \"{s}\")) break :blk_{d} Dynamic.fromAny(@field(_target_{d}, \"{s}\"));\n", .{ lid, lid, g.attr, lid, lid, g.attr });
    try self.emit("    break :blk_{d} Dynamic.initNone();\n", .{lid});
    try self.emit("}}))", .{});
}

pub fn transpileCoalesceExpr(self: *Transpiler, c: anytype) anyerror!void {
    self.label_counter += 1;
    const lid = self.label_counter;
    try self.emit("((blk_{d}: {{\n", .{lid});
    try self.emit("    const _left_{d} = ", .{lid});
    try self.transpileExpr(c.left);
    try self.emit(";\n", .{});
    try self.emit("    const T_{d} = @TypeOf(_left_{d});\n", .{ lid, lid });
    try self.emit("    if (T_{d} == Dynamic and !_left_{d}.isNone()) break :blk_{d} _left_{d};\n", .{ lid, lid, lid, lid });
    try self.emit("    if (@typeInfo(T_{d}) == .optional and _left_{d} != null) break :blk_{d} Dynamic.fromAny(_left_{d}.?);\n", .{ lid, lid, lid, lid });
    try self.emit("    if (T_{d} != Dynamic and @typeInfo(T_{d}) != .optional and T_{d} != @TypeOf(null)) break :blk_{d} Dynamic.fromAny(_left_{d});\n", .{ lid, lid, lid, lid, lid });
    try self.emit("    break :blk_{d} Dynamic.fromAny(", .{lid});
    try self.transpileExpr(c.right);
    try self.emit(");\n", .{});
    try self.emit("}}))", .{});
}
