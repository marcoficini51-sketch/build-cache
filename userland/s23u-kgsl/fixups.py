#!/usr/bin/env python3
"""Source edits that let Turnip's KGSL backend build and run as an iOS dylib under ikernel. usage: fixups.py MESA_SRC"""
import sys, pathlib
root = pathlib.Path(sys.argv[1])

def edit(rel, old, new):
    p = root / rel
    s = p.read_text()
    assert s.count(old) == 1, f'{rel}: {old[:60]!r} found {s.count(old)} times'
    p.write_text(s.replace(old, new))

# Darwin has no pthread_condattr_setclock: its condition variables use the realtime clock.
edit('src/freedreno/vulkan/tu_device.cc',
     '   if (pthread_condattr_setclock(&condattr, CLOCK_MONOTONIC) != 0) {',
     '#ifdef __APPLE__\n   if (0) {\n#else\n   if (pthread_condattr_setclock(&condattr, CLOCK_MONOTONIC) != 0) {\n#endif')
# ...so the KGSL timeline wait turns its monotonic deadline into a relative wait.
edit('src/freedreno/vulkan/tu_knl_kgsl.cc',
     '''            ret = pthread_cond_timedwait(&device->timeline_cond,
                                         &device->submit_mutex, &abstime);''',
     '''#ifdef __APPLE__
            uint64_t now = os_time_get_nano();
            struct timespec rel;
            timespec_from_nsec(&rel, abs_timeout_ns > now ? abs_timeout_ns - now : 0);
            ret = pthread_cond_timedwait_relative_np(&device->timeline_cond, &device->submit_mutex, &rel);
            (void)abstime;
#else
            ret = pthread_cond_timedwait(&device->timeline_cond,
                                         &device->submit_mutex, &abstime);
#endif''')
edit('src/freedreno/vulkan/tu_knl_kgsl.cc', '#include "util/timespec.h"\n', '#include "util/timespec.h"\n#include "util/os_time.h"\n')
# Mesa's entrypoint tables reference optional (weak) functions that this build leaves out: Mach-O needs them looked up
# at load time (absent ones bind to NULL) instead of failing the link.
edit('src/freedreno/vulkan/meson.build',
     "  link_args : [vulkan_icd_link_args, ld_args_bsymbolic, ld_args_gc_sections, ld_args_build_id],",
     "  link_args : [vulkan_icd_link_args, ld_args_bsymbolic, ld_args_gc_sections, ld_args_build_id,\n"
     "               host_machine.system() == 'darwin' ? ['-Wl,-undefined,dynamic_lookup', '-Wl,-adhoc_codesign'] : []],")
# This dylib is the process's whole Vulkan (no loader on iOS): export the loader's entry point too, so a runtime that
# opens "a Vulkan loader" (metal2vulkan-runtime, through ash) can open the driver itself.
edit('src/freedreno/vulkan/tu_device.cc',
     '''vk_icdGetInstanceProcAddr(VkInstance instance, const char *pName)
{
   return tu_GetInstanceProcAddr(instance, pName);
}
''',
     '''vk_icdGetInstanceProcAddr(VkInstance instance, const char *pName)
{
   return tu_GetInstanceProcAddr(instance, pName);
}

#ifdef __APPLE__
extern "C" PUBLIC VKAPI_ATTR PFN_vkVoidFunction VKAPI_CALL
vkGetInstanceProcAddr(VkInstance instance, const char *pName)
{
   return tu_GetInstanceProcAddr(instance, pName);
}
#endif
''')

# ---- VK_EXT_external_memory_host on KGSL: a BO over the process's own pages (an IOSurface's), imported with
# KGSL_USER_MEM_TYPE_ADDR, so the GPU reads and writes the surface in place. The generic half follows Droid-VM's
# turnip-darwin-kmd.patch (its tu_bo_init_host / tu_AllocateMemory / GetMemoryHostPointerProperties hunks).
edit('src/freedreno/vulkan/tu_device.h', '   bool has_set_iova;\n', '   bool has_set_iova;\n   bool has_host_import;\n')
edit('src/freedreno/vulkan/tu_device.cc', '      .EXT_external_memory_dma_buf = true,\n',
     '      .EXT_external_memory_dma_buf = true,\n      .EXT_external_memory_host = device->has_host_import,\n')
edit('src/freedreno/vulkan/tu_device.cc', '   props->maxMemoryAllocationCount = UINT32_MAX;\n',
     '   props->maxMemoryAllocationCount = UINT32_MAX;\n   props->minImportedHostPointerAlignment = 4096;\n')
edit('src/freedreno/vulkan/tu_device.cc', '''   const VkImportMemoryFdInfoKHR *fd_info =
      vk_find_struct_const(pAllocateInfo->pNext, IMPORT_MEMORY_FD_INFO_KHR);

   if (fd_info && fd_info->handleType) {''', '''   const VkImportMemoryFdInfoKHR *fd_info =
      vk_find_struct_const(pAllocateInfo->pNext, IMPORT_MEMORY_FD_INFO_KHR);

   const VkImportMemoryHostPointerInfoEXT *host_info =
      vk_find_struct_const(pAllocateInfo->pNext, IMPORT_MEMORY_HOST_POINTER_INFO_EXT);

   if (host_info && host_info->handleType) {
      if (host_info->handleType != VK_EXTERNAL_MEMORY_HANDLE_TYPE_HOST_ALLOCATION_BIT_EXT ||
          ((uintptr_t) host_info->pHostPointer | pAllocateInfo->allocationSize) & 4095) {
         result = VK_ERROR_INVALID_EXTERNAL_HANDLE;
      } else {
         result = tu_bo_init_host(device, &mem->bo, host_info->pHostPointer,
                                  pAllocateInfo->allocationSize);
      }
   } else if (fd_info && fd_info->handleType) {''')
edit('src/freedreno/vulkan/tu_device.cc', '''VkResult
tu_allocate_lazy_memory(struct tu_device *dev,''', '''VKAPI_ATTR VkResult VKAPI_CALL
tu_GetMemoryHostPointerPropertiesEXT(VkDevice _device,
                                     VkExternalMemoryHandleTypeFlagBits handleType,
                                     const void *pHostPointer,
                                     VkMemoryHostPointerPropertiesEXT *pMemoryHostPointerProperties)
{
   VK_FROM_HANDLE(tu_device, device, _device);
   if (handleType != VK_EXTERNAL_MEMORY_HANDLE_TYPE_HOST_ALLOCATION_BIT_EXT ||
       !device->physical_device->has_host_import || ((uintptr_t) pHostPointer & 4095))
      return vk_error(device, VK_ERROR_INVALID_EXTERNAL_HANDLE);
   pMemoryHostPointerProperties->memoryTypeBits = 1u;
   return VK_SUCCESS;
}

VkResult
tu_allocate_lazy_memory(struct tu_device *dev,''')
edit('src/freedreno/vulkan/tu_knl.h', '''   VkResult (*bo_init_dmabuf)(struct tu_device *dev, struct tu_bo **out_bo,
                              uint64_t size, enum tu_bo_alloc_flags flags, int prime_fd);
''', '''   VkResult (*bo_init_dmabuf)(struct tu_device *dev, struct tu_bo **out_bo,
                              uint64_t size, enum tu_bo_alloc_flags flags, int prime_fd);
   /* Optional (VK_EXT_external_memory_host): a BO over the caller's own pages at pointer. */
   VkResult (*bo_init_host)(struct tu_device *dev, struct tu_bo **out_bo,
                            void *pointer, uint64_t size);
''')
edit('src/freedreno/vulkan/tu_knl.h', '''VkResult
tu_bo_init_dmabuf(struct tu_device *dev,''', '''VkResult
tu_bo_init_host(struct tu_device *dev, struct tu_bo **bo, void *pointer, uint64_t size);

VkResult
tu_bo_init_dmabuf(struct tu_device *dev,''')
edit('src/freedreno/vulkan/tu_knl.cc', '''VkResult
tu_bo_init_dmabuf(struct tu_device *dev,''', '''VkResult
tu_bo_init_host(struct tu_device *dev, struct tu_bo **bo, void *pointer, uint64_t size)
{
   if (!dev->instance->knl->bo_init_host)
      return vk_error(dev, VK_ERROR_INVALID_EXTERNAL_HANDLE);
   VkResult result = dev->instance->knl->bo_init_host(dev, bo, pointer, size);
   if (result != VK_SUCCESS)
      return result;
   if (!(*bo)->unique_id)
      (*bo)->unique_id = (*bo)->gem_handle;
   return VK_SUCCESS;
}

VkResult
tu_bo_init_dmabuf(struct tu_device *dev,''')
edit('src/freedreno/vulkan/tu_knl_kgsl.cc', '''static int
kgsl_bo_export_dmabuf(struct tu_device *dev, struct tu_bo *bo)''', '''static VkResult
kgsl_bo_init_host(struct tu_device *dev, struct tu_bo **out_bo, void *pointer, uint64_t size)
{
   struct kgsl_gpuobj_import_useraddr useraddr = {
      .virtaddr = (uint64_t)(uintptr_t)pointer,
   };
   struct kgsl_gpuobj_import req = {
      .priv = (uintptr_t)&useraddr,
      .priv_len = size,
      .flags = KGSL_CACHEMODE_WRITEBACK << KGSL_CACHEMODE_SHIFT | KGSL_MEMFLAGS_IOCOHERENT,
      .type = KGSL_USER_MEM_TYPE_ADDR,
   };
   if (safe_ioctl(dev->physical_device->local_fd, IOCTL_KGSL_GPUOBJ_IMPORT, &req)) {
      /* Without I/O coherence (pages the GPU cannot snoop), the plain write-combined import. */
      req.flags = 0;
      if (safe_ioctl(dev->physical_device->local_fd, IOCTL_KGSL_GPUOBJ_IMPORT, &req))
         return vk_errorf(dev, VK_ERROR_INVALID_EXTERNAL_HANDLE,
                          "Failed to import host pages (%s)", strerror(errno));
   }
   struct kgsl_gpuobj_info info_req = { .id = req.id };
   if (safe_ioctl(dev->physical_device->local_fd, IOCTL_KGSL_GPUOBJ_INFO, &info_req))
      return vk_errorf(dev, VK_ERROR_INVALID_EXTERNAL_HANDLE,
                       "Failed to get host import info (%s)", strerror(errno));
   struct tu_bo *bo = tu_device_lookup_bo(dev, req.id);
   assert(bo && bo->gem_handle == 0);
   *bo = (struct tu_bo) {
      .gem_handle = req.id,
      .size = info_req.size,
      .iova = info_req.gpuaddr,
      .map = pointer,
      .name = tu_debug_bos_add(dev, info_req.size, "host import"),
      .refcnt = 1,
      .shared_fd = -1,
      .never_unmap = true,
      .host_import = true,
   };
   tu_dump_bo_init(dev, bo);
   *out_bo = bo;
   return VK_SUCCESS;
}

static int
kgsl_bo_export_dmabuf(struct tu_device *dev, struct tu_bo *bo)''')
edit('src/freedreno/vulkan/tu_knl_kgsl.cc', '      .bo_init_dmabuf = kgsl_bo_init_dmabuf,\n',
     '      .bo_init_dmabuf = kgsl_bo_init_dmabuf,\n      .bo_init_host = kgsl_bo_init_host,\n')
edit('src/freedreno/vulkan/tu_knl_kgsl.cc', '   VkResult result = VK_ERROR_INITIALIZATION_FAILED;\n\n   struct kgsl_devinfo info;',
     '   VkResult result = VK_ERROR_INITIALIZATION_FAILED;\n   device->has_host_import = true;\n\n   struct kgsl_devinfo info;')
# An imported BO's pages are the owner's: freeing the BO must not unmap them.
edit('src/freedreno/vulkan/tu_knl.h', '   bool never_unmap : 1;\n', '   bool never_unmap : 1;\n   bool host_import : 1;\n')
edit('src/freedreno/vulkan/tu_knl_kgsl.cc', '''   if (bo->map) {
      TU_RMV(bo_unmap, dev, bo);
      munmap(bo->map, bo->size);
   }''', '''   if (bo->map && !bo->host_import) {
      TU_RMV(bo_unmap, dev, bo);
      munmap(bo->map, bo->size);
   }''')
# metal2vulkan's floor needs VK_KHR_surface + VK_KHR_swapchain: on iOS the headless WSI (always built off Windows) gives
# them; frames reach the screen through IOSurfaces, not a window system.
edit('src/freedreno/vulkan/tu_wsi.h', '    defined(VK_USE_PLATFORM_DISPLAY_KHR)\n#define TU_USE_WSI_PLATFORM',
     '    defined(VK_USE_PLATFORM_DISPLAY_KHR) || defined(__APPLE__)\n#define TU_USE_WSI_PLATFORM')
edit('src/freedreno/vulkan/meson.build', 'tu_wsi = false\n', "tu_wsi = host_machine.system() == 'darwin'\n")
