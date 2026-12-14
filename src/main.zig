const std = @import("std");

fn getTimeNs() isize {
    var ts: std.os.linux.timespec = undefined;
    _ = std.os.linux.clock_gettime(std.os.linux.CLOCK.MONOTONIC, &ts);
    return ts.sec * 1000000000 + ts.nsec;
}



pub fn main(ctx: std.process.Init) !void {
    return @import("cli/runner.zig").main(ctx);
}

test {
    _ = @import("datatype/dynamic.zig");
    _ = @import("datatype/dynamic/sync.zig");
    _ = @import("datatype/rt_strict.zig");
    _ = @import("datatype/rt_strict_ops.zig");
    _ = @import("datatype/primitive/index.zig");
    _ = @import("datatype/numeric/index.zig");
    _ = @import("lexer/lexer.zig");
    _ = @import("parser/parser.zig");
    _ = @import("core/cache.zig");
    _ = @import("cli/builder.zig");
    _ = @import("cli/transpile_export.zig");
    _ = @import("transpiler/driver_runtime.zig");
    _ = @import("transpiler/analysis/memory_lattice.zig");
    _ = @import("datatype/sundapy_std/screen_scale.zig");
    _ = @import("datatype/sundapy_std/screen_wayland_proto.zig");
}
