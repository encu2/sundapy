const std = @import("std");
const ast = @import("../../core/ast.zig");
const Transpiler = @import("../transpiler.zig").Transpiler;
const compiler = @import("../../core/compiler.zig");
const scope = @import("../transpiler_scope.zig");

pub const StrictTypeParam = struct {
    name: []const u8,
    bound: ?[]const u8 = null,
    default_type: ?[]const u8 = null,
    is_tuple: bool = false,
};

pub fn parseStrictTypeParams(allocator: std.mem.Allocator, raw_tp: ?[]const u8) ![]StrictTypeParam {
    const tp = raw_tp orelse return &.{};
    var out: std.ArrayList(StrictTypeParam) = .empty;
    errdefer out.deinit(allocator);
    var depth: usize = 0;
    var start: usize = 0;
    for (tp, 0..) |ch, idx| {
        if (ch == '[' or ch == '(' or ch == '{') depth += 1
        else if ((ch == ']' or ch == ')' or ch == '}') and depth > 0) depth -= 1
        else if (ch == ',' and depth == 0) {
            try appendParam(allocator, &out, tp[start..idx]);
            start = idx + 1;
        }
    }
    if (start < tp.len) try appendParam(allocator, &out, tp[start..]);
    return out.toOwnedSlice(allocator);
}

fn appendParam(allocator: std.mem.Allocator, out: *std.ArrayList(StrictTypeParam), raw: []const u8) !void {
    var part = std.mem.trim(u8, raw, " \t\r\n");
    if (part.len == 0) return;
    var def_t: ?[]const u8 = null;
    if (std.mem.indexOfScalar(u8, part, '=')) |eq_idx| {
        const dt = std.mem.trim(u8, part[eq_idx + 1 ..], " \t");
        if (dt.len > 0) def_t = dt;
        part = std.mem.trim(u8, part[0..eq_idx], " \t");
    }
    var bnd: ?[]const u8 = null;
    if (std.mem.indexOfScalar(u8, part, ':')) |c_idx| {
        const b = std.mem.trim(u8, part[c_idx + 1 ..], " \t");
        if (b.len > 0) bnd = b;
        part = std.mem.trim(u8, part[0..c_idx], " \t");
    }
    var is_tup = false;
    while (part.len > 0 and part[0] == '*') {
        is_tup = true;
        part = part[1..];
    }
    part = std.mem.trim(u8, part, " \t");
    if (part.len > 0) try out.append(allocator, .{ .name = part, .bound = bnd, .default_type = def_t, .is_tuple = is_tup });
}

fn findTp(specs: []const StrictTypeParam, name: []const u8) ?StrictTypeParam {
    for (specs) |s| if (std.mem.eql(u8, s.name, name)) return s;
    return null;
}

pub fn emitStrictGenericHeader(
    self: *Transpiler,
    d: anytype,
    esc_def_name: []const u8,
    can_inline: bool,
    param_names: []const []const u8,
    specs: []const StrictTypeParam,
    bound_exprs: *std.StringHashMap([]const u8),
) !void {
    if (can_inline) try self.emit("pub inline fn {s}(", .{esc_def_name}) else try self.emit("pub fn {s}(", .{esc_def_name});
    for (d.params.items, 0..) |p, idx| {
        const p_name = param_names[idx];
        const raw_ann = p.type_ann orelse return error.MissingTypeAnnotation;
        const clean_ann = std.mem.trim(u8, raw_ann, " \t");
        if (findTp(specs, clean_ann)) |tp| {
            if (bound_exprs.get(tp.name)) |existing_expr| {
                try self.emit("{s}: {s}", .{ p_name, existing_expr });
            } else {
                try self.emit("{s}: anytype", .{p_name});
                const expr = try std.fmt.allocPrint(self.allocator, "@TypeOf({s})", .{p_name});
                try bound_exprs.put(tp.name, expr);
            }
        } else if (std.mem.startsWith(u8, clean_ann, "list[") and std.mem.endsWith(u8, clean_ann, "]")) {
            const inner = std.mem.trim(u8, clean_ann[5 .. clean_ann.len - 1], " \t");
            if (findTp(specs, inner)) |tp| {
                if (bound_exprs.get(tp.name)) |existing_expr| {
                    try self.emit("{s}: []{s}", .{ p_name, existing_expr });
                } else {
                    try self.emit("{s}: anytype", .{p_name});
                    const expr = try std.fmt.allocPrint(self.allocator, "std.meta.Elem(@TypeOf({s}))", .{p_name});
                    try bound_exprs.put(tp.name, expr);
                }
            } else {
                try self.emit("{s}: {s}", .{ p_name, scope.mapStrictType(clean_ann) });
            }
        } else if (std.mem.startsWith(u8, clean_ann, "*") or std.mem.indexOf(u8, clean_ann, "*") != null) {
            try self.emit("{s}: anytype", .{p_name});
        } else {
            try self.emit("{s}: {s}", .{ p_name, scope.mapStrictType(clean_ann) });
        }
        if (idx < d.params.items.len - 1) try self.emit(", ", .{});
    }
    try self.emit(") anyerror!", .{});
    const rt = d.return_type orelse return error.MissingTypeAnnotation;
    const clean_rt = std.mem.trim(u8, rt, " \t");
    if (bound_exprs.get(clean_rt)) |ret_expr| {
        try self.emit("{s} {{\n", .{ret_expr});
    } else if (findTp(specs, clean_rt)) |tp| {
        if (tp.default_type) |dt| {
            try self.emit("{s} {{\n", .{scope.mapStrictType(dt)});
        } else {
            try self.emit("void {{\n", .{});
        }
    } else if (std.mem.startsWith(u8, clean_rt, "list[") and std.mem.endsWith(u8, clean_rt, "]")) {
        const inner = std.mem.trim(u8, clean_rt[5 .. clean_rt.len - 1], " \t");
        if (bound_exprs.get(inner)) |inner_expr| {
            try self.emit("[]{s} {{\n", .{inner_expr});
        } else {
            try self.emit("{s} {{\n", .{scope.mapStrictType(clean_rt)});
        }
    } else {
        try self.emit("{s} {{\n", .{scope.mapStrictType(clean_rt)});
    }
}

pub fn emitStrictGenericAliases(
    self: *Transpiler,
    specs: []const StrictTypeParam,
    bound_exprs: *const std.StringHashMap([]const u8),
) !void {
    for (specs) |tp| {
        if (bound_exprs.get(tp.name)) |expr| {
            try self.emitIndent();
            try self.emit("const {s} = {s}; _ = {s};\n", .{ tp.name, expr, tp.name });
        } else if (tp.default_type) |dt| {
            try self.emitIndent();
            try self.emit("const {s} = {s}; _ = {s};\n", .{ tp.name, scope.mapStrictType(dt), tp.name });
        }
    }
}

pub fn hasGpuKernelDecorator(decorators: []const *ast.Node) bool {
    for (decorators) |dec| {
        switch (dec.*) {
            .getattr => |g| {
                if (g.target.* == .identifier and std.mem.eql(u8, g.target.identifier.name, "gpu") and std.mem.eql(u8, g.attr, "kernel")) return true;
            },
            .call => |c| {
                if (c.callee.* == .getattr and c.callee.getattr.target.* == .identifier and std.mem.eql(u8, c.callee.getattr.target.identifier.name, "gpu") and std.mem.eql(u8, c.callee.getattr.attr, "kernel")) return true;
                if (c.callee.* == .identifier and std.mem.eql(u8, c.callee.identifier.name, "gpu_kernel")) return true;
            },
            .identifier => |id| {
                if (std.mem.eql(u8, id.name, "gpu_kernel")) return true;
            },
            else => {},
        }
    }
    return false;
}

/// Wave 2 lowering hook for `@gpu.kernel` `#strict` functions: generates standalone device kernel Zig
/// source and invokes `compiler.registerGpuKernel(allocator, name, zig_src)` when present.
pub fn emitGpuKernelHook(
    self: *Transpiler,
    d: anytype,
    strict_funcs: *std.StringHashMap(bool),
) !void {
    if (!self.is_strict or !hasGpuKernelDecorator(d.decorators.items)) return;

    var kbuf: std.ArrayList(u8) = .empty;
    defer kbuf.deinit(self.allocator);

    const saved_out = self.out;
    const saved_ind = self.indent_level;
    self.out = .empty;
    self.indent_level = 1;
    errdefer {
        self.out.deinit(self.allocator);
        self.out = saved_out;
        self.indent_level = saved_ind;
    }

    var k_decl = std.StringHashMap(bool).init(self.allocator);
    defer k_decl.deinit();
    for (d.params.items) |p| try k_decl.put(p.name, true);
    for (d.body.items) |bs| {
        if (bs.* == .directive_strict) continue;
        try self.transpileStmt(bs, &k_decl, strict_funcs);
    }
    const body_src = try self.out.toOwnedSlice(self.allocator);
    defer self.allocator.free(body_src);
    self.out = saved_out;
    self.indent_level = saved_ind;

    try kbuf.appendSlice(self.allocator, "// Auto-generated #strict @gpu.kernel device unit\nconst std = @import(\"std\");\nexport fn ");
    try kbuf.appendSlice(self.allocator, d.name);
    try kbuf.appendSlice(self.allocator, "(");
    for (d.params.items, 0..) |p, idx| {
        if (idx > 0) try kbuf.appendSlice(self.allocator, ", ");
        const pt = if (p.type_ann) |ta| scope.mapStrictType(ta) else "f32";
        const dev_t = if (std.mem.startsWith(u8, pt, "[]")) try std.fmt.allocPrint(self.allocator, "[*]{s}", .{pt[2..]}) else try self.allocator.dupe(u8, pt);
        defer self.allocator.free(dev_t);
        const param_s = try std.fmt.allocPrint(self.allocator, "{s}: {s}", .{ p.name, dev_t });
        defer self.allocator.free(param_s);
        try kbuf.appendSlice(self.allocator, param_s);
    }
    try kbuf.appendSlice(self.allocator, ") callconv(.c) void {\n");
    try kbuf.appendSlice(self.allocator, body_src);
    try kbuf.appendSlice(self.allocator, "}\n");

    if (comptime @hasDecl(compiler, "registerGpuKernel")) {
        try compiler.registerGpuKernel(self.allocator, d.name, kbuf.items);
    }
}

pub fn emitSafetyDirective(self: *Transpiler) !void {
    const unsafe_fast = @hasDecl(compiler, "is_unsafe_fast") and compiler.is_unsafe_fast;
    if (unsafe_fast) {
        try self.emitIndent();
        try self.emit("@setRuntimeSafety(false);\n", .{});
    } else if (self.is_strict) {
        try self.emitIndent();
        try self.emit("@setRuntimeSafety(true);\n", .{});
    }
}
