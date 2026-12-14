const std = @import("std");
const ast = @import("../../core/ast.zig");
const Transpiler = @import("../transpiler.zig").Transpiler;
const helper = @import("../driver_helper.zig");

pub const SavedAlias = struct {
    name: []const u8,
    old: ?[]const u8,
    owned: []const u8,
};

pub const FrameField = struct {
    name: []const u8,
    init_expr: ?[]const u8 = null,
};

pub fn restoreAliases(self: *Transpiler, saved: *std.ArrayList(SavedAlias)) void {
    var i = saved.items.len;
    while (i > 0) {
        i -= 1;
        const sa = saved.items[i];
        if (sa.old) |old_alias| { self.scoped_aliases.put(sa.name, old_alias) catch {}; } else _ = self.scoped_aliases.remove(sa.name);
        self.allocator.free(sa.owned);
    }
    saved.deinit(self.allocator);
}

/// Emits a compact, recursion- and thread-safe capture frame struct `_ClFrame_{fid}` on `_sundapy_arena.alloc`
/// and maps every captured variable name to `_frame_{fid}._v_{name}` via `scoped_aliases`.
pub fn openClosureFrame(
    self: *Transpiler,
    fields: []const FrameField,
    saved: *std.ArrayList(SavedAlias),
) !usize {
    self.label_counter += 1;
    const fid = self.label_counter;
    const parent_fid: ?usize = if (self.closure_frames.items.len > 0)
        self.closure_frames.items[self.closure_frames.items.len - 1]
    else
        null;

    try self.emitIndent();
    try self.emit("const _ClFrame_{d} = struct {{\n", .{fid});
    self.indent_level += 1;
    if (parent_fid) |pf| {
        try self.emitIndent();
        try self.emit("_parent: *_ClFrame_{d},\n", .{pf});
    }
    for (fields) |f| {
        const clean = try sanitizeField(self.allocator, f.name);
        defer self.allocator.free(clean);
        try self.emitIndent();
        try self.emit("_v_{s}: Dynamic = Dynamic.initNone(),\n", .{clean});
    }
    self.indent_level -= 1;
    try self.emitIndent();
    try self.emit("}};\n", .{});

    const uid = self.current_frame_uid;
    try self.emitIndent();
    try self.emit("const _frame_{d}_{d} = ", .{ uid, fid });
    try helper.emitPropagateOpen(self);
    try self.emit("_sundapy_arena.alloc.create(_ClFrame_{d})", .{fid});
    try helper.emitPropagateClose(self);
    try self.emit(";\n", .{});

    try self.emitIndent();
    try self.emit("_frame_{d}_{d}.* = .{{", .{ uid, fid });
    var first = true;
    if (parent_fid) |pf| {
        try self.emit(" ._parent = _frame_{d}_{d}", .{ uid, pf });
        first = false;
    }
    for (fields) |f| {
        if (f.init_expr) |ie| {
            const clean = try sanitizeField(self.allocator, f.name);
            defer self.allocator.free(clean);
            if (!first) try self.emit(",", .{});
            first = false;
            try self.emit(" ._v_{s} = {s}", .{ clean, ie });
        }
    }
    try self.emit(" }};\n", .{});
    try self.emitIndent();
    try self.emit("_ = &_frame_{d}_{d};\n", .{ uid, fid });

    for (fields) |f| {
        const clean = try sanitizeField(self.allocator, f.name);
        defer self.allocator.free(clean);
        const alias = try std.fmt.allocPrint(self.allocator, "_frame_{d}_{d}._v_{s}", .{ uid, fid, clean });
        try saved.append(self.allocator, .{ .name = f.name, .old = self.scoped_aliases.get(f.name), .owned = alias });
        try self.scoped_aliases.put(f.name, alias);
    }

    try self.closure_frames.append(self.allocator, fid);
    return fid;
}

pub fn remapFrameAliases(self: *Transpiler, new_uid: usize, saved: *std.ArrayList(SavedAlias)) !usize {
    const prev_uid = self.current_frame_uid;
    self.current_frame_uid = new_uid;
    if (self.closure_frames.items.len == 0) return prev_uid;
    var old_pre_buf: [48]u8 = undefined;
    const old_pre = try std.fmt.bufPrint(&old_pre_buf, "_frame_{d}_", .{prev_uid});
    var keys: std.ArrayList([]const u8) = .empty;
    defer keys.deinit(self.allocator);
    var it = self.scoped_aliases.iterator();
    while (it.next()) |e| if (std.mem.startsWith(u8, e.value_ptr.*, old_pre)) try keys.append(self.allocator, e.key_ptr.*);
    for (keys.items) |k| {
        const old_val = self.scoped_aliases.get(k).?;
        const new_val = try std.fmt.allocPrint(self.allocator, "_frame_{d}_{s}", .{ new_uid, old_val[old_pre.len..] });
        try saved.append(self.allocator, .{ .name = k, .old = old_val, .owned = new_val });
        try self.scoped_aliases.put(k, new_val);
    }
    return prev_uid;
}

pub fn emitFrameUnpack(self: *Transpiler, env_expr: []const u8, uid: usize) !void {
    if (self.closure_frames.items.len == 0) return;
    var idx = self.closure_frames.items.len;
    var first = true;
    var prev_fid: usize = 0;
    while (idx > 0) {
        idx -= 1;
        const fid = self.closure_frames.items[idx];
        try self.emitIndent();
        if (first) {
            try self.emit("const _frame_{d}_{d} = {s}; _ = &_frame_{d}_{d};\n", .{ uid, fid, env_expr, uid, fid });
            first = false;
        } else {
            try self.emit("const _frame_{d}_{d} = _frame_{d}_{d}._parent; _ = &_frame_{d}_{d};\n", .{ uid, fid, uid, prev_fid, uid, fid });
        }
        prev_fid = fid;
    }
}

pub fn sanitizeField(allocator: std.mem.Allocator, name: []const u8) ![]u8 {
    const out = try allocator.dupe(u8, name);
    for (out) |*c| {
        if (!(std.ascii.isAlphanumeric(c.*) or c.* == '_')) c.* = '_';
    }
    return out;
}

pub fn emitParamBinding(self: *Transpiler, lid: usize, idx: usize, p: ast.Param, target_var: []const u8) !void {
    try self.emitIndent();
    if (p.is_vararg) {
        try self.emit("var {s} = Dynamic.initTuple(_sundapy_arena.alloc, if (_cl_args_{d}.len > {d}) _cl_args_{d}[{d}..] else &[_]Dynamic{{}}); _ = &{s};\n", .{ target_var, lid, idx, lid, idx, target_var });
    } else if (p.is_varkw) {
        try self.emit("var {s} = if (_rt._sundapy_kw_arg) |kw| blk_kw: {{ _rt._sundapy_kw_arg = null; break :blk_kw kw; }} else Dynamic.initDict(_sundapy_arena.alloc); _ = &{s};\n", .{ target_var, target_var });
    } else if (p.default_value) |dv| {
        try self.emit("var {s} = if ({d} < _cl_args_{d}.len) _cl_args_{d}[{d}] else ", .{ target_var, idx, lid, lid, idx });
        try self.transpileExpr(dv);
        try self.emit("; _ = &{s};\n", .{target_var});
    } else {
        try self.emit("var {s} = if ({d} < _cl_args_{d}.len) _cl_args_{d}[{d}] else Dynamic.initNone(); _ = &{s};\n", .{ target_var, idx, lid, lid, idx, target_var });
    }
}

pub fn transpileNestedDef(
    self: *Transpiler,
    d: anytype,
    declared_vars: *std.StringHashMap(bool),
    strict_funcs: *std.StringHashMap(bool),
) anyerror!void {
    if (d.is_async) return @import("stmt_closure_async.zig").transpileNestedAsyncDef(self, d, declared_vars, strict_funcs);
    self.label_counter += 1;
    const lid = self.label_counter;
    const esc_name = try self.escapeKeyword(d.name);
    defer self.allocator.free(esc_name);
    const has_env = self.closure_frames.items.len > 0;
    const top_fid: usize = if (has_env) self.closure_frames.items[self.closure_frames.items.len - 1] else 0;

    try self.emit("const __sundapy_closure_{d}_{s} = struct {{\n", .{ lid, esc_name });
    self.indent_level += 1;
    if (has_env) {
        try self.emitIndent();
        try self.emit("_env: *_ClFrame_{d},\n", .{top_fid});
    }
    try self.emitIndent();
    if (has_env) {
        try self.emit("pub fn __call__(_cl_self_{d}: *@This(), _cl_args_{d}: []const Dynamic) anyerror!Dynamic {{\n", .{ lid, lid });
    } else {
        try self.emit("pub fn call(_cl_alloc_{d}: std.mem.Allocator, _cl_args_{d}: []const Dynamic, _cl_kw_{d}: ?Dynamic) anyerror!Dynamic {{\n", .{ lid, lid, lid });
    }
    self.indent_level += 1;
    var env_saved: std.ArrayList(SavedAlias) = .empty;
    var prev_uid = self.current_frame_uid;
    if (!has_env) {
        try self.emitIndent();
        if (d.params.items.len == 0) try self.emit("_ = _cl_alloc_{d}; _ = _cl_kw_{d}; _ = _cl_args_{d};\n", .{ lid, lid, lid }) else try self.emit("_ = _cl_alloc_{d}; _ = _cl_kw_{d};\n", .{ lid, lid });
    } else {
        if (d.params.items.len == 0) { try self.emitIndent(); try self.emit("_ = _cl_args_{d};\n", .{lid}); }
        var eb: [48]u8 = undefined;
        try emitFrameUnpack(self, try std.fmt.bufPrint(&eb, "_cl_self_{d}._env", .{lid}), lid);
        prev_uid = try remapFrameAliases(self, lid, &env_saved);
    }
    errdefer { self.current_frame_uid = prev_uid; restoreAliases(self, &env_saved); }

    const nested_has_yield = !d.is_async and @import("stmt_gen.zig").bodyHasYield(d.body.items);
    const orig_func_has_yield = self.current_func_has_yield;
    const orig_td = self.try_depth;
    const orig_id = self.in_defer;
    self.current_func_has_yield = nested_has_yield;
    self.try_depth = 0;
    self.in_defer = false;
    defer { self.current_func_has_yield = orig_func_has_yield; self.try_depth = orig_td; self.in_defer = orig_id; }

    if (nested_has_yield) {
        var p_srcs: std.ArrayList([]const u8) = .empty;
        defer { for (p_srcs.items) |s| self.allocator.free(s); p_srcs.deinit(self.allocator); }
        for (d.params.items, 0..) |p, idx| {
            const p_tmp = try std.fmt.allocPrint(self.allocator, "__cl_p_{d}_{d}", .{ lid, idx });
            try emitParamBinding(self, lid, idx, p, p_tmp);
            try p_srcs.append(self.allocator, p_tmp);
        }
        try @import("stmt_gen.zig").transpileGenDefBody(self, d, self.module_globals, strict_funcs, false, false, lid, p_srcs.items);
    } else {
        var saved_aliases: std.ArrayList(SavedAlias) = .empty;
        defer restoreAliases(self, &saved_aliases);

        var nested_declared = std.StringHashMap(bool).init(self.allocator);
        defer nested_declared.deinit();
        var nested_all_vars = std.StringHashMap(bool).init(self.allocator);
        defer nested_all_vars.deinit();
        for (d.body.items) |b_stmt| try @import("stmt_def.zig").collectVars(b_stmt, &nested_all_vars);
    for (d.body.items) |b_stmt| {
        if (b_stmt.* == .nonlocal_decl) {
            var it = std.mem.splitScalar(u8, b_stmt.nonlocal_decl.name, ',');
            while (it.next()) |part| {
                const cn = std.mem.trim(u8, part, " \t\r\n");
                if (cn.len > 0) { try nested_declared.put(cn, true); _ = nested_all_vars.remove(cn); }
            }
        }
    }
    var inner_has_nested = false;
    for (d.body.items) |b_stmt| if (@import("stmt_def_vars.zig").hasNestedClosures(b_stmt)) { inner_has_nested = true; break; };

        var opened_frame = false;
        if (inner_has_nested and !self.is_strict) {
            var p_tmps: std.ArrayList([]const u8) = .empty;
            defer { for (p_tmps.items) |s| self.allocator.free(s); p_tmps.deinit(self.allocator); }
            var frame_fields: std.ArrayList(FrameField) = .empty;
            defer frame_fields.deinit(self.allocator);
            var seen_f = std.StringHashMap(bool).init(self.allocator);
            defer seen_f.deinit();

            for (d.params.items, 0..) |p, idx| {
                const p_tmp = try std.fmt.allocPrint(self.allocator, "__cl_p_{d}_{d}", .{ lid, idx });
                try p_tmps.append(self.allocator, p_tmp);
                try emitParamBinding(self, lid, idx, p, p_tmp);
                try frame_fields.append(self.allocator, .{ .name = p.name, .init_expr = p_tmp });
                try seen_f.put(p.name, true);
                try nested_declared.put(p.name, true);
            }
            for (d.body.items) |b_stmt| {
                if (b_stmt.* == .def_stmt and !seen_f.contains(b_stmt.def_stmt.name)) {
                    try frame_fields.append(self.allocator, .{ .name = b_stmt.def_stmt.name });
                    try seen_f.put(b_stmt.def_stmt.name, true);
                }
            }
            var n_it = nested_all_vars.keyIterator();
            while (n_it.next()) |k| {
                if (seen_f.contains(k.*) or self.scoped_aliases.contains(k.*)) continue;
                try frame_fields.append(self.allocator, .{ .name = k.* });
                try seen_f.put(k.*, true);
            }
            _ = try openClosureFrame(self, frame_fields.items, &saved_aliases);
            opened_frame = true;
        } else {
            for (d.params.items, 0..) |p, idx| {
                const p_tmp = try std.fmt.allocPrint(self.allocator, "__cl_p_{d}_{d}", .{ lid, idx });
                try emitParamBinding(self, lid, idx, p, p_tmp);
                try saved_aliases.append(self.allocator, .{ .name = p.name, .old = self.scoped_aliases.get(p.name), .owned = p_tmp });
                try self.scoped_aliases.put(p.name, p_tmp);
                try nested_declared.put(p.name, true);
            }
            try hoistNestedLocals(self, d, &nested_all_vars, &nested_declared, &saved_aliases);
        }
        defer if (opened_frame) { _ = self.closure_frames.pop(); };

        var n_deinit = std.StringHashMap(bool).init(self.allocator);
        defer n_deinit.deinit();
        if (!self.is_strict and !d.is_async and !opened_frame) {
            if (self.module_globals) |mg| try @import("../analysis/escape_pass2.zig").analyzeFunctionDeinitCandidates(self.allocator, d.body.items, d.params.items, mg, &self.scoped_aliases, &self.gen_funcs, &n_deinit);
        }
        const orig_ld = self.local_deinit_vars;
        const orig_dlc = self.destroy_local_closures;
        self.local_deinit_vars = if (n_deinit.count() > 0) &n_deinit else null;
        self.destroy_local_closures = false;
        defer { self.local_deinit_vars = orig_ld; self.destroy_local_closures = orig_dlc; }
        for (d.body.items) |b_stmt| try self.transpileStmt(b_stmt, &nested_declared, strict_funcs);
        const last_is_ret = d.body.items.len > 0 and d.body.items[d.body.items.len - 1].* == .return_stmt;
        if (!last_is_ret) {
            try self.emitIndent();
            try self.emit("return Dynamic.initNone();\n", .{});
        }
    }

    self.current_frame_uid = prev_uid;
    restoreAliases(self, &env_saved);
    self.indent_level -= 1; try self.emitIndent(); try self.emit("}}\n", .{});
    self.indent_level -= 1; try self.emitIndent(); try self.emit("}};\n", .{});
    try bindClosureObject(self, d, lid, esc_name, has_env, top_fid, declared_vars);
}

pub fn hoistNestedLocals(
    self: *Transpiler,
    d: anytype,
    nested_all_vars: *std.StringHashMap(bool),
    nested_declared: *std.StringHashMap(bool),
    saved_aliases: *std.ArrayList(SavedAlias),
) !void {
    var top_as = std.StringHashMap(bool).init(self.allocator);
    defer top_as.deinit();
    var inner_as = std.StringHashMap(bool).init(self.allocator);
    defer inner_as.deinit();
    for (d.body.items) |b_stmt| {
        if (b_stmt.* == .assign) {
            try top_as.put(b_stmt.assign.target, true);
        } else if (b_stmt.* == .tuple_assign or b_stmt.* == .chained_assign) {
            const targets = if (b_stmt.* == .tuple_assign) b_stmt.tuple_assign.targets.items else b_stmt.chained_assign.targets.items;
            for (targets) |tgt| try @import("stmt_def.zig").collectTargetVars(tgt, &top_as);
        } else switch (b_stmt.*) {
            .if_stmt, .while_stmt, .for_stmt, .try_stmt, .with_stmt, .match_stmt => try @import("stmt_def.zig").collectVars(b_stmt, &inner_as),
            else => {},
        }
    }
    var n_it = nested_all_vars.keyIterator();
    while (n_it.next()) |k| {
        if (self.scoped_aliases.contains(k.*)) continue;
        const is_shadow = (self.module_globals != null and self.module_globals.?.contains(k.*)) or std.mem.eql(u8, k.*, d.name);
        if (is_shadow) {
            try nested_declared.put(k.*, true);
            const var_name = try std.fmt.allocPrint(self.allocator, "__sundapy_v_{s}", .{k.*});
            try saved_aliases.append(self.allocator, .{ .name = k.*, .old = self.scoped_aliases.get(k.*), .owned = var_name });
            try self.scoped_aliases.put(k.*, var_name);
            try self.emitIndent();
            try self.emit("var {s}: Dynamic = undefined; _ = &{s};\n", .{ var_name, var_name });
        } else if (!nested_declared.contains(k.*) and (!top_as.contains(k.*) or inner_as.contains(k.*))) {
            if (self.escape_analyzer.variables.getPtr(k.*)) |v_info| v_info.is_primitive = false;
            try nested_declared.put(k.*, true);
            const esc_k = try self.escapeKeyword(k.*);
            defer self.allocator.free(esc_k);
            try self.emitIndent();
            try self.emit("var {s}: Dynamic = undefined; _ = &{s};\n", .{ esc_k, esc_k });
        }
    }
}

pub fn bindClosureObject(
    self: *Transpiler,
    d: anytype,
    lid: usize,
    esc_name: []const u8,
    has_env: bool,
    top_fid: usize,
    declared_vars: *std.StringHashMap(bool),
) !void {
    if (has_env) {
        try self.emitIndent();
        try self.emit("const _cl_obj_{d} = ", .{lid});
        try helper.emitPropagateOpen(self);
        try self.emit("_sundapy_arena.alloc.create(__sundapy_closure_{d}_{s})", .{ lid, esc_name });
        try helper.emitPropagateClose(self);
        try self.emit(";\n", .{});
        try self.emitIndent();
        try self.emit("_cl_obj_{d}.* = .{{ ._env = _frame_{d}_{d} }};\n", .{ lid, self.current_frame_uid, top_fid });
        if (self.destroy_local_closures) { try self.emitIndent(); try self.emit("defer _sundapy_arena.alloc.destroy(_cl_obj_{d});\n", .{lid}); }
    }
    const init_val = if (has_env)
        try std.fmt.allocPrint(self.allocator, "Dynamic.fromAny(_cl_obj_{d})", .{lid})
    else
        try std.fmt.allocPrint(self.allocator, "Dynamic{{ .value = .{{ .func_type_slice = __sundapy_closure_{d}_{s}.call }} }}", .{ lid, esc_name });
    defer self.allocator.free(init_val);

    try self.emitIndent();
    const is_mg = if (self.module_globals) |mg| mg.contains(d.name) else false;
    if (self.scoped_aliases.get(d.name)) |slot| {
        try self.emit("{s} = {s};\n", .{ slot, init_val });
    } else if (is_mg or declared_vars.contains(d.name)) {
        try self.emit("{s} = {s};\n", .{ esc_name, init_val });
    } else {
        try declared_vars.put(d.name, true);
        try self.emit("var {s} = {s}; _ = &{s};\n", .{ esc_name, init_val, esc_name });
    }
    for (d.decorators.items) |dec| {
        const tv = self.scoped_aliases.get(d.name) orelse esc_name;
        self.label_counter += 1;
        const bid = self.label_counter;
        try self.emitIndent();
        try self.emit("{s} = (blk_{d}: {{ const _dec = ", .{ tv, bid });
        try self.transpileExpr(dec);
        try self.emit("; var _dargs = [_]Dynamic{{{s}}}; break :blk_{d} _dec.builtin_call(_sundapy_arena.alloc, &_dargs, null) catch {s}; }});\n", .{ tv, bid, tv });
    }
}
