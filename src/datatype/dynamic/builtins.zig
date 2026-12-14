const std = @import("std");
const Dynamic = @import("../dynamic.zig").Dynamic;
const ops = @import("../dynamic_ops.zig");
const sequence = @import("../sequence.zig");
const mapping = @import("../mapping.zig");
const arena = @import("../arena.zig");

    pub fn builtin_len(self: Dynamic) Dynamic {
        switch (self.value) {
            .str_type, .bytes_type, .bytearray_type, .list_type, .tuple_type, .range_type, .set_type, .frozenset_type, .py_obj_type, .gpu_buffer_type, .zig_obj_type => return Dynamic.initInt(@as(i64, @intCast(self.len()))),
            .dict_type => |d| {
                if (d.get(Dynamic.initStr("__len__"))) |lfn| {
                    if (lfn.value == .func_type_slice) {
                        const args = [_]Dynamic{self};
                        if (lfn.value.func_type_slice(arena.alloc, &args, null) catch null) |res| return res;
                    }
                }
                return Dynamic.initInt(@as(i64, @intCast(d.count())));
            },
            else => std.debug.panic("TypeError: object of type has no len()\n", .{}),
        }
    }

    pub fn builtin_type(self: Dynamic) Dynamic {
        return switch (self.value) {
            .i8_type, .i16_type, .i32_type, .i64_type, .i128_type,
            .u8_type, .u16_type, .u32_type, .u64_type, .u128_type, .wide_int_type => Dynamic.initStr("int"),
            .float_type => Dynamic.initStr("float"),
            .str_type, .str16_type => Dynamic.initStr("str"),
            .bool_type => Dynamic.initStr("bool"),
            .list_type => Dynamic.initStr("list"),
            .dict_type => |d| blk: {
                if (d.get(Dynamic.initStr("__type_name__")) orelse d.get(Dynamic.initStr("_exc_type"))) |tn| {
                    if (tn.value == .str_type) break :blk tn;
                }
                break :blk Dynamic.initStr("dict");
            },
            .tuple_type => Dynamic.initStr("tuple"),
            .range_type => Dynamic.initStr("range"),
            .bytes_type, .bytearray_type => Dynamic.initStr("bytes"),
            .set_type, .frozenset_type => Dynamic.initStr("set"),
            .none_type => Dynamic.initStr("NoneType"),
            .ellipsis_type => Dynamic.initStr("ellipsis"),
            .gpu_buffer_type => Dynamic.initStr("gpu.Buffer"),
            .gpu_kernel_type => Dynamic.initStr("gpu.Kernel"),
            .zig_obj_type => |zo| Dynamic.initStr(zo.vtable.class_name),
            else => Dynamic.initStr(@tagName(self.value)),
        };
    }
    pub const builtin_isinstance = @import("builtins_extra.zig").builtin_isinstance;
    pub fn builtin_int(self: Dynamic) Dynamic {
        return @import("builtins_conv.zig").builtin_int(self);
    }
    pub fn builtin_float(self: Dynamic) Dynamic {
        return @import("builtins_conv.zig").builtin_float(self);
    }
    pub fn tryBuiltinStr(self: Dynamic, alloc: std.mem.Allocator) !Dynamic {
        return @import("builtins_conv.zig").tryBuiltinStr(self, alloc);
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
    pub fn tryBuiltinAscii(self: Dynamic, alloc: std.mem.Allocator) !Dynamic {
        return tryBuiltinRepr(self, alloc);
    }
    pub fn builtin_ascii(self: Dynamic, alloc: std.mem.Allocator) Dynamic {
        return self.builtin_repr(alloc);
    }
    pub fn tryBuiltinRepr(self: Dynamic, alloc: std.mem.Allocator) !Dynamic {
        switch (self.value) {
            .str_type => |s| return Dynamic.initStr(try std.fmt.allocPrint(alloc, "'{s}'", .{s})),
            .zig_obj_type => |zo| {
                if ((zo.vtable.unary_op(zo.ptr, .repr) catch null) orelse (zo.vtable.unary_op(zo.ptr, .str) catch null)) |res| {
                    return res;
                }
                return Dynamic.initStr(try std.fmt.allocPrint(alloc, "<{s} object>", .{zo.vtable.class_name}));
            },
            .dict_type => |d| {
                if (d.get(Dynamic.initStr("__repr__"))) |rfn| {
                    if (rfn.value == .func_type_slice) {
                        const args = [_]Dynamic{self};
                        if (rfn.value.func_type_slice(alloc, &args, null)) |res| return res else |err| if (err == error.OutOfMemory) return err;
                    }
                }
                return self.tryBuiltinStr(alloc);
            },
            else => return self.tryBuiltinStr(alloc),
        }
    }
    pub fn builtin_repr(self: Dynamic, alloc: std.mem.Allocator) Dynamic {
        return tryBuiltinRepr(self, alloc) catch Dynamic.initStr("");
    }
    pub fn tryBuiltinBin(self: Dynamic, alloc: std.mem.Allocator) !Dynamic {
        const val = @import("../numeric/int.zig").asWideInt(self) orelse return error.TypeError;
        const prefix = if (val < 0) "-0b" else "0b";
        return Dynamic.initStr(try std.fmt.allocPrint(alloc, "{s}{b}", .{ prefix, @abs(val) }));
    }
    pub fn builtin_bin(self: Dynamic, alloc: std.mem.Allocator) Dynamic {
        return tryBuiltinBin(self, alloc) catch |err| {
            if (err == error.TypeError) std.debug.panic("TypeError: 'b' format requires an integer\n", .{});
            return Dynamic.initStr("");
        };
    }
    pub fn builtin_callable(self: Dynamic) Dynamic {
        if (self.isFunction()) return Dynamic.initBool(true);
        if (self.value == .zig_obj_type) {
            return Dynamic.initBool(self.value.zig_obj_type.vtable.call_fn != null);
        }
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
    pub fn tryBuiltinChr(self: Dynamic, alloc: std.mem.Allocator) !Dynamic {
        if (self.value != .i64_type) return error.TypeError;
        const val = self.value.i64_type;
        if (val < 0 or val > 1114111) return error.ValueError;
        const buf = try alloc.alloc(u8, 4);
        const len_bytes = std.unicode.utf8Encode(@as(u21, @intCast(val)), buf) catch return error.ValueError;
        return Dynamic.initStr(buf[0..len_bytes]);
    }
    pub fn builtin_chr(self: Dynamic, alloc: std.mem.Allocator) Dynamic {
        return tryBuiltinChr(self, alloc) catch |err| switch (err) {
            error.TypeError => std.debug.panic("TypeError: an integer is required\n", .{}),
            error.ValueError => std.debug.panic("ValueError: chr() arg not in range(0x110000)\n", .{}),
            else => Dynamic.initStr(""),
        };
    }
    pub fn builtin_enumerate(self: Dynamic) !Dynamic {
        const alloc = arena.alloc;
        var result_list = std.ArrayList(Dynamic).empty;
        errdefer result_list.deinit(alloc);
        const count = self.len();
        var i: usize = 0;
        while (i < count) : (i += 1) {
            const item = self.getItem(i);
            var pair = std.ArrayList(Dynamic).empty;
            errdefer pair.deinit(alloc);
            try pair.append(alloc, Dynamic.initInt(@intCast(i)));
            try pair.append(alloc, item);
            try result_list.append(alloc, Dynamic.initListWith(alloc, pair));
        }
        return Dynamic.initListWith(alloc, result_list);
    }
    pub fn builtin_hash(self: Dynamic) Dynamic {
        switch (self.value) {
            .i64_type => |i| return Dynamic.initInt(i),
            .str_type => |s| {
                var h: i64 = 5381;
                for (s) |c| h = ((h << 5) +% h) +% c;
                return Dynamic.initInt(h);
            },
            else => {
                if (@import("../numeric/int.zig").asWideInt(self)) |w| {
                    return Dynamic.initInt(std.math.cast(i64, w) orelse @truncate(w));
                }
                std.debug.panic("TypeError: unhashable type\n", .{});
            },
        }
    }
    pub fn tryBuiltinHex(self: Dynamic, alloc: std.mem.Allocator) !Dynamic {
        const val = @import("../numeric/int.zig").asWideInt(self) orelse return error.TypeError;
        const prefix = if (val < 0) "-0x" else "0x";
        return Dynamic.initStr(try std.fmt.allocPrint(alloc, "{s}{x}", .{ prefix, @abs(val) }));
    }
    pub fn builtin_hex(self: Dynamic, alloc: std.mem.Allocator) Dynamic {
        return tryBuiltinHex(self, alloc) catch |err| {
            if (err == error.TypeError) std.debug.panic("TypeError: 'x' format requires an integer\n", .{});
            return Dynamic.initStr("");
        };
    }
    pub fn builtin_id(self: Dynamic) Dynamic {
        _ = self;
        return Dynamic.initInt(42);
    }
    pub fn tryBuiltinOct(self: Dynamic, alloc: std.mem.Allocator) !Dynamic {
        const val = @import("../numeric/int.zig").asWideInt(self) orelse return error.TypeError;
        const prefix = if (val < 0) "-0o" else "0o";
        return Dynamic.initStr(try std.fmt.allocPrint(alloc, "{s}{o}", .{ prefix, @abs(val) }));
    }
    pub fn builtin_oct(self: Dynamic, alloc: std.mem.Allocator) Dynamic {
        return tryBuiltinOct(self, alloc) catch |err| {
            if (err == error.TypeError) std.debug.panic("TypeError: 'o' format requires an integer\n", .{});
            return Dynamic.initStr("");
        };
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
        if (a.value == .i64_type and b.value == .i64_type) return a.value.i64_type < b.value.i64_type;
        if (a.value == .u64_type and b.value == .u64_type) return a.value.u64_type < b.value.u64_type;
        const a_num = switch (a.value) {
            .i8_type, .i16_type, .i32_type, .i64_type, .i128_type, .u8_type, .u16_type, .u32_type, .u64_type, .u128_type, .wide_int_type, .bool_type, .float_type => true,
            else => false,
        };
        const b_num = switch (b.value) {
            .i8_type, .i16_type, .i32_type, .i64_type, .i128_type, .u8_type, .u16_type, .u32_type, .u64_type, .u128_type, .wide_int_type, .bool_type, .float_type => true,
            else => false,
        };
        if (a_num and b_num) return a.lt(b).toBool();
        if (a.value == .str_type and b.value == .str_type) return std.mem.lessThan(u8, a.value.str_type, b.value.str_type);
        return false;
    }

    pub fn builtin_reversed(self: Dynamic) !Dynamic {
        const alloc = arena.alloc;
        var result_list = std.ArrayList(Dynamic).empty;
        errdefer result_list.deinit(alloc);
        const length = self.len();
        var i: usize = 0;
        while (i < length) : (i += 1) {
            try result_list.append(alloc, self.getItem(length - 1 - i));
        }
        return Dynamic.initListWith(alloc, result_list);
    }

    pub fn builtin_sorted(self: Dynamic) !Dynamic {
        const alloc = arena.alloc;
        var list = std.ArrayList(Dynamic).empty;
        errdefer list.deinit(alloc);
        if (self.value == .dict_type) {
            self.value.dict_type.lock();
            defer self.value.dict_type.unlock();
            var it = self.value.dict_type.map.iterator();
            while (it.next()) |entry| {
                try list.append(alloc, entry.value_ptr.key);
            }
        } else if (self.value == .set_type) {
            for (self.value.set_type.items.items) |item| {
                try list.append(alloc, item);
            }
        } else {
            const length = self.len();
            var i: usize = 0;
            while (i < length) : (i += 1) {
                try list.append(alloc, self.getItem(i));
            }
        }
        std.mem.sort(Dynamic, list.items, {}, sortLessThan);
        return Dynamic.initListWith(alloc, list);
    }

    pub fn builtin_bytearray(alloc: std.mem.Allocator, arg: Dynamic) Dynamic {
        return @import("builtins_iter.zig").builtin_bytearray(alloc, arg);
    }
    pub fn builtin_bytes(alloc: std.mem.Allocator, arg: Dynamic) Dynamic {
        return @import("builtins_iter.zig").builtin_bytes(alloc, arg);
    }
    pub fn builtin_dict(alloc: std.mem.Allocator, arg: Dynamic) !Dynamic {
        return @import("builtins_iter.zig").builtin_dict(alloc, arg);
    }
    pub fn builtin_frozenset(alloc: std.mem.Allocator, arg: Dynamic) Dynamic {
        return @import("builtins_iter.zig").builtin_frozenset(alloc, arg);
    }
    pub fn builtin_list(alloc: std.mem.Allocator, arg: Dynamic) !Dynamic {
        return @import("builtins_iter.zig").builtin_list(alloc, arg);
    }
    pub fn builtin_set(alloc: std.mem.Allocator, arg: Dynamic) !Dynamic {
        return @import("builtins_iter.zig").builtin_set(alloc, arg);
    }
    pub fn builtin_tuple(alloc: std.mem.Allocator, arg: Dynamic) !Dynamic {
        return @import("builtins_iter.zig").builtin_tuple(alloc, arg);
    }
    pub fn builtin_input(alloc: std.mem.Allocator, arg: Dynamic) Dynamic {
        const print_mod = @import("print.zig");
        if (arg.value == .str_type) {
            print_mod.writeStdout(arg.value.str_type);
        }
        print_mod.flushStdout();
        const max_input_bytes: usize = 16 * 1024 * 1024;
        var line: std.ArrayList(u8) = .empty;
        var byte: [1]u8 = undefined;
        var got_any = false;
        while (line.items.len < max_input_bytes) {
            const n = std.posix.read(0, &byte) catch break;
            if (n == 0) break;
            got_any = true;
            if (byte[0] == '\n') break;
            line.append(alloc, byte[0]) catch break;
        }
        if (!got_any) return Dynamic.initStr("");
        if (line.items.len > 0 and line.items[line.items.len - 1] == '\r') line.items.len -= 1;
        return Dynamic.initStr(line.toOwnedSlice(alloc) catch "");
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
        return @import("file_io.zig").builtin_open(alloc, args);
    }
    pub fn builtin_dir(alloc: std.mem.Allocator, args: []const Dynamic) Dynamic {
        var list = std.ArrayList(Dynamic).empty;
        if (args.len > 0 and args[0].value == .dict_type) {
            args[0].value.dict_type.lock();
            defer args[0].value.dict_type.unlock();
            var it = args[0].value.dict_type.map.iterator();
            while (it.next()) |e| {
                list.append(alloc, e.value_ptr.key) catch break;
            }
        }
        return Dynamic.initListWith(alloc, list);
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
    pub const builtin_setattr = @import("builtins_extra.zig").builtin_setattr;
    pub const builtin_hasattr = @import("builtins_extra.zig").builtin_hasattr;
    pub const builtin_delattr = @import("builtins_extra.zig").builtin_delattr;
    pub const builtin_filter = @import("builtins_extra.zig").builtin_filter;
    pub const builtin_map = @import("builtins_extra.zig").builtin_map;
    pub fn builtin_iter(alloc: std.mem.Allocator, args: []const Dynamic) Dynamic {
        return @import("pep_objects.zig").builtin_iter(alloc, args);
    }
    pub fn builtin_next(alloc: std.mem.Allocator, args: []const Dynamic) Dynamic {
        return @import("pep_objects.zig").builtin_next_try(alloc, args) catch |err| {
            if (err == error.StopIteration) std.debug.panic("StopIteration\n", .{});
            std.debug.panic("TypeError: next() failed ({s})\n", .{@errorName(err)});
        };
    }

