const std = @import("std");
const dynamic = @import("datatype/dynamic.zig");
const arena_rt = @import("datatype/arena.zig");
const sync = @import("datatype/dynamic/sync.zig");
const Dynamic = dynamic.Dynamic;

var frames_mtx: sync.Mutex = .{};
var frames_store: [120]Dynamic = @splat(Dynamic.initNone());

fn lockFrames() void {
    frames_mtx.lock();
}

fn checkIdx(index: anytype) !usize {
    const idx_dyn = Dynamic.fromAny(index);
    if (idx_dyn.value != .i64_type) return error.TypeError;
    const raw = idx_dyn.value.i64_type;
    if (raw < 0 or raw >= frames_store.len) return error.IndexError;
    return @intCast(raw);
}

pub fn set_frame(index: anytype, frame: anytype) anyerror!Dynamic {
    const i = try checkIdx(index);
    lockFrames();
    defer frames_mtx.unlock();
    frames_store[i] = Dynamic.fromAny(frame);
    return Dynamic.initNone();
}

pub fn get_frame(index: anytype) anyerror!Dynamic {
    const i = try checkIdx(index);
    lockFrames();
    defer frames_mtx.unlock();
    return frames_store[i];
}

pub fn start_new_thread(func: anytype, args: anytype) anyerror!Dynamic {
    const t = try std.Thread.spawn(.{}, struct {
        fn worker(f: @TypeOf(func), a: @TypeOf(args)) !void {
            defer @import("datatype/rt_strict_ops.zig")._sundapy_strict_flush();
            defer arena_rt.deinitThreadArenas();
            const T = @TypeOf(f);
            if (T == Dynamic) {
                var arena = std.heap.ArenaAllocator.init(arena_rt.default_alloc);
                defer arena.deinit();
                const alloc = arena.allocator();
                if (a.value == .list_type) {
                    _ = try f.builtin_call(alloc, a.value.list_type.items.items, null);
                } else {
                    var args_arr = [_]Dynamic{};
                    _ = try f.builtin_call(alloc, &args_arr, null);
                }
            } else {
                if (@typeInfo(@TypeOf(a)) == .@"struct" and @typeInfo(@TypeOf(a)).@"struct".is_tuple) {
                    _ = @call(.auto, f, a) catch {};
                }
            }
        }
    }.worker, .{ func, args });
    t.detach();
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {
    lockFrames();
    defer frames_mtx.unlock();
    for (0..frames_store.len) |i| {
        frames_store[i] = Dynamic.initNone();
    }
}
