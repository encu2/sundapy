const std = @import("std");
const ast = @import("../../core/ast.zig");

pub const StorageClass = enum {
    stack,
    heap,
};

pub const VarInfo = struct {
    name: []const u8,
    class: StorageClass,
    is_primitive: bool,
    primitive_type: []const u8 = "i64",
};

pub const EscapeAnalyzer = struct {
    allocator: std.mem.Allocator,
    variables: std.StringHashMap(VarInfo),

    pub fn init(allocator: std.mem.Allocator) EscapeAnalyzer {
        return .{
            .allocator = allocator,
            .variables = std.StringHashMap(VarInfo).init(allocator),
        };
    }

    pub fn deinit(self: *EscapeAnalyzer) void {
        self.variables.deinit();
    }

    pub fn markEscape(self: *EscapeAnalyzer, name: []const u8) !void {
        if (self.variables.getPtr(name)) |v| {
            if (!v.is_primitive) {
                v.class = .heap;
            }
        }
    }

    pub fn analyzeFirstPass(self: *EscapeAnalyzer, node: *ast.Node) !void {
        _ = try @import("escape_pass1.zig").analyzeFirstPassScoped(self, node, false, false, null);
    }
    pub fn analyzeSecondPass(self: *EscapeAnalyzer, node: *ast.Node) !void {
        try @import("escape_pass2.zig").analyzeSecondPass(self, node);
    }
    pub fn analyzeProgram(self: *EscapeAnalyzer, stmts: []const *ast.Node) !void {
        try @import("escape_pass1.zig").analyzeProgramFirstPass(self, stmts);
        for (stmts) |stmt| {
            try self.analyzeSecondPass(stmt);
        }
    }

    fn isCmpOp(op: []const u8) bool {
        return std.mem.eql(u8, op, "<") or std.mem.eql(u8, op, "<=") or
            std.mem.eql(u8, op, ">") or std.mem.eql(u8, op, ">=") or
            std.mem.eql(u8, op, "==") or std.mem.eql(u8, op, "!=") or
            std.mem.eql(u8, op, "in") or std.mem.eql(u8, op, "not_in") or std.mem.eql(u8, op, "not in") or
            std.mem.eql(u8, op, "is") or std.mem.eql(u8, op, "is_not");
    }

    pub fn fitsInI64(raw: []const u8) bool {
        var clean_buf: [64]u8 = undefined;
        var n: usize = 0;
        for (raw) |ch| {
            if (ch == '_') continue;
            if (n >= clean_buf.len) return false;
            clean_buf[n] = ch;
            n += 1;
        }
        return (std.fmt.parseInt(i64, clean_buf[0..n], 0) catch null) != null;
    }

    pub fn usesScopedAlias(node: *const ast.Node, aliases: *const std.StringHashMap([]const u8)) bool {
        if (aliases.count() == 0) return false;
        return switch (node.*) {
            .identifier => |id| aliases.contains(id.name),
            .unary => |u| usesScopedAlias(u.right, aliases),
            .binary => |b| usesScopedAlias(b.left, aliases) or usesScopedAlias(b.right, aliases),
            else => false,
        };
    }

    pub fn isPrimitiveBoolCond(self: *EscapeAnalyzer, node: *ast.Node, aliases: *const std.StringHashMap([]const u8)) bool {
        if (usesScopedAlias(node, aliases)) return false;
        return self.isPrimitive(node) and std.mem.eql(u8, self.primitiveTypeString(node), "bool");
    }

    pub fn isPrimitive(self: *EscapeAnalyzer, node: *ast.Node) bool {
        return switch (node.*) {
            .number, .float => true,
            .integer => |raw| fitsInI64(raw),
            .binary => |b| blk: {
                if (!self.isPrimitive(b.left) or !self.isPrimitive(b.right)) break :blk false;
                const lt = self.primitiveTypeString(b.left);
                const rt = self.primitiveTypeString(b.right);
                const l_int = std.mem.eql(u8, lt, "i64");
                const r_int = std.mem.eql(u8, rt, "i64");
                const l_flt = std.mem.eql(u8, lt, "f64");
                const r_flt = std.mem.eql(u8, rt, "f64");
                const l_bool = std.mem.eql(u8, lt, "bool");
                const r_bool = std.mem.eql(u8, rt, "bool");
                if (std.mem.eql(u8, b.op, "+") or std.mem.eql(u8, b.op, "-") or std.mem.eql(u8, b.op, "*")) {
                    // Integer +, -, * can overflow i64 in Dynamic mode and must promote via Dynamic/WideInt.
                    break :blk (l_flt and (r_flt or r_int)) or (r_flt and l_int);
                }
                if (std.mem.eql(u8, b.op, "&") or std.mem.eql(u8, b.op, "|") or std.mem.eql(u8, b.op, "^")) {
                    break :blk l_int and r_int;
                }
                if (std.mem.eql(u8, b.op, "<") or std.mem.eql(u8, b.op, "<=") or std.mem.eql(u8, b.op, ">") or std.mem.eql(u8, b.op, ">=")) {
                    if (b.left.* == .binary and !b.left.binary.is_parenthesized and isCmpOp(b.left.binary.op)) break :blk false;
                    break :blk (l_int and r_int) or (l_flt and r_flt);
                }
                if (std.mem.eql(u8, b.op, "==") or std.mem.eql(u8, b.op, "!=")) {
                    if (b.left.* == .binary and !b.left.binary.is_parenthesized and isCmpOp(b.left.binary.op)) break :blk false;
                    break :blk (l_int and r_int) or (l_flt and r_flt) or (l_bool and r_bool);
                }
                break :blk false;
            },
            .unary => |u| blk: {
                if (!self.isPrimitive(u.right)) break :blk false;
                const rt = self.primitiveTypeString(u.right);
                if (std.mem.eql(u8, u.op, "not")) break :blk std.mem.eql(u8, rt, "bool");
                if (std.mem.eql(u8, u.op, "-")) {
                    if (std.mem.eql(u8, rt, "f64")) break :blk true;
                    // Negating a non-literal i64 (e.g. minInt(i64) from ~maxInt) can overflow i64.
                    break :blk std.mem.eql(u8, rt, "i64") and u.right.* == .integer;
                }
                if (std.mem.eql(u8, u.op, "+")) break :blk std.mem.eql(u8, rt, "i64") or std.mem.eql(u8, rt, "f64");
                if (std.mem.eql(u8, u.op, "~")) break :blk std.mem.eql(u8, rt, "i64");
                break :blk false;
            },
            .identifier => |i| {
                if (std.mem.eql(u8, i.name, "True") or std.mem.eql(u8, i.name, "False")) return true;
                if (self.variables.get(i.name)) |v| {
                    return v.is_primitive;
                }
                return false;
            },
            else => false,
        };
    }

    pub fn primitiveTypeString(self: *EscapeAnalyzer, node: *ast.Node) []const u8 {
        switch (node.*) {
            .integer => return "i64",
            .number => return "f64",
            .float => return "f64",
            .string => return "[]const u8",
            .binary => |b| {
                if (isCmpOp(b.op)) return "bool";
                if (std.mem.eql(u8, b.op, "/")) return "f64";
                const lt = self.primitiveTypeString(b.left);
                const rt = self.primitiveTypeString(b.right);
                if (std.mem.eql(u8, lt, "f64") or std.mem.eql(u8, rt, "f64")) return "f64";
                return lt;
            },
            .unary => |u| {
                if (std.mem.eql(u8, u.op, "not")) return "bool";
                return self.primitiveTypeString(u.right);
            },
            .identifier => |i| {
                if (std.mem.eql(u8, i.name, "True") or std.mem.eql(u8, i.name, "False")) return "bool";
                if (self.variables.get(i.name)) |v| {
                    if (v.is_primitive) return v.primitive_type;
                }
                return "i64";
            },
            else => return "i64", // default fallback
        }
    }
};
