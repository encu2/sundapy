const std = @import("std");
const Transpiler = @import("../transpiler.zig").Transpiler;
const driver_helper = @import("../driver_helper.zig");

pub fn transpileDynamicBuiltinCall(self: *Transpiler, c: anytype, name: []const u8) anyerror!bool {
    const builtins_0_err = [_][]const u8{ "dict", "list", "set", "tuple" };
    for (builtins_0_err) |b| {
        if (std.mem.eql(u8, name, b)) {
            try driver_helper.emitPropagateOpen(self);
            try self.emit("Dynamic.builtin_{s}(_sundapy_arena.alloc", .{name});
            if (c.args.items.len > 0) {
                try self.emit(", ", .{});
                try @import("expr_builtin_helper.zig").emitDynWrappedArg(self, c.args.items[0]);
            } else {
                try self.emit(", Dynamic.initNone()", .{});
            }
            try self.emit(")", .{});
            try driver_helper.emitPropagateClose(self);
            return true;
        }
    }

    const builtins_0_alloc = [_][]const u8{ "bytearray", "bytes", "frozenset", "object", "super", "breakpoint" };
    for (builtins_0_alloc) |b| {
        if (std.mem.eql(u8, name, b)) {
            try self.emit("Dynamic.builtin_{s}(_sundapy_arena.alloc", .{name});
            if (c.args.items.len > 0) {
                try self.emit(", ", .{});
                try @import("expr_builtin_helper.zig").emitDynWrappedArg(self, c.args.items[0]);
            } else {
                try self.emit(", Dynamic.initNone()", .{});
            }
            try self.emit(")", .{});
            return true;
        }
    }

    const builtins_1_alloc = [_][]const u8{ "str", "ascii", "bin", "chr", "hex", "oct", "repr" };
    for (builtins_1_alloc) |b| {
        if (std.mem.eql(u8, name, b)) {
            try driver_helper.emitPropagateOpen(self);
            try self.emit("_sundapy_dyn_1_alloc(\"try_builtin_{s}\", _sundapy_arena.alloc, ", .{name});
            try self.transpileExpr(c.args.items[0]);
            try self.emit(")", .{});
            try driver_helper.emitPropagateClose(self);
            return true;
        }
    }

    if (std.mem.eql(u8, name, "sum") and c.args.items.len >= 2) {
        try driver_helper.emitPropagateOpen(self);
        try self.emit("(blk_sum_{d}: {{\n", .{self.label_counter + 1});
        self.label_counter += 1;
        const sid = self.label_counter;
        try self.emit("    const _s0_{d} = _sundapy_dyn_1(\"builtin_sum\", ", .{sid});
        try self.transpileExpr(c.args.items[0]);
        try self.emit(") catch |_e| break :blk_sum_{d} @as(anyerror!Dynamic, _e);\n", .{sid});
        try self.emit("    const _s1_{d} = _sundapy_as_dyn(", .{sid});
        try self.transpileExpr(c.args.items[1]);
        try self.emit(") catch |_e| break :blk_sum_{d} @as(anyerror!Dynamic, _e);\n", .{sid});
        try self.emit("    break :blk_sum_{d} _s0_{d}.add(_s1_{d});\n}})", .{ sid, sid, sid });
        try driver_helper.emitPropagateClose(self);
        return true;
    }

    const builtins_1 = [_][]const u8{ "len", "type", "int", "float", "bool", "sum", "abs", "all", "any", "callable", "enumerate", "hash", "id", "ord", "reversed", "round", "sorted" };
    for (builtins_1) |b| {
        if (std.mem.eql(u8, name, b)) {
            try driver_helper.emitPropagateOpen(self);
            try self.emit("_sundapy_dyn_1(\"builtin_{s}\", ", .{name});
            try self.transpileExpr(c.args.items[0]);
            try self.emit(")", .{});
            try driver_helper.emitPropagateClose(self);
            return true;
        }
    }

    const builtins_2 = [_][]const u8{ "divmod", "pow", "format", "issubclass" };
    for (builtins_2) |b| {
        if (std.mem.eql(u8, name, b)) {
            try driver_helper.emitPropagateOpen(self);
            try self.emit("_sundapy_dyn_2(\"builtin_{s}\", ", .{name});
            try self.transpileExpr(c.args.items[0]);
            try self.emit(", ", .{});
            try self.transpileExpr(c.args.items[1]);
            try self.emit(")", .{});
            try driver_helper.emitPropagateClose(self);
            return true;
        }
    }

    if (std.mem.eql(u8, name, "getattr") or std.mem.eql(u8, name, "hasattr")) {
        if (c.args.items.len >= 2 and c.args.items[0].* == .identifier) {
            const id = c.args.items[0].identifier.name;
            var is_mod = false;
            for (self.imported_modules.items) |mod| {
                if (std.mem.eql(u8, id, mod)) { is_mod = true; break; }
            }
            if (!is_mod and self.module_aliases.get(id) != null) is_mod = true;
            if (is_mod) {
                self.label_counter += 1;
                const lid = self.label_counter;
                const esc_id = try self.escapeKeyword(id);
                defer self.allocator.free(esc_id);
                try self.emit("((blk_{d}: {{\n", .{lid});
                const is_hasattr = std.mem.eql(u8, name, "hasattr");
                if (c.args.items[1].* == .string) {
                    const lit_attr = c.args.items[1].string;
                    try self.emit("    if (comptime @hasDecl({s}, \"{s}\")) {{\n", .{ esc_id, lit_attr });
                    if (is_hasattr) {
                        try self.emit("        break :blk_{d} Dynamic.initBool(true);\n", .{lid});
                    } else {
                        try self.emit("        break :blk_{d} Dynamic.fromAny({s}.{s});\n", .{ lid, esc_id, lit_attr });
                    }
                    try self.emit("    }}\n", .{});
                }
                try self.emit("    if (comptime @hasDecl({s}, \"builtin_getattr\")) {{\n", .{esc_id});
                try self.emit("        const _attr_name = ", .{});
                try self.transpileExpr(c.args.items[1]);
                try self.emit(";\n", .{});
                try self.emit("        const _attr_str = if (_attr_name.value == .str_type) _attr_name.value.str_type else \"\";\n", .{});
                if (is_hasattr) {
                    try self.emit("        break :blk_{d} Dynamic.initBool(!{s}.builtin_getattr(_attr_str).isNone());\n", .{ lid, esc_id });
                } else {
                    try self.emit("        break :blk_{d} {s}.builtin_getattr(_attr_str);\n", .{ lid, esc_id });
                }
                try self.emit("    }}\n", .{});
                if (is_hasattr) {
                    try self.emit("    break :blk_{d} Dynamic.initBool(false);\n", .{lid});
                } else if (c.args.items.len >= 3) {
                    try self.emit("    break :blk_{d} Dynamic.fromAny(", .{lid});
                    try self.transpileExpr(c.args.items[2]);
                    try self.emit(");\n", .{});
                } else {
                    try self.emit("    break :blk_{d} Dynamic.initNone();\n", .{lid});
                }
                try self.emit("}}))", .{});
                return true;
            }
            if (self.classes.contains(id) and c.args.items[1].* == .string) {
                try @import("expr_builtin_helper.zig").emitClassGetAttr(self, c, id, name);
                return true;
            }
            if (try @import("../stmt/stmt_annotations.zig").emitFnAttrBuiltin(self, c, id, name)) return true;
        }
    }

    const helper = @import("expr_builtin_helper.zig");
    if (std.mem.eql(u8, name, "next")) {
        if (self.in_defer or self.try_depth > 0) try self.emit("(", .{}) else try self.emit("(try ", .{});
        try self.emit("Dynamic.builtin_next_try(_sundapy_arena.alloc, &[_]Dynamic{{", .{});
        for (c.args.items, 0..) |arg, idx| {
            try helper.emitDynWrappedArg(self, arg);
            if (idx < c.args.items.len - 1) try self.emit(", ", .{});
        }
        try self.emit("}})", .{});
        if (self.in_defer) {
            try self.emit(" catch Dynamic.initNone())", .{});
        } else if (self.try_depth > 0) {
            self.label_counter += 1;
            try self.emit(" catch |err_{d}| break :try_blk_{d} err_{d})", .{ self.label_counter, self.try_depth, self.label_counter });
        } else {
            try self.emit(")", .{});
        }
        return true;
    }

    if (std.mem.eql(u8, name, "globals") or std.mem.eql(u8, name, "locals")) {
        try driver_helper.emitPropagateOpen(self);
        try self.emit("Dynamic.tryInitDict(_sundapy_arena.alloc)", .{});
        try driver_helper.emitPropagateClose(self);
        return true;
    }

    const builtins_multi = [_][]const u8{ "zip", "open", "complex", "dir", "getattr", "setattr", "hasattr", "delattr", "filter", "map", "iter", "help", "memoryview", "slice", "vars", "__import__" };
    for (builtins_multi) |b| {
        if (std.mem.eql(u8, name, b)) {
            if (std.mem.eql(u8, name, "zip")) {
                try driver_helper.emitPropagateOpen(self);
                try self.emit("_sundapy_zip(_sundapy_arena.alloc, &[_]Dynamic{{", .{});
            } else if (std.mem.eql(u8, name, "getattr")) {
                try self.emit("dynamic.builtin_getattr_func(_sundapy_arena.alloc, &[_]Dynamic{{", .{});
            } else {
                try self.emit("Dynamic.builtin_{s}(_sundapy_arena.alloc, &[_]Dynamic{{", .{name});
            }
            for (c.args.items, 0..) |arg, idx| {
                try helper.emitDynWrappedArg(self, arg);
                if (idx < c.args.items.len - 1) try self.emit(", ", .{});
            }
            try self.emit("}})", .{});
            if (std.mem.eql(u8, name, "zip")) {
                try driver_helper.emitPropagateClose(self);
            }
            return true;
        }
    }

    return false;
}
