const std = @import("std");
const Transpiler = @import("../transpiler.zig").Transpiler;
const driver_helper = @import("../driver_helper.zig");
const strict_types = @import("expr_strict_types.zig");

fn isBuiltinTypeName(cls_name: []const u8) bool {
    const builtins = [_][]const u8{
        "int", "float", "str", "bool", "list", "dict", "tuple", "set", "frozenset",
        "bytes", "bytearray", "range", "ellipsis", "EllipsisType", "object", "type",
        "property", "classmethod", "staticmethod", "slice", "complex",
    };
    for (builtins) |b| {
        if (std.mem.eql(u8, b, cls_name)) return true;
    }
    return false;
}

pub fn transpileStrictBuiltinCall(self: *Transpiler, c: anytype, name: []const u8) anyerror!bool {
    if (try @import("expr_math_intrinsics.zig").tryLowerMathDirectCall(self, c, name)) return true;
    if (!self.classes.contains(name) and !self.isBuiltinShadowed(name) and @import("expr_ident.zig").isBuiltinExceptionName(name)) {
        if (std.mem.eql(u8, name, "ExceptionGroup") or std.mem.eql(u8, name, "BaseExceptionGroup")) {
            if (self.in_defer or self.try_depth > 0) try self.emit("(", .{}) else try self.emit("(try ", .{});
            try self.emit("Dynamic.makeExceptionGroup(_sundapy_arena.alloc, \"{s}\", ", .{name});
            if (c.args.items.len > 0) {
                try @import("expr_builtin_helper.zig").emitDynWrappedArg(self, c.args.items[0]);
            } else {
                try self.emit("Dynamic.initStr(\"\")", .{});
            }
            try self.emit(", ", .{});
            if (c.args.items.len > 1) {
                try @import("expr_builtin_helper.zig").emitDynWrappedArg(self, c.args.items[1]);
            } else {
                try self.emit("Dynamic.initTuple(_sundapy_arena.alloc, &.{{}})", .{});
            }
            try self.emit(")", .{});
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
        try self.emit("Dynamic.makeException(_sundapy_arena.alloc, \"{s}\", &[_]Dynamic{{", .{name});
        for (c.args.items, 0..) |arg, idx| {
            if (idx > 0) try self.emit(", ", .{});
            try @import("expr_builtin_helper.zig").emitDynWrappedArg(self, arg);
        }
        try self.emit("}})", .{});
        return true;
    }
    if (std.mem.eql(u8, name, "range")) {
        if (c.args.items.len >= 1 and c.args.items.len <= 3) {
            const need_try = c.args.items.len == 3;
            if (need_try) try driver_helper.emitPropagateOpen(self);
            try self.emit("_sundapy_range(.{{", .{});
            for (c.args.items, 0..) |arg, idx| {
                if (idx > 0) try self.emit(", ", .{});
                if (self.is_strict) try self.transpileExprStrict(arg) else try strict_types.emitDynLitOrExpr(self, arg);
            }
            try self.emit("}})", .{});
            if (need_try) try driver_helper.emitPropagateClose(self);
        }
        return true;
    } else if (std.mem.eql(u8, name, "len")) {
        if (self.is_strict and c.args.items.len >= 1) {
            try self.emit("_sundapy_strict_len(", .{});
            try self.transpileExprStrict(c.args.items[0]);
            try self.emit(")", .{});
        } else {
            try driver_helper.emitPropagateOpen(self);
            try self.emit("_sundapy_dyn_1(\"builtin_len\", ", .{});
            try self.transpileExpr(c.args.items[0]);
            try self.emit(")", .{});
            try driver_helper.emitPropagateClose(self);
        }
        return true;
    } else if (std.mem.eql(u8, name, "type")) {
        try driver_helper.emitPropagateOpen(self);
        try self.emit("_sundapy_dyn_1(\"builtin_type\", ", .{});
        try self.transpileExpr(c.args.items[0]);
        try self.emit(")", .{});
        try driver_helper.emitPropagateClose(self);
        return true;
    } else if (std.mem.eql(u8, name, "isinstance")) {
        try @import("expr_builtin_helper.zig").emitIsinstance(self, c);
        return true;
    } else if (std.mem.eql(u8, name, "input")) {
        try self.emit("Dynamic.builtin_input(_sundapy_arena.alloc", .{});
        if (c.args.items.len > 0) {
            try self.emit(", ", .{});
            try self.transpileExpr(c.args.items[0]);
        } else {
            try self.emit(", Dynamic.initNone()", .{});
        }
        try self.emit(")", .{});
        return true;
    } else if (std.mem.eql(u8, name, "min") or std.mem.eql(u8, name, "max")) {
        if (self.is_strict and c.args.items.len >= 2) {
            for (0..c.args.items.len - 1) |_| try self.emit("@{s}(", .{name});
            try self.transpileExprStrict(c.args.items[0]);
            for (c.args.items[1..]) |arg| {
                try self.emit(", ", .{});
                try self.transpileExprStrict(arg);
                try self.emit(")", .{});
            }
            return true;
        }
        try self.emit("Dynamic.builtin_{s}(&[_]Dynamic{{", .{name});
        if (c.args.items.len == 1) {
            try driver_helper.emitPropagateOpen(self);
            try self.emit("_sundapy_iter_list(_sundapy_arena.alloc, ", .{});
            try @import("expr_builtin_helper.zig").emitDynWrappedArg(self, c.args.items[0]);
            try self.emit(")", .{});
            try driver_helper.emitPropagateClose(self);
        } else {
            for (c.args.items, 0..) |arg, idx| {
                if (self.is_strict) {
                    try self.emit("Dynamic.fromAny(", .{});
                    try self.transpileExprStrict(arg);
                    try self.emit(")", .{});
                } else {
                    try self.transpileExpr(arg);
                }
                if (idx < c.args.items.len - 1) try self.emit(", ", .{});
            }
        }
        try self.emit("}})", .{});
        return true;
    }

    if (self.is_strict) {
        if (std.mem.eql(u8, name, "float")) {
            if (c.args.items.len == 0) {
                try self.emit("@as(f64, 0.0)", .{});
                return true;
            } else if (c.args.items.len == 1) {
                try self.emit("_sundapy_strict_float(", .{});
                try self.transpileExprStrict(c.args.items[0]);
                try self.emit(")", .{});
                return true;
            }
        } else if (std.mem.eql(u8, name, "int")) {
            if (c.args.items.len == 0) {
                try self.emit("@as(i64, 0)", .{});
                return true;
            } else if (c.args.items.len == 1) {
                try self.emit("_sundapy_strict_int(", .{});
                try self.transpileExprStrict(c.args.items[0]);
                try self.emit(")", .{});
                return true;
            }
        } else if (std.mem.eql(u8, name, "bool")) {
            if (c.args.items.len == 0) {
                try self.emit("false", .{});
                return true;
            } else if (c.args.items.len == 1) {
                try self.emit("_sundapy_strict_bool(", .{});
                try self.transpileExprStrict(c.args.items[0]);
                try self.emit(")", .{});
                return true;
            }
        } else if (std.mem.eql(u8, name, "abs") and c.args.items.len == 1) {
            try self.emit("_sundapy_strict_abs(", .{});
            try self.transpileExprStrict(c.args.items[0]);
            try self.emit(")", .{});
            return true;
        } else if (std.mem.eql(u8, name, "round") and c.args.items.len == 1) {
            try self.emit("_sundapy_strict_round(", .{});
            try self.transpileExprStrict(c.args.items[0]);
            try self.emit(")", .{});
            return true;
        } else if (std.mem.eql(u8, name, "round") and c.args.items.len == 2) {
            try self.emit("_sundapy_strict_round_n(", .{});
            try self.transpileExprStrict(c.args.items[0]);
            try self.emit(", ", .{});
            try self.transpileExprStrict(c.args.items[1]);
            try self.emit(")", .{});
            return true;
        } else if (std.mem.eql(u8, name, "str")) {
            if (c.args.items.len == 0) {
                try self.emit("\"\"", .{});
            } else {
                try self.emit("_sundapy_strict_str(_sundapy_arena.alloc, ", .{});
                try self.transpileExprStrict(c.args.items[0]);
                try self.emit(")", .{});
            }
            return true;
        } else if (std.mem.eql(u8, name, "move") and c.args.items.len == 1) {
            try self.emit("(", .{});
            try self.transpileExprStrict(c.args.items[0]);
            try self.emit(")", .{});
            return true;
        } else if ((std.mem.eql(u8, name, "borrow") or std.mem.eql(u8, name, "borrow_mut")) and c.args.items.len == 1) {
            try self.emit("(&(", .{});
            try self.transpileExprStrict(c.args.items[0]);
            try self.emit("))", .{});
            return true;
        } else if ((std.mem.eql(u8, name, "Sentinel") or std.mem.eql(u8, name, "sentinel")) and c.args.items.len >= 1) {
            // PEP 661: Zero-allocation comptime unique sentinel identity in #strict (distinct payload prevents LLVM ICF merging)
            self.label_counter += 1;
            try self.emit("(struct {{ const _s_{d}: usize = 0x5E47_0000_0000 + {d}; pub const id: *const u8 = @ptrCast(&_s_{d}); }}.id)", .{ self.label_counter, self.label_counter, self.label_counter });
            return true;
        } else if (c.args.items.len == 1 and isStrictNumericCast(name)) {
            try self.emit("_sundapy_cast({s}, ", .{name});
            try self.transpileExprStrict(c.args.items[0]);
            try self.emit(")", .{});
            return true;
        }
    }

    return @import("expr_strict_call_builtin_dyn.zig").transpileDynamicBuiltinCall(self, c, name);
}

fn isStrictNumericCast(name: []const u8) bool {
    const casts = [_][]const u8{
        "i8", "i16", "i32", "i64", "i128", "i256", "i512", "i1024",
        "u8", "u16", "u32", "u64", "u128", "u256", "u512", "u1024",
        "f32", "f64",
    };
    for (casts) |ct| if (std.mem.eql(u8, name, ct)) return true;
    return false;
}
