const std = @import("std");
const ast = @import("../../core/ast.zig");
const Transpiler = @import("../transpiler.zig").Transpiler;
const scope = @import("../transpiler_scope.zig");

pub fn isKnownIntPrim(t: []const u8) bool {
    const ints = [_][]const u8{
        "comptime_int",
        "i8",  "i16",  "i32",  "i64",  "i128",  "i256",  "i512",  "i1024",
        "u8",  "u16",  "u32",  "u64",  "u128",  "u256",  "u512",  "u1024",
    };
    for (ints) |p| if (std.mem.eql(u8, t, p)) return true;
    return false;
}

pub fn isKnownFloatPrim(t: []const u8) bool {
    return std.mem.eql(u8, t, "f32") or std.mem.eql(u8, t, "f64") or std.mem.eql(u8, t, "comptime_float");
}

pub fn isUnsignedIntPrim(t: []const u8) bool {
    const uints = [_][]const u8{ "u8", "u16", "u32", "u64", "u128", "u256", "u512", "u1024" };
    for (uints) |p| if (std.mem.eql(u8, t, p)) return true;
    return false;
}

pub fn isStrictCastPrim(t: []const u8) bool {
    const casts = [_][]const u8{ "i8", "i16", "i32", "i64", "i128", "i256", "i512", "i1024", "u8", "u16", "u32", "u64", "u128", "u256", "u512", "u1024", "f32", "f64" };
    for (casts) |p| if (std.mem.eql(u8, t, p)) return true;
    return false;
}

pub fn isNonNegIntLit(node: *const ast.Node) bool {
    return switch (node.*) {
        .integer => true,
        .unary => |u| std.mem.eql(u8, u.op, "+") and isNonNegIntLit(u.right),
        else => false,
    };
}

pub fn isKnownNumericPrim(t: []const u8) bool {
    return isKnownIntPrim(t) or isKnownFloatPrim(t);
}

pub fn isKnownScalarPrim(t: []const u8) bool {
    return isKnownNumericPrim(t) or std.mem.eql(u8, t, "bool");
}

pub fn isConstSafeStrictType(mapped: []const u8) bool {
    return isKnownScalarPrim(mapped) or std.mem.eql(u8, mapped, "[]const u8");
}

/// Returns the resolved Zig numeric type iff Zig natively supports `a <op> b`
/// with identical semantics to Python / `_sundapy_strict_binop` (no implicit
/// runtime int->float or width conversion).
pub fn compatibleNumericType(lt: []const u8, rt: []const u8) ?[]const u8 {
    if (!isKnownNumericPrim(lt) or !isKnownNumericPrim(rt)) return null;
    if (std.mem.eql(u8, lt, rt)) return lt;
    if (std.mem.eql(u8, lt, "comptime_int")) return rt;
    if (std.mem.eql(u8, rt, "comptime_int")) return lt;
    if (std.mem.eql(u8, lt, "comptime_float") and isKnownFloatPrim(rt)) return rt;
    if (std.mem.eql(u8, rt, "comptime_float") and isKnownFloatPrim(lt)) return lt;
    return null;
}

pub fn lookupStrictVarRawType(self: *const Transpiler, name: []const u8) ?[]const u8 {
    if (self.strict_local_types) |slt| {
        if (slt.get(name)) |t| return t;
    }
    if (self.fn_local_info) |fli| {
        if (fli.contains(name)) return null;
    }
    return self.strict_var_types.get(name);
}

pub fn inferStrictPrimType(self: *const Transpiler, node: *const ast.Node) ?[]const u8 {
    switch (node.*) {
        .integer => return "comptime_int",
        .float, .number => return "comptime_float",
        .identifier => |id| {
            if (std.mem.eql(u8, id.name, "True") or std.mem.eql(u8, id.name, "False")) return "bool";
            const raw = lookupStrictVarRawType(self, id.name) orelse return null;
            const mapped = scope.mapStrictType(raw);
            return if (isKnownScalarPrim(mapped)) mapped else null;
        },
        .unary => |u| {
            const inner = inferStrictPrimType(self, u.right) orelse return null;
            if (std.mem.eql(u8, u.op, "not")) return if (std.mem.eql(u8, inner, "bool")) "bool" else null;
            if (std.mem.eql(u8, u.op, "~")) {
                if (!isKnownIntPrim(inner)) return null;
                return if (std.mem.eql(u8, inner, "comptime_int")) "i64" else inner;
            }
            if (std.mem.eql(u8, u.op, "-") or std.mem.eql(u8, u.op, "+")) return if (isKnownNumericPrim(inner)) inner else null;
            return null;
        },
        .binary => |b| {
            const lt = inferStrictPrimType(self, b.left) orelse return null;
            const rt = inferStrictPrimType(self, b.right) orelse return null;
            if (std.mem.eql(u8, b.op, "+") or std.mem.eql(u8, b.op, "-") or std.mem.eql(u8, b.op, "*") or
                std.mem.eql(u8, b.op, "//") or std.mem.eql(u8, b.op, "%"))
            {
                return compatibleNumericType(lt, rt);
            }
            if (std.mem.eql(u8, b.op, "&") or std.mem.eql(u8, b.op, "|") or std.mem.eql(u8, b.op, "^")) {
                return if (isKnownIntPrim(lt) and isKnownIntPrim(rt)) compatibleNumericType(lt, rt) else null;
            }
            if (std.mem.eql(u8, b.op, "<<") or std.mem.eql(u8, b.op, ">>")) {
                if (!isKnownIntPrim(lt) or !isKnownIntPrim(rt)) return null;
                return if (std.mem.eql(u8, lt, "comptime_int")) "i64" else lt;
            }
            if (std.mem.eql(u8, b.op, "/")) {
                if (!isKnownNumericPrim(lt) or !isKnownNumericPrim(rt)) return null;
                const is_f32 = (std.mem.eql(u8, lt, "f32") or std.mem.eql(u8, rt, "f32")) and
                    !std.mem.eql(u8, lt, "f64") and !std.mem.eql(u8, rt, "f64");
                return if (is_f32) "f32" else "f64";
            }
            if (std.mem.eql(u8, b.op, "**")) {
                if (!isKnownNumericPrim(lt) or !isKnownNumericPrim(rt)) return null;
                if (isKnownFloatPrim(lt) or isKnownFloatPrim(rt)) return "f64";
                if (std.mem.eql(u8, lt, "u64") or std.mem.eql(u8, lt, "i128") or std.mem.eql(u8, lt, "u128") or
                    std.mem.eql(u8, lt, "i256") or std.mem.eql(u8, lt, "u256") or std.mem.eql(u8, lt, "i512") or
                    std.mem.eql(u8, lt, "u512") or std.mem.eql(u8, lt, "i1024") or std.mem.eql(u8, lt, "u1024")) return lt;
                return "i64";
            }
            if (std.mem.eql(u8, b.op, "<") or std.mem.eql(u8, b.op, "<=") or
                std.mem.eql(u8, b.op, ">") or std.mem.eql(u8, b.op, ">="))
            {
                return if (compatibleNumericType(lt, rt) != null) "bool" else null;
            }
            if (std.mem.eql(u8, b.op, "==") or std.mem.eql(u8, b.op, "!=")) {
                if (compatibleNumericType(lt, rt) != null) return "bool";
                if (std.mem.eql(u8, lt, "bool") and std.mem.eql(u8, rt, "bool")) return "bool";
                return null;
            }
            if (std.mem.eql(u8, b.op, "and") or std.mem.eql(u8, b.op, "or")) {
                return if (std.mem.eql(u8, lt, "bool") and std.mem.eql(u8, rt, "bool")) "bool" else null;
            }
            return null;
        },
        .call => |c| {
            if (c.callee.* != .identifier) return null;
            const name = c.callee.identifier.name;
            if (!self.isBuiltinShadowed(name)) {
                const argc = c.args.items.len;
                if (std.mem.eql(u8, name, "float") and argc <= 1) return "f64";
                if (std.mem.eql(u8, name, "int") and argc <= 1) return "i64";
                if (std.mem.eql(u8, name, "len") and argc >= 1) return "i64";
                if (std.mem.eql(u8, name, "round")) {
                    if (argc == 1) return "i64";
                    if (argc == 2) return "f64";
                }
                if (std.mem.eql(u8, name, "bool") and argc <= 1) return "bool";
                if (argc == 1 and isStrictCastPrim(name)) return name;
                if (std.mem.eql(u8, name, "abs") and argc == 1) return inferStrictPrimType(self, c.args.items[0]);
            }
            if (lookupStrictVarRawType(self, name) == null) {
                if (self.strict_fn_rets.get(name)) |raw_rt| {
                    const mapped = scope.mapStrictType(raw_rt);
                    return if (isKnownScalarPrim(mapped)) mapped else null;
                }
            }
            return null;
        },
        .ternary_expr => |t| {
            const tt = inferStrictPrimType(self, t.true_expr) orelse return null;
            const ft = inferStrictPrimType(self, t.false_expr) orelse return null;
            if (std.mem.eql(u8, tt, "bool") and std.mem.eql(u8, ft, "bool")) return "bool";
            const ct = compatibleNumericType(tt, ft) orelse return null;
            if (std.mem.eql(u8, ct, "comptime_int")) return "i64";
            if (std.mem.eql(u8, ct, "comptime_float")) return "f64";
            return ct;
        },
        .subscript => |s| {
            if (s.target.* != .identifier) return null;
            const raw = lookupStrictVarRawType(self, s.target.identifier.name) orelse return null;
            const mapped = scope.mapStrictType(raw);
            if (std.mem.startsWith(u8, mapped, "[]") and !std.mem.startsWith(u8, mapped, "[]const ")) {
                const elem = mapped[2..];
                if (isKnownScalarPrim(elem)) return elem;
            }
            return null;
        },
        else => return null,
    }
}

pub fn canUseNativeStrictBinop(self: *const Transpiler, op: []const u8, left: *const ast.Node, right: *const ast.Node) bool {
    const lt = inferStrictPrimType(self, left) orelse return false;
    const rt = inferStrictPrimType(self, right) orelse return false;
    if (std.mem.eql(u8, lt, "comptime_int") and isUnsignedIntPrim(rt) and !isNonNegIntLit(left)) return false;
    if (std.mem.eql(u8, rt, "comptime_int") and isUnsignedIntPrim(lt) and !isNonNegIntLit(right)) return false;
    if (std.mem.eql(u8, op, "+") or std.mem.eql(u8, op, "-") or std.mem.eql(u8, op, "*") or
        std.mem.eql(u8, op, "<") or std.mem.eql(u8, op, "<=") or std.mem.eql(u8, op, ">") or
        std.mem.eql(u8, op, ">=") or std.mem.eql(u8, op, "//") or std.mem.eql(u8, op, "%"))
    {
        return compatibleNumericType(lt, rt) != null;
    }
    if (std.mem.eql(u8, op, "&") or std.mem.eql(u8, op, "|") or std.mem.eql(u8, op, "^")) {
        return isKnownIntPrim(lt) and isKnownIntPrim(rt) and compatibleNumericType(lt, rt) != null;
    }
    if (std.mem.eql(u8, op, "/") or std.mem.eql(u8, op, "**") or std.mem.eql(u8, op, "<<") or std.mem.eql(u8, op, ">>")) {
        return isKnownNumericPrim(lt) and isKnownNumericPrim(rt);
    }
    if (std.mem.eql(u8, op, "==") or std.mem.eql(u8, op, "!=")) {
        return compatibleNumericType(lt, rt) != null or (std.mem.eql(u8, lt, "bool") and std.mem.eql(u8, rt, "bool"));
    }
    return false;
}

pub fn canUseDirectFloatDiv(self: *const Transpiler, left: *const ast.Node, right: *const ast.Node) bool {
    const lt = inferStrictPrimType(self, left) orelse return false;
    const rt = inferStrictPrimType(self, right) orelse return false;
    return isKnownFloatPrim(lt) and isKnownFloatPrim(rt) and compatibleNumericType(lt, rt) != null;
}

pub fn isSimpleDynLit(node: *const ast.Node) bool {
    return switch (node.*) {
        .integer, .float, .number, .string, .dstring, .none => true,
        .identifier => |id| std.mem.eql(u8, id.name, "True") or std.mem.eql(u8, id.name, "False") or std.mem.eql(u8, id.name, "None"),
        .unary => |u| (std.mem.eql(u8, u.op, "-") or std.mem.eql(u8, u.op, "+")) and
            (u.right.* == .integer or u.right.* == .float or u.right.* == .number),
        else => false,
    };
}

pub fn emitDynLitOrExpr(self: *Transpiler, node: *ast.Node) anyerror!void {
    if (isSimpleDynLit(node)) {
        try self.transpileExprStrict(node);
    } else {
        try self.transpileExpr(node);
    }
}

pub fn isDynGuaranteedExpr(node: *const ast.Node) bool {
    return switch (node.*) {
        .integer, .float, .number, .string, .bytes_lit, .dstring, .fstring, .none, .ellipsis,
        .list_expr, .tuple_expr, .dict_expr, .list_comp, .dict_comp, .set_comp, .subscript, .slice => true,
        .unary => |u| std.mem.eql(u8, u.op, "-") or std.mem.eql(u8, u.op, "+") or
            std.mem.eql(u8, u.op, "~") or std.mem.eql(u8, u.op, "not"),
        .binary => |b| !std.mem.eql(u8, b.op, "@="),
        else => false,
    };
}

pub fn stripOuterParens(out: *std.ArrayList(u8), start: usize) void {
    if (out.items.len < start + 2) return;
    const s = out.items[start..];
    if (s[0] != '(' or s[s.len - 1] != ')') return;
    var depth: usize = 0;
    var quote: u8 = 0;
    var i: usize = 0;
    while (i < s.len) : (i += 1) {
        const c = s[i];
        if (quote != 0) {
            if (c == '\\' and i + 1 < s.len) i += 1 else if (c == quote) quote = 0;
            continue;
        }
        if (c == '"' or c == '\'') { quote = c; continue; }
        if (c == '(') depth += 1 else if (c == ')') {
            depth -= 1;
            if (depth == 0 and i != s.len - 1) return;
        }
    }
    if (depth != 0) return;
    out.items.len -= 1;
    std.mem.copyForwards(u8, out.items[start .. out.items.len - 1], out.items[start + 1 .. out.items.len]);
    out.items.len -= 1;
}
