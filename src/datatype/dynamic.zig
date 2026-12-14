const std = @import("std");

// Import sub-modules
pub const sequence = @import("sequence.zig");
pub const mapping = @import("mapping.zig");
pub const set_type = @import("set.zig");
pub const wide_int = @import("numeric/int.zig");

pub const DynType = enum {
    none_type,
    ellipsis_type,
    bool_type,
    i8_type, i16_type, i32_type, i64_type, i128_type,
    u8_type, u16_type, u32_type, u64_type, u128_type,
    wide_int_type,
    float_type,
    complex_type,
    str_type,
    str16_type,
    bytes_type,
    bytearray_type,
    tuple_type,
    list_type,
    range_type,
    dict_type,

    set_type,
    func_type_0,
    func_type_1,
    func_type_2,
    func_type_3,
    func_type_4,
    func_type_slice,

    frozenset_type,
    py_obj_type,
    zig_obj_type,
    task_type,
    gpu_buffer_type,
    gpu_kernel_type,
    ffi_obj_type,
};

pub var global_await_fn: ?*const fn (*anyopaque) Dynamic = null;
pub var last_exception_cause: Dynamic = .{ .value = .{ .none_type = {} } };
pub const Dynamic = struct {

    pub fn fromAny(val: anytype) Dynamic {
        return @import("dynamic/zig_obj.zig").fromAny(val);
    }

    value: Value,

    pub const Value = union(DynType) {
        none_type: void,
        ellipsis_type: void,
        bool_type: bool,
        
        // Signed Integers
        i8_type: i8, i16_type: i16, i32_type: i32, i64_type: i64,
        i128_type: i128,

        // Unsigned Integers
        u8_type: u8, u16_type: u16, u32_type: u32, u64_type: u64,
        u128_type: u128,
        wide_int_type: *const @import("numeric/int.zig").WideInt,
        
        float_type: f64,
        complex_type: std.math.Complex(f64),
        
        // Sequences
        str_type: sequence.String,
        str16_type: sequence.String16,
        bytes_type: sequence.Bytes,
        bytearray_type: sequence.ByteArray,
        tuple_type: sequence.Tuple,
        list_type: sequence.List,
        range_type: sequence.Range,
        
        // Mapping
        dict_type: mapping.Dict,
        
        // Sets
        set_type: set_type.Set,

        // Functions
        func_type_0: *const fn() anyerror!Dynamic,
        func_type_1: *const fn(Dynamic) anyerror!Dynamic,
        func_type_2: *const fn(Dynamic, Dynamic) anyerror!Dynamic,
        func_type_3: *const fn(Dynamic, Dynamic, Dynamic) anyerror!Dynamic,
        func_type_4: *const fn(Dynamic, Dynamic, Dynamic, Dynamic) anyerror!Dynamic,
        func_type_slice: *const fn(std.mem.Allocator, []const Dynamic, ?Dynamic) anyerror!Dynamic,

        frozenset_type: set_type.FrozenSet,
        
        // sundapyBridge / ABI bindings
        py_obj_type: ?*anyopaque,
        zig_obj_type: @import("dynamic/zig_obj.zig").ZigObj,
        task_type: ?*anyopaque,
        gpu_buffer_type: *anyopaque,
        gpu_kernel_type: *anyopaque,
        ffi_obj_type: *anyopaque,
    };

    pub fn isFunction(self: Dynamic) bool {
        return switch (self.value) {
            .func_type_0, .func_type_1, .func_type_2, .func_type_3, .func_type_4, .func_type_slice, .gpu_kernel_type, .ffi_obj_type => true,
            else => false,
        };
    }

    pub fn initNone() Dynamic { return .{ .value = .{ .none_type = {} } }; }
    pub inline fn isNone(self: Dynamic) bool { return self.value == .none_type; }
    pub fn initEllipsis() Dynamic { return .{ .value = .{ .ellipsis_type = {} } }; }
    pub inline fn isEllipsis(self: Dynamic) bool { return self.value == .ellipsis_type; }
    pub fn initBool(val: bool) Dynamic { return .{ .value = .{ .bool_type = val } }; }
    pub fn initInt(val: i64) Dynamic { return .{ .value = .{ .i64_type = val } }; }
    pub fn initFloat(val: f64) Dynamic { return .{ .value = .{ .float_type = val } }; }
    pub fn initComplex(val: std.math.Complex(f64)) Dynamic { return .{ .value = .{ .complex_type = val } }; }
    pub fn initStr(val: []const u8) Dynamic { return .{ .value = .{ .str_type = val } }; }
    pub fn tryInitList(allocator: std.mem.Allocator) !Dynamic {
        return .{ .value = .{ .list_type = try sequence.List.tryInit(allocator) } };
    }
    pub fn tryInitListFrom(allocator: std.mem.Allocator, list: std.ArrayList(Dynamic)) !Dynamic {
        return .{ .value = .{ .list_type = try sequence.List.tryInitFrom(allocator, list) } };
    }
    pub fn initListWith(allocator: std.mem.Allocator, list: std.ArrayList(Dynamic)) Dynamic {
        return tryInitListFrom(allocator, list) catch Dynamic.initNone();
    }
    pub fn initList(val: anytype) Dynamic {
        const T = @TypeOf(val);
        if (T == std.mem.Allocator) return tryInitList(val) catch Dynamic.initNone();
        if (T == *std.ArrayList(Dynamic)) return .{ .value = .{ .list_type = .{ .items = val, .allocator = @import("arena.zig").alloc } } };
        if (@typeInfo(T) == .@"struct" and @hasField(T, "items")) {
            return tryInitListFrom(@import("arena.zig").alloc, val) catch Dynamic.initNone();
        }
        return tryInitList(@import("arena.zig").alloc) catch Dynamic.initNone();
    }
    pub fn tryInitTuple(allocator: std.mem.Allocator, items: []const Dynamic) !Dynamic {
        const slice = try allocator.alloc(Dynamic, items.len);
        @memcpy(slice, items);
        return .{ .value = .{ .tuple_type = .{ .items = slice, .allocator = allocator } } };
    }
    pub fn initTuple(allocator: std.mem.Allocator, items: []const Dynamic) Dynamic {
        return tryInitTuple(allocator, items) catch .{ .value = .{ .tuple_type = .{} } };
    }
    pub fn initTupleSlice(allocator: ?std.mem.Allocator, slice: []const Dynamic) Dynamic {
        return .{ .value = .{ .tuple_type = .{ .items = slice, .allocator = allocator } } };
    }
    pub fn tryInitDict(allocator: std.mem.Allocator) !Dynamic {
        return .{ .value = .{ .dict_type = try mapping.Dict.init(allocator) } };
    }
    pub fn initDict(allocator: std.mem.Allocator) Dynamic { return tryInitDict(allocator) catch Dynamic.initNone(); }
    pub fn initSet(allocator: std.mem.Allocator) Dynamic { return .{ .value = .{ .set_type = set_type.Set.init(allocator) } }; }
    /// Wrap a heap-allocated opaque pointer (internal handle / ABI object) as a Dynamic object.
    pub fn initObject(ptr: *anyopaque) Dynamic { return .{ .value = .{ .py_obj_type = ptr } }; }
    /// Wrap a typed Zig struct pointer with runtime vtable dispatch for class dunders/methods.
    pub const initZigObj = @import("dynamic/zig_obj.zig").initZigObjPtr;
    pub fn initSlice(start: Dynamic, stop: Dynamic, step: Dynamic) Dynamic {
        const py_abi = @import("python_abi.zig");
        if (py_abi.sym.lib != null) {
            if (py_abi.conv.makePySlice(start, stop, step)) |s_obj| {
                return .{ .value = .{ .py_obj_type = s_obj } };
            }
        }
        return .{ .value = .none_type };
    }

    pub inline fn toBool(self: Dynamic) bool {
        return switch (self.value) {
            .bool_type => |b| b,
            .i64_type => |v| v != 0,
            .none_type => false,
            else => @import("dynamic/builtins_conv.zig").toBool(self),
        };
    }

    pub const asInt = @import("dynamic/builtins_conv.zig").toInt;
    pub const asFloat = @import("dynamic/builtins_conv.zig").toFloat;
    pub const toInt = asInt;
    pub const toFloat = asFloat;

    pub fn len(self: Dynamic) usize {
        return @import("dynamic_item.zig").len(self);
    }

    pub fn getItem(self: Dynamic, idx: usize) Dynamic {
        return @import("dynamic_item.zig").getItem(self, idx);
    }

    pub fn deinit(self: *Dynamic) void {
        switch (self.value) {
            .bytearray_type => |*ba| ba.deinit(),
            .tuple_type => |*t| t.deinit(),
            .list_type => |*l| l.deinit(),
            .dict_type => |*d| d.deinit(),
            .set_type => |*s| s.deinit(),
            .frozenset_type => |*f| f.deinit(),
            .zig_obj_type => |zo| {
                if (zo.vtable.deinit_fn) |df| df(zo.ptr);
            },
            else => {}, // Primitives, immutable strings, range, none do not require dynamic allocation free
        }
    }

    pub fn awaitResult(self: Dynamic) Dynamic {
        if (self.value == .task_type and self.value.task_type != null) {
            if (global_await_fn) |await_fn| {
                return await_fn(self.value.task_type.?);
            }
        }
        return self;
    }
    pub const builtin_getattr = @import("dynamic_dispatch.zig").builtin_getattr;
    pub const getAbiAttribute = @import("dynamic_dispatch.zig").getAbiAttribute;
    pub const setAbiAttribute = @import("dynamic_dispatch.zig").setAbiAttribute;
    pub const builtin_call = @import("dynamic_dispatch.zig").builtin_call;
    pub const tryBuiltinStr = @import("dynamic_str.zig").tryBuiltinStr;
    pub const try_builtin_str = @import("dynamic_str.zig").tryBuiltinStr;
    pub const builtin_str = @import("dynamic_str.zig").builtin_str;
    pub const getDynamicItem = @import("dynamic_items.zig").getDynamicItem;
    pub const getDynamicSlice = @import("dynamic_items.zig").getDynamicSlice;
    pub const setDynamicSlice = @import("dynamic_items.zig").setDynamicSlice;
    pub const setDynamicItem = @import("dynamic_items.zig").setDynamicItem;
    pub const delDynamicItem = @import("dynamic_items.zig").delDynamicItem;
    pub const dict_delete = @import("dynamic_items.zig").dict_delete;
    pub const list_delete = @import("dynamic_items.zig").list_delete;
    pub const setSubscript = @import("dynamic_items.zig").setSubscript;
    pub const getSubscript = @import("dynamic_items.zig").getSubscript;
    pub const dictSet = @import("dynamic_items.zig").dictSet; pub const dictGet = @import("dynamic_items.zig").dictGet;
    pub fn print(self: Dynamic) void {
        @import("dynamic/print.zig").printValue(self);
    }
    pub const ops = @import("dynamic_ops.zig");
    
    pub const add = ops.add;
    pub const sub = ops.sub;
    pub const mul = ops.mul;
    pub const div = ops.div;
    pub const floorDiv = ops.floorDiv;
    pub const mod = ops.mod;
    pub const pow = ops.pow;
    pub const matmul = ops.matmul;
    pub const imatmul = ops.imatmul;
    
    pub const eq = ops.eq;
    pub const neq = ops.neq;
    pub const lt = ops.lt;
    pub const gt = ops.gt;
    pub const le = ops.le;
    pub const ge = ops.ge;
    pub const contains = ops.contains;
    pub const notContains = ops.notContains;
    
    pub const bitAnd = ops.bitAnd;
    pub const bitOr = ops.bitOr;
    pub const bitXor = ops.bitXor;
    pub const shl = ops.shl;
    pub const shr = ops.shr;
    pub const bitNot = ops.bitNot;
    
    pub const logicAnd = ops.logicAnd;
    pub const logicOr = ops.logicOr;
    pub const logicNot = ops.logicNot;
    pub const isTruthy = ops.isTruthy;
    
    pub const neg = ops.neg;
    pub const pos = ops.pos;
    
    pub const str_split = @import("dynamic/str_methods.zig").str_split;
    pub const str_split_max = @import("dynamic/str_methods.zig").str_split_max;
    pub const str_replace = @import("dynamic/str_methods.zig").str_replace;
    pub const str_join = @import("dynamic/str_methods.zig").str_join;
    pub const str_upper = @import("dynamic/str_methods.zig").str_upper;
    pub const str_lower = @import("dynamic/str_methods.zig").str_lower;
    pub const str_startswith = @import("dynamic/str_methods.zig").str_startswith;
    pub const str_endswith = @import("dynamic/str_methods.zig").str_endswith;
    pub const str_find = @import("dynamic/str_methods.zig").str_find;
    pub const str_strip = @import("dynamic/str_methods.zig").str_strip;
    pub const str_lstrip = @import("dynamic/str_methods.zig").str_lstrip;
    pub const str_rstrip = @import("dynamic/str_methods.zig").str_rstrip;
    
    pub const builtin_len = @import("dynamic/builtins.zig").builtin_len;
    pub const builtin_type = @import("dynamic/builtins.zig").builtin_type;
    pub const builtin_isinstance = @import("dynamic/builtins.zig").builtin_isinstance;
    pub const builtin_int = @import("dynamic/builtins.zig").builtin_int;
    pub const builtin_float = @import("dynamic/builtins.zig").builtin_float;
    pub const builtin_bool = @import("dynamic/builtins.zig").builtin_bool;
    pub const builtin_min = @import("dynamic/builtins_math.zig").builtin_min;
    pub const builtin_max = @import("dynamic/builtins_math.zig").builtin_max;
    pub const builtin_sum = @import("dynamic/builtins_math.zig").builtin_sum;
    pub const builtin_abs = @import("dynamic/builtins_math.zig").builtin_abs;
    pub const builtin_all = @import("dynamic/builtins.zig").builtin_all;
    pub const builtin_any = @import("dynamic/builtins.zig").builtin_any;
    pub const try_builtin_ascii = @import("dynamic/builtins.zig").tryBuiltinAscii;
    pub const builtin_ascii = @import("dynamic/builtins.zig").builtin_ascii;
    pub const try_builtin_repr = @import("dynamic/builtins.zig").tryBuiltinRepr;
    pub const builtin_repr = @import("dynamic/builtins.zig").builtin_repr;
    pub const try_builtin_bin = @import("dynamic/builtins.zig").tryBuiltinBin;
    pub const builtin_bin = @import("dynamic/builtins.zig").builtin_bin;
    pub const builtin_callable = @import("dynamic/builtins.zig").builtin_callable;
    pub const try_builtin_chr = @import("dynamic/builtins.zig").tryBuiltinChr;
    pub const builtin_chr = @import("dynamic/builtins.zig").builtin_chr;
    pub const builtin_enumerate = @import("dynamic/builtins.zig").builtin_enumerate;
    pub const builtin_hash = @import("dynamic/builtins.zig").builtin_hash;
    pub const try_builtin_hex = @import("dynamic/builtins.zig").tryBuiltinHex;
    pub const builtin_hex = @import("dynamic/builtins.zig").builtin_hex;
    pub const builtin_id = @import("dynamic/builtins.zig").builtin_id;
    pub const try_builtin_oct = @import("dynamic/builtins.zig").tryBuiltinOct;
    pub const builtin_oct = @import("dynamic/builtins.zig").builtin_oct;
    pub const builtin_ord = @import("dynamic/builtins.zig").builtin_ord;
    pub const builtin_reversed = @import("dynamic/builtins.zig").builtin_reversed;
    pub const builtin_round = @import("dynamic/builtins_math.zig").builtin_round;
    pub const builtin_sorted = @import("dynamic/builtins.zig").builtin_sorted;
    pub const builtin_divmod = @import("dynamic/builtins_math.zig").builtin_divmod;
    pub const builtin_pow = @import("dynamic/builtins_math.zig").builtin_pow;
    pub const builtin_bytearray = @import("dynamic/builtins.zig").builtin_bytearray;
    pub const builtin_bytes = @import("dynamic/builtins.zig").builtin_bytes;
    pub const builtin_dict = @import("dynamic/builtins.zig").builtin_dict;
    pub const builtin_frozenset = @import("dynamic/builtins.zig").builtin_frozenset;
    pub const builtin_list = @import("dynamic/builtins.zig").builtin_list;
    pub const builtin_set = @import("dynamic/builtins.zig").builtin_set;
    pub const builtin_tuple = @import("dynamic/builtins.zig").builtin_tuple;
    pub const builtin_input = @import("dynamic/builtins.zig").builtin_input;
    pub const builtin_complex = @import("dynamic/builtins.zig").builtin_complex;
    pub const builtin_open = @import("dynamic/builtins.zig").builtin_open;
    pub const builtin_dir = @import("dynamic/builtins.zig").builtin_dir;
    pub const builtin_setattr = @import("dynamic/builtins.zig").builtin_setattr;
    pub const builtin_hasattr = @import("dynamic/builtins.zig").builtin_hasattr;
    pub const builtin_delattr = @import("dynamic/builtins.zig").builtin_delattr;
    pub const builtin_filter = @import("dynamic/builtins.zig").builtin_filter;
    pub const builtin_map = @import("dynamic/builtins.zig").builtin_map;
    pub const builtin_iter = @import("dynamic/builtins.zig").builtin_iter;
    pub const builtin_next = @import("dynamic/builtins.zig").builtin_next;
    pub const builtin_next_try = @import("dynamic/pep_objects.zig").builtin_next_try;
    pub const initGenerator = @import("dynamic/pep_objects.zig").initGenerator;
    pub const makeInterpolation = @import("dynamic/pep_objects.zig").makeInterpolation;
    pub const makeTemplateFromParts = @import("dynamic/pep_objects.zig").makeTemplateFromParts;
    pub const makeTypeAliasType = @import("dynamic/pep_objects.zig").makeTypeAliasType;
    pub const makeSentinel = @import("dynamic/pep_objects.zig").makeSentinel;
    pub const isSentinel = @import("dynamic/pep_objects.zig").isSentinel;
    pub const getBuffer = @import("dynamic/buffer.zig").getBuffer;
    pub const releaseBuffer = @import("dynamic/buffer.zig").releaseBuffer;
    pub const isBufferObject = @import("dynamic/buffer.zig").isBufferObject;
    pub const setActiveException = @import("dynamic/exception_group.zig").setActiveException;
    pub const getActiveException = @import("dynamic/exception_group.zig").getActiveException;
    pub const clearActiveException = @import("dynamic/exception_group.zig").clearActiveException;
    pub const ExceptSplitResult = @import("dynamic/exception_group.zig").ExceptSplitResult;
    pub const makeException = @import("dynamic/exception_group.zig").makeException;
    pub const makeExceptionGroup = @import("dynamic/exception_group.zig").makeExceptionGroup;
    pub const splitExceptionForExceptStar = @import("dynamic/exception_group.zig").splitExceptionForExceptStar;
    pub const builtin_help = @import("dynamic/builtins_extra.zig").builtin_help;
    pub const builtin_memoryview = @import("dynamic/buffer.zig").builtin_memoryview;
    pub const builtin_slice = @import("dynamic/builtins_extra.zig").builtin_slice;
    pub const builtin_vars = @import("dynamic/builtins_extra.zig").builtin_vars;
    pub const builtin___import__ = @import("dynamic/builtins_extra.zig").builtin___import__;
    pub const builtin_zip = @import("dynamic/builtins_extra.zig").builtin_zip;
    pub const builtin_format = @import("dynamic/builtins_extra.zig").builtin_format;
    pub const builtin_issubclass = @import("dynamic/builtins_extra.zig").builtin_issubclass;
    pub const builtin_object = @import("dynamic/builtins_extra.zig").builtin_object;
    pub const builtin_super = @import("dynamic/builtins_extra.zig").builtin_super;
    pub const builtin_breakpoint = @import("dynamic/builtins_extra.zig").builtin_breakpoint;
    pub const list_append = @import("dynamic/list_methods.zig").list_append;
    pub const list_insert = @import("dynamic/list_methods.zig").list_insert;
    pub const list_remove = @import("dynamic/list_methods.zig").list_remove;
    pub const list_reverse = @import("dynamic/list_methods.zig").list_reverse;
    pub const list_count = @import("dynamic/list_methods.zig").list_count;
    pub const list_index = @import("dynamic/list_methods.zig").list_index;
    pub const list_pop = @import("dynamic/list_methods.zig").list_pop;
    pub const list_pop_at = @import("dynamic/list_methods.zig").list_pop_at;
    pub const list_clear = @import("dynamic/list_methods.zig").list_clear;
    pub const list_copy = @import("dynamic/list_methods.zig").list_copy;
    pub const list_extend = @import("dynamic/list_methods.zig").list_extend;
    pub const list_sort = @import("dynamic/list_methods.zig").list_sort;
};

pub const True = Dynamic{ .value = .{ .bool_type = true } };
pub const False = Dynamic{ .value = .{ .bool_type = false } };
pub const None = Dynamic{ .value = .none_type };
pub const Ellipsis = Dynamic{ .value = .ellipsis_type };
pub const NotImplemented = Dynamic{ .value = .{ .str_type = "NotImplemented" } };

pub const print = @import("dynamic/print.zig").print;
pub const printEx = @import("dynamic/print.zig").printEx;
pub const flushStdout = @import("dynamic/print.zig").flushStdout;
pub const flushStderr = @import("dynamic/print.zig").flushStderr;
pub const writeStdout = @import("dynamic/print.zig").writeStdout;
pub const writeStderr = @import("dynamic/print.zig").writeStderr;

pub const tryStringifyStr = @import("dynamic/builtins_conv.zig").tryStringifyStr;
pub const stringifyStr = @import("dynamic/builtins_conv.zig").stringifyStr;

pub fn stringify(allocator: std.mem.Allocator, val: anytype) Dynamic {
    return Dynamic{ .value = .{ .str_type = stringifyStr(allocator, val) } };
}

pub const toDynamicFunc = @import("dynamic_dispatch.zig").toDynamicFunc;
pub const builtin_getattr_func = @import("dynamic/builtins.zig").builtin_getattr;

