const std = @import("std");
const ast = @import("../core/ast.zig");
const EscapeAnalyzer = @import("analysis/escape.zig").EscapeAnalyzer;
const LocalVarInfo = @import("stmt/stmt_local_analysis.zig").LocalVarInfo;

pub const Transpiler = struct {
    allocator: std.mem.Allocator,
    out: std.ArrayList(u8),
    indent_level: usize = 0,
    is_strict: bool = false,
    is_strict_expr: bool = false,
    needs_dynamic: bool = false,
    strict_funcs: ?*std.StringHashMap(bool) = null,
    safe_funcs: ?*std.StringHashMap(bool) = null,
    current_declared_vars: ?*std.StringHashMap(bool) = null,
    local_deinit_vars: ?*std.StringHashMap(bool) = null,
    try_depth: usize = 0,
    current_except_err: ?usize = null,
    label_counter: usize = 0,
    classes: std.StringHashMap(bool),
    class_asts: std.StringHashMap(*ast.Node),
    typed_dicts: std.StringHashMap(*ast.Node),
    type_aliases: std.StringHashMap(bool),
    gen_funcs: std.StringHashMap(bool),
    used_lazy_imports: std.StringHashMap(bool),
    lazy_imports: std.StringHashMap(bool),
    strict_var_types: std.StringHashMap([]const u8),
    strict_fn_rets: std.StringHashMap([]const u8),
    strict_local_types: ?*std.StringHashMap([]const u8) = null,
    fn_local_info: ?*const std.StringHashMap(LocalVarInfo) = null,
    direct_import_modules: std.StringHashMap(bool),
    dyn_vars: std.StringHashMap(bool),
    fn_dyn_vars: ?*std.StringHashMap(bool) = null,
    imported_modules: std.ArrayList([]const u8),
    module_aliases: std.StringHashMap([]const u8),
    scoped_aliases: std.StringHashMap([]const u8),
    c_imported_modules: std.StringHashMap(bool),
    is_root: bool,
    escape_analyzer: EscapeAnalyzer,
    current_func_has_yield: bool = false,
    in_gen_sm: bool = false,
    yield_expr_aliases: ?*const std.AutoHashMap(*ast.Node, []const u8) = null,
    uses_annotations: bool = false,
    has_async_def: bool = false,
    has_properties: bool = false,
    closure_frames: std.ArrayList(usize),
    current_frame_uid: usize = 0,
    destroy_local_closures: bool = false,
    in_defer: bool = false,
    module_globals: ?*std.StringHashMap(bool) = null,
    current_class_mro: []const []const u8 = &.{},
    current_method_owner: []const u8 = "",
    current_type_params: ?[]const u8 = null,
    fn_local_imports: std.StringHashMap(bool),
    module_scope_imports: std.StringHashMap(bool),
    collect_fn_depth: usize = 0,

    depth: usize = 0,
    mod_name: []const u8 = "",
    is_package: bool = false,
    file_path: []const u8 = "",
    source: []const u8 = "",

    pub fn init(allocator: std.mem.Allocator, is_root: bool, mod_name: []const u8, is_package: bool) Transpiler {
        var d_cnt: usize = 0;
        if (mod_name.len > 0) {
            for (mod_name) |c| {
                if (c == '.') d_cnt += 1;
            }
        }
        return Transpiler{
            .allocator = allocator,
            .out = .empty,
            .classes = std.StringHashMap(bool).init(allocator),
            .class_asts = std.StringHashMap(*ast.Node).init(allocator),
            .typed_dicts = std.StringHashMap(*ast.Node).init(allocator),
            .type_aliases = std.StringHashMap(bool).init(allocator),
            .gen_funcs = std.StringHashMap(bool).init(allocator),
            .used_lazy_imports = std.StringHashMap(bool).init(allocator),
            .lazy_imports = std.StringHashMap(bool).init(allocator),
            .strict_var_types = std.StringHashMap([]const u8).init(allocator),
            .strict_fn_rets = std.StringHashMap([]const u8).init(allocator),
            .direct_import_modules = std.StringHashMap(bool).init(allocator),
            .dyn_vars = std.StringHashMap(bool).init(allocator),
            .imported_modules = .empty,
            .module_aliases = std.StringHashMap([]const u8).init(allocator),
            .scoped_aliases = std.StringHashMap([]const u8).init(allocator),
            .c_imported_modules = std.StringHashMap(bool).init(allocator),
            .fn_local_imports = std.StringHashMap(bool).init(allocator),
            .module_scope_imports = std.StringHashMap(bool).init(allocator),
            .closure_frames = .empty,
            .is_root = is_root,
            .escape_analyzer = EscapeAnalyzer.init(allocator),
            .depth = d_cnt,
            .mod_name = mod_name,
            .is_package = is_package,
        };
    }

    pub fn isStrict(self: *const Transpiler) bool {
        return self.is_strict or self.is_strict_expr;
    }

    pub fn deinit(self: *Transpiler) void {
        self.out.deinit(self.allocator);
        self.classes.deinit();
        self.class_asts.deinit();
        self.typed_dicts.deinit();
        self.type_aliases.deinit();
        self.gen_funcs.deinit();
        self.used_lazy_imports.deinit();
        self.lazy_imports.deinit();
        self.strict_var_types.deinit();
        self.strict_fn_rets.deinit();
        self.direct_import_modules.deinit();
        self.dyn_vars.deinit();
        self.imported_modules.deinit(self.allocator);
        self.module_aliases.deinit();
        self.scoped_aliases.deinit();
        self.c_imported_modules.deinit();
        self.fn_local_imports.deinit();
        self.module_scope_imports.deinit();
        self.closure_frames.deinit(self.allocator);
        self.escape_analyzer.deinit();
    }

    noinline fn emitRaw(self: *Transpiler, s: []const u8) !void {
        try self.out.appendSlice(self.allocator, s);
    }

    pub fn emit(self: *Transpiler, comptime fmt: []const u8, args: anytype) !void {
        if (comptime @typeInfo(@TypeOf(args)).@"struct".field_names.len == 0) {
            const lit = comptime blk: {
                @setEvalBranchQuota(fmt.len * 4 + 100);
                var buf: [fmt.len]u8 = undefined;
                var n: usize = 0;
                var i: usize = 0;
                while (i < fmt.len) : (i += 1) {
                    if ((fmt[i] == '{' or fmt[i] == '}') and i + 1 < fmt.len and fmt[i + 1] == fmt[i]) {
                        buf[n] = fmt[i];
                        n += 1;
                        i += 1;
                    } else {
                        buf[n] = fmt[i];
                        n += 1;
                    }
                }
                const out = buf[0..n].*;
                break :blk &out;
            };
            return self.emitRaw(lit);
        }
        try self.out.print(self.allocator, fmt, args);
    }

    pub fn emitIndent(self: *Transpiler) !void {
        var i: usize = 0;
        while (i < self.indent_level) : (i += 1) {
            try self.out.appendSlice(self.allocator, "    ");
        }
    }

    pub fn escapeKeyword(self: *Transpiler, name: []const u8) ![]const u8 {
        if (std.mem.eql(u8, name, "*")) {
            self.label_counter += 1;
            return std.fmt.allocPrint(self.allocator, "_star_{d}", .{self.label_counter});
        }
        const keywords = [_][]const u8{
            "_", "error", "async", "await", "var", "const", "fn", "test", "pub", "inline", "comptime",
            "switch", "return", "try", "catch", "break", "continue", "if", "else", "while", "for",
            "and", "or", "struct", "enum", "union", "defer", "errdefer", "type", "void", "bool",
            "noreturn", "anyerror", "anyopaque", "isize", "usize", "f16", "f32", "f64", "f80", "f128",
            "c_short", "c_ushort", "c_int", "c_uint", "c_long", "c_ulong", "c_longlong", "c_ulonglong", "c_longdouble", "c_char",
            "addrspace", "align", "allowzero", "anyframe", "anytype", "asm", "callconv", "export", "extern",
            "linksection", "noalias", "noinline", "nosuspend", "opaque", "orelse", "packed", "resume",
            "suspend", "threadlocal", "unreachable", "volatile", "comptime_int", "comptime_float",
        };
        for (keywords) |kw| {
            if (std.mem.eql(u8, name, kw)) return std.fmt.allocPrint(self.allocator, "@\"{s}\"", .{name});
        }
        if (name.len >= 2 and (name[0] == 'u' or name[0] == 'i')) {
            var all_digits = true;
            for (name[1..]) |c| {
                if (c < '0' or c > '9') { all_digits = false; break; }
            }
            if (all_digits) return std.fmt.allocPrint(self.allocator, "@\"{s}\"", .{name});
        }
        const duped = try self.allocator.dupe(u8, name);
        for (duped) |*ch| {
            if (ch.* == '(' or ch.* == ')' or ch.* == '*' or ch.* == '-' or ch.* == '/') ch.* = '_';
        }
        return duped;
    }

    pub fn getModSlash(self: *Transpiler, mod_name: []const u8) ![]const u8 {
        var start_idx: usize = 0;
        while (start_idx < mod_name.len and mod_name[start_idx] == '.') start_idx += 1;
        var raw = mod_name[start_idx..];
        while (raw.len > 0 and raw[0] == '/') raw = raw[1..];
        if (std.mem.endsWith(u8, raw, ".zig")) raw = raw[0 .. raw.len - 4];
        if (start_idx == 0 and @import("../core/compiler.zig").isNativeStdlib(raw)) {
            const clean_canon = try self.allocator.dupe(u8, raw);
            for (clean_canon) |*c| {
                if (c.* == '.') c.* = '_';
            }
            if (self.depth > 0) {
                const up = self.depth;
                const prefix_len = up * 3;
                var buf = try self.allocator.alloc(u8, prefix_len + clean_canon.len);
                var i: usize = 0;
                while (i < up) : (i += 1) @memcpy(buf[i * 3 .. i * 3 + 3], "../");
                @memcpy(buf[prefix_len..], clean_canon);
                self.allocator.free(clean_canon);
                return buf;
            }
            return clean_canon;
        }
        const clean_sub = try self.allocator.dupe(u8, raw);
        defer self.allocator.free(clean_sub);
        for (clean_sub) |*c| {
            if (c.* == '.') c.* = '/';
        }

        var canon_mod: []const u8 = clean_sub;
        var free_canon = false;
        defer if (free_canon) self.allocator.free(canon_mod);

        if (start_idx > 0) {
            if (self.mod_name.len == 0) {
                std.debug.print("ImportError: attempted relative import with no known parent package\n", .{});
                return error.RelativeImportNoParentPackage;
            }
            var base_pkg = self.mod_name;
            if (!self.is_package) {
                base_pkg = if (std.mem.lastIndexOfScalar(u8, base_pkg, '.')) |idx| base_pkg[0..idx] else "";
            }
            var up_dots = start_idx - 1;
            while (up_dots > 0 and base_pkg.len > 0) : (up_dots -= 1) {
                base_pkg = if (std.mem.lastIndexOfScalar(u8, base_pkg, '.')) |idx| base_pkg[0..idx] else "";
            }
            if (up_dots > 0 or base_pkg.len == 0) {
                std.debug.print("ValueError: attempted relative import beyond top-level package\n", .{});
                return error.RelativeImportBeyondTopLevel;
            }
            const base_slash = try std.mem.replaceOwned(u8, self.allocator, base_pkg, ".", "/");
            defer self.allocator.free(base_slash);
            canon_mod = if (clean_sub.len > 0)
                try std.fmt.allocPrint(self.allocator, "{s}/{s}", .{ base_slash, clean_sub })
            else
                try self.allocator.dupe(u8, base_slash);
            free_canon = true;
        }

        const up = self.depth;
        const prefix_len = up * 3;
        var buf = try self.allocator.alloc(u8, prefix_len + canon_mod.len);
        var i: usize = 0;
        while (i < up) : (i += 1) @memcpy(buf[i * 3 .. i * 3 + 3], "../");
        @memcpy(buf[prefix_len..], canon_mod);
        return buf;
    }

    pub fn isFnLocalImport(self: *const Transpiler, name: []const u8) bool {
        return self.fn_local_imports.contains(name) and !self.module_scope_imports.contains(name);
    }

    pub fn isKnownDynVar(self: *const Transpiler, name: []const u8) bool {
        if (self.fn_dyn_vars) |fdv| {
            if (fdv.contains(name)) return true;
        }
        if (self.fn_local_info) |fli| {
            if (fli.contains(name)) return false;
        }
        return self.dyn_vars.contains(name);
    }

    pub const collectImports = @import("driver_imports.zig").collectImports;
    pub const transpile = @import("driver.zig").transpile;
    pub const transpileStmt = @import("stmt_dispatcher.zig").transpileStmt;
    pub const transpileExpr = @import("expr/expr.zig").transpileExpr;
    pub const transpileExprStrict = @import("expr/expr_strict.zig").transpileExprStrict;
    pub const mapOpToMethod = @import("expr/expr.zig").mapOpToMethod;

    pub fn mapType(python_type: []const u8) []const u8 {
        if (std.mem.eql(u8, python_type, "str")) return "[]const u8";
        if (std.mem.eql(u8, python_type, "int")) return "i64";
        if (std.mem.eql(u8, python_type, "float")) return "f64";
        if (std.mem.eql(u8, python_type, "bool")) return "bool";
        if (std.mem.eql(u8, python_type, "bytes")) return "[]const u8";
        if (std.mem.eql(u8, python_type, "Buffer") or std.mem.eql(u8, python_type, "collections.abc.Buffer")) return "[]const u8";
        if (std.mem.eql(u8, python_type, "list") or std.mem.eql(u8, python_type, "dict") or
            std.mem.eql(u8, python_type, "set") or std.mem.eql(u8, python_type, "tuple") or
            std.mem.eql(u8, python_type, "Any") or std.mem.eql(u8, python_type, "object") or
            std.mem.eql(u8, python_type, "...")) return "Dynamic";
        if (std.mem.eql(u8, python_type, "None")) return "void";
        if (std.mem.indexOfScalar(u8, python_type, '|') != null or
            std.mem.indexOfScalar(u8, python_type, ',') != null) return "Dynamic";
        if (std.mem.indexOfScalar(u8, python_type, '[') != null and python_type[0] != '[' and python_type[0] != '*') return "Dynamic";
        return python_type;
    }

    pub const isSafeNode = @import("analysis/analysis.zig").isSafeNode;
    pub const isRecursive = @import("analysis/analysis.zig").isRecursive;
    pub const isBuiltinShadowed = @import("transpiler_scope.zig").isBuiltinShadowed;
    pub const mapTypeCtx = @import("transpiler_scope.zig").mapTypeCtx;
    pub const hasTypeParamRef = @import("transpiler_scope.zig").hasTypeParamRef;
    pub const findNextSuperOwner = @import("transpiler_scope.zig").findNextSuperOwner;
};
