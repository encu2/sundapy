const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;
const impl = @import("concurrent_interpreters.zig");

pub const InterpQueue = impl.InterpQueue;
pub const InterpreterObj = impl.InterpreterObj;
pub const get_main = impl.get_main;
pub const get_current = impl.get_current;
pub const create = impl.create;
pub const list_all = impl.list_all;
pub const create_queue = impl.create_queue;

pub fn builtin_getattr(attr: []const u8) Dynamic {
    return impl.builtin_getattr(attr);
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
