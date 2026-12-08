const std = @import("std");
const builtin = @import("builtin");

pub const VkResult = enum(i32) {
    VK_SUCCESS = 0,
    VK_NOT_READY = 1,
    VK_TIMEOUT = 2,
    VK_EVENT_SET = 3,
    VK_EVENT_RESET = 4,
    VK_INCOMPLETE = 5,
    VK_ERROR_OUT_OF_HOST_MEMORY = -1,
    VK_ERROR_OUT_OF_DEVICE_MEMORY = -2,
    VK_ERROR_INITIALIZATION_FAILED = -3,
    VK_ERROR_DEVICE_LOST = -4,
    VK_ERROR_MEMORY_MAP_FAILED = -5,
    VK_ERROR_LAYER_NOT_PRESENT = -6,
    VK_ERROR_EXTENSION_NOT_PRESENT = -7,
    VK_ERROR_FEATURE_NOT_PRESENT = -8,
    VK_ERROR_INCOMPATIBLE_DRIVER = -9,
    VK_ERROR_TOO_MANY_OBJECTS = -10,
    VK_ERROR_FORMAT_NOT_SUPPORTED = -11,
    VK_ERROR_FRAGMENTED_POOL = -12,
    VK_ERROR_UNKNOWN = -13,
    _,
};

pub const VkStructureType = enum(u32) {
    VK_STRUCTURE_TYPE_APPLICATION_INFO = 0,
    VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO = 1,
    VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO = 2,
    VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO = 3,
    VK_STRUCTURE_TYPE_SUBMIT_INFO = 4,
    VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO = 5,
    VK_STRUCTURE_TYPE_MAPPED_MEMORY_RANGE = 6,
    VK_STRUCTURE_TYPE_BIND_SPARSE_INFO = 7,
    VK_STRUCTURE_TYPE_FENCE_CREATE_INFO = 8,
    VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO = 9,
    VK_STRUCTURE_TYPE_EVENT_CREATE_INFO = 10,
    VK_STRUCTURE_TYPE_QUERY_POOL_CREATE_INFO = 11,
    VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO = 12,
    VK_STRUCTURE_TYPE_BUFFER_VIEW_CREATE_INFO = 13,
    VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO = 14,
    VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO = 15,
    VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO = 16,
    VK_STRUCTURE_TYPE_PIPELINE_CACHE_CREATE_INFO = 17,
    VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO = 18,
    VK_STRUCTURE_TYPE_COMPUTE_PIPELINE_CREATE_INFO = 29,
    VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO = 32,
    VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO = 30,
    VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO = 39,
    VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO = 40,
    VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO = 42,
    _,
};

pub const VkPhysicalDeviceType = enum(u32) {
    other = 0,
    integrated_gpu = 1,
    discrete_gpu = 2,
    virtual_gpu = 3,
    cpu = 4,
    _,
};

pub const VK_MAX_PHYSICAL_DEVICE_NAME_SIZE: usize = 256;
pub const VK_UUID_SIZE: usize = 16;

pub const VkPhysicalDeviceLimits = extern struct {
    maxImageDimension1D: u32,
    maxImageDimension2D: u32,
    maxImageDimension3D: u32,
    maxImageDimensionCube: u32,
    maxImageArrayLayers: u32,
    maxTexelBufferElements: u32,
    maxUniformBufferRange: u32,
    maxStorageBufferRange: u32,
    maxPushConstantsSize: u32,
    maxMemoryAllocationCount: u32,
    maxSamplerAllocationCount: u32,
    bufferImageGranularity: u64,
    sparseAddressSpaceSize: u64,
    maxBoundDescriptorSets: u32,
    maxPerStageDescriptorSamplers: u32,
    maxPerStageDescriptorUniformBuffers: u32,
    maxPerStageDescriptorStorageBuffers: u32,
    maxPerStageDescriptorSampledImages: u32,
    maxPerStageDescriptorStorageImages: u32,
    maxPerStageDescriptorInputAttachments: u32,
    maxPerStageResources: u32,
    maxDescriptorSetSamplers: u32,
    maxDescriptorSetUniformBuffers: u32,
    maxDescriptorSetUniformBuffersDynamic: u32,
    maxDescriptorSetStorageBuffers: u32,
    maxDescriptorSetStorageBuffersDynamic: u32,
    maxDescriptorSetSampledImages: u32,
    maxDescriptorSetStorageImages: u32,
    maxDescriptorSetInputAttachments: u32,
    maxVertexInputAttributes: u32,
    maxVertexInputBindings: u32,
    maxVertexInputAttributeOffset: u32,
    maxVertexInputBindingStride: u32,
    maxVertexOutputComponents: u32,
    maxTessellationGenerationLevel: u32,
    maxTessellationPatchSize: u32,
    maxTessellationControlPerVertexInputComponents: u32,
    maxTessellationControlPerVertexOutputComponents: u32,
    maxTessellationControlPerPatchOutputComponents: u32,
    maxTessellationControlTotalOutputComponents: u32,
    maxTessellationEvaluationInputComponents: u32,
    maxTessellationEvaluationOutputComponents: u32,
    maxGeometryShaderInvocations: u32,
    maxGeometryInputComponents: u32,
    maxGeometryOutputComponents: u32,
    maxGeometryOutputVertices: u32,
    maxGeometryTotalOutputComponents: u32,
    maxFragmentInputComponents: u32,
    maxFragmentOutputAttachments: u32,
    maxFragmentDualSrcAttachments: u32,
    maxFragmentCombinedOutputResources: u32,
    maxComputeSharedMemorySize: u32,
    maxComputeWorkGroupCount: [3]u32,
    maxComputeWorkGroupInvocations: u32,
    maxComputeWorkGroupSize: [3]u32,
    subPixelPrecisionBits: u32,
    subTexelPrecisionBits: u32,
    mipmapPrecisionBits: u32,
    maxDrawIndexedIndexValue: u32,
    maxDrawIndirectCount: u32,
    maxSamplerLodBias: f32,
    maxSamplerAnisotropy: f32,
    maxViewports: u32,
    maxViewportDimensions: [2]u32,
    viewportBoundsRange: [2]f32,
    viewportSubPixelBits: u32,
    minMemoryMapAlignment: usize,
    minTexelBufferOffsetAlignment: u64,
    minUniformBufferOffsetAlignment: u64,
    minStorageBufferOffsetAlignment: u64,
    minTexelOffset: i32,
    maxTexelOffset: u32,
    minTexelGatherOffset: i32,
    maxTexelGatherOffset: u32,
    minInterpolationOffset: f32,
    maxInterpolationOffset: f32,
    subPixelInterpolationOffsetBits: u32,
    maxFramebufferWidth: u32,
    maxFramebufferHeight: u32,
    maxFramebufferLayers: u32,
    framebufferColorSampleCounts: u32,
    framebufferDepthSampleCounts: u32,
    framebufferStencilSampleCounts: u32,
    framebufferNoAttachmentsSampleCounts: u32,
    maxColorAttachments: u32,
    sampledImageColorSampleCounts: u32,
    sampledImageIntegerSampleCounts: u32,
    sampledImageDepthSampleCounts: u32,
    sampledImageStencilSampleCounts: u32,
    storageImageSampleCounts: u32,
    maxSampleMaskWords: u32,
    timestampComputeAndGraphics: u32,
    timestampPeriod: f32,
    maxClipDistances: u32,
    maxCullDistances: u32,
    maxCombinedClipAndCullDistances: u32,
    discreteQueuePriorities: u32,
    pointSizeRange: [2]f32,
    lineWidthRange: [2]f32,
    pointSizeGranularity: f32,
    lineWidthGranularity: f32,
    strictLines: u32,
    standardSampleLocations: u32,
    optimalBufferCopyOffsetAlignment: u64,
    optimalBufferCopyRowPitchAlignment: u64,
    nonCoherentAtomSize: u64,
};

pub const VkPhysicalDeviceSparseProperties = extern struct {
    residencyStandard2DBlockShape: u32,
    residencyStandard2DMultisampleBlockShape: u32,
    residencyStandard3DBlockShape: u32,
    residencyAlignedMipSize: u32,
    residencyNonResidentStrict: u32,
};

pub const VkPhysicalDeviceProperties = extern struct {
    apiVersion: u32,
    driverVersion: u32,
    vendorID: u32,
    deviceID: u32,
    deviceType: VkPhysicalDeviceType,
    deviceName: [VK_MAX_PHYSICAL_DEVICE_NAME_SIZE]u8,
    pipelineCacheUUID: [VK_UUID_SIZE]u8,
    limits: VkPhysicalDeviceLimits,
    sparseProperties: VkPhysicalDeviceSparseProperties,
};

pub const VkExtent3D = extern struct {
    width: u32,
    height: u32,
    depth: u32,
};

pub const VkQueueFamilyProperties = extern struct {
    queueFlags: u32,
    queueCount: u32,
    timestampValidBits: u32,
    minImageTransferGranularity: VkExtent3D,
};

pub const VK_QUEUE_GRAPHICS_BIT: u32 = 0x00000001;
pub const VK_QUEUE_COMPUTE_BIT: u32 = 0x00000002;
pub const VK_QUEUE_TRANSFER_BIT: u32 = 0x00000004;

pub const VkApplicationInfo = extern struct {
    sType: VkStructureType = .VK_STRUCTURE_TYPE_APPLICATION_INFO,
    pNext: ?*const anyopaque = null,
    pApplicationName: ?[*:0]const u8 = "convP",
    applicationVersion: u32 = 1,
    pEngineName: ?[*:0]const u8 = "convP",
    engineVersion: u32 = 1,
    apiVersion: u32 = (1 << 22) | (0 << 12) | 0,
};

pub const VkInstanceCreateInfo = extern struct {
    sType: VkStructureType = .VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO,
    pNext: ?*const anyopaque = null,
    flags: u32 = 0,
    pApplicationInfo: ?*const VkApplicationInfo = null,
    enabledLayerCount: u32 = 0,
    ppEnabledLayerNames: ?[*]const [*:0]const u8 = null,
    enabledExtensionCount: u32 = 0,
    ppEnabledExtensionNames: ?[*]const [*:0]const u8 = null,
};

pub const VkDeviceQueueCreateInfo = extern struct {
    sType: VkStructureType = .VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO,
    pNext: ?*const anyopaque = null,
    flags: u32 = 0,
    queueFamilyIndex: u32 = 0,
    queueCount: u32 = 1,
    pQueuePriorities: [*]const f32,
};

pub const VkDeviceCreateInfo = extern struct {
    sType: VkStructureType = .VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO,
    pNext: ?*const anyopaque = null,
    flags: u32 = 0,
    queueCreateInfoCount: u32 = 0,
    pQueueCreateInfos: ?[*]const VkDeviceQueueCreateInfo = null,
    enabledLayerCount: u32 = 0,
    ppEnabledLayerNames: ?[*]const [*:0]const u8 = null,
    enabledExtensionCount: u32 = 0,
    ppEnabledExtensionNames: ?[*]const [*:0]const u8 = null,
    pEnabledFeatures: ?*const anyopaque = null,
};

pub const VkInstance = ?*anyopaque;
pub const VkPhysicalDevice = ?*anyopaque;
pub const VkDevice = ?*anyopaque;
pub const VkQueue = ?*anyopaque;

pub const PFN_vkGetInstanceProcAddr = *const fn (instance: VkInstance, pName: [*:0]const u8) callconv(.c) ?*const anyopaque;
pub const PFN_vkCreateInstance = *const fn (pCreateInfo: *const VkInstanceCreateInfo, pAllocator: ?*const anyopaque, pInstance: *VkInstance) callconv(.c) VkResult;
pub const PFN_vkDestroyInstance = *const fn (instance: VkInstance, pAllocator: ?*const anyopaque) callconv(.c) void;
pub const PFN_vkEnumeratePhysicalDevices = *const fn (instance: VkInstance, pPhysicalDeviceCount: *u32, pPhysicalDevices: ?[*]VkPhysicalDevice) callconv(.c) VkResult;
pub const PFN_vkGetPhysicalDeviceProperties = *const fn (physicalDevice: VkPhysicalDevice, pProperties: *VkPhysicalDeviceProperties) callconv(.c) void;
pub const PFN_vkGetPhysicalDeviceQueueFamilyProperties = *const fn (physicalDevice: VkPhysicalDevice, pQueueFamilyPropertyCount: *u32, pQueueFamilyProperties: ?[*]VkQueueFamilyProperties) callconv(.c) void;
pub const PFN_vkCreateDevice = *const fn (physicalDevice: VkPhysicalDevice, pCreateInfo: *const VkDeviceCreateInfo, pAllocator: ?*const anyopaque, pDevice: *VkDevice) callconv(.c) VkResult;
pub const PFN_vkDestroyDevice = *const fn (device: VkDevice, pAllocator: ?*const anyopaque) callconv(.c) void;
pub const PFN_vkGetDeviceQueue = *const fn (device: VkDevice, queueFamilyIndex: u32, queueIndex: u32, pQueue: *VkQueue) callconv(.c) void;
pub const PFN_vkDeviceWaitIdle = *const fn (device: VkDevice) callconv(.c) VkResult;

pub const GpuType = enum {
    discrete,
    integrated,
    other,

    pub fn priority(self: GpuType) u32 {
        return switch (self) {
            .discrete => 0,
            .integrated => 1,
            .other => 2,
        };
    }
};

pub const GpuDeviceInfo = struct {
    name: [256]u8 = undefined,
    name_len: usize = 0,
    gpu_type: GpuType,
    device_id: u32 = 0,
    vendor_id: u32 = 0,
    handle: VkPhysicalDevice = null,
    compute_queue_family: u32 = 0,
    logical_device: VkDevice = null,
    compute_queue: VkQueue = null,

    pub fn getName(self: *const GpuDeviceInfo) []const u8 {
        return self.name[0..self.name_len];
    }
};

pub const VulkanContext = struct {
    lib: std.DynLib,
    instance: VkInstance = null,
    vkGetInstanceProcAddr: ?PFN_vkGetInstanceProcAddr = null,
    vkCreateInstance: ?PFN_vkCreateInstance = null,
    vkDestroyInstance: ?PFN_vkDestroyInstance = null,
    vkEnumeratePhysicalDevices: ?PFN_vkEnumeratePhysicalDevices = null,
    vkGetPhysicalDeviceProperties: ?PFN_vkGetPhysicalDeviceProperties = null,
    vkGetPhysicalDeviceQueueFamilyProperties: ?PFN_vkGetPhysicalDeviceQueueFamilyProperties = null,
    vkCreateDevice: ?PFN_vkCreateDevice = null,
    vkDestroyDevice: ?PFN_vkDestroyDevice = null,
    vkGetDeviceQueue: ?PFN_vkGetDeviceQueue = null,
    vkDeviceWaitIdle: ?PFN_vkDeviceWaitIdle = null,

    devices: [8]GpuDeviceInfo = undefined,
    device_count: usize = 0,

    pub fn init() ?VulkanContext {
        if (builtin.os.tag == .linux and !builtin.link_libc) {
            // Under pure Zig without libc on Linux, dynamic C libraries that depend on glibc/pthread
            // cannot be safely relocated by minimal ElfDynLib without dynamic linker initialization.
            // Fall back seamlessly 100% to CPU threads with zero errors or warnings.
            return null;
        }

        const candidate_names = if (builtin.os.tag == .windows)
            [_][]const u8{"vulkan-1.dll"}
        else if (builtin.os.tag == .macos)
            [_][]const u8{ "libvulkan.dylib", "libvulkan.1.dylib", "libMoltenVK.dylib" }
        else
            [_][]const u8{
                "libvulkan.so.1",
                "libvulkan.so",
                "/usr/lib/x86_64-linux-gnu/libvulkan.so.1",
                "/usr/lib64/libvulkan.so.1",
                "/usr/lib/libvulkan.so.1",
                "/lib/x86_64-linux-gnu/libvulkan.so.1",
                "/lib64/libvulkan.so.1",
                "/lib/libvulkan.so.1",
            };

        var maybe_lib: ?std.DynLib = null;
        for (candidate_names) |cname| {
            if (std.DynLib.open(cname)) |lib| {
                maybe_lib = lib;
                break;
            } else |_| {}
        }

        var lib = maybe_lib orelse return null;
        errdefer lib.close();

        var ctx = VulkanContext{
            .lib = lib,
        };

        ctx.vkGetInstanceProcAddr = ctx.lib.lookup(PFN_vkGetInstanceProcAddr, "vkGetInstanceProcAddr");
        ctx.vkCreateInstance = ctx.lib.lookup(PFN_vkCreateInstance, "vkCreateInstance");
        if (ctx.vkCreateInstance == null and ctx.vkGetInstanceProcAddr != null) {
            if (ctx.vkGetInstanceProcAddr.?(null, "vkCreateInstance")) |ptr| {
                ctx.vkCreateInstance = @ptrCast(ptr);
            }
        }

        const createFn = ctx.vkCreateInstance orelse {
            ctx.lib.close();
            return null;
        };

        const app_info = VkApplicationInfo{};
        const create_info = VkInstanceCreateInfo{
            .pApplicationInfo = &app_info,
        };

        var instance: VkInstance = null;
        const res = createFn(&create_info, null, &instance);
        if (res != .VK_SUCCESS or instance == null) {
            ctx.lib.close();
            return null;
        }
        ctx.instance = instance;

        // Resolve instance-level functions
        if (ctx.vkGetInstanceProcAddr) |getProc| {
            if (getProc(instance, "vkDestroyInstance")) |ptr| {
                ctx.vkDestroyInstance = @ptrCast(ptr);
            }
            if (getProc(instance, "vkEnumeratePhysicalDevices")) |ptr| {
                ctx.vkEnumeratePhysicalDevices = @ptrCast(ptr);
            }
            if (getProc(instance, "vkGetPhysicalDeviceProperties")) |ptr| {
                ctx.vkGetPhysicalDeviceProperties = @ptrCast(ptr);
            }
            if (getProc(instance, "vkGetPhysicalDeviceQueueFamilyProperties")) |ptr| {
                ctx.vkGetPhysicalDeviceQueueFamilyProperties = @ptrCast(ptr);
            }
            if (getProc(instance, "vkCreateDevice")) |ptr| {
                ctx.vkCreateDevice = @ptrCast(ptr);
            }
            if (getProc(instance, "vkDestroyDevice")) |ptr| {
                ctx.vkDestroyDevice = @ptrCast(ptr);
            }
            if (getProc(instance, "vkGetDeviceQueue")) |ptr| {
                ctx.vkGetDeviceQueue = @ptrCast(ptr);
            }
            if (getProc(instance, "vkDeviceWaitIdle")) |ptr| {
                ctx.vkDeviceWaitIdle = @ptrCast(ptr);
            }
        }

        if (ctx.vkEnumeratePhysicalDevices == null or ctx.vkGetPhysicalDeviceProperties == null) {
            ctx.deinit();
            return null;
        }

        // Query physical devices
        var pdev_count: u32 = 0;
        if (ctx.vkEnumeratePhysicalDevices.?(instance, &pdev_count, null) != .VK_SUCCESS or pdev_count == 0) {
            return ctx;
        }

        var handles: [16]VkPhysicalDevice = undefined;
        var actual_count: u32 = @min(pdev_count, 16);
        if (ctx.vkEnumeratePhysicalDevices.?(instance, &actual_count, &handles) != .VK_SUCCESS) {
            return ctx;
        }

        var stored: usize = 0;
        for (0..actual_count) |i| {
            if (stored >= ctx.devices.len) break;
            const h = handles[i];
            var props: VkPhysicalDeviceProperties = undefined;
            ctx.vkGetPhysicalDeviceProperties.?(h, &props);

            const gtype: GpuType = switch (props.deviceType) {
                .discrete_gpu => .discrete,
                .integrated_gpu => .integrated,
                else => .other,
            };

            var name_len: usize = 0;
            while (name_len < VK_MAX_PHYSICAL_DEVICE_NAME_SIZE and props.deviceName[name_len] != 0) : (name_len += 1) {}

            var info = GpuDeviceInfo{
                .gpu_type = gtype,
                .device_id = props.deviceID,
                .vendor_id = props.vendorID,
                .handle = h,
                .name_len = name_len,
            };
            @memcpy(info.name[0..name_len], props.deviceName[0..name_len]);

            // Query compute queue family
            var found_compute = false;
            if (ctx.vkGetPhysicalDeviceQueueFamilyProperties) |getQFamily| {
                var q_count: u32 = 0;
                getQFamily(h, &q_count, null);
                if (q_count > 0) {
                    var q_props: [16]VkQueueFamilyProperties = undefined;
                    var q_actual: u32 = @min(q_count, 16);
                    getQFamily(h, &q_actual, &q_props);
                    for (0..q_actual) |q_idx| {
                        if ((q_props[q_idx].queueFlags & (VK_QUEUE_COMPUTE_BIT | VK_QUEUE_GRAPHICS_BIT)) != 0) {
                            info.compute_queue_family = @intCast(q_idx);
                            found_compute = true;
                            break;
                        }
                    }
                }
            }

            // Create logical device and compute queue
            if (found_compute and ctx.vkCreateDevice != null) {
                const priorities = [_]f32{1.0};
                const q_create_infos = [_]VkDeviceQueueCreateInfo{.{
                    .queueFamilyIndex = info.compute_queue_family,
                    .queueCount = 1,
                    .pQueuePriorities = &priorities,
                }};
                const dev_create_info = VkDeviceCreateInfo{
                    .queueCreateInfoCount = 1,
                    .pQueueCreateInfos = &q_create_infos,
                };
                var ldev: VkDevice = null;
                if (ctx.vkCreateDevice.?(h, &dev_create_info, null, &ldev) == .VK_SUCCESS and ldev != null) {
                    info.logical_device = ldev;
                    if (ctx.vkGetDeviceQueue) |getQ| {
                        var queue: VkQueue = null;
                        getQ(ldev, info.compute_queue_family, 0, &queue);
                        info.compute_queue = queue;
                    }
                }
            }

            ctx.devices[stored] = info;
            stored += 1;
        }

        // Sort physical devices: discrete first, then integrated, then other
        var d_i: usize = 0;
        while (d_i < stored) : (d_i += 1) {
            var min_idx = d_i;
            var d_j: usize = d_i + 1;
            while (d_j < stored) : (d_j += 1) {
                if (ctx.devices[d_j].gpu_type.priority() < ctx.devices[min_idx].gpu_type.priority()) {
                    min_idx = d_j;
                }
            }
            if (min_idx != d_i) {
                const tmp = ctx.devices[d_i];
                ctx.devices[d_i] = ctx.devices[min_idx];
                ctx.devices[min_idx] = tmp;
            }
        }

        ctx.device_count = stored;
        return ctx;
    }

    pub fn deinit(self: *VulkanContext) void {
        for (0..self.device_count) |i| {
            if (self.devices[i].logical_device) |ldev| {
                if (self.vkDeviceWaitIdle) |waitIdle| {
                    _ = waitIdle(ldev);
                }
                if (self.vkDestroyDevice) |destroyDev| {
                    destroyDev(ldev, null);
                }
                self.devices[i].logical_device = null;
            }
        }
        if (self.instance) |inst| {
            if (self.vkDestroyInstance) |destroyFn| {
                destroyFn(inst, null);
            }
            self.instance = null;
        }
        self.lib.close();
    }
};

pub const HeterogeneousPipeline = struct {
    vk_ctx: ?VulkanContext = null,
    gpus: [8]GpuDeviceInfo = undefined,
    gpu_count: usize = 0,

    pub fn init() HeterogeneousPipeline {
        var pipe = HeterogeneousPipeline{};
        if (VulkanContext.init()) |vk| {
            pipe.vk_ctx = vk;
            var functional_gpus: usize = 0;
            for (0..vk.device_count) |i| {
                if (vk.devices[i].logical_device != null) {
                    pipe.gpus[functional_gpus] = vk.devices[i];
                    functional_gpus += 1;
                }
            }
            pipe.gpu_count = functional_gpus;
        }
        return pipe;
    }

    pub fn deinit(self: *HeterogeneousPipeline) void {
        if (self.vk_ctx) |*vk| {
            vk.deinit();
            self.vk_ctx = null;
        }
        self.gpu_count = 0;
    }

    pub fn formatHierarchy(self: *const HeterogeneousPipeline, num_cpu_threads: usize, writer: anytype) !void {
        if (self.gpu_count == 0) {
            try writer.print("CPU ({} threads) [Pure CPU Pipeline]", .{num_cpu_threads});
            return;
        }
        try writer.print("CPU ({} threads)", .{num_cpu_threads});
        for (0..self.gpu_count) |i| {
            const dev = &self.gpus[i];
            const type_str = switch (dev.gpu_type) {
                .discrete => "dGPU",
                .integrated => "iGPU",
                .other => "GPU",
            };
            try writer.print(" + {s} {} ({s}: {s})", .{ type_str, i, type_str, dev.getName() });
        }
    }
};

test "heterogeneous pipeline detection" {
    var pipe = HeterogeneousPipeline.init();
    defer pipe.deinit();

    var buf: [512]u8 = undefined;
    var fbs = std.io.fixedBufferStream(&buf);
    try pipe.formatHierarchy(8, fbs.writer());
    const desc = fbs.getWritten();
    try std.testing.expect(desc.len > 0);
}
