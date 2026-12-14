const std = @import("std");
const dynamic = @import("dynamic.zig");
const Dynamic = dynamic.Dynamic;
const DynType = dynamic.DynType;

pub fn builtin_getattr(self: Dynamic, attr_name: []const u8) Dynamic {
    return self.getAbiAttribute(attr_name);
}

pub fn getAbiAttribute(self: Dynamic, attr: []const u8) Dynamic {
    if (self.value == .zig_obj_type) {
        const zo = self.value.zig_obj_type;
        if (zo.vtable.get_attr(zo.ptr, self, attr)) |v| return v;
        std.debug.panic("AttributeError: '{s}' object has no attribute '{s}'\n", .{ zo.vtable.class_name, attr });
    }
    if (self.value == .py_obj_type) {
        if (self.value.py_obj_type) |obj| {
            const sundapyBridge = @import("python_abi.zig").sundapyBridge;
            return sundapyBridge.getAttribute(obj, attr) catch Dynamic{ .value = .{ .none_type = {} } };
        }
    } else if (self.value == .task_type and self.value.task_type != null) {
        const resolved = self.awaitResult();
        if (resolved.value != .task_type) {
            return resolved.getAbiAttribute(attr);
        }
    } else if (self.value == .list_type or self.value == .range_type) {
        if (std.mem.eql(u8, attr, "__iter__") or std.mem.eql(u8, attr, "__aiter__")) {
            return self;
        }
    } else if (self.value == .str_type) {
        if (@import("dynamic/str_bytes_dispatch.zig").getAttr(self.value.str_type, false, attr)) |v| return v;
    } else if (self.value == .bytes_type) {
        if (@import("dynamic/str_bytes_dispatch.zig").getAttr(self.value.bytes_type, true, attr)) |v| return v;
    } else if (self.value == .dict_type) {
        return @import("dynamic_dispatch_dict.zig").dictGetAbiAttribute(self, attr);
    } else if (self.value == .float_type) {
        if (std.mem.eql(u8, attr, "real")) return self;
        if (std.mem.eql(u8, attr, "imag")) return Dynamic.initFloat(0.0);
    } else if (self.value == .i64_type) {
        if (std.mem.eql(u8, attr, "real")) return self;
        if (std.mem.eql(u8, attr, "imag")) return Dynamic.initInt(0);
    } else if (self.value == .gpu_buffer_type) {
        return @import("gpu_types.zig").bufferGetAttribute(self.value.gpu_buffer_type, attr);
    } else if (self.value == .ffi_obj_type) {
        return @import("ffi_dispatch.zig").ffiGetAttribute(self.value.ffi_obj_type, attr);
    }
    return Dynamic{ .value = .{ .none_type = {} } };
}

pub fn setAbiAttribute(self: Dynamic, attr: []const u8, val: Dynamic) bool {
    if (self.value == .ffi_obj_type) {
        return @import("ffi_dispatch.zig").ffiSetAttribute(self.value.ffi_obj_type, attr, val);
    } else if (self.value == .gpu_buffer_type) {
        const buf: *@import("gpu_types.zig").GpuBuffer = @ptrCast(@alignCast(self.value.gpu_buffer_type));
        return @import("gpu_types.zig").setBufferAttribute(buf, attr, val);
    } else if (self.value == .zig_obj_type) {
        const zo = self.value.zig_obj_type;
        return zo.vtable.set_attr(zo.ptr, attr, val) catch return false;
    } else if (self.value == .py_obj_type) {
        if (self.value.py_obj_type) |obj| {
            @import("python_abi.zig").sundapyBridge.setAttribute(obj, attr, val) catch return false;
            return true;
        }
    } else if (self.value == .dict_type) {
        _ = self.setSubscript(Dynamic.initStr(attr), val);
        return true;
    }
    return false;
}

pub fn builtin_call(self: Dynamic, alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    if (self.value == .py_obj_type) {
        if (self.value.py_obj_type) |obj| {
            const sundapyBridge = @import("python_abi.zig").sundapyBridge;
            return sundapyBridge.callObject(obj, alloc, args, kwargs);
        }
    } else if (self.value == .task_type and self.value.task_type != null) {
        const resolved = self.awaitResult();
        if (resolved.value != .task_type) {
            return resolved.builtin_call(alloc, args, kwargs);
        }
    } else if (self.value == .list_type or self.value == .range_type) {
        return self;
    } else if (self.value == .gpu_buffer_type) {
        const buf: *@import("gpu_types.zig").GpuBuffer = @ptrCast(@alignCast(self.value.gpu_buffer_type));
        return buf.callMethod(alloc, args);
    } else if (self.value == .ffi_obj_type) {
        return @import("ffi_dispatch.zig").ffiCall(self.value.ffi_obj_type, alloc, args, kwargs);
    } else if (self.value == .dict_type) {
        return @import("dynamic_dispatch_dict.zig").dictBuiltinCall(self, alloc, args, kwargs);
    } else if (self.value == .func_type_0) {
        return self.value.func_type_0();
    } else if (self.value == .func_type_1) {
        var a0 = if (args.len > 0) args[0] else Dynamic.initNone();
        if (a0.value == .none_type and kwargs != null and kwargs.?.value == .dict_type) {
            const kw = kwargs.?.value.dict_type;
            kw.lock();
            defer kw.unlock();
            var it = kw.map.iterator();
            if (it.next()) |entry| { a0 = entry.value_ptr.value; }
        }
        return self.value.func_type_1(a0);
    } else if (self.value == .func_type_2) {
        var a0 = if (args.len > 0) args[0] else Dynamic.initNone();
        var a1 = if (args.len > 1) args[1] else Dynamic.initNone();
        if (kwargs != null and kwargs.?.value == .dict_type) {
            const kw = kwargs.?.value.dict_type;
            kw.lock();
            defer kw.unlock();
            var it = kw.map.iterator();
            if (a0.value == .none_type) { if (it.next()) |entry| { a0 = entry.value_ptr.value; } }
            if (a1.value == .none_type) { if (it.next()) |entry| { a1 = entry.value_ptr.value; } }
        }
        return self.value.func_type_2(a0, a1);
    } else if (self.value == .func_type_3) {
        var a0 = if (args.len > 0) args[0] else Dynamic.initNone();
        var a1 = if (args.len > 1) args[1] else Dynamic.initNone();
        var a2 = if (args.len > 2) args[2] else Dynamic.initNone();
        if (kwargs != null and kwargs.?.value == .dict_type) {
            const kw = kwargs.?.value.dict_type;
            kw.lock();
            defer kw.unlock();
            const has_index = kw.getNoLock(Dynamic.initStr("index")) != null;
            if (kw.getNoLock(Dynamic.initStr("index"))) |v| { a0 = v; }
            if (kw.getNoLock(Dynamic.initStr("start"))) |v| {
                if (a0.value == .none_type and !has_index) a0 = v else a1 = v;
            }
            if (kw.getNoLock(Dynamic.initStr("distance"))) |v| { a2 = v; }
            if (kw.getNoLock(Dynamic.initStr("stop"))) |v| { a1 = v; }
            if (kw.getNoLock(Dynamic.initStr("step"))) |v| { a2 = v; }
            var it = kw.map.iterator();
            if (a0.value == .none_type) { if (it.next()) |entry| { a0 = entry.value_ptr.value; } }
            if (a1.value == .none_type) { if (it.next()) |entry| { a1 = entry.value_ptr.value; } }
            if (a2.value == .none_type) { if (it.next()) |entry| { a2 = entry.value_ptr.value; } }
        }
        return self.value.func_type_3(a0, a1, a2);
    } else if (self.value == .func_type_4) {
        var a0 = if (args.len > 0) args[0] else Dynamic.initNone();
        var a1 = if (args.len > 1) args[1] else Dynamic.initNone();
        var a2 = if (args.len > 2) args[2] else Dynamic.initNone();
        var a3 = if (args.len > 3) args[3] else Dynamic.initNone();
        if (kwargs != null and kwargs.?.value == .dict_type) {
            const kw = kwargs.?.value.dict_type;
            kw.lock();
            defer kw.unlock();
            var it = kw.map.iterator();
            if (a0.value == .none_type) { if (it.next()) |entry| { a0 = entry.value_ptr.value; } }
            if (a1.value == .none_type) { if (it.next()) |entry| { a1 = entry.value_ptr.value; } }
            if (a2.value == .none_type) { if (it.next()) |entry| { a2 = entry.value_ptr.value; } }
            if (a3.value == .none_type) { if (it.next()) |entry| { a3 = entry.value_ptr.value; } }
        }
        return self.value.func_type_4(a0, a1, a2, a3);

    } else if (self.value == .func_type_slice) {
        return self.value.func_type_slice(alloc, args, kwargs);
    } else if (self.value == .zig_obj_type) {
        const zo = self.value.zig_obj_type;
        if (zo.vtable.call_fn) |cfn| return cfn(zo.ptr, alloc, args, kwargs);
        return error.TypeError;
    } else if (self.value == .gpu_kernel_type) {
        const bound: *const @import("gpu_types.zig").BoundKernel = @ptrCast(@alignCast(self.value.gpu_kernel_type));
        var mut_bound = bound.*;
        return mut_bound.call(alloc, args);
    } else if (self.value == .str_type) {
        const s = self.value.str_type;
        if (std.mem.eql(u8, s, "int")) {
            if (args.len == 0) return Dynamic.initInt(0);
            return args[0].builtin_int();
        } else if (std.mem.eql(u8, s, "str")) {
            if (args.len == 0) return Dynamic.initStr("");
            return args[0].builtin_str(alloc);
        } else if (std.mem.eql(u8, s, "float")) {
            if (args.len == 0) return Dynamic.initFloat(0.0);
            return args[0].builtin_float();
        } else if (std.mem.eql(u8, s, "list")) {
            return @import("dynamic/builtins.zig").builtin_list(alloc, if (args.len > 0) args[0] else Dynamic.initNone());
        } else if (std.mem.eql(u8, s, "dict")) {
            return @import("dynamic/builtins.zig").builtin_dict(alloc, if (args.len > 0) args[0] else Dynamic.initNone());
        } else if (std.mem.eql(u8, s, "bool")) {
            if (args.len == 0) return Dynamic.initBool(false);
            return args[0].builtin_bool();
        }
    }
    return error.TypeErrorNotCallable;
}

pub fn toDynamicFunc(f: anytype) Dynamic {
    const T = @TypeOf(f);
    const info = @typeInfo(T);
    if (info == .@"fn") {
        const fn_info = info.@"fn";
        const all_dyn = comptime blk: {
            if (fn_info.param_types.len > 4 or fn_info.is_generic) break :blk false;
            for (fn_info.param_types) |pt| {
                if (pt != Dynamic) break :blk false;
            }
            break :blk true;
        };
        if (all_dyn) {
            return switch (fn_info.param_types.len) {
                0 => Dynamic{ .value = .{ .func_type_0 = struct {
                    fn call() anyerror!Dynamic {
                        const r = f();
                        return if (@typeInfo(@TypeOf(r)) == .error_union) Dynamic.fromAny(try r) else Dynamic.fromAny(r);
                    }
                }.call } },
                1 => Dynamic{ .value = .{ .func_type_1 = struct {
                    fn call(a0: Dynamic) anyerror!Dynamic {
                        const r = f(a0);
                        return if (@typeInfo(@TypeOf(r)) == .error_union) Dynamic.fromAny(try r) else Dynamic.fromAny(r);
                    }
                }.call } },
                2 => Dynamic{ .value = .{ .func_type_2 = struct {
                    fn call(a0: Dynamic, a1: Dynamic) anyerror!Dynamic {
                        const r = f(a0, a1);
                        return if (@typeInfo(@TypeOf(r)) == .error_union) Dynamic.fromAny(try r) else Dynamic.fromAny(r);
                    }
                }.call } },
                3 => Dynamic{ .value = .{ .func_type_3 = struct {
                    fn call(a0: Dynamic, a1: Dynamic, a2: Dynamic) anyerror!Dynamic {
                        const r = f(a0, a1, a2);
                        return if (@typeInfo(@TypeOf(r)) == .error_union) Dynamic.fromAny(try r) else Dynamic.fromAny(r);
                    }
                }.call } },
                4 => Dynamic{ .value = .{ .func_type_4 = struct {
                    fn call(a0: Dynamic, a1: Dynamic, a2: Dynamic, a3: Dynamic) anyerror!Dynamic {
                        const r = f(a0, a1, a2, a3);
                        return if (@typeInfo(@TypeOf(r)) == .error_union) Dynamic.fromAny(try r) else Dynamic.fromAny(r);
                    }
                }.call } },
                else => unreachable,
            };
        }
        return Dynamic{ .value = .{ .func_type_slice = struct {
            fn call(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
                const zig_obj = @import("dynamic/zig_obj.zig");
                var cargs: std.meta.ArgsTuple(T) = undefined;
                inline for (0..fn_info.param_types.len) |pi| {
                    const P = fn_info.param_types[pi] orelse Dynamic;
                    const a = if (pi < args.len) args[pi] else Dynamic.initNone();
                    cargs[pi] = try zig_obj.unboxArg(P, a);
                }
                const r = @call(.auto, f, cargs);
                const val = if (@typeInfo(@TypeOf(r)) == .error_union) try r else r;
                if (@TypeOf(val) == void) return Dynamic.initNone();
                return Dynamic.fromAny(val);
            }
        }.call } };
    }
    const fn_info = switch (info) {
        .pointer => |p| switch (@typeInfo(p.child)) {
            .@"fn" => |f_child| f_child,
            else => @compileError("toDynamicFunc requires a function"),
        },
        else => @compileError("toDynamicFunc requires a function"),
    };
    return switch (fn_info.param_types.len) {
        0 => Dynamic{ .value = .{ .func_type_0 = f } },
        1 => Dynamic{ .value = .{ .func_type_1 = f } },
        2 => Dynamic{ .value = .{ .func_type_2 = f } },
        3 => Dynamic{ .value = .{ .func_type_3 = f } },
        4 => Dynamic{ .value = .{ .func_type_4 = f } },
        else => @compileError("Unsupported function arity for toDynamicFunc"),
    };
}

