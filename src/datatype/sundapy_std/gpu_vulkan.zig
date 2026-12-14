const std = @import("std");
const dynamic = @import("datatype/dynamic.zig");
const Dynamic = dynamic.Dynamic;
const sync = @import("gpu_sync.zig");

extern "c" fn dlopen(filename: ?[*:0]const u8, flag: c_int) ?*anyopaque;
extern "c" fn dlsym(handle: ?*anyopaque, symbol: [*:0]const u8) ?*anyopaque;
extern "c" fn dlclose(handle: ?*anyopaque) c_int;

const RTLD_NOW: c_int = 2;

// ============================================================================
// Vulkan C-ABI Types & Declarations (1.2+ Core + Memory/Queue Introspection)
// ============================================================================

pub const VkResult = c_int;
pub const VK_SUCCESS: c_int = 0;
pub const VK_INCOMPLETE: c_int = 5;

pub const VkStructureType = c_int;
pub const VK_STRUCTURE_TYPE_APPLICATION_INFO: c_int = 0;
pub const VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO: c_int = 1;

pub const VkInstance = ?*anyopaque;
pub const VkPhysicalDevice = ?*anyopaque;

pub const VK_QUEUE_COMPUTE_BIT: u32 = 0x0000_0002;
pub const VK_MEMORY_HEAP_DEVICE_LOCAL_BIT: u32 = 0x0000_0001;
pub const VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT: u32 = 0x0000_0001;
pub const VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT: u32 = 0x0000_0002;
pub const VK_MEMORY_PROPERTY_HOST_COHERENT_BIT: u32 = 0x0000_0004;

pub const VkApplicationInfo = extern struct {
    sType: VkStructureType = VK_STRUCTURE_TYPE_APPLICATION_INFO,
    pNext: ?*const anyopaque = null,
    pApplicationName: ?[*:0]const u8 = "SundaPy",
    applicationVersion: u32 = 1,
    pEngineName: ?[*:0]const u8 = "SundaPy Compute Engine",
    engineVersion: u32 = 1,
    apiVersion: u32 = (1 << 22) | (2 << 12), // Vulkan 1.2
};

pub const VkInstanceCreateInfo = extern struct {
    sType: VkStructureType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO,
    pNext: ?*const anyopaque = null,
    flags: u32 = 0,
    pApplicationInfo: ?*const VkApplicationInfo = null,
    enabledLayerCount: u32 = 0,
    ppEnabledLayerNames: ?[*]const [*:0]const u8 = null,
    enabledExtensionCount: u32 = 0,
    ppEnabledExtensionNames: ?[*]const [*:0]const u8 = null,
};

pub const VkPhysicalDeviceType = enum(u32) {
    other = 0,
    integrated_gpu = 1,
    discrete_gpu = 2,
    virtual_gpu = 3,
    cpu = 4,
};

pub const VkPhysicalDeviceProperties = extern struct {
    apiVersion: u32,
    driverVersion: u32,
    vendorID: u32,
    deviceID: u32,
    deviceType: u32,
    deviceName: [256]u8,
    pipelineCacheUUID: [16]u8,
    _pad0: u32 = 0,
    limits_data: [504]u8,
    sparseProperties_data: [20]u8,
    _pad1: u32 = 0,
};

pub const VkQueueFamilyProperties = extern struct {
    queueFlags: u32,
    queueCount: u32,
    timestampValidBits: u32,
    minImageTransferGranularity: [3]u32,
};

pub const VkMemoryType = extern struct {
    propertyFlags: u32,
    heapIndex: u32,
};

pub const VkMemoryHeap = extern struct {
    size: u64,
    flags: u32,
    _pad: u32 = 0,
};

pub const VkPhysicalDeviceMemoryProperties = extern struct {
    memoryTypeCount: u32,
    memoryTypes: [32]VkMemoryType,
    memoryHeapCount: u32,
    memoryHeaps: [16]VkMemoryHeap,
};

// ============================================================================
// Vulkan Driver State & Dynamic Symbols
// ============================================================================

pub var vk_handle: ?*anyopaque = null;
pub var vk_instance: VkInstance = null;
pub var vk_physical_device: VkPhysicalDevice = null;
pub var vk_compute_queue_family: u32 = 0;
pub var vk_has_compute_queue: bool = false;
pub var vk_primary_vram_bytes: usize = 0;
pub var vk_mem_props: VkPhysicalDeviceMemoryProperties = std.mem.zeroes(VkPhysicalDeviceMemoryProperties);
pub var is_vulkan_initialized: bool = false;
pub var vk_device_count: u32 = 0;
pub var vk_primary_device_name: [256]u8 = @splat(0);
pub var vk_primary_device_name_len: usize = 0;
pub var vk_primary_device_type: []const u8 = "Unknown";
pub var vk_api_version_str: [32]u8 = @splat(0);
pub var vk_api_version_len: usize = 0;
var vk_init_mtx: sync.FutexMutex = .{};

var vkCreateInstanceFn: ?*const fn (*const VkInstanceCreateInfo, ?*anyopaque, *VkInstance) callconv(.c) VkResult = null;
var vkDestroyInstanceFn: ?*const fn (VkInstance, ?*anyopaque) callconv(.c) void = null;
var vkEnumeratePhysicalDevicesFn: ?*const fn (VkInstance, *u32, ?[*]VkPhysicalDevice) callconv(.c) VkResult = null;
var vkGetPhysicalDevicePropertiesFn: ?*const fn (VkPhysicalDevice, *VkPhysicalDeviceProperties) callconv(.c) void = null;
var vkGetPhysicalDeviceQueueFamilyPropertiesFn: ?*const fn (VkPhysicalDevice, *u32, ?[*]VkQueueFamilyProperties) callconv(.c) void = null;
var vkGetPhysicalDeviceMemoryPropertiesFn: ?*const fn (VkPhysicalDevice, *VkPhysicalDeviceMemoryProperties) callconv(.c) void = null;

pub fn loadVkSym(comptime T: type, name: [*:0]const u8) ?T {
    const h = vk_handle orelse return null;
    const s = dlsym(h, name) orelse return null;
    return @ptrCast(@alignCast(s));
}

pub fn findMemoryType(type_bits: u32, req_flags: u32) ?u32 {
    const count = @min(vk_mem_props.memoryTypeCount, 32);
    for (0..count) |i| {
        const bit = @as(u32, 1) << @intCast(i);
        if ((type_bits & bit) != 0 and (vk_mem_props.memoryTypes[i].propertyFlags & req_flags) == req_flags) {
            return @intCast(i);
        }
    }
    return null;
}

const VULKAN_LIB_PATHS = [_][*:0]const u8{
    "/usr/lib/libvulkan.so.1",
    "/usr/lib/libvulkan.so",
    "/usr/lib/aarch64-linux-gnu/libvulkan.so.1",
    "/usr/lib/aarch64-linux-gnu/libvulkan.so",
    "/usr/lib/arm-linux-gnueabihf/libvulkan.so.1",
    "/usr/lib/x86_64-linux-gnu/libvulkan.so.1",
    "/usr/lib/x86_64-linux-gnu/libvulkan.so",
    "/usr/lib64/libvulkan.so.1",
    "/usr/lib64/libvulkan.so",
    "/lib/aarch64-linux-gnu/libvulkan.so.1",
    "libvulkan.so.1",
    "libvulkan.so",
};

fn queryDeviceDetails(phys: VkPhysicalDevice) void {
    if (vkGetPhysicalDeviceQueueFamilyPropertiesFn) |qfn| {
        var qcount: u32 = 0;
        qfn(phys, &qcount, null);
        if (qcount > 0) {
            var qprops: [16]VkQueueFamilyProperties = undefined;
            var fetch: u32 = @min(qcount, 16);
            qfn(phys, &fetch, &qprops);
            for (0..fetch) |qi| {
                if ((qprops[qi].queueFlags & VK_QUEUE_COMPUTE_BIT) != 0 and qprops[qi].queueCount > 0) {
                    vk_compute_queue_family = @intCast(qi);
                    vk_has_compute_queue = true;
                    break;
                }
            }
        }
    }
    if (vkGetPhysicalDeviceMemoryPropertiesFn) |mfn| {
        mfn(phys, &vk_mem_props);
        var dev_local_max: u64 = 0;
        var any_max: u64 = 0;
        const hcount = @min(vk_mem_props.memoryHeapCount, 16);
        for (0..hcount) |hi| {
            const hsz = vk_mem_props.memoryHeaps[hi].size;
            any_max = @max(any_max, hsz);
            if ((vk_mem_props.memoryHeaps[hi].flags & VK_MEMORY_HEAP_DEVICE_LOCAL_BIT) != 0) {
                dev_local_max = @max(dev_local_max, hsz);
            }
        }
        const best_sz = if (dev_local_max > 0) dev_local_max else any_max;
        vk_primary_vram_bytes = std.math.cast(usize, best_sz) orelse std.math.maxInt(usize);
    }
}

pub fn initVulkanDriver() bool {
    vk_init_mtx.lock();
    defer vk_init_mtx.unlock();

    if (is_vulkan_initialized) return vk_instance != null;
    is_vulkan_initialized = true;

    for (VULKAN_LIB_PATHS) |path| {
        const h = dlopen(path, RTLD_NOW);
        if (h) |handle| {
            const createInst = dlsym(handle, "vkCreateInstance");
            const destroyInst = dlsym(handle, "vkDestroyInstance");
            const enumDevices = dlsym(handle, "vkEnumeratePhysicalDevices");
            const getProps = dlsym(handle, "vkGetPhysicalDeviceProperties");

            if (createInst != null and enumDevices != null and getProps != null) {
                vkCreateInstanceFn = @ptrCast(@alignCast(createInst));
                vkDestroyInstanceFn = if (destroyInst != null) @ptrCast(@alignCast(destroyInst)) else null;
                vkEnumeratePhysicalDevicesFn = @ptrCast(@alignCast(enumDevices));
                vkGetPhysicalDevicePropertiesFn = @ptrCast(@alignCast(getProps));
                if (dlsym(handle, "vkGetPhysicalDeviceQueueFamilyProperties")) |qf| {
                    vkGetPhysicalDeviceQueueFamilyPropertiesFn = @ptrCast(@alignCast(qf));
                }
                if (dlsym(handle, "vkGetPhysicalDeviceMemoryProperties")) |mf| {
                    vkGetPhysicalDeviceMemoryPropertiesFn = @ptrCast(@alignCast(mf));
                }

                const app_info = VkApplicationInfo{};
                const create_info = VkInstanceCreateInfo{ .pApplicationInfo = &app_info };
                var inst: VkInstance = null;
                if (vkCreateInstanceFn.?(&create_info, null, &inst) == VK_SUCCESS and inst != null) {
                    var dev_count: u32 = 0;
                    if (vkEnumeratePhysicalDevicesFn.?(inst, &dev_count, null) == VK_SUCCESS and dev_count > 0) {
                        var devices: [16]VkPhysicalDevice = undefined;
                        var write_count: u32 = @min(dev_count, 16);
                        const enum_res = vkEnumeratePhysicalDevicesFn.?(inst, &write_count, &devices);
                        if ((enum_res == VK_SUCCESS or enum_res == VK_INCOMPLETE) and write_count > 0) {
                            vk_handle = handle;
                            vk_instance = inst;
                            vk_device_count = dev_count;
                            const actual_count: usize = @min(@as(usize, write_count), devices.len);

                            var best_props: VkPhysicalDeviceProperties = std.mem.zeroes(VkPhysicalDeviceProperties);
                            var best_dev: VkPhysicalDevice = devices[0];
                            var best_is_discrete = false;

                            for (0..actual_count) |i| {
                                var props: VkPhysicalDeviceProperties = std.mem.zeroes(VkPhysicalDeviceProperties);
                                vkGetPhysicalDevicePropertiesFn.?(devices[i], &props);
                                const is_discrete = (props.deviceType == @intFromEnum(VkPhysicalDeviceType.discrete_gpu));
                                if (i == 0 or (is_discrete and !best_is_discrete)) {
                                    best_props = props;
                                    best_dev = devices[i];
                                    best_is_discrete = is_discrete;
                                }
                            }

                            vk_physical_device = best_dev;
                            queryDeviceDetails(best_dev);

                            const name_len = std.mem.indexOfScalar(u8, &best_props.deviceName, 0) orelse 255;
                            const clamped_len = @min(name_len, 255);
                            @memcpy(vk_primary_device_name[0..clamped_len], best_props.deviceName[0..clamped_len]);
                            vk_primary_device_name_len = clamped_len;

                            vk_primary_device_type = switch (best_props.deviceType) {
                                1 => "Integrated GPU",
                                2 => "Discrete GPU",
                                3 => "Virtual GPU",
                                4 => "CPU",
                                else => "Other",
                            };

                            const major = best_props.apiVersion >> 22;
                            const minor = (best_props.apiVersion >> 12) & 0x3FF;
                            const patch = best_props.apiVersion & 0xFFF;
                            const ver_slice = std.fmt.bufPrint(&vk_api_version_str, "{d}.{d}.{d}", .{ major, minor, patch }) catch "1.2.0";
                            vk_api_version_len = ver_slice.len;
                            return true;
                        }
                    }
                    if (vkDestroyInstanceFn) |destroyFn| destroyFn(inst, null);
                }
            }
            _ = dlclose(handle);
        }
    }
    return false;
}

pub fn get_vulkan_device_name() anyerror!Dynamic {
    _ = initVulkanDriver();
    if (vk_primary_device_name_len > 0) return Dynamic.initStr(vk_primary_device_name[0..vk_primary_device_name_len]);
    return Dynamic.initStr("Vulkan Device Unavailable");
}

pub fn get_vulkan_device_count() anyerror!Dynamic {
    _ = initVulkanDriver();
    return Dynamic.initInt(@intCast(vk_device_count));
}

pub fn get_vulkan_device_type() anyerror!Dynamic {
    _ = initVulkanDriver();
    return Dynamic.initStr(vk_primary_device_type);
}

pub fn get_vulkan_api_version() anyerror!Dynamic {
    _ = initVulkanDriver();
    if (vk_api_version_len > 0) return Dynamic.initStr(vk_api_version_str[0..vk_api_version_len]);
    return Dynamic.initStr("None");
}

pub fn is_vulkan_available() anyerror!Dynamic {
    return Dynamic.initBool(initVulkanDriver());
}
