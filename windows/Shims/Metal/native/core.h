// Internal declarations of the Vulkan core. See include/metalvk.h for the interface.
//
// Every image stays in VK_IMAGE_LAYOUT_GENERAL from creation to destruction. That is
// what makes encoding on several threads, in any order, free of layout bookkeeping.
// Hazards are handled with a global memory barrier between encoders and dispatches.
#pragma once
#ifndef NOMINMAX
#define NOMINMAX
#endif
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>
#define VK_NO_PROTOTYPES
#define VK_USE_PLATFORM_WIN32_KHR
#include "vulkan/vulkan.h"
#include "metalvk.h"
#include <atomic>
#include <condition_variable>
#include <cstdio>
#include <cstring>
#include <deque>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <unordered_map>
#include <vector>

#define MVK_INSTANCE_FUNCTIONS(X) \
  X(vkDestroyInstance) X(vkEnumeratePhysicalDevices) X(vkGetPhysicalDeviceProperties2) X(vkGetPhysicalDeviceFeatures2) \
  X(vkGetPhysicalDeviceMemoryProperties2) X(vkGetPhysicalDeviceQueueFamilyProperties) X(vkGetPhysicalDeviceFormatProperties) \
  X(vkEnumerateDeviceExtensionProperties) X(vkCreateDevice) X(vkGetDeviceProcAddr) X(vkCreateWin32SurfaceKHR) X(vkDestroySurfaceKHR) \
  X(vkGetPhysicalDeviceSurfaceSupportKHR) X(vkGetPhysicalDeviceSurfaceCapabilitiesKHR) X(vkGetPhysicalDeviceSurfaceFormatsKHR) \
  X(vkGetPhysicalDeviceSurfacePresentModesKHR)
#define MVK_DEVICE_FUNCTIONS(X) \
  X(vkGetDeviceQueue) X(vkDeviceWaitIdle) X(vkQueueSubmit2) X(vkQueueWaitIdle) X(vkAllocateMemory) X(vkFreeMemory) X(vkMapMemory) \
  X(vkCreateBuffer) X(vkDestroyBuffer) X(vkGetBufferMemoryRequirements) X(vkBindBufferMemory) X(vkGetBufferDeviceAddress) \
  X(vkCreateImage) X(vkDestroyImage) X(vkGetImageMemoryRequirements2) X(vkBindImageMemory) X(vkCreateImageView) X(vkDestroyImageView) \
  X(vkCreateSampler) X(vkDestroySampler) X(vkCreateSemaphore) X(vkDestroySemaphore) X(vkWaitSemaphores) X(vkGetSemaphoreCounterValue) \
  X(vkCreateCommandPool) X(vkDestroyCommandPool) X(vkResetCommandPool) X(vkAllocateCommandBuffers) X(vkBeginCommandBuffer) X(vkEndCommandBuffer) \
  X(vkCreateQueryPool) X(vkDestroyQueryPool) X(vkResetQueryPool) X(vkGetQueryPoolResults) X(vkCmdWriteTimestamp2) \
  X(vkCreateShaderModule) X(vkDestroyShaderModule) \
  X(vkCreatePipelineCache) X(vkGetPipelineCacheData) X(vkCreateDescriptorSetLayout) X(vkCreatePipelineLayout) X(vkCreateGraphicsPipelines) \
  X(vkCreateComputePipelines) X(vkDestroyPipeline) X(vkCmdPipelineBarrier2) X(vkCmdBeginRendering) X(vkCmdEndRendering) X(vkCmdBindPipeline) \
  X(vkCmdPushConstants) X(vkCmdPushDescriptorSetKHR) X(vkCmdBindIndexBuffer) X(vkCmdDraw) X(vkCmdDrawIndexed) X(vkCmdDispatch) \
  X(vkCmdSetViewport) X(vkCmdSetScissor) X(vkCmdSetCullMode) X(vkCmdSetFrontFace) X(vkCmdSetPrimitiveTopology) X(vkCmdSetPrimitiveRestartEnable) \
  X(vkCmdSetDepthTestEnable) X(vkCmdSetDepthWriteEnable) X(vkCmdSetDepthCompareOp) X(vkCmdSetDepthBiasEnable) X(vkCmdSetDepthBias) \
  X(vkCmdSetBlendConstants) X(vkCmdSetStencilTestEnable) X(vkCmdSetStencilOp) X(vkCmdSetStencilReference) X(vkCmdSetStencilCompareMask) \
  X(vkCmdSetStencilWriteMask) X(vkCmdCopyBuffer) X(vkCmdCopyImage) X(vkCmdCopyBufferToImage) X(vkCmdCopyImageToBuffer) X(vkCmdBlitImage) \
  X(vkCmdFillBuffer) X(vkCmdClearColorImage) X(vkCmdClearDepthStencilImage) X(vkCreateSwapchainKHR) X(vkDestroySwapchainKHR) \
  X(vkGetSwapchainImagesKHR) X(vkAcquireNextImageKHR) X(vkQueuePresentKHR)
#define MVK_OPTIONAL_FUNCTIONS(X) \
  X(vkGetMemoryHostPointerPropertiesEXT) X(vkGetCalibratedTimestampsEXT) X(vkSetDebugUtilsObjectNameEXT) X(vkCmdBeginDebugUtilsLabelEXT) X(vkCmdEndDebugUtilsLabelEXT)

struct MVKTexture;
namespace mvk {
#define X(name) extern PFN_##name name;
MVK_INSTANCE_FUNCTIONS(X) MVK_DEVICE_FUNCTIONS(X) MVK_OPTIONAL_FUNCTIONS(X)
#undef X

struct Object {
  std::atomic<int> refs{1};
  std::atomic<uint64_t> stamp{0};  // The command buffer that last retained this object
  virtual ~Object() = default;
  virtual void name(const char *) {}
  void retain() { refs.fetch_add(1, std::memory_order_relaxed); }
  void release() { if (refs.fetch_sub(1, std::memory_order_acq_rel) == 1) delete this; }
};

// Memory. A heap hands out spans of large blocks of one memory type. Buffer blocks are
// one VkBuffer each, so a Metal buffer is only an offset in a block.
struct Block {
  VkDeviceMemory memory = VK_NULL_HANDLE;
  VkBuffer buffer = VK_NULL_HANDLE;
  uint64_t size = 0, address = 0;
  uint8_t *mapped = nullptr;
  bool dedicated = false;
  std::map<uint64_t, uint64_t> room;  // offset: size
};
struct Span {
  Block *block = nullptr;
  uint64_t offset = 0, size = 0;
  explicit operator bool() const { return block != nullptr; }
  uint8_t *mapped() const { return block->mapped ? block->mapped + offset : nullptr; }
  uint64_t address() const { return block->address + offset; }
};
struct Heap {
  uint32_t type = 0;
  uint64_t blockSize = 0;
  bool buffers = false, map = false;
  std::mutex mutex;
  std::vector<std::unique_ptr<Block>> blocks;
  Span take(uint64_t size, uint64_t alignment, VkImage dedicatedTo = VK_NULL_HANDLE);
  void give(Span &span);
  Block *grow(uint64_t size, bool dedicated, VkImage dedicatedTo);
};

struct Chunk { Span span; uint64_t used = 0; };
// Memory for one submission: setBytes, argument tables, staging.
struct Arena {
  Heap *heap = nullptr;
  std::vector<Chunk> chunks;
  struct Piece { uint8_t *data; uint64_t address; VkBuffer buffer; uint64_t offset; };
  Piece take(uint64_t size, uint64_t alignment = 16);
  void recycle();
};

struct Buffer : Object {
  uint64_t size = 0;
  int storage = 0;
  Span device;               // What the GPU reads
  std::mutex mutex;
  uint8_t *host = nullptr;   // What contents() returns
  enum { None, Small, Watched, External } kind = None;
  std::atomic<bool> exposed{false};
  std::atomic<bool> coherent{false};  // The GPU uses `host` itself, because it writes there
  bool all = false;          // Nothing of `host` is in `device` yet
  VkBuffer hostBuffer = VK_NULL_HANDLE;
  VkDeviceMemory hostMemory = VK_NULL_HANDLE;
  uint64_t hostAddress = 0;
  uint64_t batch = 0;        // the upload batch that last wrote this buffer
  ~Buffer() override;
  void *contents();
  void sync();               // Brings `device` up to date with `host`. Called at commit.
  void share();              // Makes the buffer coherent
  void upload(uint64_t offset, uint64_t length);
  uint64_t address() const { return coherent.load(std::memory_order_acquire) ? hostAddress : device.address(); }
  VkBuffer handle() const { return coherent ? hostBuffer : device.block->buffer; }
  uint64_t start() const { return coherent ? 0 : device.offset; }
};

struct Format { VkFormat vk; int block, blockHeight, bytes; VkImageAspectFlags aspect; int astc; VkFormat pair; };
const Format *format(int metal);

struct Sampler : Object { VkSampler handle = VK_NULL_HANDLE; };  // Handles live as long as the device

struct Texture : Object {
  MVKTextureDesc desc{};
  const Format *fmt = nullptr;
  Texture *parent = nullptr;
  VkImage image = VK_NULL_HANDLE;
  Span memory;
  VkImageView sampled = VK_NULL_HANDLE, storageView = VK_NULL_HANDLE;
  int baseLevel = 0, baseSlice = 0;  // in the image, of a view
  VkImageUsageFlags usage = 0;
  uint64_t upload = 0;  // the upload batch that last wrote this texture. Guarded by the batch.
  std::mutex mutex;
  struct Target { int level, slice, layers; bool volume; VkImageView view; };
  std::vector<Target> targets;
  ~Texture() override;
  void name(const char *) override;
  VkImageView target(int level, int slice, int plane, int layers);
  bool volume() const { return desc.type == 7; }
  int imageLayers() const { return desc.layers * (desc.type == 5 || desc.type == 6 ? 6 : 1); }
  int extent(int side, int level) const { return std::max(1, side >> level); }
};

struct Shader : Object {
  int stage = 0;
  std::string title;
  std::vector<uint32_t> code;
  uint32_t buffers = 0, writes = 0;
  int tables = 0;  // one more than the highest buffer index
  std::vector<MVKTextureSlot> textures;
  std::vector<MVKSamplerSlot> samplers;
  std::vector<VkSampler> fixed;
  std::vector<VkSpecializationMapEntry> entries;
  std::vector<uint8_t> data;
  uint32_t local[3] = {1, 1, 1};
  uint32_t groupConstants[3] = {};
  uint32_t fetch = 0;
  VkShaderModule module = VK_NULL_HANDLE, sampled = VK_NULL_HANDLE;  // for multisampled targets, if there is a difference
  ~Shader() override;
};

struct DepthState : Object { MVKDepthDesc desc; };

struct Layout { VkPipelineLayout handle = VK_NULL_HANDLE; };
struct Targets {
  VkFormat colors[8];
  int count;
  VkFormat depth, stencil;
  int samples;
  bool operator==(const Targets &o) const { return !memcmp(this, &o, sizeof *this); }
};
struct Variant { Targets targets; int topology, lines, clamp; uint32_t local[3]; VkPipeline handle; };
struct Pipeline : Object {
  bool compute = false;
  MVKRenderPipelineDesc desc{};
  std::string title;
  Shader *vertex = nullptr, *fragment = nullptr;  // `vertex` also holds a kernel
  Layout *layout = nullptr;
  Targets targets{};
  std::mutex mutex;
  std::vector<Variant> variants;
  ~Pipeline() override;
  VkPipeline render(const Targets &t, int topology, int lines, int clamp, std::string *reason = nullptr);
  VkPipeline kernel(const uint32_t local[3], std::string *reason = nullptr);
};

struct Stage {
  Buffer *buffers[31] = {};
  uint64_t offsets[31] = {};  // in the buffer, or an address if there is none
  Texture *textures[64] = {};
  Sampler *samplers[16] = {};
  uint64_t touched = ~0ull;  // texture slots changed since they were last pushed
  uint32_t touchedSamplers = ~0u;
  bool dirty = true;
  int written = 0;
  uint64_t table = 0;
  const Shader *fixedOf = nullptr;  // whose own samplers were pushed last
};

struct Commands : Object {
  VkCommandPool pool = VK_NULL_HANDLE;
  VkCommandBuffer cmd = VK_NULL_HANDLE;
  VkQueryPool times = VK_NULL_HANDLE;
  uint64_t id = 0;
  Arena arena;
  std::vector<Object *> kept;
  std::vector<Buffer *> buffers;
  enum { Idle, Render, Compute, Blit } encoder = Idle;
  bool labelled = false;

  Stage stages[3];
  Pipeline *pipeline = nullptr;
  VkPipeline bound = VK_NULL_HANDLE;
  Layout *layout = nullptr;
  uint64_t pushed[2] = {};   // the push constants: tables of the two stages
  Targets targets{};
  int width = 0, height = 0;
  // The pass as it was begun, to go on after an interruption.
  VkRenderingAttachmentInfo colors[8], depthPart, stencilPart;
  VkRenderingInfo pass{};
  Texture *passColors[8] = {};
  int passLevels[8] = {}, passSlices[8] = {};
  uint64_t grid = 0;  // threads of a dispatch, for kernels that ask
  DepthState *depth = nullptr;
  int fill = 0, clamp = 0, topology = -1, restart = -1;
  bool rebind = true, dispatched = false;
  VkBuffer indexBuffer = VK_NULL_HANDLE;
  uint64_t indexStart = 0;
  int indexType = -1;

  Commands();
  ~Commands() override;
  void begin();
  void reset();
  void keep(Object *o) {
    if (!o || o->stamp.load(std::memory_order_relaxed) == id) return;
    o->stamp.store(id, std::memory_order_relaxed);
    o->retain();
    kept.push_back(o);
  }
  void keep(Buffer *b) {
    if (!b || b->stamp.load(std::memory_order_relaxed) == id) return;
    keep(static_cast<Object *>(b));
    if (b->storage < 2) buffers.push_back(b);
  }
  void startEncoder(int kind, const char *label);
  void resources();          // tables, textures and samplers of the next draw or dispatch
  bool ready(int type);
  void applyDepth();
  void fetch();              // copies colour attachments for a shader that reads them
};

// Copies recorded outside of any command buffer. They run before the next commit.
struct Uploads {
  std::mutex mutex;
  Commands *commands = nullptr;
  uint64_t bytes = 0;
  VkCommandBuffer begin(Texture *t);  // mutex held. Orders this write after earlier ones of `t`.
};

struct Finished { uint64_t value; Commands *commands; MVKCompletion done; void *context; };

struct Device {
  VkInstance instance = VK_NULL_HANDLE;
  VkPhysicalDevice physical = VK_NULL_HANDLE;
  VkDevice handle = VK_NULL_HANDLE;
  VkQueue queue = VK_NULL_HANDLE;
  uint32_t family = 0;
  MVKDeviceInfo info{};
  VkPhysicalDeviceLimits limits{};
  uint32_t maxPush = 32;
  uint64_t importAlignment = 0;
  bool looseTopology = false, subgroupControl = false, validate = false, depthMin = false, calibrated = false, nullDescriptor = false;
  VkResolveModeFlags depthResolve = 0;
  Heap shared, upload, readback, images;
  std::mutex submit;  // the queue, the timeline and the order of `finished`
  VkSemaphore timeline = VK_NULL_HANDLE;
  uint64_t submitted = 0;
  Uploads uploads;
  std::mutex poolLock;
  std::vector<Commands *> spare;
  std::vector<Chunk> spareShared, spareUpload;
  std::mutex finishedLock;
  std::condition_variable finishedSignal;
  std::deque<Finished> finished;
  VkPipelineCache cache = VK_NULL_HANDLE;
  std::atomic<uint64_t> cacheChanged{0};
  std::atomic<bool> lost{false};
  double gpuZero = 0, period = 1e-9;  // seconds = gpuZero + ticks * period
  Span zero;  // stands in for unbound buffers
  std::atomic<uint64_t> allocated{0};
  std::mutex layoutLock, samplerLock;
  std::map<std::string, std::unique_ptr<Layout>> layouts;
  std::map<std::string, VkSampler> samplers;
  std::mutex copyLock;
  std::vector<struct ::MVKTexture *> copies;  // of colour attachments, newest last
};
extern Device &device;
extern std::atomic<int> validationErrors;

VkSampler sampler(const MVKSamplerDesc &d);
void logLine(const char *format, ...);
bool check(VkResult r, const char *what);
Commands *obtain();
void recycle(Commands *c);
uint64_t submit(Commands *c, MVKCompletion done, void *context, const VkSemaphoreSubmitInfo *wait = nullptr, const VkSemaphoreSubmitInfo *signal = nullptr);
void flushUploads();        // submits on its own
void waitFor(uint64_t value);
void memoryBarrier(VkCommandBuffer cmd);
void mipmaps(VkCommandBuffer cmd, Texture *t);
void nameObject(VkObjectType type, uint64_t handle, const char *name);
void spanSeen(uint64_t from, uint64_t size, int type, bool gone);
uint32_t markBegin(VkCommandBuffer cmd, const char *what);  // debugging, see device.cpp
void markEnd(VkCommandBuffer cmd, uint32_t n);
void decodeASTC(const uint8_t *from, size_t rowBytes, int block, int width, int height, bool srgb, uint8_t *to, size_t toRow);
void parallel(int count, int grain, void (*body)(void *, int, int), void *context);
inline uint64_t align(uint64_t v, uint64_t a) { return (v + a - 1) / a * a; }
}  // namespace mvk

struct MVKBuffer : mvk::Buffer {};
struct MVKTexture : mvk::Texture {};
struct MVKSampler : mvk::Sampler {};
struct MVKShader : mvk::Shader {};
struct MVKDepthState : mvk::DepthState {};
struct MVKPipeline : mvk::Pipeline {};
struct MVKCommands : mvk::Commands {};
