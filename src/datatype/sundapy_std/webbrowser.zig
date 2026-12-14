const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => "",
    };
}

fn isSafeUrl(url: []const u8) bool {
    if (url.len == 0 or url.len >= 2047) return false;
    if (url[0] == '-') return false;
    for (url) |c| {
        if (c < 0x20 or c == 0x7F) return false;
    }
    return std.ascii.startsWithIgnoreCase(url, "http://") or
        std.ascii.startsWithIgnoreCase(url, "https://") or
        std.ascii.startsWithIgnoreCase(url, "file://") or
        std.ascii.startsWithIgnoreCase(url, "about:");
}

fn launchBrowser(url: []const u8) bool {
    if (!isSafeUrl(url)) return false;
    var url_buf: [2048]u8 = undefined;
    @memcpy(url_buf[0..url.len], url);
    url_buf[url.len] = 0;

    const pid1_raw = std.os.linux.fork();
    const pid1: isize = @bitCast(pid1_raw);
    if (pid1 < 0) return false;
    if (pid1 == 0) {
        const pid2_raw = std.os.linux.fork();
        const pid2: isize = @bitCast(pid2_raw);
        if (pid2 == 0) {
            const devnull = std.os.linux.open("/dev/null", .{ .ACCMODE = .RDWR, .CLOEXEC = true }, 0);
            const dn: isize = @bitCast(devnull);
            if (dn >= 0) {
                const dn_fd: i32 = @intCast(dn);
                _ = std.os.linux.dup2(dn_fd, 0);
                _ = std.os.linux.dup2(dn_fd, 1);
                _ = std.os.linux.dup2(dn_fd, 2);
                if (dn_fd > 2) _ = std.os.linux.close(dn_fd);
            }
            const argv = [_:null]?[*:0]const u8{ "/usr/bin/xdg-open", @ptrCast(&url_buf), null };
            const envp: [*:null]const ?[*:0]const u8 = @ptrCast(std.c.environ);
            _ = std.os.linux.execve("/usr/bin/xdg-open", &argv, envp);
            std.os.linux.exit_group(127);
        }
        std.os.linux.exit_group(if (pid2 >= 0) 0 else 1);
    }
    var status: i32 = 0;
    while (true) {
        const wrc = std.os.linux.waitpid(@intCast(pid1), &status, 0);
        const wi: isize = @bitCast(wrc);
        if (wi < 0 and std.os.linux.errno(wrc) == .INTR) continue;
        break;
    }
    return status == 0;
}

pub fn open(url_arg: Dynamic, new_arg: Dynamic, autoraise_arg: Dynamic) anyerror!Dynamic {
    _ = new_arg;
    _ = autoraise_arg;
    const url = toSlice(url_arg);
    if (url.len == 0) return Dynamic.initBool(false);
    return Dynamic.initBool(launchBrowser(url));
}

pub fn open_new(url_arg: Dynamic) anyerror!Dynamic {
    return open(url_arg, Dynamic.initInt(1), Dynamic.initBool(true));
}

pub fn open_new_tab(url_arg: Dynamic) anyerror!Dynamic {
    return open(url_arg, Dynamic.initInt(2), Dynamic.initBool(true));
}

pub fn get(using_arg: Dynamic) anyerror!Dynamic {
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    _ = d.setSubscript(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    _ = d.setSubscript(Dynamic.initStr("name"), using_arg);

    const open_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len > 1) {
                return open(args[1], Dynamic.initInt(0), Dynamic.initBool(true));
            }
            if (args.len == 1 and args[0].value == .str_type) {
                return open(args[0], Dynamic.initInt(0), Dynamic.initBool(true));
            }
            return Dynamic.initBool(false);
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("open"), open_fn);

    const open_new_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len > 1) {
                return open_new(args[1]);
            }
            if (args.len == 1 and args[0].value == .str_type) {
                return open_new(args[0]);
            }
            return Dynamic.initBool(false);
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("open_new"), open_new_fn);

    const open_new_tab_fn = Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len > 1) {
                return open_new_tab(args[1]);
            }
            if (args.len == 1 and args[0].value == .str_type) {
                return open_new_tab(args[0]);
            }
            return Dynamic.initBool(false);
        }
    }.f } };
    _ = d.setSubscript(Dynamic.initStr("open_new_tab"), open_new_tab_fn);

    return d;
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "open")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        return open(if (a.len > 0) a[0] else Dynamic.initStr(""), if (a.len > 1) a[1] else Dynamic.initInt(0), if (a.len > 2) a[2] else Dynamic.initBool(true));
    } }.f } };
    if (std.mem.eql(u8, attr, "open_new")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        return open_new(if (a.len > 0) a[0] else Dynamic.initStr(""));
    } }.f } };
    if (std.mem.eql(u8, attr, "open_new_tab")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        return open_new_tab(if (a.len > 0) a[0] else Dynamic.initStr(""));
    } }.f } };
    if (std.mem.eql(u8, attr, "get")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
        return get(if (a.len > 0) a[0] else Dynamic.initNone());
    } }.f } };
    if (std.mem.eql(u8, attr, "Error")) return Dynamic.initStr("Error");
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
