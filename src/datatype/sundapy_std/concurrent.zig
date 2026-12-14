const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;
const arena = @import("datatype/arena.zig");
pub const futures = @import("concurrent_futures.zig");
pub const interpreters = @import("concurrent_interpreters.zig");

pub fn createFuturesModule() anyerror!Dynamic {
    const alloc = arena.alloc;
    var d = try Dynamic.tryInitDict(alloc);
    try d.dictSet(Dynamic.initStr("ThreadPoolExecutor"), futures.builtin_getattr("ThreadPoolExecutor"));
    try d.dictSet(Dynamic.initStr("ProcessPoolExecutor"), futures.builtin_getattr("ProcessPoolExecutor"));
    try d.dictSet(Dynamic.initStr("InterpreterPoolExecutor"), futures.builtin_getattr("InterpreterPoolExecutor"));
    try d.dictSet(Dynamic.initStr("Future"), futures.builtin_getattr("Future"));
    try d.dictSet(Dynamic.initStr("as_completed"), futures.builtin_getattr("as_completed"));
    try d.dictSet(Dynamic.initStr("wait"), futures.builtin_getattr("wait"));
    try d.dictSet(Dynamic.initStr("FIRST_COMPLETED"), Dynamic.initInt(futures.FIRST_COMPLETED));
    try d.dictSet(Dynamic.initStr("FIRST_EXCEPTION"), Dynamic.initInt(futures.FIRST_EXCEPTION));
    try d.dictSet(Dynamic.initStr("ALL_COMPLETED"), Dynamic.initInt(futures.ALL_COMPLETED));
    return d;
}

pub fn createInterpretersModule() anyerror!Dynamic {
    const alloc = arena.alloc;
    var d = try Dynamic.tryInitDict(alloc);
    try d.dictSet(Dynamic.initStr("get_main"), interpreters.builtin_getattr("get_main"));
    try d.dictSet(Dynamic.initStr("get_current"), interpreters.builtin_getattr("get_current"));
    try d.dictSet(Dynamic.initStr("create"), interpreters.builtin_getattr("create"));
    try d.dictSet(Dynamic.initStr("list_all"), interpreters.builtin_getattr("list_all"));
    try d.dictSet(Dynamic.initStr("create_queue"), interpreters.builtin_getattr("create_queue"));
    try d.dictSet(Dynamic.initStr("InterpreterError"), interpreters.builtin_getattr("InterpreterError"));
    return d;
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "futures")) return createFuturesModule() catch Dynamic.initNone();
    if (std.mem.eql(u8, attr, "interpreters")) return createInterpretersModule() catch Dynamic.initNone();
    return futures.builtin_getattr(attr);
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
