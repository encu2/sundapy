const std = @import("std");
const ast = @import("../core/ast.zig");
const Transpiler = @import("transpiler.zig").Transpiler;

pub fn transpileStmt(self: *Transpiler, stmt: *ast.Node, declared_vars: *std.StringHashMap(bool), strict_funcs: *std.StringHashMap(bool)) anyerror!void {
    const orig_dv = self.current_declared_vars;
    const orig_sf = self.strict_funcs;
    self.current_declared_vars = declared_vars;
    self.strict_funcs = strict_funcs;
    defer {
        self.current_declared_vars = orig_dv;
        self.strict_funcs = orig_sf;
    }
    try self.emitIndent();
    switch (stmt.*) {
        .pass_stmt, .ellipsis => try self.emit("// pass\n", .{}),
        .directive_strict => try self.emit("// #strict mode enabled\n", .{}),
        .type_alias => |ta| try @import("stmt/stmt_type_alias.zig").transpileTypeAlias(self, ta, declared_vars),
        .assign => |a| try @import("stmt/stmt_assign.zig").transpileAssign(self, a, declared_vars),
        .ann_decl => |ad| try @import("stmt/stmt_assign.zig").transpileAnnDecl(self, ad, declared_vars),
        .tuple_assign => |t| try @import("stmt/stmt_assign.zig").transpileTupleAssign(self, t, declared_vars),
        .chained_assign => |ca| try @import("stmt/stmt_assign.zig").transpileChainedAssign(self, ca, declared_vars),
        .const_assign => |a| try @import("stmt/stmt_assign.zig").transpileConstAssign(self, a, declared_vars),
        .subscript_assign => |s| try @import("stmt/stmt_assign.zig").transpileSubscriptAssign(self, s),
        .slice_assign => |s| try @import("stmt/stmt_assign.zig").transpileSliceAssign(self, s),
        .setattr => |s| try @import("stmt/stmt_misc.zig").transpileSetattr(self, s),
        .call => |c| try @import("stmt/stmt_misc.zig").transpileCall(self, c, stmt),
        .method_call => try @import("stmt/stmt_misc.zig").transpileMethodCall(self, stmt),
        .global_decl => |g| try self.emit("// global {s}\n", .{g.name}),
        .del_stmt => |d| try @import("stmt/stmt_misc.zig").transpileDel(self, d),
        .nonlocal_decl => |n| try self.emit("// nonlocal {s}\n", .{n.name}),
        .def_stmt => |d| try @import("stmt/stmt_closure.zig").transpileNestedDef(self, d, declared_vars, strict_funcs),
        .return_stmt => |r| try @import("stmt/stmt_misc.zig").transpileReturn(self, r),
        .class_stmt => |c| {
            try self.classes.put(c.name, true);
            try self.class_asts.put(c.name, stmt);
            try @import("stmt/stmt_class.zig").transpileClassStmt(self, c, declared_vars, strict_funcs);
            try declared_vars.put(c.name, true);
        },
        .if_stmt => |ifs| try @import("stmt/stmt_control.zig").transpileIfStmt(self, ifs, declared_vars, strict_funcs),
        .while_stmt => |w| try @import("stmt/stmt_control.zig").transpileWhileStmt(self, w, declared_vars, strict_funcs),
        .for_stmt => |f| try @import("stmt/stmt_control.zig").transpileForStmt(self, f, declared_vars, strict_funcs),
        .try_stmt => |t| try @import("stmt/stmt_control.zig").transpileTryStmt(self, t, declared_vars, strict_funcs),
        .match_stmt => |m| try @import("stmt/stmt_match.zig").transpileMatchStmt(self, m, declared_vars, strict_funcs),
        .defer_stmt => |ds| {
            try self.emit("defer {{\n", .{});
            self.indent_level += 1;
            const orig_in_defer = self.in_defer;
            self.in_defer = true;
            defer self.in_defer = orig_in_defer;
            for (ds.body.items) |s| try self.transpileStmt(s, declared_vars, strict_funcs);
            self.indent_level -= 1;
            try self.emitIndent();
            try self.emit("}}\n", .{});
        },
        .errdefer_stmt => |eds| {
            try self.emit("errdefer {{\n", .{});
            self.indent_level += 1;
            const orig_in_defer = self.in_defer;
            self.in_defer = true;
            defer self.in_defer = orig_in_defer;
            for (eds.body.items) |s| try self.transpileStmt(s, declared_vars, strict_funcs);
            self.indent_level -= 1;
            try self.emitIndent();
            try self.emit("}}\n", .{});
        },
        .continue_stmt => try self.emit("continue;\n", .{}),
        .break_stmt => try self.emit("break;\n", .{}),
        .assert_stmt => |a| {
            if (self.is_strict) {
                try self.emit("if (!(", .{});
                try self.transpileExprStrict(a.condition);
                try self.emit(")) {{\n", .{});
            } else {
                try self.emit("if (!(", .{});
                try self.transpileExpr(a.condition);
                try self.emit(").toBool()) {{\n", .{});
            }
            if (a.message) |m| {
                if (self.is_strict) {
                    try self.emit("    const _am = ", .{});
                    try self.transpileExprStrict(m);
                    try self.emit("; if (comptime _sundapy_is_str(@TypeOf(_am))) std.debug.panic(\"AssertionError: {{s}}\\n\", .{{_am}}) else std.debug.panic(\"AssertionError: {{any}}\\n\", .{{_am}});\n", .{});
                } else {
                    try self.emit("    const _am = Dynamic.fromAny(", .{});
                    try self.transpileExpr(m);
                    try self.emit(").builtin_str(_sundapy_arena.alloc).value.str_type; std.debug.panic(\"AssertionError: {{s}}\\n\", .{{_am}});\n", .{});
                }
            } else {
                try self.emit("    std.debug.panic(\"AssertionError\\n\", .{{}});\n", .{});
            }
            try self.emit("}}\n", .{});
        },
        .raise_stmt => |r| try @import("stmt/stmt_misc.zig").transpileRaise(self, r),
        .import_stmt => |i| {
            if (!@import("driver_imports.zig").isImportActive(self, stmt)) {
                try self.emit("// lazy import {s} elided by comptime DCE (PEP 810)\n", .{i.name});
                return;
            }
            const base_target_name = if (i.alias) |a| a else (if (std.mem.endsWith(u8, i.name, ".zig")) std.fs.path.stem(i.name) else if (std.mem.indexOfScalar(u8, i.name, '.')) |dot_idx| i.name[0..dot_idx] else i.name);
            const target_name = try self.escapeKeyword(base_target_name);
            defer self.allocator.free(target_name);
            const mod_slash = try self.getModSlash(if (i.alias != null) i.name else base_target_name);
            defer self.allocator.free(mod_slash);
            const is_mod_global = if (self.module_globals) |mg| mg.contains(target_name) else false;
            if (is_mod_global or self.scoped_aliases.contains(base_target_name)) {
                const dest_name = self.scoped_aliases.get(base_target_name) orelse target_name;
                self.label_counter += 1;
                const mod_c = try std.fmt.allocPrint(self.allocator, "_imp_mod_{d}", .{self.label_counter});
                defer self.allocator.free(mod_c);
                try self.emit("const {s} = @import(\"{s}.zig\");\n", .{ mod_c, mod_slash });
                try self.emitIndent();
                try self.emit("if (@hasDecl({s}, \"__sundapy_module_init\")) try {s}.__sundapy_module_init();\n", .{ mod_c, mod_c });
                try self.emitIndent();
                try self.emit("{s} = Dynamic.fromAny({s});\n", .{ dest_name, mod_c });
            } else if (!declared_vars.contains(target_name) and !self.module_scope_imports.contains(base_target_name)) {
                try self.emit("const {s} = @import(\"{s}.zig\");\n", .{ target_name, mod_slash });
                try self.emitIndent();
                try self.emit("if (@hasDecl({s}, \"__sundapy_module_init\")) try {s}.__sundapy_module_init();\n", .{ target_name, target_name });
                try self.emitIndent();
                try self.emit("_ = if (false) {s} else {{}};\n", .{target_name});
                try declared_vars.put(target_name, true);
            } else {
                try self.emit("if (@hasDecl({s}, \"__sundapy_module_init\")) try {s}.__sundapy_module_init();\n", .{ target_name, target_name });
            }
        },
        .from_import => |f| {
            if (!@import("driver_imports.zig").isImportActive(self, stmt)) {
                try self.emit("// lazy from {s} import {s} elided by comptime DCE (PEP 810)\n", .{ f.module, f.name });
                return;
            }
            const base_target_name = if (f.alias) |a| a else f.name;
            const target_name = try self.escapeKeyword(base_target_name);
            defer self.allocator.free(target_name);
            const is_all_dots = (std.mem.indexOfNone(u8, f.module, ".") == null);
            if (is_all_dots and !std.mem.eql(u8, f.name, "*")) {
                const full_mod = try std.fmt.allocPrint(self.allocator, "{s}{s}", .{ f.module, f.name });
                defer self.allocator.free(full_mod);
                const mod_slash = try self.getModSlash(full_mod);
                defer self.allocator.free(mod_slash);
                const is_mod_global = if (self.module_globals) |mg| mg.contains(target_name) else false;
                if (is_mod_global or self.scoped_aliases.contains(base_target_name)) {
                    const dest_name = self.scoped_aliases.get(base_target_name) orelse target_name;
                    self.label_counter += 1;
                    const mod_c = try std.fmt.allocPrint(self.allocator, "_imp_mod_{d}", .{self.label_counter});
                    defer self.allocator.free(mod_c);
                    try self.emit("const {s} = @import(\"{s}.zig\");\n", .{ mod_c, mod_slash });
                    try self.emitIndent();
                    try self.emit("if (@hasDecl({s}, \"__sundapy_module_init\")) try {s}.__sundapy_module_init();\n", .{ mod_c, mod_c });
                    try self.emitIndent();
                    try self.emit("{s} = Dynamic.fromAny({s});\n", .{ dest_name, mod_c });
                } else {
                    try self.emit("const {s} = @import(\"{s}.zig\");\n", .{ target_name, mod_slash });
                    try self.emitIndent();
                    try self.emit("if (@hasDecl({s}, \"__sundapy_module_init\")) try {s}.__sundapy_module_init();\n", .{ target_name, target_name });
                    try self.emitIndent();
                    try self.emit("_ = if (false) {s} else {{}};\n", .{target_name});
                }
            } else {
                const mod_slash = try self.getModSlash(f.module);
                defer self.allocator.free(mod_slash);
                const mod_ident = try self.allocator.dupe(u8, mod_slash);
                defer self.allocator.free(mod_ident);
                for (mod_ident) |*c_| { if (c_.* == '/' or c_.* == '(' or c_.* == ')' or c_.* == '-' or c_.* == '.') c_.* = '_'; }

                self.label_counter += 1;
                const mod_var = try std.fmt.allocPrint(self.allocator, "{s}_mod_{d}", .{ mod_ident, self.label_counter });
                defer self.allocator.free(mod_var);

                try self.emit("const {s} = @import(\"{s}.zig\");\n", .{ mod_var, mod_slash });
                try self.emitIndent();
                try self.emit("if (@hasDecl({s}, \"__sundapy_module_init\")) try {s}.__sundapy_module_init();\n", .{ mod_var, mod_var });
                try self.emitIndent();
                try self.emit("const _sundapy_is_abi_{s}_{d} = @hasDecl({s}, \"_is_abi\"); _ = if (false) _sundapy_is_abi_{s}_{d} else {{}};\n", .{ mod_ident, self.label_counter, mod_var, mod_ident, self.label_counter });
                if (!std.mem.startsWith(u8, target_name, "_star_")) {
                    const is_mod_global = if (self.module_globals) |mg| mg.contains(target_name) else false;
                    if (is_mod_global or self.scoped_aliases.contains(base_target_name)) {
                        const dest_name = self.scoped_aliases.get(base_target_name) orelse target_name;
                        try self.emit("{s} = if (comptime @hasDecl({s}, \"{s}\")) Dynamic.fromAny({s}.{s}) else Dynamic.initNone();\n", .{ dest_name, mod_var, f.name, mod_var, f.name });
                    } else {
                        try self.emit("const {s} = if (!_sundapy_is_abi_{s}_{d}) {s}.{s} else void; _ = if (false) {s} else {{}};\n", .{ target_name, mod_ident, self.label_counter, mod_var, target_name, target_name });
                        const bare = @import("driver_helper.zig").bareIdent(target_name);
                        try self.emit("var {s}_dyn: Dynamic = undefined;\n", .{bare});
                        try self.emit("if (comptime @hasDecl({s}, \"builtin_getattr\")) {s}_dyn = if (comptime @typeInfo(@TypeOf({s}.builtin_getattr(\"{s}\"))) == .error_union) ({s}.builtin_getattr(\"{s}\") catch Dynamic.initNone()) else {s}.builtin_getattr(\"{s}\");\n", .{ mod_var, bare, mod_var, f.name, mod_var, f.name, mod_var, f.name });
                    }
                }
            }
        },
        .await_expr => |aw| {
            try self.emit("_ = (", .{});
            try self.transpileExpr(aw.value);
            try self.emit(").awaitResult();\n", .{});
        },
        .yield_stmt => |y| try @import("stmt/stmt_misc.zig").transpileYield(self, y),
        .with_stmt => |w| try @import("stmt/stmt_control.zig").transpileWithStmt(self, w, declared_vars, strict_funcs),
        .compound_stmt => |cs| for (cs.items.items) |s| try transpileStmt(self, s, declared_vars, strict_funcs),
        else => try self.emit("// Unhandled stmt type: {any}\n", .{stmt.*}),
    }
}
