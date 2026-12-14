const std = @import("std");
const Dynamic = @import("dynamic.zig").Dynamic;
const types = @import("ffi_types.zig");
const dynlib = @import("ffi_dynlib.zig");
const raw_mem = @import("ffi_raw_mem.zig");

pub const BoundFunction = struct {
    fn_ptr: *anyopaque,
    name: []const u8,
    restype: u8,
    argtypes: []const u8,

    inline fn intToUsize(v: i64) usize {
        return @truncate(@as(u64, @bitCast(v)));
    }

    pub fn call(self: *const BoundFunction, allocator: std.mem.Allocator, args: []const Dynamic) anyerror!Dynamic {
        if (args.len != self.argtypes.len) {
            return error.InvalidArgumentCount;
        }

        var has_float_arg = false;
        for (self.argtypes) |tid| {
            if (tid == types.TYPE_F32 or tid == types.TYPE_F64) {
                has_float_arg = true;
                break;
            }
        }

        if (has_float_arg) {
            return self.callWithFloats(args);
        }
        if (args.len > 6) return error.TooManyArguments;

        // Standard integer / pointer registers
        var uargs: [6]usize = @splat(0);
        for (args, 0..) |arg, idx| {
            const tid = self.argtypes[idx];
            switch (tid) {
                types.TYPE_I8, types.TYPE_I16, types.TYPE_I32, types.TYPE_I64,
                types.TYPE_U8, types.TYPE_U16, types.TYPE_U32, types.TYPE_U64,
                types.TYPE_PTR => {
                    uargs[idx] = intToUsize(arg.asInt());
                },
                types.TYPE_BOOL => {
                    uargs[idx] = if (arg.toBool()) 1 else 0;
                },
                types.TYPE_C_STR => {
                    switch (arg.value) {
                        .str_type => |s| {
                            if (std.mem.indexOfScalar(u8, s, 0) != null) return error.InvalidCString;
                            const c_str = try raw_mem.makeCString(allocator, s);
                            uargs[idx] = @intFromPtr(c_str);
                        },
                        .bytes_type => |b| {
                            if (std.mem.indexOfScalar(u8, b, 0) != null) return error.InvalidCString;
                            const c_str = try raw_mem.makeCString(allocator, b);
                            uargs[idx] = @intFromPtr(c_str);
                        },
                        .none_type => uargs[idx] = 0,
                        else => uargs[idx] = intToUsize(arg.asInt()),
                    }
                },
                else => {
                    uargs[idx] = intToUsize(arg.asInt());
                },
            }
        }

        return self.dispatchIntRegisters(args.len, &uargs);
    }

    fn invokeWithIntArgs(comptime R: type, fn_ptr: *anyopaque, argc: usize, uargs: *const [6]usize) !R {
        return switch (argc) {
            0 => @as(*const fn () callconv(.c) R, @ptrCast(@alignCast(fn_ptr)))(),
            1 => @as(*const fn (usize) callconv(.c) R, @ptrCast(@alignCast(fn_ptr)))(uargs[0]),
            2 => @as(*const fn (usize, usize) callconv(.c) R, @ptrCast(@alignCast(fn_ptr)))(uargs[0], uargs[1]),
            3 => @as(*const fn (usize, usize, usize) callconv(.c) R, @ptrCast(@alignCast(fn_ptr)))(uargs[0], uargs[1], uargs[2]),
            4 => @as(*const fn (usize, usize, usize, usize) callconv(.c) R, @ptrCast(@alignCast(fn_ptr)))(uargs[0], uargs[1], uargs[2], uargs[3]),
            5 => @as(*const fn (usize, usize, usize, usize, usize) callconv(.c) R, @ptrCast(@alignCast(fn_ptr)))(uargs[0], uargs[1], uargs[2], uargs[3], uargs[4]),
            6 => @as(*const fn (usize, usize, usize, usize, usize, usize) callconv(.c) R, @ptrCast(@alignCast(fn_ptr)))(uargs[0], uargs[1], uargs[2], uargs[3], uargs[4], uargs[5]),
            else => error.TooManyArguments,
        };
    }

    fn dispatchIntRegisters(self: *const BoundFunction, argc: usize, uargs: *const [6]usize) anyerror!Dynamic {
        return switch (self.restype) {
            types.TYPE_VOID => {
                try invokeWithIntArgs(void, self.fn_ptr, argc, uargs);
                return Dynamic.initNone();
            },
            types.TYPE_F32 => Dynamic.initFloat(@floatCast(try invokeWithIntArgs(f32, self.fn_ptr, argc, uargs))),
            types.TYPE_F64 => Dynamic.initFloat(try invokeWithIntArgs(f64, self.fn_ptr, argc, uargs)),
            types.TYPE_BOOL => Dynamic.initBool((try invokeWithIntArgs(c_int, self.fn_ptr, argc, uargs)) != 0),
            types.TYPE_I8, types.TYPE_I16, types.TYPE_I32 => Dynamic.initInt(try invokeWithIntArgs(i32, self.fn_ptr, argc, uargs)),
            types.TYPE_U8, types.TYPE_U16, types.TYPE_U32 => Dynamic.initInt(try invokeWithIntArgs(u32, self.fn_ptr, argc, uargs)),
            types.TYPE_C_STR => blk: {
                const raw_addr = try invokeWithIntArgs(usize, self.fn_ptr, argc, uargs);
                if (raw_addr == 0) break :blk Dynamic.initNone();
                const p: [*:0]const u8 = @ptrFromInt(raw_addr);
                break :blk Dynamic.initStr(std.mem.span(p));
            },
            types.TYPE_PTR => Dynamic.initInt(@intCast(try invokeWithIntArgs(usize, self.fn_ptr, argc, uargs))),
            types.TYPE_U64 => Dynamic.initInt(@bitCast(try invokeWithIntArgs(u64, self.fn_ptr, argc, uargs))),
            else => Dynamic.initInt(try invokeWithIntArgs(i64, self.fn_ptr, argc, uargs)),
        };
    }

    fn callWithFloats(self: *const BoundFunction, args: []const Dynamic) anyerror!Dynamic {
        if (args.len == 1) {
            const f0 = args[0].asFloat();
            if (self.restype == types.TYPE_F64) {
                const f: *const fn (f64) callconv(.c) f64 = @ptrCast(@alignCast(self.fn_ptr));
                return Dynamic.initFloat(f(f0));
            } else if (self.restype == types.TYPE_F32) {
                const f: *const fn (f32) callconv(.c) f32 = @ptrCast(@alignCast(self.fn_ptr));
                return Dynamic.initFloat(@floatCast(f(@floatCast(f0))));
            } else if (self.restype == types.TYPE_VOID) {
                const f: *const fn (f64) callconv(.c) void = @ptrCast(@alignCast(self.fn_ptr));
                f(f0);
                return Dynamic.initNone();
            } else {
                const f: *const fn (f64) callconv(.c) i64 = @ptrCast(@alignCast(self.fn_ptr));
                return Dynamic.initInt(f(f0));
            }
        } else if (args.len == 2) {
            const f0 = args[0].asFloat();
            const f1 = args[1].asFloat();
            if (self.restype == types.TYPE_F64) {
                const f: *const fn (f64, f64) callconv(.c) f64 = @ptrCast(@alignCast(self.fn_ptr));
                return Dynamic.initFloat(f(f0, f1));
            } else if (self.restype == types.TYPE_F32) {
                const f: *const fn (f32, f32) callconv(.c) f32 = @ptrCast(@alignCast(self.fn_ptr));
                return Dynamic.initFloat(@floatCast(f(@floatCast(f0), @floatCast(f1))));
            } else if (self.restype == types.TYPE_VOID) {
                const f: *const fn (f64, f64) callconv(.c) void = @ptrCast(@alignCast(self.fn_ptr));
                f(f0, f1);
                return Dynamic.initNone();
            } else {
                const f: *const fn (f64, f64) callconv(.c) i64 = @ptrCast(@alignCast(self.fn_ptr));
                return Dynamic.initInt(f(f0, f1));
            }
        }
        return error.UnsupportedFloatSignature;
    }
};

pub const FfiStructField = struct {
    name: []const u8,
    type_id: u8,
    offset: usize,
};

pub const FfiStructDesc = struct {
    name: []const u8,
    fields: []FfiStructField,
    total_size: usize,
    alignment: usize,

    pub fn init(allocator: std.mem.Allocator, name: []const u8, field_defs: []const struct { []const u8, u8 }) !*FfiStructDesc {
        var fields = try allocator.alloc(FfiStructField, field_defs.len);
        errdefer allocator.free(fields);
        var current_offset: usize = 0;
        var max_align: usize = 1;

        for (field_defs, 0..) |fd, i| {
            const align_size = types.typeAlign(fd[1]);
            if (align_size > max_align) max_align = align_size;
            if (current_offset % align_size != 0) {
                current_offset = try std.math.add(usize, current_offset, align_size - (current_offset % align_size));
            }
            fields[i] = .{
                .name = fd[0],
                .type_id = fd[1],
                .offset = current_offset,
            };
            current_offset = try std.math.add(usize, current_offset, types.typeSize(fd[1]));
        }

        if (current_offset % max_align != 0) {
            current_offset = try std.math.add(usize, current_offset, max_align - (current_offset % max_align));
        }

        const desc = try allocator.create(FfiStructDesc);
        desc.* = .{
            .name = name,
            .fields = fields,
            .total_size = current_offset,
            .alignment = max_align,
        };
        return desc;
    }
};

pub const FfiStructInstance = struct {
    desc: *const FfiStructDesc,
    data: [*]u8,
    owns_memory: bool,

    pub fn getField(self: *const FfiStructInstance, name: []const u8) ?Dynamic {
        for (self.desc.fields) |f| {
            if (std.mem.eql(u8, f.name, name)) {
                return raw_mem.readMemory(@ptrCast(self.data + f.offset), f.type_id);
            }
        }
        return null;
    }

    pub fn setField(self: *FfiStructInstance, name: []const u8, val: Dynamic) bool {
        for (self.desc.fields) |f| {
            if (std.mem.eql(u8, f.name, name)) {
                raw_mem.writeMemory(@ptrCast(self.data + f.offset), f.type_id, val);
                return true;
            }
        }
        return false;
    }
};
