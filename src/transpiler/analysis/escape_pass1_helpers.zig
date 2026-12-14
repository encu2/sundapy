const std = @import("std");
const ast = @import("../../core/ast.zig");

pub fn importBaseName(name: []const u8, alias: ?[]const u8) []const u8 {
    if (alias) |a| return a;
    if (std.mem.endsWith(u8, name, ".zig") or std.mem.endsWith(u8, name, ".h") or std.mem.endsWith(u8, name, ".c")) {
        return std.fs.path.stem(name);
    }
    if (std.mem.indexOfScalar(u8, name, '.')) |dot| return name[0..dot];
    return name;
}

pub fn collectImportShadows(node: *ast.Node, shadows: *std.StringHashMap(bool)) anyerror!void {
    switch (node.*) {
        .import_stmt => |i| {
            try shadows.put(importBaseName(i.name, i.alias), true);
            if (std.mem.indexOfScalar(u8, i.name, '.')) |dot| try shadows.put(i.name[0..dot], true) else try shadows.put(i.name, true);
        },
        .from_import => |f| {
            const target = if (f.alias) |a| a else f.name;
            if (!std.mem.eql(u8, target, "*")) try shadows.put(target, true);
            const is_dots = std.mem.indexOfNone(u8, f.module, ".") == null;
            const bm = if (std.mem.endsWith(u8, f.module, ".zig") or std.mem.endsWith(u8, f.module, ".h") or std.mem.endsWith(u8, f.module, ".c"))
                std.fs.path.stem(f.module)
            else if (is_dots) f.name else if (std.mem.indexOfScalar(u8, f.module, '.')) |dot| f.module[0..dot] else f.module;
            if (!std.mem.eql(u8, bm, "*")) try shadows.put(bm, true);
        },
        .def_stmt => |d| for (d.body.items) |s| try collectImportShadows(s, shadows),
        .class_stmt => |c| for (c.methods.items) |m| try collectImportShadows(m, shadows),
        .if_stmt => |ifs| {
            for (ifs.then_branch.items) |s| try collectImportShadows(s, shadows);
            for (ifs.elifs.items) |el| for (el.then_branch.items) |s| try collectImportShadows(s, shadows);
            if (ifs.else_branch) |eb| for (eb.items) |s| try collectImportShadows(s, shadows);
        },
        .while_stmt => |w| {
            for (w.body.items) |s| try collectImportShadows(s, shadows);
            if (w.else_body) |eb| for (eb.items) |s| try collectImportShadows(s, shadows);
        },
        .for_stmt => |f| {
            for (f.body.items) |s| try collectImportShadows(s, shadows);
            if (f.else_body) |eb| for (eb.items) |s| try collectImportShadows(s, shadows);
        },
        .with_stmt => |w| for (w.body.items) |s| try collectImportShadows(s, shadows),
        .try_stmt => |t| {
            for (t.body.items) |s| try collectImportShadows(s, shadows);
            for (t.except_clauses.items) |c| for (c.body.items) |s| try collectImportShadows(s, shadows);
            if (t.except_branch) |eb| for (eb.items) |s| try collectImportShadows(s, shadows);
            if (t.else_branch) |eb| for (eb.items) |s| try collectImportShadows(s, shadows);
            if (t.finally_branch) |fb| for (fb.items) |s| try collectImportShadows(s, shadows);
        },
        .match_stmt => |m| for (m.cases.items) |c| for (c.body.items) |s| try collectImportShadows(s, shadows),
        .compound_stmt => |cs| for (cs.items.items) |s| try collectImportShadows(s, shadows),
        else => {},
    }
}

pub fn collectDefGlobals(body: []const *ast.Node, globals: *std.StringHashMap(bool)) anyerror!void {
    for (body) |s| switch (s.*) {
        .global_decl => |gd| {
            var it = std.mem.splitSequence(u8, gd.name, ",");
            while (it.next()) |part| {
                const clean = std.mem.trim(u8, part, " \t\r\n");
                if (clean.len > 0) try globals.put(clean, true);
            }
        },
        .if_stmt => |ifs| {
            try collectDefGlobals(ifs.then_branch.items, globals);
            for (ifs.elifs.items) |el| try collectDefGlobals(el.then_branch.items, globals);
            if (ifs.else_branch) |eb| try collectDefGlobals(eb.items, globals);
        },
        .while_stmt => |w| {
            try collectDefGlobals(w.body.items, globals);
            if (w.else_body) |eb| try collectDefGlobals(eb.items, globals);
        },
        .for_stmt => |f| {
            try collectDefGlobals(f.body.items, globals);
            if (f.else_body) |eb| try collectDefGlobals(eb.items, globals);
        },
        .with_stmt => |w| try collectDefGlobals(w.body.items, globals),
        .try_stmt => |t| {
            try collectDefGlobals(t.body.items, globals);
            for (t.except_clauses.items) |c| try collectDefGlobals(c.body.items, globals);
            if (t.except_branch) |eb| try collectDefGlobals(eb.items, globals);
            if (t.else_branch) |eb| try collectDefGlobals(eb.items, globals);
            if (t.finally_branch) |fb| try collectDefGlobals(fb.items, globals);
        },
        .match_stmt => |m| for (m.cases.items) |c| try collectDefGlobals(c.body.items, globals),
        .compound_stmt => |cs| try collectDefGlobals(cs.items.items, globals),
        else => {},
    };
}

fn skipFStrQuote(s: []const u8, start: usize) usize {
    const q = s[start];
    if (start + 2 < s.len and s[start + 1] == q and s[start + 2] == q) {
        var j = start + 3;
        while (j + 2 < s.len) {
            if (s[j] == '\\' and j + 1 < s.len) { j += 2; continue; }
            if (s[j] == q and s[j + 1] == q and s[j + 2] == q) return j + 3;
            j += 1;
        }
        return s.len;
    }
    var j = start + 1;
    while (j < s.len) {
        if (s[j] == '\\' and j + 1 < s.len) { j += 2; continue; }
        if (s[j] == q) return j + 1;
        j += 1;
    }
    return s.len;
}

pub fn scanFStringWalrus(allocator: std.mem.Allocator, text: []const u8, ctx: anytype, in_fn: bool) anyerror!void {
    if (std.mem.indexOf(u8, text, ":=") == null) return;
    const Lexer = @import("../../lexer/lexer.zig").Lexer;
    const Parser = @import("../../parser/parser.zig").Parser;
    var i: usize = 0;
    while (i < text.len) : (i += 1) {
        if (text[i] != '{') continue;
        if (i + 1 < text.len and text[i + 1] == '{') { i += 1; continue; }
        const expr_start = i + 1;
        var depth: usize = 1;
        i += 1;
        while (i < text.len and depth > 0) {
            if (text[i] == '"' or text[i] == '\'') { i = skipFStrQuote(text, i); continue; }
            if (text[i] == '{') depth += 1 else if (text[i] == '}') {
                depth -= 1;
                if (depth == 0) break;
            }
            i += 1;
        }
        if (i >= text.len or text[i] != '}') break;
        const raw = text[expr_start..i];
        if (std.mem.indexOf(u8, raw, ":=") == null) continue;
        var actual = raw;
        var bp: usize = 0;
        var bb: usize = 0;
        var bc: usize = 0;
        var vi: usize = 0;
        while (vi < raw.len) {
            const ch = raw[vi];
            if (ch == '"' or ch == '\'') { vi = skipFStrQuote(raw, vi); continue; }
            if (ch == '(') bp += 1 else if (ch == ')') { if (bp > 0) bp -= 1; } else if (ch == '[') bb += 1 else if (ch == ']') { if (bb > 0) bb -= 1; } else if (ch == '{') bc += 1 else if (ch == '}') { if (bc > 0) bc -= 1; } else if (bp == 0 and bb == 0 and bc == 0) {
                if (ch == ':' and !(vi + 1 < raw.len and raw[vi + 1] == '=')) { actual = raw[0..vi]; break; }
                if (ch == '!' and vi + 1 < raw.len and (raw[vi + 1] == 'r' or raw[vi + 1] == 's' or raw[vi + 1] == 'a')) { actual = raw[0..vi]; break; }
            }
            vi += 1;
        }
        const trimmed = std.mem.trim(u8, actual, " \t\r\n");
        if (trimmed.len == 0) continue;
        var sub_lexer = Lexer.init(allocator, trimmed);
        defer sub_lexer.deinit();
        var sub_parser = Parser.initQuiet(allocator, &sub_lexer);
        if (sub_parser.parseExpr(.none)) |expr_node| {
            try ctx.visit(expr_node, true, in_fn);
        } else |_| {}
    }
}
