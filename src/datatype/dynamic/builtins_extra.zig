const std = @import("std");
const Dynamic = @import("../dynamic.zig").Dynamic;
const buffer_mod = @import("buffer.zig");
const print_mod = @import("print.zig");

pub fn builtin_help(alloc: std.mem.Allocator, args: []const Dynamic) Dynamic {
    _ = alloc;
    _ = args;
    print_mod.writeStdout("Help on sundapy builtin.\n");
    return Dynamic.initNone();
}

pub fn builtin_memoryview(alloc: std.mem.Allocator, args: []const Dynamic) Dynamic {
    return buffer_mod.builtin_memoryview(alloc, args);
}

pub fn builtin_slice(alloc: std.mem.Allocator, args: []const Dynamic) Dynamic {
    const start = if (args.len >= 2) args[0] else Dynamic.initNone();
    const stop = if (args.len >= 2) args[1] else if (args.len == 1) args[0] else Dynamic.initNone();
    const step = if (args.len >= 3) args[2] else Dynamic.initNone();
    var d = Dynamic.tryInitDict(alloc) catch return Dynamic.initNone();
    d.dictSet(Dynamic.initStr("__type_name__"), Dynamic.initStr("slice")) catch return d;
    d.dictSet(Dynamic.initStr("start"), start) catch return d;
    d.dictSet(Dynamic.initStr("stop"), stop) catch return d;
    d.dictSet(Dynamic.initStr("step"), step) catch return d;
    return d;
}

pub fn builtin_vars(alloc: std.mem.Allocator, args: []const Dynamic) Dynamic {
    if (args.len > 0 and args[0].value == .dict_type) return args[0];
    return Dynamic.tryInitDict(alloc) catch Dynamic.initNone();
}

pub fn builtin___import__(alloc: std.mem.Allocator, args: []const Dynamic) Dynamic {
    _ = alloc;
    _ = args;
    return Dynamic.initNone();
}

pub fn builtin_zip(alloc: std.mem.Allocator, args: []const Dynamic) !Dynamic {
    var result_list = std.ArrayList(Dynamic).empty;
    errdefer result_list.deinit(alloc);
    if (args.len == 0) return Dynamic.initList(result_list);
    var min_len: usize = args[0].len();
    for (args[1..]) |arg| {
        const l = arg.len();
        if (l < min_len) min_len = l;
    }
    var i: usize = 0;
    while (i < min_len) : (i += 1) {
        const row = try alloc.alloc(Dynamic, args.len);
        defer alloc.free(row);
        for (args, 0..) |arg, col| {
            row[col] = arg.getItem(i);
        }
        const tuple = try @import("../sequence.zig").Tuple.init(alloc, row);
        try result_list.append(alloc, Dynamic{ .value = .{ .tuple_type = tuple } });
    }
    return Dynamic.initListWith(alloc, result_list);
}

pub fn builtin_format(self: Dynamic, format_spec: Dynamic) Dynamic {
    _ = format_spec;
    return self;
}

fn typeNameOf(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .dict_type => |dict| blk: {
            if (dict.get(Dynamic.initStr("__name__"))) |n| if (n.value == .str_type) break :blk n.value.str_type;
            if (dict.get(Dynamic.initStr("__type_name__"))) |n| if (n.value == .str_type) break :blk n.value.str_type;
            break :blk "dict";
        },
        .zig_obj_type => |zo| zo.vtable.class_name,
        else => "",
    };
}

pub fn builtin_issubclass(cls: Dynamic, classinfo: Dynamic) Dynamic {
    if (classinfo.value == .tuple_type) {
        for (classinfo.value.tuple_type.items) |sub| {
            if (builtin_issubclass(cls, sub).toBool()) return Dynamic.initBool(true);
        }
        return Dynamic.initBool(false);
    }
    const sub_name = typeNameOf(cls);
    const base_name = typeNameOf(classinfo);
    if (base_name.len == 0) return Dynamic.initBool(false);
    if (std.mem.eql(u8, base_name, "object")) return Dynamic.initBool(true);
    if (std.mem.eql(u8, sub_name, base_name)) return Dynamic.initBool(true);
    if (std.mem.eql(u8, base_name, "Buffer")) {
        if (std.mem.eql(u8, sub_name, "bytes") or
            std.mem.eql(u8, sub_name, "bytearray") or
            std.mem.eql(u8, sub_name, "memoryview") or
            std.mem.eql(u8, sub_name, "array") or
            std.mem.eql(u8, sub_name, "Buffer"))
        {
            return Dynamic.initBool(true);
        }
        if (cls.value == .dict_type and cls.value.dict_type.get(Dynamic.initStr("__buffer__")) != null) {
            return Dynamic.initBool(true);
        }
    }
    if (std.mem.eql(u8, base_name, "int") and std.mem.eql(u8, sub_name, "bool")) return Dynamic.initBool(true);
    if (cls.value == .dict_type) {
        if (cls.value.dict_type.get(Dynamic.initStr("__sundapy_bases__"))) |bases_val| {
            const items = switch (bases_val.value) {
                .tuple_type => |t| t.items,
                .list_type => |l| l.items.items,
                else => &[_]Dynamic{},
            };
            for (items) |b| {
                if (b.value == .str_type and std.mem.eql(u8, b.value.str_type, base_name)) return Dynamic.initBool(true);
            }
        }
    }
    if (@import("exception_group.zig").isExceptionTypeMatch(sub_name, base_name)) return Dynamic.initBool(true);
    return Dynamic.initBool(false);
}

pub fn builtin_object(alloc: std.mem.Allocator, arg: Dynamic) Dynamic {
    _ = alloc;
    _ = arg;
    return Dynamic.initStr("<object>");
}

pub fn builtin_super(alloc: std.mem.Allocator, arg: Dynamic) Dynamic {
    _ = alloc;
    return arg;
}

pub fn builtin_breakpoint(alloc: std.mem.Allocator, arg: Dynamic) Dynamic {
    _ = alloc;
    _ = arg;
    return Dynamic.initNone();
}

pub fn builtin_setattr(alloc: std.mem.Allocator, args: []const Dynamic) Dynamic {
    _ = alloc;
    if (args.len >= 3 and args[1].value == .str_type) {
        _ = args[0].setAbiAttribute(args[1].value.str_type, args[2]);
    }
    return Dynamic.initNone();
}

pub fn builtin_hasattr(alloc: std.mem.Allocator, args: []const Dynamic) Dynamic {
    _ = alloc;
    if (args.len < 2 or args[1].value != .str_type) return Dynamic.initBool(false);
    const name = args[1].value.str_type;
    if (args[0].value == .zig_obj_type) {
        const zo = args[0].value.zig_obj_type;
        return Dynamic.initBool(zo.vtable.get_attr(zo.ptr, args[0], name) != null);
    }
    if (args[0].value == .dict_type) {
        return Dynamic.initBool(args[0].value.dict_type.get(args[1]) != null);
    }
    return Dynamic.initBool(!args[0].builtin_getattr(name).isNone());
}

pub fn builtin_delattr(alloc: std.mem.Allocator, args: []const Dynamic) Dynamic {
    _ = alloc;
    if (args.len >= 2 and args[1].value == .str_type and args[0].value == .dict_type) {
        _ = args[0].value.dict_type.remove(args[1]);
    }
    return Dynamic.initNone();
}

pub fn builtin_filter(alloc: std.mem.Allocator, args: []const Dynamic) Dynamic {
    if (args.len < 2) return Dynamic.initList(alloc);
    var out = std.ArrayList(Dynamic).empty;
    var items = std.ArrayList(Dynamic).empty;
    defer items.deinit(alloc);
    @import("builtins_iter.zig").appendIterable(alloc, &items, args[1]) catch return Dynamic.initList(alloc);
    for (items.items) |it| {
        const keep = if (args[0].isNone()) it.toBool() else blk: {
            const r = args[0].builtin_call(alloc, &[_]Dynamic{it}, null) catch break :blk false;
            break :blk r.toBool();
        };
        if (keep) out.append(alloc, it) catch break;
    }
    return Dynamic.initListWith(alloc, out);
}

pub fn builtin_map(alloc: std.mem.Allocator, args: []const Dynamic) Dynamic {
    if (args.len < 2) return Dynamic.initList(alloc);
    var out = std.ArrayList(Dynamic).empty;
    var items = std.ArrayList(Dynamic).empty;
    defer items.deinit(alloc);
    @import("builtins_iter.zig").appendIterable(alloc, &items, args[1]) catch return Dynamic.initList(alloc);
    for (items.items) |it| {
        const res = args[0].builtin_call(alloc, &[_]Dynamic{it}, null) catch break;
        out.append(alloc, res) catch break;
    }
    return Dynamic.initListWith(alloc, out);
}

pub fn builtin_isinstance(self: Dynamic, class_name: []const u8) Dynamic {
    if (std.mem.eql(u8, class_name, "object")) return Dynamic.initBool(true);
    if (std.mem.eql(u8, class_name, "Buffer")) return Dynamic.initBool(buffer_mod.isBufferObject(self));
    if (std.mem.eql(u8, class_name, "ellipsis") or std.mem.eql(u8, class_name, "EllipsisType")) return Dynamic.initBool(self.value == .ellipsis_type);
    if (std.mem.eql(u8, class_name, "int")) {
        return switch (self.value) {
            .i8_type, .i16_type, .i32_type, .i64_type, .i128_type,
            .u8_type, .u16_type, .u32_type, .u64_type, .u128_type, .wide_int_type, .bool_type => Dynamic.initBool(true),
            else => Dynamic.initBool(false),
        };
    }
    if (std.mem.eql(u8, class_name, "bool")) return Dynamic.initBool(self.value == .bool_type);
    if (std.mem.eql(u8, class_name, "float")) return Dynamic.initBool(self.value == .float_type);
    if (std.mem.eql(u8, class_name, "str")) return Dynamic.initBool(self.value == .str_type or self.value == .str16_type);
    if (std.mem.eql(u8, class_name, "list")) return Dynamic.initBool(self.value == .list_type);
    if (std.mem.eql(u8, class_name, "tuple")) return Dynamic.initBool(self.value == .tuple_type);
    if (std.mem.eql(u8, class_name, "set")) return Dynamic.initBool(self.value == .set_type or self.value == .frozenset_type);
    if (std.mem.eql(u8, class_name, "bytes")) return Dynamic.initBool(self.value == .bytes_type);
    if (std.mem.eql(u8, class_name, "bytearray")) return Dynamic.initBool(self.value == .bytearray_type);
    if (std.mem.eql(u8, class_name, "range")) return Dynamic.initBool(self.value == .range_type);
    if (self.value == .zig_obj_type) {
        const zo = self.value.zig_obj_type;
        if (std.mem.eql(u8, zo.vtable.class_name, class_name)) return Dynamic.initBool(true);
        for (zo.vtable.bases) |b| {
            if (std.mem.eql(u8, b, class_name)) return Dynamic.initBool(true);
        }
        return Dynamic.initBool(false);
    }
    if (self.value == .dict_type) {
        const d = self.value.dict_type;
        if (std.mem.eql(u8, class_name, "dict")) return Dynamic.initBool(d.get(Dynamic.initStr("_is_eg")) == null and d.get(Dynamic.initStr("_exc_type")) == null);
        if (d.get(Dynamic.initStr("_exc_type")) orelse d.get(Dynamic.initStr("__type_name__"))) |tn| {
            if (tn.value == .str_type) {
                if (std.mem.eql(u8, tn.value.str_type, class_name)) return Dynamic.initBool(true);
                if (@import("exception_group.zig").isExceptionTypeMatch(tn.value.str_type, class_name)) return Dynamic.initBool(true);
            }
        }
        if (d.get(Dynamic.initStr("__sundapy_bases__"))) |bases_val| {
            const items = switch (bases_val.value) {
                .tuple_type => |t| t.items,
                .list_type => |l| l.items.items,
                else => &[_]Dynamic{},
            };
            for (items) |b| {
                if (b.value == .str_type and std.mem.eql(u8, b.value.str_type, class_name)) return Dynamic.initBool(true);
            }
        }
        return Dynamic.initBool(false);
    }
    return Dynamic.initBool(false);
}
