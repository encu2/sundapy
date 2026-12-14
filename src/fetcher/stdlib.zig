const std = @import("std");
const embedded_stdlib = @import("embedded_stdlib");

pub fn isNativeStdlib(raw_mod: []const u8) bool {
    const mod = if (std.mem.endsWith(u8, raw_mod, ".zig")) raw_mod[0 .. raw_mod.len - 4] else raw_mod;
    var canon_buf: [128]u8 = undefined;
    var check_mod = mod;
    if (mod.len < canon_buf.len) {
        @memcpy(canon_buf[0..mod.len], mod);
        for (canon_buf[0..mod.len]) |*c| {
            if (c.* == '.') c.* = '_';
        }
        check_mod = canon_buf[0..mod.len];
    }
    for (embedded_stdlib.files) |entry| {
        const fname = entry[0];
        if (std.mem.endsWith(u8, fname, ".zig")) {
            const stem = fname[0 .. fname.len - 4];
            if (std.mem.eql(u8, check_mod, stem)) return true;
        }
    }
    return false;
}

pub fn shouldExtractForModule(raw_mod: []const u8, file_name: []const u8) bool {
    const mod_raw = if (std.mem.endsWith(u8, raw_mod, ".zig")) raw_mod[0 .. raw_mod.len - 4] else raw_mod;
    var canon_buf: [128]u8 = undefined;
    var mod = mod_raw;
    if (mod_raw.len < canon_buf.len) {
        @memcpy(canon_buf[0..mod_raw.len], mod_raw);
        for (canon_buf[0..mod_raw.len]) |*c| {
            if (c.* == '.') c.* = '_';
        }
        mod = canon_buf[0..mod_raw.len];
    }

    if (std.mem.eql(u8, mod, "math") or std.mem.eql(u8, mod, "math_integer")) {
        return std.mem.eql(u8, file_name, "math.zig") or std.mem.eql(u8, file_name, "math_integer.zig");
    }
    if (std.mem.eql(u8, mod, "threading") or std.mem.eql(u8, mod, "_thread")) {
        return std.mem.eql(u8, file_name, "threading.zig") or std.mem.eql(u8, file_name, "_thread.zig");
    }
    if (std.mem.eql(u8, mod, "screenGUI") or std.mem.startsWith(u8, mod, "screen_")) {
        return std.mem.eql(u8, file_name, "screenGUI.zig") or std.mem.startsWith(u8, file_name, "screen_");
    }
    if (std.mem.eql(u8, mod, "GUIEngine") or std.mem.startsWith(u8, mod, "gui_") or
        std.mem.eql(u8, mod, "gpu") or std.mem.startsWith(u8, mod, "gpu_"))
    {
        return std.mem.eql(u8, file_name, "GUIEngine.zig") or
            std.mem.startsWith(u8, file_name, "gui_") or
            std.mem.eql(u8, file_name, "gpu.zig") or
            std.mem.startsWith(u8, file_name, "gpu_");
    }
    if (std.mem.eql(u8, mod, "struct") or std.mem.startsWith(u8, mod, "struct_")) {
        return std.mem.eql(u8, file_name, "struct.zig") or std.mem.eql(u8, file_name, "struct_engine.zig");
    }
    if (std.mem.eql(u8, mod, "json") or std.mem.startsWith(u8, mod, "json_")) {
        return std.mem.eql(u8, file_name, "json.zig") or
            std.mem.eql(u8, file_name, "json_encoder.zig") or
            std.mem.eql(u8, file_name, "json_decoder.zig");
    }
    if (std.mem.eql(u8, mod, "tomllib") or std.mem.startsWith(u8, mod, "toml_")) {
        return std.mem.eql(u8, file_name, "tomllib.zig") or std.mem.eql(u8, file_name, "toml_parser.zig");
    }
    if (std.mem.eql(u8, mod, "csv") or std.mem.startsWith(u8, mod, "csv_")) {
        return std.mem.eql(u8, file_name, "csv.zig") or
            std.mem.eql(u8, file_name, "csv_reader.zig") or
            std.mem.eql(u8, file_name, "csv_writer.zig");
    }
    if (std.mem.eql(u8, mod, "os") or std.mem.eql(u8, mod, "os_path") or
        std.mem.eql(u8, mod, "posixpath") or std.mem.eql(u8, mod, "genericpath") or
        std.mem.eql(u8, mod, "posix") or std.mem.eql(u8, mod, "stat") or
        std.mem.eql(u8, mod, "errno") or std.mem.eql(u8, mod, "pathlib") or
        std.mem.eql(u8, mod, "shutil") or std.mem.eql(u8, mod, "tempfile") or
        std.mem.eql(u8, mod, "filecmp") or std.mem.eql(u8, mod, "glob") or
        std.mem.eql(u8, mod, "fnmatch") or std.mem.eql(u8, mod, "linecache") or
        std.mem.eql(u8, mod, "pkgutil") or std.mem.eql(u8, mod, "tarfile") or
        std.mem.eql(u8, mod, "multiprocessing"))
    {
        return std.mem.eql(u8, file_name, "os.zig") or
            std.mem.eql(u8, file_name, "os_path.zig") or
            std.mem.eql(u8, file_name, "posixpath.zig") or
            std.mem.eql(u8, file_name, "genericpath.zig") or
            std.mem.eql(u8, file_name, "posix.zig") or
            std.mem.eql(u8, file_name, "stat.zig") or
            std.mem.eql(u8, file_name, "errno.zig") or
            std.mem.eql(u8, file_name, "secrets.zig") or
            std.mem.eql(u8, file_name, "hmac.zig") or
            std.mem.eql(u8, file_name, "hashlib.zig") or
            std.mem.eql(u8, file_name, "pathlib.zig") or
            std.mem.eql(u8, file_name, "shutil.zig") or
            std.mem.eql(u8, file_name, "tempfile.zig") or
            std.mem.eql(u8, file_name, "filecmp.zig") or
            std.mem.eql(u8, file_name, "glob.zig") or
            std.mem.eql(u8, file_name, "fnmatch.zig") or
            std.mem.eql(u8, file_name, "linecache.zig") or
            std.mem.eql(u8, file_name, "pkgutil.zig") or
            std.mem.eql(u8, file_name, "tarfile.zig") or
            std.mem.eql(u8, file_name, "multiprocessing.zig");
    }
    if (std.mem.eql(u8, mod, "uuid")) {
        return std.mem.eql(u8, file_name, "uuid.zig") or
            std.mem.eql(u8, file_name, "secrets.zig") or
            std.mem.eql(u8, file_name, "hmac.zig") or
            std.mem.eql(u8, file_name, "hashlib.zig");
    }
    if (std.mem.eql(u8, mod, "binascii") or std.mem.eql(u8, mod, "codecs")) {
        return std.mem.eql(u8, file_name, "codecs.zig") or std.mem.eql(u8, file_name, "binascii.zig") or std.mem.eql(u8, file_name, "base64.zig");
    }
    if (std.mem.eql(u8, mod, "secrets") or std.mem.eql(u8, mod, "hmac") or std.mem.eql(u8, mod, "hashlib")) {
        return std.mem.eql(u8, file_name, "secrets.zig") or
            std.mem.eql(u8, file_name, "hmac.zig") or
            std.mem.eql(u8, file_name, "hashlib.zig");
    }
    if (std.mem.startsWith(u8, mod, "urllib")) {
        return std.mem.startsWith(u8, file_name, "urllib") or std.mem.eql(u8, file_name, "requests.zig");
    }
    if (std.mem.eql(u8, mod, "plistlib")) {
        return std.mem.eql(u8, file_name, "plistlib.zig") or std.mem.eql(u8, file_name, "base64.zig");
    }
    if (std.mem.eql(u8, mod, "ast")) {
        return std.mem.eql(u8, file_name, "ast.zig") or
            std.mem.eql(u8, file_name, "json.zig") or
            std.mem.eql(u8, file_name, "json_encoder.zig") or
            std.mem.eql(u8, file_name, "json_decoder.zig");
    }
    if (std.mem.startsWith(u8, mod, "http")) {
        return std.mem.startsWith(u8, file_name, "http");
    }
    if (std.mem.startsWith(u8, mod, "concurrent") or std.mem.eql(u8, mod, "interpreters")) {
        return std.mem.startsWith(u8, file_name, "concurrent") or std.mem.eql(u8, file_name, "interpreters.zig");
    }
    if (std.mem.eql(u8, mod, "profiling") or std.mem.eql(u8, mod, "timeit")) {
        return std.mem.eql(u8, file_name, "profiling.zig") or std.mem.eql(u8, file_name, "timeit.zig");
    }
    if (std.mem.eql(u8, mod, "asyncio") or std.mem.eql(u8, mod, "io_uring") or
        std.mem.eql(u8, mod, "selectors") or std.mem.eql(u8, mod, "select"))
    {
        return std.mem.eql(u8, file_name, "asyncio.zig") or
            std.mem.eql(u8, file_name, "asyncio_loop.zig") or
            std.mem.eql(u8, file_name, "io_uring.zig") or
            std.mem.eql(u8, file_name, "selectors.zig") or
            std.mem.eql(u8, file_name, "select.zig");
    }
    if (std.mem.eql(u8, mod, "collections") or std.mem.eql(u8, mod, "collections_abc")) {
        return std.mem.eql(u8, file_name, "collections.zig") or std.mem.eql(u8, file_name, "collections_abc.zig");
    }
    if (std.mem.eql(u8, mod, "sentinels") or std.mem.eql(u8, mod, "typing")) {
        return std.mem.eql(u8, file_name, "sentinels.zig") or std.mem.eql(u8, file_name, "typing.zig");
    }
    if (std.mem.eql(u8, mod, "socket") or std.mem.eql(u8, mod, "socket_ops")) {
        return std.mem.eql(u8, file_name, "socket.zig") or std.mem.eql(u8, file_name, "socket_ops.zig");
    }
    if (std.mem.eql(u8, mod, "token") or std.mem.eql(u8, mod, "tokenize")) {
        return std.mem.eql(u8, file_name, "token.zig") or std.mem.eql(u8, file_name, "tokenize.zig");
    }
    if (std.mem.eql(u8, mod, "pickle") or std.mem.eql(u8, mod, "pickletools") or std.mem.eql(u8, mod, "shelve")) {
        return std.mem.eql(u8, file_name, "pickle.zig") or
            std.mem.eql(u8, file_name, "pickletools.zig") or
            std.mem.eql(u8, file_name, "shelve.zig");
    }
    if (std.mem.eql(u8, mod, "string") or std.mem.eql(u8, mod, "string_templatelib") or std.mem.eql(u8, mod, "templatelib")) {
        return std.mem.eql(u8, file_name, "string.zig") or std.mem.eql(u8, file_name, "string_templatelib.zig");
    }
    if (std.mem.eql(u8, mod, "compression") or std.mem.eql(u8, mod, "compression_zstd") or
        std.mem.eql(u8, mod, "zstd") or std.mem.eql(u8, mod, "zlib") or
        std.mem.eql(u8, mod, "gzip") or std.mem.eql(u8, mod, "bz2") or std.mem.eql(u8, mod, "lzma"))
    {
        return std.mem.eql(u8, file_name, "compression.zig") or
            std.mem.eql(u8, file_name, "compression_zstd.zig") or
            std.mem.eql(u8, file_name, "zstd_encoder.zig") or
            std.mem.eql(u8, file_name, "deflate_codec.zig") or
            std.mem.eql(u8, file_name, "zlib.zig") or
            std.mem.eql(u8, file_name, "gzip.zig") or
            std.mem.eql(u8, file_name, "bz2.zig") or
            std.mem.eql(u8, file_name, "lzma.zig");
    }

    if (file_name.len == mod.len + 4 and
        std.mem.startsWith(u8, file_name, mod) and
        std.mem.endsWith(u8, file_name, ".zig"))
    {
        return true;
    }
    return false;
}

pub fn provisionStdlib(allocator: std.mem.Allocator, io: std.Io, mod: []const u8) !bool {
    if (!isNativeStdlib(mod)) return false;

    const cwd = std.Io.Dir.cwd();
    cwd.createDirPath(io, ".cache/src") catch {};

    // Seed with the hand-maintained module groups, then follow `@import("x.zig")` edges between
    // embedded stdlib files so transitive dependencies (e.g. datetime -> time) are never missing.
    var selected: [embedded_stdlib.files.len]bool = @splat(false);
    var worklist: std.ArrayList(usize) = .empty;
    defer worklist.deinit(allocator);
    for (embedded_stdlib.files, 0..) |entry, idx| {
        if (shouldExtractForModule(mod, entry[0])) {
            selected[idx] = true;
            try worklist.append(allocator, idx);
        }
    }
    while (worklist.pop()) |idx| {
        const data = embedded_stdlib.files[idx][1];
        var it = std.mem.splitSequence(u8, data, "@import(\"");
        _ = it.next();
        while (it.next()) |rest| {
            const end = std.mem.indexOfScalar(u8, rest, '"') orelse continue;
            const dep = rest[0..end];
            if (!std.mem.endsWith(u8, dep, ".zig") or std.mem.indexOfScalar(u8, dep, '/') != null) continue;
            for (embedded_stdlib.files, 0..) |cand, cidx| {
                if (!selected[cidx] and std.mem.eql(u8, cand[0], dep)) {
                    selected[cidx] = true;
                    try worklist.append(allocator, cidx);
                }
            }
        }
    }

    var extracted_count: usize = 0;
    for (embedded_stdlib.files, 0..) |entry, idx| {
        if (!selected[idx]) continue;
        const rel_name = entry[0];
        const data = entry[1];
        const dest_path = try std.fmt.allocPrint(allocator, ".cache/src/{s}", .{rel_name});
        defer allocator.free(dest_path);
        if (std.fs.path.dirname(dest_path)) |parent_dir| {
            cwd.createDirPath(io, parent_dir) catch {};
        }
        try cwd.writeFile(io, .{ .sub_path = dest_path, .data = data });
        extracted_count += 1;
    }
    return extracted_count > 0;
}
