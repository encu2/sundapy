const std = @import("std");
const ast = @import("../../core/ast.zig");
const diag = @import("diagnostic.zig");

pub const IntSpec = struct { signed: bool, bits: u16 };

pub fn parseIntType(ty: []const u8) ?IntSpec {
    const t = std.mem.trim(u8, ty, " \t");
    if (std.mem.eql(u8, t, "int")) return .{ .signed = true, .bits = 64 };
    if (t.len < 2 or (t[0] != 'i' and t[0] != 'u')) return null;
    const bits = std.fmt.parseInt(u16, t[1..], 10) catch return null;
    if (bits < 8 or bits > 1024) return null;
    return .{ .signed = t[0] == 'i', .bits = bits };
}

pub fn isImplicitDynamicType(raw: []const u8) bool {
    const t = std.mem.trim(u8, raw, " \t");
    return std.mem.eql(u8, t, "Dynamic") or std.mem.eql(u8, t, "Any") or
        std.mem.eql(u8, t, "object") or std.mem.eql(u8, t, "list") or
        std.mem.eql(u8, t, "dict") or std.mem.eql(u8, t, "set") or std.mem.eql(u8, t, "tuple");
}

pub fn hasDecorator(decorators: []const *ast.Node, name: []const u8) bool {
    for (decorators) |dec| {
        switch (dec.*) {
            .identifier => |id| if (std.mem.eql(u8, id.name, name)) return true,
            .getattr => |g| if (std.mem.eql(u8, g.attr, name)) return true,
            .call => |c| {
                if (c.callee.* == .identifier and std.mem.eql(u8, c.callee.identifier.name, name)) return true;
                if (c.callee.* == .getattr and std.mem.eql(u8, c.callee.getattr.attr, name)) return true;
            },
            else => {},
        }
    }
    return false;
}

pub fn isTypedDictBase(c: anytype) bool {
    if (c.base_class) |bc| if (std.mem.eql(u8, bc, "TypedDict") or std.mem.eql(u8, bc, "typing.TypedDict")) return true;
    for (c.base_classes.items) |bc| if (std.mem.eql(u8, bc, "TypedDict") or std.mem.eql(u8, bc, "typing.TypedDict")) return true;
    return false;
}

fn isBuiltinDisjoint(name: []const u8) bool {
    const list = [_][]const u8{ "int", "float", "str", "bytes", "bool", "list", "dict", "set", "tuple" };
    for (list) |b| if (std.mem.eql(u8, name, b)) return true;
    return false;
}

pub fn extractGuardTarget(rt: []const u8) ?[]const u8 {
    const prefixes = [_][]const u8{ "TypeGuard[", "typing.TypeGuard[", "TypeIs[", "typing.TypeIs[" };
    for (prefixes) |pre| {
        if (std.mem.startsWith(u8, rt, pre) and std.mem.endsWith(u8, rt, "]")) {
            return std.mem.trim(u8, rt[pre.len .. rt.len - 1], " \t");
        }
    }
    return null;
}

fn isSubclassOf(classes: *const std.StringHashMap(*ast.Node), sub: []const u8, super: []const u8) bool {
    if (std.mem.eql(u8, sub, super)) return true;
    const node = classes.get(sub) orelse return false;
    for (node.class_stmt.base_classes.items) |b| {
        if (isSubclassOf(classes, b, super)) return true;
    }
    if (node.class_stmt.base_class) |b| {
        if (isSubclassOf(classes, b, super)) return true;
    }
    return false;
}

fn baseDefinesMethod(classes: *const std.StringHashMap(*ast.Node), cls_name: []const u8, method_name: []const u8) bool {
    const node = classes.get(cls_name) orelse return false;
    for (node.class_stmt.methods.items) |m| {
        if (m.* == .def_stmt and std.mem.eql(u8, m.def_stmt.name, method_name)) return true;
    }
    for (node.class_stmt.base_classes.items) |b| {
        if (baseDefinesMethod(classes, b, method_name)) return true;
    }
    if (node.class_stmt.base_class) |b| {
        if (baseDefinesMethod(classes, b, method_name)) return true;
    }
    return false;
}

pub fn validateClass(
    file_path: []const u8,
    source: []const u8,
    classes: *const std.StringHashMap(*ast.Node),
    disjoint_classes: *const std.StringHashMap(bool),
    c: anytype,
) !void {
    // PEP 800: Disjoint Bases check
    if (c.base_classes.items.len >= 2) {
        var dj_bases: [16][]const u8 = undefined;
        var dj_len: usize = 0;
        for (c.base_classes.items) |b| {
            const base_nm = if (std.mem.indexOfScalar(u8, b, '[')) |bi| b[0..bi] else b;
            if ((disjoint_classes.contains(base_nm) or isBuiltinDisjoint(base_nm)) and dj_len < dj_bases.len) {
                dj_bases[dj_len] = base_nm;
                dj_len += 1;
            }
        }
        for (0..dj_len) |i| {
            for (i + 1..dj_len) |j| {
                if (!isSubclassOf(classes, dj_bases[i], dj_bases[j]) and !isSubclassOf(classes, dj_bases[j], dj_bases[i])) {
                    diag.emit(file_path, source, c.span, .err, "E0800", "multiple bases have incompatible @disjoint_base layouts (PEP 800)", "inherit from at most one disjoint base layout");
                    return error.DisjointBaseError;
                }
            }
        }
    }
    // PEP 698: @override check
    for (c.methods.items) |m| {
        if (m.* != .def_stmt) continue;
        const d = m.def_stmt;
        if (hasDecorator(d.decorators.items, "override")) {
            var found = false;
            for (c.base_classes.items) |b| {
                if (baseDefinesMethod(classes, b, d.name)) { found = true; break; }
            }
            if (!found and c.base_class != null) found = baseDefinesMethod(classes, c.base_class.?, d.name);
            if (!found) {
                var mbuf: [192]u8 = undefined;
                const msg = std.fmt.bufPrint(&mbuf, "method '{s}' on class '{s}' is marked @override but overrides no base method (PEP 698)", .{ d.name, c.name }) catch "@override does not override base method";
                diag.emit(file_path, source, d.span, .err, "E0698", msg, "remove @override or verify the base class method name");
                return error.OverrideError;
            }
        }
    }
}

pub const VarState = struct {
    ty: []const u8,
    assigned: bool,
    readonly: bool = false,
};

fn isStrType(ty: []const u8) bool {
    const t = std.mem.trim(u8, ty, " \t");
    return std.mem.eql(u8, t, "str") or std.mem.eql(u8, t, "[]const u8");
}

fn isFloatType(ty: []const u8) bool {
    const t = std.mem.trim(u8, ty, " \t");
    return std.mem.eql(u8, t, "float") or std.mem.eql(u8, t, "f32") or std.mem.eql(u8, t, "f64");
}

fn isBoolType(ty: []const u8) bool {
    return std.mem.eql(u8, std.mem.trim(u8, ty, " \t"), "bool");
}

pub fn checkNarrowing(
    file_path: []const u8,
    source: []const u8,
    dst_ty: []const u8,
    rhs: *const ast.Node,
    env: *const std.StringHashMap(VarState),
    span: ast.Span,
) !void {
    const dst_int = parseIntType(dst_ty);
    const dst_is_str = isStrType(dst_ty);
    const dst_is_num = dst_int != null or isFloatType(dst_ty);
    if ((dst_is_num or isBoolType(dst_ty)) and (rhs.* == .string or rhs.* == .bytes_lit or rhs.* == .fstring or rhs.* == .dstring)) {
        var mbuf: [192]u8 = undefined;
        const msg = std.fmt.bufPrint(&mbuf, "type mismatch: expected '{s}', found 'str' in #strict mode", .{dst_ty}) catch "type mismatch";
        diag.emit(file_path, source, span, .err, "E0308", msg, "provide a value matching the annotated static type");
        return error.TypeMismatch;
    }
    if (dst_is_str and (rhs.* == .integer or rhs.* == .float or rhs.* == .number)) {
        diag.emit(file_path, source, span, .err, "E0308", "type mismatch: expected 'str', found numeric literal in #strict mode", "convert explicitly with `str(...)`");
        return error.TypeMismatch;
    }
    if (rhs.* == .identifier) {
        if (env.get(rhs.identifier.name)) |src_vs| {
            if ((dst_is_num and isStrType(src_vs.ty)) or (dst_is_str and (parseIntType(src_vs.ty) != null or isFloatType(src_vs.ty)))) {
                var mbuf: [192]u8 = undefined;
                const msg = std.fmt.bufPrint(&mbuf, "type mismatch: expected '{s}', found '{s}' in #strict mode", .{ dst_ty, src_vs.ty }) catch "type mismatch";
                diag.emit(file_path, source, span, .err, "E0308", msg, "convert explicitly to the target static type");
                return error.TypeMismatch;
            }
        }
    }
    const di = dst_int orelse return;
    if (rhs.* == .identifier) {
        const src_vs = env.get(rhs.identifier.name) orelse return;
        const src_int = parseIntType(src_vs.ty) orelse return;
        if (src_int.bits > di.bits or (src_int.signed != di.signed and src_int.bits >= di.bits)) {
            var mbuf: [192]u8 = undefined;
            const msg = std.fmt.bufPrint(&mbuf, "implicit narrowing conversion from '{s}' to '{s}' in #strict mode", .{ src_vs.ty, dst_ty }) catch "implicit integer narrowing";
            var hbuf: [128]u8 = undefined;
            const hlp = std.fmt.bufPrint(&hbuf, "cast explicitly, e.g. `{s}({s})`", .{ dst_ty, rhs.identifier.name }) catch "use explicit cast";
            diag.emit(file_path, source, span, .err, "E0308", msg, hlp);
            return error.NarrowingConversion;
        }
    } else if (rhs.* == .integer and di.bits <= 64) {
        const val = std.fmt.parseInt(i128, rhs.integer, 0) catch return;
        const min_v: i128 = if (di.signed) -(@as(i128, 1) << @intCast(di.bits - 1)) else 0;
        const max_v: i128 = if (di.signed) (@as(i128, 1) << @intCast(di.bits - 1)) - 1 else (@as(i128, 1) << @intCast(di.bits)) - 1;
        if (val < min_v or val > max_v) {
            var mbuf: [192]u8 = undefined;
            const msg = std.fmt.bufPrint(&mbuf, "integer literal {s} overflows target type '{s}'", .{ rhs.integer, dst_ty }) catch "integer literal overflow";
            diag.emit(file_path, source, span, .err, "E0309", msg, "use a wider integer type or a value within range");
            return error.IntegerOverflow;
        }
    }
}

pub fn checkFinallyPep765(file_path: []const u8, source: []const u8, stmts: []const *ast.Node, in_loop: bool) anyerror!void {
    for (stmts) |s| {
        switch (s.*) {
            .return_stmt => |r| {
                diag.emit(file_path, source, r.span, .err, "E0765", "'return' is not allowed to exit a 'finally' block (PEP 765)", "move the return statement outside the finally block");
                return error.FinallyControlFlowExit;
            },
            .break_stmt => if (!in_loop) {
                diag.emit(file_path, source, .{}, .err, "E0765", "'break' is not allowed to exit a 'finally' block (PEP 765)", null);
                return error.FinallyControlFlowExit;
            },
            .continue_stmt => if (!in_loop) {
                diag.emit(file_path, source, .{}, .err, "E0765", "'continue' is not allowed to exit a 'finally' block (PEP 765)", null);
                return error.FinallyControlFlowExit;
            },
            .if_stmt => |ifs| {
                try checkFinallyPep765(file_path, source, ifs.then_branch.items, in_loop);
                for (ifs.elifs.items) |eb| try checkFinallyPep765(file_path, source, eb.then_branch.items, in_loop);
                if (ifs.else_branch) |eb| try checkFinallyPep765(file_path, source, eb.items, in_loop);
            },
            .while_stmt => |w| try checkFinallyPep765(file_path, source, w.body.items, true),
            .for_stmt => |f| try checkFinallyPep765(file_path, source, f.body.items, true),
            .with_stmt => |w| try checkFinallyPep765(file_path, source, w.body.items, in_loop),
            .try_stmt => |t| {
                try checkFinallyPep765(file_path, source, t.body.items, in_loop);
                if (t.finally_branch) |fb| try checkFinallyPep765(file_path, source, fb.items, in_loop);
            },
            .def_stmt, .class_stmt => {},
            else => {},
        }
    }
}
