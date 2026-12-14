const std = @import("std");
const Transpiler = @import("../transpiler.zig").Transpiler;

pub fn isBuiltinExceptionName(name: []const u8) bool {
    const excs = [_][]const u8{
        "BaseException", "Exception", "ExceptionGroup", "BaseExceptionGroup", "StandardError", "ArithmeticError", "LookupError",
        "AssertionError", "AttributeError", "BlockingIOError", "BrokenPipeError", "BufferError",
        "ChildProcessError", "ConnectionAbortedError", "ConnectionError", "ConnectionRefusedError",
        "ConnectionResetError", "EOFError", "FileExistsError", "FileNotFoundError", "FloatingPointError",
        "GeneratorExit", "ImportError", "IndexError", "InterruptedError", "IsADirectoryError",
        "KeyError", "KeyboardInterrupt", "MemoryError", "ModuleNotFoundError", "NameError",
        "NotADirectoryError", "NotImplementedError", "OSError", "OverflowError", "PermissionError",
        "ProcessLookupError", "RecursionError", "ReferenceError", "RuntimeError", "StopAsyncIteration",
        "StopIteration", "SyntaxError", "SystemError", "SystemExit", "TabError", "TimeoutError",
        "TypeError", "UnboundLocalError", "UnicodeDecodeError", "UnicodeEncodeError", "UnicodeError",
        "UnicodeTranslateError", "ValueError", "ZeroDivisionError", "Warning", "UserWarning",
        "DeprecationWarning", "PendingDeprecationWarning", "SyntaxWarning", "RuntimeWarning",
        "FutureWarning", "ImportWarning", "UnicodeWarning", "BytesWarning", "ResourceWarning",
    };
    for (excs) |e| {
        if (std.mem.eql(u8, e, name)) return true;
    }
    return false;
}

pub fn isBuiltinTypeName(name: []const u8) bool {
    const types = [_][]const u8{
        "int", "float", "str", "bool", "list", "dict", "tuple", "set", "frozenset",
        "bytes", "bytearray", "range", "object", "type", "property", "slice",
        "classmethod", "staticmethod", "complex", "memoryview",
    };
    for (types) |t| {
        if (std.mem.eql(u8, t, name)) return true;
    }
    return false;
}

pub fn transpileIdentifier(self: *Transpiler, name: []const u8) anyerror!void {
    if (std.mem.eql(u8, name, "True")) {
        try self.emit("dynamic.True", .{});
    } else if (std.mem.eql(u8, name, "False")) {
        try self.emit("dynamic.False", .{});
    } else if (std.mem.eql(u8, name, "None")) {
        try self.emit("dynamic.None", .{});
    } else if (std.mem.eql(u8, name, "Ellipsis")) {
        try self.emit("dynamic.Ellipsis", .{});
    } else if (std.mem.eql(u8, name, "NotImplemented")) {
        try self.emit("dynamic.NotImplemented", .{});
    } else if (std.mem.eql(u8, name, "__debug__")) {
        try self.emit("dynamic.True", .{});
    } else {
        if (self.scoped_aliases.get(name)) |alias| {
            try self.emit("{s}", .{alias});
            return;
        }
        if (self.uses_annotations and std.mem.eql(u8, name, "__annotations__") and !self.isBuiltinShadowed("__annotations__")) {
            try self.emit("_sundapy_mod.__sundapy_mod_annotations()", .{});
            return;
        }
        if (std.mem.eql(u8, name, "__name__")) {
            if (self.is_root) {
                try self.emit("(Dynamic{{ .value = .{{ .str_type = \"__main__\" }} }})", .{});
            } else {
                try self.emit("(Dynamic{{ .value = .{{ .str_type = \"module\" }} }})", .{});
            }
            return;
        }
        if (std.mem.eql(u8, name, "any") and !self.isBuiltinShadowed("any")) {
            try self.emit("dynamic.toDynamicFunc(Dynamic.builtin_any)", .{});
            return;
        }
        if (std.mem.eql(u8, name, "all") and !self.isBuiltinShadowed("all")) {
            try self.emit("dynamic.toDynamicFunc(Dynamic.builtin_all)", .{});
            return;
        }
        if (std.mem.eql(u8, name, "filter") and !self.isBuiltinShadowed("filter")) {
            try self.emit("dynamic.toDynamicFunc(Dynamic.builtin_filter)", .{});
            return;
        }
        if (std.mem.eql(u8, name, "map") and !self.isBuiltinShadowed("map")) {
            try self.emit("dynamic.toDynamicFunc(Dynamic.builtin_map)", .{});
            return;
        }
        if (std.mem.eql(u8, name, "zip") and !self.isBuiltinShadowed("zip")) {
            try self.emit("dynamic.toDynamicFunc(Dynamic.builtin_zip)", .{});
            return;
        }
        var is_module = false;
        for (self.imported_modules.items) |mod| {
            if (std.mem.eql(u8, name, mod)) {
                is_module = true;
                break;
            }
        }
        if (!is_module and self.module_aliases.get(name) != null) is_module = true;

        if (!is_module and !self.isBuiltinShadowed(name) and !self.is_strict) {
            if (isBuiltinExceptionName(name) or isBuiltinTypeName(name)) {
                try self.emit("(Dynamic{{ .value = .{{ .str_type = \"{s}\" }} }})", .{name});
                return;
            }
        }

        const escaped = try self.escapeKeyword(name);
        defer self.allocator.free(escaped);

        if (is_module) {
            // Function-local imports are plain local `const`s, not module-level decls.
            const qual = if (self.isFnLocalImport(name))
                try self.allocator.dupe(u8, escaped)
            else
                try std.fmt.allocPrint(self.allocator, "_sundapy_mod.{s}", .{escaped});
            defer self.allocator.free(qual);
            if (self.is_strict) {
                try self.emit("{s}", .{qual});
                return;
            }
            // `module_aliases` also holds from-imported *values* (e.g. a Zig `pub const ANSWER: i32`).
            // Modules/types/structs stay raw; primitives and strings are boxed like any other global.
            try self.emit("_sundapy_wrap({s})", .{qual});
            return;
        }

        // Box it if we inferred it as stack primitive
        if (self.escape_analyzer.variables.get(name)) |v| {
            if (v.class == .stack and v.is_primitive) {
                try self.emit("(dynamic.Dynamic.fromAny({s}))", .{escaped});
                return;
            }
        }

        if (self.is_strict or self.escape_analyzer.variables.contains(name)) {
            try self.emit("{s}", .{escaped});
        } else {
            try self.emit("_sundapy_wrap({s})", .{escaped});
        }
    }
}
