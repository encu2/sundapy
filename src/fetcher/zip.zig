const std = @import("std");
const security = @import("security.zig");

pub fn extractEntry(
    self: std.zip.Iterator.Entry,
    stream: *std.Io.File.Reader,
    filename_buf: []u8,
    dest: std.Io.Dir,
) !void {
    const io = stream.io;
    if (filename_buf.len < self.filename_len)
        return error.ZipInsufficientBuffer;

    switch (self.compression_method) {
        .store, .deflate => {},
        else => return error.UnsupportedCompressionMethod,
    }

    const cd_header = blk: {
        try stream.seekTo(self.header_zip_offset);
        break :blk try stream.interface.takeStruct(std.zip.CentralDirectoryFileHeader, .little);
    };

    try security.validateEntrySafety(self.uncompressed_size, self.compressed_size, cd_header.external_file_attributes);

    var raw_filename_buf: [std.fs.max_path_bytes]u8 = undefined;
    if (raw_filename_buf.len < self.filename_len)
        return error.ZipInsufficientBuffer;

    const raw_filename = raw_filename_buf[0..self.filename_len];
    try stream.seekTo(self.header_zip_offset + @sizeOf(std.zip.CentralDirectoryFileHeader));
    try stream.interface.readSliceAll(raw_filename);

    const filename = try security.sanitizeEntryPath(filename_buf, raw_filename);
    if (filename.len == 0) return;

    if (filename[filename.len - 1] == '/') {
        try dest.createDirPath(io, filename[0 .. filename.len - 1]);
        return;
    }

    const local_header = blk: {
        try stream.seekTo(self.file_offset);
        break :blk try stream.interface.takeStruct(std.zip.LocalFileHeader, .little);
    };
    if (!std.mem.eql(u8, &local_header.signature, &std.zip.local_file_header_sig))
        return error.ZipBadFileOffset;

    const local_data_header_offset: u64 = @as(u64, local_header.filename_len) + @as(u64, local_header.extra_len);

    const out_file = blk: {
        if (std.fs.path.dirname(filename)) |dirname| {
            try dest.createDirPath(io, dirname);
            var parent_dir = try dest.openDir(io, dirname, .{});
            defer parent_dir.close(io);
            const basename = std.fs.path.basename(filename);
            break :blk try parent_dir.createFile(io, basename, .{ .truncate = true });
        }
        break :blk try dest.createFile(io, filename, .{ .truncate = true });
    };
    defer out_file.close(io);

    var out_file_buffer: [8192]u8 = undefined;
    var file_writer = out_file.writer(io, &out_file_buffer);
    const local_data_file_offset: u64 =
        @as(u64, self.file_offset) +
        @as(u64, @sizeOf(std.zip.LocalFileHeader)) +
        local_data_header_offset;
    try stream.seekTo(local_data_file_offset);

    switch (self.compression_method) {
        .store => {
            stream.interface.streamExact64(&file_writer.interface, self.uncompressed_size) catch |err| switch (err) {
                error.ReadFailed => return stream.err orelse err,
                error.WriteFailed => return file_writer.err orelse err,
                error.EndOfStream => return error.ZipDecompressTruncated,
            };
        },
        .deflate => {
            var flate_buffer: [std.compress.flate.max_window_len]u8 = undefined;
            var decompress: std.compress.flate.Decompress = .init(&stream.interface, .raw, &flate_buffer);
            decompress.reader.streamExact64(&file_writer.interface, self.uncompressed_size) catch |err| switch (err) {
                error.ReadFailed => return decompress.err orelse (stream.err orelse err),
                error.WriteFailed => return file_writer.err orelse err,
                error.EndOfStream => return error.ZipDecompressTruncated,
            };
        },
        else => return error.UnsupportedCompressionMethod,
    }
    try file_writer.end();
}

pub fn extractZipFile(io: std.Io, zip_path: []const u8, dest_dir_path: []const u8) !void {
    const cwd = std.Io.Dir.cwd();
    var file = try cwd.openFile(io, zip_path, .{});
    defer file.close(io);

    var dest_dir = try cwd.openDir(io, dest_dir_path, .{});
    defer dest_dir.close(io);

    var file_reader_buf: [8192]u8 = undefined;
    var reader = file.reader(io, &file_reader_buf);

    var iter = try std.zip.Iterator.init(&reader);
    var filename_buf: [std.fs.max_path_bytes]u8 = undefined;

    var entry_count: usize = 0;
    var total_uncompressed: u64 = 0;

    while (try iter.next()) |entry| {
        entry_count += 1;
        total_uncompressed = std.math.add(u64, total_uncompressed, entry.uncompressed_size) catch {
            return security.SecurityError.ArchiveTooLarge;
        };
        try security.validateArchiveLimits(entry_count, total_uncompressed);
        try extractEntry(entry, &reader, &filename_buf, dest_dir);
    }
}

fn dirHasTopLevelExt(io: std.Io, dir: std.Io.Dir, mod_name: []const u8) bool {
    if (mod_name.len == 0) return false;
    var it = dir.iterate();
    while (it.next(io) catch null) |entry| {
        if (entry.kind != .file and entry.kind != .sym_link) continue;
        if (!std.mem.startsWith(u8, entry.name, mod_name)) continue;
        if (entry.name.len <= mod_name.len or entry.name[mod_name.len] != '.') continue;
        if (std.mem.endsWith(u8, entry.name, ".so") or std.mem.endsWith(u8, entry.name, ".pyd")) return true;
    }
    return false;
}

pub fn checkExtractedHasSo(allocator: std.mem.Allocator, io: std.Io, base_dir: []const u8, pkg: []const u8) bool {
    const cwd = std.Io.Dir.cwd();
    var dir = cwd.openDir(io, base_dir, .{ .iterate = true }) catch return false;
    defer dir.close(io);

    var norm_buf: [128]u8 = undefined;
    const norm = if (pkg.len < 128) blk: {
        @memcpy(norm_buf[0..pkg.len], pkg);
        for (norm_buf[0..pkg.len]) |*c| {
            if (c.* == '-' or c.* == '.') c.* = '_';
        }
        break :blk norm_buf[0..pkg.len];
    } else pkg;

    const env_mod = @import("env.zig");

    var it = dir.iterate();
    while (it.next(io) catch null) |entry| {
        if (entry.kind == .directory) {
            const is_dist = std.mem.endsWith(u8, entry.name, ".dist-info");
            const is_egg = std.mem.endsWith(u8, entry.name, ".egg-info");
            if ((is_dist or is_egg) and env_mod.canonicalMatch(entry.name, norm)) {
                if (is_dist) {
                    if (dir.openDir(io, entry.name, .{})) |sub_val| {
                        var sub = sub_val;
                        defer sub.close(io);
                        if (sub.readFileAlloc(io, "RECORD", allocator, @enumFromInt(2 * 1024 * 1024))) |record_content| {
                            defer allocator.free(record_content);
                            if (std.mem.indexOf(u8, record_content, ".so,") != null or
                                std.mem.indexOf(u8, record_content, ".so\n") != null or
                                std.mem.indexOf(u8, record_content, ".so\r") != null or
                                std.mem.indexOf(u8, record_content, ".pyd,") != null or
                                std.mem.indexOf(u8, record_content, ".pyd\n") != null)
                            {
                                return true;
                            }
                        } else |_| {}
                    } else |_| {}
                }
                if (dir.openDir(io, entry.name, .{})) |sub_val| {
                    var sub = sub_val;
                    defer sub.close(io);
                    if (sub.readFileAlloc(io, "top_level.txt", allocator, @enumFromInt(64 * 1024))) |top_level| {
                        defer allocator.free(top_level);
                        var lines = std.mem.splitScalar(u8, top_level, '\n');
                        while (lines.next()) |line| {
                            const mod_name = std.mem.trim(u8, line, " \t\r\n");
                            if (mod_name.len == 0) continue;
                            if (dirHasTopLevelExt(io, dir, mod_name)) return true;
                            if (dir.openDir(io, mod_name, .{ .iterate = true })) |m_sub| {
                                var ms = m_sub;
                                defer ms.close(io);
                                if (scanDirForSo(allocator, io, ms)) return true;
                            } else |_| {}
                        }
                    } else |_| {}
                } else |_| {}
            }
        }
    }

    if (dirHasTopLevelExt(io, dir, norm)) return true;

    var pkg_sub = dir.openDir(io, norm, .{ .iterate = true }) catch return false;
    defer pkg_sub.close(io);

    return scanDirForSo(allocator, io, pkg_sub);
}

pub fn scanDirForSo(allocator: std.mem.Allocator, io: std.Io, root_dir: std.Io.Dir) bool {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const arena_alloc = arena.allocator();

    var stack: std.ArrayList([]const u8) = .empty;

    {
        var iter = root_dir.iterate();
        while (true) {
            const entry_opt = iter.next(io) catch break;
            if (entry_opt == null) break;
            const entry = entry_opt.?;
            if (entry.kind == .file) {
                if (std.mem.endsWith(u8, entry.name, ".so") or std.mem.endsWith(u8, entry.name, ".pyd")) {
                    return true;
                }
            } else if (entry.kind == .directory) {
                if (!std.mem.eql(u8, entry.name, "__pycache__") and !std.mem.startsWith(u8, entry.name, ".")) {
                    const sub_path = arena_alloc.dupe(u8, entry.name) catch continue;
                    stack.append(arena_alloc, sub_path) catch continue;
                }
            }
        }
    }

    while (stack.items.len > 0) {
        const rel_path = stack.pop().?;

        var dir = root_dir.openDir(io, rel_path, .{ .iterate = true }) catch continue;
        defer dir.close(io);

        var iter = dir.iterate();
        while (true) {
            const entry_opt = iter.next(io) catch break;
            if (entry_opt == null) break;
            const entry = entry_opt.?;

            if (entry.kind == .file) {
                if (std.mem.endsWith(u8, entry.name, ".so") or std.mem.endsWith(u8, entry.name, ".pyd")) {
                    return true;
                }
            } else if (entry.kind == .directory) {
                if (!std.mem.eql(u8, entry.name, "__pycache__") and !std.mem.startsWith(u8, entry.name, ".")) {
                    const sub_path = std.fmt.allocPrint(arena_alloc, "{s}/{s}", .{ rel_path, entry.name }) catch continue;
                    stack.append(arena_alloc, sub_path) catch continue;
                }
            }
        }
    }
    return false;
}
