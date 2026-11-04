const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

pub var fault_enabled: bool = false;
pub var target_fd: i32 = 2; // stderr
pub var all_threads_enabled: bool = true;

const SIGSEGV = 11;
const SIGFPE = 8;
const SIGABRT = 6;
const SIGBUS = 7;
const SIGILL = 4;

fn handleFault(sig: std.os.linux.SIG) callconv(.c) void {
    var buf: [128]u8 = undefined;
    const msg = std.fmt.bufPrint(&buf, "Fatal Python/SundaPy error: Segmentation fault or fatal signal {d}\n\n", .{@intFromEnum(sig)}) catch "Fatal Python/SundaPy error\n\n";
    _ = std.os.linux.write(target_fd, msg.ptr, msg.len);
    dump_traceback_fd(target_fd, all_threads_enabled);
    std.os.linux.exit(139);
}

pub fn dump_traceback_fd(fd: i32, all_threads: bool) void {
    _ = all_threads;
    const msg = "Current thread 0x0001 (most recent call first):\n  <native frame execution>\n";
    _ = std.os.linux.write(fd, msg.ptr, msg.len);
}

pub fn enable(file_arg: anytype, all_threads_arg: anytype) void {
    const f_d = Dynamic.fromAny(file_arg);
    const at_d = Dynamic.fromAny(all_threads_arg);

    target_fd = 2;
    if (f_d.value == .i64_type) {
        target_fd = @intCast(f_d.value.i64_type);
    }
    all_threads_enabled = at_d.toBool();

    var act: std.os.linux.Sigaction = .{
        .handler = .{ .handler = handleFault },
        .mask = std.os.linux.sigemptyset(),
        .flags = 0,
    };
    _ = std.os.linux.sigaction(.SEGV, &act, null);
    _ = std.os.linux.sigaction(.FPE, &act, null);
    _ = std.os.linux.sigaction(.ABRT, &act, null);
    _ = std.os.linux.sigaction(.BUS, &act, null);
    _ = std.os.linux.sigaction(.ILL, &act, null);

    fault_enabled = true;
}

pub fn disable() void {
    if (!fault_enabled) return;
    var act: std.os.linux.Sigaction = .{
        .handler = .{ .handler = std.os.linux.SIG.DFL },
        .mask = std.os.linux.sigemptyset(),
        .flags = 0,
    };
    _ = std.os.linux.sigaction(.SEGV, &act, null);
    _ = std.os.linux.sigaction(.FPE, &act, null);
    _ = std.os.linux.sigaction(.ABRT, &act, null);
    _ = std.os.linux.sigaction(.BUS, &act, null);
    _ = std.os.linux.sigaction(.ILL, &act, null);

    fault_enabled = false;
}


pub fn is_enabled() bool {
    return fault_enabled;
}

pub fn dump_traceback(file_arg: anytype, all_threads_arg: anytype) void {
    const f_d = Dynamic.fromAny(file_arg);
    const at_d = Dynamic.fromAny(all_threads_arg);
    var fd: i32 = target_fd;
    if (f_d.value == .i64_type) {
        fd = @intCast(f_d.value.i64_type);
    }
    dump_traceback_fd(fd, at_d.toBool());
}

fn dyn_enable(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const f = if (args.len > 0) args[0] else Dynamic.initInt(2);
    const at = if (args.len > 1) args[1] else Dynamic.initBool(true);
    enable(f, at);
    return Dynamic.initNone();
}

fn dyn_disable(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    disable();
    return Dynamic.initNone();
}

fn dyn_is_enabled(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    return Dynamic.initBool(is_enabled());
}

fn dyn_dump_traceback(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const f = if (args.len > 0) args[0] else Dynamic.initInt(2);
    const at = if (args.len > 1) args[1] else Dynamic.initBool(true);
    dump_traceback(f, at);
    return Dynamic.initNone();
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "enable")) return Dynamic{ .value = .{ .func_type_slice = dyn_enable } };
    if (std.mem.eql(u8, attr, "disable")) return Dynamic{ .value = .{ .func_type_slice = dyn_disable } };
    if (std.mem.eql(u8, attr, "is_enabled")) return Dynamic{ .value = .{ .func_type_slice = dyn_is_enabled } };
    if (std.mem.eql(u8, attr, "dump_traceback")) return Dynamic{ .value = .{ .func_type_slice = dyn_dump_traceback } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
