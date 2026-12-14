const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;
const linux = std.os.linux;

const GR_FIELDS = [4][]const u8{ "gr_name", "gr_passwd", "gr_gid", "gr_mem" };

inline fn kwGet(kwargs: ?Dynamic, key: []const u8) ?Dynamic {
    if (kwargs) |kw| {
        if (kw.value == .dict_type) return kw.value.dict_type.get(Dynamic.initStr(key));
    }
    return null;
}

inline fn asI64(d: Dynamic) !i64 {
    return switch (d.value) {
        .i64_type => |v| v, .i32_type => |v| v, .i16_type => |v| v, .i8_type => |v| v,
        .u64_type => |v| if (v <= std.math.maxInt(i64)) @intCast(v) else error.Overflow,
        .u32_type => |v| v, .u16_type => |v| v, .u8_type => |v| v,
        .bool_type => |v| if (v) 1 else 0,
        else => error.TypeError,
    };
}

inline fn putRaw(d: Dynamic, key: []const u8, val: Dynamic) void {
    d.value.dict_type.put(Dynamic.initStr(key), val) catch {};
}

fn gr_len(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    return Dynamic.initInt(4);
}

fn gr_getitem(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 2 or args[0].value != .dict_type) return error.TypeError;
    const d = args[0].value.dict_type;
    if (args[1].value == .str_type) return d.get(args[1]) orelse error.KeyError;
    var idx = try asI64(args[1]);
    if (idx < 0) idx += 4;
    if (idx < 0 or idx >= 4) return error.IndexError;
    return d.get(Dynamic.initStr(GR_FIELDS[@intCast(idx)])) orelse Dynamic.initNone();
}

fn makeGroup(alloc: std.mem.Allocator, name: []const u8, passwd: []const u8, gid: i64, mem_csv: []const u8) !Dynamic {
    var mem_list = std.ArrayList(Dynamic).empty;
    errdefer mem_list.deinit(alloc);
    if (mem_csv.len > 0) {
        var it = std.mem.splitScalar(u8, mem_csv, ',');
        while (it.next()) |m| {
            const trimmed = std.mem.trim(u8, m, " \t\r");
            if (trimmed.len > 0) {
                try mem_list.append(alloc, Dynamic.initStr(try alloc.dupe(u8, trimmed)));
            }
        }
    }

    const d = Dynamic.initDict(alloc);
    putRaw(d, "__bind_methods__", Dynamic.initBool(true));
    putRaw(d, "gr_name", Dynamic.initStr(try alloc.dupe(u8, name)));
    putRaw(d, "gr_passwd", Dynamic.initStr(try alloc.dupe(u8, passwd)));
    putRaw(d, "gr_gid", Dynamic.initInt(gid));
    putRaw(d, "gr_mem", Dynamic.initList(mem_list));
    putRaw(d, "__len__", Dynamic{ .value = .{ .func_type_slice = gr_len } });
    putRaw(d, "__getitem__", Dynamic{ .value = .{ .func_type_slice = gr_getitem } });
    return d;
}

fn readGroupFile(alloc: std.mem.Allocator) ![]u8 {
    const rc = linux.openat(linux.AT.FDCWD, "/etc/group", .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
    if (@as(isize, @bitCast(rc)) < 0) return error.OSError;
    const fd: i32 = @intCast(rc);
    defer _ = linux.close(fd);

    const max_bytes: usize = 4 * 1024 * 1024;
    var buf = std.ArrayList(u8).empty;
    errdefer buf.deinit(alloc);
    var chunk: [4096]u8 = undefined;
    while (buf.items.len < max_bytes) {
        const n_rc = linux.read(fd, &chunk, @min(chunk.len, max_bytes - buf.items.len));
        const n = @as(isize, @bitCast(n_rc));
        if (n < 0) {
            if (linux.errno(n_rc) == .INTR) continue;
            return error.OSError;
        }
        if (n == 0) break;
        try buf.appendSlice(alloc, chunk[0..@intCast(n)]);
    }
    return buf.toOwnedSlice(alloc);
}

const ParsedGroup = struct {
    name: []const u8,
    passwd: []const u8,
    gid: i64,
    mem_csv: []const u8,
};

fn parseGroupLine(raw_line: []const u8) ?ParsedGroup {
    const line = std.mem.trimEnd(u8, raw_line, "\r");
    if (line.len == 0 or line[0] == '#') return null;
    var it = std.mem.splitScalar(u8, line, ':');
    const name = it.next() orelse return null;
    const passwd = it.next() orelse return null;
    const gid_s = it.next() orelse return null;
    const mem_csv = it.next() orelse "";
    const gid = std.fmt.parseInt(i64, gid_s, 10) catch return null;
    return .{ .name = name, .passwd = passwd, .gid = gid, .mem_csv = mem_csv };
}

fn fn_getgrgid(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    const gid_d = if (args.len > 0) args[0] else kwGet(kwargs, "id") orelse kwGet(kwargs, "gid") orelse return error.TypeError;
    const target_gid = try asI64(gid_d);
    const content = try readGroupFile(alloc);
    defer alloc.free(content);

    var lines = std.mem.splitScalar(u8, content, '\n');
    while (lines.next()) |line| {
        if (parseGroupLine(line)) |g| {
            if (g.gid == target_gid) return makeGroup(alloc, g.name, g.passwd, g.gid, g.mem_csv);
        }
    }
    return error.KeyError;
}

fn fn_getgrnam(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    const name_d = if (args.len > 0) args[0] else kwGet(kwargs, "name") orelse return error.TypeError;
    if (name_d.value != .str_type) return error.TypeError;
    const target_name = name_d.value.str_type;

    const content = try readGroupFile(alloc);
    defer alloc.free(content);

    var lines = std.mem.splitScalar(u8, content, '\n');
    while (lines.next()) |line| {
        if (parseGroupLine(line)) |g| {
            if (std.mem.eql(u8, g.name, target_name)) return makeGroup(alloc, g.name, g.passwd, g.gid, g.mem_csv);
        }
    }
    return error.KeyError;
}

fn fn_getgrall(alloc: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const content = try readGroupFile(alloc);
    defer alloc.free(content);

    var list = std.ArrayList(Dynamic).empty;
    errdefer list.deinit(alloc);
    var lines = std.mem.splitScalar(u8, content, '\n');
    while (lines.next()) |line| {
        if (parseGroupLine(line)) |g| {
            try list.append(alloc, try makeGroup(alloc, g.name, g.passwd, g.gid, g.mem_csv));
        }
    }
    return Dynamic.initList(list);
}

fn fn_struct_group(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 1 or args[0].len() < 4) return error.TypeError;
    const seq = args[0];
    const s0 = if (seq.getItem(0).value == .str_type) seq.getItem(0).value.str_type else return error.TypeError;
    const s1 = if (seq.getItem(1).value == .str_type) seq.getItem(1).value.str_type else return error.TypeError;
    const g2 = try asI64(seq.getItem(2));
    const mem_in = seq.getItem(3);
    var mem_list = std.ArrayList(Dynamic).empty;
    for (0..mem_in.len()) |i| try mem_list.append(alloc, mem_in.getItem(i));
    const d = Dynamic.initDict(alloc);
    putRaw(d, "__bind_methods__", Dynamic.initBool(true));
    putRaw(d, "gr_name", Dynamic.initStr(try alloc.dupe(u8, s0)));
    putRaw(d, "gr_passwd", Dynamic.initStr(try alloc.dupe(u8, s1)));
    putRaw(d, "gr_gid", Dynamic.initInt(g2));
    putRaw(d, "gr_mem", Dynamic.initList(mem_list));
    putRaw(d, "__len__", Dynamic{ .value = .{ .func_type_slice = gr_len } });
    putRaw(d, "__getitem__", Dynamic{ .value = .{ .func_type_slice = gr_getitem } });
    return d;
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "getgrgid")) return Dynamic{ .value = .{ .func_type_slice = fn_getgrgid } };
    if (std.mem.eql(u8, attr, "getgrnam")) return Dynamic{ .value = .{ .func_type_slice = fn_getgrnam } };
    if (std.mem.eql(u8, attr, "getgrall")) return Dynamic{ .value = .{ .func_type_slice = fn_getgrall } };
    if (std.mem.eql(u8, attr, "struct_group")) return Dynamic{ .value = .{ .func_type_slice = fn_struct_group } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
