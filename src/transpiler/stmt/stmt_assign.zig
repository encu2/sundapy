const std = @import("std");
const ast = @import("../../core/ast.zig");
const Transpiler = @import("../transpiler.zig").Transpiler;
const helper = @import("../driver_helper.zig");
const scope = @import("../transpiler_scope.zig");
const mapType = @import("../transpiler.zig").Transpiler.mapType;
const strict_types = @import("../expr/expr_strict_types.zig");
const local_analysis = @import("stmt_local_analysis.zig");

pub const transpileTupleAssign = @import("stmt_assign_tuple.zig").transpileTupleAssign;
pub const transpileChainedAssign = @import("stmt_assign_tuple.zig").transpileChainedAssign;

pub fn transpileAnnDecl(self: *Transpiler, ad: anytype, declared_vars: *std.StringHashMap(bool)) !void {
    if (self.scoped_aliases.contains(ad.target)) return;
    const already_decl = declared_vars.contains(ad.target);
    if (!already_decl) {
        try declared_vars.put(ad.target, true);
        if (self.is_strict) {
            if (ad.type_ann) |t| {
                if (self.strict_local_types) |slt| try slt.put(ad.target, t) else try self.strict_var_types.put(ad.target, t);
                const esc_t = try self.escapeKeyword(ad.target);
                defer self.allocator.free(esc_t);
                try self.emit("var {s}: {s} = undefined;\n", .{ esc_t, scope.mapStrictType(t) });
                if (local_analysis.needsSuppressUnused(self, ad.target, false)) {
                    try self.emitIndent();
                    try self.emit("_ = &{s};\n", .{esc_t});
                }
            }
        } else {
            if (self.fn_dyn_vars) |fdv| try fdv.put(ad.target, true);
            const esc_t = try self.escapeKeyword(ad.target);
            defer self.allocator.free(esc_t);
            try self.emit("var {s} = Dynamic.initNone();\n", .{esc_t});
            if (local_analysis.needsSuppressUnused(self, ad.target, false)) {
                try self.emitIndent();
                try self.emit("_ = &{s};\n", .{esc_t});
            }
        }
    }
}

fn isStrictPrimitiveOrSlice(mapped: []const u8) bool {
    if (std.mem.startsWith(u8, mapped, "[]") or std.mem.startsWith(u8, mapped, "*")) return true;
    const prims = [_][]const u8{ "i8", "i16", "i32", "i64", "i128", "i256", "i512", "i1024", "u8", "u16", "u32", "u64", "u128", "u256", "u512", "u1024", "f32", "f64", "bool", "void", "Dynamic" };
    for (prims) |p| if (std.mem.eql(u8, mapped, p)) return true;
    return false;
}

fn tryEmitStrictRangeListComp(self: *Transpiler, mapped: []const u8, value: *ast.Node) !bool {
    if (value.* != .list_comp) return false;
    const lc = value.list_comp;
    if (lc.clauses.items.len != 1 or lc.expression.* == .starred) return false;
    const cl = lc.clauses.items[0];
    if (cl.is_async or std.mem.indexOfScalar(u8, cl.target, ',') != null) return false;
    if (cl.iterable.* != .call or cl.iterable.call.callee.* != .identifier or !std.mem.eql(u8, cl.iterable.call.callee.identifier.name, "range")) return false;
    const rargs = cl.iterable.call.args.items;
    if (rargs.len != 1 and rargs.len != 2) return false;
    const elem_ty = mapped[2..];
    self.label_counter += 1;
    const lid = self.label_counter;
    const prev_alias = if (!std.mem.eql(u8, cl.target, "_")) self.scoped_aliases.get(cl.target) else null;
    const var_alias = if (!std.mem.eql(u8, cl.target, "_")) try std.fmt.allocPrint(self.allocator, "_scv_{d}", .{lid}) else null;
    defer if (var_alias) |va| {
        if (prev_alias) |pa| self.scoped_aliases.put(cl.target, pa) catch {} else _ = self.scoped_aliases.remove(cl.target);
        self.allocator.free(va);
    };
    if (var_alias) |va| try self.scoped_aliases.put(cl.target, va);
    try helper.emitPropagateOpen(self);
    try self.emit("(blk_{d}: {{ const _rs_{d}: i64 = ", .{ lid, lid });
    if (rargs.len == 2) { try self.emit("@intCast(", .{}); try self.transpileExprStrict(rargs[0]); try self.emit(")", .{}); } else try self.emit("0", .{});
    try self.emit("; const _re_{d}: i64 = @intCast(", .{lid});
    try self.transpileExprStrict(if (rargs.len == 2) rargs[1] else rargs[0]);
    try self.emit("); const _cnt_{d}: usize = if (_re_{d} <= _rs_{d}) 0 else @intCast(_re_{d} - _rs_{d}); ", .{ lid, lid, lid, lid, lid });
    if (cl.condition) |cond| {
        try self.emit("var _al_{d}: std.ArrayList({s}) = .empty; errdefer _al_{d}.deinit(_sundapy_arena.alloc); var _ri_{d}: usize = 0; while (_ri_{d} < _cnt_{d}) : (_ri_{d} += 1) {{ ", .{ lid, elem_ty, lid, lid, lid, lid, lid });
        if (var_alias) |va| try self.emit("const {s}: i64 = _rs_{d} + @as(i64, @intCast(_ri_{d})); _ = {s}; ", .{ va, lid, lid, va });
        try self.emit("if (", .{});
        try self.transpileExprStrict(cond);
        try self.emit(") _al_{d}.append(_sundapy_arena.alloc, ", .{lid});
        try self.transpileExprStrict(lc.expression);
        try self.emit(") catch |_e| break :blk_{d} @as(anyerror!{s}, _e); }} const _os_{d} = _al_{d}.toOwnedSlice(_sundapy_arena.alloc) catch |_e| break :blk_{d} @as(anyerror!{s}, _e); break :blk_{d} @as(anyerror!{s}, _os_{d}); }})", .{ lid, mapped, lid, lid, lid, mapped, lid, mapped, lid });
    } else {
        try self.emit("const _buf_{d} = _sundapy_arena.alloc.alloc({s}, _cnt_{d}) catch |_e| break :blk_{d} @as(anyerror!{s}, _e); var _ri_{d}: usize = 0; while (_ri_{d} < _cnt_{d}) : (_ri_{d} += 1) {{ ", .{ lid, elem_ty, lid, lid, mapped, lid, lid, lid, lid });
        if (var_alias) |va| try self.emit("const {s}: i64 = _rs_{d} + @as(i64, @intCast(_ri_{d})); _ = {s}; ", .{ va, lid, lid, va });
        try self.emit("_buf_{d}[_ri_{d}] = ", .{ lid, lid });
        try self.transpileExprStrict(lc.expression);
        try self.emit("; }} break :blk_{d} @as(anyerror!{s}, _buf_{d}); }})", .{ lid, mapped, lid });
    }
    try helper.emitPropagateCloseOr(self, "&.{}");
    return true;
}

fn emitTypedAssignRhs(self: *Transpiler, t: []const u8, value: *ast.Node, set_strict_expr: bool) !void {
    const mapped = if (self.is_strict) scope.mapStrictType(t) else mapType(t);
    const is_mut_slice = self.is_strict and std.mem.startsWith(u8, mapped, "[]") and !std.mem.startsWith(u8, mapped, "[]const ");
    if (is_mut_slice and value.* == .binary and std.mem.eql(u8, value.binary.op, "*")) {
        const b = value.binary;
        const elem_node: ?*ast.Node = if (b.left.* == .list_expr and b.left.list_expr.items.items.len == 1)
            b.left.list_expr.items.items[0]
        else if (b.right.* == .list_expr and b.right.list_expr.items.items.len == 1)
            b.right.list_expr.items.items[0]
        else
            null;
        if (elem_node) |en| {
            const cnt_node = if (b.left.* == .list_expr) b.right else b.left;
            const elem_ty = mapped[2..];
            self.label_counter += 1;
            const lid = self.label_counter;
            try helper.emitPropagateOpen(self);
            try self.emit("(blk_{d}: {{ const _n_{d}: i64 = @intCast(", .{ lid, lid });
            try self.transpileExprStrict(cnt_node);
            try self.emit("); const _len_{d}: usize = if (_n_{d} <= 0) 0 else @intCast(_n_{d}); const _buf_{d} = _sundapy_arena.alloc.alloc({s}, _len_{d}) catch |_e| break :blk_{d} @as(anyerror!{s}, _e); const _fill_{d}: {s} = ", .{ lid, lid, lid, lid, elem_ty, lid, lid, mapped, lid, elem_ty });
            try self.transpileExprStrict(en);
            try self.emit("; @memset(_buf_{d}, _fill_{d}); break :blk_{d} @as(anyerror!{s}, _buf_{d}); }})", .{ lid, lid, lid, mapped, lid });
            try helper.emitPropagateCloseOr(self, "&.{}");
            return;
        }
    }
    if (is_mut_slice and value.* == .list_expr) {
        const items = value.list_expr.items.items;
        const elem_ty = mapped[2..];
        if (items.len == 0) {
            try self.emit("@as({s}, &.{{}})", .{mapped});
            return;
        }
        self.label_counter += 1;
        const lid = self.label_counter;
        try helper.emitPropagateOpen(self);
        try self.emit("(blk_{d}: {{ const _init_{d} = [_]{s}{{ ", .{ lid, lid, elem_ty });
        for (items, 0..) |it, idx| {
            if (idx > 0) try self.emit(", ", .{});
            try self.transpileExprStrict(it);
        }
        try self.emit(" }}; const _buf_{d} = _sundapy_arena.alloc.alloc({s}, _init_{d}.len) catch |_e| break :blk_{d} @as(anyerror!{s}, _e); @memcpy(_buf_{d}, &_init_{d}); break :blk_{d} @as(anyerror!{s}, _buf_{d}); }})", .{ lid, elem_ty, lid, lid, mapped, lid, lid, lid, mapped, lid });
        try helper.emitPropagateCloseOr(self, "&.{}");
        return;
    }
    if (is_mut_slice) {
        if (try tryEmitStrictRangeListComp(self, mapped, value)) return;
        const elem_ty = mapped[2..];
        self.label_counter += 1;
        const lid = self.label_counter;
        try helper.emitPropagateOpen(self);
        try self.emit("(blk_{d}: {{ const _raw_{d} = ", .{ lid, lid });
        try self.transpileExprStrict(value);
        try self.emit("; const _RT_{d} = @TypeOf(_raw_{d}); if (comptime _RT_{d} == {s}) break :blk_{d} @as(anyerror!{s}, _raw_{d}); if (comptime @This().Dynamic != void and _RT_{d} == Dynamic) {{ const _n_{d} = _raw_{d}.len(); const _buf_{d} = _sundapy_arena.alloc.alloc({s}, _n_{d}) catch |_e| break :blk_{d} @as(anyerror!{s}, _e); for (0.._n_{d}) |_i_{d}| _buf_{d}[_i_{d}] = _sundapy_to_c_arg({s}, _raw_{d}.getItem(_i_{d})); break :blk_{d} @as(anyerror!{s}, _buf_{d}); }} break :blk_{d} @as(anyerror!{s}, _raw_{d}); }})", .{ lid, lid, lid, mapped, lid, mapped, lid, lid, lid, lid, lid, elem_ty, lid, lid, mapped, lid, lid, lid, lid, elem_ty, lid, lid, lid, mapped, lid, lid, mapped, lid });
        try helper.emitPropagateCloseOr(self, "&.{}");
        return;
    }
    if (std.mem.eql(u8, mapped, "Dynamic")) {
        if (!self.is_strict) {
            try self.transpileExpr(value);
            return;
        }
        try helper.emitPropagateOpen(self);
        try self.emit("(struct {{ fn toDyn(v: anytype) anyerror!Dynamic {{ const T = @TypeOf(v); if (T == Dynamic) return v; if (@typeInfo(T) == .array) {{ var lst: std.ArrayList(Dynamic) = .empty; errdefer lst.deinit(_sundapy_arena.alloc); for (v) |elem| try lst.append(_sundapy_arena.alloc, try @This().toDyn(elem)); return if (comptime @hasDecl(Dynamic, \"tryInitListFrom\")) Dynamic.tryInitListFrom(_sundapy_arena.alloc, lst) else Dynamic{{ .value = .{{ .list_type = .{{ .items = lst, .allocator = _sundapy_arena.alloc }} }} }}; }} return Dynamic.fromAny(v); }} }}.toDyn(", .{});
        try self.transpileExprStrict(value);
        try self.emit("))", .{});
        try helper.emitPropagateClose(self);
    } else if (self.is_strict and !isStrictPrimitiveOrSlice(mapped)) {
        self.label_counter += 1;
        const lid = self.label_counter;
        try helper.emitPropagateOpen(self);
        try self.emit("(blk_{d}: {{ const _raw_{d} = ", .{ lid, lid });
        try self.transpileExprStrict(value);
        try self.emit("; if (comptime @This().Dynamic != void and @TypeOf(_raw_{d}) == Dynamic) {{ if (_raw_{d}.value == .zig_obj_type) break :blk_{d} @as(anyerror!{s}, @as(*const {s}, @ptrCast(@alignCast(_raw_{d}.value.zig_obj_type.ptr))).*); break :blk_{d} @as(anyerror!{s}, error.TypeError); }} break :blk_{d} @as(anyerror!{s}, _raw_{d}); }})", .{ lid, lid, lid, mapped, mapped, lid, lid, mapped, lid, mapped, lid });
        try helper.emitPropagateClose(self);
    } else if (set_strict_expr) {
        self.is_strict_expr = true;
        defer self.is_strict_expr = false;
        try self.transpileExprStrict(value);
    } else {
        try self.transpileExprStrict(value);
    }
}

fn emitDynAssignTo(self: *Transpiler, target_ty_expr: []const u8, value: *ast.Node) !void {
    try helper.emitPropagateOpen(self);
    try self.emit("_sundapy_assign_to({s}, ", .{target_ty_expr});
    try self.transpileExpr(value);
    try self.emit(")", .{});
    try helper.emitPropagateClose(self);
}

pub fn transpileAssign(self: *Transpiler, a: anytype, declared_vars: *std.StringHashMap(bool)) !void {
    const target_ident = self.scoped_aliases.get(a.target) orelse a.target;
    const esc_target = try self.escapeKeyword(target_ident);
    defer self.allocator.free(esc_target);
    const in_scoped_aliases = self.scoped_aliases.contains(a.target);
    const already_declared = declared_vars.contains(a.target) or in_scoped_aliases;
    var emitted_const = false;
    if (!already_declared) {
        try declared_vars.put(a.target, true);
        if (self.is_strict) {
            if (a.type_ann) |t| {
                if (self.strict_local_types) |slt| try slt.put(a.target, t) else try self.strict_var_types.put(a.target, t);
                const trim_t = std.mem.trim(u8, t, " \t");
                if (std.mem.eql(u8, trim_t, "Template") or std.mem.eql(u8, trim_t, "string.templatelib.Template")) {
                    try self.emit("var {s} = ", .{esc_target});
                    try self.transpileExprStrict(a.value);
                } else {
                    const mapped_t = scope.mapStrictType(t);
                    emitted_const = local_analysis.canEmitConstLocal(self, a.target, mapped_t);
                    try self.emit("{s} {s}: {s} = ", .{ if (emitted_const) "const" else "var", esc_target, mapped_t });
                    try emitTypedAssignRhs(self, t, a.value, false);
                }
            } else { std.debug.print("Strict Mode Error: Variable '{s}' requires explicit static type annotation upon initialization.\n", .{a.target}); return error.MissingTypeAnnotation; }
        } else {
            if (a.type_ann != null) {
                if (self.fn_dyn_vars) |fdv| try fdv.put(a.target, true);
                emitted_const = local_analysis.canEmitConstLocal(self, a.target, null);
                try self.emit("{s} {s}: Dynamic = ", .{ if (emitted_const) "const" else "var", esc_target });
                if (strict_types.isDynGuaranteedExpr(a.value)) {
                    try self.transpileExpr(a.value);
                } else {
                    try emitDynAssignTo(self, "Dynamic", a.value);
                }
            } else {
                if (!@TypeOf(self.escape_analyzer).usesScopedAlias(a.value, &self.scoped_aliases)) {
                    if (self.escape_analyzer.variables.get(a.target)) |v_info| {
                        if (v_info.class == .stack and v_info.is_primitive) {
                            const t = v_info.primitive_type;
                            emitted_const = local_analysis.canEmitConstLocal(self, a.target, t);
                            try self.emit("{s} {s}: {s} = ", .{ if (emitted_const) "const" else "var", esc_target, t });
                            self.is_strict_expr = true;
                            defer self.is_strict_expr = false;
                            try self.transpileExprStrict(a.value);
                            try self.emit(";\n", .{});
                            if (local_analysis.needsSuppressUnused(self, a.target, emitted_const)) {
                                try self.emitIndent();
                                try self.emit("_ = &{s};\n", .{esc_target});
                            }
                            return;
                        }
                    }
                } else if (self.fn_dyn_vars) |fdv| try fdv.put(a.target, true);
                if (strict_types.isDynGuaranteedExpr(a.value)) {
                    if (self.fn_dyn_vars) |fdv| try fdv.put(a.target, true);
                }
                emitted_const = local_analysis.canEmitConstLocal(self, a.target, null);
                try self.emit("{s} {s} = ", .{ if (emitted_const) "const" else "var", esc_target });
                try self.transpileExpr(a.value);
            }
        }
    } else {
        try self.emit("{s} = ", .{ esc_target });
        if (self.is_strict) {
            if (a.type_ann) |t| {
                try emitTypedAssignRhs(self, t, a.value, true);
            } else {
                try self.transpileExprStrict(a.value);
            }
        } else if (a.type_ann != null) {
            if (self.isKnownDynVar(a.target) and strict_types.isDynGuaranteedExpr(a.value)) {
                try self.transpileExpr(a.value);
            } else {
                const ty_s = try std.fmt.allocPrint(self.allocator, "@TypeOf({s})", .{esc_target});
                defer self.allocator.free(ty_s);
                try emitDynAssignTo(self, ty_s, a.value);
            }
        } else {
            var is_stack_primitive = false;
            if (self.scoped_aliases.get(a.target) == null and !self.isKnownDynVar(a.target) and !@TypeOf(self.escape_analyzer).usesScopedAlias(a.value, &self.scoped_aliases)) {
                if (self.escape_analyzer.variables.get(a.target)) |v_info| {
                    if (v_info.class == .stack and v_info.is_primitive) is_stack_primitive = true;
                }
            }
            if (is_stack_primitive) {
                self.is_strict_expr = true;
                defer self.is_strict_expr = false;
                try self.transpileExprStrict(a.value);
            } else if (a.value.* == .binary and std.mem.eql(u8, a.value.binary.op, "@=") and a.value.binary.left.* == .identifier and std.mem.eql(u8, a.value.binary.left.identifier.name, a.target)) {
                try helper.emitPropagateOpen(self);
                try self.emit("_sundapy_imatmul(&{s}, ", .{esc_target});
                try self.transpileExpr(a.value.binary.right);
                try self.emit(")", .{});
                try helper.emitPropagateClose(self);
            } else if (self.isKnownDynVar(a.target) and strict_types.isDynGuaranteedExpr(a.value)) {
                try self.transpileExpr(a.value);
            } else {
                const ty_s = try std.fmt.allocPrint(self.allocator, "@TypeOf({s})", .{esc_target});
                defer self.allocator.free(ty_s);
                try emitDynAssignTo(self, ty_s, a.value);
            }
        }
    }
    try self.emit(";\n", .{});
    if (!already_declared) {
        if (local_analysis.needsSuppressUnused(self, a.target, emitted_const)) {
            try self.emitIndent();
            try self.emit("_ = &{s};\n", .{esc_target});
        }
        if (!self.is_strict and self.local_deinit_vars != null and self.local_deinit_vars.?.contains(a.target)) {
            try self.emitIndent();
            try self.emit("defer if (comptime @TypeOf({s}) == Dynamic and @hasDecl(Dynamic, \"deinit\")) {s}.deinit();\n", .{ esc_target, esc_target });
        }
    }
}

pub fn transpileConstAssign(self: *Transpiler, a: anytype, declared_vars: *std.StringHashMap(bool)) !void {
    try declared_vars.put(a.target, true);
    const esc_target = try self.escapeKeyword(a.target);
    defer self.allocator.free(esc_target);
    if (a.type_ann) |t| {
        const mapped = if (self.is_strict) scope.mapStrictType(t) else mapType(t);
        if (self.is_strict) {
            if (self.strict_local_types) |slt| try slt.put(a.target, t) else try self.strict_var_types.put(a.target, t);
        }
        try self.emit("const {s}: {s} = ", .{ esc_target, mapped });
        try self.transpileExprStrict(a.value);
    } else {
        if (self.is_strict) {
            std.debug.print("Strict Mode Error: Constant '{s}' requires explicit static type annotation.\n", .{a.target});
            return error.MissingTypeAnnotation;
        } else {
            try self.emit("const {s} = ", .{ esc_target });
            try self.transpileExpr(a.value);
        }
    }
    try self.emit(";\n", .{});
    if (local_analysis.needsSuppressUnused(self, a.target, true)) {
        try self.emitIndent();
        try self.emit("_ = &{s};\n", .{esc_target});
    }
}

pub fn transpileSubscriptAssign(self: *Transpiler, s: anytype) !void {
    if (self.is_strict) {
        self.label_counter += 1;
        const lid = self.label_counter;
        const can_addr = s.target.* == .identifier or s.target.* == .getattr;
        if (!can_addr) {
            try self.emit("{{ var _sub_tgt_{d} = ", .{lid});
            try self.transpileExprStrict(s.target);
            try self.emit("; ", .{});
        }
        if (!self.in_defer and self.try_depth == 0) try self.emit("try ", .{});
        try self.emit("_sundapy_strict_setitem(", .{});
        if (can_addr) {
            try self.emit("&(", .{});
            try self.transpileExprStrict(s.target);
            try self.emit(")", .{});
        } else {
            try self.emit("&_sub_tgt_{d}", .{lid});
        }
        try self.emit(", ", .{});
        try self.transpileExprStrict(s.index);
        try self.emit(", ", .{});
        try self.transpileExprStrict(s.value);
        try self.emit(")", .{});
        if (self.in_defer) {
            try self.emit(" catch {{}}", .{});
        } else if (self.try_depth > 0) {
            self.label_counter += 1;
            try self.emit(" catch |_err_{d}| break :try_blk_{d} _err_{d}", .{ self.label_counter, self.try_depth, self.label_counter });
        }
        if (!can_addr) try self.emit("; }}", .{}) else try self.emit(";", .{});
        try self.emit("\n", .{});
        return;
    }
    self.label_counter += 1;
    const lid = self.label_counter;
    const can_addr = s.target.* == .identifier;
    if (!can_addr) {
        try self.emit("{{ var _sub_tgt_{d} = ", .{lid});
        try self.transpileExpr(s.target);
        try self.emit("; ", .{});
    }
    if (!self.in_defer and self.try_depth == 0) try self.emit("try ", .{});
    try self.emit("_sundapy_setitem(", .{});
    if (can_addr) { try self.emit("&(", .{}); try self.transpileExpr(s.target); try self.emit(")", .{}); } else try self.emit("&_sub_tgt_{d}", .{lid});
    try self.emit(", ", .{});
    try self.transpileExpr(s.index);
    try self.emit(", ", .{});
    try self.transpileExpr(s.value);
    try self.emit(")", .{});
    if (self.in_defer) { try self.emit(" catch {{}}", .{}); } else if (self.try_depth > 0) {
        self.label_counter += 1;
        try self.emit(" catch |_err_{d}| break :try_blk_{d} _err_{d}", .{ self.label_counter, self.try_depth, self.label_counter });
    }
    if (can_addr) try self.emit(";\n", .{}) else try self.emit("; }}\n", .{});
}

pub fn transpileSliceAssign(self: *Transpiler, s: anytype) !void {
    if (self.try_depth == 0) try self.emit("try ", .{});
    try self.emit("(&(", .{});
    try self.transpileExpr(s.target);
    try self.emit(")).setDynamicSlice(", .{});
    const parts = [3]?*ast.Node{ s.start, s.stop, s.step };
    for (parts) |opt_n| {
        if (opt_n) |n| try self.transpileExpr(n) else try self.emit("Dynamic.initNone()", .{});
        try self.emit(", ", .{});
    }
    try self.transpileExpr(s.value);
    if (self.try_depth > 0) {
        try self.emit(") catch |_err| break :try_blk_{d} _err;\n", .{self.try_depth});
    } else try self.emit(");\n", .{});
}
