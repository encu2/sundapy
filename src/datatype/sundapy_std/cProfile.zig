const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

pub const Profile = struct {
    alloc: std.mem.Allocator,
    enabled: bool,
    start_time: f64,
    total_time: f64,
    call_count: usize,
    func_name: []const u8,

    pub fn init(alloc: std.mem.Allocator) Profile {
        return .{
            .alloc = alloc,
            .enabled = false,
            .start_time = 0.0,
            .total_time = 0.0,
            .call_count = 0,
            .func_name = "<module>",
        };
    }

    fn now() f64 {
        var threaded = std.Io.Threaded.init(std.heap.c_allocator, .{});
        defer threaded.deinit();
        const ts = std.Io.Clock.Timestamp.now(threaded.io(), .awake);
        return @as(f64, @floatFromInt(ts.raw.nanoseconds)) / 1e9;
    }

    pub fn enable(self: *Profile) void {
        self.enabled = true;
        self.start_time = now();
    }

    pub fn disable(self: *Profile) void {
        if (self.enabled) {
            const el = now() - self.start_time;
            self.total_time += @max(0.0, el);
            self.enabled = false;
        }
    }

    pub fn create_stats(self: *Profile) void {
        _ = self;
    }

    pub fn print_stats(self: *Profile, sort_arg: Dynamic) void {
        _ = sort_arg;
        std.debug.print("         {d} function calls in {d:.4} seconds\n\n", .{ self.call_count, self.total_time });
        std.debug.print("   ncalls  tottime  percall  cumtime  percall filename:lineno(function)\n", .{});
        const percall = if (self.call_count > 0) self.total_time / @as(f64, @floatFromInt(self.call_count)) else 0.0;
        std.debug.print("        {d}    {d:.4}   {d:.4}   {d:.4}   {d:.4} {s}\n", .{
            self.call_count, self.total_time, percall, self.total_time, percall, self.func_name,
        });
    }

    pub fn dump_stats(self: *Profile, filename_d: Dynamic) void {
        const path: []const u8 = switch (filename_d.value) {
            .str_type => |s| s,
            .bytes_type => |b| b,
            else => return,
        };
        var threaded = std.Io.Threaded.init(self.alloc, .{});
        defer threaded.deinit();
        const io = threaded.io();
        var file = std.Io.Dir.cwd().createFile(io, path, .{}) catch return;
        defer file.close(io);
        var buf: [256]u8 = undefined;
        const msg = std.fmt.bufPrint(&buf, "sundapy_profile\ntotal_time: {d}\ncalls: {d}\n", .{ self.total_time, self.call_count }) catch return;
        file.writeStreamingAll(io, msg) catch {};
    }

    pub fn runcall(self: *Profile, func: Dynamic, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
        self.call_count += 1;
        self.enable();
        defer self.disable();
        return func.builtin_call(self.alloc, args, kwargs);
    }
};

var last_profile: ?*Profile = null;

fn resolveProfile(args: []const Dynamic) ?*Profile {
    if (args.len > 0 and args[0].value == .dict_type) {
        if (args[0].dictGet(Dynamic.initStr("_ptr")) catch null) |p| {
            if (p.value == .py_obj_type and p.value.py_obj_type != null) {
                return @ptrCast(@alignCast(p.value.py_obj_type));
            }
        }
    }
    return last_profile;
}

fn dyn_prof_enable(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const p = resolveProfile(args) orelse return Dynamic.initNone();
    p.enable();
    return Dynamic.initNone();
}

fn dyn_prof_disable(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const p = resolveProfile(args) orelse return Dynamic.initNone();
    p.disable();
    return Dynamic.initNone();
}

fn dyn_prof_create_stats(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const p = resolveProfile(args) orelse return Dynamic.initNone();
    p.create_stats();
    return Dynamic.initNone();
}

fn dyn_prof_print_stats(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const p = resolveProfile(args) orelse return Dynamic.initNone();
    const offset: usize = if (args.len > 0 and args[0].value == .dict_type) 1 else 0;
    const sort_arg = if (args.len > offset) args[offset] else Dynamic.initInt(-1);
    p.print_stats(sort_arg);
    return Dynamic.initNone();
}

fn dyn_prof_dump_stats(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const p = resolveProfile(args) orelse return Dynamic.initNone();
    const offset: usize = if (args.len > 0 and args[0].value == .dict_type) 1 else 0;
    if (args.len > offset) {
        p.dump_stats(args[offset]);
    }
    return Dynamic.initNone();
}

fn dyn_prof_runcall(_: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    const p = resolveProfile(args) orelse return error.ValueError;
    const offset: usize = if (args.len > 0 and args[0].value == .dict_type) 1 else 0;
    if (args.len <= offset) return error.TypeError;
    const func = args[offset];
    const func_args = if (args.len > offset + 1) args[offset + 1 ..] else &.{};
    return p.runcall(func, func_args, kwargs);
}

pub fn createProfile() anyerror!Dynamic {
    const alloc = @import("datatype/arena.zig").alloc;
    const p = try alloc.create(Profile);
    p.* = Profile.init(alloc);
    last_profile = p;

    var d = try Dynamic.tryInitDict(alloc);
    try d.dictSet(Dynamic.initStr("enable"), Dynamic{ .value = .{ .func_type_slice = dyn_prof_enable } });
    try d.dictSet(Dynamic.initStr("disable"), Dynamic{ .value = .{ .func_type_slice = dyn_prof_disable } });
    try d.dictSet(Dynamic.initStr("create_stats"), Dynamic{ .value = .{ .func_type_slice = dyn_prof_create_stats } });
    try d.dictSet(Dynamic.initStr("print_stats"), Dynamic{ .value = .{ .func_type_slice = dyn_prof_print_stats } });
    try d.dictSet(Dynamic.initStr("dump_stats"), Dynamic{ .value = .{ .func_type_slice = dyn_prof_dump_stats } });
    try d.dictSet(Dynamic.initStr("runcall"), Dynamic{ .value = .{ .func_type_slice = dyn_prof_runcall } });
    try d.dictSet(Dynamic.initStr("_ptr"), Dynamic.initObject(p));
    return d;
}

pub fn run(cmd: anytype, filename: anytype, sort: anytype) void {
    _ = filename; _ = sort;
    const d = createProfile() catch return;
    if (d.dictGet(Dynamic.initStr("_ptr")) catch null) |p_dyn| {
        if (p_dyn.value == .py_obj_type and p_dyn.value.py_obj_type != null) {
            const p: *Profile = @ptrCast(@alignCast(p_dyn.value.py_obj_type));
            const cmd_d = Dynamic.fromAny(cmd);
            if (cmd_d.isFunction() or cmd_d.value == .py_obj_type) {
                _ = p.runcall(cmd_d, &.{}, null) catch {};
            }
            p.print_stats(Dynamic.initInt(-1));
        }
    }
}

pub fn runctx(cmd: anytype, globals: anytype, locals: anytype, filename: anytype, sort: anytype) void {
    _ = globals; _ = locals;
    run(cmd, filename, sort);
}

fn dyn_run(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return Dynamic.initNone();
    const fn_file = if (args.len > 1) args[1] else Dynamic.initNone();
    const sort = if (args.len > 2) args[2] else Dynamic.initInt(-1);
    run(args[0], fn_file, sort);
    return Dynamic.initNone();
}

fn dyn_runctx(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return Dynamic.initNone();
    const g = if (args.len > 1) args[1] else Dynamic.initNone();
    const l = if (args.len > 2) args[2] else Dynamic.initNone();
    const fn_file = if (args.len > 3) args[3] else Dynamic.initNone();
    const sort = if (args.len > 4) args[4] else Dynamic.initInt(-1);
    runctx(args[0], g, l, fn_file, sort);
    return Dynamic.initNone();
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "Profile")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return createProfile(); } }.f } };
    if (std.mem.eql(u8, attr, "run")) return Dynamic{ .value = .{ .func_type_slice = dyn_run } };
    if (std.mem.eql(u8, attr, "runctx")) return Dynamic{ .value = .{ .func_type_slice = dyn_runctx } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
