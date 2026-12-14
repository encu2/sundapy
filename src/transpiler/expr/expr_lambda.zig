const std = @import("std");
const Transpiler = @import("../transpiler.zig").Transpiler;
const helper = @import("../driver_helper.zig");
const closure = @import("../stmt/stmt_closure.zig");

fn emitLambdaParams(
    self: *Transpiler,
    l: anytype,
    lid: usize,
    use_slice_args: bool,
    use_kw_param: bool,
    inner_has_nested: bool,
    saved_aliases: *std.ArrayList(closure.SavedAlias),
) !bool {
    var frame_fields: std.ArrayList(closure.FrameField) = .empty;
    defer frame_fields.deinit(self.allocator);
    var owned_tmps: std.ArrayList([]const u8) = .empty;
    defer {
        for (owned_tmps.items) |s| self.allocator.free(s);
        owned_tmps.deinit(self.allocator);
    }

    for (l.params.items, 0..) |p, idx| {
        const p_var = try std.fmt.allocPrint(self.allocator, "__lam_v_{d}_{d}", .{ lid, idx });
        if (use_slice_args) {
            if (p.is_vararg) {
                try self.emit("            const {s} = Dynamic.initTuple(_sundapy_arena.alloc, if (__lam_args_{d}.len > {d}) __lam_args_{d}[{d}..] else &[_]Dynamic{{}});\n", .{ p_var, lid, idx, lid, idx });
            } else if (p.is_varkw) {
                if (use_kw_param) {
                    try self.emit("            const {s} = if (__lam_kwargs_{d}) |kw| kw else Dynamic.initDict(_sundapy_arena.alloc);\n", .{ p_var, lid });
                } else {
                    try self.emit("            const {s} = if (_rt._sundapy_kw_arg) |kw| blk_kw: {{ _rt._sundapy_kw_arg = null; break :blk_kw kw; }} else Dynamic.initDict(_sundapy_arena.alloc);\n", .{p_var});
                }
            } else {
                try self.emit("            const {s} = if ({d} < __lam_args_{d}.len) __lam_args_{d}[{d}] else ", .{ p_var, idx, lid, lid, idx });
                if (p.default_value) |dv| try self.transpileExpr(dv) else try self.emit("Dynamic.initNone()", .{});
                try self.emit(";\n", .{});
            }
        } else {
            try self.emit("            const {s} = __lam_p_{d}_{d};\n", .{ p_var, lid, idx });
        }
        try self.emit("            _ = &{s};\n", .{p_var});
        if (inner_has_nested and !self.is_strict) {
            try owned_tmps.append(self.allocator, p_var);
            try frame_fields.append(self.allocator, .{ .name = p.name, .init_expr = p_var });
        } else {
            try saved_aliases.append(self.allocator, .{ .name = p.name, .old = self.scoped_aliases.get(p.name), .owned = p_var });
            try self.scoped_aliases.put(p.name, p_var);
        }
    }
    if (inner_has_nested and !self.is_strict and frame_fields.items.len > 0) {
        const orig_ind = self.indent_level;
        self.indent_level = 3;
        _ = try closure.openClosureFrame(self, frame_fields.items, saved_aliases);
        self.indent_level = orig_ind;
        return true;
    }
    return false;
}

fn lambdaCapturesFrame(self: *const Transpiler, l: anytype) bool {
    if (self.closure_frames.items.len == 0) return false;
    var used = std.StringHashMap(bool).init(self.allocator);
    defer used.deinit();
    @import("../driver_imports.zig").scanUsedIdentifiers(l.body, &used) catch return true;
    for (l.params.items) |p| _ = used.remove(p.name);
    var it = used.keyIterator();
    while (it.next()) |k| {
        if (self.scoped_aliases.get(k.*)) |al| {
            if (std.mem.startsWith(u8, al, "_frame_")) return true;
        }
    }
    return false;
}

pub fn transpileLambda(self: *Transpiler, l: anytype) anyerror!void {
    self.label_counter += 1;
    const lid = self.label_counter;
    const inner_has_nested = @import("../stmt/stmt_def_vars.zig").hasNestedClosures(l.body);
    const has_env = self.closure_frames.items.len > 0 and (inner_has_nested or lambdaCapturesFrame(self, l));
    const top_fid: usize = if (has_env) self.closure_frames.items[self.closure_frames.items.len - 1] else 0;
    var has_vararg_or_varkw = false;
    var has_varkw = false;
    for (l.params.items) |p| {
        if (p.is_vararg or p.is_varkw) has_vararg_or_varkw = true;
        if (p.is_varkw) has_varkw = true;
    }

    var saved_aliases: std.ArrayList(closure.SavedAlias) = .empty;
    defer closure.restoreAliases(self, &saved_aliases);

    const orig_td = self.try_depth;
    const orig_id = self.in_defer;
    const orig_uid = self.current_frame_uid;
    defer self.current_frame_uid = orig_uid;

    if (has_env) {
        try helper.emitPropagateOpen(self);
        try self.emit("(blk_{d}: {{\n", .{lid});
        try self.emit("    const __sundapy_lam_{d} = struct {{\n", .{lid});
        try self.emit("        _env: *_ClFrame_{d},\n", .{top_fid});
        try self.emit("        pub fn __call__(__lam_self_{d}: *@This(), __lam_args_{d}: []const Dynamic) anyerror!Dynamic {{\n", .{ lid, lid });
        if (l.params.items.len == 0) try self.emit("            _ = __lam_args_{d};\n", .{lid});
        self.try_depth = 0;
        self.in_defer = false;
        const orig_ind = self.indent_level;
        self.indent_level = 3;
        var eb: [48]u8 = undefined;
        try closure.emitFrameUnpack(self, try std.fmt.bufPrint(&eb, "__lam_self_{d}._env", .{lid}), lid);
        self.indent_level = orig_ind;
        _ = try closure.remapFrameAliases(self, lid, &saved_aliases);
        const opened = try emitLambdaParams(self, l, lid, true, false, inner_has_nested, &saved_aliases);
        defer if (opened) { _ = self.closure_frames.pop(); };
        try self.emit("            return Dynamic.fromAny(", .{});
        try self.transpileExpr(l.body);
        try self.emit(");\n", .{});
        self.try_depth = orig_td;
        self.in_defer = orig_id;
        try self.emit("        }}\n", .{});
        try self.emit("    }};\n", .{});
        try self.emit("    const __lam_obj_{d} = _sundapy_arena.alloc.create(__sundapy_lam_{d}) catch |_e| break :blk_{d} @as(anyerror!Dynamic, _e);\n", .{ lid, lid, lid });
        try self.emit("    __lam_obj_{d}.* = .{{ ._env = _frame_{d}_{d} }};\n", .{ lid, orig_uid, top_fid });
        try self.emit("    break :blk_{d} @as(anyerror!Dynamic, Dynamic.fromAny(__lam_obj_{d}));\n", .{ lid, lid });
        try self.emit("}})", .{});
        try helper.emitPropagateClose(self);
        return;
    }

    self.try_depth = 0;
    self.in_defer = false;
    self.current_frame_uid = lid;
    try self.emit("(blk_{d}: {{\n", .{lid});
    try self.emit("    const __sundapy_lam_{d} = struct {{\n", .{lid});
    if (has_vararg_or_varkw or l.params.items.len > 4) {
        try self.emit("        pub fn call(__lam_alloc_{d}: std.mem.Allocator, __lam_args_{d}: []const Dynamic, __lam_kwargs_{d}: ?Dynamic) anyerror!Dynamic {{\n", .{ lid, lid, lid });
        if (l.params.items.len == 0) {
            try self.emit("            _ = __lam_alloc_{d}; _ = __lam_args_{d}; _ = __lam_kwargs_{d};\n", .{ lid, lid, lid });
        } else if (!has_varkw) {
            try self.emit("            _ = __lam_alloc_{d}; _ = __lam_kwargs_{d};\n", .{ lid, lid });
        } else {
            try self.emit("            _ = __lam_alloc_{d};\n", .{lid});
        }
        const opened = try emitLambdaParams(self, l, lid, true, true, inner_has_nested, &saved_aliases);
        defer if (opened) { _ = self.closure_frames.pop(); };
        try self.emit("            return Dynamic.fromAny(", .{});
        try self.transpileExpr(l.body);
        try self.emit(");\n        }}\n    }};\n", .{});
        try self.emit("    break :blk_{d} Dynamic{{ .value = .{{ .func_type_slice = __sundapy_lam_{d}.call }} }};\n}})", .{ lid, lid });
    } else {
        try self.emit("        pub fn call(", .{});
        for (l.params.items, 0..) |_, idx| {
            try self.emit("__lam_p_{d}_{d}: Dynamic", .{ lid, idx });
            if (idx < l.params.items.len - 1) try self.emit(", ", .{});
        }
        try self.emit(") anyerror!Dynamic {{\n", .{});
        const opened = try emitLambdaParams(self, l, lid, false, false, inner_has_nested, &saved_aliases);
        defer if (opened) { _ = self.closure_frames.pop(); };
        try self.emit("            return Dynamic.fromAny(", .{});
        try self.transpileExpr(l.body);
        try self.emit(");\n        }}\n    }};\n", .{});
        try self.emit("    break :blk_{d} dynamic.toDynamicFunc(__sundapy_lam_{d}.call);\n}})", .{ lid, lid });
    }
    self.try_depth = orig_td;
    self.in_defer = orig_id;
}
