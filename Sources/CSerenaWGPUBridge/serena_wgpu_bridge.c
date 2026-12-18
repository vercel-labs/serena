#include "include/cserena_wgpu_bridge.h"
#include <stddef.h>
#include <stdint.h>
#include <string.h>

#if __has_include("cwgpunativebin.h")
#include "cwgpunativebin.h"

typedef struct SerenaWGPUSymEntry {
  const char *name;
  const void *addr;
} SerenaWGPUSymEntry;

#define SERENA_WGPU_SYM(fn) { #fn, (const void *)(uintptr_t)&fn }

static const SerenaWGPUSymEntry kSerenaWGPUSymbols[] = {
  /* Core instance / adapter / device procs */
  SERENA_WGPU_SYM(wgpuCreateInstance),
  SERENA_WGPU_SYM(wgpuInstanceRelease),
  SERENA_WGPU_SYM(wgpuInstanceRequestAdapter),
  SERENA_WGPU_SYM(wgpuInstanceCreateSurface),
  SERENA_WGPU_SYM(wgpuInstanceProcessEvents),
  SERENA_WGPU_SYM(wgpuDevicePoll),
  SERENA_WGPU_SYM(wgpuSetLogLevel),
  SERENA_WGPU_SYM(wgpuAdapterGetInfo),
  SERENA_WGPU_SYM(wgpuAdapterInfoFreeMembers),
  SERENA_WGPU_SYM(wgpuAdapterGetLimits),
  SERENA_WGPU_SYM(wgpuAdapterHasFeature),
  SERENA_WGPU_SYM(wgpuAdapterRequestDevice),
  SERENA_WGPU_SYM(wgpuAdapterRelease),
  SERENA_WGPU_SYM(wgpuDeviceGetQueue),
  SERENA_WGPU_SYM(wgpuDeviceGetLimits),
  SERENA_WGPU_SYM(wgpuDeviceHasFeature),
  SERENA_WGPU_SYM(wgpuDevicePushErrorScope),
  SERENA_WGPU_SYM(wgpuDevicePopErrorScope),
  SERENA_WGPU_SYM(wgpuDeviceCreateShaderModule),
  SERENA_WGPU_SYM(wgpuDeviceCreateBindGroupLayout),
  SERENA_WGPU_SYM(wgpuDeviceCreatePipelineLayout),
  SERENA_WGPU_SYM(wgpuDeviceCreateRenderPipeline),
  SERENA_WGPU_SYM(wgpuDeviceCreateBuffer),
  SERENA_WGPU_SYM(wgpuDeviceCreateTexture),
  SERENA_WGPU_SYM(wgpuDeviceCreateSampler),
  SERENA_WGPU_SYM(wgpuDeviceCreateBindGroup),
  SERENA_WGPU_SYM(wgpuDeviceCreateCommandEncoder),
  SERENA_WGPU_SYM(wgpuDeviceRelease),
  /* Queue, buffer, texture, & resource release procs */
  SERENA_WGPU_SYM(wgpuQueueSubmit),
  SERENA_WGPU_SYM(wgpuQueueWriteBuffer),
  SERENA_WGPU_SYM(wgpuQueueWriteTexture),
  SERENA_WGPU_SYM(wgpuQueueRelease),
  SERENA_WGPU_SYM(wgpuBufferMapAsync),
  SERENA_WGPU_SYM(wgpuBufferGetConstMappedRange),
  SERENA_WGPU_SYM(wgpuBufferUnmap),
  SERENA_WGPU_SYM(wgpuBufferRelease),
  SERENA_WGPU_SYM(wgpuTextureCreateView),
  SERENA_WGPU_SYM(wgpuTextureAddRef),
  SERENA_WGPU_SYM(wgpuTextureGetWidth),
  SERENA_WGPU_SYM(wgpuTextureGetHeight),
  SERENA_WGPU_SYM(wgpuTextureGetFormat),
  SERENA_WGPU_SYM(wgpuTextureGetDimension),
  SERENA_WGPU_SYM(wgpuTextureGetDepthOrArrayLayers),
  SERENA_WGPU_SYM(wgpuTextureGetSampleCount),
  SERENA_WGPU_SYM(wgpuTextureGetUsage),
  SERENA_WGPU_SYM(wgpuTextureRelease),
  SERENA_WGPU_SYM(wgpuTextureViewRelease),
  SERENA_WGPU_SYM(wgpuSamplerRelease),
  SERENA_WGPU_SYM(wgpuShaderModuleRelease),
  SERENA_WGPU_SYM(wgpuBindGroupLayoutRelease),
  SERENA_WGPU_SYM(wgpuPipelineLayoutRelease),
  SERENA_WGPU_SYM(wgpuBindGroupRelease),
  SERENA_WGPU_SYM(wgpuRenderPipelineRelease),
  /* Command encoder, render pass, & swapchain surface procs */
  SERENA_WGPU_SYM(wgpuCommandEncoderBeginRenderPass),
  SERENA_WGPU_SYM(wgpuCommandEncoderCopyTextureToBuffer),
  SERENA_WGPU_SYM(wgpuCommandEncoderCopyTextureToTexture),
  SERENA_WGPU_SYM(wgpuCommandEncoderFinish),
  SERENA_WGPU_SYM(wgpuCommandEncoderRelease),
  SERENA_WGPU_SYM(wgpuCommandBufferRelease),
  SERENA_WGPU_SYM(wgpuRenderPassEncoderSetPipeline),
  SERENA_WGPU_SYM(wgpuRenderPassEncoderSetBindGroup),
  SERENA_WGPU_SYM(wgpuRenderPassEncoderSetVertexBuffer),
  SERENA_WGPU_SYM(wgpuRenderPassEncoderSetScissorRect),
  SERENA_WGPU_SYM(wgpuRenderPassEncoderSetViewport),
  SERENA_WGPU_SYM(wgpuRenderPassEncoderDraw),
  SERENA_WGPU_SYM(wgpuRenderPassEncoderEnd),
  SERENA_WGPU_SYM(wgpuRenderPassEncoderRelease),
  SERENA_WGPU_SYM(wgpuSurfaceGetCapabilities),
  SERENA_WGPU_SYM(wgpuSurfaceCapabilitiesFreeMembers),
  SERENA_WGPU_SYM(wgpuSurfaceConfigure),
  SERENA_WGPU_SYM(wgpuSurfaceUnconfigure),
  SERENA_WGPU_SYM(wgpuSurfaceGetCurrentTexture),
  SERENA_WGPU_SYM(wgpuSurfacePresent),
  SERENA_WGPU_SYM(wgpuSurfaceRelease),
};

const void *serena_wgpu_bundled_symbol(const char *name) {
  if (!name) {
    return NULL;
  }
  const size_t count = sizeof(kSerenaWGPUSymbols) / sizeof(kSerenaWGPUSymbols[0]);
  for (size_t i = 0; i < count; ++i) {
    if (strcmp(kSerenaWGPUSymbols[i].name, name) == 0) {
      return kSerenaWGPUSymbols[i].addr;
    }
  }
  return NULL;
}
#else
const void *serena_wgpu_bundled_symbol(const char *name) {
  (void)name;
  return NULL;
}
#endif
