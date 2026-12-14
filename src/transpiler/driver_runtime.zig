const std = @import("std");

// ============================================================================
// Slim Runtime Header & Alias Emitter
// Moves all shared runtime dispatch helpers out of generated `.zig` modules
// into embedded `datatype/rt_strict.zig` and `datatype/rt_dyn.zig`, keeping
// transpiled user code compact and 1:1 readable with the Python source.
// ============================================================================

inline fn isIdentChar(c: u8) bool {
    return (c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z') or (c >= '0' and c <= '9') or c == '_';
}

inline fn isDotAllowed(body: []const u8, idx: usize) bool {
    if (idx == 0 or body[idx - 1] != '.') return true;
    const prefix = "_sundapy_mod.";
    return idx >= prefix.len and std.mem.eql(u8, body[idx - prefix.len .. idx], prefix);
}

fn findCodeToken(body: []const u8, needle: []const u8, require_bounds: bool, reject_dot: bool) bool {
    if (needle.len == 0 or body.len < needle.len) return false;
    const is_escaped_ident = needle.len >= 3 and needle[0] == '@' and needle[1] == '"';
    var i: usize = 0;
    while (i < body.len) {
        const c = body[i];
        if (c == '/' and i + 1 < body.len and body[i + 1] == '/') {
            i += 2;
            while (i < body.len and body[i] != '\n') : (i += 1) {}
            continue;
        }
        if (c == '\\' and i + 1 < body.len and body[i + 1] == '\\') {
            i += 2;
            while (i < body.len and body[i] != '\n') : (i += 1) {}
            continue;
        }
        if (c == '@' and i + 1 < body.len and body[i + 1] == '"') {
            var j = i + 2;
            while (j < body.len and body[j] != '"') : (j += 1) {
                if (body[j] == '\\' and j + 1 < body.len) j += 1;
            }
            const end = @min(body.len, j + 1);
            if (is_escaped_ident and std.mem.eql(u8, body[i..end], needle)) {
                if (!reject_dot or isDotAllowed(body, i)) return true;
            }
            i = end;
            continue;
        }
        if (c == '"' or c == '\'') {
            const q = c;
            i += 1;
            while (i < body.len and body[i] != q) : (i += 1) {
                if (body[i] == '\\' and i + 1 < body.len) i += 1;
            }
            if (i < body.len) i += 1;
            continue;
        }
        if (!is_escaped_ident and i + needle.len <= body.len and std.mem.eql(u8, body[i .. i + needle.len], needle)) {
            const left_ok = !require_bounds or (i == 0) or !isIdentChar(body[i - 1]);
            const end = i + needle.len;
            const right_ok = !require_bounds or (end == body.len) or !isIdentChar(body[end]);
            const dot_ok = !reject_dot or isDotAllowed(body, i);
            if (left_ok and right_ok and dot_ok) return true;
        }
        i += 1;
    }
    return false;
}

pub fn hasIdent(body: []const u8, ident: []const u8) bool {
    return findCodeToken(body, ident, true, false);
}

pub fn hasBareIdent(body: []const u8, ident: []const u8) bool {
    return findCodeToken(body, ident, true, true);
}

pub fn hasRef(body: []const u8, sym: []const u8) bool {
    return findCodeToken(body, sym, false, false);
}

const dyn_trigger_syms = [_][]const u8{
    "_sundapy_wrap(",       "_sundapy_call(",        "_sundapy_getattr(",
    "_sundapy_setattr(",    "_sundapy_construct(",   "_sundapy_method_call(",
    "_sundapy_mod_call(",   "_sundapy_call_extra(",  "_sundapy_binop(",
    "_sundapy_unary(",      "_sundapy_bool(",        "_sundapy_getitem(",
    "_sundapy_setitem(",    "_sundapy_delitem(",     "_sundapy_dyn_1(",
    "_sundapy_dyn_1_alloc(", "_sundapy_dyn_2(",      "_sundapy_as_dyn(",
    "_sundapy_zip(",        "_sundapy_iter_list(",   "_sundapy_assign_to(",
    "_sundapy_imatmul(",    "_rt._sundapy_kw_arg",   "_sundapy_list(",
    "_sundapy_tuple(",      "_sundapy_dict(",        "_sundapy_set(",
    "_sundapy_range(",      "_sundapy_iter(",
};

pub fn usesDynamicRuntime(out: []const u8) bool {
    if (hasRef(out, "dynamic.") or hasBareIdent(out, "Dynamic")) {
        return true;
    }
    for (dyn_trigger_syms) |sym| {
        if (hasRef(out, sym)) return true;
    }
    return false;
}

const shared_rt_syms = [_][]const u8{
    "_sundapy_to_f64",            "_sundapy_pow",                "_sundapy_shl",
    "_sundapy_shr",               "_sundapy_param_type",         "_sundapy_div",
    "_sundapy_to_c_arg",          "_sundapy_cast_param",         "_sundapy_is_str",
    "_sundapy_eq",                "_sundapy_ne",                 "_sundapy_call_strict",
    "_sundapy_construct_strict",  "_sundapy_strict_method_call", "_sundapy_strict_mod_call",
    "_sundapy_strict_abs",        "_sundapy_strict_round",       "_sundapy_strict_round_n", "_sundapy_strict_str",
    "_sundapy_strict_len",        "_sundapy_strict_index",       "_sundapy_strict_slice",
    "_sundapy_strict_setattr",    "_sundapy_strict_setitem",     "_sundapy_strict_getattr",
    "_sundapy_strict_print",      "_sundapy_strict_print_ex",    "_sundapy_strict_flush",
    "_sundapy_strict_float",      "_sundapy_strict_int",         "_sundapy_strict_bool",
    "_sundapy_cast",
    "_sundapy_simd_slice",        "_sundapy_simd_is_num",        "_sundapy_exc_match",
    "_sundapy_abi_fallback",      "_sundapy_strict_matmul",      "_sundapy_strict_binop",
    "_sundapy_strict_unary",      "_sundapyCallDunder",
};

const dyn_rt_syms = [_][]const u8{
    "_sundapy_wrap",        "_sundapy_getattr",    "_sundapy_setattr",
    "_sundapy_construct",   "_sundapy_to_dyn_args", "_sundapy_dyn_call_wb",
    "_sundapy_invoke_fn",   "_sundapy_call",       "_sundapy_call_extra",
    "_sundapy_method_call", "_sundapy_mod_call",   "_sundapy_as_dyn",
    "_sundapy_binop",       "_sundapy_imatmul",    "_sundapy_assign_to",
    "_sundapy_unary",       "_sundapy_bool",       "_sundapy_getitem",
    "_sundapy_setitem",     "_sundapy_delitem",    "_sundapy_dyn_1",
    "_sundapy_iter_list",   "_sundapy_zip",        "_sundapy_dyn_1_alloc",
    "_sundapy_dyn_2",       "_sundapy_list",       "_sundapy_tuple",
    "_sundapy_dict",        "_sundapy_set",        "_sundapy_range",
    "_sundapy_iter",
};

pub fn buildModuleHeader(
    allocator: std.mem.Allocator,
    prefix: []const u8,
    file_path: []const u8,
    pkg: []const u8,
    uses_dynamic: bool,
    is_root: bool,
    body: []const u8,
    global_vars: *const std.StringHashMap(bool),
) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);

    if (!uses_dynamic) {
        try out.appendSlice(allocator, "// Pure static mode (#strict)\n");
        if (hasIdent(body, "_sundapy_arena")) {
            try out.print(allocator, "const _sundapy_arena = @import(\"{s}datatype/arena.zig\");\n", .{prefix});
        }
        if (hasIdent(body, "Dynamic")) try out.appendSlice(allocator, "const Dynamic = void;\n");
        if (hasIdent(body, "_sundapy_mod")) try out.appendSlice(allocator, "const _sundapy_mod = @This();\n");
        if (hasBareIdent(body, "Ellipsis") and !global_vars.contains("Ellipsis")) try out.appendSlice(allocator, "const Ellipsis = void;\n");
        if (hasBareIdent(body, "NotImplemented") and !global_vars.contains("NotImplemented")) try out.appendSlice(allocator, "const NotImplemented = void;\n");
        if (!is_root or hasIdent(body, "__file__")) try out.print(allocator, "pub var __file__: []const u8 = \"{s}\";\n", .{file_path});
        if (!is_root or hasIdent(body, "__package__")) try out.print(allocator, "pub var __package__: []const u8 = \"{s}\";\n", .{pkg});
        if (!is_root or hasIdent(body, "__loader__")) try out.appendSlice(allocator, "pub var __loader__: void = {};\n");
        if (!is_root or hasIdent(body, "__spec__")) try out.appendSlice(allocator, "pub var __spec__: void = {};\n");
        if (!is_root or hasIdent(body, "__doc__")) try out.appendSlice(allocator, "pub var __doc__: void = {};\n");
        return out.toOwnedSlice(allocator);
    }

    const type_names = [_]struct { key: []const u8, decl: []const u8, escaped: bool }{
        .{ .key = "int", .decl = "int", .escaped = false },
        .{ .key = "float", .decl = "@\"float\"", .escaped = true },
        .{ .key = "str", .decl = "str", .escaped = false },
        .{ .key = "bytes", .decl = "bytes", .escaped = false },
        .{ .key = "list", .decl = "list", .escaped = false },
        .{ .key = "tuple", .decl = "tuple", .escaped = false },
        .{ .key = "dict", .decl = "dict", .escaped = false },
        .{ .key = "set", .decl = "set", .escaped = false },
        .{ .key = "bool", .decl = "@\"bool\"", .escaped = true },
    };

    var need_type_alias: [type_names.len]bool = @splat(false);
    var any_type_alias = false;
    for (type_names, 0..) |tn, i| {
        if (global_vars.contains(tn.key)) continue;
        const used = hasBareIdent(body, if (tn.escaped) tn.decl else tn.key);
        if (used) {
            need_type_alias[i] = true;
            any_type_alias = true;
        }
    }

    const need_file = !is_root or hasIdent(body, "__file__");
    const need_pkg = !is_root or hasIdent(body, "__package__");
    const need_loader = !is_root or hasIdent(body, "__loader__");
    const need_spec = !is_root or hasIdent(body, "__spec__");
    const need_doc = !is_root or hasIdent(body, "__doc__");
    const need_ellipsis = hasBareIdent(body, "Ellipsis") and !global_vars.contains("Ellipsis");
    const need_notimpl = hasBareIdent(body, "NotImplemented") and !global_vars.contains("NotImplemented");
    const need_dyn_type = any_type_alias or need_file or need_pkg or need_loader or need_spec or need_doc or hasIdent(body, "Dynamic");
    const need_dyn_mod = is_root or need_dyn_type or need_ellipsis or need_notimpl or hasIdent(body, "dynamic");

    if (hasIdent(body, "_sundapy_arena")) {
        try out.print(allocator, "const _sundapy_arena = @import(\"{s}datatype/arena.zig\");\n", .{prefix});
    }
    if (need_dyn_mod) {
        try out.print(allocator, "const dynamic = @import(\"{s}datatype/dynamic.zig\");\n", .{prefix});
    }
    if (need_dyn_type) try out.appendSlice(allocator, "const Dynamic = dynamic.Dynamic;\n");
    if (hasIdent(body, "_sundapy_mod")) try out.appendSlice(allocator, "const _sundapy_mod = @This();\n");
    for (type_names, 0..) |tn, i| {
        if (need_type_alias[i]) {
            try out.print(allocator, "const {s} = Dynamic.initStr(\"{s}\");\n", .{ tn.decl, tn.key });
        }
    }
    if (need_ellipsis) try out.appendSlice(allocator, "const Ellipsis = dynamic.Ellipsis;\n");
    if (need_notimpl) try out.appendSlice(allocator, "const NotImplemented = dynamic.NotImplemented;\n");
    if (need_file) {
        if (file_path.len > 0)
            try out.print(allocator, "pub var __file__: Dynamic = Dynamic.initStr(\"{s}\");\n", .{file_path})
        else
            try out.appendSlice(allocator, "pub var __file__: Dynamic = Dynamic.initNone();\n");
    }
    if (need_pkg) {
        if (pkg.len > 0)
            try out.print(allocator, "pub var __package__: Dynamic = Dynamic.initStr(\"{s}\");\n", .{pkg})
        else
            try out.appendSlice(allocator, "pub var __package__: Dynamic = Dynamic.initNone();\n");
    }
    if (need_loader) try out.appendSlice(allocator, "pub var __loader__: Dynamic = Dynamic.initNone();\n");
    if (need_spec) try out.appendSlice(allocator, "pub var __spec__: Dynamic = Dynamic.initNone();\n");
    if (need_doc) try out.appendSlice(allocator, "pub var __doc__: Dynamic = Dynamic.initNone();\n");
    return out.toOwnedSlice(allocator);
}

pub fn buildRuntimeHelpers(
    allocator: std.mem.Allocator,
    prefix: []const u8,
    name_str: []const u8,
    uses_dynamic: bool,
    is_root: bool,
    force_strict_flush: bool,
    body: []const u8,
) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);

    if (!is_root or hasIdent(body, "__name__")) {
        try out.print(allocator, "pub const __name__: []const u8 = \"{s}\";\n", .{name_str});
    }

    var aliases: std.ArrayList(u8) = .empty;
    defer aliases.deinit(allocator);

    var need_rt = hasRef(body, "_rt.");
    for (shared_rt_syms) |sym| {
        const force = force_strict_flush and std.mem.eql(u8, sym, "_sundapy_strict_flush");
        if (force or hasIdent(body, sym)) {
            need_rt = true;
            try aliases.print(allocator, "const {s} = _rt.{s};\n", .{ sym, sym });
        }
    }
    if (uses_dynamic) {
        for (dyn_rt_syms) |sym| {
            if (hasIdent(body, sym)) {
                need_rt = true;
                try aliases.print(allocator, "const {s} = _rt.{s};\n", .{ sym, sym });
            }
        }
    }

    if (need_rt) {
        const rt_file = if (uses_dynamic) "datatype/rt_dyn.zig" else "datatype/rt_strict.zig";
        try out.print(allocator, "const _rt = @import(\"{s}{s}\");\n", .{ prefix, rt_file });
        try out.appendSlice(allocator, aliases.items);
    }
    return out.toOwnedSlice(allocator);
}

test "code-aware scanner ignores strings, comments, enum fields, and @This().Dynamic" {
    try std.testing.expect(!usesDynamicRuntime("_sundapy_strict_print(.{\"Wind Dynamics\"});"));
    try std.testing.expect(!usesDynamicRuntime("_sundapy_strict_print(.{\"hello Dynamic world\"});"));
    try std.testing.expect(!usesDynamicRuntime("// uses Dynamic and dynamic.print()\nconst x: i64 = 1;"));
    try std.testing.expect(!usesDynamicRuntime("pub var f_dyn: if (c) @This().Dynamic else void = undefined;"));
    try std.testing.expect(usesDynamicRuntime("var x: Dynamic = undefined;"));
    try std.testing.expect(usesDynamicRuntime("dynamic.print(.{x});"));
    try std.testing.expect(!hasBareIdent("switch (ti) { .int => 1, else => 0 }", "int"));
    try std.testing.expect(hasBareIdent("const t = _sundapy_mod.int;", "int"));
    try std.testing.expect(hasBareIdent("const t = @\"float\";", "@\"float\""));
    try std.testing.expect(!hasBareIdent("const s = \"@\\\"float\\\"\";", "@\"float\""));
}
