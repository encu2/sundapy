const std = @import("std");
const dynamic = @import("datatype/dynamic.zig");
const Dynamic = dynamic.Dynamic;
const gpu_types = @import("datatype/gpu_types.zig");
const GpuBuffer = gpu_types.GpuBuffer;
const vk = @import("gpu_vulkan.zig");
const abi = @import("gpu_vulkan_abi.zig");
const sync = @import("gpu_sync.zig");

// ============================================================================
// Cleanroom Vulkan 1.2 Compute Pipeline Executor
// vkCreateDevice -> vkGetDeviceQueue -> VkCommandPool -> VkShaderModule -> vkCmdDispatch
// ============================================================================

pub const SPIRV_AFFINE_2X_PLUS_1 = abi.SPIRV_AFFINE_2X_PLUS_1;

pub var vk_device: abi.VkDevice = null;
pub var vk_queue: abi.VkQueue = null;
pub var vk_cmd_pool: abi.VkCommandPool = 0;
var vk_fns: ?abi.VkComputeFns = null;
var compute_ready: bool = false;
var compute_mtx: sync.FutexMutex = .{};

fn loadFns() ?abi.VkComputeFns {
    const F = abi.VkComputeFns;
    return F{
        .createDevice = vk.loadVkSym(@TypeOf(@as(F, undefined).createDevice), "vkCreateDevice") orelse return null,
        .destroyDevice = vk.loadVkSym(@TypeOf(@as(F, undefined).destroyDevice), "vkDestroyDevice") orelse return null,
        .getDeviceQueue = vk.loadVkSym(@TypeOf(@as(F, undefined).getDeviceQueue), "vkGetDeviceQueue") orelse return null,
        .createBuffer = vk.loadVkSym(@TypeOf(@as(F, undefined).createBuffer), "vkCreateBuffer") orelse return null,
        .destroyBuffer = vk.loadVkSym(@TypeOf(@as(F, undefined).destroyBuffer), "vkDestroyBuffer") orelse return null,
        .getBufMemReq = vk.loadVkSym(@TypeOf(@as(F, undefined).getBufMemReq), "vkGetBufferMemoryRequirements") orelse return null,
        .allocMem = vk.loadVkSym(@TypeOf(@as(F, undefined).allocMem), "vkAllocateMemory") orelse return null,
        .freeMem = vk.loadVkSym(@TypeOf(@as(F, undefined).freeMem), "vkFreeMemory") orelse return null,
        .bindBufMem = vk.loadVkSym(@TypeOf(@as(F, undefined).bindBufMem), "vkBindBufferMemory") orelse return null,
        .mapMem = vk.loadVkSym(@TypeOf(@as(F, undefined).mapMem), "vkMapMemory") orelse return null,
        .unmapMem = vk.loadVkSym(@TypeOf(@as(F, undefined).unmapMem), "vkUnmapMemory") orelse return null,
        .createDescSetLayout = vk.loadVkSym(@TypeOf(@as(F, undefined).createDescSetLayout), "vkCreateDescriptorSetLayout") orelse return null,
        .destroyDescSetLayout = vk.loadVkSym(@TypeOf(@as(F, undefined).destroyDescSetLayout), "vkDestroyDescriptorSetLayout") orelse return null,
        .createDescPool = vk.loadVkSym(@TypeOf(@as(F, undefined).createDescPool), "vkCreateDescriptorPool") orelse return null,
        .destroyDescPool = vk.loadVkSym(@TypeOf(@as(F, undefined).destroyDescPool), "vkDestroyDescriptorPool") orelse return null,
        .allocDescSets = vk.loadVkSym(@TypeOf(@as(F, undefined).allocDescSets), "vkAllocateDescriptorSets") orelse return null,
        .updateDescSets = vk.loadVkSym(@TypeOf(@as(F, undefined).updateDescSets), "vkUpdateDescriptorSets") orelse return null,
        .createPipeLayout = vk.loadVkSym(@TypeOf(@as(F, undefined).createPipeLayout), "vkCreatePipelineLayout") orelse return null,
        .destroyPipeLayout = vk.loadVkSym(@TypeOf(@as(F, undefined).destroyPipeLayout), "vkDestroyPipelineLayout") orelse return null,
        .createShaderMod = vk.loadVkSym(@TypeOf(@as(F, undefined).createShaderMod), "vkCreateShaderModule") orelse return null,
        .destroyShaderMod = vk.loadVkSym(@TypeOf(@as(F, undefined).destroyShaderMod), "vkDestroyShaderModule") orelse return null,
        .createComputePipes = vk.loadVkSym(@TypeOf(@as(F, undefined).createComputePipes), "vkCreateComputePipelines") orelse return null,
        .destroyPipe = vk.loadVkSym(@TypeOf(@as(F, undefined).destroyPipe), "vkDestroyPipeline") orelse return null,
        .createCmdPool = vk.loadVkSym(@TypeOf(@as(F, undefined).createCmdPool), "vkCreateCommandPool") orelse return null,
        .destroyCmdPool = vk.loadVkSym(@TypeOf(@as(F, undefined).destroyCmdPool), "vkDestroyCommandPool") orelse return null,
        .allocCmdBufs = vk.loadVkSym(@TypeOf(@as(F, undefined).allocCmdBufs), "vkAllocateCommandBuffers") orelse return null,
        .freeCmdBufs = vk.loadVkSym(@TypeOf(@as(F, undefined).freeCmdBufs), "vkFreeCommandBuffers") orelse return null,
        .beginCmdBuf = vk.loadVkSym(@TypeOf(@as(F, undefined).beginCmdBuf), "vkBeginCommandBuffer") orelse return null,
        .endCmdBuf = vk.loadVkSym(@TypeOf(@as(F, undefined).endCmdBuf), "vkEndCommandBuffer") orelse return null,
        .cmdBindPipe = vk.loadVkSym(@TypeOf(@as(F, undefined).cmdBindPipe), "vkCmdBindPipeline") orelse return null,
        .cmdBindDescSets = vk.loadVkSym(@TypeOf(@as(F, undefined).cmdBindDescSets), "vkCmdBindDescriptorSets") orelse return null,
        .cmdDispatch = vk.loadVkSym(@TypeOf(@as(F, undefined).cmdDispatch), "vkCmdDispatch") orelse return null,
        .queueSubmit = vk.loadVkSym(@TypeOf(@as(F, undefined).queueSubmit), "vkQueueSubmit") orelse return null,
        .queueWaitIdle = vk.loadVkSym(@TypeOf(@as(F, undefined).queueWaitIdle), "vkQueueWaitIdle") orelse return null,
    };
}

pub fn initCompute() bool {
    compute_mtx.lock();
    defer compute_mtx.unlock();
    if (compute_ready) return true;
    if (!vk.initVulkanDriver() or vk.vk_physical_device == null or !vk.vk_has_compute_queue) return false;

    const fns = loadFns() orelse return false;
    const prio: f32 = 1.0;
    const qci = abi.VkDeviceQueueCreateInfo{ .queueFamilyIndex = vk.vk_compute_queue_family, .pQueuePriorities = &prio };
    const dci = abi.VkDeviceCreateInfo{ .pQueueCreateInfos = &qci };
    if (fns.createDevice(vk.vk_physical_device, &dci, null, &vk_device) != vk.VK_SUCCESS or vk_device == null) return false;
    fns.getDeviceQueue(vk_device, vk.vk_compute_queue_family, 0, &vk_queue);

    const cpci = abi.VkCommandPoolCreateInfo{ .queueFamilyIndex = vk.vk_compute_queue_family };
    if (fns.createCmdPool(vk_device, &cpci, null, &vk_cmd_pool) != vk.VK_SUCCESS) {
        fns.destroyDevice(vk_device, null);
        vk_device = null;
        return false;
    }
    vk_fns = fns;
    compute_ready = true;
    return true;
}

/// Dispatch a SPIR-V 1.0+ compute shader on a host-visible storage buffer (binding 0, set 0).
pub fn dispatchSingleBufferSpirv(spirv_words: []const u32, data: []f32, gx: u32, gy: u32, gz: u32) !void {
    if (spirv_words.len < 5 or spirv_words[0] != 0x07230203) return error.InvalidSpirv;
    if (data.len == 0) return;
    if (!initCompute()) return error.VulkanUnavailable;

    compute_mtx.lock();
    defer compute_mtx.unlock();
    const fns = vk_fns orelse return error.VulkanUnavailable;
    const dev = vk_device orelse return error.VulkanUnavailable;
    const byte_len: u64 = @intCast(data.len * @sizeOf(f32));

    var buf: abi.VkBuffer = 0;
    const bci = abi.VkBufferCreateInfo{ .size = byte_len };
    if (fns.createBuffer(dev, &bci, null, &buf) != vk.VK_SUCCESS) return error.VulkanBufferFailed;
    defer fns.destroyBuffer(dev, buf, null);

    var req: abi.VkMemoryRequirements = .{};
    fns.getBufMemReq(dev, buf, &req);
    const mtype = vk.findMemoryType(req.memoryTypeBits, vk.VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | vk.VK_MEMORY_PROPERTY_HOST_COHERENT_BIT) orelse return error.VulkanNoMemoryType;

    var mem: abi.VkDeviceMemory = 0;
    const mai = abi.VkMemoryAllocateInfo{ .allocationSize = req.size, .memoryTypeIndex = mtype };
    if (fns.allocMem(dev, &mai, null, &mem) != vk.VK_SUCCESS) return error.VulkanAllocFailed;
    defer fns.freeMem(dev, mem, null);
    if (fns.bindBufMem(dev, buf, mem, 0) != vk.VK_SUCCESS) return error.VulkanBindFailed;

    var mapped: ?*anyopaque = null;
    if (fns.mapMem(dev, mem, 0, byte_len, 0, &mapped) != vk.VK_SUCCESS or mapped == null) return error.VulkanMapFailed;
    @memcpy(@as([*]u8, @ptrCast(mapped.?))[0..@intCast(byte_len)], std.mem.sliceAsBytes(data));
    fns.unmapMem(dev, mem);

    const bind0 = [_]abi.VkDescriptorSetLayoutBinding{.{ .binding = 0 }};
    var dsl: abi.VkDescriptorSetLayout = 0;
    const dsl_ci = abi.VkDescriptorSetLayoutCreateInfo{ .bindingCount = 1, .pBindings = &bind0 };
    if (fns.createDescSetLayout(dev, &dsl_ci, null, &dsl) != vk.VK_SUCCESS) return error.VulkanLayoutFailed;
    defer fns.destroyDescSetLayout(dev, dsl, null);

    const psize = abi.VkDescriptorPoolSize{ .descriptorCount = 1 };
    var dpool: abi.VkDescriptorPool = 0;
    const dp_ci = abi.VkDescriptorPoolCreateInfo{ .pPoolSizes = &psize };
    if (fns.createDescPool(dev, &dp_ci, null, &dpool) != vk.VK_SUCCESS) return error.VulkanPoolFailed;
    defer fns.destroyDescPool(dev, dpool, null);

    var dset: abi.VkDescriptorSet = 0;
    const ds_ai = abi.VkDescriptorSetAllocateInfo{ .descriptorPool = dpool, .pSetLayouts = &dsl };
    if (fns.allocDescSets(dev, &ds_ai, &dset) != vk.VK_SUCCESS) return error.VulkanDescSetFailed;

    const dbi = abi.VkDescriptorBufferInfo{ .buffer = buf, .range = byte_len };
    const wds = [_]abi.VkWriteDescriptorSet{.{ .dstSet = dset, .dstBinding = 0, .pBufferInfo = &dbi }};
    fns.updateDescSets(dev, 1, &wds, 0, null);

    var playout: abi.VkPipelineLayout = 0;
    const pl_ci = abi.VkPipelineLayoutCreateInfo{ .pSetLayouts = &dsl };
    if (fns.createPipeLayout(dev, &pl_ci, null, &playout) != vk.VK_SUCCESS) return error.VulkanPipeLayoutFailed;
    defer fns.destroyPipeLayout(dev, playout, null);

    var smod: abi.VkShaderModule = 0;
    const sm_ci = abi.VkShaderModuleCreateInfo{ .codeSize = spirv_words.len * 4, .pCode = spirv_words.ptr };
    if (fns.createShaderMod(dev, &sm_ci, null, &smod) != vk.VK_SUCCESS) return error.VulkanShaderFailed;
    defer fns.destroyShaderMod(dev, smod, null);

    var pipe: abi.VkPipeline = 0;
    const cp_ci = abi.VkComputePipelineCreateInfo{ .stage = .{ .module = smod }, .layout = playout };
    if (fns.createComputePipes(dev, 0, 1, &cp_ci, null, &pipe) != vk.VK_SUCCESS) return error.VulkanPipelineFailed;
    defer fns.destroyPipe(dev, pipe, null);

    var cmd: abi.VkCommandBuffer = null;
    const cb_ai = abi.VkCommandBufferAllocateInfo{ .commandPool = vk_cmd_pool };
    if (fns.allocCmdBufs(dev, &cb_ai, &cmd) != vk.VK_SUCCESS) return error.VulkanCmdAllocFailed;
    defer fns.freeCmdBufs(dev, vk_cmd_pool, 1, &cmd);

    const bi = abi.VkCommandBufferBeginInfo{};
    if (fns.beginCmdBuf(cmd, &bi) != vk.VK_SUCCESS) return error.VulkanCmdBeginFailed;
    fns.cmdBindPipe(cmd, abi.VK_PIPELINE_BIND_POINT_COMPUTE, pipe);
    fns.cmdBindDescSets(cmd, abi.VK_PIPELINE_BIND_POINT_COMPUTE, playout, 0, 1, &dset, 0, null);
    fns.cmdDispatch(cmd, gx, gy, gz);
    if (fns.endCmdBuf(cmd) != vk.VK_SUCCESS) return error.VulkanCmdEndFailed;

    const si = abi.VkSubmitInfo{ .pCommandBuffers = &cmd };
    if (fns.queueSubmit(vk_queue, 1, &si, 0) != vk.VK_SUCCESS) return error.VulkanSubmitFailed;
    if (fns.queueWaitIdle(vk_queue) != vk.VK_SUCCESS) return error.VulkanWaitFailed;

    if (fns.mapMem(dev, mem, 0, byte_len, 0, &mapped) != vk.VK_SUCCESS or mapped == null) return error.VulkanMapFailed;
    @memcpy(std.mem.sliceAsBytes(data), @as([*]const u8, @ptrCast(mapped.?))[0..@intCast(byte_len)]);
    fns.unmapMem(dev, mem);
}

pub fn vulkan_compute_init() anyerror!Dynamic {
    return Dynamic.initBool(initCompute());
}

pub fn vulkan_dispatch_builtin(buf_dyn: Dynamic) anyerror!Dynamic {
    if (buf_dyn.value != .gpu_buffer_type) return error.TypeError;
    const buf: *GpuBuffer = @ptrCast(@alignCast(buf_dyn.value.gpu_buffer_type));
    if (initCompute()) {
        try dispatchSingleBufferSpirv(&SPIRV_AFFINE_2X_PLUS_1, buf.data, @intCast(buf.data.len), 1, 1);
        return Dynamic.initStr("vulkan");
    }
    for (buf.data) |*v| v.* = v.* * 2.0 + 1.0;
    return Dynamic.initStr("cpu_fallback");
}

test "Vulkan Compute SPIR-V dispatch on live GPU or graceful fallback" {
    try std.testing.expectEqual(@as(u32, 0x07230203), SPIRV_AFFINE_2X_PLUS_1[0]);
    var data = [_]f32{ 1.0, 2.5, -3.0, 10.0, 0.0, 42.0, 7.25, 100.0 };
    if (initCompute()) {
        try dispatchSingleBufferSpirv(&SPIRV_AFFINE_2X_PLUS_1, &data, data.len, 1, 1);
        const expected = [_]f32{ 3.0, 6.0, -5.0, 21.0, 1.0, 85.0, 15.5, 201.0 };
        for (expected, data) |e, a| try std.testing.expectApproxEqAbs(e, a, 1e-5);
    }
}
