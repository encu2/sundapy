const std = @import("std");
const builtin = @import("builtin");
const dynamic = @import("../dynamic.zig");
const Dynamic = dynamic.Dynamic;
const sync = @import("sync.zig");
const zig_obj = @import("zig_obj.zig");

const is_linux = builtin.os.tag == .linux;
const linux = std.os.linux;

const STDOUT_BUF_CAP: usize = 65536;
const STDERR_BUF_CAP: usize = 8192;

const BufferedStream = struct {
    fd: i32,
    mu: sync.Mutex = .{},
    pos: usize = 0,
    tty_checked: bool = false,
    is_tty: bool = false,
    buf: []u8,

    fn checkTty(self: *BufferedStream) bool {
        if (!self.tty_checked) {
            self.tty_checked = true;
            if (comptime is_linux) {
                var ws: [64]u8 = undefined;
                const TCGETS: u32 = 0x5401;
                const rc = linux.ioctl(self.fd, TCGETS, @intFromPtr(&ws));
                self.is_tty = @as(isize, @bitCast(rc)) >= 0;
            } else if (comptime builtin.os.tag != .windows and builtin.link_libc) {
                self.is_tty = std.c.isatty(self.fd) != 0;
            } else {
                self.is_tty = false;
            }
        }
        return self.is_tty;
    }

    fn writeAllRaw(fd: i32, data: []const u8) void {
        var off: usize = 0;
        while (off < data.len) {
            if (comptime is_linux) {
                const rc = linux.write(fd, data[off..].ptr, data.len - off);
                const s: isize = @bitCast(rc);
                if (s < 0) { if (-s == 4) continue; return; }
                if (s == 0) return;
                off += @intCast(s);
            } else if (comptime builtin.os.tag == .windows) {
                const w = std.os.windows;
                const h = if (fd == 2) w.peb().ProcessParameters.hStdError else w.peb().ProcessParameters.hStdOutput;
                var iosb: w.IO_STATUS_BLOCK = undefined;
                const chunk: w.ULONG = @intCast(@min(data.len - off, std.math.maxInt(w.ULONG)));
                if (w.ntdll.NtWriteFile(h, null, null, null, &iosb, data[off..].ptr, chunk, null, null) != .SUCCESS or iosb.Information == 0) return;
                off += iosb.Information;
            } else if (comptime builtin.link_libc) {
                const rc = std.c.write(fd, data[off..].ptr, data.len - off);
                if (rc < 0) { if (std.posix.errno(rc) == .INTR) continue; return; }
                if (rc == 0) return;
                off += @intCast(rc);
            } else { std.debug.print("{s}", .{data[off..]}); return; }
        }
    }

    fn flushLocked(self: *BufferedStream) void {
        if (self.pos > 0) {
            writeAllRaw(self.fd, self.buf[0..self.pos]);
            self.pos = 0;
        }
    }

    fn writeLocked(self: *BufferedStream, data: []const u8) void {
        if (data.len == 0) return;
        if (data.len >= self.buf.len) {
            self.flushLocked();
            writeAllRaw(self.fd, data);
            return;
        }
        if (self.pos + data.len > self.buf.len) {
            self.flushLocked();
        }
        @memcpy(self.buf[self.pos .. self.pos + data.len], data);
        self.pos += data.len;
    }

    fn write(self: *BufferedStream, data: []const u8) void {
        ensureAtExit();
        self.mu.lock();
        defer self.mu.unlock();
        self.writeLocked(data);
        if (self.fd == 2 or self.checkTty()) {
            if (std.mem.indexOfScalar(u8, data, '\n') != null) {
                self.flushLocked();
            }
        }
    }

    fn flush(self: *BufferedStream) void {
        self.mu.lock();
        defer self.mu.unlock();
        self.flushLocked();
    }
};

var stdout_storage: [STDOUT_BUF_CAP]u8 = undefined;
var stderr_storage: [STDERR_BUF_CAP]u8 = undefined;

var stdout_stream = BufferedStream{ .fd = 1, .buf = &stdout_storage };
var stderr_stream = BufferedStream{ .fd = 2, .buf = &stderr_storage };
var atexit_registered: std.atomic.Value(bool) = .init(false);

fn atexitFlush() callconv(.c) void {
    flushStdout();
    flushStderr();
}

fn ensureAtExit() void {
    if (comptime builtin.link_libc) {
        if (!atexit_registered.load(.acquire)) {
            if (atexit_registered.cmpxchgStrong(false, true, .acq_rel, .acquire) == null) {
                const C = struct {
                    extern "c" fn atexit(func: *const fn () callconv(.c) void) c_int;
                };
                _ = C.atexit(atexitFlush);
            }
        }
    }
}

pub fn writeStdout(data: []const u8) void {
    stdout_stream.write(data);
}

pub fn writeStderr(data: []const u8) void {
    stderr_stream.write(data);
}

pub fn flushStdout() void {
    stdout_stream.flush();
}

pub fn flushStderr() void {
    stderr_stream.flush();
}

fn writeToStream(stream: *BufferedStream, comptime fmt: []const u8, args: anytype) void {
    var stack_buf: [512]u8 = undefined;
    if (std.fmt.bufPrint(&stack_buf, fmt, args)) |s| {
        stream.writeLocked(s);
    } else |_| {
        const alloc = @import("../arena.zig").default_alloc;
        const s = std.fmt.allocPrint(alloc, fmt, args) catch return;
        defer alloc.free(s);
        stream.writeLocked(s);
    }
}

fn writeBytesRepr(stream: *BufferedStream, raw: []const u8) void {
    stream.writeLocked("b'");
    var hex: [4]u8 = .{ '\\', 'x', '0', '0' };
    const digits = "0123456789abcdef";
    for (raw) |c| {
        switch (c) {
            '\n' => stream.writeLocked("\\n"),
            '\r' => stream.writeLocked("\\r"),
            '\t' => stream.writeLocked("\\t"),
            '\\' => stream.writeLocked("\\\\"),
            '\'' => stream.writeLocked("\\'"),
            else => {
                if (c >= 0x20 and c < 0x7f) {
                    const one = [_]u8{c};
                    stream.writeLocked(&one);
                } else {
                    hex[2] = digits[c >> 4];
                    hex[3] = digits[c & 0x0f];
                    stream.writeLocked(&hex);
                }
            },
        }
    }
    stream.writeLocked("'");
}

fn printValueTo(stream: *BufferedStream, self: Dynamic) void {
    switch (self.value) {
        .none_type => stream.writeLocked("None"),
        .ellipsis_type => stream.writeLocked("Ellipsis"),
        .bool_type => |b| stream.writeLocked(if (b) "True" else "False"),
        .i8_type => |v| writeToStream(stream, "{d}", .{v}),
        .i16_type => |v| writeToStream(stream, "{d}", .{v}),
        .i32_type => |v| writeToStream(stream, "{d}", .{v}),
        .i64_type => |v| writeToStream(stream, "{d}", .{v}),
        .i128_type => |v| writeToStream(stream, "{d}", .{v}),
        .u8_type => |v| writeToStream(stream, "{d}", .{v}),
        .u16_type => |v| writeToStream(stream, "{d}", .{v}),
        .u32_type => |v| writeToStream(stream, "{d}", .{v}),
        .u64_type => |v| writeToStream(stream, "{d}", .{v}),
        .u128_type => |v| writeToStream(stream, "{d}", .{v}),
        .wide_int_type => |w| switch (w.*) { .s => |v| writeToStream(stream, "{d}", .{v}), .u => |v| writeToStream(stream, "{d}", .{v}) },
        .float_type => |v| writeToStream(stream, "{d}", .{v}),
        .complex_type => |v| writeToStream(stream, "{d}+{d}j", .{ v.re, v.im }),
        .str_type => |v| stream.writeLocked(v),
        .bytes_type => |b| writeBytesRepr(stream, b),
        .bytearray_type => |ba| {
            stream.writeLocked("bytearray(");
            writeBytesRepr(stream, ba.list.items);
            stream.writeLocked(")");
        },
        .list_type => |l| {
            stream.writeLocked("[");
            for (l.items.items, 0..) |item, idx| {
                printValueTo(stream, item);
                if (idx < l.items.items.len - 1) stream.writeLocked(", ");
            }
            stream.writeLocked("]");
        },
        .dict_type => |d| {
            const alloc = @import("../arena.zig").default_alloc;
            const DictEntry = @import("../mapping/dict.zig").DictEntry;
            var entries: std.ArrayList(DictEntry) = .empty;
            defer entries.deinit(alloc);
            d.lock();
            {
                var it = d.map.iterator();
                while (it.next()) |entry| {
                    entries.append(alloc, entry.value_ptr.*) catch break;
                }
            }
            d.unlock();
            stream.writeLocked("{");
            for (entries.items, 0..) |entry, idx| {
                if (idx > 0) stream.writeLocked(", ");
                const k = entry.key;
                if (k.value == .str_type) {
                    stream.writeLocked("'");
                    stream.writeLocked(k.value.str_type);
                    stream.writeLocked("'");
                } else {
                    printValueTo(stream, k);
                }
                stream.writeLocked(": ");
                printValueTo(stream, entry.value);
            }
            stream.writeLocked("}");
        },
        .set_type => |s| {
            stream.writeLocked("{");
            for (s.items.items, 0..) |item, idx| {
                if (item.value == .str_type) {
                    stream.writeLocked("'");
                    stream.writeLocked(item.value.str_type);
                    stream.writeLocked("'");
                } else {
                    printValueTo(stream, item);
                }
                if (idx < s.items.items.len - 1) stream.writeLocked(", ");
            }
            stream.writeLocked("}");
        },
        .frozenset_type => |fs| {
            stream.writeLocked("frozenset({");
            for (fs.items, 0..) |item, idx| {
                if (idx > 0) stream.writeLocked(", ");
                printValueTo(stream, item);
            }
            stream.writeLocked("})");
        },
        .tuple_type => |t| {
            stream.writeLocked("(");
            for (t.items, 0..) |item, idx| {
                if (item.value == .str_type) {
                    stream.writeLocked("'");
                    stream.writeLocked(item.value.str_type);
                    stream.writeLocked("'");
                } else {
                    printValueTo(stream, item);
                }
                if (idx < t.items.len - 1) stream.writeLocked(", ");
            }
            if (t.items.len == 1) stream.writeLocked(",");
            stream.writeLocked(")");
        },
        .zig_obj_type => |zo| {
            if (zig_obj.tryUnaryOp(self, .str) orelse zig_obj.tryUnaryOp(self, .repr)) |s| {
                if (s.value == .str_type) {
                    stream.writeLocked(s.value.str_type);
                    return;
                }
            }
            writeToStream(stream, "<{s} object at 0x{x}>", .{ zo.vtable.class_name, @intFromPtr(zo.ptr) });
        },
        .py_obj_type => |p| {
            if (p) |obj| {
                const str = @import("../python_abi.zig").sundapyBridge.getString(obj);
                stream.writeLocked(str);
            } else {
                stream.writeLocked("None");
            }
        },
        .gpu_buffer_type => |g| {
            stream.flushLocked();
            @import("../gpu_types.zig").printBuffer(g);
        },
        .gpu_kernel_type => |k| writeToStream(stream, "<gpu.Kernel {*}>", .{k}),
        else => writeToStream(stream, "<object>", .{}),
    }
}

fn printArgTo(stream: *BufferedStream, val: anytype) void {
    const T = @TypeOf(val);
    if (T == Dynamic) {
        printValueTo(stream, val);
    } else if (T == []const u8 or T == *const [0:0]u8 or
        (@typeInfo(T) == .pointer and @typeInfo(T).pointer.size == .one and
            @typeInfo(@typeInfo(T).pointer.child) == .array and
            @typeInfo(@typeInfo(T).pointer.child).array.child == u8))
    {
        stream.writeLocked(val);
    } else if (T == bool) {
        stream.writeLocked(if (val) "True" else "False");
    } else if (T == void) {
        stream.writeLocked("None");
    } else if (@typeInfo(T) == .int or @typeInfo(T) == .comptime_int or @typeInfo(T) == .float or @typeInfo(T) == .comptime_float) {
        writeToStream(stream, "{d}", .{val});
    } else {
        if (@typeInfo(T) == .@"struct" and @hasDecl(T, "format")) {
            writeToStream(stream, "{}", .{val});
        } else {
            writeToStream(stream, "{any}", .{val});
        }
    }
}

pub fn printValue(self: Dynamic) void {
    ensureAtExit();
    stdout_stream.mu.lock();
    defer stdout_stream.mu.unlock();
    printValueTo(&stdout_stream, self);
}

pub fn printArg(val: anytype) void {
    ensureAtExit();
    stdout_stream.mu.lock();
    defer stdout_stream.mu.unlock();
    printArgTo(&stdout_stream, val);
}

fn resolveStream(file_dyn: Dynamic) *BufferedStream {
    if (file_dyn.value == .dict_type) {
        if (file_dyn.value.dict_type.get(Dynamic.initStr("_fd"))) |fd_d| {
            if (fd_d.toInt() == 2) return &stderr_stream;
        }
    } else if (file_dyn.value == .i64_type and file_dyn.value.i64_type == 2) {
        return &stderr_stream;
    }
    return &stdout_stream;
}

pub fn printEx(args: anytype, sep: []const u8, end: []const u8, file_dyn: Dynamic, do_flush: bool) void {
    ensureAtExit();
    const stream = resolveStream(file_dyn);
    stream.mu.lock();
    defer stream.mu.unlock();
    const field_names = @typeInfo(@TypeOf(args)).@"struct".field_names;
    inline for (field_names, 0..) |field_name, i| {
        printArgTo(stream, @field(args, field_name));
        if (i < field_names.len - 1) {
            stream.writeLocked(sep);
        }
    }
    stream.writeLocked(end);
    if (do_flush or stream.fd == 2 or (stream.checkTty() and std.mem.indexOfScalar(u8, stream.buf[0..stream.pos], '\n') != null)) {
        stream.flushLocked();
    }
}

pub fn print(args: anytype) void {
    ensureAtExit();
    stdout_stream.mu.lock();
    defer stdout_stream.mu.unlock();
    const field_names = @typeInfo(@TypeOf(args)).@"struct".field_names;
    inline for (field_names, 0..) |field_name, i| {
        printArgTo(&stdout_stream, @field(args, field_name));
        if (i < field_names.len - 1) {
            stdout_stream.writeLocked(" ");
        }
    }
    stdout_stream.writeLocked("\n");
    if (stdout_stream.checkTty()) {
        stdout_stream.flushLocked();
    }
}
