// The Vulkan device: start-up, memory, submission and completion.
#include "core.h"
#include <algorithm>
#include <cstdarg>
#include <filesystem>

namespace mvk {
#define X(name) PFN_##name name = nullptr;
MVK_INSTANCE_FUNCTIONS(X) MVK_DEVICE_FUNCTIONS(X) MVK_OPTIONAL_FUNCTIONS(X)
#undef X
Device &device = *new Device;  // never destroyed: the completion thread outlives main
std::atomic<int> validationErrors{0};
static PFN_vkGetInstanceProcAddr vkGetInstanceProcAddr;

void logLine(const char *format, ...) {
  char text[2048];
  va_list list;
  va_start(list, format);
  vsnprintf(text, sizeof text, format, list);
  va_end(list);
  fprintf(stderr, "[Metal] %s\n", text);
  fflush(stderr);
}
void markReport();
bool check(VkResult r, const char *what) {
  if (r >= 0) return true;
  if (r == VK_ERROR_DEVICE_LOST) { device.lost = true; markReport(); }
  logLine("%s failed with %d", what, r);
  return false;
}
// What lives, or lived, at an address.
namespace {
struct Seen { uint64_t from, size; bool gone; int type; };
std::mutex seenLock;
std::vector<Seen> seen;
}
void spanSeen(uint64_t from, uint64_t size, int type, bool gone) {
  static const bool on = getenv("SD_MARK") != nullptr;
  if (!on) return;
  std::lock_guard hold(seenLock);
  if (gone) { for (auto &s : seen) if (s.from == from && !s.gone) s.gone = true; } else seen.push_back({from, size, false, type});
}
static void spanReport(uint64_t at) {
  std::lock_guard hold(seenLock);
  for (auto &s : seen) logLine("  all %llx +%llx memory %d %s", s.from, s.size, s.type, s.gone ? "FREED" : "alive");
  for (auto &s : seen) if (at + 65536 >= s.from && at < s.from + s.size + 65536) logLine("  block %llx size %llx memory %d %s, offset %lld", s.from, s.size, s.type, s.gone ? "FREED" : "alive", (long long)(at - s.from));
}
// With SD_MARK the card writes down each draw that it begins and ends. After a reset the last ones are printed.
namespace {
struct Mark { char what[120]; };
Mark marks[65536];
std::atomic<uint32_t> marked{0};
VkBuffer markBuffer = VK_NULL_HANDLE;
VkDeviceMemory markMemory = VK_NULL_HANDLE;
volatile uint32_t *markWords = nullptr;
PFN_vkCmdWriteBufferMarkerAMD writeMark = nullptr;
std::once_flag markOnce;
}
static void faultReport() {
  auto get = (PFN_vkGetDeviceFaultInfoEXT)vkGetDeviceProcAddr(device.handle, "vkGetDeviceFaultInfoEXT");
  if (!get) { logLine("no fault report"); return; }
  VkDeviceFaultCountsEXT n{VK_STRUCTURE_TYPE_DEVICE_FAULT_COUNTS_EXT};
  VkResult r = get(device.handle, &n, nullptr);
  logLine("fault: %d, %u addresses, %u vendor", r, n.addressInfoCount, n.vendorInfoCount);
  std::vector<VkDeviceFaultAddressInfoEXT> a(n.addressInfoCount); std::vector<VkDeviceFaultVendorInfoEXT> v(n.vendorInfoCount);
  n.vendorBinarySize = 0;
  VkDeviceFaultInfoEXT i{VK_STRUCTURE_TYPE_DEVICE_FAULT_INFO_EXT, nullptr, "", a.data(), v.data(), nullptr};
  get(device.handle, &n, &i);
  logLine("fault: %s", i.description);
  for (auto &x : a) { logLine("fault address type %d %llx precision %llx", x.addressType, x.reportedAddress, x.addressPrecision); spanReport(x.reportedAddress); }
  for (auto &x : v) logLine("fault vendor %s %llx %llx", x.description, x.vendorFaultCode, x.vendorFaultData);
}
static void startMarks() {
  writeMark = (PFN_vkCmdWriteBufferMarkerAMD)vkGetDeviceProcAddr(device.handle, "vkCmdWriteBufferMarkerAMD");
  if (!writeMark) { logLine("no markers"); return; }
  auto create = (PFN_vkCreateBuffer)vkGetDeviceProcAddr(device.handle, "vkCreateBuffer");
  auto needs = (PFN_vkGetBufferMemoryRequirements)vkGetDeviceProcAddr(device.handle, "vkGetBufferMemoryRequirements");
  auto give = (PFN_vkAllocateMemory)vkGetDeviceProcAddr(device.handle, "vkAllocateMemory");
  auto bind = (PFN_vkBindBufferMemory)vkGetDeviceProcAddr(device.handle, "vkBindBufferMemory");
  auto map = (PFN_vkMapMemory)vkGetDeviceProcAddr(device.handle, "vkMapMemory");
  VkBufferCreateInfo c{VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO, nullptr, 0, 65536 * 8, VK_BUFFER_USAGE_TRANSFER_DST_BIT};
  create(device.handle, &c, nullptr, &markBuffer);
  VkMemoryRequirements r; needs(device.handle, markBuffer, &r);
  VkPhysicalDeviceMemoryProperties2 m{VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_MEMORY_PROPERTIES_2};
  vkGetPhysicalDeviceMemoryProperties2(device.physical, &m);
  for (uint32_t i = 0; i < m.memoryProperties.memoryTypeCount; i++) {
    const auto f = m.memoryProperties.memoryTypes[i].propertyFlags;
    const auto want = VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT;
    if (!(r.memoryTypeBits >> i & 1) || (f & want) != VkMemoryPropertyFlags(want) || (f & (VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT | VK_MEMORY_PROPERTY_DEVICE_COHERENT_BIT_AMD))) continue;
    VkMemoryAllocateInfo a{VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO, nullptr, r.size, i};
    if (give(device.handle, &a, nullptr, &markMemory) != VK_SUCCESS) continue;
    bind(device.handle, markBuffer, markMemory, 0);
    map(device.handle, markMemory, 0, VK_WHOLE_SIZE, 0, (void **)&markWords);
    break;
  }
  if (!markWords) writeMark = nullptr;
}
uint32_t markBegin(VkCommandBuffer cmd, const char *what) {
  static const bool on = getenv("SD_MARK") != nullptr;
  if (!on) return 0;
  std::call_once(markOnce, startMarks);
  if (!writeMark) return 0;
  uint32_t n = ++marked, i = n & 65535;
  snprintf(marks[i].what, sizeof marks[i].what, "%s", what);
  writeMark(cmd, VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT, markBuffer, i * 8, n);
  return n;
}
void markEnd(VkCommandBuffer cmd, uint32_t n) { if (n) writeMark(cmd, VK_PIPELINE_STAGE_BOTTOM_OF_PIPE_BIT, markBuffer, (n & 65535) * 8 + 4, n); }
void markReport() {
  static std::atomic<bool> told{false};
  if (told.exchange(true)) return;
  faultReport();
  if (!markWords) return;
  uint32_t last = marked, shown = 0;
  logLine("marks: %u draws recorded", last);
  for (uint32_t n = last > 65000 ? last - 65000 : 1; n <= last && shown < 40; n++) {
    uint32_t i = n & 65535;
    if (markWords[2 * i] == n && markWords[2 * i + 1] != n) { logLine("begun, not ended: %u %s", n, marks[i].what); shown++; }
  }
}
void nameObject(VkObjectType type, uint64_t handle, const char *name) {
  if (!vkSetDebugUtilsObjectNameEXT || !name || !handle) return;
  VkDebugUtilsObjectNameInfoEXT info{VK_STRUCTURE_TYPE_DEBUG_UTILS_OBJECT_NAME_INFO_EXT, nullptr, type, handle, name};
  vkSetDebugUtilsObjectNameEXT(device.handle, &info);
}

// MARK: Memory

static uint32_t memoryType(uint32_t allowed, VkMemoryPropertyFlags wanted, VkMemoryPropertyFlags avoided) {
  VkPhysicalDeviceMemoryProperties2 m{VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_MEMORY_PROPERTIES_2};
  vkGetPhysicalDeviceMemoryProperties2(device.physical, &m);
  for (VkMemoryPropertyFlags avoid : {avoided, VkMemoryPropertyFlags(0)})
    for (uint32_t i = 0; i < m.memoryProperties.memoryTypeCount; i++) {
      auto flags = m.memoryProperties.memoryTypes[i].propertyFlags;
      if ((allowed >> i & 1) && (flags & wanted) == wanted && !(flags & avoid)) return i;
    }
  return ~0u;
}
static const VkBufferUsageFlags allBuffers = VK_BUFFER_USAGE_STORAGE_BUFFER_BIT | VK_BUFFER_USAGE_UNIFORM_BUFFER_BIT |
  VK_BUFFER_USAGE_INDEX_BUFFER_BIT | VK_BUFFER_USAGE_INDIRECT_BUFFER_BIT | VK_BUFFER_USAGE_TRANSFER_SRC_BIT |
  VK_BUFFER_USAGE_TRANSFER_DST_BIT | VK_BUFFER_USAGE_SHADER_DEVICE_ADDRESS_BIT;

Block *Heap::grow(uint64_t size, bool dedicated, VkImage dedicatedTo) {
  auto b = std::make_unique<Block>();
  b->size = size;
  b->dedicated = dedicated;
  if (buffers) {
    VkBufferCreateInfo c{VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO};
    c.size = size;
    c.usage = allBuffers;
    if (!check(vkCreateBuffer(device.handle, &c, nullptr, &b->buffer), "vkCreateBuffer")) return nullptr;
    VkMemoryRequirements need;
    vkGetBufferMemoryRequirements(device.handle, b->buffer, &need);
    size = need.size;
  }
  VkMemoryAllocateFlagsInfo flags{VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_FLAGS_INFO};
  flags.flags = VK_MEMORY_ALLOCATE_DEVICE_ADDRESS_BIT;
  VkMemoryDedicatedAllocateInfo only{VK_STRUCTURE_TYPE_MEMORY_DEDICATED_ALLOCATE_INFO};
  only.image = dedicatedTo;
  VkMemoryAllocateInfo a{VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO};
  a.pNext = buffers ? (void *)&flags : dedicatedTo ? (void *)&only : nullptr;
  a.allocationSize = size;
  a.memoryTypeIndex = type;
  VkResult r = vkAllocateMemory(device.handle, &a, nullptr, &b->memory);
  if (r != VK_SUCCESS) {
    logLine("no %llu MB of memory type %u (%d)", size >> 20, type, r);
    if (b->buffer) vkDestroyBuffer(device.handle, b->buffer, nullptr);
    return nullptr;
  }
  if (buffers) {
    vkBindBufferMemory(device.handle, b->buffer, b->memory, 0);
    VkBufferDeviceAddressInfo at{VK_STRUCTURE_TYPE_BUFFER_DEVICE_ADDRESS_INFO, nullptr, b->buffer};
    b->address = vkGetBufferDeviceAddress(device.handle, &at);
    spanSeen(b->address, b->size, int(type), false);
  }
  if (map) check(vkMapMemory(device.handle, b->memory, 0, VK_WHOLE_SIZE, 0, (void **)&b->mapped), "vkMapMemory");
  b->room[0] = b->size;
  device.allocated += b->size;
  blocks.push_back(std::move(b));
  return blocks.back().get();
}
Span Heap::take(uint64_t size, uint64_t alignment, VkImage dedicatedTo) {
  size = align(std::max<uint64_t>(size, 1), 256);
  alignment = std::max<uint64_t>(alignment, 256);
  std::lock_guard hold(mutex);
  bool own = dedicatedTo || size > blockSize / 2;
  if (!own)
    for (auto &b : blocks) {
      if (b->dedicated) continue;
      for (auto it = b->room.begin(); it != b->room.end(); ++it) {
        uint64_t start = align(it->first, alignment), end = it->first + it->second;
        if (start + size > end) continue;
        uint64_t before = start - it->first, after = end - start - size;
        if (before) it->second = before; else b->room.erase(it);
        if (after) b->room[start + size] = after;
        return {b.get(), start, size};
      }
    }
  Block *b = grow(own ? size : blockSize, own, dedicatedTo);
  if (!b) return {};
  b->room.clear();
  if (b->size > size) b->room[size] = b->size - size;
  return {b, 0, size};
}
void Heap::give(Span &span) {
  if (!span) return;
  std::lock_guard hold(mutex);
  Block *b = span.block;
  auto it = b->room.emplace(span.offset, span.size).first;
  span = {};
  if (auto next = std::next(it); next != b->room.end() && it->first + it->second == next->first) {
    it->second += next->second;
    b->room.erase(next);
  }
  if (it != b->room.begin()) {
    auto last = std::prev(it);
    if (last->first + last->second == it->first) { last->second += it->second; b->room.erase(it); }
  }
  if (b->room.size() != 1 || b->room.begin()->second != b->size) return;
  // Keep one empty block for the next allocation.
  bool other = std::any_of(blocks.begin(), blocks.end(), [&](auto &o) {
    return o.get() != b && !o->dedicated && o->room.size() == 1 && o->room.begin()->second == o->size;
  });
  if (!b->dedicated && !other) return;
  if (b->buffer) spanSeen(b->address, 0, 0, true);
  if (b->buffer) vkDestroyBuffer(device.handle, b->buffer, nullptr);
  vkFreeMemory(device.handle, b->memory, nullptr);
  device.allocated -= b->size;
  blocks.erase(std::find_if(blocks.begin(), blocks.end(), [&](auto &o) { return o.get() == b; }));
}

static const uint64_t chunkSize = 1 << 20;
Arena::Piece Arena::take(uint64_t size, uint64_t alignment) {
  uint64_t at = chunks.empty() ? 0 : align(chunks.back().used, alignment);
  if (chunks.empty() || at + size > chunks.back().span.size) {
    Chunk c;
    if (size <= chunkSize) {
      std::lock_guard hold(device.poolLock);
      auto &spare = heap == &device.shared ? device.spareShared : device.spareUpload;
      if (!spare.empty()) { c = spare.back(); spare.pop_back(); }
    }
    if (!c.span) c.span = heap->take(std::max(size, chunkSize), 256);
    if (!c.span) return {};
    c.used = at = 0;
    // A large piece goes below the chunk in use, which still has room.
    if (size > chunkSize && !chunks.empty()) {
      chunks.insert(chunks.end() - 1, c);
      chunks[chunks.size() - 2].used = size;
      return {c.span.mapped(), c.span.address(), c.span.block->buffer, c.span.offset};
    }
    chunks.push_back(c);
  }
  Chunk &c = chunks.back();
  c.used = at + size;
  return {c.span.mapped() + at, c.span.address() + at, c.span.block->buffer, c.span.offset + at};
}
void Arena::recycle() {
  for (auto &c : chunks) {
    bool keep = c.span.size == chunkSize;
    if (keep) {
      std::lock_guard hold(device.poolLock);
      auto &spare = heap == &device.shared ? device.spareShared : device.spareUpload;
      if ((keep = spare.size() < 64)) spare.push_back({c.span, 0});
    }
    if (!keep) heap->give(c.span);
  }
  chunks.clear();
}

// MARK: Commands and completion

Commands::Commands() {
  VkCommandPoolCreateInfo p{VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO};
  p.flags = VK_COMMAND_POOL_CREATE_TRANSIENT_BIT;
  p.queueFamilyIndex = device.family;
  check(vkCreateCommandPool(device.handle, &p, nullptr, &pool), "vkCreateCommandPool");
  VkCommandBufferAllocateInfo a{VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO, nullptr, pool, VK_COMMAND_BUFFER_LEVEL_PRIMARY, 1};
  check(vkAllocateCommandBuffers(device.handle, &a, &cmd), "vkAllocateCommandBuffers");
  VkQueryPoolCreateInfo q{VK_STRUCTURE_TYPE_QUERY_POOL_CREATE_INFO};
  q.queryType = VK_QUERY_TYPE_TIMESTAMP;
  q.queryCount = 2;
  check(vkCreateQueryPool(device.handle, &q, nullptr, &times), "vkCreateQueryPool");
}
Commands::~Commands() {
  reset();
  vkDestroyQueryPool(device.handle, times, nullptr);
  vkDestroyCommandPool(device.handle, pool, nullptr);
}
void Commands::begin() {
  static std::atomic<uint64_t> next{1};
  id = next++;
  arena.heap = device.shared.map ? &device.shared : &device.upload;
  VkCommandBufferBeginInfo b{VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO};
  b.flags = VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT;
  check(vkBeginCommandBuffer(cmd, &b), "vkBeginCommandBuffer");
  vkResetQueryPool(device.handle, times, 0, 2);
  vkCmdWriteTimestamp2(cmd, VK_PIPELINE_STAGE_2_TOP_OF_PIPE_BIT, times, 0);
}
void Commands::reset() {
  for (auto *o : kept) o->release();
  kept.clear();
  buffers.clear();
  arena.recycle();
  encoder = Idle;
}
Commands *obtain() {
  Commands *c = nullptr;
  {
    std::lock_guard hold(device.poolLock);
    if (!device.spare.empty()) { c = device.spare.back(); device.spare.pop_back(); }
  }
  if (!c) c = new MVKCommands;
  else vkResetCommandPool(device.handle, c->pool, 0);
  c->refs = 1;
  c->begin();
  return c;
}
void recycle(Commands *c) {
  c->reset();
  {
    std::lock_guard hold(device.poolLock);
    if (device.spare.size() < 32) { device.spare.push_back(c); return; }
  }
  delete c;
}

void memoryBarrier(VkCommandBuffer cmd) {
  VkMemoryBarrier2 m{VK_STRUCTURE_TYPE_MEMORY_BARRIER_2};
  m.srcStageMask = m.dstStageMask = VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT;
  m.srcAccessMask = VK_ACCESS_2_MEMORY_WRITE_BIT;
  m.dstAccessMask = VK_ACCESS_2_MEMORY_READ_BIT | VK_ACCESS_2_MEMORY_WRITE_BIT;
  VkDependencyInfo d{VK_STRUCTURE_TYPE_DEPENDENCY_INFO};
  d.memoryBarrierCount = 1;
  d.pMemoryBarriers = &m;
  vkCmdPipelineBarrier2(cmd, &d);
}

static void finish(Commands *c) {
  VkMemoryBarrier2 m{VK_STRUCTURE_TYPE_MEMORY_BARRIER_2, nullptr, VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT, VK_ACCESS_2_MEMORY_WRITE_BIT,
                     VK_PIPELINE_STAGE_2_HOST_BIT, VK_ACCESS_2_HOST_READ_BIT};
  VkDependencyInfo d{VK_STRUCTURE_TYPE_DEPENDENCY_INFO};
  d.memoryBarrierCount = 1;
  d.pMemoryBarriers = &m;
  vkCmdPipelineBarrier2(c->cmd, &d);
  vkCmdWriteTimestamp2(c->cmd, VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT, c->times, 1);
  check(vkEndCommandBuffer(c->cmd), "vkEndCommandBuffer");
}
// device.submit is held.
static uint64_t send(Commands *c, MVKCompletion done, void *context, const VkSemaphoreSubmitInfo *wait, const VkSemaphoreSubmitInfo *signal) {
  finish(c);
  VkCommandBufferSubmitInfo b{VK_STRUCTURE_TYPE_COMMAND_BUFFER_SUBMIT_INFO, nullptr, c->cmd, 0};
  VkSemaphoreSubmitInfo signals[2] = {{VK_STRUCTURE_TYPE_SEMAPHORE_SUBMIT_INFO}};
  uint64_t value = ++device.submitted;
  signals[0].semaphore = device.timeline;
  signals[0].value = value;
  signals[0].stageMask = VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT;
  if (signal) signals[1] = *signal;
  VkSubmitInfo2 s{VK_STRUCTURE_TYPE_SUBMIT_INFO_2};
  s.commandBufferInfoCount = 1;
  s.pCommandBufferInfos = &b;
  s.waitSemaphoreInfoCount = wait ? 1 : 0;
  s.pWaitSemaphoreInfos = wait;
  s.signalSemaphoreInfoCount = signal ? 2 : 1;
  s.pSignalSemaphoreInfos = signals;
  if (!check(vkQueueSubmit2(device.queue, 1, &s, VK_NULL_HANDLE), "vkQueueSubmit2")) device.lost = true;
  {
    std::lock_guard hold(device.finishedLock);
    device.finished.push_back({value, c, done, context});
  }
  device.finishedSignal.notify_one();
  return value;
}
// device.submit is held, device.uploads.mutex is not.
static void sendUploads() {
  Commands *up;
  {
    std::lock_guard hold(device.uploads.mutex);
    up = device.uploads.commands;
    device.uploads.commands = nullptr;
    device.uploads.bytes = 0;
  }
  if (!up) return;
  send(up, nullptr, nullptr, nullptr, nullptr);
}
uint64_t submit(Commands *c, MVKCompletion done, void *context, const VkSemaphoreSubmitInfo *wait, const VkSemaphoreSubmitInfo *signal) {
  std::lock_guard hold(device.submit);
  for (auto *b : c->buffers) b->sync();
  sendUploads();
  return send(c, done, context, wait, signal);
}
void flushUploads() {
  std::lock_guard hold(device.submit);
  sendUploads();
}
void waitFor(uint64_t value) {
  VkSemaphoreWaitInfo w{VK_STRUCTURE_TYPE_SEMAPHORE_WAIT_INFO};
  w.semaphoreCount = 1;
  w.pSemaphores = &device.timeline;
  w.pValues = &value;
  while (!device.lost) {
    VkResult r = vkWaitSemaphores(device.handle, &w, 1000000000ull);
    if (r == VK_SUCCESS) return;
    if (r != VK_TIMEOUT) { check(r, "vkWaitSemaphores"); device.lost = true; }
  }
}
VkCommandBuffer Uploads::begin(Texture *t) {
  if (!commands) {
    commands = obtain();
    commands->arena.heap = &device.upload;
    memoryBarrier(commands->cmd);
  }
  while (t && t->parent) t = t->parent;
  if (t) {
    if (t->upload == commands->id) memoryBarrier(commands->cmd);
    t->upload = commands->id;
    commands->keep(t);
  }
  return commands->cmd;
}

static void calibrate() {
  if (!device.calibrated) return;
  VkCalibratedTimestampInfoEXT info[2] = {{VK_STRUCTURE_TYPE_CALIBRATED_TIMESTAMP_INFO_EXT, nullptr, VK_TIME_DOMAIN_DEVICE_EXT},
                                          {VK_STRUCTURE_TYPE_CALIBRATED_TIMESTAMP_INFO_EXT, nullptr, VK_TIME_DOMAIN_QUERY_PERFORMANCE_COUNTER_EXT}};
  uint64_t stamps[2], deviation;
  if (vkGetCalibratedTimestampsEXT(device.handle, 2, info, stamps, &deviation) != VK_SUCCESS) return;
  LARGE_INTEGER f;
  QueryPerformanceFrequency(&f);
  device.gpuZero = double(stamps[1]) / double(f.QuadPart) - double(stamps[0]) * device.period;
}
static void saveCache();
static void complete() {
  SetThreadDescription(GetCurrentThread(), L"Metal completion");
  uint64_t saved = 0, seen = 0;
  ULONGLONG since = GetTickCount64(), calibratedAt = 0;
  for (;;) {
    Finished f{};
    {
      std::unique_lock hold(device.finishedLock);
      device.finishedSignal.wait_for(hold, std::chrono::seconds(2), [] { return !device.finished.empty(); });
      if (!device.finished.empty()) { f = device.finished.front(); device.finished.pop_front(); }
    }
    ULONGLONG now = GetTickCount64();
    if (uint64_t c = device.cacheChanged; c != seen) { seen = c; since = now; }
    else if (seen != saved && now - since > 3000) { saved = seen; saveCache(); }
    if (now - calibratedAt > 10000) { calibratedAt = now; calibrate(); }
    if (!f.commands) continue;
    waitFor(f.value);
    uint64_t t[2] = {};
    bool timed = !device.lost && vkGetQueryPoolResults(device.handle, f.commands->times, 0, 2, sizeof t, t, 8, VK_QUERY_RESULT_64_BIT) == VK_SUCCESS;
    if (f.done) f.done(f.context, device.lost, timed ? device.gpuZero + t[0] * device.period : 0, timed ? device.gpuZero + t[1] * device.period : 0);
    recycle(f.commands);
  }
}

// MARK: Pipeline cache

static std::filesystem::path cachePath() {
  wchar_t base[MAX_PATH];
  DWORD n = GetEnvironmentVariableW(L"LOCALAPPDATA", base, MAX_PATH);
  if (!n || n >= MAX_PATH) return {};
  return std::filesystem::path(base) / L"SuperdreamPort" / L"pipeline.cache";
}
static std::mutex cacheLock;
static void saveCache() {
  std::lock_guard hold(cacheLock);
  auto path = cachePath();
  if (path.empty() || device.lost) return;
  size_t size = 0;
  if (vkGetPipelineCacheData(device.handle, device.cache, &size, nullptr) != VK_SUCCESS || !size) return;
  std::vector<uint8_t> data(size);
  if (vkGetPipelineCacheData(device.handle, device.cache, &size, data.data()) != VK_SUCCESS) return;
  std::error_code e;
  std::filesystem::create_directories(path.parent_path(), e);
  auto part = path;
  part += L"." + std::to_wstring(GetCurrentProcessId());
  FILE *f = _wfopen(part.c_str(), L"wb");
  if (!f) return;
  bool whole = fwrite(data.data(), 1, size, f) == size;
  whole = fclose(f) == 0 && whole;
  if (!whole || !MoveFileExW(part.c_str(), path.c_str(), MOVEFILE_REPLACE_EXISTING)) DeleteFileW(part.c_str());
}
static void openCache() {
  std::vector<uint8_t> data;
  if (FILE *f = _wfopen(cachePath().c_str(), L"rb")) {
    fseek(f, 0, SEEK_END);
    data.resize(std::max(0l, ftell(f)));
    fseek(f, 0, SEEK_SET);
    data.resize(fread(data.data(), 1, data.size(), f));
    fclose(f);
  }
  // Drivers must reject foreign data, but a damaged header is cheap to spot here.
  VkPhysicalDeviceProperties2 p{VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PROPERTIES_2};
  vkGetPhysicalDeviceProperties2(device.physical, &p);
  VkPipelineCacheHeaderVersionOne h;
  if (data.size() < sizeof h || (memcpy(&h, data.data(), sizeof h), h.vendorID != p.properties.vendorID) ||
      h.deviceID != p.properties.deviceID || memcmp(h.pipelineCacheUUID, p.properties.pipelineCacheUUID, VK_UUID_SIZE)) data.clear();
  VkPipelineCacheCreateInfo c{VK_STRUCTURE_TYPE_PIPELINE_CACHE_CREATE_INFO};
  c.initialDataSize = data.size();
  c.pInitialData = data.data();
  if (vkCreatePipelineCache(device.handle, &c, nullptr, &device.cache) != VK_SUCCESS) {
    c.initialDataSize = 0;
    vkCreatePipelineCache(device.handle, &c, nullptr, &device.cache);
  }
}

// MARK: Start-up

static VkBool32 VKAPI_PTR report(VkDebugUtilsMessageSeverityFlagBitsEXT severity, VkDebugUtilsMessageTypeFlagsEXT,
                                 const VkDebugUtilsMessengerCallbackDataEXT *d, void *) {
  bool error = severity >= VK_DEBUG_UTILS_MESSAGE_SEVERITY_ERROR_BIT_EXT;
  if (error) validationErrors++;
  logLine("%s: %s", error ? "VALIDATION ERROR" : "validation warning", d->pMessage);
  return VK_FALSE;
}
static void findLayers() {
  namespace fs = std::filesystem;
  wchar_t exe[MAX_PATH];
  GetModuleFileNameW(nullptr, exe, MAX_PATH);
  for (fs::path start : {fs::path(exe), fs::current_path() / "x"})
    for (fs::path p = start.parent_path(); !p.empty(); p = p.parent_path()) {
      for (const char *at : {"tools/vulkan/Bin", "Bin"}) {
        std::error_code e;
        if (fs::exists(p / at / "VkLayer_khronos_validation.json", e)) {
          SetEnvironmentVariableW(L"VK_ADD_LAYER_PATH", (p / at).make_preferred().c_str());
          return;
        }
      }
      if (p == p.root_path()) break;
    }
}
static std::string variable(const char *name) {
  char v[256];
  DWORD n = GetEnvironmentVariableA(name, v, sizeof v);
  return n && n < sizeof v ? std::string(v, n) : std::string();
}

static std::string start() {
  std::string validate = variable("SD_VALIDATE");
  device.validate = !validate.empty() && validate != "0";
  if (device.validate) findLayers();
  HMODULE lib = LoadLibraryW(L"vulkan-1.dll");
  if (!lib) return "vulkan-1.dll is missing. Install a current graphics driver.";
  vkGetInstanceProcAddr = (PFN_vkGetInstanceProcAddr)(void *)GetProcAddress(lib, "vkGetInstanceProcAddr");
  auto createInstance = (PFN_vkCreateInstance)vkGetInstanceProcAddr(nullptr, "vkCreateInstance");
  auto instanceLayers = (PFN_vkEnumerateInstanceLayerProperties)vkGetInstanceProcAddr(nullptr, "vkEnumerateInstanceLayerProperties");

  VkApplicationInfo app{VK_STRUCTURE_TYPE_APPLICATION_INFO, nullptr, "Superdream", 1, "Superdream Metal", 1, VK_API_VERSION_1_3};
  std::vector<const char *> extensions{VK_KHR_SURFACE_EXTENSION_NAME, VK_KHR_WIN32_SURFACE_EXTENSION_NAME}, layers;
  VkDebugUtilsMessengerCreateInfoEXT messenger{VK_STRUCTURE_TYPE_DEBUG_UTILS_MESSENGER_CREATE_INFO_EXT};
  messenger.messageSeverity = VK_DEBUG_UTILS_MESSAGE_SEVERITY_WARNING_BIT_EXT | VK_DEBUG_UTILS_MESSAGE_SEVERITY_ERROR_BIT_EXT;
  messenger.messageType = VK_DEBUG_UTILS_MESSAGE_TYPE_VALIDATION_BIT_EXT | VK_DEBUG_UTILS_MESSAGE_TYPE_GENERAL_BIT_EXT;
  messenger.pfnUserCallback = report;
  VkValidationFeatureEnableEXT sync = VK_VALIDATION_FEATURE_ENABLE_SYNCHRONIZATION_VALIDATION_EXT;
  VkValidationFeaturesEXT features{VK_STRUCTURE_TYPE_VALIDATION_FEATURES_EXT, nullptr, 1, &sync};
  if (device.validate) {
    uint32_t n = 0;
    instanceLayers(&n, nullptr);
    std::vector<VkLayerProperties> all(n);
    instanceLayers(&n, all.data());
    bool found = std::any_of(all.begin(), all.end(), [](auto &l) { return !strcmp(l.layerName, "VK_LAYER_KHRONOS_validation"); });
    if (found) {
      layers.push_back("VK_LAYER_KHRONOS_validation");
      extensions.push_back(VK_EXT_DEBUG_UTILS_EXTENSION_NAME);
      extensions.push_back(VK_EXT_VALIDATION_FEATURES_EXTENSION_NAME);
      if (validate == "sync") messenger.pNext = &features;
      logLine("validation is on%s", validate == "sync" ? ", with synchronisation" : "");
    } else {
      // A test that asked for validation must not pass without it.
      validationErrors++;
      logLine("VALIDATION ERROR: the validation layer was not found");
      device.validate = false;
    }
  }
  VkInstanceCreateInfo ic{VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO};
  ic.pNext = device.validate ? &messenger : nullptr;
  ic.pApplicationInfo = &app;
  ic.enabledExtensionCount = uint32_t(extensions.size());
  ic.ppEnabledExtensionNames = extensions.data();
  ic.enabledLayerCount = uint32_t(layers.size());
  ic.ppEnabledLayerNames = layers.data();
  if (VkResult r = createInstance(&ic, nullptr, &device.instance); r != VK_SUCCESS) return "vkCreateInstance failed with " + std::to_string(r);
#define X(name) name = (PFN_##name)vkGetInstanceProcAddr(device.instance, #name);
  MVK_INSTANCE_FUNCTIONS(X)
#undef X
  if (device.validate) {
    auto create = (PFN_vkCreateDebugUtilsMessengerEXT)vkGetInstanceProcAddr(device.instance, "vkCreateDebugUtilsMessengerEXT");
    VkDebugUtilsMessengerEXT handle;
    messenger.pNext = nullptr;
    create(device.instance, &messenger, nullptr, &handle);
  }

  uint32_t n = 0;
  vkEnumeratePhysicalDevices(device.instance, &n, nullptr);
  std::vector<VkPhysicalDevice> all(n);
  vkEnumeratePhysicalDevices(device.instance, &n, all.data());
  int best = -1;
  for (auto p : all) {
    VkPhysicalDeviceProperties2 q{VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PROPERTIES_2};
    vkGetPhysicalDeviceProperties2(p, &q);
    int score = q.properties.deviceType == VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU ? 3 : q.properties.deviceType == VK_PHYSICAL_DEVICE_TYPE_INTEGRATED_GPU ? 2 : 1;
    if (q.properties.apiVersion < VK_API_VERSION_1_3) continue;
    if (score > best) { best = score; device.physical = p; }
  }
  if (!device.physical) return "No graphics driver with Vulkan 1.3 was found.";

  vkEnumerateDeviceExtensionProperties(device.physical, nullptr, &n, nullptr);
  std::vector<VkExtensionProperties> offered(n);
  vkEnumerateDeviceExtensionProperties(device.physical, nullptr, &n, offered.data());
  std::vector<const char *> wanted;
  auto want = [&](const char *name) {
    bool has = std::any_of(offered.begin(), offered.end(), [&](auto &e) { return !strcmp(e.extensionName, name); });
    if (has) wanted.push_back(name);
    return has;
  };
  if (!want(VK_KHR_SWAPCHAIN_EXTENSION_NAME) || !want(VK_KHR_PUSH_DESCRIPTOR_EXTENSION_NAME)) return "The graphics driver lacks push descriptors.";
  bool import = want(VK_EXT_EXTERNAL_MEMORY_HOST_EXTENSION_NAME), robust = want(VK_EXT_ROBUSTNESS_2_EXTENSION_NAME);
  device.calibrated = want(VK_EXT_CALIBRATED_TIMESTAMPS_EXTENSION_NAME);
  if (getenv("SD_MARK")) want(VK_AMD_BUFFER_MARKER_EXTENSION_NAME);
  bool faults = getenv("SD_MARK") && want(VK_EXT_DEVICE_FAULT_EXTENSION_NAME);
  bool dynamic3 = want(VK_EXT_EXTENDED_DYNAMIC_STATE_3_EXTENSION_NAME), general = want(VK_KHR_UNIFIED_IMAGE_LAYOUTS_EXTENSION_NAME);

  VkPhysicalDeviceVulkan13Properties p13{VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_PROPERTIES};
  VkPhysicalDeviceVulkan12Properties p12{VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_PROPERTIES, &p13};
  VkPhysicalDeviceVulkan11Properties p11{VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_1_PROPERTIES, &p12};
  VkPhysicalDevicePushDescriptorPropertiesKHR push{VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PUSH_DESCRIPTOR_PROPERTIES_KHR, &p11};
  VkPhysicalDeviceExternalMemoryHostPropertiesEXT external{VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_EXTERNAL_MEMORY_HOST_PROPERTIES_EXT, &push};
  VkPhysicalDeviceExtendedDynamicState3PropertiesEXT loose{VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_EXTENDED_DYNAMIC_STATE_3_PROPERTIES_EXT, &external};
  VkPhysicalDeviceProperties2 p{VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PROPERTIES_2, dynamic3 ? (void *)&loose : &external};
  vkGetPhysicalDeviceProperties2(device.physical, &p);
  device.limits = p.properties.limits;
  device.period = p.properties.limits.timestampPeriod * 1e-9;
  device.maxPush = push.maxPushDescriptors;
  device.importAlignment = import ? external.minImportedHostPointerAlignment : 0;
  device.looseTopology = loose.dynamicPrimitiveTopologyUnrestricted;
  device.depthResolve = p12.supportedDepthResolveModes;
  device.subgroupControl = p13.minSubgroupSize <= 32 && p13.maxSubgroupSize >= 32 && (p13.requiredSubgroupSizeStages & VK_SHADER_STAGE_COMPUTE_BIT);

  // Ask for everything the contract needs. Report the first that is missing.
  VkPhysicalDeviceVulkan13Features h13{VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_FEATURES}, f13 = h13;
  VkPhysicalDeviceVulkan12Features h12{VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_FEATURES, &h13}, f12{VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_FEATURES, &f13};
  VkPhysicalDeviceVulkan11Features h11{VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_1_FEATURES, &h12}, f11{VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_1_FEATURES, &f12};
  VkPhysicalDeviceRobustness2FeaturesEXT hr{VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_ROBUSTNESS_2_FEATURES_EXT}, fr{VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_ROBUSTNESS_2_FEATURES_EXT};
  VkPhysicalDeviceUnifiedImageLayoutsFeaturesKHR hu{VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_UNIFIED_IMAGE_LAYOUTS_FEATURES_KHR}, fu{VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_UNIFIED_IMAGE_LAYOUTS_FEATURES_KHR};
  VkPhysicalDeviceFeatures2 has{VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2, &h11}, use{VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2, &f11};
  void **tailHas = &h13.pNext, **tailUse = &f13.pNext;
  if (robust) { *tailHas = &hr; *tailUse = &fr; tailHas = &hr.pNext; tailUse = &fr.pNext; }
  if (general) { *tailHas = &hu; *tailUse = &fu; }
  vkGetPhysicalDeviceFeatures2(device.physical, &has);
  std::string missing;
#define NEED(h, f, name) if (h.name) f.name = VK_TRUE; else if (missing.empty()) missing = #name;
#define LIKE(h, f, name) f.name = h.name;
  auto &hf = has.features, &ff = use.features;
  NEED(hf, ff, shaderInt64) NEED(hf, ff, shaderInt16) NEED(hf, ff, dualSrcBlend) NEED(hf, ff, depthBiasClamp) NEED(hf, ff, independentBlend)
  NEED(hf, ff, samplerAnisotropy) NEED(hf, ff, fragmentStoresAndAtomics) NEED(hf, ff, vertexPipelineStoresAndAtomics)
  NEED(hf, ff, shaderStorageImageWriteWithoutFormat) NEED(hf, ff, shaderStorageImageReadWithoutFormat)
  LIKE(hf, ff, sampleRateShading) LIKE(hf, ff, fillModeNonSolid) LIKE(hf, ff, depthClamp) LIKE(hf, ff, shaderClipDistance) LIKE(hf, ff, shaderCullDistance)
  LIKE(hf, ff, imageCubeArray) LIKE(hf, ff, shaderStorageImageExtendedFormats) LIKE(hf, ff, occlusionQueryPrecise) LIKE(hf, ff, alphaToOne)
  LIKE(hf, ff, shaderImageGatherExtended) LIKE(hf, ff, shaderSampledImageArrayDynamicIndexing) LIKE(hf, ff, shaderStorageImageArrayDynamicIndexing)
  LIKE(hf, ff, shaderFloat64) LIKE(hf, ff, textureCompressionBC) LIKE(hf, ff, fullDrawIndexUint32) LIKE(hf, ff, geometryShader)
  NEED(h11, f11, storageBuffer16BitAccess) NEED(h11, f11, uniformAndStorageBuffer16BitAccess) NEED(h11, f11, shaderDrawParameters)
  LIKE(h11, f11, variablePointers) LIKE(h11, f11, variablePointersStorageBuffer) LIKE(h11, f11, storageInputOutput16) LIKE(h11, f11, multiview)
  NEED(h12, f12, bufferDeviceAddress) NEED(h12, f12, timelineSemaphore) NEED(h12, f12, scalarBlockLayout) NEED(h12, f12, shaderFloat16)
  NEED(h12, f12, shaderInt8) NEED(h12, f12, storageBuffer8BitAccess) NEED(h12, f12, uniformAndStorageBuffer8BitAccess) NEED(h12, f12, hostQueryReset)
  LIKE(h12, f12, vulkanMemoryModel) LIKE(h12, f12, vulkanMemoryModelDeviceScope) LIKE(h12, f12, shaderSubgroupExtendedTypes)
  LIKE(h12, f12, separateDepthStencilLayouts) LIKE(h12, f12, uniformBufferStandardLayout) LIKE(h12, f12, shaderOutputLayer) LIKE(h12, f12, shaderOutputViewportIndex)
  NEED(h13, f13, dynamicRendering) NEED(h13, f13, synchronization2) NEED(h13, f13, maintenance4) NEED(h13, f13, shaderDemoteToHelperInvocation)
  LIKE(h13, f13, subgroupSizeControl) LIKE(h13, f13, computeFullSubgroups) LIKE(h13, f13, shaderIntegerDotProduct) LIKE(h13, f13, shaderTerminateInvocation)
  LIKE(h13, f13, shaderZeroInitializeWorkgroupMemory)
  LIKE(hr, fr, nullDescriptor) LIKE(hu, fu, unifiedImageLayouts)
  if (!missing.empty()) return std::string(p.properties.deviceName) + " lacks " + missing;
  device.nullDescriptor = robust && hr.nullDescriptor;
  device.subgroupControl = device.subgroupControl && h13.subgroupSizeControl;

  vkGetPhysicalDeviceQueueFamilyProperties(device.physical, &n, nullptr);
  std::vector<VkQueueFamilyProperties> families(n);
  vkGetPhysicalDeviceQueueFamilyProperties(device.physical, &n, families.data());
  const VkQueueFlags both = VK_QUEUE_GRAPHICS_BIT | VK_QUEUE_COMPUTE_BIT;
  while (device.family < n && (families[device.family].queueFlags & both) != both) device.family++;
  if (device.family == n) return "No queue draws and computes.";
  VkPhysicalDeviceFaultFeaturesEXT faultFeature{VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FAULT_FEATURES_EXT, nullptr, VK_TRUE, VK_FALSE};
  if (faults) { faultFeature.pNext = use.pNext; use.pNext = &faultFeature; }
  float priority = 1;
  VkDeviceQueueCreateInfo qc{VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO, nullptr, 0, device.family, 1, &priority};
  VkDeviceCreateInfo dc{VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO, &use};
  dc.queueCreateInfoCount = 1;
  dc.pQueueCreateInfos = &qc;
  dc.enabledExtensionCount = uint32_t(wanted.size());
  dc.ppEnabledExtensionNames = wanted.data();
  if (VkResult r = vkCreateDevice(device.physical, &dc, nullptr, &device.handle); r != VK_SUCCESS) return "vkCreateDevice failed with " + std::to_string(r);
  std::string absent;
#define X(name) name = (PFN_##name)vkGetDeviceProcAddr(device.handle, #name); if (!name) absent = #name;
  MVK_DEVICE_FUNCTIONS(X)
#undef X
  if (!absent.empty()) return "The graphics driver lacks " + absent;
#define X(name) name = (PFN_##name)vkGetDeviceProcAddr(device.handle, #name);
  MVK_OPTIONAL_FUNCTIONS(X)
#undef X
  if (!device.validate) { vkSetDebugUtilsObjectNameEXT = nullptr; vkCmdBeginDebugUtilsLabelEXT = nullptr; }
  device.calibrated = device.calibrated && vkGetCalibratedTimestampsEXT;
  vkGetDeviceQueue(device.handle, device.family, 0, &device.queue);

  // Shared buffers go to video memory the processor can write, if the driver opens all of it.
  const VkMemoryPropertyFlags local = VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT, visible = VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT;
  const VkMemoryPropertyFlags strange = VK_MEMORY_PROPERTY_LAZILY_ALLOCATED_BIT | VK_MEMORY_PROPERTY_PROTECTED_BIT | VK_MEMORY_PROPERTY_DEVICE_COHERENT_BIT_AMD;
  VkPhysicalDeviceMemoryProperties2 m{VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_MEMORY_PROPERTIES_2};
  vkGetPhysicalDeviceMemoryProperties2(device.physical, &m);
  uint64_t most = 0;
  for (uint32_t i = 0; i < m.memoryProperties.memoryHeapCount; i++)
    if (m.memoryProperties.memoryHeaps[i].flags & VK_MEMORY_HEAP_DEVICE_LOCAL_BIT) most = std::max<uint64_t>(most, m.memoryProperties.memoryHeaps[i].size);
  uint32_t open = memoryType(~0u, local | visible, strange | VK_MEMORY_PROPERTY_HOST_CACHED_BIT);
  bool bar = open != ~0u && m.memoryProperties.memoryHeaps[m.memoryProperties.memoryTypes[open].heapIndex].size > (512ull << 20) && variable("SD_NO_BAR").empty();
  device.shared.type = bar ? open : memoryType(~0u, local, strange | VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT);
  device.shared.map = bar;
  device.upload.type = memoryType(~0u, visible, strange | local | VK_MEMORY_PROPERTY_HOST_CACHED_BIT);
  device.readback.type = memoryType(~0u, visible | VK_MEMORY_PROPERTY_HOST_CACHED_BIT, strange | local);
  if (device.readback.type == ~0u) device.readback.type = device.upload.type;
  device.images.type = memoryType(~0u, local, strange | VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT);
  for (Heap *h : {&device.shared, &device.upload, &device.readback}) h->buffers = true;
  device.upload.map = device.readback.map = true;
  device.shared.blockSize = 64 << 20;
  device.upload.blockSize = device.readback.blockSize = 32 << 20;
  device.images.blockSize = 128 << 20;

  VkSemaphoreTypeCreateInfo st{VK_STRUCTURE_TYPE_SEMAPHORE_TYPE_CREATE_INFO, nullptr, VK_SEMAPHORE_TYPE_TIMELINE, 0};
  VkSemaphoreCreateInfo sc{VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO, &st};
  vkCreateSemaphore(device.handle, &sc, nullptr, &device.timeline);
  openCache();
  calibrate();

  auto &info = device.info;
  strncpy(info.name, p.properties.deviceName, sizeof info.name - 1);
  info.deviceMemory = most;
  info.budget = most / 4 * 3;
  info.maxBuffer = std::min<uint64_t>(p13.maxBufferSize, 4ull << 30);
  info.vendor = p.properties.vendorID;
  info.sampleCounts = device.limits.framebufferColorSampleCounts & device.limits.framebufferDepthSampleCounts & device.limits.sampledImageColorSampleCounts;
  info.subgroup = device.subgroupControl ? 32 : p11.subgroupSize;
  info.anisotropy = uint32_t(device.limits.maxSamplerAnisotropy);
  info.resizableBar = bar;
  info.hostImport = import;

  {
    // 64 KB of zeros for buffers the game leaves unbound.
    device.zero = device.shared.take(65536, 256);
    if (!device.zero) return "No video memory is free.";
    std::lock_guard hold(device.uploads.mutex);
    vkCmdFillBuffer(device.uploads.begin(nullptr), device.zero.block->buffer, device.zero.offset, 65536, 0);
  }
  std::thread(complete).detach();
  atexit([] {
    if (device.cacheChanged) saveCache();
    std::lock_guard hold(device.submit);
    vkDeviceWaitIdle(device.handle);
  });
  return {};
}
}  // namespace mvk

using namespace mvk;

int mvk_init(char *reason, size_t capacity) {
  static std::once_flag once;
  static std::string failure;
  std::call_once(once, [] { failure = start(); if (!failure.empty()) logLine("%s", failure.c_str()); });
  if (reason && capacity) snprintf(reason, capacity, "%s", failure.c_str());
  return failure.empty();
}
void mvk_device_info(MVKDeviceInfo *out) { *out = device.info; }
int mvk_validation_errors(void) { return validationErrors; }
double mvk_now(void) {
  LARGE_INTEGER t, f;
  QueryPerformanceCounter(&t);
  QueryPerformanceFrequency(&f);
  return double(t.QuadPart) / double(f.QuadPart);
}
void mvk_wait_idle(void) {
  uint64_t last;
  {
    std::lock_guard hold(device.submit);
    sendUploads();
    last = device.submitted;
  }
  waitFor(last);
}
void mvk_save_pipeline_cache(void) { saveCache(); }
uint64_t mvk_allocated_bytes(void) { return device.allocated; }
void mvk_retain(void *o) { static_cast<Object *>(o)->retain(); }
void mvk_release(void *o) { if (o) static_cast<Object *>(o)->release(); }
void mvk_set_label(void *o, const char *label) { static_cast<Object *>(o)->name(label); }

MVKCommands *mvk_commands_create(void) { return static_cast<MVKCommands *>(obtain()); }
void mvk_commands_commit(MVKCommands *c, MVKCompletion done, void *context) { submit(c, done, context); }
