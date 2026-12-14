const std = @import("std");
const ast = @import("../../core/ast.zig");
const Transpiler = @import("../transpiler.zig").Transpiler;

pub fn hasSplatOrKwSplat(args: []const *ast.Node) bool {
    for (args) |arg| {
        if (arg.* == .starred or (arg.* == .unary and std.mem.eql(u8, arg.unary.op, "*"))) return true;
        if (arg.* == .unary and std.mem.eql(u8, arg.unary.op, "**")) return true;
    }
    return false;
}

pub fn emitSplatUnpack(self: *Transpiler, lid: usize, args: []const *ast.Node, kwargs: []const ast.KeywordArg) anyerror!void {
    try self.emit("        var _args_list_{d} = std.ArrayList(Dynamic).empty;\n", .{lid});
    try self.emit("        defer _args_list_{d}.deinit(_sundapy_arena.alloc);\n", .{lid});
    try self.emit("        var _kwargs_dict_{d} = dynamic.Dynamic.initDict(_sundapy_arena.alloc); _ = &_kwargs_dict_{d};\n", .{ lid, lid });
    for (args, 0..) |arg, arg_idx| {
        if (arg.* == .starred or (arg.* == .unary and std.mem.eql(u8, arg.unary.op, "*"))) {
            const val_node = if (arg.* == .starred) arg.starred.value else arg.unary.right;
            try self.emit("        const _splat_val_{d}_{d} = Dynamic.fromAny(", .{ lid, arg_idx });
            try self.transpileExpr(val_node);
            try self.emit(");\n", .{});
            try self.emit("        if (_splat_val_{d}_{d}.value == .tuple_type) {{\n", .{ lid, arg_idx });
            try self.emit("            try _args_list_{d}.appendSlice(_sundapy_arena.alloc, _splat_val_{d}_{d}.value.tuple_type.items);\n", .{ lid, lid, arg_idx });
            try self.emit("        }} else if (_splat_val_{d}_{d}.value == .list_type) {{\n", .{ lid, arg_idx });
            try self.emit("            try _args_list_{d}.appendSlice(_sundapy_arena.alloc, _splat_val_{d}_{d}.value.list_type.items.items);\n", .{ lid, lid, arg_idx });
            try self.emit("        }} else {{\n", .{});
            try self.emit("            try _args_list_{d}.append(_sundapy_arena.alloc, _splat_val_{d}_{d});\n", .{ lid, lid, arg_idx });
            try self.emit("        }}\n", .{});
        } else if (arg.* == .unary and std.mem.eql(u8, arg.unary.op, "**")) {
            try self.emit("        const _kw_splat_val_{d}_{d} = Dynamic.fromAny(", .{ lid, arg_idx });
            try self.transpileExpr(arg.unary.right);
            try self.emit(");\n", .{});
            try self.emit("        if (_kw_splat_val_{d}_{d}.value == .dict_type) {{\n", .{ lid, arg_idx });
            try self.emit("            var _kw_it_{d}_{d} = _kw_splat_val_{d}_{d}.value.dict_type.map.iterator();\n", .{ lid, arg_idx, lid, arg_idx });
            try self.emit("            while (_kw_it_{d}_{d}.next()) |_entry| {{\n", .{ lid, arg_idx });
            try self.emit("                try _kwargs_dict_{d}.setDynamicItem(Dynamic.initStr(_entry.key_ptr.*), _entry.value_ptr.value);\n", .{lid});
            try self.emit("            }}\n", .{});
            try self.emit("        }}\n", .{});
        } else {
            try self.emit("        try _args_list_{d}.append(_sundapy_arena.alloc, Dynamic.fromAny(", .{lid});
            try self.transpileExpr(arg);
            try self.emit("));\n", .{});
        }
    }
    for (kwargs) |kw| {
        try self.emit("        _kwargs_dict_{d}.setDynamicItem(dynamic.Dynamic.initStr(\"{s}\"), Dynamic.fromAny(", .{ lid, kw.key });
        try self.transpileExpr(kw.value);
        try self.emit(")) catch {{}};\n", .{});
    }
}
