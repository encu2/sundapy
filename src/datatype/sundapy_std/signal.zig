const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;
const arena = @import("datatype/arena.zig");
const sync = @import("datatype/dynamic/sync.zig");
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
pub const SIG_BLOCK: i64 = linux.SIG.BLOCK;
pub const SIG_UNBLOCK: i64 = linux.SIG.UNBLOCK;
pub const SIG_SETMASK: i64 = linux.SIG.SETMASK;

var sig_mtx: sync.Mutex = .{};
var handlers_inited: bool = false;
var handlers: [65]Dynamic = undefined;
var handler_active: [65]std.atomic.Value(bool) = @splat(.init(false));
var in_handler: std.atomic.Value(bool) = .init(false);

fn ensureTableLocked() void {
    if (!handlers_inited) {
        for (&handlers) |*h| h.* = Dynamic.initInt(SIG_DFL);
        handlers_inited = true;
    }
}

fn cSignalTrampoline(sig_enum: linux.SIG) callconv(.c) void {
    const sig_num: usize = @intFromEnum(sig_enum);
    if (sig_num == 0 or sig_num >= 65) return;
    if (!handler_active[sig_num].load(.acquire)) return;
    if (in_handler.cmpxchgStrong(false, true, .acq_rel, .acquire) != null) return;
    defer in_handler.store(false, .release);
    const h = handlers[sig_num];
    if (h.isFunction() or
        (h.value == .zig_obj_type and h.value.zig_obj_type.vtable.call_fn != null) or
        (h.value == .dict_type and h.value.dict_type.get(Dynamic.initStr("__call__")) != null))
    {
        const call_args = [_]Dynamic{ Dynamic.initInt(@intCast(sig_num)), Dynamic.initNone() };
        _ = h.builtin_call(arena.default_alloc, &call_args, null) catch {};
    }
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

fn installKernelAction(sig: u8, mode: enum { dfl, ign, custom }) !void {
    const sig_enum: linux.SIG = @enumFromInt(sig);
    var sa = linux.Sigaction{
        .handler = .{ .handler = switch (mode) {
            .dfl => linux.SIG.DFL,
            .ign => linux.SIG.IGN,
            .custom => cSignalTrampoline,
        } },
        .mask = linux.sigemptyset(),
        .flags = if (mode == .custom) linux.SA.RESTART else 0,
    };
    const rc = linux.sigaction(sig_enum, &sa, null);
    if (@as(isize, @bitCast(rc)) < 0) return error.OSError;
}

fn fn_signal(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 2) return error.TypeError;
    const sig = try asI64(args[0]);
    if (sig < 1 or sig >= 65) return error.ValueError;
    if (sig == SIGKILL or sig == SIGSTOP) return error.OSError;

    const h = args[1];
    const is_callable = h.isFunction() or
        (h.value == .zig_obj_type and h.value.zig_obj_type.vtable.call_fn != null) or
        (h.value == .dict_type and h.value.dict_type.get(Dynamic.initStr("__call__")) != null);
    var hv: i64 = -1;
    if (!is_callable) {
        hv = try asI64(h);
        if (hv != SIG_DFL and hv != SIG_IGN) return error.TypeError;
    }

    sig_mtx.lock();
    defer sig_mtx.unlock();
    ensureTableLocked();
    const uidx: usize = @intCast(sig);
    const prev = handlers[uidx];
    handlers[uidx] = h;
    if (is_callable) {
        handler_active[uidx].store(true, .release);
        try installKernelAction(@intCast(sig), .custom);
    } else if (hv == SIG_IGN) {
        handler_active[uidx].store(false, .release);
        try installKernelAction(@intCast(sig), .ign);
    } else {
        handler_active[uidx].store(false, .release);
        try installKernelAction(@intCast(sig), .dfl);
    }
    return prev;
}

fn fn_getsignal(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 1) return error.TypeError;
    const sig = try asI64(args[0]);
    if (sig < 1 or sig >= 65) return error.ValueError;
    sig_mtx.lock();
    defer sig_mtx.unlock();
    ensureTableLocked();
    return handlers[@intCast(sig)];
}

fn fn_raise_signal(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 1) return error.TypeError;
    const sig = try asI64(args[0]);
    if (sig < 1 or sig >= 65) return error.ValueError;
    const rc = linux.tkill(linux.gettid(), @enumFromInt(@as(u8, @intCast(sig))));
    if (@as(isize, @bitCast(rc)) < 0) return error.OSError;
    return Dynamic.initNone();
}

fn sigsetToDynamicSet(alloc: std.mem.Allocator, set: *const linux.sigset_t) !Dynamic {
    var s = Dynamic.initSet(alloc);
    var i: u8 = 1;
    while (i < 65) : (i += 1) {
        if (linux.sigismember(set, @enumFromInt(i))) {
            try s.value.set_type.add(alloc, Dynamic.initInt(i));
        }
    }
    return s;
}

fn dynamicIterToSigset(alloc: std.mem.Allocator, iterable: Dynamic) !linux.sigset_t {
    var set = linux.sigemptyset();
    var items = std.ArrayList(Dynamic).empty;
    defer items.deinit(alloc);
    try @import("datatype/dynamic/builtins_iter.zig").appendIterable(alloc, &items, iterable);
    for (items.items) |it| {
        const s = try asI64(it);
        if (s < 1 or s >= 65) return error.ValueError;
        linux.sigaddset(&set, @enumFromInt(@as(u8, @intCast(s))));
    }
    return set;
}

fn fn_pthread_sigmask(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 2) return error.TypeError;
    const how_i = try asI64(args[0]);
    if (how_i < 0 or how_i > 2) return error.ValueError;
    const new_set = try dynamicIterToSigset(alloc, args[1]);
    var old_set = linux.sigemptyset();
    const rc = linux.sigprocmask(@intCast(how_i), &new_set, &old_set);
    if (@as(isize, @bitCast(rc)) < 0) return error.OSError;
    return sigsetToDynamicSet(alloc, &old_set);
}

fn fn_sigpending(alloc: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    var pend = linux.sigemptyset();
    const rc = linux.syscall2(.rt_sigpending, @intFromPtr(&pend), linux.NSIG / 8);
    if (@as(isize, @bitCast(rc)) < 0) return error.OSError;
    return sigsetToDynamicSet(alloc, &pend);
}

fn fn_sigwait(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 1) return error.TypeError;
    const set = try dynamicIterToSigset(alloc, args[0]);
    var info: linux.siginfo_t = std.mem.zeroes(linux.siginfo_t);
    while (true) {
        const rc = linux.syscall4(.rt_sigtimedwait, @intFromPtr(&set), @intFromPtr(&info), 0, linux.NSIG / 8);
        const s_rc: isize = @bitCast(rc);
        if (s_rc >= 0) return Dynamic.initInt(@intCast(s_rc));
        if (-s_rc == 4) continue;
        return error.OSError;
    }
}

fn fn_valid_signals(alloc: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    var s = Dynamic.initSet(alloc);
    try s.value.set_type.items.ensureTotalCapacity(alloc, 62);
    var i: i64 = 1;
    while (i <= 64) : (i += 1) {
        if (i == 32 or i == 33) continue;
        try s.value.set_type.items.append(alloc, Dynamic.initInt(i));
    }
    return s;
}

const SIG_NAMES = [32][]const u8{
    "", "Hangup", "Interrupt", "Quit", "Illegal instruction", "Trace/breakpoint trap",
    "Aborted", "Bus error", "Floating point exception", "Killed", "User defined signal 1",
    "Segmentation fault", "User defined signal 2", "Broken pipe", "Alarm clock", "Terminated",
    "Stack fault", "Child exited", "Continued", "Stopped (signal)", "Stopped",
    "Stopped (tty input)", "Stopped (tty output)", "Urgent I/O condition",
    "CPU time limit exceeded", "File size limit exceeded", "Virtual timer expired",
    "Profiling timer expired", "Window changed", "I/O possible", "Power failure", "Bad system call",
};

fn fn_strsignal(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 1) return error.TypeError;
    const sig = try asI64(args[0]);
    if (sig < 0 or sig >= 65) return error.ValueError;
    if (sig >= 1 and sig <= 31) return Dynamic.initStr(SIG_NAMES[@intCast(sig)]);
    if (sig >= SIGRTMIN and sig <= SIGRTMAX) {
        return Dynamic.initStr(try std.fmt.allocPrint(alloc, "Real-time signal {d}", .{sig - SIGRTMIN}));
    }
    return Dynamic.initNone();
}

fn fn_alarm(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 1) return error.TypeError;
    const sec = try asI64(args[0]);
    if (sec < 0 or sec > std.math.maxInt(isize)) return error.ValueError;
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
    .{ .k = "SIG_BLOCK", .v = SIG_BLOCK }, .{ .k = "SIG_UNBLOCK", .v = SIG_UNBLOCK }, .{ .k = "SIG_SETMASK", .v = SIG_SETMASK },
};

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "signal")) return .{ .value = .{ .func_type_slice = fn_signal } };
    if (std.mem.eql(u8, attr, "getsignal")) return .{ .value = .{ .func_type_slice = fn_getsignal } };
    if (std.mem.eql(u8, attr, "raise_signal")) return .{ .value = .{ .func_type_slice = fn_raise_signal } };
    if (std.mem.eql(u8, attr, "pthread_sigmask")) return .{ .value = .{ .func_type_slice = fn_pthread_sigmask } };
    if (std.mem.eql(u8, attr, "sigpending")) return .{ .value = .{ .func_type_slice = fn_sigpending } };
    if (std.mem.eql(u8, attr, "sigwait")) return .{ .value = .{ .func_type_slice = fn_sigwait } };
    if (std.mem.eql(u8, attr, "valid_signals")) return .{ .value = .{ .func_type_slice = fn_valid_signals } };
    if (std.mem.eql(u8, attr, "strsignal")) return .{ .value = .{ .func_type_slice = fn_strsignal } };
    if (std.mem.eql(u8, attr, "alarm")) return .{ .value = .{ .func_type_slice = fn_alarm } };
    if (std.mem.eql(u8, attr, "pause")) return .{ .value = .{ .func_type_slice = fn_pause } };
    for (CONSTS) |c| {
        if (std.mem.eql(u8, attr, c.k)) return Dynamic.initInt(c.v);
    }
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
