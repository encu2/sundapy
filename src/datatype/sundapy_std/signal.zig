const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;
const linux = std.os.linux;

pub const SIGHUP: i64 = 1;
pub const SIGINT: i64 = 2;
pub const SIGQUIT: i64 = 3;
pub const SIGILL: i64 = 4;
pub const SIGTRAP: i64 = 5;
pub const SIGABRT: i64 = 6;
pub const SIGIOT: i64 = 6;
pub const SIGBUS: i64 = 7;
pub const SIGFPE: i64 = 8;
pub const SIGKILL: i64 = 9;
pub const SIGUSR1: i64 = 10;
pub const SIGSEGV: i64 = 11;
pub const SIGUSR2: i64 = 12;
pub const SIGPIPE: i64 = 13;
pub const SIGALRM: i64 = 14;
pub const SIGTERM: i64 = 15;
pub const SIGSTKFLT: i64 = 16;
pub const SIGCHLD: i64 = 17;
pub const SIGCLD: i64 = 17;
pub const SIGCONT: i64 = 18;
pub const SIGSTOP: i64 = 19;
pub const SIGTSTP: i64 = 20;
pub const SIGTTIN: i64 = 21;
pub const SIGTTOU: i64 = 22;
pub const SIGURG: i64 = 23;
pub const SIGXCPU: i64 = 24;
pub const SIGXFSZ: i64 = 25;
pub const SIGVTALRM: i64 = 26;
pub const SIGPROF: i64 = 27;
pub const SIGWINCH: i64 = 28;
pub const SIGIO: i64 = 29;
pub const SIGPOLL: i64 = 29;
pub const SIGPWR: i64 = 30;
pub const SIGSYS: i64 = 31;
pub const SIGRTMIN: i64 = 34;
pub const SIGRTMAX: i64 = 64;
pub const NSIG: i64 = 65;

pub const SIG_DFL: i64 = 0;
pub const SIG_IGN: i64 = 1;

var sig_mtx: std.atomic.Mutex = .unlocked;
var handlers_inited: bool = false;
var handlers: [65]Dynamic = undefined;

inline fn lock() void {
    while (!sig_mtx.tryLock()) std.atomic.spinLoopHint();
}

fn ensureTableLocked() void {
    if (!handlers_inited) {
        for (&handlers) |*h| h.* = Dynamic.initInt(SIG_DFL);
        handlers_inited = true;
    }
}

inline fn asI64(d: Dynamic) !i64 {
    return switch (d.value) {
        .i64_type => |v| v, .i32_type => |v| v, .i16_type => |v| v, .i8_type => |v| v,
        .u64_type => |v| @intCast(v), .u32_type => |v| v, .u16_type => |v| v, .u8_type => |v| v,
        .bool_type => |v| if (v) 1 else 0,
        else => error.TypeError,
    };
}

fn fn_signal(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 2) return error.TypeError;
    const sig = try asI64(args[0]);
    if (sig < 1 or sig >= 65) return error.ValueError;
    if (sig == SIGKILL or sig == SIGSTOP) return error.OSError;

    const h = args[1];
    const is_callable = h.isFunction() or (h.value == .dict_type and h.value.dict_type.get(Dynamic.initStr("__call__")) != null);
    if (!is_callable) {
        const hv = try asI64(h);
        if (hv != SIG_DFL and hv != SIG_IGN) return error.TypeError;
    }

    lock();
    defer sig_mtx.unlock();
    ensureTableLocked();
    const prev = handlers[@intCast(sig)];
    handlers[@intCast(sig)] = h;
    return prev;
}

fn fn_getsignal(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 1) return error.TypeError;
    const sig = try asI64(args[0]);
    if (sig < 1 or sig >= 65) return error.ValueError;
    lock();
    defer sig_mtx.unlock();
    ensureTableLocked();
    return handlers[@intCast(sig)];
}

fn fn_raise_signal(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 1) return error.TypeError;
    const sig = try asI64(args[0]);
    if (sig < 1 or sig >= 65) return error.ValueError;

    const h = blk: {
        lock();
        defer sig_mtx.unlock();
        ensureTableLocked();
        break :blk handlers[@intCast(sig)];
    };

    if (h.isFunction() or (h.value == .dict_type and h.value.dict_type.get(Dynamic.initStr("__call__")) != null)) {
        const call_args = [_]Dynamic{ Dynamic.initInt(sig), Dynamic.initNone() };
        _ = try h.builtin_call(alloc, &call_args, null);
        return Dynamic.initNone();
    }
    if (asI64(h)) |hv| {
        if (hv == SIG_IGN) return Dynamic.initNone();
    } else |_| {}

    const rc = linux.tkill(linux.gettid(), @enumFromInt(@as(u8, @intCast(sig))));
    if (@as(isize, @bitCast(rc)) < 0) return error.OSError;
    return Dynamic.initNone();
}

fn fn_valid_signals(alloc: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    var s = Dynamic.initSet(alloc);
    try s.value.set_type.items.ensureTotalCapacity(alloc, 62);
    var i: i64 = 1;
    while (i <= 64) : (i += 1) {
        if (i == 32 or i == 33) continue; // NPTL internal signals
        try s.value.set_type.items.append(alloc, Dynamic.initInt(i));
    }
    return s;
}

const SIG_NAMES = [32][]const u8{
    "",
    "Hangup",
    "Interrupt",
    "Quit",
    "Illegal instruction",
    "Trace/breakpoint trap",
    "Aborted",
    "Bus error",
    "Floating point exception",
    "Killed",
    "User defined signal 1",
    "Segmentation fault",
    "User defined signal 2",
    "Broken pipe",
    "Alarm clock",
    "Terminated",
    "Stack fault",
    "Child exited",
    "Continued",
    "Stopped (signal)",
    "Stopped",
    "Stopped (tty input)",
    "Stopped (tty output)",
    "Urgent I/O condition",
    "CPU time limit exceeded",
    "File size limit exceeded",
    "Virtual timer expired",
    "Profiling timer expired",
    "Window changed",
    "I/O possible",
    "Power failure",
    "Bad system call",
};

fn fn_strsignal(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 1) return error.TypeError;
    const sig = try asI64(args[0]);
    if (sig < 0 or sig >= 65) return error.ValueError;
    if (sig >= 1 and sig <= 31) return Dynamic.initStr(SIG_NAMES[@intCast(sig)]);
    if (sig >= SIGRTMIN and sig <= SIGRTMAX) {
        const s = try std.fmt.allocPrint(alloc, "Real-time signal {d}", .{sig - SIGRTMIN});
        return Dynamic.initStr(s);
    }
    return Dynamic.initNone();
}

fn fn_alarm(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 1) return error.TypeError;
    const sec = try asI64(args[0]);
    if (sec < 0) return error.ValueError;
    var old: linux.itimerspec = undefined;
    const new_it = linux.itimerspec{
        .it_interval = .{ .sec = 0, .nsec = 0 },
        .it_value = .{ .sec = @intCast(sec), .nsec = 0 },
    };
    const rc = linux.setitimer(0, &new_it, &old);
    if (@as(isize, @bitCast(rc)) < 0) return error.OSError;
    const rem: i64 = @as(i64, @intCast(old.it_value.sec)) + @as(i64, if (old.it_value.nsec > 0) 1 else 0);
    return Dynamic.initInt(rem);
}

fn fn_pause(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    _ = linux.pause();
    return Dynamic.initNone();
}

const ConstPair = struct { k: []const u8, v: i64 };
const CONSTS = [_]ConstPair{
    .{ .k = "SIGHUP", .v = SIGHUP }, .{ .k = "SIGINT", .v = SIGINT }, .{ .k = "SIGQUIT", .v = SIGQUIT },
    .{ .k = "SIGILL", .v = SIGILL }, .{ .k = "SIGTRAP", .v = SIGTRAP }, .{ .k = "SIGABRT", .v = SIGABRT },
    .{ .k = "SIGIOT", .v = SIGIOT }, .{ .k = "SIGBUS", .v = SIGBUS }, .{ .k = "SIGFPE", .v = SIGFPE },
    .{ .k = "SIGKILL", .v = SIGKILL }, .{ .k = "SIGUSR1", .v = SIGUSR1 }, .{ .k = "SIGSEGV", .v = SIGSEGV },
    .{ .k = "SIGUSR2", .v = SIGUSR2 }, .{ .k = "SIGPIPE", .v = SIGPIPE }, .{ .k = "SIGALRM", .v = SIGALRM },
    .{ .k = "SIGTERM", .v = SIGTERM }, .{ .k = "SIGSTKFLT", .v = SIGSTKFLT }, .{ .k = "SIGCHLD", .v = SIGCHLD },
    .{ .k = "SIGCLD", .v = SIGCLD }, .{ .k = "SIGCONT", .v = SIGCONT }, .{ .k = "SIGSTOP", .v = SIGSTOP },
    .{ .k = "SIGTSTP", .v = SIGTSTP }, .{ .k = "SIGTTIN", .v = SIGTTIN }, .{ .k = "SIGTTOU", .v = SIGTTOU },
    .{ .k = "SIGURG", .v = SIGURG }, .{ .k = "SIGXCPU", .v = SIGXCPU }, .{ .k = "SIGXFSZ", .v = SIGXFSZ },
    .{ .k = "SIGVTALRM", .v = SIGVTALRM }, .{ .k = "SIGPROF", .v = SIGPROF }, .{ .k = "SIGWINCH", .v = SIGWINCH },
    .{ .k = "SIGIO", .v = SIGIO }, .{ .k = "SIGPOLL", .v = SIGPOLL }, .{ .k = "SIGPWR", .v = SIGPWR },
    .{ .k = "SIGSYS", .v = SIGSYS }, .{ .k = "SIGRTMIN", .v = SIGRTMIN }, .{ .k = "SIGRTMAX", .v = SIGRTMAX },
    .{ .k = "NSIG", .v = NSIG }, .{ .k = "SIG_DFL", .v = SIG_DFL }, .{ .k = "SIG_IGN", .v = SIG_IGN },
};

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "signal")) return Dynamic{ .value = .{ .func_type_slice = fn_signal } };
    if (std.mem.eql(u8, attr, "getsignal")) return Dynamic{ .value = .{ .func_type_slice = fn_getsignal } };
    if (std.mem.eql(u8, attr, "raise_signal")) return Dynamic{ .value = .{ .func_type_slice = fn_raise_signal } };
    if (std.mem.eql(u8, attr, "valid_signals")) return Dynamic{ .value = .{ .func_type_slice = fn_valid_signals } };
    if (std.mem.eql(u8, attr, "strsignal")) return Dynamic{ .value = .{ .func_type_slice = fn_strsignal } };
    if (std.mem.eql(u8, attr, "alarm")) return Dynamic{ .value = .{ .func_type_slice = fn_alarm } };
    if (std.mem.eql(u8, attr, "pause")) return Dynamic{ .value = .{ .func_type_slice = fn_pause } };
    for (CONSTS) |c| {
        if (std.mem.eql(u8, attr, c.k)) return Dynamic.initInt(c.v);
    }
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
