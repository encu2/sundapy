const std = @import("std");
const dynamic = @import("datatype/dynamic.zig");
const Dynamic = dynamic.Dynamic;
const gpu_types = @import("datatype/gpu_types.zig");
const GpuBuffer = gpu_types.GpuBuffer;
const driver = @import("gpu_driver.zig");
const ptx = @import("gpu_earth_ptx.zig");
const sync = @import("gpu_sync.zig");

// ============================================================================
// CUDA GPU Earth Renderer: Launches PTX kernel on NVIDIA hardware
// Textures: NASA Blue Marble (day), Black Marble (night), cloud deck
// ============================================================================

const BLOCK_DIM: u32 = 16;
const TEXTURE_W: usize = 512;
const TEXTURE_H: usize = 256;
const DAY_SIZE: usize = TEXTURE_W * TEXTURE_H * 3;   // 393216 bytes
const NIGHT_SIZE: usize = TEXTURE_W * TEXTURE_H * 3; // 393216 bytes
const CLOUD_SIZE: usize = TEXTURE_W * TEXTURE_H;     // 131072 bytes
const TOTAL_TEX: usize = DAY_SIZE + NIGHT_SIZE + CLOUD_SIZE; // 917504 bytes

// Embedded PTX (null-terminated at compile time)
const EARTH_PTX = ptx.EARTH_PTX;

// Module/function state (initialized once, reused per frame)
var cuda_module: driver.CUmodule = null;
var cuda_earth_fn: driver.CUfunction = null;
var dev_tex_ptr: driver.CUdeviceptr = 0;
var dev_out_ptr: driver.CUdeviceptr = 0;
var current_out_bytes: usize = 0;
var is_initialized: bool = false;
var init_failed: bool = false;

// Texture data buffer (read from disk once)
var tex_buf: [TOTAL_TEX]u8 = undefined;
var tex_loaded: bool = false;
var earth_cuda_mtx: sync.FutexMutex = .{};

fn loadTexBytes() bool {
    if (tex_loaded) return true;
    const paths = [_][*:0]const u8{
        "assets/earth/earth_packed_512x256.bin",
        "../assets/earth/earth_packed_512x256.bin",
        "../../assets/earth/earth_packed_512x256.bin",
    };
    for (paths) |p| {
        const rc = std.os.linux.open(p, .{ .ACCMODE = .RDONLY }, 0);
        const s_rc: isize = @bitCast(rc);
        if (s_rc >= 0) {
            const fd: i32 = @intCast(s_rc);
            defer _ = std.os.linux.close(fd);
            var total: usize = 0;
            while (total < TOTAL_TEX) {
                const n = std.os.linux.read(fd, tex_buf[total..].ptr, TOTAL_TEX - total);
                const sn: isize = @bitCast(n);
                if (sn < 0) {
                    if (sn == -4 or sn == -11) continue;
                    break;
                }
                if (sn == 0) break;
                total += @intCast(sn);
            }
            if (total == TOTAL_TEX) {
                tex_loaded = true;
                return true;
            }
        }
    }
    return false;
}

fn fillProceduralEarthAtlas() void {
    for (0..TEXTURE_H) |y| {
        const lat = (0.5 - @as(f32, @floatFromInt(y)) / @as(f32, @floatFromInt(TEXTURE_H - 1))) * std.math.pi;
        const abs_lat = @abs(lat);
        for (0..TEXTURE_W) |x| {
            const lon = (@as(f32, @floatFromInt(x)) / @as(f32, @floatFromInt(TEXTURE_W))) * 2.0 * std.math.pi;
            const c1 = @sin(lat * 3.0 + 0.4) * @cos(lon * 2.0 - 0.5);
            const c2 = 0.5 * @sin(lat * 7.0 - lon * 4.0) + 0.25 * @cos(lat * 13.0 + lon * 9.0);
            const elev = c1 + c2;
            const idx = y * TEXTURE_W + x;
            const off = idx * 3;
            const is_ice = abs_lat > 1.24 + 0.10 * @sin(lon * 5.0);
            const is_land = !is_ice and elev > 0.12;
            if (is_ice) {
                tex_buf[off] = 225;
                tex_buf[off + 1] = 235;
                tex_buf[off + 2] = 245;
            } else if (is_land) {
                const desert = abs_lat < 0.55 and elev < 0.45;
                tex_buf[off] = if (desert) 182 else 46;
                tex_buf[off + 1] = if (desert) 154 else 112;
                tex_buf[off + 2] = if (desert) 104 else 48;
            } else {
                const shallow = elev > -0.10;
                tex_buf[off] = if (shallow) 18 else 8;
                tex_buf[off + 1] = if (shallow) 72 else 34;
                tex_buf[off + 2] = if (shallow) 138 else 96;
            }
            const city = is_land and abs_lat < 1.0 and @sin(lon * 29.0) * @cos(lat * 31.0) > 0.72;
            tex_buf[DAY_SIZE + off] = if (city) 230 else 0;
            tex_buf[DAY_SIZE + off + 1] = if (city) 175 else 0;
            tex_buf[DAY_SIZE + off + 2] = if (city) 90 else 0;
            const cl = @sin(lat * 6.0 + lon * 3.0) * @cos(lon * 7.0 - lat * 4.0);
            tex_buf[DAY_SIZE + NIGHT_SIZE + idx] = if (cl > 0.35) @intFromFloat(@min(220.0, (cl - 0.35) * 340.0)) else 0;
        }
    }
    tex_loaded = true;
}

fn tryInit(api: driver.CudaApi, out_w: u32, out_h: u32) bool {
    // Load PTX module (JIT-compiled by libnvidia-ptxjitcompiler)
    var mod: driver.CUmodule = null;
    const rc_mod = api.cuModuleLoadData(&mod, @ptrCast(EARTH_PTX.ptr));
    if (rc_mod != driver.CUDA_SUCCESS or mod == null) return false;

    // Resolve kernel function
    var fn_h: driver.CUfunction = null;
    const rc_fn = api.cuModuleGetFunction(&fn_h, mod, "earth_kernel");
    if (rc_fn != driver.CUDA_SUCCESS or fn_h == null) return false;

    const wh = std.math.mul(usize, @as(usize, out_w), @as(usize, out_h)) catch return false;
    const out_bytes = std.math.mul(usize, wh, 4) catch return false;
    if (out_bytes == 0) return false;

    var dev_out: driver.CUdeviceptr = 0;
    const rc_out = api.cuMemAlloc(&dev_out, out_bytes);
    if (rc_out != driver.CUDA_SUCCESS or dev_out == 0) return false;

    // Upload texture atlas to GPU VRAM (synthesizing procedural fallback if asset absent).
    // The PTX kernel dereferences `p_tex` unconditionally, so fail cleanly on OOM.
    if (!loadTexBytes()) fillProceduralEarthAtlas();
    var dev_tex: driver.CUdeviceptr = 0;
    const rc_tex = api.cuMemAlloc(&dev_tex, TOTAL_TEX);
    if (rc_tex != driver.CUDA_SUCCESS or dev_tex == 0) {
        _ = api.cuMemFree(dev_out);
        return false;
    }
    _ = api.cuMemcpyHtoD(dev_tex, &tex_buf, TOTAL_TEX);

    cuda_module = mod;
    cuda_earth_fn = fn_h;
    dev_tex_ptr = dev_tex;
    dev_out_ptr = dev_out;
    current_out_bytes = out_bytes;

    return true;
}

/// Launch CUDA earth kernel on NVIDIA GPU hardware.
/// Returns true if kernel launched successfully.
/// Falls back to CPU automatically on failure.
pub fn launchCudaEarth(
    buf: *GpuBuffer,
    w: u32,
    h: u32,
    t: f32,
    cam_dist: f32,
    cam_lat: f32,
    cam_lon: f32,
) bool {
    if (w == 0 or h == 0) return false;
    earth_cuda_mtx.lock();
    defer earth_cuda_mtx.unlock();

    if (init_failed) return false;
    const api = driver.cuda_api orelse return false;

    if (!is_initialized) {
        if (tryInit(api, w, h)) {
            is_initialized = true;
        } else {
            init_failed = true;
            return false;
        }
    }

    // Resize device output buffer if resolution changed (4 bytes/pixel)
    const wh = std.math.mul(usize, @as(usize, w), @as(usize, h)) catch return false;
    const out_bytes = std.math.mul(usize, wh, 4) catch return false;
    if (out_bytes != current_out_bytes) {
        if (dev_out_ptr != 0) {
            _ = api.cuMemFree(dev_out_ptr);
            dev_out_ptr = 0;
            current_out_bytes = 0;
        }
        var dev_out: driver.CUdeviceptr = 0;
        const rc_out = api.cuMemAlloc(&dev_out, out_bytes);
        if (rc_out != driver.CUDA_SUCCESS or dev_out == 0) return false;
        dev_out_ptr = dev_out;
        current_out_bytes = out_bytes;
    }

    if (dev_out_ptr == 0 or cuda_earth_fn == null) return false;

    // Kernel launch grid: ceil(w/16) x ceil(h/16) blocks of 16x16 threads
    const grid_x: u32 = (w + BLOCK_DIM - 1) / BLOCK_DIM;
    const grid_y: u32 = (h + BLOCK_DIM - 1) / BLOCK_DIM;

    // Kernel parameters (each param passed as pointer to scalar)
    var p_out: u64 = dev_out_ptr;
    var p_w: u32 = w;
    var p_h: u32 = h;
    var p_t: f32 = t;
    var p_cd: f32 = cam_dist;
    var p_clat: f32 = cam_lat;
    var p_clon: f32 = cam_lon;
    var p_tex: u64 = dev_tex_ptr;

    var params = [8]?*anyopaque{
        @ptrCast(&p_out),
        @ptrCast(&p_w),
        @ptrCast(&p_h),
        @ptrCast(&p_t),
        @ptrCast(&p_cd),
        @ptrCast(&p_clat),
        @ptrCast(&p_clon),
        @ptrCast(&p_tex),
    };

    // Launch kernel on GPU hardware
    const rc = api.cuLaunchKernel(
        cuda_earth_fn.?,
        grid_x, grid_y, 1,       // grid dims
        BLOCK_DIM, BLOCK_DIM, 1, // block dims: 16x16=256 threads/block
        0, null,                  // shared mem, stream
        @ptrCast(&params),        // kernel args
        null,                     // extra
    );

    if (rc != driver.CUDA_SUCCESS) return false;

    // Wait for GPU kernel to complete
    _ = api.cuCtxSynchronize();

    // DtoH: direct DMA copy of GPU output 32-bit words into buffer (zero CPU math).
    // Mirror into `buf.dev_ptr` for non-managed device buffers so `buf.toHost()` never
    // overwrites `buf.data` with stale/zeroed VRAM.
    const raw = std.mem.sliceAsBytes(buf.data);
    if (raw.len >= out_bytes) {
        _ = api.cuMemcpyDtoH(raw.ptr, dev_out_ptr, out_bytes);
        if (!buf.is_managed and !buf.is_pinned and buf.is_device_allocated and buf.dev_ptr != 0) {
            if (api.cuMemcpyDtoD) |d2d| {
                _ = d2d(buf.dev_ptr, dev_out_ptr, out_bytes);
            } else {
                _ = api.cuMemcpyHtoD(buf.dev_ptr, raw.ptr, out_bytes);
            }
        }
    }

    return true;
}
