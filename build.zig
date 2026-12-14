const std = @import("std");
const manifest = @import("build.zig.zon");

fn isValidSemVer(raw: []const u8) bool {
    if (raw.len == 0) return false;
    const dash = std.mem.indexOfScalar(u8, raw, '-');
    const core = if (dash) |i| raw[0..i] else raw;
    if (dash) |i| {
        const pre = raw[i + 1 ..];
        if (pre.len == 0) return false;
        var pit = std.mem.splitScalar(u8, pre, '.');
        while (pit.next()) |id| {
            if (id.len == 0) return false;
            var all_digits = true;
            for (id) |c| {
                const is_d = c >= '0' and c <= '9';
                const is_a = (c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z');
                if (!is_d and !is_a and c != '-') return false;
                if (!is_d) all_digits = false;
            }
            if (all_digits and id.len > 1 and id[0] == '0') return false;
        }
    }
    var it = std.mem.splitScalar(u8, core, '.');
    var count: usize = 0;
    while (it.next()) |part| {
        count += 1;
        if (part.len == 0 or (part.len > 1 and part[0] == '0')) return false;
        for (part) |c| if (c < '0' or c > '9') return false;
    }
    return count == 3;
}

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.option(std.lang.Optimize, "optimize", "Prioritize performance, safety, or binary size") orelse .small;
    const strip = b.option(bool, "strip", "Strip debug symbols from the binary") orelse (optimize != .debug);
    const version = b.option(
        []const u8,
        "version",
        "SemVer version (e.g. 0.0.3 for release, 1.9.4-alpha / 2.2.7-beta for pre-release)",
    ) orelse manifest.version;
    if (!isValidSemVer(version)) {
        std.debug.panic("Invalid -Dversion '{s}': expected SemVer MAJOR.MINOR.PATCH or MAJOR.MINOR.PATCH-<tag> (e.g. 0.1.0, 1.9.4-alpha, 2.2.7-beta)", .{version});
    }

    const build_options = b.addOptions();
    build_options.addOption([]const u8, "version", version);
    const build_options_mod = build_options.createModule();

    const version_mod = b.createModule(.{
        .root_source_file = b.path("src/version.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "build_options", .module = build_options_mod },
        },
    });

    const allow_no_pic = target.result.os.tag == .linux;

    const exe = b.addExecutable(.{
        .name = "sundapy",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .strip = strip,
            .unwind_tables = if (optimize == .small) .none else null,
            .pic = if (optimize == .small and allow_no_pic) false else null,
            .omit_frame_pointer = if (optimize == .small) true else null,
            .imports = &.{
                .{ .name = "version", .module = version_mod },
            },
        }),
    });

    b.installArtifact(exe);

    const embedded_stdlib_mod = b.createModule(.{
        .root_source_file = b.path("src/embedded_stdlib.zig"),
        .target = target,
        .optimize = optimize,
    });

    const fetcher_exe = b.addExecutable(.{
        .name = "sundafetch",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/fetcher/main.zig"),
            .target = target,
            .optimize = optimize,
            .strip = strip,
            .unwind_tables = .none,
            .pic = if (allow_no_pic) false else null,
            .omit_frame_pointer = true,
            .imports = &.{
                .{ .name = "embedded_stdlib", .module = embedded_stdlib_mod },
                .{ .name = "version", .module = version_mod },
            },
        }),
    });
    b.installArtifact(fetcher_exe);

    const run_step = b.step("run", "Run the app");
    const run_cmd = b.addRunArtifact(exe);
    run_step.dependOn(&run_cmd.step);
    run_cmd.step.dependOn(b.getInstallStep());
    // Zig 0.17: `b.args` was removed; passthru args are forwarded by the maker process.
    run_cmd.addPassthruArgs();

    const fetch_step = b.step("fetch", "Fetch pip packages using sundafetch into .cache/pyLibrary");
    const fetch_cmd = b.addRunArtifact(fetcher_exe);
    fetch_step.dependOn(&fetch_cmd.step);
    fetch_cmd.step.dependOn(b.getInstallStep());
    fetch_cmd.addPassthruArgs();

    const sec_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/fetcher/security.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    const run_sec_tests = b.addRunArtifact(sec_tests);

    const score_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/fetcher/wheel_score.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    const run_score_tests = b.addRunArtifact(score_tests);

    const arena_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/datatype/arena.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    const run_arena_tests = b.addRunArtifact(arena_tests);

    const core_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "version", .module = version_mod },
            },
        }),
    });
    const run_core_tests = b.addRunArtifact(core_tests);

    const version_tests = b.addTest(.{
        .root_module = version_mod,
    });
    const run_version_tests = b.addRunArtifact(version_tests);

    const test_step = b.step("test", "Run SundaPy and sundafetch unit tests");
    test_step.dependOn(&run_sec_tests.step);
    test_step.dependOn(&run_score_tests.step);
    test_step.dependOn(&run_arena_tests.step);
    test_step.dependOn(&run_core_tests.step);
    test_step.dependOn(&run_version_tests.step);
}
