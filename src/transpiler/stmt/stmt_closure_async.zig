const std = @import("std");
const Transpiler = @import("../transpiler.zig").Transpiler;
const closure = @import("stmt_closure.zig");

pub fn transpileNestedAsyncDef(
    self: *Transpiler,
    d: anytype,
    declared_vars: *std.StringHashMap(bool),
    strict_funcs: *std.StringHashMap(bool),
) anyerror!void {
    self.label_counter += 1;
    const lid = self.label_counter;
    const esc_name = try self.escapeKeyword(d.name);
    defer self.allocator.free(esc_name);
    const has_env = self.closure_frames.items.len > 0;
    const top_fid: usize = if (has_env) self.closure_frames.items[self.closure_frames.items.len - 1] else 0;
    const asyncio_slash = try self.getModSlash("asyncio");
    defer self.allocator.free(asyncio_slash);

    try self.emit("const __sundapy_closure_{d}_{s} = struct {{\n", .{ lid, esc_name });
    self.indent_level += 1;
    if (has_env) {
        try self.emitIndent();
        try self.emit("_env: *_ClFrame_{d},\n", .{top_fid});
    }
    try self.emitIndent();
    try self.emit("pub fn _async_run(_targs_{d}: []const Dynamic) anyerror!Dynamic {{\n", .{lid});
    self.indent_level += 1;

    var env_saved: std.ArrayList(closure.SavedAlias) = .empty;
    var prev_uid = self.current_frame_uid;
    if (has_env) {
        try self.emitIndent();
        try self.emit("const _cl_self_{d}: *@This() = @ptrCast(@alignCast(_targs_{d}[0].value.zig_obj_type.ptr));\n", .{ lid, lid });
        try self.emitIndent();
        try self.emit("const _cl_args_{d}: []const Dynamic = if (_targs_{d}.len > 1) _targs_{d}[1..] else &[_]Dynamic{{}};\n", .{ lid, lid, lid });
        if (d.params.items.len == 0) {
            try self.emitIndent();
            try self.emit("_ = _cl_args_{d};\n", .{lid});
        }
        var eb: [48]u8 = undefined;
        try closure.emitFrameUnpack(self, try std.fmt.bufPrint(&eb, "_cl_self_{d}._env", .{lid}), lid);
        prev_uid = try closure.remapFrameAliases(self, lid, &env_saved);
    } else {
        try self.emitIndent();
        try self.emit("const _cl_args_{d}: []const Dynamic = _targs_{d};\n", .{ lid, lid });
        if (d.params.items.len == 0) {
            try self.emitIndent();
            try self.emit("_ = _cl_args_{d};\n", .{lid});
        }
    }
    errdefer {
        self.current_frame_uid = prev_uid;
        closure.restoreAliases(self, &env_saved);
    }

    const orig_func_has_yield = self.current_func_has_yield;
    const orig_td = self.try_depth;
    const orig_id = self.in_defer;
    self.current_func_has_yield = false;
    self.try_depth = 0;
    self.in_defer = false;
    defer {
        self.current_func_has_yield = orig_func_has_yield;
        self.try_depth = orig_td;
        self.in_defer = orig_id;
    }

    var saved_aliases: std.ArrayList(closure.SavedAlias) = .empty;
    defer closure.restoreAliases(self, &saved_aliases);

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
                if (cn.len > 0) {
                    try nested_declared.put(cn, true);
                    _ = nested_all_vars.remove(cn);
                }
            }
        }
    }

    var inner_has_nested = false;
    for (d.body.items) |b_stmt| {
        if (@import("stmt_def_vars.zig").hasNestedClosures(b_stmt)) {
            inner_has_nested = true;
            break;
        }
    }

    var opened_frame = false;
    if (inner_has_nested and !self.is_strict) {
        var p_tmps: std.ArrayList([]const u8) = .empty;
        defer {
            for (p_tmps.items) |s| self.allocator.free(s);
            p_tmps.deinit(self.allocator);
        }
        var frame_fields: std.ArrayList(closure.FrameField) = .empty;
        defer frame_fields.deinit(self.allocator);
        var seen_f = std.StringHashMap(bool).init(self.allocator);
        defer seen_f.deinit();

        for (d.params.items, 0..) |p, idx| {
            const p_tmp = try std.fmt.allocPrint(self.allocator, "__cl_p_{d}_{d}", .{ lid, idx });
            try p_tmps.append(self.allocator, p_tmp);
            try closure.emitParamBinding(self, lid, idx, p, p_tmp);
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
        _ = try closure.openClosureFrame(self, frame_fields.items, &saved_aliases);
        opened_frame = true;
    } else {
        for (d.params.items, 0..) |p, idx| {
            const p_tmp = try std.fmt.allocPrint(self.allocator, "__cl_p_{d}_{d}", .{ lid, idx });
            try closure.emitParamBinding(self, lid, idx, p, p_tmp);
            try saved_aliases.append(self.allocator, .{ .name = p.name, .old = self.scoped_aliases.get(p.name), .owned = p_tmp });
            try self.scoped_aliases.put(p.name, p_tmp);
            try nested_declared.put(p.name, true);
        }
        try closure.hoistNestedLocals(self, d, &nested_all_vars, &nested_declared, &saved_aliases);
    }
    defer if (opened_frame) {
        _ = self.closure_frames.pop();
    };

    const orig_ld = self.local_deinit_vars;
    const orig_dlc = self.destroy_local_closures;
    self.local_deinit_vars = null;
    self.destroy_local_closures = false;
    defer {
        self.local_deinit_vars = orig_ld;
        self.destroy_local_closures = orig_dlc;
    }

    for (d.body.items) |b_stmt| try self.transpileStmt(b_stmt, &nested_declared, strict_funcs);
    const last_is_ret = d.body.items.len > 0 and d.body.items[d.body.items.len - 1].* == .return_stmt;
    if (!last_is_ret) {
        try self.emitIndent();
        try self.emit("return Dynamic.initNone();\n", .{});
    }

    self.current_frame_uid = prev_uid;
    closure.restoreAliases(self, &env_saved);
    self.indent_level -= 1;
    try self.emitIndent();
    try self.emit("}}\n", .{});

    try self.emitIndent();
    if (has_env) {
        try self.emit("pub fn __call__(_cl_self_{d}: *@This(), _cl_args_{d}: []const Dynamic) anyerror!Dynamic {{\n", .{ lid, lid });
        self.indent_level += 1;
        try self.emitIndent();
        try self.emit("var _ta_{d}: std.ArrayList(Dynamic) = .empty;\n", .{lid});
        try self.emitIndent();
        try self.emit("defer _ta_{d}.deinit(_sundapy_arena.alloc);\n", .{lid});
        try self.emitIndent();
        try self.emit("try _ta_{d}.append(_sundapy_arena.alloc, Dynamic.fromAny(_cl_self_{d}));\n", .{ lid, lid });
        try self.emitIndent();
        try self.emit("try _ta_{d}.appendSlice(_sundapy_arena.alloc, _cl_args_{d});\n", .{ lid, lid });
        try self.emitIndent();
        try self.emit("return try @import(\"{s}.zig\").createTask(_async_run, _ta_{d}.items);\n", .{ asyncio_slash, lid });
        self.indent_level -= 1;
        try self.emitIndent();
        try self.emit("}}\n", .{});
    } else {
        try self.emit("pub fn call(_cl_alloc_{d}: std.mem.Allocator, _cl_args_{d}: []const Dynamic, _cl_kw_{d}: ?Dynamic) anyerror!Dynamic {{\n", .{ lid, lid, lid });
        self.indent_level += 1;
        try self.emitIndent();
        try self.emit("_ = _cl_alloc_{d}; _ = _cl_kw_{d};\n", .{ lid, lid });
        try self.emitIndent();
        try self.emit("return try @import(\"{s}.zig\").createTask(_async_run, _cl_args_{d});\n", .{ asyncio_slash, lid });
        self.indent_level -= 1;
        try self.emitIndent();
        try self.emit("}}\n", .{});
    }

    self.indent_level -= 1;
    try self.emitIndent();
    try self.emit("}};\n", .{});
    try closure.bindClosureObject(self, d, lid, esc_name, has_env, top_fid, declared_vars);
}
