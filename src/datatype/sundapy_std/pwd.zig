const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;
const linux = std.os.linux;

const PW_FIELDS = [7][]const u8{
    "pw_name", "pw_passwd", "pw_uid", "pw_gid", "pw_gecos", "pw_dir", "pw_shell",
};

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

fn pw_len(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    return Dynamic.initInt(7);
}

fn pw_getitem(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 2 or args[0].value != .dict_type) return error.TypeError;
    const d = args[0].value.dict_type;
    if (args[1].value == .str_type) return d.get(args[1]) orelse error.KeyError;
    var idx = try asI64(args[1]);
    if (idx < 0) idx += 7;
    if (idx < 0 or idx >= 7) return error.IndexError;
    return d.get(Dynamic.initStr(PW_FIELDS[@intCast(idx)])) orelse Dynamic.initNone();
}

fn pw_repr(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 1 or args[0].value != .dict_type) return Dynamic.initStr("pwd.struct_passwd()");
    const d = args[0].value.dict_type;
    const n = if (d.get(Dynamic.initStr("pw_name"))) |v| (if (v.value == .str_type) v.value.str_type else "") else "";
    const u = if (d.get(Dynamic.initStr("pw_uid"))) |v| (asI64(v) catch 0) else 0;
    const g = if (d.get(Dynamic.initStr("pw_gid"))) |v| (asI64(v) catch 0) else 0;
    const s = try std.fmt.allocPrint(alloc, "pwd.struct_passwd(pw_name='{s}', pw_uid={d}, pw_gid={d})", .{ n, u, g });
    return Dynamic.initStr(s);
}

fn makePasswd(
    alloc: std.mem.Allocator,
    name: []const u8,
    passwd: []const u8,
    uid: i64,
    gid: i64,
    gecos: []const u8,
    dir: []const u8,
    shell: []const u8,
) !Dynamic {
    const d = Dynamic.initDict(alloc);
    putRaw(d, "__bind_methods__", Dynamic.initBool(true));
    putRaw(d, "pw_name", Dynamic.initStr(try alloc.dupe(u8, name)));
    putRaw(d, "pw_passwd", Dynamic.initStr(try alloc.dupe(u8, passwd)));
    putRaw(d, "pw_uid", Dynamic.initInt(uid));
    putRaw(d, "pw_gid", Dynamic.initInt(gid));
    putRaw(d, "pw_gecos", Dynamic.initStr(try alloc.dupe(u8, gecos)));
    putRaw(d, "pw_dir", Dynamic.initStr(try alloc.dupe(u8, dir)));
    putRaw(d, "pw_shell", Dynamic.initStr(try alloc.dupe(u8, shell)));
    putRaw(d, "__len__", Dynamic{ .value = .{ .func_type_slice = pw_len } });
    putRaw(d, "__getitem__", Dynamic{ .value = .{ .func_type_slice = pw_getitem } });
    putRaw(d, "__repr__", Dynamic{ .value = .{ .func_type_slice = pw_repr } });
    putRaw(d, "__str__", Dynamic{ .value = .{ .func_type_slice = pw_repr } });
    return d;
}

fn readPasswdFile(alloc: std.mem.Allocator) ![]u8 {
    const rc = linux.openat(linux.AT.FDCWD, "/etc/passwd", .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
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

const ParsedLine = struct {
    name: []const u8,
    passwd: []const u8,
    uid: i64,
    gid: i64,
    gecos: []const u8,
    dir: []const u8,
    shell: []const u8,
};

fn parsePasswdLine(raw_line: []const u8) ?ParsedLine {
    const line = std.mem.trimEnd(u8, raw_line, "\r");
    if (line.len == 0 or line[0] == '#') return null;
    var parts: [7][]const u8 = undefined;
    var it = std.mem.splitScalar(u8, line, ':');
    var idx: usize = 0;
    while (idx < 7) : (idx += 1) {
        parts[idx] = it.next() orelse return null;
    }
    const uid = std.fmt.parseInt(i64, parts[2], 10) catch return null;
    const gid = std.fmt.parseInt(i64, parts[3], 10) catch return null;
    return .{
        .name = parts[0],
        .passwd = parts[1],
        .uid = uid,
        .gid = gid,
        .gecos = parts[4],
        .dir = parts[5],
        .shell = parts[6],
    };
}

fn fn_getpwuid(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    const uid_d = if (args.len > 0) args[0] else kwGet(kwargs, "uid") orelse return error.TypeError;
    const target_uid = try asI64(uid_d);
    const content = try readPasswdFile(alloc);
    defer alloc.free(content);

    var lines = std.mem.splitScalar(u8, content, '\n');
    while (lines.next()) |line| {
        if (parsePasswdLine(line)) |p| {
            if (p.uid == target_uid) {
                return makePasswd(alloc, p.name, p.passwd, p.uid, p.gid, p.gecos, p.dir, p.shell);
            }
        }
    }
    return error.KeyError;
}

fn fn_getpwnam(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    const name_d = if (args.len > 0) args[0] else kwGet(kwargs, "name") orelse return error.TypeError;
    if (name_d.value != .str_type) return error.TypeError;
    const target_name = name_d.value.str_type;

    const content = try readPasswdFile(alloc);
    defer alloc.free(content);

    var lines = std.mem.splitScalar(u8, content, '\n');
    while (lines.next()) |line| {
        if (parsePasswdLine(line)) |p| {
            if (std.mem.eql(u8, p.name, target_name)) {
                return makePasswd(alloc, p.name, p.passwd, p.uid, p.gid, p.gecos, p.dir, p.shell);
            }
        }
    }
    return error.KeyError;
}

fn fn_getpwall(alloc: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const content = try readPasswdFile(alloc);
    defer alloc.free(content);

    var list = std.ArrayList(Dynamic).empty;
    errdefer list.deinit(alloc);
    var lines = std.mem.splitScalar(u8, content, '\n');
    while (lines.next()) |line| {
        if (parsePasswdLine(line)) |p| {
            const entry = try makePasswd(alloc, p.name, p.passwd, p.uid, p.gid, p.gecos, p.dir, p.shell);
            try list.append(alloc, entry);
        }
    }
    return Dynamic.initList(list);
}

fn fn_struct_passwd(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 1 or args[0].len() < 7) return error.TypeError;
    const seq = args[0];
    const s0 = if (seq.getItem(0).value == .str_type) seq.getItem(0).value.str_type else return error.TypeError;
    const s1 = if (seq.getItem(1).value == .str_type) seq.getItem(1).value.str_type else return error.TypeError;
    const uid_v = try asI64(seq.getItem(2));
    const gid_v = try asI64(seq.getItem(3));
    const s4 = if (seq.getItem(4).value == .str_type) seq.getItem(4).value.str_type else return error.TypeError;
    const s5 = if (seq.getItem(5).value == .str_type) seq.getItem(5).value.str_type else return error.TypeError;
    const s6 = if (seq.getItem(6).value == .str_type) seq.getItem(6).value.str_type else return error.TypeError;
    return makePasswd(alloc, s0, s1, uid_v, gid_v, s4, s5, s6);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "getpwuid")) return Dynamic{ .value = .{ .func_type_slice = fn_getpwuid } };
    if (std.mem.eql(u8, attr, "getpwnam")) return Dynamic{ .value = .{ .func_type_slice = fn_getpwnam } };
    if (std.mem.eql(u8, attr, "getpwall")) return Dynamic{ .value = .{ .func_type_slice = fn_getpwall } };
    if (std.mem.eql(u8, attr, "struct_passwd")) return Dynamic{ .value = .{ .func_type_slice = fn_struct_passwd } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
