const std = @import("std");
const builtin = @import("builtin");
const dynamic = @import("datatype/dynamic.zig");
const Dynamic = dynamic.Dynamic;
const core = @import("gpu_driver_core.zig");
const multi = @import("gpu_multi.zig");
const vulkan = @import("gpu_vulkan.zig");
const budget = @import("gpu_budget.zig");

// ============================================================================
// Consumer GPU Tiering (Low / Mid / High Power Profiles) & Unified Memory Budget
// Adapts workgroup size, async streams, compression threshold, & VRAM caps
// ============================================================================

pub const PowerTier = enum(u8) {
    low = 0, // Integrated GPU / ARM SBC / <= 2 GB VRAM / CPU fallback
    mid = 1, // Consumer discrete GPU (2 GB < VRAM <= 12 GB)
    high = 2, // High-end workstation / HPC / > 12 GB VRAM or Multi-GPU

    pub fn name(self: PowerTier) []const u8 {
        return switch (self) {
            .low => "low",
            .mid => "mid",
            .high => "high",
        };
    }

    pub fn fromStr(s: []const u8) ?PowerTier {
        if (std.mem.eql(u8, s, "low") or std.mem.eql(u8, s, "eco") or std.mem.eql(u8, s, "sbc")) return .low;
        if (std.mem.eql(u8, s, "mid") or std.mem.eql(u8, s, "balanced")) return .mid;
        if (std.mem.eql(u8, s, "high") or std.mem.eql(u8, s, "hpc") or std.mem.eql(u8, s, "performance")) return .high;
        return null;
    }
};

pub const TierProfile = struct {
    tier: PowerTier = .low,
    unified_zero_copy: bool = true,
    detected_vram_bytes: u64 = 0,
    system_ram_bytes: u64 = 0,
    memory_budget_bytes: u64 = 256 * 1024 * 1024,
    preferred_workgroup: u32 = 64,
    max_async_streams: u32 = 1,
    compact_threshold_pct: u8 = 70,
    enable_p2p: bool = false,
};

pub var active_profile: TierProfile = .{};
var tier_initialized: bool = false;
var tier_overridden: bool = false;

const DEFAULT_RAM_BYTES: u64 = 4 * 1024 * 1024 * 1024;

inline fn clampToUsize(v: u64) usize {
    return @intCast(@min(v, @as(u64, std.math.maxInt(usize))));
}

pub fn readSystemRamBytes() u64 {
    if (comptime builtin.target.os.tag != .linux) return DEFAULT_RAM_BYTES;
    const rc = std.os.linux.open("/proc/meminfo", .{ .ACCMODE = .RDONLY }, 0);
    const fd_signed: isize = @bitCast(rc);
    if (fd_signed < 0) return DEFAULT_RAM_BYTES;
    const fd: i32 = @intCast(fd_signed);
    defer _ = std.os.linux.close(fd);
    var buf: [256]u8 = undefined;
    const n = std.os.linux.read(fd, &buf, buf.len);
    const sn: isize = @bitCast(n);
    if (sn <= 0) return DEFAULT_RAM_BYTES;
    const sl = buf[0..@intCast(sn)];
    if (std.mem.indexOf(u8, sl, "MemTotal:")) |pos| {
        var idx = pos + "MemTotal:".len;
        while (idx < sl.len and (sl[idx] == ' ' or sl[idx] == '\t')) : (idx += 1) {}
        const start = idx;
        while (idx < sl.len and sl[idx] >= '0' and sl[idx] <= '9') : (idx += 1) {}
        if (idx > start) {
            const kb = std.fmt.parseInt(u64, sl[start..idx], 10) catch 0;
            if (kb > 0) return std.math.mul(u64, kb, 1024) catch std.math.maxInt(u64);
        }
    }
    return DEFAULT_RAM_BYTES;
}

/// Pure classifier for deterministic unit testing and runtime hardware auto-detection.
pub fn classifyHardware(
    vram_bytes: u64,
    sys_ram_bytes: u64,
    is_discrete: bool,
    gpu_count: usize,
) TierProfile {
    const gb: u64 = 1024 * 1024 * 1024;
    const mb: u64 = 1024 * 1024;

    if ((is_discrete and vram_bytes > 12 * gb) or gpu_count >= 2) {
        const cap = if (vram_bytes > 0) (vram_bytes / 10) * 9 else (sys_ram_bytes / 2);
        return .{
            .tier = .high,
            .unified_zero_copy = !is_discrete,
            .detected_vram_bytes = vram_bytes,
            .system_ram_bytes = sys_ram_bytes,
            .memory_budget_bytes = @max(512 * mb, cap),
            .preferred_workgroup = 512,
            .max_async_streams = 4,
            .compact_threshold_pct = 90,
            .enable_p2p = (gpu_count >= 2),
        };
    }

    if (is_discrete and vram_bytes > 2 * gb) {
        return .{
            .tier = .mid,
            .unified_zero_copy = false,
            .detected_vram_bytes = vram_bytes,
            .system_ram_bytes = sys_ram_bytes,
            .memory_budget_bytes = @max(256 * mb, (vram_bytes / 4) * 3),
            .preferred_workgroup = 256,
            .max_async_streams = 2,
            .compact_threshold_pct = 80,
            .enable_p2p = false,
        };
    }

    // Low tier: iGPU, ARM SBC, mobile/UMA, or CPU SIMD fallback -> unified zero-copy memory budget
    const uma_base = if (vram_bytes > 0 and vram_bytes < sys_ram_bytes) vram_bytes else (sys_ram_bytes / 5) * 2;
    return .{
        .tier = .low,
        .unified_zero_copy = true,
        .detected_vram_bytes = vram_bytes,
        .system_ram_bytes = sys_ram_bytes,
        .memory_budget_bytes = std.math.clamp(uma_base, 64 * mb, 2 * gb),
        .preferred_workgroup = 64,
        .max_async_streams = 1,
        .compact_threshold_pct = 70,
        .enable_p2p = false,
    };
}

pub fn detectAndApplyTier() TierProfile {
    if (tier_initialized) return active_profile;
    tier_initialized = true;

    const sys_ram = readSystemRamBytes();
    var vram: u64 = 0;
    var is_discrete = false;
    var gpu_cnt: usize = 0;

    if (core.active_backend == .cuda) {
        multi.initMultiGpu();
        gpu_cnt = multi.device_count;
        if (multi.device_count > 0) {
            vram = multi.contexts[0].total_vram_bytes;
            // Tegra / Jetson ARM64 shares unified RAM with CPU; desktop PCIe NVIDIA is discrete
            is_discrete = (builtin.cpu.arch != .aarch64);
        }
    } else if (vulkan.is_vulkan_initialized or vulkan.initVulkanDriver()) {
        gpu_cnt = vulkan.vk_device_count;
        vram = vulkan.vk_primary_vram_bytes;
        is_discrete = std.mem.eql(u8, vulkan.vk_primary_device_type, "Discrete GPU");
    }

    if (!tier_overridden) {
        active_profile = classifyHardware(vram, sys_ram, is_discrete, gpu_cnt);
        if (budget.getMemoryBudget().budget_limit_bytes == 0) {
            budget.setMemoryBudget(clampToUsize(active_profile.memory_budget_bytes));
        }
    }
    return active_profile;
}

pub fn applyTierOverride(tier: PowerTier) TierProfile {
    tier_overridden = true;
    tier_initialized = true;
    const sys_ram = readSystemRamBytes();
    const gb: u64 = 1024 * 1024 * 1024;
    active_profile = switch (tier) {
        .low => classifyHardware(1 * gb, sys_ram, false, 1),
        .mid => classifyHardware(8 * gb, sys_ram, true, 1),
        .high => classifyHardware(24 * gb, sys_ram, true, 2),
    };
    budget.setMemoryBudget(clampToUsize(active_profile.memory_budget_bytes));
    return active_profile;
}

pub fn get_gpu_tier() anyerror!Dynamic {
    const p = detectAndApplyTier();
    return Dynamic.initStr(p.tier.name());
}

pub fn is_unified_memory() anyerror!Dynamic {
    const p = detectAndApplyTier();
    return Dynamic.initBool(p.unified_zero_copy);
}

pub fn set_power_profile(tier_dyn: Dynamic) anyerror!Dynamic {
    if (tier_dyn.value != .str_type) return error.TypeError;
    const tier = PowerTier.fromStr(tier_dyn.value.str_type) orelse return error.ValueError;
    const p = applyTierOverride(tier);
    return Dynamic.initStr(p.tier.name());
}

pub fn get_tier_profile() anyerror!Dynamic {
    const p = detectAndApplyTier();
    var d = try Dynamic.tryInitDict(@import("datatype/arena.zig").alloc);
    try d.value.dict_type.put(Dynamic.initStr("tier"), Dynamic.initStr(p.tier.name()));
    try d.value.dict_type.put(Dynamic.initStr("unified_zero_copy"), Dynamic.initBool(p.unified_zero_copy));
    try d.value.dict_type.put(Dynamic.initStr("detected_vram_bytes"), Dynamic.initInt(@intCast(@min(p.detected_vram_bytes, @as(u64, std.math.maxInt(i64))))));
    try d.value.dict_type.put(Dynamic.initStr("system_ram_bytes"), Dynamic.initInt(@intCast(@min(p.system_ram_bytes, @as(u64, std.math.maxInt(i64))))));
    try d.value.dict_type.put(Dynamic.initStr("memory_budget_bytes"), Dynamic.initInt(@intCast(@min(p.memory_budget_bytes, @as(u64, std.math.maxInt(i64))))));
    try d.value.dict_type.put(Dynamic.initStr("preferred_workgroup"), Dynamic.initInt(@intCast(p.preferred_workgroup)));
    try d.value.dict_type.put(Dynamic.initStr("max_async_streams"), Dynamic.initInt(@intCast(p.max_async_streams)));
    try d.value.dict_type.put(Dynamic.initStr("compact_threshold_pct"), Dynamic.initInt(@intCast(p.compact_threshold_pct)));
    try d.value.dict_type.put(Dynamic.initStr("enable_p2p"), Dynamic.initBool(p.enable_p2p));
    return d;
}

test "Consumer GPU tiering classification (Low SBC/iGPU, Mid Consumer, High HPC)" {
    const gb: u64 = 1024 * 1024 * 1024;
    const sbc = classifyHardware(0, 1 * gb, false, 0);
    try std.testing.expectEqual(PowerTier.low, sbc.tier);
    try std.testing.expect(sbc.unified_zero_copy);
    try std.testing.expectEqual(@as(u32, 64), sbc.preferred_workgroup);

    const mid = classifyHardware(8 * gb, 16 * gb, true, 1);
    try std.testing.expectEqual(PowerTier.mid, mid.tier);
    try std.testing.expect(!mid.unified_zero_copy);
    try std.testing.expectEqual(@as(u32, 256), mid.preferred_workgroup);
    try std.testing.expectEqual(6 * gb, mid.memory_budget_bytes);

    const hpc = classifyHardware(24 * gb, 128 * gb, true, 4);
    try std.testing.expectEqual(PowerTier.high, hpc.tier);
    try std.testing.expect(hpc.enable_p2p);
    try std.testing.expectEqual(@as(u32, 512), hpc.preferred_workgroup);
}
