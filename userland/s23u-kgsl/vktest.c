/* vktest: Turnip (KGSL) from an iOS process under ikernel. Enumerates the GPU, makes a device and has it fill a buffer. */
#include <dlfcn.h>
#include <stdio.h>
#include <string.h>
#include <vulkan/vulkan.h>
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
    VkDeviceCreateInfo dci = { VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO, .queueCreateInfoCount = 1, .pQueueCreateInfos = &q };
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
    return ok == 1u << 18 ? 0 : 6;
}
