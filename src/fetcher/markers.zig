const std = @import("std");
const types = @import("types.zig");
const TargetEnv = types.TargetEnv;

const TokKind = enum {
    ident,
    str,
    lparen,
    rparen,
    op_eq,
    op_ne,
    op_le,
    op_ge,
    op_lt,
    op_gt,
    op_compat,
    op_arb_eq,
    kw_and,
    kw_or,
    kw_in,
    kw_not,
    eof,
};

const Token = struct {
    kind: TokKind,
    text: []const u8 = "",
};

const Lexer = struct {
    src: []const u8,
    pos: usize = 0,

    fn skipWs(self: *Lexer) void {
        while (self.pos < self.src.len) : (self.pos += 1) {
            const c = self.src[self.pos];
            if (c != ' ' and c != '\t' and c != '\r' and c != '\n') break;
        }
    }

    fn tok(self: *Lexer, kind: TokKind, text: []const u8, advance_by: usize) Token {
        self.pos += advance_by;
        return .{ .kind = kind, .text = text };
    }

    fn next(self: *Lexer) !Token {
        self.skipWs();
        if (self.pos >= self.src.len) return .{ .kind = .eof };
        const c = self.src[self.pos];
        switch (c) {
            '(' => return self.tok(.lparen, "(", 1),
            ')' => return self.tok(.rparen, ")", 1),
            '\'', '"' => {
                self.pos += 1;
                const start = self.pos;
                while (self.pos < self.src.len and self.src[self.pos] != c) : (self.pos += 1) {}
                if (self.pos >= self.src.len) return error.InvalidMarkerSyntax;
                const slice = self.src[start..self.pos];
                return self.tok(.str, slice, 1);
            },
            '=' => {
                if (self.pos + 2 < self.src.len and self.src[self.pos + 1] == '=' and self.src[self.pos + 2] == '=') return self.tok(.op_arb_eq, "===", 3);
                if (self.pos + 1 < self.src.len and self.src[self.pos + 1] == '=') return self.tok(.op_eq, "==", 2);
                return error.InvalidMarkerSyntax;
            },
            '!' => if (self.pos + 1 < self.src.len and self.src[self.pos + 1] == '=') return self.tok(.op_ne, "!=", 2) else return error.InvalidMarkerSyntax,
            '~' => if (self.pos + 1 < self.src.len and self.src[self.pos + 1] == '=') return self.tok(.op_compat, "~=", 2) else return error.InvalidMarkerSyntax,
            '<' => if (self.pos + 1 < self.src.len and self.src[self.pos + 1] == '=') return self.tok(.op_le, "<=", 2) else return self.tok(.op_lt, "<", 1),
            '>' => if (self.pos + 1 < self.src.len and self.src[self.pos + 1] == '=') return self.tok(.op_ge, ">=", 2) else return self.tok(.op_gt, ">", 1),
            else => {
                if (!std.ascii.isAlphabetic(c) and c != '_' and c != '.') return error.InvalidMarkerSyntax;
                const start = self.pos;
                while (self.pos < self.src.len and (std.ascii.isAlphanumeric(self.src[self.pos]) or self.src[self.pos] == '_' or self.src[self.pos] == '.')) : (self.pos += 1) {}
                const word = self.src[start..self.pos];
                const kind: TokKind = if (std.mem.eql(u8, word, "and")) .kw_and else if (std.mem.eql(u8, word, "or")) .kw_or else if (std.mem.eql(u8, word, "in")) .kw_in else if (std.mem.eql(u8, word, "not")) .kw_not else .ident;
                return .{ .kind = kind, .text = word };
            },
        }
    }
};

const Operand = struct {
    val: []const u8,
    is_version: bool,
    is_extra: bool,
};

const VerTuple = struct {
    maj: u32 = 0,
    min: u32 = 0,
    patch: u32 = 0,
    pre_rank: u8 = 3, // 0=a, 1=b, 2=rc, 3=final
    pre_num: u32 = 0,
    star_parts: u8 = 0,
    has_star: bool = false,
};

fn parseVerTuple(raw: []const u8) ?VerTuple {
    const s = std.mem.trim(u8, raw, " \t\r\n");
    if (s.len == 0) return null;
    var out = VerTuple{};
    var segs = std.mem.splitScalar(u8, s, '.');
    var idx: u8 = 0;
    while (segs.next()) |seg| : (idx += 1) {
        if (std.mem.eql(u8, seg, "*")) {
            if (idx == 0) return null;
            out.has_star = true;
            out.star_parts = idx;
            return out;
        }
        var d_end: usize = 0;
        while (d_end < seg.len and std.ascii.isDigit(seg[d_end])) : (d_end += 1) {}
        if (d_end == 0) return null;
        const num = std.fmt.parseInt(u32, seg[0..d_end], 10) catch return null;
        switch (idx) {
            0 => out.maj = num,
            1 => out.min = num,
            2 => out.patch = num,
            else => {},
        }
        if (d_end < seg.len) {
            const tail = seg[d_end..];
            if (std.mem.startsWith(u8, tail, "rc")) {
                out.pre_rank = 2;
                out.pre_num = std.fmt.parseInt(u32, tail[2..], 10) catch 0;
            } else if (tail[0] == 'b') {
                out.pre_rank = 1;
                out.pre_num = std.fmt.parseInt(u32, tail[1..], 10) catch 0;
            } else if (tail[0] == 'a') {
                out.pre_rank = 0;
                out.pre_num = std.fmt.parseInt(u32, tail[1..], 10) catch 0;
            }
        }
    }
    out.star_parts = if (idx > 3) 3 else idx;
    return out;
}

fn orderVerTuple(a: VerTuple, b: VerTuple) std.math.Order {
    const pairs = [_][2]u32{
        .{ a.maj, b.maj },
        .{ a.min, b.min },
        .{ a.patch, b.patch },
        .{ a.pre_rank, b.pre_rank },
        .{ a.pre_num, b.pre_num },
    };
    for (pairs) |p| {
        if (p[0] < p[1]) return .lt;
        if (p[0] > p[1]) return .gt;
    }
    return .eq;
}

fn matchStarPrefix(val: VerTuple, pat: VerTuple) bool {
    return switch (pat.star_parts) {
        1 => val.maj == pat.maj,
        2 => val.maj == pat.maj and val.min == pat.min,
        else => val.maj == pat.maj and val.min == pat.min and val.patch == pat.patch,
    };
}

fn compareVersions(lhs_raw: []const u8, rhs_raw: []const u8, op: TokKind) ?bool {
    const a = parseVerTuple(lhs_raw) orelse return null;
    const b = parseVerTuple(rhs_raw) orelse return null;
    if (op == .op_eq and b.has_star) return matchStarPrefix(a, b);
    if (op == .op_ne and b.has_star) return !matchStarPrefix(a, b);
    if (op == .op_eq and a.has_star) return matchStarPrefix(b, a);
    if (op == .op_ne and a.has_star) return !matchStarPrefix(b, a);
    if (op == .op_compat) {
        if (orderVerTuple(a, b) == .lt) return false;
        const ceil = if (b.star_parts <= 2)
            VerTuple{ .maj = b.maj + 1, .pre_rank = 0 }
        else
            VerTuple{ .maj = b.maj, .min = b.min + 1, .pre_rank = 0 };
        return orderVerTuple(a, ceil) == .lt;
    }
    const ord = orderVerTuple(a, b);
    return switch (op) {
        .op_eq => ord == .eq,
        .op_ne => ord != .eq,
        .op_lt => ord == .lt,
        .op_le => ord == .lt or ord == .eq,
        .op_gt => ord == .gt,
        .op_ge => ord == .gt or ord == .eq,
        else => null,
    };
}

const Parser = struct {
    lex: Lexer,
    cur: Token,
    env: TargetEnv,
    py_ver_str: []const u8,
    py_full_str: []const u8,

    fn advance(self: *Parser) !Token {
        const prev = self.cur;
        self.cur = try self.lex.next();
        return prev;
    }

    fn resolveEnvVar(self: *const Parser, name: []const u8) !Operand {
        if (std.mem.eql(u8, name, "extra")) return .{ .val = "", .is_version = false, .is_extra = true };
        const os = self.env.os;
        const is_win = std.mem.eql(u8, os, "win32") or std.mem.eql(u8, os, "windows");
        const is_mac = std.mem.eql(u8, os, "macosx") or std.mem.eql(u8, os, "darwin");
        if (std.mem.eql(u8, name, "os_name")) return .{ .val = if (is_win) "nt" else "posix", .is_version = false, .is_extra = false };
        if (std.mem.eql(u8, name, "sys_platform")) return .{ .val = if (is_win) "win32" else if (is_mac) "darwin" else "linux", .is_version = false, .is_extra = false };
        if (std.mem.eql(u8, name, "platform_system")) return .{ .val = if (is_win) "Windows" else if (is_mac) "Darwin" else "Linux", .is_version = false, .is_extra = false };
        if (std.mem.eql(u8, name, "platform_machine")) return .{ .val = self.env.arch, .is_version = false, .is_extra = false };
        if (std.mem.eql(u8, name, "platform_release")) return .{ .val = self.env.plat_release, .is_version = false, .is_extra = false };
        if (std.mem.eql(u8, name, "platform_version")) return .{ .val = self.env.plat_version, .is_version = false, .is_extra = false };
        if (std.mem.eql(u8, name, "implementation_name")) return .{ .val = self.env.impl_name, .is_version = false, .is_extra = false };
        if (std.mem.eql(u8, name, "platform_python_implementation")) return .{ .val = self.env.plat_py_impl, .is_version = false, .is_extra = false };
        if (std.mem.eql(u8, name, "python_version")) return .{ .val = self.py_ver_str, .is_version = true, .is_extra = false };
        if (std.mem.eql(u8, name, "python_full_version") or std.mem.eql(u8, name, "implementation_version")) return .{ .val = self.py_full_str, .is_version = true, .is_extra = false };
        return error.UnknownMarkerVar;
    }

    fn parseOperand(self: *Parser) !Operand {
        const tok = try self.advance();
        return switch (tok.kind) {
            .str => .{ .val = tok.text, .is_version = false, .is_extra = false },
            .ident => try self.resolveEnvVar(tok.text),
            else => error.InvalidMarkerSyntax,
        };
    }

    fn evalComp(lhs: Operand, op: TokKind, negate_in: bool, rhs: Operand) !bool {
        if (lhs.is_extra or rhs.is_extra) return false;

        if (op == .kw_in) {
            const contained = std.mem.indexOf(u8, rhs.val, lhs.val) != null;
            return if (negate_in) !contained else contained;
        }
        if (op == .op_arb_eq) {
            return std.mem.eql(u8, lhs.val, rhs.val);
        }
        if (lhs.is_version or rhs.is_version) {
            return compareVersions(lhs.val, rhs.val, op) orelse error.InvalidMarkerSyntax;
        }
        const ord = std.mem.order(u8, lhs.val, rhs.val);
        return switch (op) {
            .op_eq => ord == .eq,
            .op_ne => ord != .eq,
            .op_lt => ord == .lt,
            .op_le => ord == .lt or ord == .eq,
            .op_gt => ord == .gt,
            .op_ge => ord == .gt or ord == .eq,
            .op_compat => compareVersions(lhs.val, rhs.val, .op_compat) orelse error.InvalidMarkerSyntax,
            else => error.InvalidMarkerSyntax,
        };
    }

    fn parseItem(self: *Parser, depth: usize) anyerror!bool {
        if (depth > 64) return error.MarkerRecursionLimit;
        if (self.cur.kind == .lparen) {
            _ = try self.advance();
            const val = try self.parseOr(depth + 1);
            if (self.cur.kind != .rparen) return error.InvalidMarkerSyntax;
            _ = try self.advance();
            return val;
        }

        const lhs = try self.parseOperand();
        var negate_in = false;
        if (self.cur.kind == .kw_not) {
            _ = try self.advance();
            if (self.cur.kind != .kw_in) return error.InvalidMarkerSyntax;
            negate_in = true;
        }
        const op_tok = try self.advance();
        switch (op_tok.kind) {
            .op_eq, .op_ne, .op_le, .op_ge, .op_lt, .op_gt, .op_compat, .op_arb_eq, .kw_in => {},
            else => return error.InvalidMarkerSyntax,
        }
        if (negate_in and op_tok.kind != .kw_in) return error.InvalidMarkerSyntax;
        const rhs = try self.parseOperand();
        return evalComp(lhs, op_tok.kind, negate_in, rhs);
    }

    fn parseAnd(self: *Parser, depth: usize) anyerror!bool {
        var acc = try self.parseItem(depth);
        while (self.cur.kind == .kw_and) {
            _ = try self.advance();
            const rhs = try self.parseItem(depth);
            acc = acc and rhs;
        }
        return acc;
    }

    fn parseOr(self: *Parser, depth: usize) anyerror!bool {
        var acc = try self.parseAnd(depth);
        while (self.cur.kind == .kw_or) {
            _ = try self.advance();
            const rhs = try self.parseAnd(depth);
            acc = acc or rhs;
        }
        return acc;
    }
};

pub fn evaluateMarker(marker: []const u8, env: TargetEnv) bool {
    const trimmed = std.mem.trim(u8, marker, " \t\r\n");
    if (trimmed.len == 0) return true;

    const maj = env.py_ver_num / 100;
    const min = env.py_ver_num % 100;
    var ver_buf: [16]u8 = undefined;
    const py_ver_str = std.fmt.bufPrint(&ver_buf, "{d}.{d}", .{ maj, min }) catch return false;

    var full_buf: [32]u8 = undefined;
    const py_full_str = if (env.py_full_ver.len > 0)
        env.py_full_ver
    else
        (std.fmt.bufPrint(&full_buf, "{d}.{d}.0", .{ maj, min }) catch return false);

    var lex = Lexer{ .src = trimmed };
    const first = lex.next() catch return false;
    var p = Parser{
        .lex = lex,
        .cur = first,
        .env = env,
        .py_ver_str = py_ver_str,
        .py_full_str = py_full_str,
    };
    const res = p.parseOr(0) catch return false;
    if (p.cur.kind != .eof) return false;
    return res;
}

test "PEP 508 full marker parser and evaluator" {
    const linux_314 = TargetEnv{
        .py_tag = "cp314",
        .abi_tag = "cp314",
        .py_ver_num = 314,
        .py_full_ver = "3.14.6",
        .is_free_threaded = false,
        .arch = "x86_64",
        .os = "linux",
        .plat_release = "6.8.0-generic",
        .plat_version = "#1 SMP",
    };

    try std.testing.expect(evaluateMarker("python_version >= '3.10' and sys_platform == 'linux'", linux_314));
    try std.testing.expect(evaluateMarker("python_version >= '3.9' and '3.10' <= python_version", linux_314));
    try std.testing.expect(evaluateMarker("python_full_version >= '3.14.5' and python_full_version == '3.14.*'", linux_314));
    try std.testing.expect(evaluateMarker("implementation_name == 'cpython' and platform_python_implementation == 'CPython'", linux_314));
    try std.testing.expect(evaluateMarker("platform_machine in 'x86_64,aarch64' and 'arm' not in platform_machine", linux_314));
    try std.testing.expect(evaluateMarker("(sys_platform == 'win32' or (platform_system == 'Linux' and os_name == 'posix'))", linux_314));
    try std.testing.expect(evaluateMarker("platform_release >= '6.0' and 'SMP' in platform_version", linux_314));
    try std.testing.expect(evaluateMarker("python_version ~= '3.14'", linux_314));
    try std.testing.expect(evaluateMarker("python_version ~= '3.13'", linux_314));
    try std.testing.expect(!evaluateMarker("python_version ~= '3.15'", linux_314));
    try std.testing.expect(!evaluateMarker("python_full_version ~= '3.13.0'", linux_314));
    try std.testing.expect(!evaluateMarker("extra == 'dev'", linux_314));
    try std.testing.expect(!evaluateMarker("'dev' in extra", linux_314));
    try std.testing.expect(!evaluateMarker("unknown_marker == '1'", linux_314));
    try std.testing.expect(!evaluateMarker("sys_platform == 'linux' or unknown_marker == '1'", .{
        .py_tag = "cp314",
        .abi_tag = "cp314",
        .py_ver_num = 314,
        .is_free_threaded = false,
        .arch = "x86_64",
        .os = "win32",
    }));
    try std.testing.expect(!evaluateMarker("(sys_platform == 'linux'", linux_314));
}
