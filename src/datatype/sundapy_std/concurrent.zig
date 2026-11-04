const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;
pub const futures = @import("concurrent_futures.zig");

pub fn createFuturesModule() Dynamic {
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    _ = d.dictSet(Dynamic.initStr("ThreadPoolExecutor"), futures.builtin_getattr("ThreadPoolExecutor")) catch {};
    _ = d.dictSet(Dynamic.initStr("ProcessPoolExecutor"), futures.builtin_getattr("ProcessPoolExecutor")) catch {};
    _ = d.dictSet(Dynamic.initStr("Future"), futures.builtin_getattr("Future")) catch {};
    _ = d.dictSet(Dynamic.initStr("as_completed"), futures.builtin_getattr("as_completed")) catch {};
    _ = d.dictSet(Dynamic.initStr("wait"), futures.builtin_getattr("wait")) catch {};
    _ = d.dictSet(Dynamic.initStr("FIRST_COMPLETED"), Dynamic.initInt(futures.FIRST_COMPLETED)) catch {};
    _ = d.dictSet(Dynamic.initStr("FIRST_EXCEPTION"), Dynamic.initInt(futures.FIRST_EXCEPTION)) catch {};
    _ = d.dictSet(Dynamic.initStr("ALL_COMPLETED"), Dynamic.initInt(futures.ALL_COMPLETED)) catch {};
    return d;
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "futures")) return createFuturesModule();
    return futures.builtin_getattr(attr);
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
