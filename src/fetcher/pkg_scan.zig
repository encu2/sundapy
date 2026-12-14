const std = @import("std");

pub fn canonicalMatch(entry_stem: []const u8, norm_pkg: []const u8) bool {
    if (entry_stem.len < norm_pkg.len) return false;
    for (norm_pkg, 0..) |c, i| {
        const e = entry_stem[i];
        const c_norm = if (c == '-' or c == '.') '_' else std.ascii.toLower(c);
        const e_norm = if (e == '-' or e == '.') '_' else std.ascii.toLower(e);
        if (c_norm != e_norm) return false;
    }
    if (entry_stem.len > norm_pkg.len) {
        const next_c = entry_stem[norm_pkg.len];
        if (next_c != '-' and next_c != '.') return false;
    }
    return true;
}

pub fn canonicalPkgName(allocator: std.mem.Allocator, name: []const u8) ![]const u8 {
    const result = try allocator.dupe(u8, name);
    for (result) |*c| {
        if (c.* == '_' or c.* == '.') c.* = '-' else c.* = std.ascii.toLower(c.*);
    }
    return result;
}

pub fn appendUnique(allocator: std.mem.Allocator, list: *std.ArrayList([]const u8), item: []const u8) !void {
    for (list.items) |existing| {
        if (std.ascii.eqlIgnoreCase(existing, item)) return;
    }
    try list.append(allocator, try allocator.dupe(u8, item));
}

pub fn parseRequirementLine(line: []const u8) ?[]const u8 {
    var s = std.mem.trim(u8, line, " \t\r\n");
    if (s.len == 0 or s[0] == '#') return null;
    if (std.mem.indexOfScalar(u8, s, '#')) |idx| s = std.mem.trim(u8, s[0..idx], " \t\r\n");
    if (s.len == 0) return null;

    if (std.mem.startsWith(u8, s, "-e ")) s = std.mem.trim(u8, s[3..], " \t\r\n") else if (std.mem.startsWith(u8, s, "-e=")) s = std.mem.trim(u8, s[3..], " \t\r\n") else if (std.mem.startsWith(u8, s, "--editable ")) s = std.mem.trim(u8, s[11..], " \t\r\n") else if (std.mem.startsWith(u8, s, "--editable=")) s = std.mem.trim(u8, s[11..], " \t\r\n");

    if (std.mem.startsWith(u8, s, "-i ") or std.mem.startsWith(u8, s, "--index-url") or
        std.mem.startsWith(u8, s, "--extra-index-url") or std.mem.startsWith(u8, s, "-f ") or
        std.mem.startsWith(u8, s, "--find-links")) return null;

    if (std.mem.indexOfScalar(u8, s, '[')) |b| s = s[0..b];
    if (std.mem.indexOfScalar(u8, s, '(')) |p| s = s[0..p];

    var cut_len: usize = s.len;
    for (s, 0..) |c, i| {
        if (c == '=' or c == '>' or c == '<' or c == '~' or c == '!' or c == ';' or c == '@' or c == '(') {
            cut_len = i;
            break;
        }
    }
    s = std.mem.trim(u8, s[0..cut_len], " \t\r\n");
    if (s.len == 0) return null;
    return s;
}

pub fn parseRequirementsFile(allocator: std.mem.Allocator, io: std.Io, file_path: []const u8, packages: *std.ArrayList([]const u8)) !void {
    return parseRequirementsFileDepth(allocator, io, file_path, packages, 0);
}

fn parseRequirementsFileDepth(allocator: std.mem.Allocator, io: std.Io, file_path: []const u8, packages: *std.ArrayList([]const u8), depth: usize) anyerror!void {
    if (depth >= 16) return error.RequirementsRecursionLimit;
    const cwd = std.Io.Dir.cwd();
    const content = cwd.readFileAlloc(io, file_path, allocator, @enumFromInt(10 * 1024 * 1024)) catch |err| {
        std.debug.print("Failed to read requirements file '{s}': {any}\n", .{ file_path, err });
        return err;
    };
    defer allocator.free(content);
    const dir_part = std.fs.path.dirname(file_path);

    var line_iter = std.mem.splitScalar(u8, content, '\n');
    while (line_iter.next()) |raw_line| {
        const trimmed = std.mem.trim(u8, raw_line, " \t\r\n");
        if (std.mem.startsWith(u8, trimmed, "-r ") or std.mem.startsWith(u8, trimmed, "-r=") or
            std.mem.startsWith(u8, trimmed, "--requirement ") or std.mem.startsWith(u8, trimmed, "--requirement="))
        {
            const pref_len: usize = if (std.mem.startsWith(u8, trimmed, "--requirement")) 14 else 3;
            const nested_raw = std.mem.trim(u8, trimmed[pref_len..], " \t");
            const resolved_path = if (dir_part != null and !std.mem.startsWith(u8, nested_raw, "/"))
                try std.fmt.allocPrint(allocator, "{s}/{s}", .{ dir_part.?, nested_raw })
            else
                try allocator.dupe(u8, nested_raw);
            defer allocator.free(resolved_path);
            try parseRequirementsFileDepth(allocator, io, resolved_path, packages, depth + 1);
        } else if (std.mem.startsWith(u8, trimmed, "-e ") or std.mem.startsWith(u8, trimmed, "-e=") or
            std.mem.startsWith(u8, trimmed, "--editable ") or std.mem.startsWith(u8, trimmed, "--editable="))
        {
            const pref_len: usize = if (std.mem.startsWith(u8, trimmed, "--editable")) 11 else 3;
            const nested = std.mem.trim(u8, trimmed[pref_len..], " \t");
            const is_rel = std.mem.startsWith(u8, nested, "./") or std.mem.startsWith(u8, nested, "../") or std.mem.eql(u8, nested, ".");
            const resolved = if (dir_part != null and is_rel)
                try std.fmt.allocPrint(allocator, "{s}/{s}", .{ dir_part.?, nested })
            else
                try allocator.dupe(u8, nested);
            defer allocator.free(resolved);
            try appendUnique(allocator, packages, resolved);
        } else if (parseRequirementLine(raw_line)) |pkg_name| {
            try appendUnique(allocator, packages, pkg_name);
        }
    }
}

pub fn isLocalDirectory(io: std.Io, path: []const u8) bool {
    const trimmed = std.mem.trim(u8, path, " \t\r\n");
    if (trimmed.len == 0) return false;
    var dir = std.Io.Dir.cwd().openDir(io, trimmed, .{}) catch return false;
    dir.close(io);
    return true;
}

pub fn isInstallableLocalProject(io: std.Io, path: []const u8) bool {
    const trimmed = std.mem.trim(u8, path, " \t\r\n");
    if (trimmed.len == 0) return false;
    var dir = std.Io.Dir.cwd().openDir(io, trimmed, .{}) catch return false;
    defer dir.close(io);
    if (dir.access(io, "pyproject.toml", .{})) |_| return true else |_| {}
    if (dir.access(io, "setup.py", .{})) |_| return true else |_| {}
    if (dir.access(io, "setup.cfg", .{})) |_| return true else |_| {}
    return false;
}

pub fn isPythonScript(path: []const u8) bool {
    return std.mem.endsWith(u8, std.mem.trim(u8, path, " \t\r\n"), ".py");
}

pub fn isLocalProjectPath(io: std.Io, path: []const u8) bool {
    const trimmed = std.mem.trim(u8, path, " \t\r\n");
    if (trimmed.len == 0 or isPythonScript(trimmed)) return false;
    return isInstallableLocalProject(io, trimmed) or isLocalDirectory(io, trimmed);
}

pub fn isPackageInstalled(io: std.Io, pkg: []const u8) bool {
    const cwd = std.Io.Dir.cwd();
    var dir = cwd.openDir(io, ".cache/pyLibrary", .{ .iterate = true }) catch return false;
    defer dir.close(io);

    var norm_buf: [128]u8 = undefined;
    const norm = if (pkg.len < 128) blk: {
        @memcpy(norm_buf[0..pkg.len], pkg);
        for (norm_buf[0..pkg.len]) |*c| if (c.* == '-' or c.* == '.') {
            c.* = '_';
        };
        break :blk norm_buf[0..pkg.len];
    } else pkg;

    var check_buf: [256]u8 = undefined;
    const p1 = std.fmt.bufPrint(&check_buf, "{s}", .{norm}) catch return false;
    if (dir.access(io, p1, .{})) |_| return true else |_| {}
    const p2 = std.fmt.bufPrint(&check_buf, "{s}.py", .{norm}) catch return false;
    if (dir.access(io, p2, .{})) |_| return true else |_| {}

    var lower_buf: [128]u8 = undefined;
    const lower_norm = if (norm.len < 128) blk: {
        for (norm, 0..) |c, i| lower_buf[i] = std.ascii.toLower(c);
        break :blk lower_buf[0..norm.len];
    } else norm;

    if (!std.mem.eql(u8, norm, lower_norm)) {
        const p3 = std.fmt.bufPrint(&check_buf, "{s}", .{lower_norm}) catch return false;
        if (dir.access(io, p3, .{})) |_| return true else |_| {}
        const p4 = std.fmt.bufPrint(&check_buf, "{s}.py", .{lower_norm}) catch return false;
        if (dir.access(io, p4, .{})) |_| return true else |_| {}
    }

    var it = dir.iterate();
    while (it.next(io) catch null) |entry| {
        if (entry.kind == .directory and (std.mem.endsWith(u8, entry.name, ".dist-info") or std.mem.endsWith(u8, entry.name, ".egg-info"))) {
            if (canonicalMatch(entry.name, norm)) return true;
        }
    }
    return false;
}
