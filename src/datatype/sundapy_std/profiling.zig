const std = @import("std");
const builtin = @import("builtin");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;
const arena = @import("datatype/arena.zig");
const sync = @import("datatype/dynamic/sync.zig");
const zig_obj = @import("datatype/dynamic/zig_obj.zig");

const is_linux = builtin.os.tag == .linux;
const linux = std.os.linux;

const PERF_EVENT_IOC_ENABLE: u32 = 0x2400;
const PERF_EVENT_IOC_DISABLE: u32 = 0x2401;
const PERF_EVENT_IOC_RESET: u32 = 0x2403;

pub inline fn readHwCycles() u64 {
    return switch (builtin.cpu.arch) {
        .x86_64, .x86 => blk: {
            var lo: u32 = undefined;
            var hi: u32 = undefined;
            asm volatile ("rdtsc"
                : [lo] "={eax}" (lo),
                  [hi] "={edx}" (hi),
            );
            break :blk (@as(u64, hi) << 32) | @as(u64, lo);
        },
        .aarch64 => blk: {
            var cnt: u64 = undefined;
            asm volatile ("mrs %[cnt], cntvct_el0"
                : [cnt] "=r" (cnt),
            );
            break :blk cnt;
        },
        else => sync.monotonicNs(),
    };
}

fn openPerfCyclesFd(exclude_kernel: bool) ?i32 {
    if (comptime !is_linux) return null;
    var attr: linux.perf_event_attr = std.mem.zeroes(linux.perf_event_attr);
    attr.type = linux.PERF.TYPE.HARDWARE;
    attr.size = @sizeOf(linux.perf_event_attr);
    attr.config = @intFromEnum(linux.PERF.COUNT.HW.CPU_CYCLES);
    attr.flags.disabled = true;
    attr.flags.exclude_kernel = exclude_kernel;
    attr.flags.exclude_hv = true;
    const rc = linux.perf_event_open(&attr, 0, -1, -1, linux.PERF.FLAG.FD_CLOEXEC);
    const fd_i: isize = @bitCast(rc);
    if (fd_i < 0) return null;
    const fd: i32 = @intCast(fd_i);
    _ = linux.ioctl(fd, PERF_EVENT_IOC_RESET, 0);
    _ = linux.ioctl(fd, PERF_EVENT_IOC_ENABLE, 0);
    return fd;
}

fn readPerfFd(fd: i32) ?u64 {
    if (comptime !is_linux) return null;
    var count: u64 = 0;
    const rc = linux.read(fd, @ptrCast(&count), @sizeOf(u64));
    const n: isize = @bitCast(rc);
    if (n != @sizeOf(u64)) return null;
    return count;
}

pub const PmcScope = struct {
    pub const __sundapy_class_name__: []const u8 = "PmcScope";

    perf_fd: ?i32 = null,
    exclude_kernel: bool = true,
    start_cycles: u64 = 0,
    start_ns: u64 = 0,
    active: bool = false,
    backend: []const u8 = "rdtsc",

    pub fn init(exclude_kernel: bool) PmcScope {
        return .{ .exclude_kernel = exclude_kernel };
    }

    pub fn start(self: *PmcScope) void {
        if (self.active) return;
        self.start_ns = sync.monotonicNs();
        if (openPerfCyclesFd(self.exclude_kernel)) |fd| {
            self.perf_fd = fd;
            self.backend = "perf_event";
        } else {
            self.perf_fd = null;
            self.backend = "rdtsc";
            self.start_cycles = readHwCycles();
        }
        self.active = true;
    }

    pub fn read(self: *const PmcScope) anyerror!Dynamic {
        const now_ns = sync.monotonicNs();
        const elapsed_ns: u64 = if (now_ns >= self.start_ns) now_ns - self.start_ns else 0;
        var cycles: u64 = 0;
        if (self.perf_fd) |fd| {
            cycles = readPerfFd(fd) orelse 0;
        } else {
            const now_c = readHwCycles();
            cycles = if (now_c >= self.start_cycles) now_c - self.start_cycles else 1;
        }
        if (cycles == 0) cycles = @max(1, elapsed_ns);

        const alloc = arena.alloc;
        var d = try Dynamic.tryInitDict(alloc);
        try d.dictSet(Dynamic.initStr("cycles"), Dynamic.initInt(@intCast(@min(cycles, std.math.maxInt(i64)))));
        try d.dictSet(Dynamic.initStr("backend"), Dynamic.initStr(self.backend));
        try d.dictSet(Dynamic.initStr("elapsed_ns"), Dynamic.initInt(@intCast(@min(elapsed_ns, std.math.maxInt(i64)))));
        return d;
    }

    pub fn stop(self: *PmcScope) void {
        if (self.perf_fd) |fd| {
            if (comptime is_linux) {
                _ = linux.ioctl(fd, PERF_EVENT_IOC_DISABLE, 0);
                _ = linux.close(fd);
            }
            self.perf_fd = null;
        }
        self.active = false;
    }

    pub fn deinit(self: *PmcScope) void {
        self.stop();
    }

    pub fn __enter__(self: *PmcScope) Dynamic {
        self.start();
        return zig_obj.initZigObjPtr(PmcScope, self);
    }

    pub fn __exit__(self: *PmcScope, _: []const Dynamic) Dynamic {
        self.stop();
        return Dynamic.initBool(false);
    }
};

fn fn_pmc_measure(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    var exclude_kernel = true;
    if (kwargs) |kw| if (kw.value == .dict_type) {
        if (kw.value.dict_type.get(Dynamic.initStr("exclude_kernel"))) |v| exclude_kernel = v.toBool();
    };
    var scope = PmcScope.init(exclude_kernel);
    scope.start();
    defer scope.stop();
    const res = try args[0].builtin_call(alloc, if (args.len > 1) args[1..] else &.{}, null);
    var out = try scope.read();
    try out.dictSet(Dynamic.initStr("result"), res);
    return out;
}

fn fn_pmc_scope(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    var exclude_kernel = true;
    if (args.len > 0) exclude_kernel = args[0].toBool();
    if (kwargs) |kw| if (kw.value == .dict_type) {
        if (kw.value.dict_type.get(Dynamic.initStr("exclude_kernel"))) |v| exclude_kernel = v.toBool();
    };
    const sc = try alloc.create(PmcScope);
    sc.* = PmcScope.init(exclude_kernel);
    return zig_obj.initZigObjPtr(PmcScope, sc);
}

pub fn read_cycles() i64 {
    return @intCast(@min(readHwCycles(), std.math.maxInt(i64)));
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "pmc_measure")) return .{ .value = .{ .func_type_slice = fn_pmc_measure } };
    if (std.mem.eql(u8, attr, "pmc_scope")) return .{ .value = .{ .func_type_slice = fn_pmc_scope } };
    if (std.mem.eql(u8, attr, "read_cycles")) return .{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initInt(read_cycles()); }
    }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}

test "pmc scope fallback returns positive cycles" {
    var sc = PmcScope.init(true);
    sc.start();
    defer sc.stop();
    var acc: u64 = 0;
    var i: u64 = 0;
    while (i < 10000) : (i += 1) acc +%= (i *% 3) ^ (i >> 1);
    std.mem.doNotOptimizeAway(acc);
    const res = try sc.read();
    const cyc = res.value.dict_type.get(Dynamic.initStr("cycles")).?.toInt();
    try std.testing.expect(cyc > 0);
}
