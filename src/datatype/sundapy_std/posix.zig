const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => "",
    };
}

fn toI64(d: Dynamic) i64 {
    return switch (d.value) {
        .i64_type => |v| v,
        .i32_type => |v| v,
        .i16_type => |v| v,
        .i8_type => |v| v,
        .u32_type => |v| v,
        .u16_type => |v| v,
        .u8_type => |v| v,
        .u64_type => |v| if (v <= std.math.maxInt(i64)) @intCast(v) else std.math.maxInt(i64),
        .bool_type => |v| @intFromBool(v),
        else => 0,
    };
}

fn checkPath(p: []const u8, buf: *[std.fs.max_path_bytes]u8) anyerror![*:0]const u8 {
    if (p.len >= buf.len or std.mem.indexOfScalar(u8, p, 0) != null) return error.ValueError;
    @memcpy(buf[0..p.len], p);
    buf[p.len] = 0;
    return @ptrCast(buf);
}

pub fn getpid() i64 {
    return @intCast(std.os.linux.getpid());
}

pub fn getppid() i64 {
    return @intCast(std.os.linux.getppid());
}

pub fn getuid() i64 {
    return @intCast(std.os.linux.getuid());
}

pub fn getgid() i64 {
    return @intCast(std.os.linux.getgid());
}

pub fn sync() void {
    _ = std.os.linux.sync();
}

pub fn abort() noreturn {
    std.process.abort();
}

pub fn close(fd_arg: anytype) void {
    const fd_i64 = toI64(Dynamic.fromAny(fd_arg));
    if (fd_i64 < 0 or fd_i64 > std.math.maxInt(i32)) return;
    _ = std.os.linux.close(@intCast(fd_i64));
}

pub fn unlink(path_arg: anytype) anyerror!void {
    const p = toSlice(Dynamic.fromAny(path_arg));
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const z = try checkPath(p, &buf);
    const rc = std.os.linux.unlink(z);
    if (@as(isize, @bitCast(rc)) != 0) return error.OSError;
}

pub fn rmdir(path_arg: anytype) anyerror!void {
    const p = toSlice(Dynamic.fromAny(path_arg));
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const z = try checkPath(p, &buf);
    const rc = std.os.linux.rmdir(z);
    if (@as(isize, @bitCast(rc)) != 0) return error.OSError;
}

pub fn mkdir(path_arg: anytype, mode_arg: anytype) anyerror!void {
    const p = toSlice(Dynamic.fromAny(path_arg));
    const m_i64 = toI64(Dynamic.fromAny(mode_arg));
    if (m_i64 < 0 or m_i64 > std.math.maxInt(u32)) return error.ValueError;
    const mode: u32 = @intCast(m_i64);
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const z = try checkPath(p, &buf);
    const rc = std.os.linux.mkdir(z, mode);
    if (@as(isize, @bitCast(rc)) != 0) return error.OSError;
}

pub fn rename(src_arg: anytype, dst_arg: anytype) anyerror!void {
    const src = toSlice(Dynamic.fromAny(src_arg));
    const dst = toSlice(Dynamic.fromAny(dst_arg));
    var s_buf: [std.fs.max_path_bytes]u8 = undefined;
    var d_buf: [std.fs.max_path_bytes]u8 = undefined;
    const sz = try checkPath(src, &s_buf);
    const dz = try checkPath(dst, &d_buf);
    const rc = std.os.linux.rename(sz, dz);
    if (@as(isize, @bitCast(rc)) != 0) return error.OSError;
}

pub fn pipe() Dynamic {
    var fds: [2]i32 = undefined;
    const rc = std.os.linux.pipe(&fds);
    const alloc = @import("datatype/arena.zig").alloc;
    if (@as(isize, @bitCast(rc)) == 0) {
        return Dynamic.initTuple(alloc, &[_]Dynamic{ Dynamic.initInt(fds[0]), Dynamic.initInt(fds[1]) });
    }
    return Dynamic.initTuple(alloc, &[_]Dynamic{ Dynamic.initInt(-1), Dynamic.initInt(-1) });
}

pub fn kill(pid_arg: anytype, sig_arg: anytype) anyerror!void {
    const pid_i = toI64(Dynamic.fromAny(pid_arg));
    const sig_i = toI64(Dynamic.fromAny(sig_arg));
    if (sig_i < 0 or sig_i >= 65) return error.ValueError;
    const pid: std.os.linux.pid_t = @intCast(pid_i);
    const rc = std.os.linux.kill(pid, @enumFromInt(@as(u8, @intCast(sig_i))));
    if (@as(isize, @bitCast(rc)) < 0) return error.OSError;
}

pub fn sched_getaffinity(pid_arg: anytype) anyerror!Dynamic {
    const pid: std.os.linux.pid_t = @intCast(toI64(Dynamic.fromAny(pid_arg)));
    var mask: std.os.linux.cpu_set_t = @splat(0);
    const rc = std.os.linux.sched_getaffinity(pid, @sizeOf(std.os.linux.cpu_set_t), &mask);
    if (@as(isize, @bitCast(rc)) < 0) return error.OSError;
    const alloc = @import("datatype/arena.zig").alloc;
    var s = Dynamic.initSet(alloc);
    const bits_per_word = @bitSizeOf(usize);
    for (mask, 0..) |word, wi| {
        if (word == 0) continue;
        var bit: usize = 0;
        while (bit < bits_per_word) : (bit += 1) {
            if ((word & (@as(usize, 1) << @intCast(bit))) != 0) {
                try s.value.set_type.add(alloc, Dynamic.initInt(@intCast(wi * bits_per_word + bit)));
            }
        }
    }
    return s;
}

pub fn sched_setaffinity(pid_arg: anytype, mask_arg: anytype) anyerror!void {
    const pid: std.os.linux.pid_t = @intCast(toI64(Dynamic.fromAny(pid_arg)));
    const m_dyn = Dynamic.fromAny(mask_arg);
    const alloc = @import("datatype/arena.zig").alloc;
    var items = std.ArrayList(Dynamic).empty;
    defer items.deinit(alloc);
    try @import("datatype/dynamic/builtins_iter.zig").appendIterable(alloc, &items, m_dyn);
    if (items.items.len == 0) return error.ValueError;
    var mask: std.os.linux.cpu_set_t = @splat(0);
    const bits_per_word = @bitSizeOf(usize);
    const max_cpus = mask.len * bits_per_word;
    for (items.items) |it| {
        const cpu_i = it.toInt();
        if (cpu_i < 0 or cpu_i >= @as(i64, @intCast(max_cpus))) return error.ValueError;
        const cpu: usize = @intCast(cpu_i);
        mask[cpu / bits_per_word] |= (@as(usize, 1) << @intCast(cpu % bits_per_word));
    }
    std.os.linux.sched_setaffinity(pid, &mask) catch return error.OSError;
}

pub fn sched_getcpu() i64 {
    var cpu: usize = 0;
    var node: usize = 0;
    const rc = std.os.linux.getcpu(&cpu, &node);
    if (@as(isize, @bitCast(rc)) < 0) return 0;
    return @intCast(cpu);
}

pub fn get_numa_node() i64 {
    var cpu: usize = 0;
    var node: usize = 0;
    const rc = std.os.linux.getcpu(&cpu, &node);
    if (@as(isize, @bitCast(rc)) < 0) return 0;
    return @intCast(node);
}

pub fn numa_node_count() i64 {
    const fd_rc = std.os.linux.open("/sys/devices/system/node/online", .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
    const fd_i: isize = @bitCast(fd_rc);
    if (fd_i < 0) return 1;
    const fd: i32 = @intCast(fd_i);
    defer _ = std.os.linux.close(fd);
    var buf: [256]u8 = undefined;
    const rr = std.os.linux.read(fd, &buf, buf.len);
    const ri: isize = @bitCast(rr);
    if (ri <= 0) return 1;
    const txt = std.mem.trim(u8, buf[0..@intCast(ri)], " \t\r\n");
    var count: i64 = 0;
    var parts = std.mem.splitScalar(u8, txt, ',');
    while (parts.next()) |p| {
        if (p.len == 0) continue;
        if (std.mem.indexOfScalar(u8, p, '-')) |dash| {
            const lo = std.fmt.parseInt(i64, p[0..dash], 10) catch continue;
            const hi = std.fmt.parseInt(i64, p[dash + 1 ..], 10) catch continue;
            if (hi >= lo) count += (hi - lo + 1);
        } else {
            _ = std.fmt.parseInt(i64, p, 10) catch continue;
            count += 1;
        }
    }
    return if (count > 0) count else 1;
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "getpid")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initInt(getpid()); } }.f } };
    if (std.mem.eql(u8, attr, "getppid")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initInt(getppid()); } }.f } };
    if (std.mem.eql(u8, attr, "getuid")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initInt(getuid()); } }.f } };
    if (std.mem.eql(u8, attr, "getgid")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initInt(getgid()); } }.f } };
    if (std.mem.eql(u8, attr, "sync")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { sync(); return Dynamic.initNone(); } }.f } };
    if (std.mem.eql(u8, attr, "pipe")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return pipe(); } }.f } };
    if (std.mem.eql(u8, attr, "close")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; close(a[0]); return Dynamic.initNone(); } }.f } };
    if (std.mem.eql(u8, attr, "unlink")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; try unlink(a[0]); return Dynamic.initNone(); } }.f } };
    if (std.mem.eql(u8, attr, "rmdir")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; try rmdir(a[0]); return Dynamic.initNone(); } }.f } };
    if (std.mem.eql(u8, attr, "mkdir")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; try mkdir(a[0], if (a.len > 1) a[1] else Dynamic.initInt(0o777)); return Dynamic.initNone(); } }.f } };
    if (std.mem.eql(u8, attr, "rename")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 2) return error.TypeError; try rename(a[0], a[1]); return Dynamic.initNone(); } }.f } };
    if (std.mem.eql(u8, attr, "kill")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 2) return error.TypeError; try kill(a[0], a[1]); return Dynamic.initNone(); } }.f } };
    if (std.mem.eql(u8, attr, "sched_getaffinity")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return sched_getaffinity(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "sched_setaffinity")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 2) return error.TypeError; try sched_setaffinity(a[0], a[1]); return Dynamic.initNone(); } }.f } };
    if (std.mem.eql(u8, attr, "sched_getcpu")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initInt(sched_getcpu()); } }.f } };
    if (std.mem.eql(u8, attr, "get_numa_node")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initInt(get_numa_node()); } }.f } };
    if (std.mem.eql(u8, attr, "numa_node_count")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initInt(numa_node_count()); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
