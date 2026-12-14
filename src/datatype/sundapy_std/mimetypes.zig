const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

const MimePair = struct { ext: []const u8, mime: []const u8 };

const builtin_mimes = [_]MimePair{
    .{ .ext = ".html", .mime = "text/html" },
    .{ .ext = ".htm", .mime = "text/html" },
    .{ .ext = ".css", .mime = "text/css" },
    .{ .ext = ".js", .mime = "text/javascript" },
    .{ .ext = ".mjs", .mime = "text/javascript" },
    .{ .ext = ".txt", .mime = "text/plain" },
    .{ .ext = ".csv", .mime = "text/csv" },
    .{ .ext = ".md", .mime = "text/markdown" },
    .{ .ext = ".py", .mime = "text/x-python" },
    .{ .ext = ".c", .mime = "text/x-csrc" },
    .{ .ext = ".h", .mime = "text/x-chdr" },
    .{ .ext = ".xml", .mime = "application/xml" },
    .{ .ext = ".json", .mime = "application/json" },
    .{ .ext = ".pdf", .mime = "application/pdf" },
    .{ .ext = ".zip", .mime = "application/zip" },
    .{ .ext = ".tar", .mime = "application/x-tar" },
    .{ .ext = ".wasm", .mime = "application/wasm" },
    .{ .ext = ".rtf", .mime = "application/rtf" },
    .{ .ext = ".sh", .mime = "application/x-sh" },
    .{ .ext = ".png", .mime = "image/png" },
    .{ .ext = ".jpg", .mime = "image/jpeg" },
    .{ .ext = ".jpeg", .mime = "image/jpeg" },
    .{ .ext = ".gif", .mime = "image/gif" },
    .{ .ext = ".svg", .mime = "image/svg+xml" },
    .{ .ext = ".webp", .mime = "image/webp" },
    .{ .ext = ".ico", .mime = "image/vnd.microsoft.icon" },
    .{ .ext = ".bmp", .mime = "image/bmp" },
    .{ .ext = ".tiff", .mime = "image/tiff" },
    .{ .ext = ".mp3", .mime = "audio/mpeg" },
    .{ .ext = ".wav", .mime = "audio/x-wav" },
    .{ .ext = ".ogg", .mime = "audio/ogg" },
    .{ .ext = ".mp4", .mime = "video/mp4" },
    .{ .ext = ".webm", .mime = "video/webm" },
    .{ .ext = ".mpeg", .mime = "video/mpeg" },
    .{ .ext = ".woff", .mime = "font/woff" },
    .{ .ext = ".woff2", .mime = "font/woff2" },
    .{ .ext = ".ttf", .mime = "font/ttf" },
    .{ .ext = ".otf", .mime = "font/otf" },
    .{ .ext = ".bin", .mime = "application/octet-stream" },
};

const sync = @import("datatype/dynamic/sync.zig");
var custom_mtx: sync.Mutex = .{};
var custom_mimes: std.ArrayList(MimePair) = .empty;
pub var inited: bool = true;

fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => "",
    };
}

fn stripQueryAndFragment(url: []const u8) []const u8 {
    var end = url.len;
    if (std.mem.indexOfScalar(u8, url, '?')) |q| end = @min(end, q);
    if (std.mem.indexOfScalar(u8, url, '#')) |h| end = @min(end, h);
    return url[0..end];
}

fn lookupExtLower(ext_lower: []const u8) ?[]const u8 {
    custom_mtx.lock();
    defer custom_mtx.unlock();
    var idx = custom_mimes.items.len;
    while (idx > 0) {
        idx -= 1;
        if (std.ascii.eqlIgnoreCase(custom_mimes.items[idx].ext, ext_lower)) return custom_mimes.items[idx].mime;
    }
    for (builtin_mimes) |entry| {
        if (std.ascii.eqlIgnoreCase(entry.ext, ext_lower)) return entry.mime;
    }
    return null;
}

fn fn_guess_type(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    const raw = stripQueryAndFragment(toSlice(args[0]));
    if (std.mem.startsWith(u8, raw, "data:")) {
        const after = raw[5..];
        const comma = std.mem.indexOfScalar(u8, after, ',') orelse after.len;
        const meta = after[0..comma];
        const semi = std.mem.indexOfScalar(u8, meta, ';') orelse meta.len;
        const m = if (semi > 0) meta[0..semi] else "text/plain";
        const tup = [_]Dynamic{ Dynamic.initStr(m), Dynamic.initNone() };
        return Dynamic.initTuple(alloc, &tup);
    }

    var base = raw;
    var encoding: ?[]const u8 = null;
    if (std.ascii.endsWithIgnoreCase(base, ".gz")) {
        encoding = "gzip";
        base = base[0 .. base.len - 3];
    } else if (std.ascii.endsWithIgnoreCase(base, ".tgz")) {
        const tup = [_]Dynamic{ Dynamic.initStr("application/x-tar"), Dynamic.initStr("gzip") };
        return Dynamic.initTuple(alloc, &tup);
    } else if (std.ascii.endsWithIgnoreCase(base, ".bz2")) {
        encoding = "bzip2";
        base = base[0 .. base.len - 4];
    } else if (std.ascii.endsWithIgnoreCase(base, ".xz")) {
        encoding = "xz";
        base = base[0 .. base.len - 3];
    } else if (std.ascii.endsWithIgnoreCase(base, ".Z")) {
        encoding = "compress";
        base = base[0 .. base.len - 2];
    }

    var mime_opt: ?[]const u8 = null;
    if (std.mem.lastIndexOfScalar(u8, base, '.')) |dot| {
        const slash = std.mem.lastIndexOfScalar(u8, base, '/') orelse 0;
        if (dot >= slash) mime_opt = lookupExtLower(base[dot..]);
    }

    const m_dyn = if (mime_opt) |m| Dynamic.initStr(m) else Dynamic.initNone();
    const e_dyn = if (encoding) |e| Dynamic.initStr(e) else Dynamic.initNone();
    const tup = [_]Dynamic{ m_dyn, e_dyn };
    return Dynamic.initTuple(alloc, &tup);
}

fn fn_guess_all_extensions(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    const raw = toSlice(args[0]);
    const semi = std.mem.indexOfScalar(u8, raw, ';') orelse raw.len;
    const target = std.mem.trim(u8, raw[0..semi], " \t");
    var list = std.ArrayList(Dynamic).empty;
    errdefer list.deinit(alloc);
    for (builtin_mimes) |entry| {
        if (std.ascii.eqlIgnoreCase(entry.mime, target)) try list.append(alloc, Dynamic.initStr(entry.ext));
    }
    custom_mtx.lock();
    defer custom_mtx.unlock();
    for (custom_mimes.items) |entry| {
        if (std.ascii.eqlIgnoreCase(entry.mime, target)) try list.append(alloc, Dynamic.initStr(entry.ext));
    }
    return Dynamic.initList(list);
}

fn fn_guess_extension(alloc: std.mem.Allocator, args: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    const all = try fn_guess_all_extensions(alloc, args, kw);
    if (all.value.list_type.items.items.len > 0) return all.value.list_type.items.items[0];
    return Dynamic.initNone();
}

fn fn_add_type(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 2) return error.TypeError;
    const c_alloc = std.heap.c_allocator;
    const m = try c_alloc.dupe(u8, toSlice(args[0]));
    errdefer c_alloc.free(m);
    const e = try c_alloc.dupe(u8, toSlice(args[1]));
    errdefer c_alloc.free(e);
    custom_mtx.lock();
    defer custom_mtx.unlock();
    if (custom_mimes.items.len >= 8192) return error.OutOfMemory;
    try custom_mimes.append(c_alloc, .{ .ext = e, .mime = m });
    return Dynamic.initNone();
}

fn getTypesMap() Dynamic {
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    for (builtin_mimes) |entry| _ = d.dictSet(Dynamic.initStr(entry.ext), Dynamic.initStr(entry.mime)) catch {};
    custom_mtx.lock();
    defer custom_mtx.unlock();
    for (custom_mimes.items) |entry| _ = d.dictSet(Dynamic.initStr(entry.ext), Dynamic.initStr(entry.mime)) catch {};
    return d;
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "guess_type") or std.mem.eql(u8, attr, "guess_file_type")) return Dynamic{ .value = .{ .func_type_slice = fn_guess_type } };
    if (std.mem.eql(u8, attr, "guess_extension")) return Dynamic{ .value = .{ .func_type_slice = fn_guess_extension } };
    if (std.mem.eql(u8, attr, "guess_all_extensions")) return Dynamic{ .value = .{ .func_type_slice = fn_guess_all_extensions } };
    if (std.mem.eql(u8, attr, "add_type")) return Dynamic{ .value = .{ .func_type_slice = fn_add_type } };
    if (std.mem.eql(u8, attr, "init")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { inited = true; return Dynamic.initNone(); } }.f } };
    if (std.mem.eql(u8, attr, "inited")) return Dynamic.initBool(inited);
    if (std.mem.eql(u8, attr, "types_map")) return getTypesMap();
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
