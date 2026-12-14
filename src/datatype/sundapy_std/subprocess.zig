const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;
const linux = std.os.linux;

pub const PIPE: i64 = -1;
pub const STDOUT: i64 = -2;
pub const DEVNULL: i64 = -3;
const MAX_PIPE_BYTES: usize = 128 * 1024 * 1024;

inline fn kwGet(kwargs: ?Dynamic, key: []const u8) ?Dynamic {
    if (kwargs) |kw| if (kw.value == .dict_type) return kw.value.dict_type.get(Dynamic.initStr(key));
    return null;
}
inline fn asI64(d: Dynamic) !i64 {
    return switch (d.value) {
        .i64_type => |v| v, .i32_type => |v| v, .i16_type => |v| v, .i8_type => |v| v,
        .u64_type => |v| if (v <= std.math.maxInt(i64)) @intCast(v) else error.Overflow,
        .u32_type => |v| v, .u16_type => |v| v, .u8_type => |v| v,
        .bool_type => |v| if (v) 1 else 0, else => error.TypeError,
    };
}
inline fn asFd(d: Dynamic) !i32 {
    const v = try asI64(d);
    if (v < 0 or v > std.math.maxInt(i32)) return error.ValueError;
    return @intCast(v);
}
inline fn asBytes(d: Dynamic) ![]const u8 {
    return switch (d.value) { .str_type => |s| s, .bytes_type => |b| b, .bytearray_type => |ba| ba.list.items, else => error.TypeError };
}
fn dupeZ(alloc: std.mem.Allocator, s: []const u8) ![:0]u8 {
    if (std.mem.indexOfScalar(u8, s, 0) != null) return error.ValueError;
    return alloc.dupeSentinel(u8, s, 0);
}
inline fn putRaw(d: Dynamic, key: []const u8, val: Dynamic) void { d.value.dict_type.put(Dynamic.initStr(key), val) catch {}; }
inline fn putFn(d: Dynamic, key: []const u8, f: *const fn (std.mem.Allocator, []const Dynamic, ?Dynamic) anyerror!Dynamic) void { putRaw(d, key, Dynamic{ .value = .{ .func_type_slice = f } }); }

fn readProcEnviron(alloc: std.mem.Allocator) []u8 {
    const rc = linux.openat(linux.AT.FDCWD, "/proc/self/environ", .{ .CLOEXEC = true }, 0);
    if (@as(isize, @bitCast(rc)) < 0) return &[_]u8{};
    const fd: i32 = @intCast(rc);
    defer _ = linux.close(fd);
    var out = std.ArrayList(u8).empty;
    var chunk: [4096]u8 = undefined;
    while (out.items.len < 4 * 1024 * 1024) {
        const n = @as(isize, @bitCast(linux.read(fd, &chunk, chunk.len)));
        if (n < 0) { if (-n == 4) continue; break; }
        if (n == 0) break;
        out.appendSlice(alloc, chunk[0..@intCast(n)]) catch break;
    }
    return out.toOwnedSlice(alloc) catch &[_]u8{};
}

fn buildEnvp(alloc: std.mem.Allocator, env_opt: ?Dynamic, raw_env: []const u8) !struct { ptr: [*:null]const ?[*:0]const u8, path: []const u8 } {
    var list = std.ArrayList(?[*:0]const u8).empty;
    var path_val: []const u8 = "/usr/local/bin:/usr/bin:/bin";
    if (env_opt != null and !env_opt.?.isNone() and env_opt.?.value == .dict_type) {
        var it = env_opt.?.value.dict_type.map.iterator();
        while (it.next()) |e| {
            const k = try asBytes(e.value_ptr.key);
            const v = try asBytes(e.value_ptr.value);
            if (std.mem.indexOfScalar(u8, k, 0) != null or std.mem.indexOfScalar(u8, k, '=') != null or std.mem.indexOfScalar(u8, v, 0) != null) return error.ValueError;
            if (std.mem.eql(u8, k, "PATH")) path_val = v;
            try list.append(alloc, (try std.fmt.allocPrintSentinel(alloc, "{s}={s}", .{ k, v }, 0)).ptr);
        }
    } else if (raw_env.len > 0) {
        var it = std.mem.splitScalar(u8, raw_env, 0);
        while (it.next()) |entry| {
            if (entry.len == 0) continue;
            if (std.mem.startsWith(u8, entry, "PATH=")) path_val = entry[5..];
            try list.append(alloc, (try alloc.dupeSentinel(u8, entry, 0)).ptr);
        }
    }
    return .{ .ptr = (try list.toOwnedSliceSentinel(alloc, null)).ptr, .path = path_val };
}

fn resolveExec(alloc: std.mem.Allocator, cmd: []const u8, path_env: []const u8, dirfd: i32) ![:0]u8 {
    if (cmd.len == 0) return error.FileNotFoundError;
    if (std.mem.indexOfScalar(u8, cmd, 0) != null) return error.ValueError;
    if (std.mem.indexOfScalar(u8, cmd, '/') != null) return alloc.dupeSentinel(u8, cmd, 0);
    var it = std.mem.splitScalar(u8, path_env, ':');
    while (it.next()) |dir| {
        if (std.mem.indexOfScalar(u8, dir, 0) != null) continue;
        const cand = try std.fmt.allocPrintSentinel(alloc, "{s}/{s}", .{ if (dir.len == 0) "." else dir, cmd }, 0);
        var sx: linux.Statx = undefined;
        if (@as(isize, @bitCast(linux.statx(dirfd, cand.ptr, 0, linux.STATX.BASIC_STATS, &sx))) == 0 and
            (sx.mode & linux.S.IFMT) == linux.S.IFREG and (sx.mode & 0o111) != 0) return cand;
        alloc.free(cand);
    }
    return error.FileNotFoundError;
}

fn ps_fileno(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len == 0 or a[0].value != .dict_type) return error.TypeError;
    return a[0].value.dict_type.get(Dynamic.initStr("_fd")) orelse Dynamic.initInt(-1);
}
fn ps_close(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len == 0 or a[0].value != .dict_type) return error.TypeError;
    if (a[0].value.dict_type.get(Dynamic.initStr("_fd"))) |v| {
        const cfd = asI64(v) catch -1;
        if (cfd >= 0 and cfd <= std.math.maxInt(i32)) _ = linux.close(@intCast(cfd));
        putRaw(a[0], "_fd", Dynamic.initInt(-1));
    }
    return Dynamic.initNone();
}
fn ps_read(al: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len == 0 or a[0].value != .dict_type) return error.TypeError;
    const raw_fd = try asI64(a[0].value.dict_type.get(Dynamic.initStr("_fd")) orelse return error.ValueError);
    const is_txt = (a[0].value.dict_type.get(Dynamic.initStr("_text")) orelse Dynamic.initBool(false)).toBool();
    if (raw_fd < 0) return if (is_txt) Dynamic.initStr("") else Dynamic{ .value = .{ .bytes_type = "" } };
    if (raw_fd > std.math.maxInt(i32)) return error.ValueError;
    const cfd: i32 = @intCast(raw_fd);
    var out = std.ArrayList(u8).empty; errdefer out.deinit(al);
    var buf: [4096]u8 = undefined;
    while (true) {
        const n = @as(isize, @bitCast(linux.read(cfd, &buf, buf.len)));
        if (n < 0) { if (-n == 4) continue; break; }
        if (n == 0) break;
        const nu: usize = @intCast(n);
        if (nu > MAX_PIPE_BYTES - out.items.len) return error.OutOfMemory;
        try out.appendSlice(al, buf[0..nu]);
    }
    const s = try out.toOwnedSlice(al);
    return if (is_txt) Dynamic.initStr(s) else Dynamic{ .value = .{ .bytes_type = s } };
}
fn ps_write(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 2 or a[0].value != .dict_type) return error.TypeError;
    const cfd = try asFd(a[0].value.dict_type.get(Dynamic.initStr("_fd")) orelse return error.ValueError);
    const src = try asBytes(a[1]);
    var off: usize = 0;
    while (off < src.len) {
        const w = @as(isize, @bitCast(linux.write(cfd, src.ptr + off, src.len - off)));
        if (w < 0) { if (-w == 4) continue; return error.OSError; }
        off += @intCast(w);
    }
    return Dynamic.initInt(@intCast(off));
}
fn makePipeStream(alloc: std.mem.Allocator, fd: i32, text: bool) Dynamic {
    const d = Dynamic.initDict(alloc);
    putRaw(d, "__bind_methods__", Dynamic.initBool(true)); putRaw(d, "_fd", Dynamic.initInt(fd)); putRaw(d, "_text", Dynamic.initBool(text));
    putFn(d, "fileno", ps_fileno); putFn(d, "close", ps_close); putFn(d, "read", ps_read); putFn(d, "write", ps_write);
    return d;
}

const PopenState = struct { pid: i32, in_fd: i32, out_fd: i32, err_fd: i32, returncode: ?i64, text: bool };
fn getPopenState(self: Dynamic) !*PopenState {
    if (self.value != .dict_type) return error.TypeError;
    const p = self.value.dict_type.get(Dynamic.initStr("_pstate")) orelse return error.ValueError;
    if (p.value != .py_obj_type or p.value.py_obj_type == null) return error.ValueError;
    return @ptrCast(@alignCast(p.value.py_obj_type));
}
fn waitImpl(self: Dynamic, st: *PopenState, nohang: bool) !?i64 {
    if (st.returncode) |rc| return rc;
    var status: i32 = 0;
    while (true) {
        const s_rc = @as(isize, @bitCast(linux.wait4(st.pid, &status, if (nohang) 1 else 0, null)));
        if (s_rc == 0 and nohang) return null;
        if (s_rc > 0) {
            const code: i64 = if ((status & 0x7f) == 0) @intCast((status >> 8) & 0xff) else -@as(i64, @intCast(status & 0x7f));
            st.returncode = code; putRaw(self, "returncode", Dynamic.initInt(code));
            return code;
        }
        if (-s_rc == 4) continue;
        if (-s_rc == 10) { st.returncode = 0; putRaw(self, "returncode", Dynamic.initInt(0)); return 0; }
        return error.OSError;
    }
}
fn po_poll(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len == 0) return error.TypeError;
    return if (try waitImpl(a[0], try getPopenState(a[0]), true)) |c| Dynamic.initInt(c) else Dynamic.initNone();
}
fn po_wait(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len == 0) return error.TypeError;
    return Dynamic.initInt((try waitImpl(a[0], try getPopenState(a[0]), false)) orelse 0);
}
fn po_terminate(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len == 0) return error.TypeError;
    const st = try getPopenState(a[0]); if (st.returncode == null) _ = linux.kill(st.pid, @enumFromInt(15));
    return Dynamic.initNone();
}
fn po_kill(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len == 0) return error.TypeError;
    const st = try getPopenState(a[0]); if (st.returncode == null) _ = linux.kill(st.pid, @enumFromInt(9));
    return Dynamic.initNone();
}
fn po_enter(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return a[0]; }
fn po_exit(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len >= 1) if (getPopenState(a[0])) |st| {
        if (st.in_fd >= 0) { _ = linux.close(st.in_fd); st.in_fd = -1; }
        if (st.out_fd >= 0) { _ = linux.close(st.out_fd); st.out_fd = -1; }
        if (st.err_fd >= 0) { _ = linux.close(st.err_fd); st.err_fd = -1; }
        _ = waitImpl(a[0], st, false) catch {};
    } else |_| {};
    return Dynamic.initBool(false);
}
fn closeInPipe(self: Dynamic, st: *PopenState) void {
    if (st.in_fd >= 0) { _ = linux.close(st.in_fd); st.in_fd = -1; }
    if (self.value.dict_type.get(Dynamic.initStr("stdin"))) |sin| if (sin.value == .dict_type) putRaw(sin, "_fd", Dynamic.initInt(-1));
}
fn po_communicate(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    if (args.len < 1) return error.TypeError;
    const st = try getPopenState(args[0]);
    const in_opt = if (args.len > 1) args[1] else kwGet(kwargs, "input");
    var in_bytes: []const u8 = "";
    var in_off: usize = 0;
    if (st.in_fd >= 0) {
        if (in_opt != null and !in_opt.?.isNone()) in_bytes = try asBytes(in_opt.?);
        if (in_bytes.len == 0) closeInPipe(args[0], st) else {
            const fl_rc = @as(isize, @bitCast(linux.fcntl(st.in_fd, linux.F.GETFL, 0)));
            if (fl_rc >= 0) _ = linux.fcntl(st.in_fd, linux.F.SETFL, @as(usize, @intCast(fl_rc)) | @as(u32, @bitCast(linux.O{ .NONBLOCK = true })));
        }
    }
    var out_buf = std.ArrayList(u8).empty; errdefer out_buf.deinit(alloc);
    var err_buf = std.ArrayList(u8).empty; errdefer err_buf.deinit(alloc);
    const had_out = st.out_fd >= 0; const had_err = st.err_fd >= 0;
    while (st.in_fd >= 0 or st.out_fd >= 0 or st.err_fd >= 0) {
        var pfds: [3]linux.pollfd = undefined; var nfds: usize = 0;
        if (st.in_fd >= 0) { pfds[nfds] = .{ .fd = st.in_fd, .events = linux.POLL.OUT, .revents = 0 }; nfds += 1; }
        if (st.out_fd >= 0) { pfds[nfds] = .{ .fd = st.out_fd, .events = linux.POLL.IN, .revents = 0 }; nfds += 1; }
        if (st.err_fd >= 0) { pfds[nfds] = .{ .fd = st.err_fd, .events = linux.POLL.IN, .revents = 0 }; nfds += 1; }
        const prc = @as(isize, @bitCast(linux.poll(&pfds, nfds, -1)));
        if (prc < 0) { if (-prc == 4) continue; break; }
        var tmp: [8192]u8 = undefined;
        for (pfds[0..nfds]) |pfd| {
            if (pfd.revents == 0) continue;
            if (pfd.fd == st.in_fd) {
                if ((pfd.revents & linux.POLL.OUT) != 0 and in_off < in_bytes.len) {
                    const w = @as(isize, @bitCast(linux.write(st.in_fd, in_bytes.ptr + in_off, in_bytes.len - in_off)));
                    if (w > 0) { in_off += @intCast(w); if (in_off == in_bytes.len) closeInPipe(args[0], st); } else if (w < 0 and -w != 4 and -w != 11) closeInPipe(args[0], st);
                } else closeInPipe(args[0], st);
            } else {
                const n = @as(isize, @bitCast(linux.read(pfd.fd, &tmp, tmp.len)));
                if (n > 0) {
                    const nu: usize = @intCast(n);
                    const dst = if (pfd.fd == st.out_fd) &out_buf else &err_buf;
                    if (nu > MAX_PIPE_BYTES - dst.items.len) return error.OutOfMemory;
                    try dst.appendSlice(alloc, tmp[0..nu]);
                } else if (n == 0 or (-n != 4 and -n != 11)) {
                    _ = linux.close(pfd.fd);
                    if (pfd.fd == st.out_fd) st.out_fd = -1 else st.err_fd = -1;
                }
            }
        }
    }
    _ = try waitImpl(args[0], st, false);
    const out_s = try out_buf.toOwnedSlice(alloc); const err_s = try err_buf.toOwnedSlice(alloc);
    return Dynamic.initTuple(alloc, &[_]Dynamic{
        if (!had_out) Dynamic.initNone() else (if (st.text) Dynamic.initStr(out_s) else Dynamic{ .value = .{ .bytes_type = out_s } }),
        if (!had_err) Dynamic.initNone() else (if (st.text) Dynamic.initStr(err_s) else Dynamic{ .value = .{ .bytes_type = err_s } }),
    });
}

fn spawnPopen(alloc: std.mem.Allocator, args_in: Dynamic, stdin_d: Dynamic, stdout_d: Dynamic, stderr_d: Dynamic, cwd_d: Dynamic, env_d: ?Dynamic, text: bool, shell: bool) !Dynamic {
    var arena_impl = std.heap.ArenaAllocator.init(alloc); defer arena_impl.deinit();
    const ta = arena_impl.allocator();
    const env_info = try buildEnvp(ta, env_d, readProcEnviron(ta));

    var argv_z = std.ArrayList(?[*:0]const u8).empty;
    const is_seq = (args_in.value == .list_type or args_in.value == .tuple_type);
    if (shell) try argv_z.appendSlice(ta, &[_]?[*:0]const u8{ "/bin/sh", "-c" });
    if (is_seq) {
        if (args_in.len() == 0) return error.ValueError;
        for (0..args_in.len()) |i| try argv_z.append(ta, (try dupeZ(ta, try asBytes(args_in.getItem(i)))).ptr);
    } else try argv_z.append(ta, (try dupeZ(ta, try asBytes(args_in))).ptr);
    const argv_sentinel = try argv_z.toOwnedSliceSentinel(ta, null);

    var cwd_z: ?[:0]u8 = null; var lookup_dfd: i32 = linux.AT.FDCWD;
    if (!cwd_d.isNone()) {
        cwd_z = try dupeZ(ta, try asBytes(cwd_d));
        const drc = linux.openat(linux.AT.FDCWD, cwd_z.?.ptr, .{ .DIRECTORY = true, .CLOEXEC = true }, 0);
        if (@as(isize, @bitCast(drc)) < 0) return error.FileNotFoundError;
        lookup_dfd = @intCast(drc);
    }
    defer if (lookup_dfd != linux.AT.FDCWD) { _ = linux.close(lookup_dfd); };

    const exec_z = if (shell) try ta.dupeSentinel(u8, "/bin/sh", 0) else try resolveExec(ta, std.mem.span(argv_sentinel[0].?), env_info.path, lookup_dfd);
    const in_mode: i64 = if (stdin_d.isNone()) -4 else try asI64(stdin_d);
    const out_mode: i64 = if (stdout_d.isNone()) -4 else try asI64(stdout_d);
    const err_mode: i64 = if (stderr_d.isNone()) -4 else try asI64(stderr_d);
    for ([_]i64{ in_mode, out_mode, err_mode }) |m| if (m >= 0 and m > std.math.maxInt(i32)) return error.ValueError;

    var in_p = [2]i32{ -1, -1 }; var out_p = [2]i32{ -1, -1 }; var err_p = [2]i32{ -1, -1 }; var exec_p = [2]i32{ -1, -1 };
    errdefer for ([_]i32{ in_p[0], in_p[1], out_p[0], out_p[1], err_p[0], err_p[1], exec_p[0], exec_p[1] }) |f| if (f >= 0) { _ = linux.close(f); };
    if (in_mode == PIPE and @as(isize, @bitCast(linux.pipe2(&in_p, .{ .CLOEXEC = true }))) < 0) return error.OSError;
    if (out_mode == PIPE and @as(isize, @bitCast(linux.pipe2(&out_p, .{ .CLOEXEC = true }))) < 0) return error.OSError;
    if (err_mode == PIPE and @as(isize, @bitCast(linux.pipe2(&err_p, .{ .CLOEXEC = true }))) < 0) return error.OSError;
    if (@as(isize, @bitCast(linux.pipe2(&exec_p, .{ .CLOEXEC = true }))) < 0) return error.OSError;

    const pid = @as(isize, @bitCast(linux.fork()));
    if (pid < 0) return error.OSError;
    if (pid == 0) {
        if (cwd_z) |cz| {
            const crc = @as(isize, @bitCast(linux.chdir(cz.ptr)));
            if (crc < 0) { var e: u32 = @intCast(-crc); _ = linux.write(exec_p[1], @ptrCast(&e), 4); linux.exit(127); }
        }
        const dn: i32 = if (in_mode == DEVNULL or out_mode == DEVNULL or err_mode == DEVNULL) @intCast(@as(isize, @bitCast(linux.openat(linux.AT.FDCWD, "/dev/null", .{ .ACCMODE = .RDWR, .CLOEXEC = true }, 0)))) else -1;
        if (in_mode == PIPE) _ = linux.dup2(in_p[0], 0) else if (in_mode == DEVNULL and dn >= 0) _ = linux.dup2(dn, 0) else if (in_mode >= 0) _ = linux.dup2(@intCast(in_mode), 0);
        if (out_mode == PIPE) _ = linux.dup2(out_p[1], 1) else if (out_mode == DEVNULL and dn >= 0) _ = linux.dup2(dn, 1) else if (out_mode >= 0) _ = linux.dup2(@intCast(out_mode), 1);
        if (err_mode == PIPE) _ = linux.dup2(err_p[1], 2) else if (err_mode == STDOUT) _ = linux.dup2(1, 2) else if (err_mode == DEVNULL and dn >= 0) _ = linux.dup2(dn, 2) else if (err_mode >= 0) _ = linux.dup2(@intCast(err_mode), 2);
        const xrc = @as(isize, @bitCast(linux.execve(exec_z.ptr, argv_sentinel.ptr, env_info.ptr)));
        var err_no: u32 = if (xrc < 0) @intCast(-xrc) else 2;
        _ = linux.write(exec_p[1], @ptrCast(&err_no), 4);
        linux.exit(127);
    }

    _ = linux.close(exec_p[1]); exec_p[1] = -1;
    if (in_p[0] >= 0) { _ = linux.close(in_p[0]); in_p[0] = -1; }
    if (out_p[1] >= 0) { _ = linux.close(out_p[1]); out_p[1] = -1; }
    if (err_p[1] >= 0) { _ = linux.close(err_p[1]); err_p[1] = -1; }

    var child_err: u32 = 0; var err_read: isize = 0;
    while (true) {
        err_read = @as(isize, @bitCast(linux.read(exec_p[0], @ptrCast(&child_err), 4)));
        if (err_read < 0 and -err_read == 4) continue;
        break;
    }
    _ = linux.close(exec_p[0]); exec_p[0] = -1;
    if (err_read > 0) {
        var st_code: i32 = 0;
        while (@as(isize, @bitCast(linux.wait4(@intCast(pid), &st_code, 0, null))) == -4) {}
        return if (child_err == 2) error.FileNotFoundError else if (child_err == 13) error.PermissionError else error.OSError;
    }

    const heap = std.heap.c_allocator;
    const pst = try heap.create(PopenState);
    pst.* = .{ .pid = @intCast(pid), .in_fd = in_p[1], .out_fd = out_p[0], .err_fd = err_p[0], .returncode = null, .text = text };
    const d = Dynamic.initDict(heap);
    putRaw(d, "__bind_methods__", Dynamic.initBool(true)); putRaw(d, "_pstate", Dynamic.initObject(pst));
    putRaw(d, "pid", Dynamic.initInt(@intCast(pid))); putRaw(d, "returncode", Dynamic.initNone()); putRaw(d, "args", args_in);
    putRaw(d, "stdin", if (in_p[1] >= 0) makePipeStream(heap, in_p[1], text) else Dynamic.initNone());
    putRaw(d, "stdout", if (out_p[0] >= 0) makePipeStream(heap, out_p[0], text) else Dynamic.initNone());
    putRaw(d, "stderr", if (err_p[0] >= 0) makePipeStream(heap, err_p[0], text) else Dynamic.initNone());
    for ([_]struct { []const u8, *const fn (std.mem.Allocator, []const Dynamic, ?Dynamic) anyerror!Dynamic }{
        .{ "poll", po_poll }, .{ "wait", po_wait }, .{ "communicate", po_communicate },
        .{ "terminate", po_terminate }, .{ "kill", po_kill }, .{ "__enter__", po_enter }, .{ "__exit__", po_exit },
    }) |e| putFn(d, e[0], e[1]);
    return d;
}

inline fn isTextKw(kwargs: ?Dynamic, pos: ?Dynamic) bool {
    if (pos) |p| if (p.toBool()) return true;
    if (kwGet(kwargs, "text")) |v| if (v.toBool()) return true;
    if (kwGet(kwargs, "universal_newlines")) |v| if (v.toBool()) return true;
    if (kwGet(kwargs, "encoding")) |e| return !e.isNone();
    return false;
}
fn fn_Popen(alloc: std.mem.Allocator, args: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    const a0 = if (args.len > 0) args[0] else kwGet(kw, "args") orelse return error.TypeError;
    return spawnPopen(alloc, a0, kwGet(kw, "stdin") orelse Dynamic.initNone(), kwGet(kw, "stdout") orelse Dynamic.initNone(), kwGet(kw, "stderr") orelse Dynamic.initNone(), kwGet(kw, "cwd") orelse Dynamic.initNone(), kwGet(kw, "env"), isTextKw(kw, null), (kwGet(kw, "shell") orelse Dynamic.initBool(false)).toBool());
}
fn cp_check_rc(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len == 0 or a[0].value != .dict_type) return error.TypeError;
    if ((try asI64(a[0].value.dict_type.get(Dynamic.initStr("returncode")) orelse Dynamic.initInt(0))) != 0) return error.RuntimeError;
    return Dynamic.initNone();
}
fn makeCompleted(alloc: std.mem.Allocator, a: Dynamic, rc: i64, out: Dynamic, err: Dynamic) Dynamic {
    const d = Dynamic.initDict(alloc);
    putRaw(d, "__bind_methods__", Dynamic.initBool(true)); putRaw(d, "args", a); putRaw(d, "returncode", Dynamic.initInt(rc)); putRaw(d, "stdout", out); putRaw(d, "stderr", err);
    putFn(d, "check_returncode", cp_check_rc);
    return d;
}
fn fn_CompletedProcess(alloc: std.mem.Allocator, a: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    const arg0 = if (a.len > 0) a[0] else kwGet(kw, "args") orelse return error.TypeError;
    const rc = try asI64(if (a.len > 1) a[1] else kwGet(kw, "returncode") orelse return error.TypeError);
    return makeCompleted(alloc, arg0, rc, if (a.len > 2) a[2] else kwGet(kw, "stdout") orelse Dynamic.initNone(), if (a.len > 3) a[3] else kwGet(kw, "stderr") orelse Dynamic.initNone());
}
fn fn_run(alloc: std.mem.Allocator, args: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    const a0 = if (args.len > 0) args[0] else kwGet(kw, "args") orelse return error.TypeError;
    const cap = (if (args.len > 1) args[1] else kwGet(kw, "capture_output") orelse Dynamic.initBool(false)).toBool();
    const inp = kwGet(kw, "input") orelse Dynamic.initNone();
    const proc = try spawnPopen(alloc, a0, kwGet(kw, "stdin") orelse (if (!inp.isNone()) Dynamic.initInt(PIPE) else Dynamic.initNone()), kwGet(kw, "stdout") orelse (if (cap) Dynamic.initInt(PIPE) else Dynamic.initNone()), kwGet(kw, "stderr") orelse (if (cap) Dynamic.initInt(PIPE) else Dynamic.initNone()), kwGet(kw, "cwd") orelse Dynamic.initNone(), kwGet(kw, "env"), isTextKw(kw, if (args.len > 2) args[2] else null), (kwGet(kw, "shell") orelse Dynamic.initBool(false)).toBool());
    const comm = try po_communicate(alloc, &[_]Dynamic{ proc, inp }, null);
    const rc = try asI64(proc.value.dict_type.get(Dynamic.initStr("returncode")) orelse Dynamic.initInt(0));
    if ((kwGet(kw, "check") orelse Dynamic.initBool(false)).toBool() and rc != 0) return error.RuntimeError;
    return makeCompleted(alloc, a0, rc, comm.getItem(0), comm.getItem(1));
}
fn fn_call(al: std.mem.Allocator, a: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic { return po_wait(al, &[_]Dynamic{try fn_Popen(al, a, kw)}, null); }
fn fn_check_call(al: std.mem.Allocator, a: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic { if ((try asI64(try fn_call(al, a, kw))) != 0) return error.RuntimeError; return Dynamic.initInt(0); }
fn fn_check_output(alloc: std.mem.Allocator, args: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    const a0 = if (args.len > 0) args[0] else kwGet(kw, "args") orelse return error.TypeError;
    const inp = kwGet(kw, "input") orelse Dynamic.initNone();
    const proc = try spawnPopen(alloc, a0, kwGet(kw, "stdin") orelse (if (!inp.isNone()) Dynamic.initInt(PIPE) else Dynamic.initNone()), Dynamic.initInt(PIPE), kwGet(kw, "stderr") orelse Dynamic.initNone(), kwGet(kw, "cwd") orelse Dynamic.initNone(), kwGet(kw, "env"), isTextKw(kw, null), (kwGet(kw, "shell") orelse Dynamic.initBool(false)).toBool());
    const comm = try po_communicate(alloc, &[_]Dynamic{ proc, inp }, null);
    if ((try asI64(proc.value.dict_type.get(Dynamic.initStr("returncode")) orelse Dynamic.initInt(0))) != 0) return error.RuntimeError;
    return comm.getItem(0);
}
pub fn builtin_getattr(attr: []const u8) Dynamic {
    const c = struct { fn m(f: *const fn (std.mem.Allocator, []const Dynamic, ?Dynamic) anyerror!Dynamic) Dynamic { return Dynamic{ .value = .{ .func_type_slice = f } }; } };
    if (std.mem.eql(u8, attr, "PIPE")) return Dynamic.initInt(PIPE); if (std.mem.eql(u8, attr, "STDOUT")) return Dynamic.initInt(STDOUT); if (std.mem.eql(u8, attr, "DEVNULL")) return Dynamic.initInt(DEVNULL);
    if (std.mem.eql(u8, attr, "run")) return c.m(fn_run); if (std.mem.eql(u8, attr, "Popen")) return c.m(fn_Popen); if (std.mem.eql(u8, attr, "CompletedProcess")) return c.m(fn_CompletedProcess);
    if (std.mem.eql(u8, attr, "call")) return c.m(fn_call); if (std.mem.eql(u8, attr, "check_call")) return c.m(fn_check_call); if (std.mem.eql(u8, attr, "check_output")) return c.m(fn_check_output);
    if (std.mem.eql(u8, attr, "CalledProcessError") or std.mem.eql(u8, attr, "SubprocessError") or std.mem.eql(u8, attr, "TimeoutExpired")) return Dynamic.initStr("RuntimeError");
    return Dynamic.initNone();
}
pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
