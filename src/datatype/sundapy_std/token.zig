const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

pub const ENDMARKER: i64 = 0;
pub const NAME: i64 = 1;
pub const NUMBER: i64 = 2;
pub const STRING: i64 = 3;
pub const NEWLINE: i64 = 4;
pub const INDENT: i64 = 5;
pub const DEDENT: i64 = 6;
pub const LPAR: i64 = 7;
pub const RPAR: i64 = 8;
pub const LSQB: i64 = 9;
pub const SQBR: i64 = 9;
pub const RSQB: i64 = 10;
pub const COLON: i64 = 11;
pub const COMMA: i64 = 12;
pub const SEMI: i64 = 13;
pub const PLUS: i64 = 14;
pub const MINUS: i64 = 15;
pub const STAR: i64 = 16;
pub const SLASH: i64 = 17;
pub const VBAR: i64 = 18;
pub const AMPER: i64 = 19;
pub const LESS: i64 = 20;
pub const GREATER: i64 = 21;
pub const EQUAL: i64 = 22;
pub const DOT: i64 = 23;
pub const PERCENT: i64 = 24;
pub const LBRACE: i64 = 25;
pub const RBRACE: i64 = 26;
pub const EQEQUAL: i64 = 27;
pub const NOTEQUAL: i64 = 28;
pub const LESSEQUAL: i64 = 29;
pub const GREATEREQUAL: i64 = 30;
pub const TILDE: i64 = 31;
pub const CIRCUMFLEX: i64 = 32;
pub const LEFTSHIFT: i64 = 33;
pub const RIGHTSHIFT: i64 = 34;
pub const DOUBLESTAR: i64 = 35;
pub const PLUSEQUAL: i64 = 36;
pub const MINEQUAL: i64 = 37;
pub const STAREQUAL: i64 = 38;
pub const SLASHEQUAL: i64 = 39;
pub const PERCENTEQUAL: i64 = 40;
pub const AMPEREQUAL: i64 = 41;
pub const VBAREQUAL: i64 = 42;
pub const CIRCUMFLEXEQUAL: i64 = 43;
pub const LEFTSHIFTEQUAL: i64 = 44;
pub const RIGHTSHIFTEQUAL: i64 = 45;
pub const DOUBLESTAREQUAL: i64 = 46;
pub const DOUBLESLASH: i64 = 47;
pub const DOUBLESLASHEQUAL: i64 = 48;
pub const AT: i64 = 49;
pub const ATEQUAL: i64 = 50;
pub const RARROW: i64 = 51;
pub const ELLIPSIS: i64 = 52;
pub const COLONEQUAL: i64 = 53;
pub const OP: i64 = 54;
pub const AWAIT: i64 = 55;
pub const ASYNC: i64 = 56;
pub const TYPE_IGNORE: i64 = 57;
pub const TYPE_COMMENT: i64 = 58;
pub const SOFT_KEYWORD: i64 = 59;
pub const FSTRING_START: i64 = 60;
pub const FSTRING_MIDDLE: i64 = 61;
pub const FSTRING_END: i64 = 62;
pub const COMMENT: i64 = 63;
pub const NL: i64 = 64;
pub const ERRORTOKEN: i64 = 65;
pub const ENCODING: i64 = 66;
pub const N_TOKENS: i64 = 67;
pub const NT_OFFSET: i64 = 256;

pub fn ISTERMINAL(x: anytype) bool {
    const val = Dynamic.fromAny(x).toInt();
    return val < NT_OFFSET;
}

pub fn ISNONTERMINAL(x: anytype) bool {
    const val = Dynamic.fromAny(x).toInt();
    return val >= NT_OFFSET;
}

pub fn ISEOF(x: anytype) bool {
    const val = Dynamic.fromAny(x).toInt();
    return val == ENDMARKER;
}

pub fn exact_type(tok: anytype) i64 {
    return Dynamic.fromAny(tok).toInt();
}

pub fn get_tok_name() Dynamic {
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    const names = [_]struct { code: i64, name: []const u8 }{
        .{ .code = ENDMARKER, .name = "ENDMARKER" },
        .{ .code = NAME, .name = "NAME" },
        .{ .code = NUMBER, .name = "NUMBER" },
        .{ .code = STRING, .name = "STRING" },
        .{ .code = NEWLINE, .name = "NEWLINE" },
        .{ .code = INDENT, .name = "INDENT" },
        .{ .code = DEDENT, .name = "DEDENT" },
        .{ .code = LPAR, .name = "LPAR" },
        .{ .code = RPAR, .name = "RPAR" },
        .{ .code = LSQB, .name = "LSQB" },
        .{ .code = RSQB, .name = "RSQB" },
        .{ .code = COLON, .name = "COLON" },
        .{ .code = COMMA, .name = "COMMA" },
        .{ .code = SEMI, .name = "SEMI" },
        .{ .code = PLUS, .name = "PLUS" },
        .{ .code = MINUS, .name = "MINUS" },
        .{ .code = STAR, .name = "STAR" },
        .{ .code = SLASH, .name = "SLASH" },
        .{ .code = VBAR, .name = "VBAR" },
        .{ .code = AMPER, .name = "AMPER" },
        .{ .code = LESS, .name = "LESS" },
        .{ .code = GREATER, .name = "GREATER" },
        .{ .code = EQUAL, .name = "EQUAL" },
        .{ .code = DOT, .name = "DOT" },
        .{ .code = PERCENT, .name = "PERCENT" },
        .{ .code = LBRACE, .name = "LBRACE" },
        .{ .code = RBRACE, .name = "RBRACE" },
        .{ .code = EQEQUAL, .name = "EQEQUAL" },
        .{ .code = NOTEQUAL, .name = "NOTEQUAL" },
        .{ .code = LESSEQUAL, .name = "LESSEQUAL" },
        .{ .code = GREATEREQUAL, .name = "GREATEREQUAL" },
        .{ .code = TILDE, .name = "TILDE" },
        .{ .code = CIRCUMFLEX, .name = "CIRCUMFLEX" },
        .{ .code = LEFTSHIFT, .name = "LEFTSHIFT" },
        .{ .code = RIGHTSHIFT, .name = "RIGHTSHIFT" },
        .{ .code = DOUBLESTAR, .name = "DOUBLESTAR" },
        .{ .code = PLUSEQUAL, .name = "PLUSEQUAL" },
        .{ .code = MINEQUAL, .name = "MINEQUAL" },
        .{ .code = STAREQUAL, .name = "STAREQUAL" },
        .{ .code = SLASHEQUAL, .name = "SLASHEQUAL" },
        .{ .code = PERCENTEQUAL, .name = "PERCENTEQUAL" },
        .{ .code = AMPEREQUAL, .name = "AMPEREQUAL" },
        .{ .code = VBAREQUAL, .name = "VBAREQUAL" },
        .{ .code = CIRCUMFLEXEQUAL, .name = "CIRCUMFLEXEQUAL" },
        .{ .code = LEFTSHIFTEQUAL, .name = "LEFTSHIFTEQUAL" },
        .{ .code = RIGHTSHIFTEQUAL, .name = "RIGHTSHIFTEQUAL" },
        .{ .code = DOUBLESTAREQUAL, .name = "DOUBLESTAREQUAL" },
        .{ .code = DOUBLESLASH, .name = "DOUBLESLASH" },
        .{ .code = DOUBLESLASHEQUAL, .name = "DOUBLESLASHEQUAL" },
        .{ .code = AT, .name = "AT" },
        .{ .code = ATEQUAL, .name = "ATEQUAL" },
        .{ .code = RARROW, .name = "RARROW" },
        .{ .code = ELLIPSIS, .name = "ELLIPSIS" },
        .{ .code = COLONEQUAL, .name = "COLONEQUAL" },
        .{ .code = OP, .name = "OP" },
        .{ .code = AWAIT, .name = "AWAIT" },
        .{ .code = ASYNC, .name = "ASYNC" },
        .{ .code = COMMENT, .name = "COMMENT" },
        .{ .code = NL, .name = "NL" },
        .{ .code = ERRORTOKEN, .name = "ERRORTOKEN" },
        .{ .code = ENCODING, .name = "ENCODING" },
    };
    for (names) |item| {
        _ = d.setDynamicItem(Dynamic.initInt(item.code), Dynamic.initStr(item.name)) catch {};
    }
    return d;
}

fn dyn_ISTERMINAL(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len == 0) return Dynamic.initBool(false);
    return Dynamic.initBool(ISTERMINAL(a[0]));
}

fn dyn_ISNONTERMINAL(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len == 0) return Dynamic.initBool(false);
    return Dynamic.initBool(ISNONTERMINAL(a[0]));
}

fn dyn_ISEOF(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len == 0) return Dynamic.initBool(false);
    return Dynamic.initBool(ISEOF(a[0]));
}

fn dyn_exact_type(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len == 0) return Dynamic.initInt(0);
    return Dynamic.initInt(exact_type(a[0]));
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "ENDMARKER")) return Dynamic.initInt(ENDMARKER);
    if (std.mem.eql(u8, attr, "NAME")) return Dynamic.initInt(NAME);
    if (std.mem.eql(u8, attr, "NUMBER")) return Dynamic.initInt(NUMBER);
    if (std.mem.eql(u8, attr, "STRING")) return Dynamic.initInt(STRING);
    if (std.mem.eql(u8, attr, "NEWLINE")) return Dynamic.initInt(NEWLINE);
    if (std.mem.eql(u8, attr, "INDENT")) return Dynamic.initInt(INDENT);
    if (std.mem.eql(u8, attr, "DEDENT")) return Dynamic.initInt(DEDENT);
    if (std.mem.eql(u8, attr, "LPAR")) return Dynamic.initInt(LPAR);
    if (std.mem.eql(u8, attr, "RPAR")) return Dynamic.initInt(RPAR);
    if (std.mem.eql(u8, attr, "LSQB")) return Dynamic.initInt(LSQB);
    if (std.mem.eql(u8, attr, "SQBR")) return Dynamic.initInt(SQBR);
    if (std.mem.eql(u8, attr, "RSQB")) return Dynamic.initInt(RSQB);
    if (std.mem.eql(u8, attr, "COLON")) return Dynamic.initInt(COLON);
    if (std.mem.eql(u8, attr, "COMMA")) return Dynamic.initInt(COMMA);
    if (std.mem.eql(u8, attr, "SEMI")) return Dynamic.initInt(SEMI);
    if (std.mem.eql(u8, attr, "PLUS")) return Dynamic.initInt(PLUS);
    if (std.mem.eql(u8, attr, "MINUS")) return Dynamic.initInt(MINUS);
    if (std.mem.eql(u8, attr, "STAR")) return Dynamic.initInt(STAR);
    if (std.mem.eql(u8, attr, "SLASH")) return Dynamic.initInt(SLASH);
    if (std.mem.eql(u8, attr, "VBAR")) return Dynamic.initInt(VBAR);
    if (std.mem.eql(u8, attr, "AMPER")) return Dynamic.initInt(AMPER);
    if (std.mem.eql(u8, attr, "LESS")) return Dynamic.initInt(LESS);
    if (std.mem.eql(u8, attr, "GREATER")) return Dynamic.initInt(GREATER);
    if (std.mem.eql(u8, attr, "EQUAL")) return Dynamic.initInt(EQUAL);
    if (std.mem.eql(u8, attr, "DOT")) return Dynamic.initInt(DOT);
    if (std.mem.eql(u8, attr, "PERCENT")) return Dynamic.initInt(PERCENT);
    if (std.mem.eql(u8, attr, "LBRACE")) return Dynamic.initInt(LBRACE);
    if (std.mem.eql(u8, attr, "RBRACE")) return Dynamic.initInt(RBRACE);
    if (std.mem.eql(u8, attr, "EQEQUAL")) return Dynamic.initInt(EQEQUAL);
    if (std.mem.eql(u8, attr, "NOTEQUAL")) return Dynamic.initInt(NOTEQUAL);
    if (std.mem.eql(u8, attr, "LESSEQUAL")) return Dynamic.initInt(LESSEQUAL);
    if (std.mem.eql(u8, attr, "GREATEREQUAL")) return Dynamic.initInt(GREATEREQUAL);
    if (std.mem.eql(u8, attr, "TILDE")) return Dynamic.initInt(TILDE);
    if (std.mem.eql(u8, attr, "CIRCUMFLEX")) return Dynamic.initInt(CIRCUMFLEX);
    if (std.mem.eql(u8, attr, "LEFTSHIFT")) return Dynamic.initInt(LEFTSHIFT);
    if (std.mem.eql(u8, attr, "RIGHTSHIFT")) return Dynamic.initInt(RIGHTSHIFT);
    if (std.mem.eql(u8, attr, "DOUBLESTAR")) return Dynamic.initInt(DOUBLESTAR);
    if (std.mem.eql(u8, attr, "PLUSEQUAL")) return Dynamic.initInt(PLUSEQUAL);
    if (std.mem.eql(u8, attr, "MINEQUAL")) return Dynamic.initInt(MINEQUAL);
    if (std.mem.eql(u8, attr, "STAREQUAL")) return Dynamic.initInt(STAREQUAL);
    if (std.mem.eql(u8, attr, "SLASHEQUAL")) return Dynamic.initInt(SLASHEQUAL);
    if (std.mem.eql(u8, attr, "PERCENTEQUAL")) return Dynamic.initInt(PERCENTEQUAL);
    if (std.mem.eql(u8, attr, "AMPEREQUAL")) return Dynamic.initInt(AMPEREQUAL);
    if (std.mem.eql(u8, attr, "VBAREQUAL")) return Dynamic.initInt(VBAREQUAL);
    if (std.mem.eql(u8, attr, "CIRCUMFLEXEQUAL")) return Dynamic.initInt(CIRCUMFLEXEQUAL);
    if (std.mem.eql(u8, attr, "LEFTSHIFTEQUAL")) return Dynamic.initInt(LEFTSHIFTEQUAL);
    if (std.mem.eql(u8, attr, "RIGHTSHIFTEQUAL")) return Dynamic.initInt(RIGHTSHIFTEQUAL);
    if (std.mem.eql(u8, attr, "DOUBLESTAREQUAL")) return Dynamic.initInt(DOUBLESTAREQUAL);
    if (std.mem.eql(u8, attr, "DOUBLESLASH")) return Dynamic.initInt(DOUBLESLASH);
    if (std.mem.eql(u8, attr, "DOUBLESLASHEQUAL")) return Dynamic.initInt(DOUBLESLASHEQUAL);
    if (std.mem.eql(u8, attr, "AT")) return Dynamic.initInt(AT);
    if (std.mem.eql(u8, attr, "ATEQUAL")) return Dynamic.initInt(ATEQUAL);
    if (std.mem.eql(u8, attr, "RARROW")) return Dynamic.initInt(RARROW);
    if (std.mem.eql(u8, attr, "ELLIPSIS")) return Dynamic.initInt(ELLIPSIS);
    if (std.mem.eql(u8, attr, "COLONEQUAL")) return Dynamic.initInt(COLONEQUAL);
    if (std.mem.eql(u8, attr, "OP")) return Dynamic.initInt(OP);
    if (std.mem.eql(u8, attr, "AWAIT")) return Dynamic.initInt(AWAIT);
    if (std.mem.eql(u8, attr, "ASYNC")) return Dynamic.initInt(ASYNC);
    if (std.mem.eql(u8, attr, "COMMENT")) return Dynamic.initInt(COMMENT);
    if (std.mem.eql(u8, attr, "NL")) return Dynamic.initInt(NL);
    if (std.mem.eql(u8, attr, "ERRORTOKEN")) return Dynamic.initInt(ERRORTOKEN);
    if (std.mem.eql(u8, attr, "ENCODING")) return Dynamic.initInt(ENCODING);
    if (std.mem.eql(u8, attr, "N_TOKENS")) return Dynamic.initInt(N_TOKENS);
    if (std.mem.eql(u8, attr, "NT_OFFSET")) return Dynamic.initInt(NT_OFFSET);
    if (std.mem.eql(u8, attr, "tok_name")) return get_tok_name();
    if (std.mem.eql(u8, attr, "ISTERMINAL")) return Dynamic{ .value = .{ .func_type_slice = dyn_ISTERMINAL } };
    if (std.mem.eql(u8, attr, "ISNONTERMINAL")) return Dynamic{ .value = .{ .func_type_slice = dyn_ISNONTERMINAL } };
    if (std.mem.eql(u8, attr, "ISEOF")) return Dynamic{ .value = .{ .func_type_slice = dyn_ISEOF } };
    if (std.mem.eql(u8, attr, "exact_type")) return Dynamic{ .value = .{ .func_type_slice = dyn_exact_type } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
