const std = @import("std");
const ast = @import("../../core/ast.zig");
const Transpiler = @import("../transpiler.zig").Transpiler;
const builtin_call = @import("expr_strict_call_builtin.zig");
const class_call = @import("expr_strict_call_class.zig");
const method_helper = @import("expr_method_helper.zig");

pub fn transpileStrictCall(self: *Transpiler, c: anytype) anyerror!void {
    if (c.callee.* == .identifier) {
        const name = c.callee.identifier.name;

        if (!self.isBuiltinShadowed(name)) {
            if (try @import("expr_idiom_call.zig").tryLowerCallIdiom(self, c)) {
                return;
            }

            if (try builtin_call.transpileStrictBuiltinCall(self, c, name)) {
                return;
            }
        }

        if (try class_call.transpileStrictClassCall(self, c, name)) {
            return;
        }
    }

    var is_strict_func = false;
    if (c.callee.* == .identifier) {
        if (self.strict_funcs) |sf| {
            if (sf.contains(c.callee.identifier.name)) {
                is_strict_func = true;
            }
        }
    }

    if (c.callee.* == .identifier and is_strict_func and c.kwargs.items.len == 0) {
        if (self.try_depth > 0 or self.in_defer) {
            try self.emit("(", .{});
        } else {
            try self.emit("try ", .{});
        }
        const escaped = try self.escapeKeyword(c.callee.identifier.name);
        defer self.allocator.free(escaped);
        try self.emit("{s}(", .{escaped});
        for (c.args.items, 0..) |arg, idx| {
            try self.transpileExprStrict(arg);
            if (idx < c.args.items.len - 1) try self.emit(", ", .{});
        }
        try self.emit(")", .{});
        if (self.in_defer) {
            try self.emit(" catch {{}})", .{});
        } else if (self.try_depth > 0) {
            self.label_counter += 1;
            try self.emit(" catch |err_{d}| break :try_blk_{d} err_{d})", .{ self.label_counter, self.try_depth, self.label_counter });
        }
        return;
    }

    const has_splat = @import("expr_splat.zig").hasSplatOrKwSplat(c.args.items);
    if (!has_splat and c.kwargs.items.len == 0) {
        if (self.in_defer) {
            try self.emit("(", .{});
        } else if (self.try_depth > 0) {
            try self.emit("(", .{});
        } else {
            try self.emit("(try ", .{});
        }
        const call_fn = if (self.is_strict) "_sundapy_call_strict" else "_sundapy_call";
        try self.emit("{s}(", .{call_fn});
        try emitCalleeExpr(self, c.callee);
        try self.emit(", .{{ ", .{});
        for (c.args.items, 0..) |arg, idx| {
            if (idx == 0 and self.uses_annotations and c.callee.* == .identifier and std.mem.eql(u8, c.callee.identifier.name, "get_annotations") and try @import("../stmt/stmt_annotations.zig").emitAnnotationObjArg(self, arg)) {} else if (is_strict_func or self.is_strict) {
                try self.transpileExprStrict(arg);
            } else {
                try self.transpileExpr(arg);
            }
            if (idx < c.args.items.len - 1) try self.emit(", ", .{});
        }
        try self.emit(" }}", .{});
        if (!self.is_strict) {
            try self.emit(", ", .{});
            try method_helper.emitArgPtrTuple(self, c.args.items);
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
        return;
    }

    self.label_counter += 1;
    const lid = self.label_counter;

    if (self.try_depth > 0 or self.in_defer) {
        try self.emit("(", .{});
    } else {
        try self.emit("try ", .{});
    }

    try self.emit("(blk_{d}: {{\n", .{lid});
    try self.emit("    const _callee_{d} = ", .{lid});
    try emitCalleeExpr(self, c.callee);
    try self.emit(";\n", .{});
    if (!has_splat) try self.emit("    const T_callee_{d} = @TypeOf(_callee_{d});\n", .{ lid, lid });
    if (has_splat) {
        try @import("expr_splat.zig").emitSplatUnpack(self, lid, c.args.items, c.kwargs.items);
        try self.emit("        break :blk_{d} _sundapy_call_extra(_callee_{d}, _args_list_{d}.items, _kwargs_dict_{d});\n", .{ lid, lid, lid, lid });
    } else {
        try self.emit("    if (T_callee_{d} == dynamic.Dynamic) {{\n", .{lid});
        try self.emit("        var _args_arr_{d} = [_]Dynamic{{", .{lid});
        for (c.args.items, 0..) |arg, idx| {
            if (idx == 0 and self.uses_annotations and c.callee.* == .identifier and std.mem.eql(u8, c.callee.identifier.name, "get_annotations") and try @import("../stmt/stmt_annotations.zig").emitAnnotationObjArg(self, arg)) {} else if (self.is_strict) {
                try self.emit("Dynamic.fromAny(", .{});
                try self.transpileExprStrict(arg);
                try self.emit(")", .{});
            } else {
                try self.transpileExpr(arg);
            }
            if (idx < c.args.items.len - 1) try self.emit(", ", .{});
        }
        try self.emit("}};\n", .{});

        try self.emit("        var _kwargs_dict_{d} = dynamic.Dynamic.initDict(_sundapy_arena.alloc); _ = &_kwargs_dict_{d};\n", .{ lid, lid });
        for (c.kwargs.items) |kw| {
            try self.emit("        _kwargs_dict_{d}.setDynamicItem(dynamic.Dynamic.initStr(\"{s}\"), ", .{ lid, kw.key });
            if (self.is_strict) {
                try self.emit("Dynamic.fromAny(", .{});
                try self.transpileExprStrict(kw.value);
                try self.emit(")", .{});
            } else {
                try self.transpileExpr(kw.value);
            }
            try self.emit(") catch {{}};\n", .{});
        }
        if (method_helper.hasModifiableArg(self, c.args.items)) {
            try self.emit("        const _kwres_{d} = _callee_{d}.builtin_call(_sundapy_arena.alloc, &_args_arr_{d}, _kwargs_dict_{d}) catch |e_{d}| break :blk_{d} e_{d};\n", .{ lid, lid, lid, lid, lid, lid, lid });
            const arr_s = try std.fmt.allocPrint(self.allocator, "_args_arr_{d}", .{lid});
            defer self.allocator.free(arr_s);
            try method_helper.emitSliceArgWritebacks(self, c.args.items, "        ", arr_s);
            try self.emit("        break :blk_{d} _kwres_{d};\n", .{ lid, lid });
        } else {
            try self.emit("        break :blk_{d} _callee_{d}.builtin_call(_sundapy_arena.alloc, &_args_arr_{d}, _kwargs_dict_{d});\n", .{ lid, lid, lid, lid });
        }
        try self.emit("    }} else if (comptime (@typeInfo(T_callee_{d}) == .@\"fn\" or (@typeInfo(T_callee_{d}) == .pointer and @typeInfo(@typeInfo(T_callee_{d}).pointer.child) == .@\"fn\"))) {{\n", .{ lid, lid, lid });
        try self.emit("        var _args_arr_{d} = [_]Dynamic{{", .{lid});
        for (c.args.items, 0..) |arg, idx| {
            if (idx == 0 and self.uses_annotations and c.callee.* == .identifier and std.mem.eql(u8, c.callee.identifier.name, "get_annotations") and try @import("../stmt/stmt_annotations.zig").emitAnnotationObjArg(self, arg)) {} else if (self.is_strict) {
                try self.emit("Dynamic.fromAny(", .{});
                try self.transpileExprStrict(arg);
                try self.emit(")", .{});
            } else {
                try self.transpileExpr(arg);
            }
            if (idx < c.args.items.len - 1) try self.emit(", ", .{});
        }
        try self.emit("}};\n", .{});
        try self.emit("        var _kwargs_dict_{d} = dynamic.Dynamic.initDict(_sundapy_arena.alloc); _ = &_kwargs_dict_{d};\n", .{ lid, lid });
        for (c.kwargs.items) |kw| {
            try self.emit("        _kwargs_dict_{d}.setDynamicItem(dynamic.Dynamic.initStr(\"{s}\"), ", .{ lid, kw.key });
            if (self.is_strict) {
                try self.emit("Dynamic.fromAny(", .{});
                try self.transpileExprStrict(kw.value);
                try self.emit(")", .{});
            } else {
                try self.transpileExpr(kw.value);
            }
            try self.emit(") catch {{}};\n", .{});
        }
        try self.emit("        break :blk_{d} _sundapy_call_extra(_callee_{d}, &_args_arr_{d}, _kwargs_dict_{d});\n", .{ lid, lid, lid, lid });
        try self.emit("    }}\n", .{});
    }
    try self.emit("}})", .{});

    if (self.in_defer) {
        try self.emit(" catch Dynamic.initNone())", .{});
    } else if (self.try_depth > 0) {
        self.label_counter += 1;
        try self.emit(" catch |err_{d}| break :try_blk_{d} err_{d})", .{ self.label_counter, self.try_depth, self.label_counter });
    }
}

fn emitCalleeExpr(self: *Transpiler, callee: *ast.Node) anyerror!void {
    if (callee.* == .identifier) {
        const callee_name = callee.identifier.name;
        try self.emit("(if (comptime @hasDecl(@This(), \"_sundapy_is_abi_{s}\") and @field(@This(), \"_sundapy_is_abi_{s}\")) @field(@This(), \"{s}_dyn\") else ", .{ callee_name, callee_name, callee_name });
        const is_fn = if (self.strict_funcs) |sf| sf.contains(callee_name) else false;
        const is_lit = std.mem.eql(u8, callee_name, "True") or std.mem.eql(u8, callee_name, "False") or
            std.mem.eql(u8, callee_name, "None") or std.mem.eql(u8, callee_name, "Ellipsis") or std.mem.eql(u8, callee_name, "NotImplemented");
        if (self.classes.count() > 0 and !self.classes.contains(callee_name) and !is_fn and !is_lit) {
            try self.emit("(if (comptime @TypeOf(", .{});
            try self.transpileExprStrict(callee);
            try self.emit(") != type and @typeInfo(@TypeOf(", .{});
            try self.transpileExprStrict(callee);
            try self.emit(")) == .@\"struct\" and !@typeInfo(@TypeOf(", .{});
            try self.transpileExprStrict(callee);
            try self.emit(")).@\"struct\".is_tuple and @hasDecl(@TypeOf(", .{});
            try self.transpileExprStrict(callee);
            try self.emit("), \"__call__\") and !@typeInfo(@TypeOf(&", .{});
            try self.transpileExprStrict(callee);
            try self.emit(")).pointer.attrs.@\"const\") &", .{});
            try self.transpileExprStrict(callee);
            try self.emit(" else ", .{});
            try self.transpileExprStrict(callee);
            try self.emit(")", .{});
        } else {
            try self.transpileExprStrict(callee);
        }
        try self.emit(")", .{});
    } else if (callee.* == .getattr and callee.getattr.target.* == .identifier) {
        const root = callee.getattr.target.identifier.name;
        var is_mod = self.module_aliases.get(root) != null;
        if (!is_mod) {
            for (self.imported_modules.items) |mod| {
                if (std.mem.eql(u8, root, mod)) { is_mod = true; break; }
            }
        }
        if (is_mod) {
            const root_esc = try self.escapeKeyword(root);
            defer self.allocator.free(root_esc);
            const esc_attr = try self.escapeKeyword(callee.getattr.attr);
            defer self.allocator.free(esc_attr);
            const prefix = if (self.isFnLocalImport(root)) "" else "_sundapy_mod.";
            try self.emit("{s}{s}.{s}", .{ prefix, root_esc, esc_attr });
        } else {
            try self.transpileExpr(callee);
        }
    } else if (self.is_strict) {
        try self.transpileExprStrict(callee);
    } else {
        try self.transpileExpr(callee);
    }
}
