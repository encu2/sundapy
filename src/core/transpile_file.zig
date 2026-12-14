const std = @import("std");
const parser_mod = @import("../parser/parser.zig");
const transpiler_mod = @import("../transpiler/transpiler.zig");
const compiler = @import("compiler.zig");
const pkg_resolver = @import("package_resolver.zig");
const SharedVisited = compiler.SharedVisited;
const isPythonStdlib = pkg_resolver.isPythonStdlib;
const modUsesConcurrentRuntime = pkg_resolver.modUsesConcurrentRuntime;

pub fn transpileFile(allocator: std.mem.Allocator, io: std.Io, file_path: []const u8, visited: *SharedVisited, threads: *std.ArrayList(std.Thread), is_root: bool, mod_name: ?[]const u8, is_speculative: bool) anyerror!void {
    if (try visited.containsAndPut(io, file_path)) return;

    const cwd = std.Io.Dir.cwd();
    const script_content = cwd.readFileAlloc(io, file_path, allocator, @enumFromInt(10 * 1024 * 1024)) catch |err| {
        if (!is_speculative) std.debug.print("Could not read imported file: {s} (error: {any})\n", .{file_path, err});
        return err;
    };
    defer allocator.free(script_content);
    
    var lexer = @import("../lexer/lexer.zig").Lexer.init(allocator, script_content);
    defer lexer.deinit();

    var parser = if (is_speculative)
        @import("../parser/parser.zig").Parser.initQuiet(allocator, &lexer)
    else
        @import("../parser/parser.zig").Parser.init(allocator, &lexer);
    var program = parser.parseProgram() catch |err| {
        if (!is_root) return err;
        std.debug.print("Syntax error during parsing {s}: {}\n", .{file_path, err});
        std.process.exit(1);
    };
    defer program.deinit(allocator);

    var resolved_mod = mod_name;
    var is_pkg = std.mem.endsWith(u8, file_path, "__init__.py");
    var detected_alloc: ?[]const u8 = null;
    defer if (detected_alloc) |da| allocator.free(da);
    if (resolved_mod == null) {
        const detected = pkg_resolver.detectModuleAndPackage(allocator, io, file_path) catch pkg_resolver.PackageInfo{ .mod_name = null, .is_pkg = is_pkg };
        if (detected.mod_name) |dn| {
            resolved_mod = dn;
            detected_alloc = dn;
            is_pkg = detected.is_pkg;
        }
    }
    var transpiler = @import("../transpiler/transpiler.zig").Transpiler.init(allocator, is_root, if (resolved_mod) |m| m else "", is_pkg);
    transpiler.file_path = file_path;
    if (@hasField(@TypeOf(transpiler), "source")) {
        transpiler.source = script_content;
    }
    defer transpiler.deinit();

    const zig_code = transpiler.transpile(program) catch |err| {
        if (!is_root) return err;
        std.debug.print("Error during transpilation of {s}: {}\n", .{file_path, err});
        std.process.exit(1);
    };

    var stem = if (std.mem.lastIndexOfScalar(u8, std.fs.path.basename(file_path), '.')) |idx| std.fs.path.basename(file_path)[0..idx] else std.fs.path.basename(file_path);
    if (resolved_mod != null) stem = resolved_mod.?;
    
    const stem_slash = try allocator.dupe(u8, stem);
    defer allocator.free(stem_slash);
    if (resolved_mod != null) {
        for (stem_slash) |*c| {
            if (c.* == '.') c.* = '/';
        }
    }

    const zig_src_path = try std.fmt.allocPrint(allocator, ".cache/src/{s}.zig", .{stem_slash});
    defer allocator.free(zig_src_path);
    
    if (std.fs.path.dirname(zig_src_path)) |dir| {
        cwd.createDirPath(io, dir) catch {};
    }

    try cwd.writeFile(io, .{ .sub_path = zig_src_path, .data = zig_code });
    
    if (transpiler.has_async_def) {
        compiler.global_uses_threads = true;
        _ = try compiler.ensureNativeStdlib(allocator, io, "asyncio", "asyncio");
    }

    const dir_path = std.fs.path.dirname(file_path) orelse ".";
    for (transpiler.imported_modules.items) |mod| {
        var clean_mod = mod;
        var leading_dots: usize = 0;
        while (leading_dots < clean_mod.len and clean_mod[leading_dots] == '.') {
            leading_dots += 1;
        }
        if (leading_dots > 0 and leading_dots < clean_mod.len and clean_mod[leading_dots] == '/') {
            leading_dots += 1;
        }
        var raw_mod = clean_mod[leading_dots..];
        const is_zig_ext = std.mem.endsWith(u8, raw_mod, ".zig");
        if (is_zig_ext) {
            raw_mod = raw_mod[0 .. raw_mod.len - 4];
        }
        
        var mod_slash: []u8 = undefined;
        var resolved_dir: []const u8 = undefined;

        if (leading_dots > 0) {
            const clean_mod_slash = try std.mem.replaceOwned(u8, allocator, raw_mod, ".", "/");
            defer allocator.free(clean_mod_slash);
            
            var curr_dir: []const u8 = std.fs.path.dirname(file_path) orelse ".";
            var up = leading_dots - 1;
            while (up > 0) : (up -= 1) {
                if (std.fs.path.dirname(curr_dir)) |parent| {
                    curr_dir = parent;
                }
            }
            
            if (raw_mod.len > 0) {
                resolved_dir = curr_dir;
                mod_slash = try std.fmt.allocPrint(allocator, "{s}", .{clean_mod_slash});
            } else {
                resolved_dir = curr_dir;
                mod_slash = try allocator.dupe(u8, "__init__");
            }
        } else {
            resolved_dir = dir_path;
            mod_slash = try std.mem.replaceOwned(u8, allocator, raw_mod, ".", "/");
        }
        defer allocator.free(mod_slash);

        var target_mod_name: []const u8 = mod;
        var free_target_mod = false;
        if (leading_dots > 0) {
            if (resolved_mod == null or resolved_mod.?.len == 0) {
                std.debug.print("ImportError: attempted relative import with no known parent package\n", .{});
                return error.RelativeImportNoParentPackage;
            }
            var base_pkg = resolved_mod.?;
            if (!is_pkg) {
                if (std.mem.lastIndexOfScalar(u8, base_pkg, '.')) |dot_idx| {
                    base_pkg = base_pkg[0..dot_idx];
                } else {
                    base_pkg = "";
                }
            }
            var up_dest = leading_dots - 1;
            while (up_dest > 0 and base_pkg.len > 0) : (up_dest -= 1) {
                if (std.mem.lastIndexOfScalar(u8, base_pkg, '.')) |dot_idx| {
                    base_pkg = base_pkg[0..dot_idx];
                } else {
                    base_pkg = "";
                }
            }
            if (up_dest > 0 or base_pkg.len == 0) {
                std.debug.print("ValueError: attempted relative import beyond top-level package\n", .{});
                return error.RelativeImportBeyondTopLevel;
            }
            const base_slash = try std.mem.replaceOwned(u8, allocator, base_pkg, ".", "/");
            defer allocator.free(base_slash);
            const dest_stem = if (mod_slash.len > 0 and !std.mem.eql(u8, mod_slash, "__init__"))
                try std.fmt.allocPrint(allocator, "{s}/{s}", .{ base_slash, mod_slash })
            else
                try allocator.dupe(u8, base_slash);
            defer allocator.free(dest_stem);
            const dots_name = try allocator.dupe(u8, dest_stem);
            for (dots_name) |*c| { if (c.* == '/') c.* = '.'; }
            target_mod_name = dots_name;
            free_target_mod = true;
        }
        defer if (free_target_mod) allocator.free(target_mod_name);

        if (std.mem.endsWith(u8, mod, ".h") or std.mem.endsWith(u8, mod, ".c")) {
            const comp = @import("compiler.zig");
            comp.global_uses_threads = true;
            // Zig 0.17 removed @cImport: translate the header once via `zig translate-c`.
            try @import("cimport.zig").translateHeader(allocator, io, mod, resolved_dir);
            if (std.mem.endsWith(u8, mod, ".c")) {
                if (cwd.access(io, mod, .{})) |_| {
                    try comp.addCSourceFile(allocator, mod);
                } else |_| {
                    const c_path = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ resolved_dir, mod });
                    try comp.addCSourceFile(allocator, c_path);
                }
            } else if (std.mem.endsWith(u8, mod, ".h")) {
                const mod_no_ext = mod[0 .. mod.len - 2];
                const c_cand1 = try std.fmt.allocPrint(allocator, "{s}.c", .{mod_no_ext});
                defer allocator.free(c_cand1);
                if (cwd.access(io, c_cand1, .{})) |_| {
                    try comp.addCSourceFile(allocator, c_cand1);
                } else |_| {
                    const c_cand2 = try std.fmt.allocPrint(allocator, "{s}/{s}.c", .{ resolved_dir, mod_no_ext });
                    defer allocator.free(c_cand2);
                    if (cwd.access(io, c_cand2, .{})) |_| {
                        try comp.addCSourceFile(allocator, c_cand2);
                    } else |_| {}
                }
            }
            if (std.mem.indexOf(u8, mod, "raylib") != null) {
                try comp.addLinkLib(allocator, "raylib");
            } else if (std.mem.indexOf(u8, mod, "math.h") != null) {
                try comp.addLinkLib(allocator, "m");
            }
            continue;
        }

        var found_zig_src: ?[]const u8 = null;
        var zig_candidates: [6][]const u8 = undefined;
        var zig_cands_len: usize = 0;
        if (is_zig_ext) {
            zig_candidates[zig_cands_len] = mod; zig_cands_len += 1;
            zig_candidates[zig_cands_len] = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ resolved_dir, mod }); zig_cands_len += 1;
            zig_candidates[zig_cands_len] = try std.fmt.allocPrint(allocator, "{s}/{s}.zig", .{ resolved_dir, mod_slash }); zig_cands_len += 1;
            zig_candidates[zig_cands_len] = try std.fmt.allocPrint(allocator, "{s}.zig", .{ mod_slash }); zig_cands_len += 1;
        } else {
            zig_candidates[zig_cands_len] = try std.fmt.allocPrint(allocator, "{s}/{s}.zig", .{ resolved_dir, mod_slash }); zig_cands_len += 1;
            zig_candidates[zig_cands_len] = try std.fmt.allocPrint(allocator, "{s}/{s}.zig", .{ resolved_dir, mod }); zig_cands_len += 1;
            zig_candidates[zig_cands_len] = try std.fmt.allocPrint(allocator, "{s}.zig", .{ mod_slash }); zig_cands_len += 1;
            zig_candidates[zig_cands_len] = try std.fmt.allocPrint(allocator, "{s}.zig", .{ mod }); zig_cands_len += 1;
        }

        for (zig_candidates[0..zig_cands_len]) |cand| {
            if (cwd.access(io, cand, .{})) |_| {
                found_zig_src = cand;
                break;
            } else |_| {}
        }

        if (found_zig_src) |z_src| {
            compiler.global_uses_threads = true;
            const dest_path = try std.fmt.allocPrint(allocator, ".cache/src/{s}.zig", .{mod_slash});
            defer allocator.free(dest_path);
            if (std.fs.path.dirname(dest_path)) |dir| {
                cwd.createDirPath(io, dir) catch {};
            }
            if (cwd.readFileAlloc(io, z_src, allocator, @enumFromInt(10 * 1024 * 1024))) |zig_content| {
                defer allocator.free(zig_content);
                cwd.writeFile(io, .{ .sub_path = dest_path, .data = zig_content }) catch {};
            } else |_| {}
            for (zig_candidates[0..zig_cands_len]) |c| {
                if (c.ptr != mod.ptr) allocator.free(c);
            }
            continue;
        }

        for (zig_candidates[0..zig_cands_len]) |c| {
            if (c.ptr != mod.ptr) allocator.free(c);
        }

        if (leading_dots == 0) {
            // `import email.header` emits `@import("email.zig")` for the base package; make sure a
            // native-stdlib base is provisioned even when the dotted submodule itself is bridged.
            if (std.mem.indexOfScalar(u8, raw_mod, '.')) |dot| {
                _ = try compiler.ensureNativeStdlib(allocator, io, raw_mod[0..dot], raw_mod[0..dot]);
            }
        }
        if (leading_dots == 0 and try compiler.ensureNativeStdlib(allocator, io, raw_mod, mod_slash)) {
            if (modUsesConcurrentRuntime(raw_mod)) compiler.global_uses_threads = true;
            continue;
        }
        const mod_file = try std.fmt.allocPrint(allocator, "{s}/{s}.py", .{ resolved_dir, mod_slash });
        defer allocator.free(mod_file);
        if (cwd.access(io, mod_file, .{})) |_| {
            try transpileFile(allocator, io, mod_file, visited, threads, false, target_mod_name, is_speculative);
            continue;
        } else |_| {}

        const init_file = try std.fmt.allocPrint(allocator, "{s}/{s}/__init__.py", .{ resolved_dir, mod_slash });
        defer allocator.free(init_file);
        if (cwd.access(io, init_file, .{})) |_| {
            try transpileFile(allocator, io, init_file, visited, threads, false, target_mod_name, is_speculative);
            continue;
        } else |_| {}

        try resolveExternalOrBridge(allocator, io, mod, mod_slash, visited, threads);
    }
}

fn resolveExternalOrBridge(allocator: std.mem.Allocator, io: std.Io, mod: []const u8, mod_slash: []const u8, visited: *SharedVisited, threads: *std.ArrayList(std.Thread)) anyerror!void {
    const cwd = std.Io.Dir.cwd();
    const cache_py = try std.fmt.allocPrint(allocator, ".cache/pyLibrary/{s}.py", .{mod_slash});
    defer allocator.free(cache_py);
    const cache_init = try std.fmt.allocPrint(allocator, ".cache/pyLibrary/{s}/__init__.py", .{mod_slash});
    defer allocator.free(cache_init);

    const in_cache_py = if (cwd.access(io, cache_py, .{})) true else |_| false;
    const in_cache_init = if (cwd.access(io, cache_init, .{})) true else |_| false;
    if (in_cache_py or in_cache_init) {
        if (compiler.packageContainsSo(allocator, io, ".cache/pyLibrary", mod_slash)) {
            try bridgeViaPythonAbi(allocator, io, mod, mod_slash, "binary C-extension in .cache/pyLibrary");
        } else {
            const pure_file = if (in_cache_py) cache_py else cache_init;
            std.debug.print("[SUNDAPY] Found pure Python library '{s}' in .cache/pyLibrary, attempting native Zig transpilation...\n", .{mod});
            transpileFile(allocator, io, pure_file, visited, threads, false, mod, true) catch |err| {
                std.debug.print("[SUNDAPY][C-ABI] Native transpilation for '{s}' failed ({any}), falling back to C-ABI bridge\n", .{ mod, err });
                try bridgeViaPythonAbi(allocator, io, mod, mod_slash, "pure-Python transpilation fallback");
            };
        }
        return;
    }
    if (compiler.packageContainsSo(allocator, io, ".cache/pyLibrary", mod_slash)) {
        try bridgeViaPythonAbi(allocator, io, mod, mod_slash, "binary .so/.pyd module in .cache/pyLibrary");
        return;
    }

    if (isPythonStdlib(mod)) {
        try bridgeViaPythonAbi(allocator, io, mod, mod_slash, "CPython stdlib module");
        return;
    }
    if (try pkg_resolver.moduleExistsInHostEnv(allocator, io, mod_slash)) {
        try bridgeViaPythonAbi(allocator, io, mod, mod_slash, "host Python environment module");
        return;
    }
    try compiler.addMissingModule(allocator, io, mod);
}

fn bridgeViaPythonAbi(allocator: std.mem.Allocator, io: std.Io, mod: []const u8, mod_slash: []const u8, reason: []const u8) !void {
    compiler.global_uses_c_abi = true;
    std.debug.print("[SUNDAPY][C-ABI] Module '{s}' -> Python C-ABI ({s})\n", .{ mod, reason });

    const cwd = std.Io.Dir.cwd();
    const dest_path = try std.fmt.allocPrint(allocator, ".cache/src/{s}.zig", .{mod_slash});
    defer allocator.free(dest_path);
    if (std.fs.path.dirname(dest_path)) |dir| cwd.createDirPath(io, dir) catch {};

    var depth: usize = 0;
    for (mod_slash) |c| {
        if (c == '/') depth += 1;
    }
    var prefix_buf: [128]u8 = undefined;
    var prefix_len: usize = 0;
    var _d: usize = 0;
    while (_d < depth) : (_d += 1) {
        @memcpy(prefix_buf[prefix_len .. prefix_len + 3], "../");
        prefix_len += 3;
    }
    const prefix = prefix_buf[0..prefix_len];

    const wrapper_code = try std.fmt.allocPrint(allocator,
        \\const std = @import("std");
        \\const dynamic = @import("{s}datatype/dynamic.zig");
        \\const Dynamic = dynamic.Dynamic;
        \\const sundapyBridge = @import("{s}datatype/python_abi.zig").sundapyBridge;
        \\
        \\pub const _is_abi = true;
        \\pub var _module: Dynamic = undefined;
        \\var _module_initialized: bool = false;
        \\
        \\pub fn __sundapy_module_init() !void {{
        \\    if (_module_initialized) return;
        \\    try sundapyBridge.init();
        \\    _module = try sundapyBridge.importModule("{s}");
        \\    _module_initialized = true;
        \\}}
        \\
        \\pub fn builtin_getattr(attr: []const u8) Dynamic {{
        \\    return _module.getAbiAttribute(attr);
        \\}}
        \\
    , .{ prefix, prefix, mod });
    defer allocator.free(wrapper_code);
    try cwd.writeFile(io, .{ .sub_path = dest_path, .data = wrapper_code });
}
