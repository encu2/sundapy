const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;
const arena = @import("datatype/arena.zig");

pub const Buffer = Dynamic.initStr("Buffer");
pub const Iterable = Dynamic.initStr("Iterable");
pub const Iterator = Dynamic.initStr("Iterator");
pub const Sequence = Dynamic.initStr("Sequence");
pub const MutableSequence = Dynamic.initStr("MutableSequence");
pub const Mapping = Dynamic.initStr("Mapping");
pub const MutableMapping = Dynamic.initStr("MutableMapping");
pub const Set = Dynamic.initStr("Set");
pub const MutableSet = Dynamic.initStr("MutableSet");
pub const Callable = Dynamic.initStr("Callable");
pub const Sized = Dynamic.initStr("Sized");
pub const Container = Dynamic.initStr("Container");
pub const Collection = Dynamic.initStr("Collection");
pub const Hashable = Dynamic.initStr("Hashable");
pub const Awaitable = Dynamic.initStr("Awaitable");
pub const Coroutine = Dynamic.initStr("Coroutine");
pub const Generator = Dynamic.initStr("Generator");

pub fn builtin_getattr(attr: []const u8) Dynamic {
    const names = [_][]const u8{
        "Buffer", "Iterable", "Iterator", "Sequence", "MutableSequence",
        "Mapping", "MutableMapping", "Set", "MutableSet", "Callable",
        "Sized", "Container", "Collection", "Hashable", "Awaitable",
        "Coroutine", "Generator", "Reversible", "AsyncIterable", "AsyncIterator",
        "AsyncGenerator", "ByteString", "ItemsView", "KeysView", "ValuesView",
    };
    for (names) |n| {
        if (std.mem.eql(u8, attr, n)) return Dynamic.initStr(n);
    }
    return Dynamic.initNone();
}

pub fn asDict() Dynamic {
    const d = Dynamic.initDict(arena.default_alloc);
    const names = [_][]const u8{
        "Buffer", "Iterable", "Iterator", "Sequence", "MutableSequence",
        "Mapping", "MutableMapping", "Set", "MutableSet", "Callable",
        "Sized", "Container", "Collection", "Hashable", "Awaitable",
        "Coroutine", "Generator", "Reversible", "AsyncIterable", "AsyncIterator",
        "AsyncGenerator", "ByteString", "ItemsView", "KeysView", "ValuesView",
    };
    for (names) |n| {
        if (d.value == .dict_type) d.value.dict_type.put(Dynamic.initStr(n), Dynamic.initStr(n)) catch return d;
    }
    return d;
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
