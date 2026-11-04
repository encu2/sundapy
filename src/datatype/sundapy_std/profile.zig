const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;
const cProfile = @import("cProfile.zig");

pub const Profile = cProfile.Profile;
pub const createProfile = cProfile.createProfile;
pub const run = cProfile.run;
pub const runctx = cProfile.runctx;

fn dyn_Profile_class(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    return createProfile();
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "Profile")) return Dynamic{ .value = .{ .func_type_slice = dyn_Profile_class } };
    if (std.mem.eql(u8, attr, "run")) return cProfile.builtin_getattr("run");
    if (std.mem.eql(u8, attr, "runctx")) return cProfile.builtin_getattr("runctx");
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
