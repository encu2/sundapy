const std = @import("std");
const ast = @import("../../core/ast.zig");
const Transpiler = @import("../transpiler.zig").Transpiler;
const helper = @import("../driver_helper.zig");

pub const CompKind = enum { list, dict, set };

fn emitCompCleanup(self: *Transpiler, kind: CompKind, lid: usize) anyerror!void {
    switch (kind) {
        .list => try self.emit("_l_{d}.deinit(_sundapy_arena.alloc);", .{lid}),
        .set => try self.emit("_s_{d}.deinit();", .{lid}),
        .dict => try self.emit("_d_{d}.deinit();", .{lid}),
    }
}

pub fn transpileComprehension(
    self: *Transpiler,
    kind: CompKind,
    expr_a: *ast.Node,
    expr_b: ?*ast.Node,
    clauses: []const ast.CompClause,
) anyerror!void {
    self.label_counter += 1;
    const lid = self.label_counter;

    try helper.emitPropagateOpen(self);
    try self.emit("(blk_{d}: {{\n", .{lid});
    switch (kind) {
        .list => {
            try self.emit("    var _l_{d}: std.ArrayList(Dynamic) = .empty;\n", .{lid});
            try self.emit("    errdefer _l_{d}.deinit(_sundapy_arena.alloc);\n", .{lid});
        },
        .set => {
            try self.emit("    var _s_{d} = dynamic.set_type.Set.init(_sundapy_arena.alloc);\n", .{lid});
            try self.emit("    errdefer _s_{d}.deinit();\n", .{lid});
        },
        .dict => {
            try self.emit("    var _d_{d} = dynamic.mapping.Dict.init(_sundapy_arena.alloc) catch |_e| break :blk_{d} @as(anyerror!Dynamic, _e);\n", .{ lid, lid });
            try self.emit("    errdefer _d_{d}.deinit();\n", .{lid});
        },
    }

    const SavedAlias = struct { name: []const u8, prev: ?[]const u8, alias: []const u8 };
    var saved_aliases: std.ArrayList(SavedAlias) = .empty;
    defer {
        for (saved_aliases.items) |sa| {
            if (sa.prev) |p| {
                self.scoped_aliases.put(sa.name, p) catch {};
            } else {
                _ = self.scoped_aliases.remove(sa.name);
            }
            self.allocator.free(sa.alias);
        }
        saved_aliases.deinit(self.allocator);
    }

    for (clauses, 0..) |cl, c_idx| {
        try self.emit("    var iter_obj_{d}_{d} = ", .{ lid, c_idx });
        try self.transpileExpr(cl.iterable);
        try self.emit(";\n", .{});
        try self.emit("    if (comptime @TypeOf(iter_obj_{d}_{d}) == Dynamic) {{ if (iter_obj_{d}_{d}.value == .zig_obj_type or iter_obj_{d}_{d}.value == .py_obj_type or (iter_obj_{d}_{d}.value == .dict_type and iter_obj_{d}_{d}.value.dict_type.map.get(\"__iter_kind__\") != null)) iter_obj_{d}_{d} = Dynamic.builtin_list(_sundapy_arena.alloc, iter_obj_{d}_{d}) catch |_e| {{ ", .{ lid, c_idx, lid, c_idx, lid, c_idx, lid, c_idx, lid, c_idx, lid, c_idx, lid, c_idx });
        try emitCompCleanup(self, kind, lid);
        try self.emit(" break :blk_{d} @as(anyerror!Dynamic, _e); }}; }}\n", .{lid});
        if (kind == .list and clauses.len == 1 and cl.condition == null) {
            try self.emit("    _l_{d}.ensureTotalCapacity(_sundapy_arena.alloc, iter_obj_{d}_{d}.len()) catch |_e| {{ _l_{d}.deinit(_sundapy_arena.alloc); break :blk_{d} @as(anyerror!Dynamic, _e); }};\n", .{ lid, lid, c_idx, lid, lid });
        }
        try self.emit("    var iter_idx_{d}_{d}: usize = 0;\n", .{ lid, c_idx });
        try self.emit("    while (iter_idx_{d}_{d} < iter_obj_{d}_{d}.len()) : (iter_idx_{d}_{d} += 1) {{\n", .{ lid, c_idx, lid, c_idx, lid, c_idx });

        if (std.mem.indexOfScalar(u8, cl.target, ',') != null) {
            try self.emit("        const _tup_{d}_{d} = iter_obj_{d}_{d}.getItem(iter_idx_{d}_{d});\n", .{ lid, c_idx, lid, c_idx, lid, c_idx });
            var it_tup = std.mem.splitScalar(u8, cl.target, ',');
            var tup_idx: usize = 0;
            while (it_tup.next()) |raw_part| : (tup_idx += 1) {
                const part = std.mem.trim(u8, raw_part, " \t\r\n");
                if (part.len == 0) continue;
                const alias = try std.fmt.allocPrint(self.allocator, "_comp_{s}_{d}_{d}", .{ part, lid, c_idx });
                const prev = self.scoped_aliases.get(part);
                try self.scoped_aliases.put(part, alias);
                try saved_aliases.append(self.allocator, .{ .name = part, .prev = prev, .alias = alias });
                try self.emit("        var {s} = _tup_{d}_{d}.getItem({d});\n", .{ alias, lid, c_idx, tup_idx });
                try self.emit("        _ = &{s};\n", .{alias});
            }
        } else {
            const alias = try std.fmt.allocPrint(self.allocator, "_comp_{s}_{d}_{d}", .{ cl.target, lid, c_idx });
            const prev = self.scoped_aliases.get(cl.target);
            try self.scoped_aliases.put(cl.target, alias);
            try saved_aliases.append(self.allocator, .{ .name = cl.target, .prev = prev, .alias = alias });
            try self.emit("        var {s} = iter_obj_{d}_{d}.getItem(iter_idx_{d}_{d});\n", .{ alias, lid, c_idx, lid, c_idx });
            try self.emit("        _ = &{s};\n", .{alias});
        }

        if (cl.condition) |cond| {
            try self.emit("        if ((", .{});
            try self.transpileExpr(cond);
            try self.emit(").toBool()) {{\n", .{});
        }
    }

    switch (kind) {
        .list => {
            if (expr_a.* == .starred) {
                // PEP 798: Unpacking in list comprehension with @memcpy fast path
                try self.emit("        {{\n", .{});
                try self.emit("            const _unp_{d} = dynamic.Dynamic.fromAny(", .{lid});
                try self.transpileExpr(expr_a.starred.value);
                try self.emit(");\n", .{});
                try self.emit("            if (_unp_{d}.value == .list_type or _unp_{d}.value == .tuple_type) {{\n", .{ lid, lid });
                try self.emit("                const _src_{d} = if (_unp_{d}.value == .list_type) _unp_{d}.value.list_type.items.items else _unp_{d}.value.tuple_type.items;\n", .{ lid, lid, lid, lid });
                try self.emit("                const _dst_{d} = _l_{d}.addManyAsSlice(_sundapy_arena.alloc, _src_{d}.len) catch |_e| {{ _l_{d}.deinit(_sundapy_arena.alloc); break :blk_{d} @as(anyerror!Dynamic, _e); }};\n", .{ lid, lid, lid, lid, lid });
                try self.emit("                @memcpy(_dst_{d}, _src_{d});\n", .{ lid, lid });
                try self.emit("            }} else {{\n", .{});
                try self.emit("                var _ui_{d}: usize = 0;\n", .{lid});
                try self.emit("                while (_ui_{d} < _unp_{d}.len()) : (_ui_{d} += 1) {{\n", .{ lid, lid, lid });
                try self.emit("                    _l_{d}.append(_sundapy_arena.alloc, _unp_{d}.getItem(_ui_{d})) catch |_e| {{ _l_{d}.deinit(_sundapy_arena.alloc); break :blk_{d} @as(anyerror!Dynamic, _e); }};\n", .{ lid, lid, lid, lid, lid });
                try self.emit("                }}\n", .{});
                try self.emit("            }}\n", .{});
                try self.emit("        }}\n", .{});
            } else {
                try self.emit("        _l_{d}.append(_sundapy_arena.alloc, dynamic.Dynamic.fromAny(", .{lid});
                try self.transpileExpr(expr_a);
                try self.emit(")) catch |_e| {{ _l_{d}.deinit(_sundapy_arena.alloc); break :blk_{d} @as(anyerror!Dynamic, _e); }};\n", .{ lid, lid });
            }
        },
        .set => {
            if (expr_a.* == .starred) {
                // PEP 798: Unpacking in set comprehension
                try self.emit("        {{\n", .{});
                try self.emit("            const _unp_{d} = dynamic.Dynamic.fromAny(", .{lid});
                try self.transpileExpr(expr_a.starred.value);
                try self.emit(");\n", .{});
                try self.emit("            var _ui_{d}: usize = 0;\n", .{lid});
                try self.emit("            while (_ui_{d} < _unp_{d}.len()) : (_ui_{d} += 1) {{\n", .{ lid, lid, lid });
                try self.emit("                _s_{d}.add(_sundapy_arena.alloc, _unp_{d}.getItem(_ui_{d})) catch |_e| {{ _s_{d}.deinit(); break :blk_{d} @as(anyerror!Dynamic, _e); }};\n", .{ lid, lid, lid, lid, lid });
                try self.emit("            }}\n", .{});
                try self.emit("        }}\n", .{});
            } else {
                try self.emit("        _s_{d}.add(_sundapy_arena.alloc, dynamic.Dynamic.fromAny(", .{lid});
                try self.transpileExpr(expr_a);
                try self.emit(")) catch |_e| {{ _s_{d}.deinit(); break :blk_{d} @as(anyerror!Dynamic, _e); }};\n", .{ lid, lid });
            }
        },
        .dict => {
            if (expr_a.* == .unary and std.mem.eql(u8, expr_a.unary.op, "**")) {
                // PEP 798: Unpacking in dict comprehension ({**d for d in dicts})
                try self.emit("        {{\n", .{});
                try self.emit("            const _unp_{d} = dynamic.Dynamic.fromAny(", .{lid});
                try self.transpileExpr(expr_a.unary.right);
                try self.emit(");\n", .{});
                try self.emit("            if (_unp_{d}.value == .dict_type) {{\n", .{lid});
                try self.emit("                var _dit_{d} = _unp_{d}.value.dict_type.map.valueIterator();\n", .{ lid, lid });
                try self.emit("                while (_dit_{d}.next()) |_de| {{\n", .{lid});
                try self.emit("                    _d_{d}.put(_de.key, _de.value) catch |_e| {{ _d_{d}.deinit(); break :blk_{d} @as(anyerror!Dynamic, _e); }};\n", .{ lid, lid, lid });
                try self.emit("                }}\n", .{});
                try self.emit("            }}\n", .{});
                try self.emit("        }}\n", .{});
            } else {
                try self.emit("        _d_{d}.put(dynamic.Dynamic.fromAny(", .{lid});
                try self.transpileExpr(expr_a);
                try self.emit("), dynamic.Dynamic.fromAny(", .{});
                try self.transpileExpr(expr_b.?);
                try self.emit(")) catch |_e| {{ _d_{d}.deinit(); break :blk_{d} @as(anyerror!Dynamic, _e); }};\n", .{ lid, lid });
            }
        },
    }

    var r_idx: usize = clauses.len;
    while (r_idx > 0) {
        r_idx -= 1;
        if (clauses[r_idx].condition != null) try self.emit("        }}\n", .{});
        try self.emit("    }}\n", .{});
    }

    switch (kind) {
        .list => try self.emit("    break :blk_{d} (if (comptime @hasDecl(Dynamic, \"tryInitListFrom\")) Dynamic.tryInitListFrom(_sundapy_arena.alloc, _l_{d}) else @as(anyerror!Dynamic, Dynamic{{ .value = .{{ .list_type = .{{ .items = _l_{d}, .allocator = _sundapy_arena.alloc }} }} }}));\n}})", .{ lid, lid, lid }),
        .set => try self.emit("    break :blk_{d} @as(anyerror!Dynamic, Dynamic{{ .value = .{{ .set_type = _s_{d} }} }});\n}})", .{ lid, lid }),
        .dict => try self.emit("    break :blk_{d} @as(anyerror!Dynamic, Dynamic{{ .value = .{{ .dict_type = _d_{d} }} }});\n}})", .{ lid, lid }),
    }
    try helper.emitPropagateClose(self);
}
