const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

pub const ZoneInfoNotFoundError = error.ZoneInfoNotFoundError;

pub const ZoneInfoObj = struct {
    key: []const u8,
    alloc: std.mem.Allocator,

    pub fn init(alloc: std.mem.Allocator, key: []const u8) ZoneInfoObj {
        return .{
            .key = alloc.dupe(u8, key) catch key,
            .alloc = alloc,
        };
    }

    pub fn tzname(self: *const ZoneInfoObj, dt: Dynamic) Dynamic {
        _ = dt;
        return Dynamic.initStr(self.key);
    }

    pub fn utcoffset(self: *const ZoneInfoObj, dt: Dynamic) Dynamic {
        _ = dt;
        if (std.mem.eql(u8, self.key, "UTC") or std.mem.eql(u8, self.key, "GMT")) {
            var d = Dynamic.initDict(self.alloc);
            _ = d.dictSet(Dynamic.initStr("days"), Dynamic.initInt(0)) catch {};
            _ = d.dictSet(Dynamic.initStr("seconds"), Dynamic.initInt(0)) catch {};
            _ = d.dictSet(Dynamic.initStr("microseconds"), Dynamic.initInt(0)) catch {};
            return d;
        }
        return Dynamic.initNone();
    }

    pub fn dst(self: *const ZoneInfoObj, dt: Dynamic) Dynamic {
        _ = dt;
        var d = Dynamic.initDict(self.alloc);
        _ = d.dictSet(Dynamic.initStr("days"), Dynamic.initInt(0)) catch {};
        _ = d.dictSet(Dynamic.initStr("seconds"), Dynamic.initInt(0)) catch {};
        _ = d.dictSet(Dynamic.initStr("microseconds"), Dynamic.initInt(0)) catch {};
        return d;
    }
};

var last_zoneinfo: ?*ZoneInfoObj = null;

fn resolveZoneInfo(args: []const Dynamic) ?*ZoneInfoObj {
    if (args.len > 0 and args[0].value == .dict_type) {
        if (args[0].dictGet(Dynamic.initStr("_ptr")) catch null) |p| {
            if (p.value == .py_obj_type and p.value.py_obj_type != null) {
                return @ptrCast(@alignCast(p.value.py_obj_type));
            }
        }
    }
    return last_zoneinfo;
}

fn dyn_tzname(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const zi = resolveZoneInfo(args) orelse return Dynamic.initStr("UTC");
    const offset: usize = if (args.len > 0 and args[0].value == .dict_type) 1 else 0;
    const dt = if (args.len > offset) args[offset] else Dynamic.initNone();
    return zi.tzname(dt);
}

fn dyn_utcoffset(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const zi = resolveZoneInfo(args) orelse return Dynamic.initNone();
    const offset: usize = if (args.len > 0 and args[0].value == .dict_type) 1 else 0;
    const dt = if (args.len > offset) args[offset] else Dynamic.initNone();
    return zi.utcoffset(dt);
}

fn dyn_dst(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const zi = resolveZoneInfo(args) orelse return Dynamic.initNone();
    const offset: usize = if (args.len > 0 and args[0].value == .dict_type) 1 else 0;
    const dt = if (args.len > offset) args[offset] else Dynamic.initNone();
    return zi.dst(dt);
}

pub fn createZoneInfo(key_str: []const u8) Dynamic {
    const alloc = std.heap.c_allocator;
    const zi = alloc.create(ZoneInfoObj) catch unreachable;
    zi.* = ZoneInfoObj.init(alloc, key_str);
    last_zoneinfo = zi;

    var d = Dynamic.initDict(alloc);
    _ = d.dictSet(Dynamic.initStr("key"), Dynamic.initStr(zi.key)) catch {};
    _ = d.dictSet(Dynamic.initStr("tzname"), Dynamic{ .value = .{ .func_type_slice = dyn_tzname } }) catch {};
    _ = d.dictSet(Dynamic.initStr("utcoffset"), Dynamic{ .value = .{ .func_type_slice = dyn_utcoffset } }) catch {};
    _ = d.dictSet(Dynamic.initStr("dst"), Dynamic{ .value = .{ .func_type_slice = dyn_dst } }) catch {};
    _ = d.dictSet(Dynamic.initStr("_ptr"), Dynamic.initObject(zi)) catch {};
    return d;
}

pub fn ZoneInfo(key_arg: anytype) Dynamic {
    const d = Dynamic.fromAny(key_arg);
    const key_str: []const u8 = switch (d.value) {
        .str_type => |s| s,
        else => "UTC",
    };
    return createZoneInfo(key_str);
}

pub fn available_timezones() Dynamic {
    const alloc = std.heap.c_allocator;
    var s = Dynamic.initSet(alloc);
    const tzs = [_][]const u8{
        "UTC", "GMT", "Universal",
        "America/New_York", "America/Chicago", "America/Denver", "America/Los_Angeles",
        "Europe/London", "Europe/Paris", "Europe/Berlin",
        "Asia/Tokyo", "Asia/Shanghai", "Asia/Singapore", "Asia/Jakarta",
        "Australia/Sydney", "Pacific/Auckland",
    };
    for (tzs) |tz| {
        _ = s.setSubscript(Dynamic.initStr(tz), Dynamic.initBool(true));
    }
    return s;
}

fn dyn_ZoneInfo_class(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return createZoneInfo("UTC");
    const k = switch (args[0].value) {
        .str_type => |s| s,
        else => "UTC",
    };
    return createZoneInfo(k);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "ZoneInfo")) return Dynamic{ .value = .{ .func_type_slice = dyn_ZoneInfo_class } };
    if (std.mem.eql(u8, attr, "available_timezones")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return available_timezones(); } }.f } };
    if (std.mem.eql(u8, attr, "ZoneInfoNotFoundError")) return Dynamic.initStr("ZoneInfoNotFoundError");
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
