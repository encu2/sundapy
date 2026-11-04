const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

const TCGETS: usize = 0x5401;
const TCSETSF: usize = 0x5404;
const ECHO: u32 = 0o000010;

const Termios = extern struct {
    c_iflag: u32 = 0,
    c_oflag: u32 = 0,
    c_cflag: u32 = 0,
    c_lflag: u32 = 0,
    c_line: u8 = 0,
    c_cc: [32]u8 = [_]u8{0} ** 32,
    c_ispeed: u32 = 0,
    c_ospeed: u32 = 0,
};

pub fn getuser() Dynamic {
    const env_vars = [_][*:0]const u8{ "LOGNAME", "USER", "LNAME", "USERNAME" };
    for (env_vars) |v| {
        if (std.c.getenv(v)) |val| {
            const s = std.mem.span(val);
            if (s.len > 0) return Dynamic.initStr(s);
        }
    }

    const uid = std.os.linux.getuid();
    if (uid == 0) return Dynamic.initStr("root");

    const alloc = std.heap.c_allocator;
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

    // Print prompt to stderr
    if (prompt.len > 0) {
        _ = std.os.linux.write(2, prompt.ptr, prompt.len);
    }

    const stdin_fd: i32 = 0;
    var orig_tio: Termios = .{};
    const is_tty = (std.os.linux.ioctl(stdin_fd, TCGETS, @intFromPtr(&orig_tio)) == 0);

    if (is_tty) {
        var raw_tio = orig_tio;
        raw_tio.c_lflag &= ~ECHO;
        _ = std.os.linux.ioctl(stdin_fd, TCSETSF, @intFromPtr(&raw_tio));
    }
    defer {
        if (is_tty) {
            _ = std.os.linux.ioctl(stdin_fd, TCSETSF, @intFromPtr(&orig_tio));
            const nl = "\n";
            _ = std.os.linux.write(2, nl.ptr, nl.len);
        }
    }

    const alloc = std.heap.c_allocator;
    var line_buf = std.ArrayList(u8).empty;

    var byte: [1]u8 = undefined;
    while (true) {
        const rc = std.os.linux.read(stdin_fd, &byte, 1);
        const n: isize = @bitCast(rc);
        if (n <= 0) break;
        if (byte[0] == '\n' or byte[0] == '\r') break;
        line_buf.append(alloc, byte[0]) catch break;
    }

    return Dynamic.initStr(line_buf.toOwnedSlice(alloc) catch "");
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
