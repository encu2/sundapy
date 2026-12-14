const std = @import("std");
const types = @import("types.zig");
const TargetEnv = types.TargetEnv;

pub fn containsTag(multi_tag: []const u8, target: []const u8) bool {
    var it = std.mem.splitScalar(u8, multi_tag, '.');
    while (it.next()) |part| {
        if (std.mem.eql(u8, part, target)) return true;
    }
    return false;
}

pub fn matchesPy3CompatibleTag(py_tag: []const u8, target_minor: u32) bool {
    var it = std.mem.splitScalar(u8, py_tag, '.');
    while (it.next()) |part| {
        if (std.mem.eql(u8, part, "py3")) return true;
        if (std.mem.startsWith(u8, part, "py3")) {
            const minor = std.fmt.parseInt(u32, part[3..], 10) catch continue;
            if (minor <= target_minor) return true;
        }
    }
    return false;
}

pub fn matchesAbi3PyTag(py_tag: []const u8, target_minor: u32) bool {
    var it = std.mem.splitScalar(u8, py_tag, '.');
    while (it.next()) |part| {
        if (std.mem.startsWith(u8, part, "cp3")) {
            const ver_num = std.fmt.parseInt(u32, part[3..], 10) catch continue;
            if (ver_num <= target_minor) return true;
        }
    }
    return false;
}

fn archMatchesPlat(arch: []const u8, os: []const u8, plat_tag: []const u8) bool {
    if (std.mem.indexOf(u8, plat_tag, arch) != null) return true;
    if ((std.mem.eql(u8, os, "macosx") or std.mem.eql(u8, os, "darwin")) and std.mem.eql(u8, arch, "aarch64")) {
        if (std.mem.indexOf(u8, plat_tag, "arm64") != null or std.mem.indexOf(u8, plat_tag, "universal2") != null) return true;
    }
    return false;
}

pub fn scoreWheel(filename: []const u8, env: TargetEnv) u32 {
    if (!std.mem.endsWith(u8, filename, ".whl")) return 0;
    const stem = filename[0 .. filename.len - 4];

    var it = std.mem.splitBackwardsScalar(u8, stem, '-');
    const plat_tag = it.next() orelse return 0;
    const abi_tag = it.next() orelse return 0;
    const py_tag = it.next() orelse return 0;

    if (std.mem.eql(u8, env.os, "linux")) {
        if (std.mem.indexOf(u8, plat_tag, "macosx") != null or
            std.mem.indexOf(u8, plat_tag, "darwin") != null or
            std.mem.indexOf(u8, plat_tag, "win32") != null or
            std.mem.indexOf(u8, plat_tag, "win_amd64") != null or
            std.mem.indexOf(u8, plat_tag, "win_arm64") != null) return 0;
    } else if (std.mem.eql(u8, env.os, "macosx") or std.mem.eql(u8, env.os, "darwin")) {
        if (std.mem.indexOf(u8, plat_tag, "manylinux") != null or
            std.mem.indexOf(u8, plat_tag, "musllinux") != null or
            std.mem.indexOf(u8, plat_tag, "linux") != null or
            std.mem.indexOf(u8, plat_tag, "win") != null) return 0;
    }

    const is_universal = std.mem.eql(u8, plat_tag, "any");
    if (!is_universal and !archMatchesPlat(env.arch, env.os, plat_tag)) return 0;

    const is_musl_whl = std.mem.indexOf(u8, plat_tag, "musllinux") != null;
    if (is_musl_whl != env.is_musl) {
        if (std.mem.eql(u8, env.os, "linux") and !is_universal) return 0;
    }

    const wheel_is_ft = std.mem.endsWith(u8, abi_tag, "t");
    if (wheel_is_ft and !env.is_free_threaded) return 0;
    if (!wheel_is_ft and env.is_free_threaded and !std.mem.eql(u8, abi_tag, "none")) return 0;

    const is_linux_arch = std.mem.eql(u8, env.os, "linux") and !is_universal and
        (std.mem.indexOf(u8, plat_tag, "manylinux") != null or is_musl_whl or std.mem.indexOf(u8, plat_tag, "linux") != null);
    const is_mac_arch = (std.mem.eql(u8, env.os, "macosx") or std.mem.eql(u8, env.os, "darwin")) and
        (std.mem.indexOf(u8, plat_tag, "macosx") != null or std.mem.indexOf(u8, plat_tag, "darwin") != null) and !is_universal;

    if (!is_universal and !is_linux_arch and !is_mac_arch) return 0;

    var base_score: u32 = 0;
    const is_pref_libc = (std.mem.indexOf(u8, plat_tag, "manylinux") != null or is_musl_whl);

    const target_minor = env.py_ver_num % 100;
    if (is_universal) {
        if (matchesPy3CompatibleTag(py_tag, target_minor) or
            std.mem.eql(u8, py_tag, env.py_tag) or
            containsTag(py_tag, env.py_tag))
        {
            base_score = 500;
        } else return 0;
    } else if ((std.mem.eql(u8, py_tag, env.py_tag) or containsTag(py_tag, env.py_tag)) and
        (std.mem.eql(u8, abi_tag, env.abi_tag) or containsTag(abi_tag, env.abi_tag)))
    {
        base_score = if (is_pref_libc) 1000 else 900;
    } else if (!env.is_free_threaded and (std.mem.eql(u8, abi_tag, "abi3") or containsTag(abi_tag, "abi3"))) {
        if (matchesAbi3PyTag(py_tag, target_minor)) {
            base_score = if (is_pref_libc) 800 else 700;
        } else return 0;
    } else if (env.is_free_threaded and env.py_ver_num >= 315 and (std.mem.eql(u8, abi_tag, "abi3t") or containsTag(abi_tag, "abi3t"))) {
        // PEP 803 limited ABI for free-threaded Python 3.15t+
        if (matchesAbi3PyTag(py_tag, target_minor)) {
            base_score = if (is_pref_libc) 800 else 700;
        } else return 0;
    } else if (std.mem.eql(u8, abi_tag, "none") or containsTag(abi_tag, "none")) {
        if (matchesPy3CompatibleTag(py_tag, target_minor) or
            std.mem.eql(u8, py_tag, env.py_tag) or
            containsTag(py_tag, env.py_tag) or
            matchesAbi3PyTag(py_tag, target_minor))
        {
            base_score = if (is_pref_libc) 750 else 650;
        } else return 0;
    } else return 0;

    if (std.mem.indexOf(u8, plat_tag, "manylinux_2_")) |idx| {
        const sub = plat_tag[idx + 12 ..];
        var end: usize = 0;
        while (end < sub.len and std.ascii.isDigit(sub[end])) : (end += 1) {}
        if (end > 0) base_score += std.fmt.parseInt(u32, sub[0..end], 10) catch 0;
    } else if (std.mem.indexOf(u8, plat_tag, "manylinux2014") != null) {
        base_score += 14;
    } else if (std.mem.indexOf(u8, plat_tag, "manylinux2010") != null) {
        base_score += 10;
    } else if (std.mem.indexOf(u8, plat_tag, "manylinux1") != null) {
        base_score += 1;
    }

    return base_score;
}

test "scoreWheel variants" {
    const env = TargetEnv{
        .py_tag = "cp314",
        .abi_tag = "cp314",
        .py_ver_num = 314,
        .is_free_threaded = false,
        .arch = "x86_64",
        .os = "linux",
    };

    try std.testing.expect(scoreWheel("wandb-0.30.0-py3-none-manylinux_2_28_x86_64.whl", env) > 700);
    try std.testing.expect(scoreWheel("requests-2.31.0-py3-none-any.whl", env) == 500);
    try std.testing.expect(scoreWheel("numpy-2.1.0-cp314-cp314-manylinux_2_17_x86_64.whl", env) > 1000);
    try std.testing.expect(scoreWheel("cryptography-42.0.0-cp39-abi3-manylinux_2_28_x86_64.whl", env) > 800);
    try std.testing.expect(scoreWheel("wandb-0.30.0-py3-none-manylinux_2_28_aarch64.whl", env) == 0);
    try std.testing.expect(scoreWheel("wandb-0.30.0-py3-none-macosx_11_0_arm64.whl", env) == 0);
    try std.testing.expect(scoreWheel("numpy-2.1.0-cp314-cp314-musllinux_1_2_x86_64.whl", env) == 0);

    const mac_arm_env = TargetEnv{
        .py_tag = "cp315",
        .abi_tag = "cp315t",
        .py_ver_num = 315,
        .is_free_threaded = true,
        .arch = "aarch64",
        .os = "macosx",
    };
    try std.testing.expect(scoreWheel("pkg-1.0-cp315-cp315t-macosx_11_0_arm64.whl", mac_arm_env) == 900);
    try std.testing.expect(scoreWheel("pkg-1.0-cp315-abi3t-macosx_11_0_arm64.whl", mac_arm_env) == 700);
    try std.testing.expect(scoreWheel("pkg-1.0-cp39-abi3-macosx_11_0_arm64.whl", mac_arm_env) == 0);

    const musl_env = TargetEnv{
        .py_tag = "cp314",
        .abi_tag = "cp314",
        .py_ver_num = 314,
        .is_free_threaded = false,
        .arch = "x86_64",
        .os = "linux",
        .is_musl = true,
    };
    try std.testing.expect(scoreWheel("numpy-2.1.0-cp314-cp314-musllinux_1_2_x86_64.whl", musl_env) == 1000);
    try std.testing.expect(scoreWheel("numpy-2.1.0-cp314-cp314-manylinux_2_28_x86_64.whl", musl_env) == 0);

    try std.testing.expectEqual(@as(u32, 0), scoreWheel("pkg-1.0-py315-none-any.whl", env));
    try std.testing.expect(scoreWheel("pkg-1.0-py310-none-any.whl", env) == 500);
    const py316t_env = TargetEnv{
        .py_tag = "cp316",
        .abi_tag = "cp316t",
        .py_ver_num = 316,
        .is_free_threaded = true,
        .arch = "x86_64",
        .os = "linux",
    };
    try std.testing.expect(scoreWheel("pkg-1.0-cp316-cp316t-manylinux_2_28_x86_64.whl", py316t_env) > 1000);
    try std.testing.expect(scoreWheel("pkg-1.0-cp315-abi3t-manylinux_2_28_x86_64.whl", py316t_env) > 800);
}
