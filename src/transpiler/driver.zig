const std = @import("std");
const ast = @import("../core/ast.zig");
const Transpiler = @import("transpiler.zig").Transpiler;

const helper = @import("driver_helper.zig");
const resolveStructTypeName = helper.resolveStructTypeName;
const emitGlobalTupleTarget = helper.emitGlobalTupleTarget;

pub fn transpile(self: *Transpiler, program: std.ArrayList(*ast.Node)) ![]const u8 {
    var prefix_buf = try self.allocator.alloc(u8, self.depth * 3);
    defer self.allocator.free(prefix_buf);
    for (0..self.depth) |d| @memcpy(prefix_buf[d * 3 .. d * 3 + 3], "../");
    const prefix = prefix_buf;

    const driver_imports = @import("driver_imports.zig");
    const analysis = @import("analysis/analysis.zig");
    const scope = @import("transpiler_scope.zig");

    // Pre-pass: scan identifiers used across program for PEP 810 lazy import DCE
    for (program.items) |stmt| {
        if (stmt.* != .import_stmt and stmt.* != .from_import) {
            try driver_imports.scanUsedIdentifiers(stmt, &self.used_lazy_imports);
        }
    }

    // First pass: check for #strict, record generator funcs, collect active imports
    var seen_code_before_strict = false;
    for (program.items) |stmt| {
        if (stmt.* == .directive_strict) {
            self.is_strict = true;
            if (seen_code_before_strict) {
                @import("../core/compiler.zig").global_uses_dynamic = true;
            }
        } else if (!self.is_strict and stmt.* != .import_stmt and stmt.* != .from_import) {
            seen_code_before_strict = true;
        }
        if (stmt.* == .def_stmt) {
            for (stmt.def_stmt.body.items) |bs| {
                if (analysis.hasYield(bs)) {
                    try self.gen_funcs.put(stmt.def_stmt.name, true);
                    break;
                }
            }
        }
        try self.collectImports(stmt);
    }
    try self.escape_analyzer.analyzeProgram(program.items);
    // Tahap 2: Static type / exhaustiveness / PEP 698/702/705/765/800 + pre-transpile memory/flow verification
    const is_global_strict = self.is_strict and !seen_code_before_strict;
    {
        const StrictChecker = @import("analysis/strict_checker.zig").StrictChecker;
        var sc = StrictChecker.init(self.allocator, self.file_path, self.source, is_global_strict);
        defer sc.deinit();
        try sc.checkProgram(program.items);
    }
    if (!@import("../core/compiler.zig").is_unsafe) {
        const OwnershipChecker = @import("analysis/ownership_checker.zig").OwnershipChecker;
        var oc = OwnershipChecker.init(self.allocator, self.file_path, self.source, is_global_strict);
        try oc.checkProgram(program.items);

        const MemoryVerifier = @import("analysis/memory_verifier.zig").MemoryVerifier;
        var mv = MemoryVerifier.init(self.allocator, self.file_path, self.source, is_global_strict);
        try mv.checkProgram(program.items);
    }
    self.uses_annotations = @import("stmt/stmt_annotations.zig").programUsesAnnotations(program.items);
    try self.emit("const std = @import(\"std\");\n\n/// IMPORTS_PLACEHOLDER\n\n", .{});
    var emitted_from_mods = std.StringHashMap(void).init(self.allocator);
    defer {
        var it_em = emitted_from_mods.keyIterator();
        while (it_em.next()) |k| self.allocator.free(k.*);
        emitted_from_mods.deinit();
    }
    
    for (program.items) |stmt| {
        if (!driver_imports.isImportActive(self, stmt)) continue;
        if (stmt.* == .import_stmt) {
            const i = stmt.import_stmt;
            if (std.mem.endsWith(u8, i.name, ".h") or std.mem.endsWith(u8, i.name, ".c")) {
                const base_name = if (i.alias) |a| a else std.fs.path.stem(i.name);
                const target_name = try self.escapeKeyword(base_name);
                defer self.allocator.free(target_name);
                if (!emitted_from_mods.contains(target_name)) {
                    try emitted_from_mods.put(try self.allocator.dupe(u8, target_name), {});
                    try helper.emitCHeaderImport(self, target_name, i.name, prefix);
                }
            } else {
                const base_target_name = if (i.alias) |a| a else (if (std.mem.endsWith(u8, i.name, ".zig")) std.fs.path.stem(i.name) else if (std.mem.indexOfScalar(u8, i.name, '.')) |dot_idx| i.name[0..dot_idx] else i.name);
                const target_name = try self.escapeKeyword(base_target_name);
                defer self.allocator.free(target_name);
                if (!emitted_from_mods.contains(target_name)) {
                    try emitted_from_mods.put(try self.allocator.dupe(u8, target_name), {});
                    const mod_slash = try self.getModSlash(if (i.alias != null) i.name else base_target_name);
                    defer self.allocator.free(mod_slash);
                    try self.emit("pub const {s} = @import(\"{s}.zig\");\n", .{ target_name, mod_slash });
                }
            }
        } else if (stmt.* == .from_import) {
            const f = stmt.from_import;
            const base_target_name = if (f.alias) |a| a else f.name;
            const target_name = try self.escapeKeyword(base_target_name);
            defer self.allocator.free(target_name);
            if (std.mem.endsWith(u8, f.module, ".h") or std.mem.endsWith(u8, f.module, ".c")) {
                const c_mod_stem = std.fs.path.stem(f.module);
                const c_mod_name = try self.escapeKeyword(c_mod_stem);
                defer self.allocator.free(c_mod_name);
                const c_ident = try std.fmt.allocPrint(self.allocator, "{s}_c", .{c_mod_name});
                defer self.allocator.free(c_ident);
                if (!emitted_from_mods.contains(c_ident)) {
                    try emitted_from_mods.put(try self.allocator.dupe(u8, c_ident), {});
                    try helper.emitCHeaderImport(self, c_ident, f.module, prefix);
                }
                try self.emit("pub const {s} = @field({s}_c, \"{s}\");\n", .{ target_name, c_mod_name, f.name });
            } else {
                const is_all_dots = (std.mem.indexOfNone(u8, f.module, ".") == null);
                if (is_all_dots and !std.mem.eql(u8, f.name, "*")) {
                    const full_mod = try std.fmt.allocPrint(self.allocator, "{s}{s}", .{ f.module, f.name });
                    defer self.allocator.free(full_mod);
                    const mod_slash = try self.getModSlash(full_mod);
                    defer self.allocator.free(mod_slash);
                    if (!emitted_from_mods.contains(target_name)) {
                        try emitted_from_mods.put(try self.allocator.dupe(u8, target_name), {});
                        try self.emit("pub const {s} = @import(\"{s}.zig\");\n", .{ target_name, mod_slash });
                    }
                } else {
                    const mod_slash = try self.getModSlash(f.module);
                    defer self.allocator.free(mod_slash);
                    const mod_ident = try self.allocator.dupe(u8, mod_slash);
                    defer self.allocator.free(mod_ident);
                    for (mod_ident) |*c_| { if (c_.* == '/' or c_.* == '(' or c_.* == ')' or c_.* == '-' or c_.* == '.') { c_.* = '_'; } }

                    const mod_var_ident = try std.fmt.allocPrint(self.allocator, "{s}_mod", .{mod_ident});
                    defer self.allocator.free(mod_var_ident);
                    if (!emitted_from_mods.contains(mod_var_ident)) {
                        try emitted_from_mods.put(try self.allocator.dupe(u8, mod_var_ident), {});
                        try self.emit("pub const {s}_mod = @import(\"{s}.zig\");\n", .{mod_ident, mod_slash});
                    }
                    if (!std.mem.eql(u8, f.name, "*") and !emitted_from_mods.contains(target_name)) {
                        try emitted_from_mods.put(try self.allocator.dupe(u8, target_name), {});
                        const bare = helper.bareIdent(target_name);
                        try self.emit("pub const _sundapy_has_decl_{s} = @hasDecl({s}_mod, \"{s}\");\n", .{bare, mod_ident, f.name});
                        try self.emit("pub const _sundapy_is_abi_{s} = !_sundapy_has_decl_{s};\n", .{bare, bare});
                        try self.emit("pub const {s} = if (_sundapy_has_decl_{s}) @field({s}_mod, \"{s}\") else void;\n", .{target_name, bare, mod_ident, f.name});
                        try self.emit("pub var {s}_dyn: if (_sundapy_is_abi_{s}) @This().Dynamic else void = undefined;\n", .{bare, bare});
                    }
                }
            }
        }
    }
    
    try self.out.appendSlice(self.allocator, "/// RUNTIME_HELPERS_PLACEHOLDER\n\n");
    const name_str = if (self.is_root) "__main__" else "module";
    var global_vars = std.StringHashMap(bool).init(self.allocator);
    defer global_vars.deinit();
    var strict_funcs = std.StringHashMap(bool).init(self.allocator);
    defer strict_funcs.deinit();
    for (program.items) |stmt| {
        if (stmt.* == .class_stmt) {
            const c = stmt.class_stmt;
            try self.classes.put(c.name, true);
            try self.class_asts.put(c.name, stmt);
            if (@import("analysis/strict_checker_class.zig").isTypedDictBase(c)) try self.typed_dicts.put(c.name, stmt);
            try global_vars.put(c.name, true);
        } else if (stmt.* == .def_stmt) {
            try global_vars.put(stmt.def_stmt.name, true);
        }
    }

    for (program.items) |stmt| {
        if (stmt.* == .assign or stmt.* == .ann_decl) {
            const target = if (stmt.* == .assign) stmt.assign.target else stmt.ann_decl.target;
            const type_ann = if (stmt.* == .assign) stmt.assign.type_ann else stmt.ann_decl.type_ann;
            if (!global_vars.contains(target) and !@import("driver_helper.zig").isModuleBuiltinVar(target)) {
                try global_vars.put(target, true);
                const esc_target = try self.escapeKeyword(target);
                defer self.allocator.free(esc_target);
                if (type_ann) |t| {
                    if (self.is_strict) try self.strict_var_types.put(target, t);
                    const mapped = if (self.is_strict) scope.mapStrictType(t) else if (self.typed_dicts.contains(std.mem.trim(u8, t, " \t"))) "Dynamic" else Transpiler.mapType(t);
                    if (!self.is_strict and std.mem.eql(u8, mapped, "Dynamic")) try self.dyn_vars.put(target, true);
                    try self.emit("pub var {s}: {s} = undefined;\n", .{ esc_target, mapped });
                } else if (self.is_strict) {
                    std.debug.print("Strict Mode Error: Variable '{s}' requires explicit static type annotation upon initialization.\n", .{target});
                    return error.MissingTypeAnnotation;
                } else if (stmt.* == .ann_decl) {
                    try self.dyn_vars.put(target, true);
                    try self.emit("pub var {s}: Dynamic = undefined;\n", .{esc_target});
                } else {
                    const a = stmt.assign;
                    var struct_type_name: ?[]const u8 = null;
                    if (a.value.* == .method_call and std.mem.eql(u8, a.value.method_call.method, "init")) {
                        struct_type_name = resolveStructTypeName(self, program, a.value.method_call.target);
                    } else if (a.value.* == .call) {
                        struct_type_name = resolveStructTypeName(self, program, a.value.call.callee);
                    }
                    if (struct_type_name) |stn| {
                        try self.emit("pub var {s}: {s} = undefined;\n", .{ esc_target, stn });
                    } else if (self.escape_analyzer.variables.get(target)) |v_info| blk: {
                        if (v_info.class == .stack and v_info.is_primitive) {
                            try self.emit("pub var {s}: {s} = undefined;\n", .{ esc_target, v_info.primitive_type });
                            break :blk;
                        }
                        try self.dyn_vars.put(target, true);
                        try self.emit("pub var {s}: Dynamic = undefined;\n", .{esc_target});
                    } else {
                        try self.dyn_vars.put(target, true);
                        try self.emit("pub var {s}: Dynamic = undefined;\n", .{esc_target});
                    }
                }
            }
        } else if (stmt.* == .tuple_assign or stmt.* == .chained_assign) {
            const targets = if (stmt.* == .tuple_assign) stmt.tuple_assign.targets.items else stmt.chained_assign.targets.items;
            for (targets) |tgt| try emitGlobalTupleTarget(self, tgt, &global_vars);
        } else if (stmt.* == .compound_stmt) {
            for (stmt.compound_stmt.items.items) |cs| {
                if (cs.* == .tuple_assign or cs.* == .chained_assign) {
                    const targets = if (cs.* == .tuple_assign) cs.tuple_assign.targets.items else cs.chained_assign.targets.items;
                    for (targets) |tgt| try emitGlobalTupleTarget(self, tgt, &global_vars);
                }
            }
        } else if (stmt.* == .type_alias) {
            const name = stmt.type_alias.name;
            try self.type_aliases.put(name, true);
            if (!global_vars.contains(name) and !@import("driver_helper.zig").isModuleBuiltinVar(name)) {
                try global_vars.put(name, true);
                const esc_name = try self.escapeKeyword(name);
                defer self.allocator.free(esc_name);
                try self.emit("pub var {s}: Dynamic = undefined;\n", .{esc_name});
            }
        } else if (stmt.* == .def_stmt) {
            const uses_tp = Transpiler.hasTypeParamRef(stmt.def_stmt.type_params, stmt.def_stmt);
            var has_yld = false;
            for (stmt.def_stmt.body.items) |bs| {
                if (@import("analysis/analysis.zig").hasYield(bs)) { has_yld = true; break; }
            }
            if ((stmt.def_stmt.is_strict or self.is_strict) and !uses_tp and !has_yld) {
                try strict_funcs.put(stmt.def_stmt.name, true);
                if (!stmt.def_stmt.is_async) {
                    if (stmt.def_stmt.return_type) |rt_ann| try self.strict_fn_rets.put(stmt.def_stmt.name, rt_ann);
                }
            }
        }
    }

    if (!self.is_strict) {
        var block_vars = std.StringHashMap(bool).init(self.allocator);
        defer block_vars.deinit();
        for (program.items) |stmt| {
            switch (stmt.*) {
                .with_stmt, .if_stmt, .while_stmt, .for_stmt, .try_stmt, .match_stmt, .compound_stmt => try helper.collectTopLevelBlockVars(stmt, &block_vars),
                else => {},
            }
        }
        var bvit = block_vars.keyIterator();
        while (bvit.next()) |kp| {
            const name = kp.*;
            if (std.mem.eql(u8, name, "_") or global_vars.contains(name) or helper.isModuleBuiltinVar(name) or helper.isModuleBuiltinConstant(name)) continue;
            const esc_name = try self.escapeKeyword(name);
            defer self.allocator.free(esc_name);
            if (emitted_from_mods.contains(esc_name)) continue;
            if (self.escape_analyzer.variables.getPtr(name)) |vi| vi.is_primitive = false;
            try global_vars.put(name, true);
            try self.dyn_vars.put(name, true);
            try self.emit("pub var {s}: Dynamic = Dynamic.initNone();\n", .{esc_name});
        }
    }

    self.module_globals = &global_vars;

    
    // Output all top-level defs or classes
    for (program.items) |stmt| {
        if (stmt.* == .def_stmt) {
            const d = stmt.def_stmt;
            try @import("stmt/stmt_def.zig").transpileDefStmt(self, d, &global_vars, &strict_funcs);
        } else if (stmt.* == .class_stmt) {
            try @import("stmt/stmt_class.zig").transpileClassStmt(self, stmt.class_stmt, &global_vars, &strict_funcs);
        }
    }
    
    // For python-like scripts, top level statements must be in __sundapy_module_init
    try self.emit("var _module_initialized: bool = false;\npub fn __sundapy_module_init() anyerror!void {{\n    if (_module_initialized) return;\n    _module_initialized = true;\n/// ROOT_FLUSH_PLACEHOLDER\n", .{});
    self.indent_level += 1;
    try @import("stmt/stmt_def_strict.zig").emitSafetyDirective(self);

    // Emit init calls for all active imported modules (ABI wrappers need __sundapy_module_init)
    for (program.items) |stmt| {
        if (!driver_imports.isImportActive(self, stmt)) continue;
        if (stmt.* == .import_stmt) {
            const i = stmt.import_stmt;
            if (i.is_lazy) continue;
            if (std.mem.endsWith(u8, i.name, ".h") or std.mem.endsWith(u8, i.name, ".c")) continue;
            const base_target_name = if (i.alias) |a| a else (if (std.mem.endsWith(u8, i.name, ".zig")) std.fs.path.stem(i.name) else if (std.mem.indexOfScalar(u8, i.name, '.')) |dot_idx| i.name[0..dot_idx] else i.name);
            const target_name = try self.escapeKeyword(base_target_name);
            defer self.allocator.free(target_name);
            try self.emitIndent();
            try self.emit("if (@hasDecl({s}, \"__sundapy_module_init\")) try {s}.__sundapy_module_init();\n", .{target_name, target_name});
        } else if (stmt.* == .from_import) {
            const f = stmt.from_import;
            if (f.is_lazy) continue;
            if (std.mem.endsWith(u8, f.module, ".h") or std.mem.endsWith(u8, f.module, ".c")) continue;
            const base_target_name = if (f.alias) |a| a else f.name;
            const target_name = try self.escapeKeyword(base_target_name);
            defer self.allocator.free(target_name);
            const is_all_dots = (std.mem.indexOfNone(u8, f.module, ".") == null);
            if (is_all_dots and !std.mem.eql(u8, f.name, "*")) {
                try self.emitIndent();
                try self.emit("if (@hasDecl({s}, \"__sundapy_module_init\")) try {s}.__sundapy_module_init();\n", .{target_name, target_name});
            } else {
                const mod_slash = try self.getModSlash(f.module);
                defer self.allocator.free(mod_slash);
                const mod_ident = try self.allocator.dupe(u8, mod_slash);
                defer self.allocator.free(mod_ident);
                for (mod_ident) |*c_| { if (c_.* == '/' or c_.* == '(' or c_.* == ')' or c_.* == '-' or c_.* == '.') { c_.* = '_'; } }
                try self.emitIndent();
                try self.emit("if (@hasDecl({s}_mod, \"__sundapy_module_init\")) try {s}_mod.__sundapy_module_init();\n", .{mod_ident, mod_ident});
                if (!std.mem.eql(u8, f.name, "*")) {
                    try self.emitIndent();
                    try self.emit("if (comptime _sundapy_is_abi_{s} and @This().Dynamic != void and @hasDecl({s}_mod, \"builtin_getattr\")) {s}_dyn = if (comptime @typeInfo(@TypeOf({s}_mod.builtin_getattr(\"{s}\"))) == .error_union) ({s}_mod.builtin_getattr(\"{s}\") catch _sundapy_abi_fallback) else {s}_mod.builtin_getattr(\"{s}\");\n", .{ helper.bareIdent(target_name), mod_ident, helper.bareIdent(target_name), mod_ident, f.name, mod_ident, f.name, mod_ident, f.name });
                }
            }
        }
    }

    var declared_vars = std.StringHashMap(bool).init(self.allocator);
    defer declared_vars.deinit();

    var it = global_vars.iterator();
    while (it.next()) |entry| {
        try declared_vars.put(entry.key_ptr.*, true);
    }

    for (program.items) |stmt| {
        if (stmt.* == .import_stmt or stmt.* == .from_import or stmt.* == .def_stmt or stmt.* == .class_stmt) continue;
        try self.transpileStmt(stmt, &declared_vars, &strict_funcs);
    }
    
    self.indent_level -= 1;
    try self.emit("}}\n", .{});
    if (self.uses_annotations) {
        try @import("stmt/stmt_annotations.zig").emitModuleAnnotations(self, program.items);
    }
    
    const rt = @import("driver_runtime.zig");
    const uses_dyn_here = rt.usesDynamicRuntime(self.out.items) or seen_code_before_strict;
    if (uses_dyn_here) @import("../core/compiler.zig").global_uses_dynamic = true;
    const has_strict_print = rt.hasRef(self.out.items, "_sundapy_strict_print");
    if (has_strict_print) @import("../core/compiler.zig").global_uses_strict_print = true;
    const force_strict_flush = self.is_root and has_strict_print;

    const rt_helpers = try rt.buildRuntimeHelpers(self.allocator, prefix, name_str, uses_dyn_here, self.is_root, force_strict_flush, self.out.items);
    defer self.allocator.free(rt_helpers);

    const flush_line: []const u8 = if (!self.is_root)
        ""
    else if (uses_dyn_here and has_strict_print)
        "    defer { _sundapy_strict_flush(); if (comptime @hasDecl(dynamic, \"flushStdout\")) dynamic.flushStdout(); if (comptime @hasDecl(dynamic, \"flushStderr\")) dynamic.flushStderr(); }\n"
    else if (uses_dyn_here)
        "    defer { if (comptime @hasDecl(dynamic, \"flushStdout\")) dynamic.flushStdout(); if (comptime @hasDecl(dynamic, \"flushStderr\")) dynamic.flushStderr(); }\n"
    else if (has_strict_print)
        "    defer _sundapy_strict_flush();\n"
    else
        "";

    const out_str = self.out.items;
    const pkg = if (self.is_package) self.mod_name else if (std.mem.lastIndexOfScalar(u8, self.mod_name, '.')) |dot| self.mod_name[0..dot] else "";
    const dyn_import_str = try rt.buildModuleHeader(self.allocator, prefix, self.file_path, pkg, uses_dyn_here, self.is_root, out_str, &global_vars);
    defer self.allocator.free(dyn_import_str);
    const with_imports = try std.mem.replaceOwned(u8, self.allocator, out_str, "/// IMPORTS_PLACEHOLDER\n\n", dyn_import_str);
    defer self.allocator.free(with_imports);
    const with_rt = try std.mem.replaceOwned(u8, self.allocator, with_imports, "/// RUNTIME_HELPERS_PLACEHOLDER\n\n", rt_helpers);
    defer self.allocator.free(with_rt);
    const final_out = try std.mem.replaceOwned(u8, self.allocator, with_rt, "/// ROOT_FLUSH_PLACEHOLDER\n", flush_line);
    self.out.deinit(self.allocator);
    var new_out = std.ArrayListUnmanaged(u8).empty;
    try new_out.appendSlice(self.allocator, final_out);
    self.allocator.free(final_out);
    self.out = new_out;
    return self.out.items;
}
