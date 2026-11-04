const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

pub const EPERM: i64 = 1;
pub const ENOENT: i64 = 2;
pub const ESRCH: i64 = 3;
pub const EINTR: i64 = 4;
pub const EIO: i64 = 5;
pub const ENXIO: i64 = 6;
pub const E2BIG: i64 = 7;
pub const ENOEXEC: i64 = 8;
pub const EBADF: i64 = 9;
pub const ECHILD: i64 = 10;
pub const EAGAIN: i64 = 11;
pub const ENOMEM: i64 = 12;
pub const EACCES: i64 = 13;
pub const EFAULT: i64 = 14;
pub const ENOTBLK: i64 = 15;
pub const EBUSY: i64 = 16;
pub const EEXIST: i64 = 17;
pub const EXDEV: i64 = 18;
pub const ENODEV: i64 = 19;
pub const ENOTDIR: i64 = 20;
pub const EISDIR: i64 = 21;
pub const EINVAL: i64 = 22;
pub const ENFILE: i64 = 23;
pub const EMFILE: i64 = 24;
pub const ENOTTY: i64 = 25;
pub const ETXTBSY: i64 = 26;
pub const EFBIG: i64 = 27;
pub const ENOSPC: i64 = 28;
pub const ESPIPE: i64 = 29;
pub const EROFS: i64 = 30;
pub const EMLINK: i64 = 31;
pub const EPIPE: i64 = 32;
pub const EDOM: i64 = 33;
pub const ERANGE: i64 = 34;
pub const EDEADLK: i64 = 35;
pub const ENAMETOOLONG: i64 = 36;
pub const ENOLCK: i64 = 37;
pub const ENOSYS: i64 = 38;
pub const ENOTEMPTY: i64 = 39;
pub const ELOOP: i64 = 40;
pub const EWOULDBLOCK: i64 = EAGAIN;
pub const ECONNRESET: i64 = 104;
pub const ECONNREFUSED: i64 = 111;
pub const ETIMEDOUT: i64 = 110;

pub fn getErrorcode() Dynamic {
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    _ = d.setSubscript(Dynamic.initInt(EPERM), Dynamic.initStr("EPERM"));
    _ = d.setSubscript(Dynamic.initInt(ENOENT), Dynamic.initStr("ENOENT"));
    _ = d.setSubscript(Dynamic.initInt(ESRCH), Dynamic.initStr("ESRCH"));
    _ = d.setSubscript(Dynamic.initInt(EINTR), Dynamic.initStr("EINTR"));
    _ = d.setSubscript(Dynamic.initInt(EIO), Dynamic.initStr("EIO"));
    _ = d.setSubscript(Dynamic.initInt(EBADF), Dynamic.initStr("EBADF"));
    _ = d.setSubscript(Dynamic.initInt(EAGAIN), Dynamic.initStr("EAGAIN"));
    _ = d.setSubscript(Dynamic.initInt(ENOMEM), Dynamic.initStr("ENOMEM"));
    _ = d.setSubscript(Dynamic.initInt(EACCES), Dynamic.initStr("EACCES"));
    _ = d.setSubscript(Dynamic.initInt(EEXIST), Dynamic.initStr("EEXIST"));
    _ = d.setSubscript(Dynamic.initInt(EINVAL), Dynamic.initStr("EINVAL"));
    _ = d.setSubscript(Dynamic.initInt(ENOSPC), Dynamic.initStr("ENOSPC"));
    _ = d.setSubscript(Dynamic.initInt(EPIPE), Dynamic.initStr("EPIPE"));
    _ = d.setSubscript(Dynamic.initInt(ECONNREFUSED), Dynamic.initStr("ECONNREFUSED"));
    _ = d.setSubscript(Dynamic.initInt(ETIMEDOUT), Dynamic.initStr("ETIMEDOUT"));
    return d;
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "EPERM")) return Dynamic.initInt(EPERM);
    if (std.mem.eql(u8, attr, "ENOENT")) return Dynamic.initInt(ENOENT);
    if (std.mem.eql(u8, attr, "ESRCH")) return Dynamic.initInt(ESRCH);
    if (std.mem.eql(u8, attr, "EINTR")) return Dynamic.initInt(EINTR);
    if (std.mem.eql(u8, attr, "EIO")) return Dynamic.initInt(EIO);
    if (std.mem.eql(u8, attr, "EBADF")) return Dynamic.initInt(EBADF);
    if (std.mem.eql(u8, attr, "EAGAIN")) return Dynamic.initInt(EAGAIN);
    if (std.mem.eql(u8, attr, "ENOMEM")) return Dynamic.initInt(ENOMEM);
    if (std.mem.eql(u8, attr, "EACCES")) return Dynamic.initInt(EACCES);
    if (std.mem.eql(u8, attr, "EEXIST")) return Dynamic.initInt(EEXIST);
    if (std.mem.eql(u8, attr, "EINVAL")) return Dynamic.initInt(EINVAL);
    if (std.mem.eql(u8, attr, "ENOSPC")) return Dynamic.initInt(ENOSPC);
    if (std.mem.eql(u8, attr, "EPIPE")) return Dynamic.initInt(EPIPE);
    if (std.mem.eql(u8, attr, "ECONNREFUSED")) return Dynamic.initInt(ECONNREFUSED);
    if (std.mem.eql(u8, attr, "ETIMEDOUT")) return Dynamic.initInt(ETIMEDOUT);
    if (std.mem.eql(u8, attr, "errorcode")) return getErrorcode();
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
