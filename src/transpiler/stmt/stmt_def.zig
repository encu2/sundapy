const std = @import("std");
const ast = @import("../../core/ast.zig");
const Transpiler = @import("../transpiler.zig").Transpiler;
const def_vars = @import("stmt_def_vars.zig");
const closure = @import("stmt_closure.zig");
const def_strict = @import("stmt_def_strict.zig");
const def_varargs = @import("stmt_def_varargs.zig");
const escape_p2 = @import("../analysis/escape_pass2.zig");
const local_analysis = @import("stmt_local_analysis.zig");

pub const collectTargetVars = def_vars.collectTargetVars;
pub const collectVars = def_vars.collectVars;
const isRecursive = @import("../analysis/analysis.zig").isRecursive;

pub fn isParamShadow(self: *Transpiler, global_vars: *std.StringHashMap(bool), func_name: []const u8, name: []const u8) bool {
    if (global_vars.contains(name) or std.mem.eql(u8, name, func_name)) return true;
    if (@import("../driver_helper.zig").isModuleBuiltinVar(name)) return true;
    if (@import("../driver_helper.zig").isModuleBuiltinConstant(name)) return true;
    if (@import("../driver_helper.zig").isModOrAlias(self, name)) return true;
    return false;
}

pub fn transpileDefStmt(self: *Transpiler, d: anytype, global_vars: *std.StringHashMap(bool), strict_funcs: *std.StringHashMap(bool)) !void {
    if (@import("../analysis/analysis.zig").hasOverloadDecorator(d.decorators.items)) return;
    const orig_strict = self.is_strict;
    if (d.is_strict) self.is_strict = true;
    defer self.is_strict = orig_strict;
    const orig_td = self.try_depth;
    self.try_depth = 0;
    defer self.try_depth = orig_td;
    const orig_ee = self.current_except_err;
    self.current_except_err = null;
    defer self.current_except_err = orig_ee;
    const orig_id = self.in_defer;
    self.in_defer = false;
    defer self.in_defer = orig_id;
    const orig_tp = self.current_type_params;
    self.current_type_params = d.type_params;
    defer self.current_type_params = orig_tp;

    var is_rec = false;
    for (d.body.items) |body_stmt| {
        if (isRecursive(body_stmt, d.name)) is_rec = true;
    }

    const contains_yield = !d.is_async and @import("stmt_gen.zig").bodyHasYield(d.body.items);
    const uses_tp = Transpiler.hasTypeParamRef(d.type_params, d);
    const strict_generic = self.is_strict and d.type_params != null and !contains_yield and !d.is_async;
    if (self.is_strict and !contains_yield and (!uses_tp or strict_generic)) try strict_funcs.put(d.name, true);
    const can_inline = !is_rec and d.body.items.len <= 2 and self.is_strict and !contains_yield;

    if (self.is_strict and !d.is_async and !contains_yield) {
        try def_strict.emitGpuKernelHook(self, d, strict_funcs);
    }

    const esc_def_name = try self.escapeKeyword(d.name);
    defer self.allocator.free(esc_def_name);

    var generic_specs: []def_strict.StrictTypeParam = &.{};
    defer if (generic_specs.len > 0) self.allocator.free(generic_specs);
    var generic_bound = std.StringHashMap([]const u8).init(self.allocator);
    defer {
        var git = generic_bound.valueIterator();
        while (git.next()) |vp| self.allocator.free(vp.*);
        generic_bound.deinit();
    }

    var has_nested_def = false;
    for (d.body.items) |stmt| {
        if (def_vars.hasNestedClosures(stmt)) { has_nested_def = true; break; }
    }
    const has_varargs = def_varargs.defHasVarargs(self, d);

    var local_info = try local_analysis.analyzeFnBody(self.allocator, d.body.items, d.params.items, self.is_strict, null);
    defer local_info.deinit();

    var param_discard_pos: usize = 0;
    var check_params: std.ArrayList([]const u8) = .empty;
    defer { for (check_params.items) |cp| self.allocator.free(cp); check_params.deinit(self.allocator); }

    if (d.is_async) {
        try def_varargs.emitAsyncDefHeader(self, d, esc_def_name, global_vars, has_nested_def);
    } else if (has_varargs) {
        try def_varargs.emitVarargHeader(self, esc_def_name);
        self.indent_level += 1;
        try def_strict.emitSafetyDirective(self);
    } else if (strict_generic) {
        generic_specs = try def_strict.parseStrictTypeParams(self.allocator, d.type_params);
        var p_names: std.ArrayList([]const u8) = .empty;
        defer { for (p_names.items) |pn| self.allocator.free(pn); p_names.deinit(self.allocator); }
        for (d.params.items) |p| {
            const esc_p = try self.escapeKeyword(p.name);
            defer self.allocator.free(esc_p);
            const pn = if (isParamShadow(self, global_vars, d.name, p.name) or local_analysis.isParamMutated(&local_info, p.name))
                try std.fmt.allocPrint(self.allocator, "__sundapy_p_{s}", .{p.name})
            else
                try self.allocator.dupe(u8, esc_p);
            try p_names.append(self.allocator, pn);
        }
        try def_strict.emitStrictGenericHeader(self, d, esc_def_name, can_inline, p_names.items, generic_specs, &generic_bound);
        self.indent_level += 1;
        try def_strict.emitSafetyDirective(self);
        param_discard_pos = self.out.items.len;
        try def_strict.emitStrictGenericAliases(self, generic_specs, &generic_bound);
    } else {
        if (can_inline) try self.emit("pub inline fn {s}(", .{esc_def_name}) else try self.emit("pub fn {s}(", .{esc_def_name});
        for (d.params.items, 0..) |p, idx| {
            const p_type = if (!self.is_strict) "Dynamic" else if (p.type_ann) |t| @import("../transpiler_scope.zig").mapStrictType(t) else {
                std.debug.print("Strict Mode Error: Parameter '{s}' requires explicit static type annotation.\n", .{p.name});
                return error.MissingTypeAnnotation;
            };
            const esc_p = try self.escapeKeyword(p.name);
            defer self.allocator.free(esc_p);
            const p_name = if (isParamShadow(self, global_vars, d.name, p.name) or (!contains_yield and !(has_nested_def and !self.is_strict) and local_analysis.isParamMutated(&local_info, p.name)))
                try std.fmt.allocPrint(self.allocator, "__sundapy_p_{s}", .{p.name})
            else
                try self.allocator.dupe(u8, esc_p);
            defer self.allocator.free(p_name);
            try self.emit("{s}: {s}", .{ p_name, p_type });
            if (idx < d.params.items.len - 1) try self.emit(", ", .{});
        }
        try self.emit(") anyerror!", .{});
        if (!self.is_strict or contains_yield) {
            try self.emit("Dynamic {{\n", .{});
        } else if (d.return_type) |rt| {
            try self.emit("{s} {{\n", .{@import("../transpiler_scope.zig").mapStrictType(rt)});
        } else {
            std.debug.print("Strict Mode Error: Function '{s}' requires explicit return type annotation (use -> void if none).\n", .{d.name});
            return error.MissingTypeAnnotation;
        }
        self.indent_level += 1;
        try def_strict.emitSafetyDirective(self);
        param_discard_pos = self.out.items.len;
    }

    var vp_tmps: std.ArrayList([]const u8) = .empty;
    defer { for (vp_tmps.items) |s| self.allocator.free(s); vp_tmps.deinit(self.allocator); }
    if (has_varargs) try def_varargs.extractVarargParams(self, d, &vp_tmps);

    if (contains_yield) {
        var p_srcs = std.ArrayList([]const u8).empty;
        defer { for (p_srcs.items) |s| self.allocator.free(s); p_srcs.deinit(self.allocator); }
        if (has_varargs) {
            try @import("stmt_gen.zig").transpileGenDefBody(self, d, global_vars, strict_funcs, false, false, 0, vp_tmps.items);
        } else {
            for (d.params.items) |p| {
                const esc_p = try self.escapeKeyword(p.name);
                defer self.allocator.free(esc_p);
                const ps = if (isParamShadow(self, global_vars, d.name, p.name))
                    try std.fmt.allocPrint(self.allocator, "__sundapy_p_{s}", .{p.name})
                else
                    try self.allocator.dupe(u8, esc_p);
                try p_srcs.append(self.allocator, ps);
            }
            try @import("stmt_gen.zig").transpileGenDefBody(self, d, global_vars, strict_funcs, false, false, 0, p_srcs.items);
        }
        self.indent_level -= 1;
        try self.emit("}}\n\n", .{});
        if (self.uses_annotations) try @import("stmt_annotations.zig").emitFuncAnnotations(self, d);
        return;
    }

    var saved_aliases: std.ArrayList(closure.SavedAlias) = .empty;
    defer closure.restoreAliases(self, &saved_aliases);

    var all_vars = std.StringHashMap(bool).init(self.allocator);
    defer all_vars.deinit();
    for (d.body.items) |stmt| try collectVars(stmt, &all_vars);
    for (d.params.items) |p| _ = all_vars.remove(p.name);
    for (d.body.items) |stmt| {
        if (stmt.* == .global_decl) {
            var it = std.mem.splitSequence(u8, stmt.global_decl.name, ",");
            while (it.next()) |part| {
                const clean = std.mem.trim(u8, part, " \t\r\n");
                if (clean.len > 0) _ = all_vars.remove(clean);
            }
        }
        if (stmt.* == .nonlocal_decl) {
            var it = std.mem.splitSequence(u8, stmt.nonlocal_decl.name, ",");
            while (it.next()) |part| {
                const clean = std.mem.trim(u8, part, " \t\r\n");
                if (clean.len > 0) _ = all_vars.remove(clean);
            }
        }
    }

    var opened_frame = false;
    var opened_fid: usize = 0;
    var frame_non_escaping = false;
    var frame_deinits = std.StringHashMap(bool).init(self.allocator);
    defer frame_deinits.deinit();
    if (has_nested_def and !self.is_strict) {
        var frame_fields: std.ArrayList(closure.FrameField) = .empty;
        defer frame_fields.deinit(self.allocator);
        var p_inits: std.ArrayList([]const u8) = .empty;
        defer { for (p_inits.items) |pi| self.allocator.free(pi); p_inits.deinit(self.allocator); }
        var seen_f = std.StringHashMap(bool).init(self.allocator);
        defer seen_f.deinit();

        for (d.params.items, 0..) |p, idx| {
            const p_src = if (d.is_async)
                try std.fmt.allocPrint(self.allocator, "_args[{d}]", .{idx})
            else if (has_varargs)
                try self.allocator.dupe(u8, vp_tmps.items[idx])
            else if (isParamShadow(self, global_vars, d.name, p.name))
                try std.fmt.allocPrint(self.allocator, "__sundapy_p_{s}", .{p.name})
            else
                try self.escapeKeyword(p.name);
            try p_inits.append(self.allocator, p_src);
            try frame_fields.append(self.allocator, .{ .name = p.name, .init_expr = p_src });
            try seen_f.put(p.name, true);
        }
        for (d.body.items) |stmt| {
            if (stmt.* == .def_stmt and !seen_f.contains(stmt.def_stmt.name)) {
                try frame_fields.append(self.allocator, .{ .name = stmt.def_stmt.name });
                try seen_f.put(stmt.def_stmt.name, true);
            }
        }
        var all_it = all_vars.keyIterator();
        while (all_it.next()) |k| {
            if (seen_f.contains(k.*) or self.scoped_aliases.contains(k.*) or global_vars.contains(k.*)) continue;
            try frame_fields.append(self.allocator, .{ .name = k.* });
            try seen_f.put(k.*, true);
        }
        opened_fid = try closure.openClosureFrame(self, frame_fields.items, &saved_aliases);
        opened_frame = true;
        frame_non_escaping = if (d.is_async) false else try escape_p2.analyzeNonEscapingClosureFrame(self.allocator, d.body.items, d.params.items, global_vars, &self.gen_funcs, &frame_deinits);
        if (frame_non_escaping) {
            try self.emitIndent();
            try self.emit("defer {{ ", .{});
            var fdit = frame_deinits.keyIterator();
            while (fdit.next()) |fk| {
                const clean = try closure.sanitizeField(self.allocator, fk.*);
                defer self.allocator.free(clean);
                try self.emit("if (comptime @hasDecl(Dynamic, \"deinit\")) _frame_{d}_{d}._v_{s}.deinit(); ", .{ self.current_frame_uid, opened_fid, clean });
            }
            try self.emit("_sundapy_arena.alloc.destroy(_frame_{d}_{d}); }}\n", .{ self.current_frame_uid, opened_fid });
        }
    } else if (!d.is_async) {
        for (d.params.items, 0..) |p, idx| {
            const is_shadow = isParamShadow(self, global_vars, d.name, p.name) or (!has_varargs and local_analysis.isParamMutated(&local_info, p.name));
            if (has_varargs) {
                const v_ident = if (is_shadow) try std.fmt.allocPrint(self.allocator, "__sundapy_v_{s}", .{p.name}) else try self.escapeKeyword(p.name);
                try self.emitIndent();
                try self.emit("var {s} = {s}; _ = &{s};\n", .{ v_ident, vp_tmps.items[idx], v_ident });
                if (is_shadow) {
                    try saved_aliases.append(self.allocator, .{ .name = p.name, .old = self.scoped_aliases.get(p.name), .owned = v_ident });
                    try self.scoped_aliases.put(p.name, v_ident);
                } else self.allocator.free(v_ident);
                continue;
            }
            if (is_shadow) {
                const p_src = try std.fmt.allocPrint(self.allocator, "__sundapy_p_{s}", .{p.name});
                defer self.allocator.free(p_src);
                const v_ident = try std.fmt.allocPrint(self.allocator, "__sundapy_v_{s}", .{p.name});
                try self.emitIndent();
                try self.emit("var {s} = {s}; _ = &{s};\n", .{ v_ident, p_src, v_ident });
                try saved_aliases.append(self.allocator, .{ .name = p.name, .old = self.scoped_aliases.get(p.name), .owned = v_ident });
                try self.scoped_aliases.put(p.name, v_ident);
            } else {
                try check_params.append(self.allocator, try self.escapeKeyword(p.name));
            }
        }
    }
    defer if (opened_frame) { _ = self.closure_frames.pop(); };

    var declared_vars = std.StringHashMap(bool).init(self.allocator);
    defer declared_vars.deinit();

    var top_level_assigned = std.StringHashMap(bool).init(self.allocator);
    defer top_level_assigned.deinit();
    var inner_assigned = std.StringHashMap(bool).init(self.allocator);
    defer inner_assigned.deinit();
    for (d.body.items) |stmt| {
        if (stmt.* == .assign) {
            try top_level_assigned.put(stmt.assign.target, true);
        } else if (stmt.* == .tuple_assign or stmt.* == .chained_assign) {
            const targets = if (stmt.* == .tuple_assign) stmt.tuple_assign.targets.items else stmt.chained_assign.targets.items;
            for (targets) |tgt| try collectTargetVars(tgt, &top_level_assigned);
        } else switch (stmt.*) {
            .if_stmt, .while_stmt, .for_stmt, .try_stmt, .with_stmt, .match_stmt => try collectVars(stmt, &inner_assigned),
            else => {},
        }
    }

    var fn_dyn = std.StringHashMap(bool).init(self.allocator);
    defer fn_dyn.deinit();
    const orig_fdv = self.fn_dyn_vars;
    self.fn_dyn_vars = &fn_dyn;
    defer self.fn_dyn_vars = orig_fdv;

    var var_it = all_vars.keyIterator();
    while (var_it.next()) |v_ptr| {
        const v = v_ptr.*;
        if (self.scoped_aliases.contains(v)) continue;
        const is_shadow = !self.is_strict and (isParamShadow(self, global_vars, d.name, v) or @import("../driver_helper.zig").isModuleBuiltinVar(v) or @import("../driver_helper.zig").isModuleBuiltinConstant(v));
        if (is_shadow) {
            try declared_vars.put(v, true);
            try fn_dyn.put(v, true);
            const v_ident = try std.fmt.allocPrint(self.allocator, "__sundapy_v_{s}", .{v});
            try saved_aliases.append(self.allocator, .{ .name = v, .old = self.scoped_aliases.get(v), .owned = v_ident });
            try self.scoped_aliases.put(v, v_ident);
            try self.emitIndent();
            try self.emit("var {s}: Dynamic = undefined; _ = &{s};\n", .{ v_ident, v_ident });
            continue;
        }
        if (self.is_strict or global_vars.contains(v)) continue;
        if (top_level_assigned.contains(v) and !inner_assigned.contains(v)) continue;
        if (!declared_vars.contains(v)) {
            if (self.escape_analyzer.variables.getPtr(v)) |v_info| v_info.is_primitive = false;
            try declared_vars.put(v, true);
            try fn_dyn.put(v, true);
            const esc_v = try self.escapeKeyword(v);
            defer self.allocator.free(esc_v);
            try self.emitIndent();
            try self.emit("var {s}: Dynamic = undefined; _ = &{s};\n", .{ esc_v, esc_v });
        }
    }

    var async_has_yield = false;
    if (d.is_async) {
        for (d.body.items) |body_stmt| {
            if (@import("../analysis/analysis.zig").hasYield(body_stmt)) { async_has_yield = true; break; }
        }
    }
    const orig_has_yield = self.current_func_has_yield;
    self.current_func_has_yield = async_has_yield;
    defer self.current_func_has_yield = orig_has_yield;

    if (!self.is_strict and async_has_yield) {
        try self.emitIndent();
        try self.emit("var _yield_list = dynamic.Dynamic.initList(std.ArrayList(Dynamic).empty); var _has_yielded = false; _ = &_yield_list; _ = &_has_yielded;\n", .{});
    }

    var it = global_vars.iterator();
    while (it.next()) |entry| try declared_vars.put(entry.key_ptr.*, true);
    for (d.params.items) |p| try declared_vars.put(p.name, true);

    var deinit_cands = std.StringHashMap(bool).init(self.allocator);
    defer deinit_cands.deinit();
    if (!self.is_strict and !d.is_async and !opened_frame) {
        try escape_p2.analyzeFunctionDeinitCandidates(self.allocator, d.body.items, d.params.items, global_vars, &self.scoped_aliases, &self.gen_funcs, &deinit_cands);
    }
    const orig_deinit = self.local_deinit_vars;
    self.local_deinit_vars = if (deinit_cands.count() > 0) &deinit_cands else null;
    defer self.local_deinit_vars = orig_deinit;

    var local_strict_types = std.StringHashMap([]const u8).init(self.allocator);
    defer local_strict_types.deinit();
    if (self.is_strict) {
        for (d.params.items) |p| {
            if (p.type_ann) |ta| {
                const clean = std.mem.trim(u8, ta, " \t");
                var is_tp = false;
                for (generic_specs) |gs| if (std.mem.eql(u8, gs.name, clean)) { is_tp = true; break; };
                if (!is_tp) try local_strict_types.put(p.name, clean);
            }
        }
    }
    const orig_slt = self.strict_local_types;
    self.strict_local_types = if (self.is_strict) &local_strict_types else null;
    defer self.strict_local_types = orig_slt;

    if (self.local_deinit_vars) |ldv| {
        var dit = ldv.keyIterator();
        while (dit.next()) |k| if (local_info.getPtr(k.*)) |vp| { vp.has_mutating_use = true; };
    }
    const orig_fli = self.fn_local_info;
    self.fn_local_info = &local_info;
    defer self.fn_local_info = orig_fli;

    const orig_dlc = self.destroy_local_closures;
    self.destroy_local_closures = frame_non_escaping;
    defer self.destroy_local_closures = orig_dlc;
    for (d.body.items) |body_stmt| try self.transpileStmt(body_stmt, &declared_vars, strict_funcs);
    if (check_params.items.len > 0) {
        try local_analysis.insertUnusedParamDiscards(self.allocator, &self.out, param_discard_pos, self.indent_level, check_params.items);
    }

    const last_is_term = d.body.items.len > 0 and (d.body.items[d.body.items.len - 1].* == .return_stmt or d.body.items[d.body.items.len - 1].* == .raise_stmt);
    if ((!self.is_strict or d.return_type == null) and !last_is_term) {
        try self.emitIndent();
        if (!self.is_strict) {
            if (async_has_yield) try self.emit("if (_has_yielded) return _yield_list else return Dynamic{{ .value = .none_type }};\n", .{}) else try self.emit("return Dynamic{{ .value = .none_type }};\n", .{});
        } else {
            try self.emit("return;\n", .{});
        }
    }

    self.indent_level -= 1;
    try self.emit("}}\n\n", .{});
    if (self.uses_annotations) try @import("stmt_annotations.zig").emitFuncAnnotations(self, d);
}
