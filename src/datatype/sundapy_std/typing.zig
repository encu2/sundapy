const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;
const arena = @import("datatype/arena.zig");
const pep = @import("datatype/dynamic/pep_objects.zig");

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
pub const LiteralString = Dynamic.initStr("typing.LiteralString");
pub const NotRequired = Dynamic.initStr("typing.NotRequired");
pub const Required = Dynamic.initStr("typing.Required");
pub const Unpack = Dynamic.initStr("typing.Unpack");
pub const TypeGuard = Dynamic.initStr("typing.TypeGuard");
pub const TypeIs = Dynamic.initStr("typing.TypeIs");
pub const ReadOnly = Dynamic.initStr("typing.ReadOnly");
pub const ParamSpecArgs = Dynamic.initStr("typing.ParamSpecArgs");
pub const ParamSpecKwargs = Dynamic.initStr("typing.ParamSpecKwargs");
pub const Concatenate = Dynamic.initStr("typing.Concatenate");
pub const NoDefault = Dynamic.initStr("typing.NoDefault");

pub fn override(fn_obj: anytype) Dynamic { return Dynamic.fromAny(fn_obj); }
pub fn disjoint_base(cls_obj: anytype) Dynamic { return Dynamic.fromAny(cls_obj); }
pub fn assert_never(_: anytype) anyerror!noreturn { return error.AssertionError; }
pub fn assert_type(val: anytype, _: anytype) Dynamic { return Dynamic.fromAny(val); }
pub fn reveal_type(val: anytype) Dynamic { return Dynamic.fromAny(val); }

pub fn Sentinel(name_arg: anytype, repr_arg: anytype) anyerror!Dynamic {
    const nm = Dynamic.fromAny(name_arg);
    if (nm.value != .str_type) return error.TypeError;
    const rp = Dynamic.fromAny(repr_arg);
    const rp_opt: ?[]const u8 = if (rp.value == .str_type) rp.value.str_type else null;
    return pep.tryMakeSentinel(arena.alloc, nm.value.str_type, rp_opt);
}

pub fn TypeVarTuple(name_arg: anytype) anyerror!Dynamic {
    const alloc = arena.alloc;
    const nm = Dynamic.fromAny(name_arg);
    var d = try Dynamic.tryInitDict(alloc);
    try d.dictSet(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    try d.dictSet(Dynamic.initStr("__type_name__"), Dynamic.initStr("TypeVarTuple"));
    try d.dictSet(Dynamic.initStr("__name__"), nm);
    try d.dictSet(Dynamic.initStr("__str__"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            const s = if (a.len > 0 and a[0].value == .dict_type) (a[0].value.dict_type.get(Dynamic.initStr("__name__")) orelse Dynamic.initStr("Ts")) else Dynamic.initStr("Ts");
            return Dynamic.initStr(try std.fmt.allocPrint(al, "*{s}", .{if (s.value == .str_type) s.value.str_type else "Ts"}));
        }
    }.f } });
    return d;
}

pub fn TypeAliasType(name_arg: anytype, value_arg: anytype, type_params_arg: anytype) anyerror!Dynamic {
    const alloc = arena.alloc;
    const nm_d = Dynamic.fromAny(name_arg);
    const nm = if (nm_d.value == .str_type) nm_d.value.str_type else "TypeAlias";
    const tp_d = Dynamic.fromAny(type_params_arg);
    const tps: []const Dynamic = switch (tp_d.value) {
        .tuple_type => |t| t.items,
        .list_type => |l| l.items.items,
        else => &.{},
    };
    return pep.tryMakeTypeAliasType(alloc, nm, Dynamic.fromAny(value_arg), tps);
}

fn fn_NoDefault(alloc: std.mem.Allocator) anyerror!Dynamic {
    var d = try Dynamic.tryInitDict(alloc);
    try d.dictSet(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    try d.dictSet(Dynamic.initStr("__type_name__"), Dynamic.initStr("NoDefaultType"));
    try d.dictSet(Dynamic.initStr("__repr__"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initStr("typing.NoDefault"); }
    }.f } });
    return d;
}

fn fn_TypeVar(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    const name = if (args.len > 0) args[0] else Dynamic.initStr("T");
    var d = try Dynamic.tryInitDict(alloc);
    try d.dictSet(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    try d.dictSet(Dynamic.initStr("__name__"), name);
    var cov = false;
    var contra = false;
    var has_def = false;
    var def_val = try fn_NoDefault(alloc);
    if (kwargs) |kw| {
        if (kw.value == .dict_type) {
            if (kw.value.dict_type.get(Dynamic.initStr("covariant"))) |v| cov = v.toBool();
            if (kw.value.dict_type.get(Dynamic.initStr("contravariant"))) |v| contra = v.toBool();
            if (kw.value.dict_type.get(Dynamic.initStr("default"))) |v| {
                def_val = v;
                has_def = true;
            }
        }
    }
    try d.dictSet(Dynamic.initStr("__covariant__"), Dynamic.initBool(cov));
    try d.dictSet(Dynamic.initStr("__contravariant__"), Dynamic.initBool(contra));
    try d.dictSet(Dynamic.initStr("__default__"), def_val);
    try d.dictSet(Dynamic.initStr("_has_default"), Dynamic.initBool(has_def));
    try d.dictSet(Dynamic.initStr("has_default"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (a.len > 0 and a[0].value == .dict_type) {
                if (a[0].value.dict_type.get(Dynamic.initStr("_has_default"))) |hd| return hd;
            }
            return Dynamic.initBool(false);
        }
    }.f } });
    try d.dictSet(Dynamic.initStr("__str__"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            const nm = if (a.len > 0 and a[0].value == .dict_type) (a[0].value.dict_type.get(Dynamic.initStr("__name__")) orelse Dynamic.initStr("T")) else Dynamic.initStr("T");
            return Dynamic.initStr(try std.fmt.allocPrint(al, "~{s}", .{if (nm.value == .str_type) nm.value.str_type else "T"}));
        }
    }.f } });
    return d;
}

fn fn_NewType(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    return .{ .value = .{ .func_type_slice = struct {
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

fn fn_TypeVarTuple(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    return TypeVarTuple(if (args.len > 0) args[0] else Dynamic.initStr("Ts"));
}

fn fn_TypeAliasType(alloc: std.mem.Allocator, args: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    if (args.len < 2) return error.TypeError;
    var tps = try Dynamic.tryInitTuple(alloc, &.{});
    if (args.len > 2) tps = args[2];
    if (kw) |k| if (k.value == .dict_type) {
        if (k.value.dict_type.get(Dynamic.initStr("type_params"))) |v| tps = v;
    };
    return TypeAliasType(args[0], args[1], tps);
}

fn fn_ParamSpec(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const nm = if (args.len > 0) args[0] else Dynamic.initStr("P");
    var d = try Dynamic.tryInitDict(alloc);
    try d.dictSet(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    try d.dictSet(Dynamic.initStr("__name__"), nm);
    try d.dictSet(Dynamic.initStr("args"), ParamSpecArgs);
    try d.dictSet(Dynamic.initStr("kwargs"), ParamSpecKwargs);
    return d;
}

fn fn_Sentinel(alloc: std.mem.Allocator, args: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0 or args[0].value != .str_type) return error.TypeError;
    var repr_opt: ?[]const u8 = null;
    if (args.len > 1 and args[1].value == .str_type) {
        repr_opt = args[1].value.str_type;
    } else if (kw) |k| if (k.value == .dict_type) {
        if (k.value.dict_type.get(Dynamic.initStr("repr"))) |r| if (r.value == .str_type) { repr_opt = r.value.str_type; };
    };
    return pep.tryMakeSentinel(alloc, args[0].value.str_type, repr_opt);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "TYPE_CHECKING")) return Dynamic.initBool(false);
    if (std.mem.eql(u8, attr, "NoDefault")) return fn_NoDefault(arena.alloc) catch NoDefault;
    const known = [_][]const u8{
        "Any", "Union", "Optional", "List", "Dict", "Tuple", "Set", "FrozenSet",
        "Type", "Callable", "Iterable", "Iterator", "Sequence", "Mapping",
        "MutableMapping", "MutableSequence", "Literal", "LiteralString", "Final", "ClassVar",
        "Annotated", "TypeAlias", "Protocol", "TypedDict", "Generic", "Self",
        "Never", "NoReturn", "NotRequired", "Required", "Unpack", "TypeGuard", "TypeIs", "ReadOnly",
        "Concatenate", "ParamSpecArgs", "ParamSpecKwargs", "Generator", "Coroutine",
        "Awaitable", "AsyncIterator", "AsyncGenerator", "AnyStr", "SupportsInt", "SupportsFloat",
    };
    for (known) |k| {
        if (std.mem.eql(u8, attr, k)) return Dynamic.initStr(attr);
    }
    if (std.mem.eql(u8, attr, "TypeVar")) return .{ .value = .{ .func_type_slice = fn_TypeVar } };
    if (std.mem.eql(u8, attr, "TypeVarTuple")) return .{ .value = .{ .func_type_slice = fn_TypeVarTuple } };
    if (std.mem.eql(u8, attr, "TypeAliasType")) return .{ .value = .{ .func_type_slice = fn_TypeAliasType } };
    if (std.mem.eql(u8, attr, "ParamSpec")) return .{ .value = .{ .func_type_slice = fn_ParamSpec } };
    if (std.mem.eql(u8, attr, "NewType")) return .{ .value = .{ .func_type_slice = fn_NewType } };
    if (std.mem.eql(u8, attr, "Sentinel") or std.mem.eql(u8, attr, "sentinel")) return .{ .value = .{ .func_type_slice = fn_Sentinel } };
    if (std.mem.eql(u8, attr, "cast") or std.mem.eql(u8, attr, "assert_type")) return .{ .value = .{ .func_type_slice = fn_identity_second } };
    if (std.mem.eql(u8, attr, "reveal_type")) return .{ .value = .{ .func_type_slice = fn_decorator_passthrough } };
    if (std.mem.eql(u8, attr, "assert_never")) return .{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return error.AssertionError; } }.f } };
    if (std.mem.eql(u8, attr, "overload") or std.mem.eql(u8, attr, "final") or std.mem.eql(u8, attr, "no_type_check") or std.mem.eql(u8, attr, "runtime_checkable") or std.mem.eql(u8, attr, "override") or std.mem.eql(u8, attr, "disjoint_base") or std.mem.eql(u8, attr, "dataclass_transform")) {
        return .{ .value = .{ .func_type_slice = fn_decorator_passthrough } };
    }
    if (std.mem.eql(u8, attr, "get_type_hints")) return .{ .value = .{ .func_type_slice = struct { fn f(al: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.tryInitDict(al); } }.f } };
    if (std.mem.eql(u8, attr, "get_origin")) return .{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initNone(); } }.f } };
    if (std.mem.eql(u8, attr, "get_args")) return .{ .value = .{ .func_type_slice = struct { fn f(al: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.tryInitTuple(al, &.{}); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
