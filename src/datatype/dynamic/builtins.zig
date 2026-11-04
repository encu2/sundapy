const std = @import("std");
const Dynamic = @import("../dynamic.zig").Dynamic;
const ops = @import("../dynamic_ops.zig");
const sequence = @import("../sequence.zig");
const mapping = @import("../mapping.zig");

    pub fn builtin_len(self: Dynamic) Dynamic {
        switch (self.value) {
            .str_type, .bytes_type, .bytearray_type, .list_type, .tuple_type, .range_type, .set_type, .frozenset_type, .py_obj_type, .gpu_buffer_type => return Dynamic.initInt(@as(i64, @intCast(self.len()))),
            .dict_type => |d| {
                if (d.get(Dynamic.initStr("__len__"))) |lfn| {
                    if (lfn.value == .func_type_slice) {
                        const args = [_]Dynamic{self};
                        if (lfn.value.func_type_slice(std.heap.page_allocator, &args, null) catch null) |res| return res;
                    }
                }
                return Dynamic.initInt(@as(i64, @intCast(d.count())));
            },
            else => std.debug.panic("TypeError: object of type has no len()\n", .{}),
        }
    }

    pub fn builtin_type(self: Dynamic) Dynamic {
        return switch (self.value) {
            .i8_type, .i16_type, .i32_type, .i64_type, .i128_type, .i256_type, .i512_type, .i1024_type,
            .u8_type, .u16_type, .u32_type, .u64_type, .u128_type, .u256_type, .u512_type, .u1024_type => Dynamic.initStr("int"),
            .float_type => Dynamic.initStr("float"),
            .str_type, .str16_type => Dynamic.initStr("str"),
            .bool_type => Dynamic.initStr("bool"),
            .list_type => Dynamic.initStr("list"),
            .dict_type => Dynamic.initStr("dict"),
            .tuple_type => Dynamic.initStr("tuple"),
            .range_type => Dynamic.initStr("range"),
            .bytes_type, .bytearray_type => Dynamic.initStr("bytes"),
            .set_type, .frozenset_type => Dynamic.initStr("set"),
            .none_type => Dynamic.initStr("NoneType"),
            .ellipsis_type => Dynamic.initStr("ellipsis"),
            .gpu_buffer_type => Dynamic.initStr("gpu.Buffer"),
            .gpu_kernel_type => Dynamic.initStr("gpu.Kernel"),
            else => Dynamic.initStr(@tagName(self.value)),
        };
    }
    pub fn builtin_isinstance(self: Dynamic, class_name: []const u8) Dynamic {
        if (std.mem.eql(u8, class_name, "ellipsis") or std.mem.eql(u8, class_name, "EllipsisType")) return Dynamic.initBool(self.value == .ellipsis_type);
        if (std.mem.eql(u8, class_name, "int")) {
            return switch (self.value) {
                .i8_type, .i16_type, .i32_type, .i64_type, .i128_type, .i256_type, .i512_type, .i1024_type,
                .u8_type, .u16_type, .u32_type, .u64_type, .u128_type, .u256_type, .u512_type, .u1024_type, .bool_type => Dynamic.initBool(true),
                else => Dynamic.initBool(false),
            };
        }
        if (std.mem.eql(u8, class_name, "bool")) return Dynamic.initBool(self.value == .bool_type);
        if (std.mem.eql(u8, class_name, "float")) return Dynamic.initBool(self.value == .float_type);
        if (std.mem.eql(u8, class_name, "str")) return Dynamic.initBool(self.value == .str_type or self.value == .str16_type);
        if (std.mem.eql(u8, class_name, "list")) return Dynamic.initBool(self.value == .list_type);
        if (std.mem.eql(u8, class_name, "dict")) return Dynamic.initBool(self.value == .dict_type);
        if (std.mem.eql(u8, class_name, "tuple")) return Dynamic.initBool(self.value == .tuple_type);
        if (std.mem.eql(u8, class_name, "set")) return Dynamic.initBool(self.value == .set_type or self.value == .frozenset_type);
        if (std.mem.eql(u8, class_name, "bytes")) return Dynamic.initBool(self.value == .bytes_type);
        if (std.mem.eql(u8, class_name, "bytearray")) return Dynamic.initBool(self.value == .bytearray_type);
        if (std.mem.eql(u8, class_name, "range")) return Dynamic.initBool(self.value == .range_type);
        return Dynamic.initBool(false);
    }
    pub fn builtin_int(self: Dynamic) Dynamic {
        return @import("builtins_conv.zig").builtin_int(self);
    }
    pub fn builtin_float(self: Dynamic) Dynamic {
        return @import("builtins_conv.zig").builtin_float(self);
    }
    pub fn builtin_str(self: Dynamic, alloc: std.mem.Allocator) Dynamic {
        return @import("builtins_conv.zig").builtin_str(self, alloc);
    }
    pub fn builtin_bool(self: Dynamic) Dynamic {
        return @import("builtins_conv.zig").builtin_bool(self);
    }

    pub fn builtin_all(self: Dynamic) Dynamic {
        if (self.value == .list_type) {
            for (self.value.list_type.items.items) |it| {
                if (!it.toBool()) return Dynamic.initBool(false);
            }
            return Dynamic.initBool(true);
        }
        std.debug.panic("TypeError: all() arg is not iterable\n", .{});
        unreachable;
    }
    pub fn builtin_any(self: Dynamic) Dynamic {
        if (self.value == .list_type) {
            for (self.value.list_type.items.items) |it| {
                if (it.toBool()) return Dynamic.initBool(true);
            }
            return Dynamic.initBool(false);
        }
        std.debug.panic("TypeError: any() arg is not iterable\n", .{});
        unreachable;
    }
    pub fn builtin_ascii(self: Dynamic, alloc: std.mem.Allocator) Dynamic {
        return self.builtin_repr(alloc);
    }
    pub fn builtin_repr(self: Dynamic, alloc: std.mem.Allocator) Dynamic {
        switch (self.value) {
            .str_type => |s| {
                const quoted = std.fmt.allocPrint(alloc, "'{s}'", .{s}) catch unreachable;
                return Dynamic.initStr(quoted);
            },
            .dict_type => |d| {
                if (d.get(Dynamic.initStr("__repr__"))) |rfn| {
                    if (rfn.value == .func_type_slice) {
                        const args = [_]Dynamic{self};
                        if (rfn.value.func_type_slice(alloc, &args, null) catch null) |res| return res;
                    }
                }
                return self.builtin_str(alloc);
            },
            else => return self.builtin_str(alloc),
        }
    }
    pub fn builtin_bin(self: Dynamic, alloc: std.mem.Allocator) Dynamic {
        if (self.value != .i64_type) std.debug.panic("TypeError: 'b' format requires an integer\n", .{});
        const val = self.value.i64_type;
        const prefix = if (val < 0) "-0b" else "0b";
        const abs_val = @abs(val);
        const s = std.fmt.allocPrint(alloc, "{s}{b}", .{prefix, abs_val}) catch unreachable;
        return Dynamic.initStr(s);
    }
    pub fn builtin_callable(self: Dynamic) Dynamic {
        if (self.isFunction()) return Dynamic.initBool(true);
        if (self.value == .py_obj_type) {
            if (self.value.py_obj_type) |obj| {
                const sym = @import("../python_abi/symbols.zig");
                if (sym.fn_PyCallable_Check) |pcc| {
                    return Dynamic.initBool(pcc(obj) != 0);
                }
            }
        }
        if (self.value == .dict_type) {
            if (self.value.dict_type.get(Dynamic.initStr("__call__"))) |_| return Dynamic.initBool(true);
        }
        return Dynamic.initBool(false);
    }
    pub fn builtin_chr(self: Dynamic, alloc: std.mem.Allocator) Dynamic {
        if (self.value != .i64_type) std.debug.panic("TypeError: an integer is required\n", .{});
        const val = self.value.i64_type;
        if (val < 0 or val > 1114111) std.debug.panic("ValueError: chr() arg not in range(0x110000)\n", .{});
        var buf = alloc.alloc(u8, 4) catch unreachable;
        const len_bytes = std.unicode.utf8Encode(@as(u21, @intCast(val)), buf) catch unreachable;
        return Dynamic.initStr(buf[0..len_bytes]);
    }
    pub fn builtin_enumerate(self: Dynamic) Dynamic {
        const alloc = std.heap.c_allocator;
        var result_list = std.ArrayList(Dynamic).empty;
        const count = self.len();
        var i: usize = 0;
        while (i < count) : (i += 1) {
            const item = self.getItem(i);
            var pair = std.ArrayList(Dynamic).empty;
            pair.append(alloc, Dynamic.initInt(@intCast(i))) catch {};
            pair.append(alloc, item) catch {};
            result_list.append(alloc, Dynamic.initList(pair)) catch {};
        }
        return Dynamic.initList(result_list);
    }
    pub fn builtin_hash(self: Dynamic) Dynamic {
        switch (self.value) {
            .i64_type => |i| return Dynamic.initInt(i),
            .str_type => |s| {
                var h: i64 = 5381;
                for (s) |c| h = ((h << 5) +% h) +% c;
                return Dynamic.initInt(h);
            },
            else => std.debug.panic("TypeError: unhashable type\n", .{}),
        }
    }
    pub fn builtin_hex(self: Dynamic, alloc: std.mem.Allocator) Dynamic {
        if (self.value != .i64_type) std.debug.panic("TypeError: 'x' format requires an integer\n", .{});
        const val = self.value.i64_type;
        const prefix = if (val < 0) "-0x" else "0x";
        const abs_val = @abs(val);
        const s = std.fmt.allocPrint(alloc, "{s}{x}", .{prefix, abs_val}) catch unreachable;
        return Dynamic.initStr(s);
    }
    pub fn builtin_id(self: Dynamic) Dynamic {
        _ = self;
        return Dynamic.initInt(42);
    }
    pub fn builtin_oct(self: Dynamic, alloc: std.mem.Allocator) Dynamic {
        if (self.value != .i64_type) std.debug.panic("TypeError: 'o' format requires an integer\n", .{});
        const val = self.value.i64_type;
        const prefix = if (val < 0) "-0o" else "0o";
        const abs_val = @abs(val);
        const s = std.fmt.allocPrint(alloc, "{s}{o}", .{prefix, abs_val}) catch unreachable;
        return Dynamic.initStr(s);
    }
    pub fn builtin_ord(self: Dynamic) Dynamic {
        if (self.value == .str_type) {
            const s = self.value.str_type;
            if (s.len == 0) std.debug.panic("TypeError: ord() expected a character, but string of length 0 found\n", .{});
            const cp = std.unicode.utf8Decode(s) catch std.debug.panic("ValueError: ord() invalid utf8\n", .{});
            return Dynamic.initInt(@as(i64, @intCast(cp)));
        }
        std.debug.panic("TypeError: ord() expected string of length 1\n", .{});
        unreachable;
    }
    fn sortLessThan(_: void, a: Dynamic, b: Dynamic) bool {
        const a_num = switch (a.value) {
            .i8_type, .i16_type, .i32_type, .i64_type, .u8_type, .u16_type, .u32_type, .u64_type, .float_type => true,
            else => false,
        };
        const b_num = switch (b.value) {
            .i8_type, .i16_type, .i32_type, .i64_type, .u8_type, .u16_type, .u32_type, .u64_type, .float_type => true,
            else => false,
        };
        if (a_num and b_num) return a.toFloat() < b.toFloat();
        if (a.value == .str_type and b.value == .str_type) return std.mem.lessThan(u8, a.value.str_type, b.value.str_type);
        return false;
    }

    pub fn builtin_reversed(self: Dynamic) Dynamic {
        const alloc = std.heap.c_allocator;
        var result_list = std.ArrayList(Dynamic).empty;
        const length = self.len();
        var i: usize = 0;
        while (i < length) : (i += 1) {
            result_list.append(alloc, self.getItem(length - 1 - i)) catch unreachable;
        }
        return Dynamic.initList(result_list);
    }

    pub fn builtin_sorted(self: Dynamic) Dynamic {
        const alloc = std.heap.c_allocator;
        var list = std.ArrayList(Dynamic).empty;
        if (self.value == .dict_type) {
            var it = self.value.dict_type.map.iterator();
            while (it.next()) |entry| {
                list.append(alloc, entry.value_ptr.key) catch unreachable;
            }

        } else if (self.value == .set_type) {
            for (self.value.set_type.items.items) |item| {
                list.append(alloc, item) catch unreachable;
            }
        } else {
            const length = self.len();
            var i: usize = 0;
            while (i < length) : (i += 1) {
                list.append(alloc, self.getItem(i)) catch unreachable;
            }
        }
        std.mem.sort(Dynamic, list.items, {}, sortLessThan);
        return Dynamic.initList(list);
    }

    pub fn builtin_bytearray(alloc: std.mem.Allocator, arg: Dynamic) Dynamic {
        return @import("builtins_iter.zig").builtin_bytearray(alloc, arg);
    }
    pub fn builtin_bytes(alloc: std.mem.Allocator, arg: Dynamic) Dynamic {
        return @import("builtins_iter.zig").builtin_bytes(alloc, arg);
    }
    pub fn builtin_dict(alloc: std.mem.Allocator, arg: Dynamic) Dynamic {
        return @import("builtins_iter.zig").builtin_dict(alloc, arg);
    }
    pub fn builtin_frozenset(alloc: std.mem.Allocator, arg: Dynamic) Dynamic {
        return @import("builtins_iter.zig").builtin_frozenset(alloc, arg);
    }
    pub fn builtin_list(alloc: std.mem.Allocator, arg: Dynamic) Dynamic {
        return @import("builtins_iter.zig").builtin_list(alloc, arg);
    }
    pub fn builtin_set(alloc: std.mem.Allocator, arg: Dynamic) Dynamic {
        return @import("builtins_iter.zig").builtin_set(alloc, arg);
    }
    pub fn builtin_tuple(alloc: std.mem.Allocator, arg: Dynamic) Dynamic {
        return @import("builtins_iter.zig").builtin_tuple(alloc, arg);
    }
    pub fn builtin_input(alloc: std.mem.Allocator, arg: Dynamic) Dynamic {
        if (arg.value == .str_type) {
            std.debug.print("{s}", .{arg.value.str_type});
        }
        var buf: [1024]u8 = undefined;
        const stdin = std.io.getStdIn().reader();
        if (stdin.readUntilDelimiterOrEof(&buf, '\n') catch unreachable) |line| {
            const s = alloc.dupe(u8, line) catch unreachable;
            return Dynamic.initStr(s);
        }
        return Dynamic.initStr("");
    }
    pub fn builtin_complex(alloc: std.mem.Allocator, args: []const Dynamic) Dynamic {
        _ = alloc;
        var r: f64 = 0;
        var i: f64 = 0;
        if (args.len > 0 and args[0].value == .i64_type) r = @floatFromInt(args[0].value.i64_type);
        if (args.len > 0 and args[0].value == .float_type) r = args[0].value.float_type;
        if (args.len > 1 and args[1].value == .i64_type) i = @floatFromInt(args[1].value.i64_type);
        if (args.len > 1 and args[1].value == .float_type) i = args[1].value.float_type;
        return Dynamic.initComplex(std.math.Complex(f64).init(r, i));
    }
    pub fn builtin_open(alloc: std.mem.Allocator, args: []const Dynamic) Dynamic {
        if (args.len == 0) return Dynamic.initNone();
        const path = if (args[0].value == .str_type) args[0].value.str_type else "";
        const mode = if (args.len > 1 and args[1].value == .str_type) args[1].value.str_type else "r";
        
        var dict = Dynamic.initDict(alloc);
        dict.setDynamicItem(Dynamic.initStr("path"), Dynamic.initStr(path)) catch {};
        dict.setDynamicItem(Dynamic.initStr("mode"), Dynamic.initStr(mode)) catch {};
        return dict;
    }
    pub fn builtin_dir(alloc: std.mem.Allocator, args: []const Dynamic) Dynamic {
        _ = alloc; _ = args;
        std.debug.panic("NotImplementedError: dir() reflection stub\n", .{});
        unreachable;
    }
    pub fn builtin_getattr(alloc: std.mem.Allocator, args: []const Dynamic) Dynamic {
        _ = alloc;
        if (args.len < 2) return Dynamic.initNone();
        const obj = args[0];
        const attr_dyn = args[1];
        const default_val = if (args.len >= 3) args[2] else Dynamic.initNone();

        var attr_name: []const u8 = "";
        if (attr_dyn.value == .str_type) {
            attr_name = attr_dyn.value.str_type;
        } else {
            return default_val;
        }

        if (obj.value == .py_obj_type) {
            const res = obj.getAbiAttribute(attr_name);
            if (res.value != .none_type) return res;
            return default_val;
        }

        const res = obj.builtin_getattr(attr_name);
        if (res.value != .none_type) return res;
        return default_val;
    }
    pub fn builtin_setattr(alloc: std.mem.Allocator, args: []const Dynamic) Dynamic {
        _ = alloc; _ = args;
        std.debug.panic("NotImplementedError: setattr() stub\n", .{});
        unreachable;
    }
    pub fn builtin_hasattr(alloc: std.mem.Allocator, args: []const Dynamic) Dynamic {
        _ = alloc; _ = args;
        std.debug.panic("NotImplementedError: hasattr() stub\n", .{});
        unreachable;
    }
    pub fn builtin_delattr(alloc: std.mem.Allocator, args: []const Dynamic) Dynamic {
        _ = alloc; _ = args;
        std.debug.panic("NotImplementedError: delattr() stub\n", .{});
        unreachable;
    }
    pub fn builtin_filter(alloc: std.mem.Allocator, args: []const Dynamic) Dynamic {
        _ = alloc; _ = args;
        std.debug.panic("NotImplementedError: filter() stub\n", .{});
        unreachable;
    }
    pub fn builtin_map(alloc: std.mem.Allocator, args: []const Dynamic) Dynamic {
        _ = alloc; _ = args;
        std.debug.panic("NotImplementedError: map() stub\n", .{});
        unreachable;
    }
    pub fn builtin_iter(alloc: std.mem.Allocator, args: []const Dynamic) Dynamic {
        _ = alloc;
        if (args.len > 0) return args[0];
        return Dynamic.initNone();
    }
    pub fn builtin_next(alloc: std.mem.Allocator, args: []const Dynamic) Dynamic {
        _ = alloc;
        if (args.len > 0) {
            var it = args[0];
            if (it.value == .list_type) {
                if (it.value.list_type.items.items.len > 0) {
                    return it.value.list_type.items.orderedRemove(0);
                }
                if (args.len > 1) return args[1];
                std.debug.panic("StopIteration\n", .{});
            }
        }
        if (args.len > 1) return args[1];
        return Dynamic.initNone();
    }

