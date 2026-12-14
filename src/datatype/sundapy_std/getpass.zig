const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

const MAX_PASS_LEN: usize = 4096;

pub fn getuser() Dynamic {
    const alloc = std.heap.c_allocator;
    const env_vars = [_][*:0]const u8{ "LOGNAME", "USER", "LNAME", "USERNAME" };
    for (env_vars) |v| {
        if (std.c.getenv(v)) |val| {
            const s = std.mem.span(val);
            if (s.len > 0) return Dynamic.initStr(alloc.dupe(u8, s) catch s);
        }
    }

    const uid = std.os.linux.getuid();
    if (uid == 0) return Dynamic.initStr("root");

    // Fallback to /etc/passwd lookup for current uid (bounded 4 MiB read)
    const pw_fd_raw = std.os.linux.open("/etc/passwd", .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
    const pw_fd_i: isize = @bitCast(pw_fd_raw);
    if (pw_fd_i >= 0) {
        const pw_fd: i32 = @intCast(pw_fd_i);
        defer _ = std.os.linux.close(pw_fd);
        var uid_buf: [32]u8 = undefined;
        const uid_txt = std.fmt.bufPrint(&uid_buf, "{d}", .{uid}) catch "";
        var file_buf = std.ArrayList(u8).empty;
        defer file_buf.deinit(alloc);
        var chunk: [4096]u8 = undefined;
        while (file_buf.items.len < 4 * 1024 * 1024) {
            const rc = std.os.linux.read(pw_fd, &chunk, chunk.len);
            const n: isize = @bitCast(rc);
            if (n < 0) {
                if (std.os.linux.errno(rc) == .INTR) continue;
                break;
            }
            if (n == 0) break;
            file_buf.appendSlice(alloc, chunk[0..@intCast(n)]) catch break;
        }
        var lines = std.mem.splitScalar(u8, file_buf.items, '\n');
        while (lines.next()) |line| {
            if (line.len == 0 or line[0] == '#') continue;
            var cols = std.mem.splitScalar(u8, line, ':');
            const name = cols.next() orelse continue;
            _ = cols.next() orelse continue;
            const col_uid = cols.next() orelse continue;
            if (uid_txt.len > 0 and std.mem.eql(u8, col_uid, uid_txt) and name.len > 0) {
                return Dynamic.initStr(alloc.dupe(u8, name) catch "user");
            }
        }
    }

    const uid_str = std.fmt.allocPrint(alloc, "{d}", .{uid}) catch return Dynamic.initStr("user");
    return Dynamic.initStr(uid_str);
}

pub fn getpass(prompt_arg: anytype, stream_arg: anytype) Dynamic {
    _ = stream_arg;
    const prompt_dyn = Dynamic.fromAny(prompt_arg);
    const prompt: []const u8 = switch (prompt_dyn.value) {
        .str_type => |s| s,
        .none_type => "Password: ",
        else => "Password: ",
    };

    const tty_raw = std.os.linux.open("/dev/tty", .{ .ACCMODE = .RDWR, .CLOEXEC = true }, 0);
    const tty_i: isize = @bitCast(tty_raw);
    const use_tty = tty_i >= 0;
    const in_fd: i32 = if (use_tty) @intCast(tty_i) else 0;
    const prompt_fd: i32 = if (use_tty) in_fd else 2;
    defer if (use_tty) {
        _ = std.os.linux.close(in_fd);
    };

    if (prompt.len > 0) {
        var off: usize = 0;
        while (off < prompt.len) {
            const wrc = std.os.linux.write(prompt_fd, prompt[off..].ptr, prompt.len - off);
            const wn: isize = @bitCast(wrc);
            if (wn < 0) {
                if (std.os.linux.errno(wrc) == .INTR) continue;
                break;
            }
            if (wn == 0) break;
            off += @intCast(wn);
        }
    }

    var orig_tio: std.os.linux.termios = undefined;
    const is_tty = (@as(isize, @bitCast(std.os.linux.tcgetattr(in_fd, &orig_tio))) == 0);

    if (is_tty) {
        var raw_tio = orig_tio;
        raw_tio.lflag.ECHO = false;
        _ = std.os.linux.tcsetattr(in_fd, .FLUSH, &raw_tio);
    }
    defer {
        if (is_tty) {
            _ = std.os.linux.tcsetattr(in_fd, .FLUSH, &orig_tio);
            const nl = "\n";
            _ = std.os.linux.write(prompt_fd, nl.ptr, nl.len);
        }
    }

    const alloc = std.heap.c_allocator;
    var line_buf = std.ArrayList(u8).empty;
    errdefer line_buf.deinit(alloc);

    var byte: [1]u8 = undefined;
    while (line_buf.items.len < MAX_PASS_LEN) {
        const rc = std.os.linux.read(in_fd, &byte, 1);
        const n: isize = @bitCast(rc);
        if (n < 0) {
            if (std.os.linux.errno(rc) == .INTR) continue;
            break;
        }
        if (n == 0) break;
        if (byte[0] == '\n' or byte[0] == '\r') break;
        line_buf.append(alloc, byte[0]) catch break;
    }

    return Dynamic.initStr(line_buf.toOwnedSlice(alloc) catch {
        line_buf.deinit(alloc);
        return Dynamic.initStr("");
    });
}

fn dyn_getuser(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    return getuser();
}

fn dyn_getpass(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const prompt = if (args.len > 0) args[0] else Dynamic.initStr("Password: ");
    const stream = if (args.len > 1) args[1] else Dynamic.initNone();
    return getpass(prompt, stream);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "getuser")) return Dynamic{ .value = .{ .func_type_slice = dyn_getuser } };
    if (std.mem.eql(u8, attr, "getpass")) return Dynamic{ .value = .{ .func_type_slice = dyn_getpass } };
    if (std.mem.eql(u8, attr, "GetPassWarning")) return Dynamic.initStr("GetPassWarning");
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
