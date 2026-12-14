const std = @import("std");
const ast = @import("../../core/ast.zig");
const Transpiler = @import("../transpiler.zig").Transpiler;
const ident = @import("expr_ident.zig");

fn emitStructOrBasesCheck(self: *Transpiler, val_var: []const u8, t_var: []const u8, raw_cls: []const u8) !void {
    _ = val_var;
    try self.emit("    const _ChildT_{s} = if (comptime @typeInfo({s}) == .pointer and @typeInfo({s}).pointer.size == .one) @typeInfo({s}).pointer.child else {s};\n", .{ t_var, t_var, t_var, t_var, t_var });
    try self.emit("    if (comptime blk_isb_{s}: {{\n", .{t_var});
    try self.emit("        if (@hasDecl(@This(), \"{s}\") and @TypeOf(@field(@This(), \"{s}\")) == type and _ChildT_{s} == @field(@This(), \"{s}\")) break :blk_isb_{s} true;\n", .{ raw_cls, raw_cls, t_var, raw_cls, t_var });
    try self.emit("        if ((@typeInfo(_ChildT_{s}) == .@\"struct\" or @typeInfo(_ChildT_{s}) == .@\"union\") and @hasDecl(_ChildT_{s}, \"__sundapy_bases__\")) {{\n", .{ t_var, t_var, t_var });
    try self.emit("            for (_ChildT_{s}.__sundapy_bases__) |__b| {{ if (std.mem.eql(u8, __b, \"{s}\")) break :blk_isb_{s} true; }}\n", .{ t_var, raw_cls, t_var });
    try self.emit("        }}\n", .{});
    try self.emit("        break :blk_isb_{s} false;\n", .{t_var});
    try self.emit("    }}) {{\n", .{});
}

pub fn emitIsinstance(self: *Transpiler, c: anytype) !void {
    self.label_counter += 1;
    const lid = self.label_counter;
    if (c.args.items.len >= 2 and (c.args.items[1].* == .list_expr or c.args.items[1].* == .tuple_expr)) {
        const elems = if (c.args.items[1].* == .list_expr) c.args.items[1].list_expr.items.items else c.args.items[1].tuple_expr.items.items;
        try self.emit("(blk_{d}: {{\n", .{lid});
        try self.emit("    const _isin_val = ", .{});
        try self.transpileExpr(c.args.items[0]);
        try self.emit(";\n", .{});
        if (elems.len > 0) try self.emit("    const _isin_dyn = Dynamic.fromAny(_isin_val); _ = if (false) _isin_dyn else {{}};\n", .{});
        var has_custom_type = false;
        for (elems) |elem| {
            if (elem.* == .identifier and (!ident.isBuiltinTypeName(elem.identifier.name) or self.classes.contains(elem.identifier.name))) {
                has_custom_type = true;
                break;
            }
        }
        if (has_custom_type) {
            try self.emit("    const _isin_T = @TypeOf(_isin_val);\n", .{});
            try self.emit("    const _ChildT_isin = if (comptime @typeInfo(_isin_T) == .pointer and @typeInfo(_isin_T).pointer.size == .one) @typeInfo(_isin_T).pointer.child else _isin_T;\n", .{});
        }
        try self.emit("    var _isin_res = false;\n", .{});
        try self.emit("    _ = &_isin_res;\n", .{});
        for (elems) |elem| {
            if (elem.* == .identifier) {
                const raw_elem = elem.identifier.name;
                if (ident.isBuiltinTypeName(raw_elem) and !self.classes.contains(raw_elem)) {
                    try self.emit("    if (_isin_dyn.builtin_isinstance(\"{s}\").toBool()) _isin_res = true;\n", .{raw_elem});
                } else {
                    try self.emit("    if (comptime blk_e_{d}: {{ if (@hasDecl(@This(), \"{s}\") and @TypeOf(@field(@This(), \"{s}\")) == type and _ChildT_isin == @field(@This(), \"{s}\")) break :blk_e_{d} true; if ((@typeInfo(_ChildT_isin) == .@\"struct\" or @typeInfo(_ChildT_isin) == .@\"union\") and @hasDecl(_ChildT_isin, \"__sundapy_bases__\")) {{ for (_ChildT_isin.__sundapy_bases__) |__b| {{ if (std.mem.eql(u8, __b, \"{s}\")) break :blk_e_{d} true; }} }} break :blk_e_{d} false; }}) _isin_res = true;\n", .{ lid, raw_elem, raw_elem, raw_elem, lid, raw_elem, lid, lid });
                    try self.emit("    if (_isin_dyn.builtin_isinstance(\"{s}\").toBool()) _isin_res = true;\n", .{raw_elem});
                }
            } else if (elem.* == .string) {
                try self.emit("    if (_isin_dyn.builtin_isinstance(\"{s}\").toBool()) _isin_res = true;\n", .{elem.string});
            } else if (elem.* == .getattr) {
                try self.emit("    if (_isin_dyn.builtin_isinstance(\"{s}\").toBool()) _isin_res = true;\n", .{elem.getattr.attr});
            }
        }
        try self.emit("    break :blk_{d} Dynamic.initBool(_isin_res);\n", .{lid});
        try self.emit("}})", .{});
    } else if (c.args.items.len >= 2 and c.args.items[1].* == .identifier and (!ident.isBuiltinTypeName(c.args.items[1].identifier.name) or self.classes.contains(c.args.items[1].identifier.name))) {
        const raw_cls = c.args.items[1].identifier.name;
        try self.emit("(blk_{d}: {{\n", .{lid});
        try self.emit("    const _isin_val = ", .{});
        try self.transpileExpr(c.args.items[0]);
        try self.emit(";\n", .{});
        try self.emit("    const _isin_T = @TypeOf(_isin_val);\n", .{});
        try emitStructOrBasesCheck(self, "_isin_val", "_isin_T", raw_cls);
        try self.emit("        break :blk_{d} Dynamic.initBool(true);\n", .{lid});
        try self.emit("    }} else if (_isin_T == Dynamic) {{\n", .{});
        try self.emit("        break :blk_{d} _isin_val.builtin_isinstance(\"{s}\");\n", .{ lid, raw_cls });
        try self.emit("    }} else {{\n", .{});
        try self.emit("        break :blk_{d} Dynamic.initBool(false);\n", .{lid});
        try self.emit("    }}\n", .{});
        try self.emit("}})", .{});
    } else {
        try self.emit("(blk_{d}: {{\n", .{lid});
        try self.emit("    const _isin_val = ", .{});
        try self.transpileExpr(c.args.items[0]);
        try self.emit(";\n", .{});
        const cls_str = if (c.args.items.len >= 2 and c.args.items[1].* == .identifier)
            c.args.items[1].identifier.name
        else if (c.args.items.len >= 2 and c.args.items[1].* == .string)
            c.args.items[1].string
        else
            "";
        try self.emit("    break :blk_{d} Dynamic.fromAny(_isin_val).builtin_isinstance(\"{s}\");\n", .{ lid, cls_str });
        try self.emit("}})", .{});
    }
}

pub fn emitClassGetAttr(self: *Transpiler, c: anytype, id: []const u8, name: []const u8) !void {
    const tools = @import("expr_string_tools.zig");
    const cls_esc = try self.escapeKeyword(id);
    defer self.allocator.free(cls_esc);
    const attr_esc = try tools.escapeForZig(self.allocator, c.args.items[1].string);
    if (std.mem.eql(u8, name, "hasattr")) {
        try self.emit("Dynamic.initBool(comptime (@hasDecl({s}, \"{s}\") or (std.mem.eql(u8, \"{s}\", \"__annotations__\") and @hasDecl({s}, \"__sundapy_annotations__\")) or (std.mem.eql(u8, \"{s}\", \"__name__\") and @hasDecl({s}, \"__sundapy_class_name__\"))))", .{ cls_esc, attr_esc, attr_esc, cls_esc, attr_esc, cls_esc });
        return;
    }
    self.label_counter += 1;
    const lid = self.label_counter;
    try self.emit("((blk_{d}: {{ if (comptime (@hasDecl({s}, \"{s}\") or (std.mem.eql(u8, \"{s}\", \"__annotations__\") and @hasDecl({s}, \"__sundapy_annotations__\")) or (std.mem.eql(u8, \"{s}\", \"__name__\") and @hasDecl({s}, \"__sundapy_class_name__\")))) {{ break :blk_{d} ", .{ lid, cls_esc, attr_esc, attr_esc, cls_esc, attr_esc, cls_esc, lid });
    if (self.in_defer) {
        try self.emit("(_sundapy_getattr({s}, \"{s}\") catch Dynamic.initNone())", .{ cls_esc, attr_esc });
    } else if (self.try_depth > 0) {
        self.label_counter += 1;
        try self.emit("(_sundapy_getattr({s}, \"{s}\") catch |err_{d}| break :try_blk_{d} err_{d})", .{ cls_esc, attr_esc, self.label_counter, self.try_depth, self.label_counter });
    } else {
        try self.emit("(try _sundapy_getattr({s}, \"{s}\"))", .{ cls_esc, attr_esc });
    }
    try self.emit("; }} ", .{});
    if (c.args.items.len >= 3) {
        try self.emit("break :blk_{d} ", .{lid});
        try @import("../driver_helper.zig").emitPropagateOpen(self);
        try self.emit("_sundapy_as_dyn(", .{});
        try self.transpileExpr(c.args.items[2]);
        try self.emit(")", .{});
        try @import("../driver_helper.zig").emitPropagateClose(self);
        try self.emit(";", .{});
    } else if (self.in_defer) {
        try self.emit("break :blk_{d} Dynamic.initNone();", .{lid});
    } else if (self.try_depth > 0) {
        try self.emit("break :try_blk_{d} error.AttributeError;", .{self.try_depth});
    } else {
        try self.emit("return error.AttributeError;", .{});
    }
    try self.emit(" }}))", .{});
}

pub fn emitDynWrappedArg(self: *Transpiler, arg: *ast.Node) anyerror!void {
    const helper = @import("../driver_helper.zig");
    if (arg.* == .identifier) {
        const id = arg.identifier.name;
        const is_fn = if (self.strict_funcs) |sf| sf.contains(id) else false;
        const is_lit = std.mem.eql(u8, id, "True") or std.mem.eql(u8, id, "False") or
            std.mem.eql(u8, id, "None") or std.mem.eql(u8, id, "Ellipsis") or std.mem.eql(u8, id, "NotImplemented");
        if (!self.classes.contains(id) and !is_fn and !is_lit and !helper.isModOrAlias(self, id)) {
            try self.emit("(if (comptime @TypeOf(", .{});
            try self.transpileExpr(arg);
            try self.emit(") != type and @typeInfo(@TypeOf(", .{});
            try self.transpileExpr(arg);
            try self.emit(")) == .@\"struct\" and @TypeOf(", .{});
            try self.transpileExpr(arg);
            try self.emit(") != Dynamic and !@typeInfo(@TypeOf(", .{});
            try self.transpileExpr(arg);
            try self.emit(")).@\"struct\".is_tuple and !@typeInfo(@TypeOf(&", .{});
            try self.transpileExpr(arg);
            try self.emit(")).pointer.attrs.@\"const\") Dynamic.fromAny(&", .{});
            try self.transpileExpr(arg);
            try self.emit(") else ", .{});
            try helper.emitPropagateOpen(self);
            try self.emit("_sundapy_as_dyn(", .{});
            try self.transpileExpr(arg);
            try self.emit(")", .{});
            try helper.emitPropagateClose(self);
            try self.emit(")", .{});
            return;
        }
    }
    try helper.emitPropagateOpen(self);
    try self.emit("_sundapy_as_dyn(", .{});
    try self.transpileExpr(arg);
    try self.emit(")", .{});
    try helper.emitPropagateClose(self);
}
