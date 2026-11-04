const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

pub const TYPE_CHECKING = false;
pub const Any = Dynamic.initStr("typing.Any");
pub const Union = Dynamic.initStr("typing.Union");
pub const Optional = Dynamic.initStr("typing.Optional");
pub const List = Dynamic.initStr("typing.List");
pub const Dict = Dynamic.initStr("typing.Dict");
pub const Tuple = Dynamic.initStr("typing.Tuple");
pub const Set = Dynamic.initStr("typing.Set");
pub const FrozenSet = Dynamic.initStr("typing.FrozenSet");
pub const Type = Dynamic.initStr("typing.Type");
pub const Callable = Dynamic.initStr("typing.Callable");
pub const Iterable = Dynamic.initStr("typing.Iterable");
pub const Iterator = Dynamic.initStr("typing.Iterator");
pub const Sequence = Dynamic.initStr("typing.Sequence");
pub const Mapping = Dynamic.initStr("typing.Mapping");
pub const MutableMapping = Dynamic.initStr("typing.MutableMapping");
pub const MutableSequence = Dynamic.initStr("typing.MutableSequence");
pub const Literal = Dynamic.initStr("typing.Literal");
pub const Final = Dynamic.initStr("typing.Final");
pub const ClassVar = Dynamic.initStr("typing.ClassVar");
pub const Annotated = Dynamic.initStr("typing.Annotated");
pub const TypeAlias = Dynamic.initStr("typing.TypeAlias");
pub const Protocol = Dynamic.initStr("typing.Protocol");
pub const TypedDict = Dynamic.initStr("typing.TypedDict");
pub const Generic = Dynamic.initStr("typing.Generic");
pub const Self = Dynamic.initStr("typing.Self");
pub const Never = Dynamic.initStr("typing.Never");
pub const NoReturn = Dynamic.initStr("typing.NoReturn");

fn fn_TypeVar(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    const name = if (args.len > 0) args[0] else Dynamic.initStr("T");
    var d = Dynamic.initDict(alloc);
    _ = d.dictSet(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true)) catch {};
    _ = d.dictSet(Dynamic.initStr("__name__"), name) catch {};
    var cov = false;
    var contra = false;
    if (kwargs) |kw| {
        if (kw.value == .dict_type) {
            if (kw.value.dict_type.get(Dynamic.initStr("covariant"))) |v| cov = v.toBool();
            if (kw.value.dict_type.get(Dynamic.initStr("contravariant"))) |v| contra = v.toBool();
        }
    }
    _ = d.dictSet(Dynamic.initStr("__covariant__"), Dynamic.initBool(cov)) catch {};
    _ = d.dictSet(Dynamic.initStr("__contravariant__"), Dynamic.initBool(contra)) catch {};
    _ = d.dictSet(Dynamic.initStr("__str__"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            const nm = if (a.len > 0) (a[0].value.dict_type.get(Dynamic.initStr("__name__")) orelse Dynamic.initStr("T")) else Dynamic.initStr("T");
            return Dynamic.initStr( try std.fmt.allocPrint(al, "~{s}", .{if (nm.value == .str_type) nm.value.str_type else "T"}) );
        }
    }.f } }) catch {};
    return d;
}

fn fn_NewType(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    _ = args;
    return Dynamic{ .value = .{ .func_type_slice = struct {
        fn identity(_: std.mem.Allocator, call_args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            return if (call_args.len > 0) call_args[0] else Dynamic.initNone();
        }
    }.identity } };
}

fn fn_identity_second(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    return if (args.len > 1) args[1] else if (args.len == 1) args[0] else Dynamic.initNone();
}

fn fn_decorator_passthrough(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    return if (args.len > 0) args[0] else Dynamic.initNone();
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "TYPE_CHECKING")) return Dynamic.initBool(false);
    const known = [_][]const u8{
        "Any", "Union", "Optional", "List", "Dict", "Tuple", "Set", "FrozenSet",
        "Type", "Callable", "Iterable", "Iterator", "Sequence", "Mapping",
        "MutableMapping", "MutableSequence", "Literal", "Final", "ClassVar",
        "Annotated", "TypeAlias", "Protocol", "TypedDict", "Generic", "Self",
        "Never", "NoReturn", "Generator", "Coroutine", "Awaitable", "AsyncIterator",
    };
    for (known) |k| {
        if (std.mem.eql(u8, attr, k)) return Dynamic.initStr(attr);
    }
    if (std.mem.eql(u8, attr, "TypeVar")) return Dynamic{ .value = .{ .func_type_slice = fn_TypeVar } };
    if (std.mem.eql(u8, attr, "NewType")) return Dynamic{ .value = .{ .func_type_slice = fn_NewType } };
    if (std.mem.eql(u8, attr, "cast")) return Dynamic{ .value = .{ .func_type_slice = fn_identity_second } };
    if (std.mem.eql(u8, attr, "overload") or std.mem.eql(u8, attr, "final") or std.mem.eql(u8, attr, "no_type_check") or std.mem.eql(u8, attr, "runtime_checkable") or std.mem.eql(u8, attr, "override")) {
        return Dynamic{ .value = .{ .func_type_slice = fn_decorator_passthrough } };
    }
    if (std.mem.eql(u8, attr, "get_type_hints")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(al: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initDict(al); } }.f } };
    if (std.mem.eql(u8, attr, "get_origin")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initNone(); } }.f } };
    if (std.mem.eql(u8, attr, "get_args")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(al: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initTuple(al, &.{}); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
