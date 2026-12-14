const std = @import("std");
const ast = @import("../../core/ast.zig");
const Transpiler = @import("../transpiler.zig").Transpiler;

fn extractComptimeSmallSize(node: *ast.Node) ?usize {
    switch (node.*) {
        .integer => |s| {
            const v = std.fmt.parseInt(i64, s, 0) catch return null;
            if (v >= 0 and v <= 65536) return @intCast(v);
            return null;
        },
        .number => |n| {
            if (!std.math.isNan(n) and !std.math.isInf(n) and n >= 0.0 and n <= 65536.0 and @round(n) == n) {
                return @intFromFloat(n);
            }
            return null;
        },
        else => return null,
    }
}

fn transpilePyScopeWith(
    self: *Transpiler,
    w: anytype,
    call: anytype,
    declared_vars: *std.StringHashMap(bool),
    strict_funcs: *std.StringHashMap(bool),
) anyerror!bool {
    if (call.args.items.len != 0 or call.kwargs.items.len != 0) return error.TypeError;

    self.label_counter += 1;
    const id = self.label_counter;
    var prefix_buf = try self.allocator.alloc(u8, self.depth * 3);
    defer self.allocator.free(prefix_buf);
    for (0..self.depth) |d| @memcpy(prefix_buf[d * 3 .. d * 3 + 3], "../");

    if (!self.is_strict) {
        if (w.as_name) |name| {
            if (!std.mem.eql(u8, name, "_") and std.mem.indexOfScalar(u8, name, '.') == null and !declared_vars.contains(name) and !self.scoped_aliases.contains(name)) {
                try declared_vars.put(name, true);
                const esc_name = try self.escapeKeyword(name);
                defer self.allocator.free(esc_name);
                try self.emit("var {s}: Dynamic = Dynamic.initNone(); _ = &{s};\n", .{ esc_name, esc_name });
                try self.emitIndent();
            }
        }
    }

    try self.emit("{{\n", .{});
    self.indent_level += 1;
    try self.emitIndent();
    try self.emit("const _py_abi_mod_{d} = @import(\"{s}datatype/python_abi.zig\").sundapyBridge;\n", .{ id, prefix_buf });
    try self.emitIndent();
    try self.emit("var _py_scope_{d} = _py_abi_mod_{d}.PyScope.init();\n", .{ id, id });
    try self.emitIndent();
    try self.emit("_py_scope_{d}.enter();\n", .{id});
    try self.emitIndent();
    try self.emit("defer _py_scope_{d}.exit();\n", .{id});

    var saved_alias: ?[]const u8 = null;
    var pushed_alias_key: ?[]const u8 = null;
    var owned_alias_val: ?[]const u8 = null;
    defer {
        if (pushed_alias_key) |k| {
            if (saved_alias) |prev| self.scoped_aliases.put(k, prev) catch {} else _ = self.scoped_aliases.remove(k);
        }
        if (owned_alias_val) |v| self.allocator.free(v);
    }

    if (w.as_name) |name| {
        if (!std.mem.eql(u8, name, "_")) {
            try self.emitIndent();
            if (self.is_strict) {
                const ptr_name = try std.fmt.allocPrint(self.allocator, "_py_scope_ptr_{d}", .{id});
                owned_alias_val = ptr_name;
                saved_alias = self.scoped_aliases.get(name);
                pushed_alias_key = name;
                try self.scoped_aliases.put(name, ptr_name);
                try self.emit("const {s} = &_py_scope_{d}; _ = &{s};\n", .{ ptr_name, id, ptr_name });
            } else if (self.scoped_aliases.get(name)) |alias| {
                try self.emit("{s} = Dynamic.fromAny(&_py_scope_{d});\n", .{ alias, id });
            } else {
                const esc_name = try self.escapeKeyword(name);
                defer self.allocator.free(esc_name);
                try self.emit("{s} = Dynamic.fromAny(&_py_scope_{d});\n", .{ esc_name, id });
            }
        }
    }

    for (w.body.items) |stmt| try self.transpileStmt(stmt, declared_vars, strict_funcs);
    self.indent_level -= 1;
    try self.emitIndent();
    try self.emit("}}\n", .{});
    return true;
}

pub fn tryTranspileArenaWith(
    self: *Transpiler,
    w: anytype,
    declared_vars: *std.StringHashMap(bool),
    strict_funcs: *std.StringHashMap(bool),
) anyerror!bool {
    if (w.context_expr.* != .call) return false;
    const call = w.context_expr.call;
    if (call.callee.* != .identifier) return false;
    const cname = call.callee.identifier.name;
    if (self.isBuiltinShadowed(cname)) return false;

    if (std.mem.eql(u8, cname, "py_scope")) {
        return transpilePyScopeWith(self, w, call, declared_vars, strict_funcs);
    }

    const is_arena = std.mem.eql(u8, cname, "arena");
    const is_fixed = std.mem.eql(u8, cname, "fixed_arena");
    if (!is_arena and !is_fixed) return false;

    if (is_arena and (call.args.items.len != 0 or call.kwargs.items.len != 0)) return error.TypeError;
    if (is_fixed and (call.args.items.len != 1 or call.kwargs.items.len != 0)) return error.TypeError;

    self.label_counter += 1;
    const id = self.label_counter;

    if (!self.is_strict) {
        if (w.as_name) |name| {
            if (!std.mem.eql(u8, name, "_") and std.mem.indexOfScalar(u8, name, '.') == null and !declared_vars.contains(name) and !self.scoped_aliases.contains(name)) {
                try declared_vars.put(name, true);
                const esc_name = try self.escapeKeyword(name);
                defer self.allocator.free(esc_name);
                try self.emit("var {s}: Dynamic = Dynamic.initNone(); _ = &{s};\n", .{ esc_name, esc_name });
                try self.emitIndent();
            }
        }
    }

    try self.emit("{{\n", .{});
    self.indent_level += 1;

    if (is_arena) {
        try self.emitIndent();
        try self.emit("var _arena_scope_{d} = _sundapy_arena.ArenaScope.init();\n", .{id});
        try self.emitIndent();
        try self.emit("_arena_scope_{d}.enter();\n", .{id});
        try self.emitIndent();
        try self.emit("defer _arena_scope_{d}.exit();\n", .{id});
    } else {
        const arg0 = call.args.items[0];
        if (extractComptimeSmallSize(arg0)) |small_n| {
            try self.emitIndent();
            try self.emit("var _fa_buf_{d}: [{d}]u8 = undefined;\n", .{ id, small_n });
            try self.emitIndent();
            try self.emit("var _arena_scope_{d} = _sundapy_arena.FixedArenaScope.initWithBuffer(&_fa_buf_{d});\n", .{ id, id });
        } else {
            try self.emitIndent();
            if (self.is_strict) {
                try self.emit("const _fa_n_raw_{d}: i64 = @as(i64, @intCast(", .{id});
                try self.transpileExprStrict(arg0);
                try self.emit("));\n", .{});
            } else {
                try self.emit("const _fa_n_raw_{d}: i64 = dynamic.Dynamic.fromAny(", .{id});
                try self.transpileExpr(arg0);
                try self.emit(").asInt();\n", .{});
            }
            try self.emitIndent();
            if (self.in_defer) {
                try self.emit("const _fa_n_{d}: usize = if (_fa_n_raw_{d} < 0) 0 else @intCast(_fa_n_raw_{d});\n", .{ id, id, id });
            } else if (self.try_depth > 0) {
                try self.emit("if (_fa_n_raw_{d} < 0) break :try_blk_{d} error.ValueError;\n", .{ id, self.try_depth });
                try self.emitIndent();
                try self.emit("const _fa_n_{d}: usize = @intCast(_fa_n_raw_{d});\n", .{ id, id });
            } else {
                try self.emit("if (_fa_n_raw_{d} < 0) return error.ValueError;\n", .{id});
                try self.emitIndent();
                try self.emit("const _fa_n_{d}: usize = @intCast(_fa_n_raw_{d});\n", .{ id, id });
            }
            try self.emitIndent();
            try self.emit("var _fa_stack_{d}: [65536]u8 = undefined;\n", .{id});
            try self.emitIndent();
            if (self.in_defer) {
                try self.emit("var _arena_scope_{d} = _sundapy_arena.FixedArenaScope.initSized(_fa_n_{d}, &_fa_stack_{d}) catch _sundapy_arena.FixedArenaScope.initWithBuffer(_fa_stack_{d}[0..0]);\n", .{ id, id, id, id });
            } else if (self.try_depth > 0) {
                try self.emit("var _arena_scope_{d} = _sundapy_arena.FixedArenaScope.initSized(_fa_n_{d}, &_fa_stack_{d}) catch |_fa_err_{d}| break :try_blk_{d} _fa_err_{d};\n", .{ id, id, id, id, self.try_depth, id });
            } else {
                try self.emit("var _arena_scope_{d} = try _sundapy_arena.FixedArenaScope.initSized(_fa_n_{d}, &_fa_stack_{d});\n", .{ id, id, id });
            }
        }
        try self.emitIndent();
        try self.emit("_arena_scope_{d}.enter();\n", .{id});
        try self.emitIndent();
        try self.emit("defer _arena_scope_{d}.exit();\n", .{id});
    }

    var saved_alias: ?[]const u8 = null;
    var pushed_alias_key: ?[]const u8 = null;
    var owned_alias_val: ?[]const u8 = null;
    defer {
        if (pushed_alias_key) |k| {
            if (saved_alias) |prev| self.scoped_aliases.put(k, prev) catch {} else _ = self.scoped_aliases.remove(k);
        }
        if (owned_alias_val) |v| self.allocator.free(v);
    }

    if (w.as_name) |name| {
        if (!std.mem.eql(u8, name, "_")) {
            try self.emitIndent();
            if (is_arena) {
                try self.emit("var _arena_handle_{d} = _sundapy_arena.ArenaHandle.forArena(&_arena_scope_{d});\n", .{ id, id });
            } else {
                try self.emit("var _arena_handle_{d} = _sundapy_arena.ArenaHandle.forFixed(&_arena_scope_{d});\n", .{ id, id });
            }
            try self.emitIndent();
            try self.emit("_ = &_arena_handle_{d};\n", .{id});
            try self.emitIndent();
            if (self.is_strict) {
                const ptr_name = try std.fmt.allocPrint(self.allocator, "_arena_ptr_{d}", .{id});
                owned_alias_val = ptr_name;
                saved_alias = self.scoped_aliases.get(name);
                pushed_alias_key = name;
                try self.scoped_aliases.put(name, ptr_name);
                try self.emit("const {s} = &_arena_handle_{d}; _ = &{s};\n", .{ ptr_name, id, ptr_name });
            } else if (self.scoped_aliases.get(name)) |alias| {
                try self.emit("{s} = Dynamic.fromAny(&_arena_handle_{d});\n", .{ alias, id });
            } else {
                const esc_name = try self.escapeKeyword(name);
                defer self.allocator.free(esc_name);
                try self.emit("{s} = Dynamic.fromAny(&_arena_handle_{d});\n", .{ esc_name, id });
            }
        }
    }

    for (w.body.items) |stmt| try self.transpileStmt(stmt, declared_vars, strict_funcs);

    self.indent_level -= 1;
    try self.emitIndent();
    try self.emit("}}\n", .{});
    return true;
}
