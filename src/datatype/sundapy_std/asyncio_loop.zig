const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;
const arena = @import("datatype/arena.zig");
const sync = @import("datatype/dynamic/sync.zig");
const zig_obj = @import("datatype/dynamic/zig_obj.zig");
const buffer_mod = @import("datatype/dynamic/buffer.zig");
const sock_mod = @import("socket.zig");
const linux = std.os.linux;

pub const AsyncQueue = struct {
    pub const __sundapy_class_name__: []const u8 = "Queue";

    mu: sync.Mutex = .{},
    not_empty: sync.Cond = .{},
    not_full: sync.Cond = .{},
    items: std.ArrayList(Dynamic) = .empty,
    head: usize = 0,
    maxsize: usize = 0,
    alloc: std.mem.Allocator,

    pub fn init(alloc: std.mem.Allocator, maxsize: usize) AsyncQueue {
        return .{ .alloc = alloc, .maxsize = maxsize };
    }

    pub fn deinit(self: *AsyncQueue) void {
        self.items.deinit(self.alloc);
    }

    fn countLocked(self: *const AsyncQueue) usize {
        return self.items.items.len - self.head;
    }

    pub fn qsize(self: *AsyncQueue) i64 {
        self.mu.lock();
        defer self.mu.unlock();
        return @intCast(self.countLocked());
    }

    pub fn empty(self: *AsyncQueue) bool { return self.qsize() == 0; }
    pub fn full(self: *AsyncQueue) bool {
        self.mu.lock();
        defer self.mu.unlock();
        return self.maxsize > 0 and self.countLocked() >= self.maxsize;
    }

    pub fn put_nowait(self: *AsyncQueue, item: Dynamic) anyerror!Dynamic {
        self.mu.lock();
        defer self.mu.unlock();
        if (self.maxsize > 0 and self.countLocked() >= self.maxsize) return error.QueueFull;
        try self.items.append(self.alloc, item);
        self.not_empty.notifyOne();
        return Dynamic.initNone();
    }

    pub fn get_nowait(self: *AsyncQueue) anyerror!Dynamic {
        self.mu.lock();
        defer self.mu.unlock();
        if (self.countLocked() == 0) return error.QueueEmpty;
        const val = self.items.items[self.head];
        self.head += 1;
        if (self.head > 64 and self.head * 2 >= self.items.items.len) {
            const rem = self.items.items.len - self.head;
            std.mem.copyForwards(Dynamic, self.items.items[0..rem], self.items.items[self.head..]);
            self.items.shrinkRetainingCapacity(rem);
            self.head = 0;
        }
        self.not_full.notifyOne();
        return val;
    }

    pub fn task_done(_: *AsyncQueue) Dynamic { return Dynamic.initNone(); }
    pub fn join(_: *AsyncQueue) Dynamic { return Dynamic.initNone(); }

    pub fn put(self: *AsyncQueue, item: Dynamic) anyerror!Dynamic {
        self.mu.lock();
        defer self.mu.unlock();
        while (self.maxsize > 0 and self.countLocked() >= self.maxsize) {
            self.not_full.wait(&self.mu);
        }
        try self.items.append(self.alloc, item);
        self.not_empty.notifyOne();
        return Dynamic.initNone();
    }

    pub fn get(self: *AsyncQueue) anyerror!Dynamic {
        self.mu.lock();
        defer self.mu.unlock();
        while (self.countLocked() == 0) {
            self.not_empty.wait(&self.mu);
        }
        const val = self.items.items[self.head];
        self.head += 1;
        if (self.head > 64 and self.head * 2 >= self.items.items.len) {
            const rem = self.items.items.len - self.head;
            std.mem.copyForwards(Dynamic, self.items.items[0..rem], self.items.items[self.head..]);
            self.items.shrinkRetainingCapacity(rem);
            self.head = 0;
        }
        self.not_full.notifyOne();
        return val;
    }
};

pub const AsyncEvent = struct {
    pub const __sundapy_class_name__: []const u8 = "Event";
    ev: sync.Event = .{},

    pub fn is_set(self: *const AsyncEvent) bool { return self.ev.isSet(); }
    pub fn set(self: *AsyncEvent) Dynamic { self.ev.set(); return Dynamic.initNone(); }
    pub fn clear(self: *AsyncEvent) Dynamic { self.ev.clear(); return Dynamic.initNone(); }
    pub fn wait(self: *AsyncEvent) Dynamic {
        _ = self.ev.wait(null);
        return Dynamic.initBool(true);
    }
};

pub const StreamReader = struct {
    pub const __sundapy_class_name__: []const u8 = "StreamReader";

    fd: i32,
    buf: std.ArrayList(u8) = .empty,
    pos: usize = 0,
    alloc: std.mem.Allocator,

    pub fn init(alloc: std.mem.Allocator, fd: i32) StreamReader {
        return .{ .alloc = alloc, .fd = fd };
    }

    pub fn deinit(self: *StreamReader) void {
        self.buf.deinit(self.alloc);
    }

    fn readMore(self: *StreamReader) !usize {
        var tmp: [4096]u8 = undefined;
        while (true) {
            const rc = linux.recvfrom(self.fd, &tmp, tmp.len, 0, null, null);
            const s: isize = @bitCast(rc);
            if (s < 0) {
                if (-s == 4) continue;
                return 0;
            }
            if (s == 0) return 0;
            const n: usize = @intCast(s);
            try self.buf.appendSlice(self.alloc, tmp[0..n]);
            return n;
        }
    }

    pub fn readline(self: *StreamReader) anyerror!Dynamic {
        while (true) {
            const rem = self.buf.items[self.pos..];
            if (std.mem.indexOfScalar(u8, rem, '\n')) |nl| {
                const slice = try arena.alloc.dupe(u8, rem[0 .. nl + 1]);
                self.pos += nl + 1;
                return .{ .value = .{ .bytes_type = slice } };
            }
            const got = try self.readMore();
            if (got == 0) {
                const slice = try arena.alloc.dupe(u8, self.buf.items[self.pos..]);
                self.pos = self.buf.items.len;
                return .{ .value = .{ .bytes_type = slice } };
            }
        }
    }

    pub fn read(self: *StreamReader, n_arg: Dynamic) anyerror!Dynamic {
        const limit: ?usize = if (n_arg.isNone()) null else blk: {
            const iv = n_arg.toInt();
            break :blk if (iv < 0) null else @intCast(iv);
        };
        if (limit) |lim| {
            if (lim == 0) return .{ .value = .{ .bytes_type = "" } };
            if (self.buf.items.len - self.pos == 0) _ = try self.readMore();
        } else {
            while (try self.readMore() > 0) {}
        }
        const avail = self.buf.items.len - self.pos;
        const take = if (limit) |lim| @min(avail, lim) else avail;
        const slice = try arena.alloc.dupe(u8, self.buf.items[self.pos .. self.pos + take]);
        self.pos += take;
        return .{ .value = .{ .bytes_type = slice } };
    }

    pub fn readexactly(self: *StreamReader, n_arg: Dynamic) anyerror!Dynamic {
        const iv = n_arg.toInt();
        if (iv < 0) return error.ValueError;
        const want: usize = @intCast(iv);
        while (self.buf.items.len - self.pos < want) {
            if (try self.readMore() == 0) return error.IncompleteReadError;
        }
        const slice = try arena.alloc.dupe(u8, self.buf.items[self.pos .. self.pos + want]);
        self.pos += want;
        return .{ .value = .{ .bytes_type = slice } };
    }
};

pub const StreamWriter = struct {
    pub const __sundapy_class_name__: []const u8 = "StreamWriter";

    fd: i32,
    pending: std.ArrayList(u8) = .empty,
    closed: bool = false,
    alloc: std.mem.Allocator,

    pub fn init(alloc: std.mem.Allocator, fd: i32) StreamWriter {
        return .{ .alloc = alloc, .fd = fd };
    }

    pub fn deinit(self: *StreamWriter) void {
        self.pending.deinit(self.alloc);
    }

    pub fn write(self: *StreamWriter, data: Dynamic) anyerror!Dynamic {
        if (self.closed) return error.ConnectionError;
        const raw = buffer_mod.extractRawBytes(data) orelse return error.TypeError;
        try self.pending.appendSlice(self.alloc, raw);
        return Dynamic.initNone();
    }

    pub fn drain(self: *StreamWriter) anyerror!Dynamic {
        if (self.closed or self.fd < 0) return Dynamic.initNone();
        var off: usize = 0;
        const data = self.pending.items;
        while (off < data.len) {
            const rc = linux.sendto(self.fd, data[off..].ptr, data.len - off, linux.MSG.NOSIGNAL, null, 0);
            const s: isize = @bitCast(rc);
            if (s < 0) {
                if (-s == 4) continue;
                return error.BrokenPipeError;
            }
            if (s == 0) break;
            off += @intCast(s);
        }
        self.pending.clearRetainingCapacity();
        return Dynamic.initNone();
    }

    pub fn close(self: *StreamWriter) anyerror!Dynamic {
        if (!self.closed) {
            _ = self.drain() catch {};
            if (self.fd >= 0) {
                _ = linux.close(self.fd);
                self.fd = -1;
            }
            self.closed = true;
        }
        return Dynamic.initNone();
    }

    pub fn wait_closed(_: *StreamWriter) Dynamic { return Dynamic.initNone(); }
};

pub const AsyncServer = struct {
    pub const __sundapy_class_name__: []const u8 = "Server";

    listen_sock: *sock_mod.SocketObj,
    sockets: Dynamic,
    callback: Dynamic,
    stop_flag: std.atomic.Value(bool) = .init(false),
    thread: ?std.Thread = null,

    fn acceptLoop(self: *AsyncServer) void {
        defer arena.deinitThreadArenas();
        const fd = self.listen_sock.fd;
        const ep_rc = linux.epoll_create1(linux.EPOLL.CLOEXEC);
        const ep_i: isize = @bitCast(ep_rc);
        const ep_fd: i32 = if (ep_i >= 0) @intCast(ep_i) else -1;
        defer if (ep_fd >= 0) { _ = linux.close(ep_fd); };
        if (ep_fd >= 0) {
            var ev = linux.epoll_event{ .events = linux.EPOLL.IN, .data = .{ .fd = fd } };
            _ = linux.epoll_ctl(ep_fd, linux.EPOLL.CTL_ADD, fd, &ev);
        }
        while (!self.stop_flag.load(.acquire)) {
            if (ep_fd >= 0) {
                var evs: [4]linux.epoll_event = undefined;
                const wrc = linux.epoll_wait(ep_fd, &evs, 4, 25);
                if (@as(isize, @bitCast(wrc)) <= 0) continue;
            }
            if (self.stop_flag.load(.acquire)) break;
            var storage: [128]u8 align(8) = @splat(0);
            var slen: linux.socklen_t = @sizeOf(@TypeOf(storage));
            const arc = linux.accept4(fd, @ptrCast(&storage), &slen, linux.SOCK.CLOEXEC);
            const cfd_i: isize = @bitCast(arc);
            if (cfd_i < 0) continue;
            const cfd: i32 = @intCast(cfd_i);
            const t = std.Thread.spawn(.{}, handleClient, .{ self.callback, cfd }) catch {
                _ = linux.close(cfd);
                continue;
            };
            t.detach();
        }
    }

    fn handleClient(cb: Dynamic, cfd: i32) void {
        defer arena.deinitThreadArenas();
        const alloc = arena.default_alloc;
        const reader = alloc.create(StreamReader) catch { _ = linux.close(cfd); return; };
        reader.* = StreamReader.init(alloc, cfd);
        const writer = alloc.create(StreamWriter) catch { alloc.destroy(reader); _ = linux.close(cfd); return; };
        writer.* = StreamWriter.init(alloc, cfd);
        const args = [_]Dynamic{
            zig_obj.initZigObjPtr(StreamReader, reader),
            zig_obj.initZigObjPtr(StreamWriter, writer),
        };
        const res = cb.builtin_call(alloc, &args, null) catch Dynamic.initNone();
        _ = res.awaitResult();
        _ = writer.close() catch {};
    }

    pub fn close(self: *AsyncServer) anyerror!Dynamic {
        self.stop_flag.store(true, .release);
        if (self.thread) |*t| {
            t.join();
            self.thread = null;
        }
        _ = try self.listen_sock.close();
        return Dynamic.initNone();
    }

    pub fn is_serving(self: *const AsyncServer) bool { return self.thread != null and !self.stop_flag.load(.acquire); }
    pub fn start_serving(_: *AsyncServer) Dynamic { return Dynamic.initNone(); }
    pub fn wait_closed(self: *AsyncServer) anyerror!Dynamic { return self.close(); }
    pub fn __enter__(self: *AsyncServer) Dynamic { return zig_obj.initZigObjPtr(AsyncServer, self); }
    pub fn __exit__(self: *AsyncServer, _: []const Dynamic) anyerror!Dynamic { _ = try self.close(); return Dynamic.initBool(false); }
    pub fn __aenter__(self: *AsyncServer) Dynamic { return zig_obj.initZigObjPtr(AsyncServer, self); }
    pub fn __aexit__(self: *AsyncServer, _: []const Dynamic) anyerror!Dynamic { _ = try self.close(); return Dynamic.initBool(false); }
};

pub fn startServer(cb: Dynamic, host_d: Dynamic, port_d: Dynamic) anyerror!Dynamic {
    const alloc = arena.default_alloc;
    const sock_ptr = try alloc.create(sock_mod.SocketObj);
    errdefer alloc.destroy(sock_ptr);
    sock_ptr.* = try sock_mod.SocketObj.initNew(sock_mod.AF_INET, sock_mod.SOCK_STREAM, 0);
    _ = try sock_ptr.setsockopt(Dynamic.initInt(sock_mod.SOL_SOCKET), Dynamic.initInt(sock_mod.SO_REUSEADDR), Dynamic.initInt(1));
    const addr = try Dynamic.tryInitTuple(alloc, &[_]Dynamic{ host_d, port_d });
    _ = try sock_ptr.bind(addr);
    _ = try sock_ptr.listen(Dynamic.initInt(64));

    var s_list = std.ArrayList(Dynamic).empty;
    try s_list.append(alloc, zig_obj.initZigObjPtr(sock_mod.SocketObj, sock_ptr));
    const srv = try alloc.create(AsyncServer);
    srv.* = .{
        .listen_sock = sock_ptr,
        .sockets = Dynamic.initListWith(alloc, s_list),
        .callback = cb,
    };
    srv.thread = try std.Thread.spawn(.{}, AsyncServer.acceptLoop, .{srv});
    return zig_obj.initZigObjPtr(AsyncServer, srv);
}

pub fn openConnection(host_d: Dynamic, port_d: Dynamic) anyerror!Dynamic {
    const alloc = arena.default_alloc;
    var sock = try sock_mod.SocketObj.initNew(sock_mod.AF_INET, sock_mod.SOCK_STREAM, 0);
    errdefer _ = sock.close() catch {};
    const addr = try Dynamic.tryInitTuple(alloc, &[_]Dynamic{ host_d, port_d });
    _ = try sock.connect(addr);
    const fd = sock.fd;
    const reader = try alloc.create(StreamReader);
    reader.* = StreamReader.init(alloc, fd);
    const writer = try alloc.create(StreamWriter);
    writer.* = StreamWriter.init(alloc, fd);
    return Dynamic.tryInitTuple(alloc, &[_]Dynamic{
        zig_obj.initZigObjPtr(StreamReader, reader),
        zig_obj.initZigObjPtr(StreamWriter, writer),
    });
}
