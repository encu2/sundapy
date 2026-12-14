const vk = @import("gpu_vulkan.zig");

// ============================================================================
// Cleanroom Vulkan 1.2 Compute C-ABI Handles, Structs & Built-in SPIR-V Shader
// Zero Vulkan SDK headers required; 32/64-bit ABI-accurate non-dispatchable u64
// ============================================================================

pub const VkDevice = ?*anyopaque;
pub const VkQueue = ?*anyopaque;
pub const VkCommandBuffer = ?*anyopaque;
pub const VkBuffer = u64;
pub const VkDeviceMemory = u64;
pub const VkShaderModule = u64;
pub const VkDescriptorSetLayout = u64;
pub const VkDescriptorPool = u64;
pub const VkDescriptorSet = u64;
pub const VkPipelineLayout = u64;
pub const VkPipeline = u64;
pub const VkPipelineCache = u64;
pub const VkCommandPool = u64;
pub const VkFence = u64;

pub const VK_STYPE_DEVICE_QUEUE_CREATE_INFO: c_int = 2;
pub const VK_STYPE_DEVICE_CREATE_INFO: c_int = 3;
pub const VK_STYPE_SUBMIT_INFO: c_int = 4;
pub const VK_STYPE_MEMORY_ALLOCATE_INFO: c_int = 5;
pub const VK_STYPE_BUFFER_CREATE_INFO: c_int = 12;
pub const VK_STYPE_SHADER_MODULE_CREATE_INFO: c_int = 16;
pub const VK_STYPE_PIPELINE_SHADER_STAGE_CREATE_INFO: c_int = 18;
pub const VK_STYPE_COMPUTE_PIPELINE_CREATE_INFO: c_int = 29;
pub const VK_STYPE_PIPELINE_LAYOUT_CREATE_INFO: c_int = 30;
pub const VK_STYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO: c_int = 32;
pub const VK_STYPE_DESCRIPTOR_POOL_CREATE_INFO: c_int = 33;
pub const VK_STYPE_DESCRIPTOR_SET_ALLOCATE_INFO: c_int = 34;
pub const VK_STYPE_WRITE_DESCRIPTOR_SET: c_int = 35;
pub const VK_STYPE_COMMAND_POOL_CREATE_INFO: c_int = 39;
pub const VK_STYPE_COMMAND_BUFFER_ALLOCATE_INFO: c_int = 40;
pub const VK_STYPE_COMMAND_BUFFER_BEGIN_INFO: c_int = 42;

pub const VK_BUFFER_USAGE_STORAGE_BUFFER_BIT: u32 = 0x20;
pub const VK_DESCRIPTOR_TYPE_STORAGE_BUFFER: u32 = 7;
pub const VK_SHADER_STAGE_COMPUTE_BIT: u32 = 0x20;
pub const VK_PIPELINE_BIND_POINT_COMPUTE: u32 = 1;
pub const VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT: u32 = 1;
pub const VK_COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER_BIT: u32 = 2;
pub const VK_WHOLE_SIZE: u64 = 0xFFFF_FFFF_FFFF_FFFF;

pub const VkDeviceQueueCreateInfo = extern struct {
    sType: c_int = VK_STYPE_DEVICE_QUEUE_CREATE_INFO,
    pNext: ?*const anyopaque = null,
    flags: u32 = 0,
    queueFamilyIndex: u32 = 0,
    queueCount: u32 = 1,
    pQueuePriorities: *const f32,
};

pub const VkDeviceCreateInfo = extern struct {
    sType: c_int = VK_STYPE_DEVICE_CREATE_INFO,
    pNext: ?*const anyopaque = null,
    flags: u32 = 0,
    queueCreateInfoCount: u32 = 1,
    pQueueCreateInfos: *const VkDeviceQueueCreateInfo,
    enabledLayerCount: u32 = 0,
    ppEnabledLayerNames: ?*const anyopaque = null,
    enabledExtensionCount: u32 = 0,
    ppEnabledExtensionNames: ?*const anyopaque = null,
    pEnabledFeatures: ?*const anyopaque = null,
};

pub const VkBufferCreateInfo = extern struct {
    sType: c_int = VK_STYPE_BUFFER_CREATE_INFO,
    pNext: ?*const anyopaque = null,
    flags: u32 = 0,
    size: u64,
    usage: u32 = VK_BUFFER_USAGE_STORAGE_BUFFER_BIT,
    sharingMode: u32 = 0,
    queueFamilyIndexCount: u32 = 0,
    pQueueFamilyIndices: ?*const u32 = null,
};

pub const VkMemoryRequirements = extern struct {
    size: u64 = 0,
    alignment: u64 = 0,
    memoryTypeBits: u32 = 0,
    _pad: u32 = 0,
};

pub const VkMemoryAllocateInfo = extern struct {
    sType: c_int = VK_STYPE_MEMORY_ALLOCATE_INFO,
    pNext: ?*const anyopaque = null,
    allocationSize: u64,
    memoryTypeIndex: u32,
};

pub const VkDescriptorSetLayoutBinding = extern struct {
    binding: u32,
    descriptorType: u32 = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER,
    descriptorCount: u32 = 1,
    stageFlags: u32 = VK_SHADER_STAGE_COMPUTE_BIT,
    pImmutableSamplers: ?*const anyopaque = null,
};

pub const VkDescriptorSetLayoutCreateInfo = extern struct {
    sType: c_int = VK_STYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO,
    pNext: ?*const anyopaque = null,
    flags: u32 = 0,
    bindingCount: u32,
    pBindings: [*]const VkDescriptorSetLayoutBinding,
};

pub const VkDescriptorPoolSize = extern struct {
    @"type": u32 = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER,
    descriptorCount: u32,
};

pub const VkDescriptorPoolCreateInfo = extern struct {
    sType: c_int = VK_STYPE_DESCRIPTOR_POOL_CREATE_INFO,
    pNext: ?*const anyopaque = null,
    flags: u32 = 0,
    maxSets: u32 = 1,
    poolSizeCount: u32 = 1,
    pPoolSizes: *const VkDescriptorPoolSize,
};

pub const VkDescriptorSetAllocateInfo = extern struct {
    sType: c_int = VK_STYPE_DESCRIPTOR_SET_ALLOCATE_INFO,
    pNext: ?*const anyopaque = null,
    descriptorPool: VkDescriptorPool,
    descriptorSetCount: u32 = 1,
    pSetLayouts: *const VkDescriptorSetLayout,
};

pub const VkDescriptorBufferInfo = extern struct {
    buffer: VkBuffer,
    offset: u64 = 0,
    range: u64 = VK_WHOLE_SIZE,
};

pub const VkWriteDescriptorSet = extern struct {
    sType: c_int = VK_STYPE_WRITE_DESCRIPTOR_SET,
    pNext: ?*const anyopaque = null,
    dstSet: VkDescriptorSet,
    dstBinding: u32,
    dstArrayElement: u32 = 0,
    descriptorCount: u32 = 1,
    descriptorType: u32 = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER,
    pImageInfo: ?*const anyopaque = null,
    pBufferInfo: *const VkDescriptorBufferInfo,
    pTexelBufferView: ?*const anyopaque = null,
};

pub const VkPipelineLayoutCreateInfo = extern struct {
    sType: c_int = VK_STYPE_PIPELINE_LAYOUT_CREATE_INFO,
    pNext: ?*const anyopaque = null,
    flags: u32 = 0,
    setLayoutCount: u32 = 1,
    pSetLayouts: *const VkDescriptorSetLayout,
    pushConstantRangeCount: u32 = 0,
    pPushConstantRanges: ?*const anyopaque = null,
};

pub const VkShaderModuleCreateInfo = extern struct {
    sType: c_int = VK_STYPE_SHADER_MODULE_CREATE_INFO,
    pNext: ?*const anyopaque = null,
    flags: u32 = 0,
    codeSize: usize,
    pCode: [*]const u32,
};

pub const VkPipelineShaderStageCreateInfo = extern struct {
    sType: c_int = VK_STYPE_PIPELINE_SHADER_STAGE_CREATE_INFO,
    pNext: ?*const anyopaque = null,
    flags: u32 = 0,
    stage: u32 = VK_SHADER_STAGE_COMPUTE_BIT,
    module: VkShaderModule,
    pName: [*:0]const u8 = "main",
    pSpecializationInfo: ?*const anyopaque = null,
};

pub const VkComputePipelineCreateInfo = extern struct {
    sType: c_int = VK_STYPE_COMPUTE_PIPELINE_CREATE_INFO,
    pNext: ?*const anyopaque = null,
    flags: u32 = 0,
    stage: VkPipelineShaderStageCreateInfo,
    layout: VkPipelineLayout,
    basePipelineHandle: VkPipeline = 0,
    basePipelineIndex: i32 = -1,
};

pub const VkCommandPoolCreateInfo = extern struct {
    sType: c_int = VK_STYPE_COMMAND_POOL_CREATE_INFO,
    pNext: ?*const anyopaque = null,
    flags: u32 = VK_COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER_BIT,
    queueFamilyIndex: u32,
};

pub const VkCommandBufferAllocateInfo = extern struct {
    sType: c_int = VK_STYPE_COMMAND_BUFFER_ALLOCATE_INFO,
    pNext: ?*const anyopaque = null,
    commandPool: VkCommandPool,
    level: u32 = 0,
    commandBufferCount: u32 = 1,
};

pub const VkCommandBufferBeginInfo = extern struct {
    sType: c_int = VK_STYPE_COMMAND_BUFFER_BEGIN_INFO,
    pNext: ?*const anyopaque = null,
    flags: u32 = VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT,
    pInheritanceInfo: ?*const anyopaque = null,
};

pub const VkSubmitInfo = extern struct {
    sType: c_int = VK_STYPE_SUBMIT_INFO,
    pNext: ?*const anyopaque = null,
    waitSemaphoreCount: u32 = 0,
    pWaitSemaphores: ?*const u64 = null,
    pWaitDstStageMask: ?*const u32 = null,
    commandBufferCount: u32 = 1,
    pCommandBuffers: *const VkCommandBuffer,
    signalSemaphoreCount: u32 = 0,
    pSignalSemaphores: ?*const u64 = null,
};

pub const VkComputeFns = struct {
    createDevice: *const fn (vk.VkPhysicalDevice, *const VkDeviceCreateInfo, ?*anyopaque, *VkDevice) callconv(.c) vk.VkResult,
    destroyDevice: *const fn (VkDevice, ?*anyopaque) callconv(.c) void,
    getDeviceQueue: *const fn (VkDevice, u32, u32, *VkQueue) callconv(.c) void,
    createBuffer: *const fn (VkDevice, *const VkBufferCreateInfo, ?*anyopaque, *VkBuffer) callconv(.c) vk.VkResult,
    destroyBuffer: *const fn (VkDevice, VkBuffer, ?*anyopaque) callconv(.c) void,
    getBufMemReq: *const fn (VkDevice, VkBuffer, *VkMemoryRequirements) callconv(.c) void,
    allocMem: *const fn (VkDevice, *const VkMemoryAllocateInfo, ?*anyopaque, *VkDeviceMemory) callconv(.c) vk.VkResult,
    freeMem: *const fn (VkDevice, VkDeviceMemory, ?*anyopaque) callconv(.c) void,
    bindBufMem: *const fn (VkDevice, VkBuffer, VkDeviceMemory, u64) callconv(.c) vk.VkResult,
    mapMem: *const fn (VkDevice, VkDeviceMemory, u64, u64, u32, *?*anyopaque) callconv(.c) vk.VkResult,
    unmapMem: *const fn (VkDevice, VkDeviceMemory) callconv(.c) void,
    createDescSetLayout: *const fn (VkDevice, *const VkDescriptorSetLayoutCreateInfo, ?*anyopaque, *VkDescriptorSetLayout) callconv(.c) vk.VkResult,
    destroyDescSetLayout: *const fn (VkDevice, VkDescriptorSetLayout, ?*anyopaque) callconv(.c) void,
    createDescPool: *const fn (VkDevice, *const VkDescriptorPoolCreateInfo, ?*anyopaque, *VkDescriptorPool) callconv(.c) vk.VkResult,
    destroyDescPool: *const fn (VkDevice, VkDescriptorPool, ?*anyopaque) callconv(.c) void,
    allocDescSets: *const fn (VkDevice, *const VkDescriptorSetAllocateInfo, *VkDescriptorSet) callconv(.c) vk.VkResult,
    updateDescSets: *const fn (VkDevice, u32, [*]const VkWriteDescriptorSet, u32, ?*const anyopaque) callconv(.c) void,
    createPipeLayout: *const fn (VkDevice, *const VkPipelineLayoutCreateInfo, ?*anyopaque, *VkPipelineLayout) callconv(.c) vk.VkResult,
    destroyPipeLayout: *const fn (VkDevice, VkPipelineLayout, ?*anyopaque) callconv(.c) void,
    createShaderMod: *const fn (VkDevice, *const VkShaderModuleCreateInfo, ?*anyopaque, *VkShaderModule) callconv(.c) vk.VkResult,
    destroyShaderMod: *const fn (VkDevice, VkShaderModule, ?*anyopaque) callconv(.c) void,
    createComputePipes: *const fn (VkDevice, VkPipelineCache, u32, *const VkComputePipelineCreateInfo, ?*anyopaque, *VkPipeline) callconv(.c) vk.VkResult,
    destroyPipe: *const fn (VkDevice, VkPipeline, ?*anyopaque) callconv(.c) void,
    createCmdPool: *const fn (VkDevice, *const VkCommandPoolCreateInfo, ?*anyopaque, *VkCommandPool) callconv(.c) vk.VkResult,
    destroyCmdPool: *const fn (VkDevice, VkCommandPool, ?*anyopaque) callconv(.c) void,
    allocCmdBufs: *const fn (VkDevice, *const VkCommandBufferAllocateInfo, *VkCommandBuffer) callconv(.c) vk.VkResult,
    freeCmdBufs: *const fn (VkDevice, VkCommandPool, u32, *const VkCommandBuffer) callconv(.c) void,
    beginCmdBuf: *const fn (VkCommandBuffer, *const VkCommandBufferBeginInfo) callconv(.c) vk.VkResult,
    endCmdBuf: *const fn (VkCommandBuffer) callconv(.c) vk.VkResult,
    cmdBindPipe: *const fn (VkCommandBuffer, u32, VkPipeline) callconv(.c) void,
    cmdBindDescSets: *const fn (VkCommandBuffer, u32, VkPipelineLayout, u32, u32, *const VkDescriptorSet, u32, ?*const u32) callconv(.c) void,
    cmdDispatch: *const fn (VkCommandBuffer, u32, u32, u32) callconv(.c) void,
    queueSubmit: *const fn (VkQueue, u32, *const VkSubmitInfo, VkFence) callconv(.c) vk.VkResult,
    queueWaitIdle: *const fn (VkQueue) callconv(.c) vk.VkResult,
};

/// Cleanroom SPIR-V 1.0 compute shader: `data[gl_GlobalInvocationID.x] = data[i] * 2.0 + 1.0`.
pub const SPIRV_AFFINE_2X_PLUS_1 = [_]u32{
    0x07230203, 0x00010000, 0x00000000, 32, 0,
    (2 << 16) | 17, 1,
    (3 << 16) | 14, 0, 1,
    (6 << 16) | 15, 5, 20, 0x6E69616D, 0, 6,
    (6 << 16) | 16, 20, 17, 1, 1, 1,
    (4 << 16) | 71, 6, 11, 28,
    (4 << 16) | 71, 8, 6, 4,
    (5 << 16) | 72, 9, 0, 35, 0,
    (3 << 16) | 71, 9, 3,
    (4 << 16) | 71, 11, 34, 0,
    (4 << 16) | 71, 11, 33, 0,
    (2 << 16) | 19, 1,
    (3 << 16) | 33, 2, 1,
    (4 << 16) | 21, 3, 32, 0,
    (4 << 16) | 23, 4, 3, 3,
    (4 << 16) | 32, 5, 1, 4,
    (4 << 16) | 59, 5, 6, 1,
    (3 << 16) | 22, 7, 32,
    (3 << 16) | 29, 8, 7,
    (3 << 16) | 30, 9, 8,
    (4 << 16) | 32, 10, 2, 9,
    (4 << 16) | 59, 10, 11, 2,
    (4 << 16) | 32, 12, 1, 3,
    (4 << 16) | 32, 13, 2, 7,
    (4 << 16) | 43, 3, 14, 0,
    (4 << 16) | 43, 7, 15, 0x40000000,
    (4 << 16) | 43, 7, 16, 0x3F800000,
    (5 << 16) | 54, 1, 20, 0, 2,
    (2 << 16) | 248, 21,
    (5 << 16) | 65, 12, 22, 6, 14,
    (4 << 16) | 61, 3, 23, 22,
    (6 << 16) | 65, 13, 24, 11, 14, 23,
    (4 << 16) | 61, 7, 25, 24,
    (5 << 16) | 133, 7, 26, 25, 15,
    (5 << 16) | 129, 7, 27, 26, 16,
    (3 << 16) | 62, 24, 27,
    (1 << 16) | 253,
    (1 << 16) | 56,
};
