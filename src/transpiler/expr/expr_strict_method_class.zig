const std = @import("std");
const ast = @import("../../core/ast.zig");
const Transpiler = @import("../transpiler.zig").Transpiler;
const helper = @import("../driver_helper.zig");

pub fn transpileClassMethodCall(self: *Transpiler, m: anytype) anyerror!void {
    const has_splat = @import("expr_splat.zig").hasSplatOrKwSplat(m.args.items);
    if (!has_splat and m.kwargs.items.len == 0) {
        self.label_counter += 1;
        const lid = self.label_counter;
        const mod_fn = if (self.is_strict) "_sundapy_strict_mod_call" else "_sundapy_mod_call";
        const meth_fn = if (self.is_strict) "_sundapy_strict_method_call" else "_sundapy_method_call";
        const tail_arg = if (self.is_strict) "" else ", .{}";
        try self.emit("(blk_{d}: {{\n", .{lid});
        try self.emitIndent();
        try self.emit("    const _ca_{d} = .{{", .{lid});
        for (m.args.items, 0..) |arg, idx| {
            if (idx > 0) try self.emit(", ", .{});
            if (self.is_strict) try self.transpileExprStrict(arg) else try self.transpileExpr(arg);
        }
        try self.emit("}};\n", .{});
        try self.emitIndent();
        if (m.target.* == .identifier or m.target.* == .getattr) {
            try self.emit("    if (comptime @TypeOf(", .{});
            try @import("expr_method_helper.zig").emitDirectTarget(self, m.target);
            try self.emit(") == type) break :blk_{d} ", .{lid});
            try helper.emitPropagateOpen(self);
            try self.emit("{s}(", .{mod_fn});
            try @import("expr_method_helper.zig").emitDirectTarget(self, m.target);
            try self.emit(", \"{s}\", _ca_{d}{s})", .{ m.method, lid, tail_arg });
            if (self.in_defer) try self.emit(" catch undefined)", .{}) else try helper.emitPropagateClose(self);
            try self.emit(" else {{\n", .{});
            try self.emitIndent();
            try self.emit("        var _mt_{d} = ", .{lid});
            try @import("expr_method_helper.zig").emitDirectTarget(self, m.target);
            try self.emit("; _ = &_mt_{d}; break :blk_{d} ", .{ lid, lid });
            try helper.emitPropagateOpen(self);
            try self.emit("{s}(&_mt_{d}, \"{s}\", _ca_{d}{s})", .{ meth_fn, lid, m.method, lid, tail_arg });
            if (self.in_defer) try self.emit(" catch undefined)", .{}) else try helper.emitPropagateClose(self);
            try self.emit(";\n", .{});
            try self.emitIndent();
            try self.emit("    }}\n}})", .{});
        } else {
            try self.emit("    var _mt_{d} = ", .{lid});
            if (self.is_strict) try self.transpileExprStrict(m.target) else try self.transpileExpr(m.target);
            try self.emit("; _ = &_mt_{d}; break :blk_{d} ", .{ lid, lid });
            try helper.emitPropagateOpen(self);
            try self.emit("{s}(&_mt_{d}, \"{s}\", _ca_{d}{s})", .{ meth_fn, lid, m.method, lid, tail_arg });
            if (self.in_defer) try self.emit(" catch undefined)", .{}) else try helper.emitPropagateClose(self);
            try self.emit(";\n}})", .{});
        }
        return;
    }

    self.label_counter += 1;
    const lid = self.label_counter;
    try self.emit("(blk_{d}: {{\n", .{lid});
    try self.emitIndent();
    try self.emit("    const _target_{d} = ", .{lid});
    try self.transpileExpr(m.target);
    try self.emit(";\n", .{});
    try self.emitIndent();
    try self.emit("    const T_target_{d} = @TypeOf(_target_{d});\n", .{lid, lid});
    try self.emitIndent();
    try self.emit("    if (comptime T_target_{d} == dynamic.Dynamic or (T_target_{d} == type and @hasDecl(_target_{d}, \"builtin_getattr\"))) {{\n", .{ lid, lid, lid });
    try self.emitIndent();
    try self.emit("        var _args_arr_{d} = [_]dynamic.Dynamic{{", .{lid});
    for (m.args.items, 0..) |arg, idx| {
        if (self.is_strict) {
            try self.emit("dynamic.Dynamic.fromAny(", .{}); try self.transpileExprStrict(arg); try self.emit(")", .{});
        } else {
            try self.transpileExpr(arg);
        }
        if (idx < m.args.items.len - 1) try self.emit(", ", .{});
    }
    try self.emit("}};\n", .{});
    if (m.kwargs.items.len > 0) {
        try self.emitIndent();
        try self.emit("        var _kwargs_dict_{d} = dynamic.Dynamic.initDict(_sundapy_arena.alloc); _ = &_kwargs_dict_{d};\n", .{ lid, lid });
        for (m.kwargs.items) |kw| {
            try self.emitIndent();
            try self.emit("        _kwargs_dict_{d}.setDynamicItem(dynamic.Dynamic.initStr(\"{s}\"), ", .{ lid, kw.key });
            if (self.is_strict) {
                try self.emit("dynamic.Dynamic.fromAny(", .{}); try self.transpileExprStrict(kw.value); try self.emit(")", .{});
            } else {
                try self.transpileExpr(kw.value);
            }
            try self.emit(") catch {{}};\n", .{});
        }
        try self.emitIndent();
        try self.emit("        break :blk_{d} ", .{lid});
        try helper.emitPropagateOpen(self);
        try self.emit("_target_{d}.builtin_getattr(\"{s}\").builtin_call(_sundapy_arena.alloc, &_args_arr_{d}, _kwargs_dict_{d})", .{ lid, m.method, lid, lid });
        try helper.emitPropagateClose(self);
        try self.emit(";\n", .{});
    } else {
        try self.emitIndent();
        try self.emit("        break :blk_{d} ", .{lid});
        try helper.emitPropagateOpen(self);
        try self.emit("_target_{d}.builtin_getattr(\"{s}\").builtin_call(_sundapy_arena.alloc, &_args_arr_{d}, null)", .{ lid, m.method, lid });
        try helper.emitPropagateClose(self);
        try self.emit(";\n", .{});
    }
    try self.emitIndent();
    try self.emit("    }} else {{\n", .{});
    try self.emitIndent();
    try self.emit("        break :blk_{d} ", .{lid});
    try helper.emitPropagateOpen(self);
    try self.emit("{s}(_target_{d}, \"{s}\", .{{", .{ if (self.is_strict) "_sundapy_strict_mod_call" else "_sundapy_mod_call", lid, m.method });
    for (m.args.items, 0..) |arg, idx| {
        if (idx > 0) try self.emit(", ", .{});
        if (self.is_strict) try self.transpileExprStrict(arg) else try self.transpileExpr(arg);
    }
    try self.emit("}}{s})", .{if (self.is_strict) "" else ", .{}"});
    try helper.emitPropagateClose(self);
    try self.emit(";\n", .{});
    try self.emitIndent();
    try self.emit("    }}\n", .{});
    try self.emit("}})", .{});
}
