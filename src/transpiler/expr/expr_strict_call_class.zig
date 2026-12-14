const std = @import("std");
const Transpiler = @import("../transpiler.zig").Transpiler;
const helper = @import("../driver_helper.zig");

const ast = @import("../../core/ast.zig");

fn emitCallArgsTuple(self: *Transpiler, args: []const *ast.Node) anyerror!void {
    try self.emit(".{{", .{});
    for (args, 0..) |arg, idx| {
        if (idx > 0) try self.emit(", ", .{});
        if (self.is_strict) try self.transpileExprStrict(arg) else try self.transpileExpr(arg);
    }
    try self.emit("}}", .{});
}

fn emitDynamicCallFallback(self: *Transpiler, args: []const *ast.Node, lid: usize, var_name: []const u8) anyerror!void {
    try self.emit("var {s} = [", .{var_name});
    try self.emit("{d}]Dynamic{{", .{args.len});
    for (args, 0..) |arg, idx| {
        if (idx > 0) try self.emit(", ", .{});
        if (self.is_strict) try self.emit("Dynamic.fromAny(", .{});
        if (self.is_strict) try self.transpileExprStrict(arg) else try self.transpileExpr(arg);
        if (self.is_strict) try self.emit(")", .{});
    }
    try self.emit("}}; _ = &{s};\n", .{var_name});
    _ = lid;
}

pub fn transpileStrictClassCall(self: *Transpiler, c: anytype, name: []const u8) anyerror!bool {
    var is_class = false;
    if (std.mem.lastIndexOf(u8, name, ".")) |last_dot| {
        const base_name = name[last_dot + 1..];
        is_class = base_name.len > 0 and base_name[0] >= 'A' and base_name[0] <= 'Z';
    } else {
        is_class = name.len > 0 and name[0] >= 'A' and name[0] <= 'Z';
    }

    if (!self.classes.contains(name) and !is_class) return false;

    const has_splat = @import("expr_splat.zig").hasSplatOrKwSplat(c.args.items);
    const known_local = self.classes.contains(name) or std.mem.indexOfScalar(u8, name, '.') != null;
    if (self.is_strict and known_local and !has_splat and c.kwargs.items.len == 0) return false;

    self.label_counter += 1;
    const lid = self.label_counter;
    const esc_name = try self.escapeKeyword(name);
    defer self.allocator.free(esc_name);
    const bare = helper.bareIdent(name);

    if (!has_splat and c.kwargs.items.len == 0 and known_local) {
        try self.emit("(blk_{d}: {{ const _ca_{d} = ", .{ lid, lid });
        try emitCallArgsTuple(self, c.args.items);
        try self.emit("; break :blk_{d} if (comptime @TypeOf({s}) == type) ", .{ lid, esc_name });
        try helper.emitPropagateOpen(self);
        try self.emit("_sundapy_construct({s}, _ca_{d})", .{ esc_name, lid });
        if (self.in_defer) try self.emit(" catch undefined)", .{}) else try helper.emitPropagateClose(self);
        try self.emit(" else ", .{});
        try helper.emitPropagateOpen(self);
        try self.emit("_sundapy_call({s}, _ca_{d}, ", .{ esc_name, lid });
        try @import("expr_method_helper.zig").emitArgPtrTuple(self, c.args.items);
        try self.emit(")", .{});
        try helper.emitPropagateClose(self);
        try self.emit("; }})", .{});
        return true;
    }

    try self.emit("(blk_{d}: {{\n", .{lid});
    if (!known_local) {
        try self.emit("    if (comptime @hasDecl(@This(), \"_sundapy_is_abi_{s}\") and @field(@This(), \"_sundapy_is_abi_{s}\")) {{\n", .{ bare, bare });
        if (c.args.items.len > 0) {
            try self.emit("        ", .{});
            try emitDynamicCallFallback(self, c.args.items, lid, "_args_arr");
        } else {
            try self.emit("        var _args_arr = [_]Dynamic{{}};\n", .{});
        }
        if (c.kwargs.items.len > 0) {
            try self.emit("        var _kwargs_dict_{d} = dynamic.Dynamic.initDict(_sundapy_arena.alloc); _ = &_kwargs_dict_{d};\n", .{ lid, lid });
            for (c.kwargs.items) |kw| {
                try self.emit("        _kwargs_dict_{d}.setDynamicItem(dynamic.Dynamic.initStr(\"{s}\"), ", .{ lid, kw.key });
                if (self.is_strict) try self.emit("Dynamic.fromAny(", .{});
                if (self.is_strict) try self.transpileExprStrict(kw.value) else try self.transpileExpr(kw.value);
                if (self.is_strict) try self.emit(")", .{});
                try self.emit(") catch {{}};\n", .{});
            }
            try self.emit("        break :blk_{d} ", .{lid});
            try helper.emitPropagateOpen(self);
            try self.emit("@field(@This(), \"{s}_dyn\").builtin_call(_sundapy_arena.alloc, &_args_arr, _kwargs_dict_{d})", .{ helper.bareIdent(esc_name), lid });
            try helper.emitPropagateClose(self);
            try self.emit(";\n", .{});
        } else {
            try self.emit("        break :blk_{d} ", .{lid});
            try helper.emitPropagateOpen(self);
            try self.emit("@field(@This(), \"{s}_dyn\").builtin_call(_sundapy_arena.alloc, &_args_arr, null)", .{ helper.bareIdent(esc_name) });
            try helper.emitPropagateClose(self);
            try self.emit(";\n", .{});
        }
        try self.emit("    }}\n", .{});
    }
    if (!has_splat and c.kwargs.items.len == 0) {
        const construct_fn = if (self.is_strict) "_sundapy_construct_strict" else "_sundapy_construct";
        const call_fn = if (self.is_strict) "_sundapy_call_strict" else "_sundapy_call";
        try self.emit("    const _ca_{d} = ", .{lid});
        try emitCallArgsTuple(self, c.args.items);
        try self.emit(";\n    break :blk_{d} if (comptime @TypeOf({s}) == type) ", .{ lid, esc_name });
        try helper.emitPropagateOpen(self);
        try self.emit("{s}({s}, _ca_{d})", .{ construct_fn, esc_name, lid });
        if (self.in_defer) try self.emit(" catch undefined)", .{}) else try helper.emitPropagateClose(self);
        try self.emit(" else ", .{});
        try helper.emitPropagateOpen(self);
        try self.emit("{s}({s}, _ca_{d}", .{ call_fn, esc_name, lid });
        if (!self.is_strict) {
            try self.emit(", ", .{});
            try @import("expr_method_helper.zig").emitArgPtrTuple(self, c.args.items);
        }
        try self.emit(")", .{});
        try helper.emitPropagateClose(self);
        try self.emit(";\n}})", .{});
        return true;
    }

    // Splat or keyword arguments fallback with single arg evaluation
    if (c.kwargs.items.len > 0) {
        try self.emit("    var _kwargs_dict_{d} = dynamic.Dynamic.initDict(_sundapy_arena.alloc); _ = &_kwargs_dict_{d};\n", .{ lid, lid });
        for (c.kwargs.items) |kw| {
            try self.emit("    _kwargs_dict_{d}.setDynamicItem(dynamic.Dynamic.initStr(\"{s}\"), ", .{ lid, kw.key });
            if (self.is_strict) try self.emit("Dynamic.fromAny(", .{});
            if (self.is_strict) try self.transpileExprStrict(kw.value) else try self.transpileExpr(kw.value);
            if (self.is_strict) try self.emit(")", .{});
            try self.emit(") catch {{}};\n", .{});
        }
    }
    try self.emit("    var _args_dyn_{d} = [_]Dynamic{{", .{lid});
    for (c.args.items, 0..) |arg, idx| {
        if (idx > 0) try self.emit(", ", .{});
        if (self.is_strict) try self.emit("Dynamic.fromAny(", .{});
        if (self.is_strict) try self.transpileExprStrict(arg) else try self.transpileExpr(arg);
        if (self.is_strict) try self.emit(")", .{});
    }
    try self.emit("}};\n    const T_{d} = @TypeOf({s});\n", .{ lid, esc_name });
    try self.emit("    if (T_{d} == dynamic.Dynamic) {{\n", .{lid});
    try self.emit("        break :blk_{d} ", .{lid});
    try helper.emitPropagateOpen(self);
    if (c.kwargs.items.len > 0) try self.emit("{s}.builtin_call(_sundapy_arena.alloc, &_args_dyn_{d}, _kwargs_dict_{d})", .{ esc_name, lid, lid }) else try self.emit("{s}.builtin_call(_sundapy_arena.alloc, &_args_dyn_{d}, null)", .{ esc_name, lid });
    try helper.emitPropagateClose(self);
    try self.emit(";\n    }} else if (comptime @typeInfo(T_{d}) == .@\"fn\") {{\n", .{lid});
    try self.emit("        break :blk_{d} ", .{lid});
    try helper.emitPropagateOpen(self);
    if (c.kwargs.items.len > 0) try self.emit("dynamic.toDynamicFunc({s}).builtin_call(_sundapy_arena.alloc, &_args_dyn_{d}, _kwargs_dict_{d})", .{ esc_name, lid, lid }) else try self.emit("dynamic.toDynamicFunc({s}).builtin_call(_sundapy_arena.alloc, &_args_dyn_{d}, null)", .{ esc_name, lid });
    try helper.emitPropagateClose(self);
    try self.emit(";\n    }} else {{\n", .{});
    const kw_arg_s = if (c.kwargs.items.len > 0) try std.fmt.allocPrint(self.allocator, "_kwargs_dict_{d}", .{lid}) else try self.allocator.dupe(u8, "null");
    defer self.allocator.free(kw_arg_s);
    try self.emit("        if (comptime T_{d} == type and @typeInfo({s}) == .@\"struct\" and @hasDecl({s}, \"__init__\")) {{\n", .{ lid, esc_name, esc_name });
    try self.emit("            const _ini_fi_{d} = @typeInfo(@TypeOf(@field({s}, \"__init__\"))).@\"fn\";\n", .{ lid, esc_name });
    try self.emit("            if (comptime _ini_fi_{d}.param_types.len == 2 and _ini_fi_{d}.param_types[1] == []const Dynamic) {{\n", .{ lid, lid });
    try self.emit("                var _obj_{d} = {s}{{}};\n", .{ lid, esc_name });
    try self.emit("                _rt._sundapy_kw_arg = {s};\n", .{kw_arg_s});
    try self.emit("                _ = ", .{});
    try helper.emitPropagateOpen(self);
    try self.emit("_obj_{d}.__init__(&_args_dyn_{d})", .{ lid, lid });
    if (self.in_defer) try self.emit(" catch Dynamic.initNone())", .{}) else try helper.emitPropagateClose(self);
    try self.emit(";\n                break :blk_{d} _obj_{d};\n", .{ lid, lid });
    try self.emit("            }}\n", .{});
    try self.emit("        }}\n", .{});
    try self.emit("        const _ca_{d} = ", .{lid});
    try emitCallArgsTuple(self, c.args.items);
    try self.emit(";\n        break :blk_{d} ", .{lid});
    try helper.emitPropagateOpen(self);
    try self.emit("_sundapy_construct({s}, _ca_{d})", .{ esc_name, lid });
    if (self.in_defer) try self.emit(" catch undefined)", .{}) else try helper.emitPropagateClose(self);
    try self.emit(";\n    }}\n}})", .{});
    return true;
}
