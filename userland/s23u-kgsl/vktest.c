/* vktest: Turnip (KGSL) from an iOS process under ikernel. Enumerates the GPU, makes a device and has it fill a buffer. */
#include <dlfcn.h>
#include <stdio.h>
#include <string.h>
#include <vulkan/vulkan.h>
#include <sys/mman.h>
#define GET(i, n) PFN_##n n = (PFN_##n)gipa(i, #n)
int main(int argc, char **argv) {
    const char *lib = argc > 1 ? argv[1] : "/private/var/tmp/libvulkan_freedreno.dylib";
    void *h = dlopen(lib, RTLD_NOW);
    if (!h) { printf("vktest: dlopen: %s\n", dlerror()); return 1; }
    PFN_vkGetInstanceProcAddr gipa = (PFN_vkGetInstanceProcAddr)dlsym(h, "vk_icdGetInstanceProcAddr");
    GET(NULL, vkCreateInstance);
    VkApplicationInfo app = { VK_STRUCTURE_TYPE_APPLICATION_INFO, .apiVersion = VK_API_VERSION_1_3 };
    VkInstanceCreateInfo ici = { VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO, .pApplicationInfo = &app };
    VkInstance inst; VkResult r = vkCreateInstance(&ici, NULL, &inst);
    printf("vktest: instance %d\n", r); if (r) return 2;
    GET(inst, vkEnumeratePhysicalDevices); GET(inst, vkGetPhysicalDeviceProperties); GET(inst, vkCreateDevice);
    GET(inst, vkGetDeviceProcAddr); GET(inst, vkGetPhysicalDeviceMemoryProperties);
    uint32_t n = 1; VkPhysicalDevice pd; r = vkEnumeratePhysicalDevices(inst, &n, &pd);
    printf("vktest: physical devices %d (%u)\n", r, n); if (r || !n) return 3;
    VkPhysicalDeviceProperties p; vkGetPhysicalDeviceProperties(pd, &p);
    printf("vktest: GPU \"%s\" Vulkan %u.%u.%u driver %#x\n", p.deviceName, VK_VERSION_MAJOR(p.apiVersion),
           VK_VERSION_MINOR(p.apiVersion), VK_VERSION_PATCH(p.apiVersion), p.driverVersion);
    float prio = 1; VkDeviceQueueCreateInfo q = { VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO, .queueCount = 1, .pQueuePriorities = &prio };
    const char *dext[] = { "VK_EXT_external_memory_host" };
    VkDeviceCreateInfo dci = { VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO, .queueCreateInfoCount = 1, .pQueueCreateInfos = &q,
                               .enabledExtensionCount = 1, .ppEnabledExtensionNames = dext };
    VkDevice d; r = vkCreateDevice(pd, &dci, NULL, &d); printf("vktest: device %d\n", r); if (r) return 4;
#define DG(n) PFN_##n n = (PFN_##n)vkGetDeviceProcAddr(d, #n)
    DG(vkCreateBuffer); DG(vkGetBufferMemoryRequirements); DG(vkAllocateMemory); DG(vkBindBufferMemory); DG(vkMapMemory);
    DG(vkCreateCommandPool); DG(vkAllocateCommandBuffers); DG(vkBeginCommandBuffer); DG(vkCmdFillBuffer);
    DG(vkEndCommandBuffer); DG(vkGetDeviceQueue); DG(vkQueueSubmit); DG(vkQueueWaitIdle);
    VkBufferCreateInfo bci = { VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO, .size = 1 << 20, .usage = VK_BUFFER_USAGE_TRANSFER_DST_BIT };
    VkBuffer b; vkCreateBuffer(d, &bci, NULL, &b);
    VkMemoryRequirements mr; vkGetBufferMemoryRequirements(d, b, &mr);
    VkPhysicalDeviceMemoryProperties mp; vkGetPhysicalDeviceMemoryProperties(pd, &mp);
    uint32_t t = 0; while (t < mp.memoryTypeCount && !((mr.memoryTypeBits >> t & 1) &&
           (mp.memoryTypes[t].propertyFlags & VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT))) t++;
    VkMemoryAllocateInfo mai = { VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO, .allocationSize = mr.size, .memoryTypeIndex = t };
    VkDeviceMemory m; r = vkAllocateMemory(d, &mai, NULL, &m); printf("vktest: memory %d (type %u)\n", r, t); if (r) return 5;
    vkBindBufferMemory(d, b, m, 0);
    unsigned *ptr; vkMapMemory(d, m, 0, VK_WHOLE_SIZE, 0, (void **)&ptr); memset(ptr, 0, 1 << 20);
    VkCommandPoolCreateInfo pci = { VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO };
    VkCommandPool pool; vkCreateCommandPool(d, &pci, NULL, &pool);
    VkCommandBufferAllocateInfo cai = { VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO, .commandPool = pool, .commandBufferCount = 1 };
    VkCommandBuffer cb; vkAllocateCommandBuffers(d, &cai, &cb);
    VkCommandBufferBeginInfo cbi = { VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO };
    vkBeginCommandBuffer(cb, &cbi); vkCmdFillBuffer(cb, b, 0, VK_WHOLE_SIZE, 0x5a23beef); vkEndCommandBuffer(cb);
    VkQueue qu; vkGetDeviceQueue(d, 0, 0, &qu);
    VkSubmitInfo si = { VK_STRUCTURE_TYPE_SUBMIT_INFO, .commandBufferCount = 1, .pCommandBuffers = &cb };
    r = vkQueueSubmit(qu, 1, &si, VK_NULL_HANDLE); VkResult w = vkQueueWaitIdle(qu);
    unsigned ok = 0; for (unsigned i = 0; i < (1 << 18); i++) ok += ptr[i] == 0x5a23beef;
    printf("vktest: submit %d wait %d: %u of %u words filled by the GPU -> %s\n", r, w, ok, 1u << 18, ok == 1u << 18 ? "PASS" : "FAIL");
    if (ok != 1u << 18) return 6;
    /* Host import (VK_EXT_external_memory_host): the process's own pages, as an IOSurface's would be, filled by the GPU. */
    DG(vkGetMemoryHostPointerPropertiesEXT); DG(vkFreeMemory); DG(vkDestroyBuffer); DG(vkResetCommandBuffer);
    const size_t HL = 256 << 10;
    unsigned *host = mmap(0, HL, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    memset(host, 0, HL);
    VkMemoryHostPointerPropertiesEXT hp = { VK_STRUCTURE_TYPE_MEMORY_HOST_POINTER_PROPERTIES_EXT };
    r = vkGetMemoryHostPointerPropertiesEXT ? vkGetMemoryHostPointerPropertiesEXT(d, VK_EXTERNAL_MEMORY_HANDLE_TYPE_HOST_ALLOCATION_BIT_EXT, host, &hp) : -99;
    printf("vktest: host pointer properties %d (types %#x)\n", r, hp.memoryTypeBits); if (r) return 7;
    VkExternalMemoryBufferCreateInfo ebi = { VK_STRUCTURE_TYPE_EXTERNAL_MEMORY_BUFFER_CREATE_INFO, .handleTypes = VK_EXTERNAL_MEMORY_HANDLE_TYPE_HOST_ALLOCATION_BIT_EXT };
    VkBufferCreateInfo hbci = { VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO, .pNext = &ebi, .size = HL, .usage = VK_BUFFER_USAGE_TRANSFER_DST_BIT };
    VkBuffer hb; vkCreateBuffer(d, &hbci, NULL, &hb);
    VkImportMemoryHostPointerInfoEXT imp = { VK_STRUCTURE_TYPE_IMPORT_MEMORY_HOST_POINTER_INFO_EXT, .handleType = VK_EXTERNAL_MEMORY_HANDLE_TYPE_HOST_ALLOCATION_BIT_EXT, .pHostPointer = host };
    VkMemoryAllocateInfo hai = { VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO, .pNext = &imp, .allocationSize = HL, .memoryTypeIndex = 0 };
    VkDeviceMemory hm; r = vkAllocateMemory(d, &hai, NULL, &hm); printf("vktest: host import %d\n", r); if (r) return 8;
    vkBindBufferMemory(d, hb, hm, 0);
    vkResetCommandBuffer(cb, 0);
    vkBeginCommandBuffer(cb, &cbi); vkCmdFillBuffer(cb, hb, 0, VK_WHOLE_SIZE, 0x105a5a5a); vkEndCommandBuffer(cb);
    r = vkQueueSubmit(qu, 1, &si, VK_NULL_HANDLE); w = vkQueueWaitIdle(qu);
    unsigned hok = 0; for (unsigned i = 0; i < HL / 4; i++) hok += host[i] == 0x105a5a5a;
    printf("vktest: host import fill %d/%d: %u of %u words in the process's own pages -> %s\n", r, w, hok, (unsigned)(HL / 4),
           hok == HL / 4 ? "PASS" : "FAIL");
    vkDestroyBuffer(d, hb, NULL); vkFreeMemory(d, hm, NULL);
    host[0] = 1; /* the pages are still the process's after the free */
    printf("vktest: pages still mapped after free -> PASS\n");
    return hok == HL / 4 ? 0 : 9;
}
