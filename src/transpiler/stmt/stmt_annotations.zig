const std = @import("std");
const ast = @import("../../core/ast.zig");
const Transpiler = @import("../transpiler.zig").Transpiler;
const tools = @import("../expr/expr_string_tools.zig");

fn isAnnName(s: []const u8) bool {
    return std.mem.eql(u8, s, "__annotations__") or
        std.mem.eql(u8, s, "__annotate__") or
        std.mem.eql(u8, s, "annotationlib") or
        std.mem.eql(u8, s, "get_annotations") or
        std.mem.eql(u8, s, "__sundapy_annotations__");
}

fn sliceUsesAnn(items: []const *ast.Node) bool {
    for (items) |it| {
        if (nodeUsesAnnotations(it)) return true;
    }
    return false;
}

pub fn nodeUsesAnnotations(node: *ast.Node) bool {
    switch (node.*) {
        .identifier => |i| return isAnnName(i.name),
        .getattr => |g| return isAnnName(g.attr) or nodeUsesAnnotations(g.target),
        .setattr => |s| return isAnnName(s.attr) or nodeUsesAnnotations(s.target) or nodeUsesAnnotations(s.value),
        .import_stmt => |im| return std.mem.eql(u8, im.name, "annotationlib"),
        .from_import => |fi| return std.mem.eql(u8, fi.module, "annotationlib") or isAnnName(fi.name),
        .string => |s| return std.mem.indexOf(u8, s, "__annotations__") != null or std.mem.indexOf(u8, s, "__annotate__") != null,
        .fstring => |f| return std.mem.indexOf(u8, f.value, "__annotations__") != null or std.mem.indexOf(u8, f.value, "__annotate__") != null,
        .tstring => |t| return std.mem.indexOf(u8, t.value, "__annotations__") != null or std.mem.indexOf(u8, t.value, "__annotate__") != null,
        .unary => |u| return nodeUsesAnnotations(u.right),
        .binary => |b| return nodeUsesAnnotations(b.left) or nodeUsesAnnotations(b.right),
        .assign => |a| return isAnnName(a.target) or nodeUsesAnnotations(a.value),
        .const_assign => |ca| return isAnnName(ca.target) or nodeUsesAnnotations(ca.value),
        .ann_decl => |ad| return isAnnName(ad.target),
        .del_stmt => |ds| return nodeUsesAnnotations(ds.target),
        .starred => |st| return nodeUsesAnnotations(st.value),
        .await_expr => |aw| return nodeUsesAnnotations(aw.value),
        .safe_getattr => |sg| return isAnnName(sg.attr) or nodeUsesAnnotations(sg.target),
        .coalesce_expr => |ce| return nodeUsesAnnotations(ce.left) or nodeUsesAnnotations(ce.right),
        .assign_expr => |ae| return nodeUsesAnnotations(ae.target) or nodeUsesAnnotations(ae.value),
        .type_alias => |ta| return nodeUsesAnnotations(ta.value),
        .return_stmt => |r| return if (r.value) |v| nodeUsesAnnotations(v) else false,
        .yield_stmt => |y| return if (y.value) |v| nodeUsesAnnotations(v) else false,
        .yield_expr => |y| return if (y.value) |v| nodeUsesAnnotations(v) else false,
        .assert_stmt => |a| return nodeUsesAnnotations(a.condition) or (if (a.message) |m| nodeUsesAnnotations(m) else false),
        .raise_stmt => |rs| return (if (rs.value) |v| nodeUsesAnnotations(v) else false) or (if (rs.from_exc) |fe| nodeUsesAnnotations(fe) else false),
        .call => |c| {
            if (nodeUsesAnnotations(c.callee) or sliceUsesAnn(c.args.items)) return true;
            for (c.kwargs.items) |kw| if (nodeUsesAnnotations(kw.value)) return true;
            return false;
        },
        .method_call => |m| {
            if (isAnnName(m.method) or nodeUsesAnnotations(m.target) or sliceUsesAnn(m.args.items)) return true;
            for (m.kwargs.items) |kw| if (nodeUsesAnnotations(kw.value)) return true;
            return false;
        },
        .subscript => |s| return nodeUsesAnnotations(s.target) or nodeUsesAnnotations(s.index),
        .subscript_assign => |sa| return nodeUsesAnnotations(sa.target) or nodeUsesAnnotations(sa.index) or nodeUsesAnnotations(sa.value),
        .tuple_assign => |ta| return sliceUsesAnn(ta.targets.items) or nodeUsesAnnotations(ta.value),
        .chained_assign => |ca| return sliceUsesAnn(ca.targets.items) or nodeUsesAnnotations(ca.value),
        .slice => |s| return nodeUsesAnnotations(s.target) or (if (s.start) |x| nodeUsesAnnotations(x) else false) or (if (s.stop) |x| nodeUsesAnnotations(x) else false) or (if (s.step) |x| nodeUsesAnnotations(x) else false),
        .slice_assign => |s| return nodeUsesAnnotations(s.target) or nodeUsesAnnotations(s.value) or (if (s.start) |x| nodeUsesAnnotations(x) else false) or (if (s.stop) |x| nodeUsesAnnotations(x) else false) or (if (s.step) |x| nodeUsesAnnotations(x) else false),
        .ternary_expr => |te| return nodeUsesAnnotations(te.condition) or nodeUsesAnnotations(te.true_expr) or nodeUsesAnnotations(te.false_expr),
        .if_stmt => |ifs| {
            if (nodeUsesAnnotations(ifs.condition) or sliceUsesAnn(ifs.then_branch.items)) return true;
            for (ifs.elifs.items) |el| if (nodeUsesAnnotations(el.condition) or sliceUsesAnn(el.then_branch.items)) return true;
            return if (ifs.else_branch) |eb| sliceUsesAnn(eb.items) else false;
        },
        .while_stmt => |w| return nodeUsesAnnotations(w.condition) or sliceUsesAnn(w.body.items) or (if (w.else_body) |eb| sliceUsesAnn(eb.items) else false),
        .with_stmt => |w| return nodeUsesAnnotations(w.context_expr) or sliceUsesAnn(w.body.items),
        .for_stmt => |f| return nodeUsesAnnotations(f.iterable) or sliceUsesAnn(f.body.items) or (if (f.else_body) |eb| sliceUsesAnn(eb.items) else false),
        .def_stmt => |d| return sliceUsesAnn(d.body.items) or sliceUsesAnn(d.decorators.items),
        .class_stmt => |c| return sliceUsesAnn(c.methods.items) or sliceUsesAnn(c.decorators.items),
        .list_expr => |l| return sliceUsesAnn(l.items.items),
        .tuple_expr => |t| return sliceUsesAnn(t.items.items),
        .compound_stmt => |cs| return sliceUsesAnn(cs.items.items),
        .dict_expr => |d| return sliceUsesAnn(d.keys.items) or sliceUsesAnn(d.values.items),
        .list_comp => |lc| {
            if (nodeUsesAnnotations(lc.expression)) return true;
            for (lc.clauses.items) |cl| if (nodeUsesAnnotations(cl.iterable) or (if (cl.condition) |c| nodeUsesAnnotations(c) else false)) return true;
            return false;
        },
        .set_comp => |sc| {
            if (nodeUsesAnnotations(sc.expression)) return true;
            for (sc.clauses.items) |cl| if (nodeUsesAnnotations(cl.iterable) or (if (cl.condition) |c| nodeUsesAnnotations(c) else false)) return true;
            return false;
        },
        .dict_comp => |dc| {
            if (nodeUsesAnnotations(dc.key) or nodeUsesAnnotations(dc.value)) return true;
            for (dc.clauses.items) |cl| if (nodeUsesAnnotations(cl.iterable) or (if (cl.condition) |c| nodeUsesAnnotations(c) else false)) return true;
            return false;
        },
        .try_stmt => |t| {
            if (sliceUsesAnn(t.body.items)) return true;
            for (t.except_clauses.items) |ec| if (sliceUsesAnn(ec.body.items)) return true;
            if (t.except_branch) |eb| if (sliceUsesAnn(eb.items)) return true;
            if (t.else_branch) |eb| if (sliceUsesAnn(eb.items)) return true;
            return if (t.finally_branch) |fb| sliceUsesAnn(fb.items) else false;
        },
        .match_stmt => |m| {
            if (nodeUsesAnnotations(m.subject)) return true;
            for (m.cases.items) |cs| {
                if (nodeUsesAnnotations(cs.pattern) or sliceUsesAnn(cs.body.items)) return true;
                if (cs.guard) |g| if (nodeUsesAnnotations(g)) return true;
            }
            return false;
        },
        .lambda_expr => |l| return nodeUsesAnnotations(l.body),
        else => return false,
    }
}

pub fn programUsesAnnotations(items: []*ast.Node) bool {
    return sliceUsesAnn(items);
}

fn emitAnnVal(self: *Transpiler, raw_ann: []const u8, as_string: bool) !void {
    const ann = std.mem.trim(u8, raw_ann, " \t\r\n");
    const esc_str = try tools.escapeForZig(self.allocator, ann);
    if (as_string) {
        try self.emit("Dynamic.initStr(\"{s}\")", .{esc_str});
        return;
    }
    if (std.mem.eql(u8, ann, "None")) {
        try self.emit("Dynamic.initNone()", .{});
        return;
    }
    if (self.type_aliases.contains(ann)) {
        const esc_ident = try self.escapeKeyword(ann);
        defer self.allocator.free(esc_ident);
        try self.emit("(if (comptime @hasDecl(_sundapy_mod, \"{s}\") and @TypeOf(_sundapy_mod.{s}) == Dynamic) (if (!_sundapy_mod.{s}.isNone()) _sundapy_mod.{s} else Dynamic.initStr(\"{s}\")) else Dynamic.initStr(\"{s}\"))", .{ esc_ident, esc_ident, esc_ident, esc_ident, esc_str, esc_str });
        return;
    }
    try self.emit("Dynamic.initStr(\"{s}\")", .{esc_str});
}

fn emitBodyAnnEntries(self: *Transpiler, stmts: []*ast.Node, as_string: bool) !void {
    for (stmts) |st| {
        if (st.* == .ann_decl) {
            if (st.ann_decl.type_ann) |ta| {
                try self.emitIndent();
                try self.emit("_ = _ann.dictSet(Dynamic.initStr(\"{s}\"), ", .{try tools.escapeForZig(self.allocator, st.ann_decl.target)});
                try emitAnnVal(self, ta, as_string);
                try self.emit(") catch {{}};\n", .{});
            }
        } else if (st.* == .assign and st.assign.target.len > 0) {
            if (st.assign.type_ann) |ta| {
                try self.emitIndent();
                try self.emit("_ = _ann.dictSet(Dynamic.initStr(\"{s}\"), ", .{try tools.escapeForZig(self.allocator, st.assign.target)});
                try emitAnnVal(self, ta, as_string);
                try self.emit(") catch {{}};\n", .{});
            }
        } else if (st.* == .const_assign and st.const_assign.target.len > 0) {
            if (st.const_assign.type_ann) |ta| {
                try self.emitIndent();
                try self.emit("_ = _ann.dictSet(Dynamic.initStr(\"{s}\"), ", .{try tools.escapeForZig(self.allocator, st.const_assign.target)});
                try emitAnnVal(self, ta, as_string);
                try self.emit(") catch {{}};\n", .{});
            }
        }
    }
}

pub fn emitClassAnnotations(self: *Transpiler, mro_names: []const []const u8) !void {
    inline for (.{ false, true }) |as_string| {
        try self.emitIndent();
        if (as_string) {
            try self.emit("pub fn __sundapy_annotate__(_fmt: Dynamic) anyerror!Dynamic {{\n", .{});
            self.indent_level += 1;
            try self.emitIndent();
            try self.emit("const _f = if (_fmt.value == .i64_type) _fmt.toInt() else 1;\n", .{});
            try self.emitIndent();
            try self.emit("if (_f != 4) return __sundapy_annotations__();\n", .{});
        } else {
            try self.emit("pub fn __sundapy_annotations__() Dynamic {{\n", .{});
            self.indent_level += 1;
        }
        try self.emitIndent();
        try self.emit("var _ann = Dynamic.initDict(_sundapy_arena.alloc); _ = &_ann;\n", .{});
        var i = mro_names.len;
        while (i > 0) {
            i -= 1;
            if (self.class_asts.get(mro_names[i])) |cls_node| {
                if (cls_node.* == .class_stmt) {
                    try emitBodyAnnEntries(self, cls_node.class_stmt.methods.items, as_string);
                }
            }
        }
        try self.emitIndent();
        try self.emit("return _ann;\n", .{});
        self.indent_level -= 1;
        try self.emitIndent();
        try self.emit("}}\n", .{});
    }
}

pub fn emitFuncAnnotations(self: *Transpiler, d: anytype) !void {
    const raw_esc = try tools.escapeForZig(self.allocator, d.name);
    inline for (.{ false, true }) |as_string| {
        if (as_string) {
            try self.emit("pub fn __sundapy_annotate_{s}(_fmt: Dynamic) anyerror!Dynamic {{\n", .{d.name});
            try self.emit("    const _f = if (_fmt.value == .i64_type) _fmt.toInt() else 1;\n", .{});
            try self.emit("    if (_f != 4) return __sundapy_ann_{s}();\n", .{d.name});
        } else {
            try self.emit("pub fn __sundapy_ann_{s}() Dynamic {{\n", .{d.name});
        }
        try self.emit("    var _ann = Dynamic.initDict(_sundapy_arena.alloc); _ = &_ann;\n", .{});
        self.indent_level += 1;
        for (d.params.items) |p| {
            if (p.type_ann) |ta| {
                try self.emitIndent();
                try self.emit("_ = _ann.dictSet(Dynamic.initStr(\"{s}\"), ", .{try tools.escapeForZig(self.allocator, p.name)});
                try emitAnnVal(self, ta, as_string);
                try self.emit(") catch {{}};\n", .{});
            }
        }
        if (d.return_type) |rt| {
            try self.emitIndent();
            try self.emit("_ = _ann.dictSet(Dynamic.initStr(\"return\"), ", .{});
            try emitAnnVal(self, rt, as_string);
            try self.emit(") catch {{}};\n", .{});
        }
        self.indent_level -= 1;
        _ = raw_esc;
        try self.emit("    return _ann;\n}}\n", .{});
    }
}

pub fn emitModuleAnnotations(self: *Transpiler, program: []*ast.Node) !void {
    inline for (.{ false, true }) |as_string| {
        if (as_string) {
            try self.emit("pub fn __sundapy_mod_annotate(_fmt: Dynamic) anyerror!Dynamic {{\n", .{});
            try self.emit("    const _f = if (_fmt.value == .i64_type) _fmt.toInt() else 1;\n", .{});
            try self.emit("    if (_f != 4) return __sundapy_mod_annotations();\n", .{});
        } else {
            try self.emit("pub fn __sundapy_mod_annotations() Dynamic {{\n", .{});
        }
        try self.emit("    var _ann = Dynamic.initDict(_sundapy_arena.alloc); _ = &_ann;\n", .{});
        self.indent_level += 1;
        try emitBodyAnnEntries(self, program, as_string);
        self.indent_level -= 1;
        try self.emit("    return _ann;\n}}\n", .{});
    }
}

pub fn emitAttrAnnotation(self: *Transpiler, g: anytype, fallback_dyn: bool) !bool {
    const is_ann = std.mem.eql(u8, g.attr, "__annotations__");
    const is_fn = std.mem.eql(u8, g.attr, "__annotate__");
    if (!is_ann and !is_fn) return false;
    if (g.target.* != .identifier) return false;

    const raw_id = g.target.identifier.name;
    const esc_t = if (self.scoped_aliases.get(raw_id)) |al|
        try self.allocator.dupe(u8, al)
    else
        try self.escapeKeyword(raw_id);
    defer self.allocator.free(esc_t);

    if (is_ann) {
        try self.emit("(if (comptime @hasDecl(_sundapy_mod, \"__sundapy_ann_{s}\") and @typeInfo(@TypeOf({s})) == .@\"fn\") _sundapy_mod.__sundapy_ann_{s}() else if (comptime @TypeOf({s}) == type and @typeInfo({s}) == .@\"struct\" and @hasDecl({s}, \"__sundapy_annotations__\")) {s}.__sundapy_annotations__() else ", .{ raw_id, esc_t, raw_id, esc_t, esc_t, esc_t, esc_t });
    } else {
        try self.emit("(if (comptime @hasDecl(_sundapy_mod, \"__sundapy_annotate_{s}\") and @typeInfo(@TypeOf({s})) == .@\"fn\") dynamic.toDynamicFunc(_sundapy_mod.__sundapy_annotate_{s}) else if (comptime @TypeOf({s}) == type and @typeInfo({s}) == .@\"struct\" and @hasDecl({s}, \"__sundapy_annotate__\")) dynamic.toDynamicFunc({s}.__sundapy_annotate__) else ", .{ raw_id, esc_t, raw_id, esc_t, esc_t, esc_t, esc_t });
    }
    if (fallback_dyn) {
        if (self.in_defer) {
            try self.emit("(_sundapy_getattr({s}, \"{s}\") catch Dynamic.initNone()))", .{ esc_t, g.attr });
        } else if (self.try_depth > 0) {
            self.label_counter += 1;
            const eid = self.label_counter;
            try self.emit("(_sundapy_getattr({s}, \"{s}\") catch |err_{d}| break :try_blk_{d} err_{d}))", .{ esc_t, g.attr, eid, self.try_depth, eid });
        } else {
            try self.emit("(try _sundapy_getattr({s}, \"{s}\")))", .{ esc_t, g.attr });
        }
    } else if (is_ann) {
        try self.emit("if (comptime @typeInfo(@TypeOf({s})) == .@\"struct\" and @TypeOf({s}) != Dynamic and @hasDecl(@TypeOf({s}), \"__sundapy_annotations__\")) @TypeOf({s}).__sundapy_annotations__() else if (comptime @typeInfo(@TypeOf({s})) == .pointer and @typeInfo(@typeInfo(@TypeOf({s})).pointer.child) == .@\"struct\" and @hasDecl(@typeInfo(@TypeOf({s})).pointer.child, \"__sundapy_annotations__\")) @typeInfo(@TypeOf({s})).pointer.child.__sundapy_annotations__() else Dynamic.initDict(_sundapy_arena.alloc))", .{ esc_t, esc_t, esc_t, esc_t, esc_t, esc_t, esc_t, esc_t });
    } else {
        try self.emit("Dynamic.initNone())", .{});
    }
    return true;
}

pub fn emitAnnotationObjArg(self: *Transpiler, arg: *ast.Node) !bool {
    if (!self.uses_annotations or arg.* != .identifier) return false;
    const raw_id = arg.identifier.name;
    const esc_t = if (self.scoped_aliases.get(raw_id)) |al|
        try self.allocator.dupe(u8, al)
    else
        try self.escapeKeyword(raw_id);
    defer self.allocator.free(esc_t);

    self.label_counter += 1;
    const lid = self.label_counter;
    try self.emit("(blk_an_{d}: {{\n", .{lid});
    try self.emit("    if (comptime @hasDecl(_sundapy_mod, \"__sundapy_ann_{s}\") and @typeInfo(@TypeOf({s})) == .@\"fn\") {{\n", .{ raw_id, esc_t });
    try self.emit("        var _aw = Dynamic.initDict(_sundapy_arena.alloc);\n", .{});
    try self.emit("        _ = _aw.dictSet(Dynamic.initStr(\"__annotations__\"), _sundapy_mod.__sundapy_ann_{s}()) catch {{}};\n", .{raw_id});
    try self.emit("        _ = _aw.dictSet(Dynamic.initStr(\"__annotate__\"), dynamic.toDynamicFunc(_sundapy_mod.__sundapy_annotate_{s})) catch {{}};\n", .{raw_id});
    try self.emit("        break :blk_an_{d} _aw;\n", .{lid});
    try self.emit("    }} else if (comptime @TypeOf({s}) == type and @typeInfo({s}) == .@\"struct\" and @hasDecl({s}, \"__sundapy_annotations__\")) {{\n", .{ esc_t, esc_t, esc_t });
    try self.emit("        var _aw = Dynamic.initDict(_sundapy_arena.alloc);\n", .{});
    try self.emit("        _ = _aw.dictSet(Dynamic.initStr(\"__annotations__\"), {s}.__sundapy_annotations__()) catch {{}};\n", .{esc_t});
    try self.emit("        _ = _aw.dictSet(Dynamic.initStr(\"__annotate__\"), dynamic.toDynamicFunc({s}.__sundapy_annotate__)) catch {{}};\n", .{esc_t});
    try self.emit("        break :blk_an_{d} _aw;\n", .{lid});
    try self.emit("    }} else break :blk_an_{d} ", .{lid});
    try @import("../driver_helper.zig").emitPropagateOpen(self);
    try self.emit("_sundapy_as_dyn({s})", .{esc_t});
    try @import("../driver_helper.zig").emitPropagateClose(self);
    try self.emit(";\n", .{});
    try self.emit("}})", .{});
    return true;
}

pub fn emitAnnotationlibGetCall(self: *Transpiler, m: anytype) !bool {
    if (!self.uses_annotations or m.args.items.len == 0) return false;
    if (m.target.* != .identifier or !std.mem.eql(u8, m.target.identifier.name, "annotationlib")) return false;
    if (!std.mem.eql(u8, m.method, "get_annotations")) return false;

    self.label_counter += 1;
    const lid = self.label_counter;
    const mod_esc = if (self.isFnLocalImport("annotationlib")) "annotationlib" else "_sundapy_mod.annotationlib";
    if (self.in_defer) try self.emit("(", .{}) else if (self.try_depth > 0) try self.emit("(", .{}) else try self.emit("(try ", .{});
    try self.emit("(blk_alg_{d}: {{\n", .{lid});
    try self.emit("    var _al_args_{d} = [_]Dynamic{{ ", .{lid});
    for (m.args.items, 0..) |arg, idx| {
        if (idx > 0) try self.emit(", ", .{});
        if (idx == 0 and try emitAnnotationObjArg(self, arg)) {} else {
            try @import("../driver_helper.zig").emitPropagateOpen(self);
            try self.emit("_sundapy_as_dyn(", .{});
            if (self.is_strict) try self.transpileExprStrict(arg) else try self.transpileExpr(arg);
            try self.emit(")", .{});
            try @import("../driver_helper.zig").emitPropagateClose(self);
        }
    }
    try self.emit(" }};\n", .{});
    if (m.kwargs.items.len > 0) {
        try self.emit("    var _al_kw_{d} = Dynamic.initDict(_sundapy_arena.alloc);\n", .{lid});
        for (m.kwargs.items) |kw| {
            try self.emit("    _al_kw_{d}.setDynamicItem(Dynamic.initStr(\"{s}\"), ", .{ lid, kw.key });
            try @import("../driver_helper.zig").emitPropagateOpen(self);
            try self.emit("_sundapy_as_dyn(", .{});
            if (self.is_strict) try self.transpileExprStrict(kw.value) else try self.transpileExpr(kw.value);
            try self.emit(")", .{});
            try @import("../driver_helper.zig").emitPropagateClose(self);
            try self.emit(") catch {{}};\n", .{});
        }
        try self.emit("    break :blk_alg_{d} {s}.builtin_getattr(\"get_annotations\").builtin_call(_sundapy_arena.alloc, &_al_args_{d}, _al_kw_{d});\n", .{ lid, mod_esc, lid, lid });
    } else {
        try self.emit("    break :blk_alg_{d} {s}.builtin_getattr(\"get_annotations\").builtin_call(_sundapy_arena.alloc, &_al_args_{d}, null);\n", .{ lid, mod_esc, lid });
    }
    try self.emit("}})", .{});
    if (self.in_defer) try self.emit(" catch Dynamic.initNone())", .{}) else if (self.try_depth > 0) {
        self.label_counter += 1;
        try self.emit(" catch |err_{d}| break :try_blk_{d} err_{d})", .{ self.label_counter, self.try_depth, self.label_counter });
    } else try self.emit(")", .{});
    return true;
}

pub fn emitFnAttrBuiltin(self: *Transpiler, c: anytype, id: []const u8, fn_name: []const u8) !bool {
    if (!self.uses_annotations or c.args.items.len < 2 or c.args.items[1].* != .string) return false;
    const attr = c.args.items[1].string;
    const is_ann = std.mem.eql(u8, attr, "__annotations__");
    const is_afn = std.mem.eql(u8, attr, "__annotate__");
    if (!is_ann and !is_afn) return false;
    const esc_t = try self.escapeKeyword(id);
    defer self.allocator.free(esc_t);
    if (std.mem.eql(u8, fn_name, "hasattr")) {
        try self.emit("Dynamic.initBool(comptime (@hasDecl(_sundapy_mod, \"__sundapy_ann_{s}\") and @typeInfo(@TypeOf({s})) == .@\"fn\"))", .{ id, esc_t });
        return true;
    }
    self.label_counter += 1;
    const lid = self.label_counter;
    try self.emit("(blk_fa_{d}: {{ if (comptime (@hasDecl(_sundapy_mod, \"__sundapy_ann_{s}\") and @typeInfo(@TypeOf({s})) == .@\"fn\")) break :blk_fa_{d} ", .{ lid, id, esc_t, lid });
    if (is_ann) try self.emit("_sundapy_mod.__sundapy_ann_{s}(); ", .{id}) else try self.emit("dynamic.toDynamicFunc(_sundapy_mod.__sundapy_annotate_{s}); ", .{id});
    if (c.args.items.len >= 3) {
        try self.emit("break :blk_fa_{d} ", .{lid});
        try @import("../driver_helper.zig").emitPropagateOpen(self);
        try self.emit("_sundapy_as_dyn(", .{});
        try self.transpileExpr(c.args.items[2]);
        try self.emit(")", .{});
        try @import("../driver_helper.zig").emitPropagateClose(self);
        try self.emit("; }})", .{});
    } else {
        try self.emit("break :blk_fa_{d} Dynamic.initNone(); }})", .{lid});
    }
    return true;
}
