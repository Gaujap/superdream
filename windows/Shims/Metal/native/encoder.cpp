// Encoders: what Metal records in a command buffer, as Vulkan commands.
#include "core.h"
#include <map>
#include <mutex>
#include <algorithm>

namespace mvk {
static VkImageSubresourceLayers part(const Texture *t, int slice, int level) {
  auto aspect = t->fmt->aspect & VK_IMAGE_ASPECT_DEPTH_BIT ? VkImageAspectFlags(VK_IMAGE_ASPECT_DEPTH_BIT) : t->fmt->aspect;
  return {aspect, uint32_t(t->baseLevel + level), uint32_t(t->volume() ? 0 : t->baseSlice + slice), 1};
}
void Commands::startEncoder(int kind, const char *label) {
  if (encoder != Idle) { logLine("an encoder is still open"); mvk_end_encoding(static_cast<MVKCommands *>(this)); }
  encoder = decltype(encoder)(kind);
  memoryBarrier(cmd);
  labelled = vkCmdBeginDebugUtilsLabelEXT && label && *label;
  if (labelled) {
    VkDebugUtilsLabelEXT l{VK_STRUCTURE_TYPE_DEBUG_UTILS_LABEL_EXT, nullptr, label};
    vkCmdBeginDebugUtilsLabelEXT(cmd, &l);
  }
  for (auto &s : stages) s = Stage();
  pipeline = nullptr;
  bound = VK_NULL_HANDLE;
  layout = nullptr;
  depth = nullptr;
  pushed[0] = pushed[1] = 0;
  fill = clamp = 0;
  topology = restart = indexType = -1;
  rebind = true;
  dispatched = false;
}

void Commands::resources() {
  bool graphics = !pipeline->compute, all = layout != pipeline->layout, push = false;
  layout = pipeline->layout;
  VkWriteDescriptorSet writes[64];
  VkDescriptorImageInfo images[64];
  uint32_t count = 0;
  auto add = [&](int binding, VkDescriptorType type, VkImageView view, VkSampler sampler) {
    if (count == 64) return;
    images[count] = {sampler, view, VK_IMAGE_LAYOUT_GENERAL};
    writes[count] = {VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET, nullptr, VK_NULL_HANDLE, uint32_t(binding), 0, 1, type, &images[count], nullptr, nullptr};
    count++;
  };
  const Shader *shaders[2] = {pipeline->vertex, pipeline->fragment};
  for (int k = 0; k < 2; k++) {
    const Shader *s = shaders[k];
    if (!s) continue;
    Stage &st = stages[graphics ? k : 2];
    for (uint32_t m = s->writes; m; m &= m - 1) {
      Buffer *b = st.buffers[__builtin_ctz(m)];
      if (b && b->storage < 2 && !b->coherent) { b->share(); st.dirty = true; }
    }
    if (s->tables && (st.dirty || st.written < s->tables)) {
      auto at = arena.take(uint64_t(s->tables) * 8, 16);
      if (!at.data) continue;
      auto *table = reinterpret_cast<uint64_t *>(at.data);
      for (int i = 0; i < s->tables; i++) {
        uint64_t a = st.buffers[i] ? st.buffers[i]->address() + st.offsets[i] : st.offsets[i];
        table[i] = a ? a : device.zero.address();
      }
      st.table = at.address;
      st.written = s->tables;
      st.dirty = false;
    }
    if (s->tables && pushed[k] != st.table) { pushed[k] = st.table; push = true; }
    for (auto &t : s->textures) {
      uint64_t bit = 1ull << t.index;
      if (!all && !(st.touched & bit)) continue;
      st.touched &= ~bit;
      Texture *x = st.textures[t.index];
      VkImageView v = x ? t.storage ? x->storageView : x->sampled : VK_NULL_HANDLE;
      if (!v && (x || !device.nullDescriptor)) {
        static std::atomic<int> told{0};
        if (told++ < 20) logLine("%s: texture %d %s", s->title.c_str(), t.index, x ? "lacks the usage for this" : "is not set");
      }
      if (v || device.nullDescriptor) add(t.binding, t.storage ? VK_DESCRIPTOR_TYPE_STORAGE_IMAGE : VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE, v, VK_NULL_HANDLE);
    }
    for (size_t i = 0; i < s->samplers.size(); i++) {
      auto &p = s->samplers[i];
      if (p.index < 0) {
        // The sampler belongs to the shader, so it can only change with the pipeline.
        if (all || st.fixedOf != s) add(p.binding, VK_DESCRIPTOR_TYPE_SAMPLER, VK_NULL_HANDLE, s->fixed[i]);
        continue;
      }
      if (!all && !(st.touchedSamplers >> p.index & 1)) continue;
      st.touchedSamplers &= ~(1u << p.index);
      Sampler *x = st.samplers[p.index];
      static const MVKSamplerDesc plain = {0, 0, 0, 0, 0, 0, -1, 1, 1, 0, 0, 1000};
      add(p.binding, VK_DESCRIPTOR_TYPE_SAMPLER, VK_NULL_HANDLE, x ? x->handle : sampler(plain));
    }
    st.fixedOf = s;
  }
  if (!graphics && pushed[1] != grid) { pushed[1] = grid; push = true; }
  if (count) vkCmdPushDescriptorSetKHR(cmd, graphics ? VK_PIPELINE_BIND_POINT_GRAPHICS : VK_PIPELINE_BIND_POINT_COMPUTE, layout->handle, 0, count, writes);
  if (push) vkCmdPushConstants(cmd, layout->handle, VK_SHADER_STAGE_ALL, 0, 16, pushed);
}

// Metal's tile memory lets a fragment read its own pixel. Here it reads a copy, taken before each draw that asks for one.
void Commands::fetch() {
  vkCmdEndRendering(cmd);
  memoryBarrier(cmd);
  VkDescriptorImageInfo images[8];
  VkWriteDescriptorSet writes[8];
  uint32_t count = 0;
  for (uint32_t m = pipeline->fragment->fetch; m; m &= m - 1) {
    int n = __builtin_ctz(m);
    Texture *from = passColors[n];
    if (!from) continue;
    MVKTextureDesc d = from->desc;
    d.type = d.samples > 1 ? 4 : 2;
    d.width = width; d.height = height;
    d.depth = d.layers = d.levels = 1;
    d.usage = 1;
    d.storage = 2;
    memset(d.swizzle, 0, sizeof d.swizzle);
    MVKTexture *to = nullptr;
    {
      // One copy serves every frame: the barriers keep its users apart.
      std::lock_guard hold(device.copyLock);
      auto &all = device.copies;
      for (auto *t : all) if (t->desc.format == d.format && t->desc.width == width && t->desc.height == height && t->desc.samples == d.samples) to = t;
      if (!to && (to = mvk_texture_create(&d))) {
        if (all.size() > 5) { all.front()->release(); all.erase(all.begin()); }
        all.push_back(to);
      }
      keep(to);
    }
    if (!to) continue;
    VkImageCopy r{part(from, passSlices[n], passLevels[n]), {0, 0, 0}, part(to, 0, 0), {0, 0, 0}, {uint32_t(width), uint32_t(height), 1}};
    vkCmdCopyImage(cmd, from->image, VK_IMAGE_LAYOUT_GENERAL, to->image, VK_IMAGE_LAYOUT_GENERAL, 1, &r);
    images[count] = {VK_NULL_HANDLE, to->sampled, VK_IMAGE_LAYOUT_GENERAL};
    writes[count] = {VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET, nullptr, VK_NULL_HANDLE, 112u + n, 0, 1, VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE, &images[count], nullptr, nullptr};
    count++;
  }
  memoryBarrier(cmd);
  for (auto &c : colors) c.loadOp = VK_ATTACHMENT_LOAD_OP_LOAD;
  depthPart.loadOp = stencilPart.loadOp = VK_ATTACHMENT_LOAD_OP_LOAD;
  vkCmdBeginRendering(cmd, &pass);
  if (count) vkCmdPushDescriptorSetKHR(cmd, VK_PIPELINE_BIND_POINT_GRAPHICS, pipeline->layout->handle, 0, count, writes);
}

void Commands::applyDepth() {
  static const MVKDepthDesc none = {7, 0, 0, {7, 0, 0, 0, ~0u, ~0u}, {7, 0, 0, 0, ~0u, ~0u}};
  const MVKDepthDesc &d = depth ? depth->desc : none;
  bool has = targets.depth != VK_FORMAT_UNDEFINED;
  vkCmdSetDepthTestEnable(cmd, has && (d.compare != 7 || d.write));
  vkCmdSetDepthWriteEnable(cmd, has && d.write);
  vkCmdSetDepthCompareOp(cmd, VkCompareOp(d.compare));
  bool stencil = d.stencil && targets.stencil != VK_FORMAT_UNDEFINED;
  vkCmdSetStencilTestEnable(cmd, stencil);
  if (!stencil) return;
  for (int i = 0; i < 2; i++) {
    auto &s = i ? d.back : d.front;
    auto face = i ? VK_STENCIL_FACE_BACK_BIT : VK_STENCIL_FACE_FRONT_BIT;
    // MTLStencilOperation: keep, zero, replace, increment clamp, decrement clamp, invert, increment wrap, decrement wrap
    vkCmdSetStencilOp(cmd, face, VkStencilOp(s.fail), VkStencilOp(s.pass), VkStencilOp(s.depthFail), VkCompareOp(s.compare));
    vkCmdSetStencilCompareMask(cmd, face, s.readMask);
    vkCmdSetStencilWriteMask(cmd, face, s.writeMask);
  }
}

bool Commands::ready(int type) {
  if (encoder != Render || !pipeline || pipeline->compute) return false;
  static const int classes[] = {0, 1, 1, 2, 2};
  if (type != topology) {
    if (topology < 0 || classes[type] != classes[topology]) rebind = true;
    topology = type;
    vkCmdSetPrimitiveTopology(cmd, VkPrimitiveTopology(type));
    int strip = type == 2 || type == 4;
    if (strip != restart) { restart = strip; vkCmdSetPrimitiveRestartEnable(cmd, strip); }
  }
  if (rebind) {
    VkPipeline p = pipeline->render(targets, classes[type], fill, clamp);
    if (!p) return false;
    if (p != bound) { bound = p; vkCmdBindPipeline(cmd, VK_PIPELINE_BIND_POINT_GRAPHICS, p); }
    rebind = false;
  }
  resources();
  if (pipeline->fragment && pipeline->fragment->fetch) fetch();
  return true;
}

static VkRenderingAttachmentInfo attachment(Commands *c, const MVKAttachment &a, int layers, VkResolveModeFlagBits resolve) {
  VkRenderingAttachmentInfo i{VK_STRUCTURE_TYPE_RENDERING_ATTACHMENT_INFO};
  i.imageLayout = i.resolveImageLayout = VK_IMAGE_LAYOUT_GENERAL;
  i.loadOp = VK_ATTACHMENT_LOAD_OP_DONT_CARE;
  i.storeOp = VK_ATTACHMENT_STORE_OP_DONT_CARE;
  if (!a.texture) return i;
  c->keep(a.texture);
  i.imageView = a.texture->target(a.level, a.slice, a.plane, layers);
  i.loadOp = a.load == 1 ? VK_ATTACHMENT_LOAD_OP_LOAD : a.load == 2 ? VK_ATTACHMENT_LOAD_OP_CLEAR : VK_ATTACHMENT_LOAD_OP_DONT_CARE;
  i.storeOp = VK_ATTACHMENT_STORE_OP_STORE;  // whatever was asked: a shader that fetches may interrupt the pass, and this costs nothing here
  if (a.resolve && (a.store == 2 || a.store == 3) && a.texture->desc.samples > 1) {
    c->keep(a.resolve);
    i.resolveMode = resolve;
    i.resolveImageView = a.resolve->target(a.resolveLevel, a.resolveSlice, a.resolvePlane, layers);
  }
  return i;
}
static bool integral(VkFormat f, bool &sign) {
  switch (f) {
    case VK_FORMAT_R8_SINT: case VK_FORMAT_R16_SINT: case VK_FORMAT_R8G8_SINT: case VK_FORMAT_R32_SINT: case VK_FORMAT_R16G16_SINT:
    case VK_FORMAT_R8G8B8A8_SINT: case VK_FORMAT_R32G32_SINT: case VK_FORMAT_R16G16B16A16_SINT: case VK_FORMAT_R32G32B32A32_SINT: sign = true; return true;
    case VK_FORMAT_R8_UINT: case VK_FORMAT_R16_UINT: case VK_FORMAT_R8G8_UINT: case VK_FORMAT_R32_UINT: case VK_FORMAT_R16G16_UINT:
    case VK_FORMAT_R8G8B8A8_UINT: case VK_FORMAT_R32G32_UINT: case VK_FORMAT_R16G16B16A16_UINT: case VK_FORMAT_R32G32B32A32_UINT:
    case VK_FORMAT_A2B10G10R10_UINT_PACK32: sign = false; return true;
    default: return false;
  }
}

}  // namespace mvk

using namespace mvk;

int mvk_render_begin(MVKCommands *c, const MVKPassDesc *p, const char *label) {
  int width = p->width, height = p->height, layers = std::max(1, p->layers), samples = 1;
  Targets t{};
  auto measure = [&](const MVKAttachment &a) {
    int w = a.texture->extent(a.texture->desc.width, a.level), h = a.texture->extent(a.texture->desc.height, a.level);
    width = width ? std::min(width, w) : w;
    height = height ? std::min(height, h) : h;
    samples = a.texture->desc.samples;
  };
  for (int i = 0; i < 8; i++) if (p->colors[i].texture) { measure(p->colors[i]); t.colors[i] = p->colors[i].texture->fmt->vk; t.count = i + 1; }
  if (p->depth.texture) { measure(p->depth); t.depth = p->depth.texture->fmt->vk; }
  if (p->stencil.texture) { measure(p->stencil); t.stencil = p->stencil.texture->fmt->vk; }
  if (width < 1 || height < 1) { logLine("a render pass without a target"); return 0; }
  t.samples = samples;

  c->startEncoder(Commands::Render, label);
  c->targets = t;
  c->width = width;
  c->height = height;
  auto &colors = c->colors;
  auto &depth = c->depthPart, &stencil = c->stencilPart;
  for (int i = 0; i < t.count; i++) {
    bool sign = false, whole = integral(t.colors[i], sign);
    auto &a = p->colors[i];
    c->passColors[i] = a.texture;
    c->passLevels[i] = a.level;
    c->passSlices[i] = a.slice;
    colors[i] = attachment(c, a, layers, whole ? VK_RESOLVE_MODE_SAMPLE_ZERO_BIT : VK_RESOLVE_MODE_AVERAGE_BIT);
    for (int k = 0; k < 4; k++) {
      auto &v = colors[i].clearValue.color;
      if (!whole) v.float32[k] = float(a.clear[k]);
      else if (sign) v.int32[k] = int32_t(a.clear[k]);
      else v.uint32[k] = uint32_t(std::max(0.0, a.clear[k]));
    }
  }
  static const VkResolveModeFlagBits filters[] = {VK_RESOLVE_MODE_SAMPLE_ZERO_BIT, VK_RESOLVE_MODE_MIN_BIT, VK_RESOLVE_MODE_MAX_BIT};
  auto filter = filters[std::clamp(p->depthResolveFilter, 0, 2)];
  if (!(device.depthResolve & filter)) filter = VK_RESOLVE_MODE_SAMPLE_ZERO_BIT;
  depth = attachment(c, p->depth, layers, filter);
  depth.clearValue.depthStencil = {float(p->depth.clear[0]), 0};
  stencil = attachment(c, p->stencil, layers, VK_RESOLVE_MODE_SAMPLE_ZERO_BIT);
  stencil.clearValue.depthStencil = {0, uint32_t(p->stencil.clear[0])};
  for (int i = t.count; i < 8; i++) { c->passColors[i] = nullptr; colors[i] = {VK_STRUCTURE_TYPE_RENDERING_ATTACHMENT_INFO}; }
  auto &r = c->pass;
  r = {VK_STRUCTURE_TYPE_RENDERING_INFO};
  r.renderArea = {{0, 0}, {uint32_t(width), uint32_t(height)}};
  r.layerCount = layers;
  r.colorAttachmentCount = t.count;
  r.pColorAttachments = colors;
  r.pDepthAttachment = p->depth.texture ? &depth : nullptr;
  r.pStencilAttachment = p->stencil.texture ? &stencil : nullptr;
  vkCmdBeginRendering(c->cmd, &r);

  mvk_set_viewport(c, 0, 0, width, height, 0, 1);
  mvk_set_scissor(c, 0, 0, width, height);
  mvk_set_cull(c, 0);
  mvk_set_winding(c, 0);
  mvk_set_depth_bias(c, 0, 0, 0);
  mvk_set_blend_color(c, 0, 0, 0, 0);
  mvk_set_stencil_reference(c, 0, 0);
  for (auto face : {VK_STENCIL_FACE_FRONT_BIT, VK_STENCIL_FACE_BACK_BIT}) {
    vkCmdSetStencilOp(c->cmd, face, VK_STENCIL_OP_KEEP, VK_STENCIL_OP_KEEP, VK_STENCIL_OP_KEEP, VK_COMPARE_OP_ALWAYS);
    vkCmdSetStencilCompareMask(c->cmd, face, ~0u);
    vkCmdSetStencilWriteMask(c->cmd, face, ~0u);
  }
  c->applyDepth();
  return 1;
}
void mvk_compute_begin(MVKCommands *c, const char *label) { c->startEncoder(Commands::Compute, label); }
void mvk_blit_begin(MVKCommands *c, const char *label) { c->startEncoder(Commands::Blit, label); }
void mvk_end_encoding(MVKCommands *c) {
  if (c->encoder == Commands::Render) vkCmdEndRendering(c->cmd);
  if (c->labelled) vkCmdEndDebugUtilsLabelEXT(c->cmd);
  c->labelled = false;
  c->encoder = Commands::Idle;
}

void mvk_set_pipeline(MVKCommands *c, MVKPipeline *p) {
  if (c->pipeline == p) return;
  c->keep(p);
  c->pipeline = p;
  c->rebind = true;
}
void mvk_set_buffer(MVKCommands *c, int stage, MVKBuffer *b, uint64_t offset, int index) {
  if (index < 0 || index > 30) return;
  c->keep(b);
  auto &s = c->stages[stage];
  s.buffers[index] = b;
  s.offsets[index] = b ? offset : 0;
  s.dirty = true;
}
void mvk_set_buffer_offset(MVKCommands *c, int stage, uint64_t offset, int index) {
  if (index < 0 || index > 30 || !c->stages[stage].buffers[index]) return;
  c->stages[stage].offsets[index] = offset;
  c->stages[stage].dirty = true;
}
void mvk_set_bytes(MVKCommands *c, int stage, const void *bytes, uint64_t length, int index) {
  if (index < 0 || index > 30) return;
  auto at = c->arena.take(align(std::max<uint64_t>(length, 1), 16), 16);
  if (!at.data) return;
  memcpy(at.data, bytes, length);
  auto &s = c->stages[stage];
  s.buffers[index] = nullptr;
  s.offsets[index] = at.address;
  s.dirty = true;
}
void mvk_set_texture(MVKCommands *c, int stage, MVKTexture *t, int index) {
  if (index < 0 || index > 63) return;
  auto &s = c->stages[stage];
  if (s.textures[index] == t) return;
  c->keep(t);
  s.textures[index] = t;
  s.touched |= 1ull << index;
}
void mvk_set_sampler(MVKCommands *c, int stage, MVKSampler *x, int index) {
  if (index < 0 || index > 15) return;
  c->keep(x);
  c->stages[stage].samplers[index] = x;
  c->stages[stage].touchedSamplers |= 1u << index;
}

void mvk_set_depth_state(MVKCommands *c, MVKDepthState *d) {
  if (c->depth == d) return;
  c->keep(d);
  c->depth = d;
  c->applyDepth();
}
void mvk_set_stencil_reference(MVKCommands *c, uint32_t front, uint32_t back) {
  vkCmdSetStencilReference(c->cmd, VK_STENCIL_FACE_FRONT_BIT, front);
  vkCmdSetStencilReference(c->cmd, VK_STENCIL_FACE_BACK_BIT, back);
}
// Metal's clip space points up, like its name says, and Vulkan's down. A negative height turns it over.
void mvk_set_viewport(MVKCommands *c, double x, double y, double w, double h, double znear, double zfar) {
  VkViewport v{float(x), float(y + h), float(w), float(-h), float(std::clamp(znear, 0.0, 1.0)), float(std::clamp(zfar, 0.0, 1.0))};
  if (v.width <= 0) { v.width = 1; v.x = -2; }
  vkCmdSetViewport(c->cmd, 0, 1, &v);
}
void mvk_set_scissor(MVKCommands *c, int x, int y, int w, int h) {
  int x1 = std::clamp(x, 0, c->width), y1 = std::clamp(y, 0, c->height), x2 = std::clamp(x + w, x1, c->width), y2 = std::clamp(y + h, y1, c->height);
  VkRect2D r{{x1, y1}, {uint32_t(x2 - x1), uint32_t(y2 - y1)}};
  vkCmdSetScissor(c->cmd, 0, 1, &r);
}
void mvk_set_cull(MVKCommands *c, int mode) { vkCmdSetCullMode(c->cmd, mode == 1 ? VK_CULL_MODE_FRONT_BIT : mode == 2 ? VK_CULL_MODE_BACK_BIT : VK_CULL_MODE_NONE); }
void mvk_set_winding(MVKCommands *c, int counter) { vkCmdSetFrontFace(c->cmd, counter ? VK_FRONT_FACE_COUNTER_CLOCKWISE : VK_FRONT_FACE_CLOCKWISE); }
void mvk_set_depth_bias(MVKCommands *c, float bias, float slope, float clamp) {
  vkCmdSetDepthBiasEnable(c->cmd, bias != 0 || slope != 0);
  vkCmdSetDepthBias(c->cmd, bias, clamp, slope);
}
void mvk_set_depth_clamp(MVKCommands *c, int clamp) { if (c->clamp != clamp) { c->clamp = clamp; c->rebind = true; } }
void mvk_set_fill(MVKCommands *c, int lines) { if (c->fill != lines) { c->fill = lines; c->rebind = true; } }
void mvk_set_blend_color(MVKCommands *c, float r, float g, float b, float a) {
  float v[4] = {r, g, b, a};
  vkCmdSetBlendConstants(c->cmd, v);
}
static uint32_t mark(MVKCommands *c, const char *kind, uint64_t a, uint64_t b, uint64_t x, uint64_t size) {
  static const bool on = getenv("SD_MARK") != nullptr;
  if (!on) return 0;
  char text[120];
  snprintf(text, sizeof text, "%s %s/%s %llu x%llu at %llu of %llu target %dx%d s%d", kind, c->pipeline->vertex ? c->pipeline->vertex->title.c_str() : "-", c->pipeline->fragment ? c->pipeline->fragment->title.c_str() : "-", a, b, x, size, c->width, c->height, c->targets.samples);
  return markBegin(c->cmd, text);
}
void mvk_draw(MVKCommands *c, int type, uint32_t first, uint32_t count, uint32_t instances, uint32_t baseInstance) {
  if (!count || !instances || !c->ready(type)) return;
  uint32_t m = mark(c, "draw", count, instances, first, 0);
  vkCmdDraw(c->cmd, count, instances, first, baseInstance);
  markEnd(c->cmd, m);
}
void mvk_draw_indexed(MVKCommands *c, int type, uint32_t count, int index32, MVKBuffer *b, uint64_t offset, uint32_t instances, int32_t baseVertex, uint32_t baseInstance) {
  if (!count || !instances || !b || !c->ready(type)) return;
  c->keep(b);
  // One binding serves every draw from the same buffer. The offset goes in the first index.
  VkBuffer h = b->handle();
  if (h != c->indexBuffer || b->start() != c->indexStart || index32 != c->indexType) {
    c->indexBuffer = h;
    c->indexStart = b->start();
    c->indexType = index32;
    vkCmdBindIndexBuffer(c->cmd, h, c->indexStart, index32 ? VK_INDEX_TYPE_UINT32 : VK_INDEX_TYPE_UINT16);
  }
  static const bool inspect = getenv("SD_MARK") != nullptr;
  if (inspect) {
    // Each list once: the largest index, and the vertex buffer that it reaches into.
    static std::mutex lock;
    static std::map<std::pair<uint64_t, uint64_t>, uint32_t> seen;
    std::lock_guard hold(lock);
    auto &v = c->stages[0];
    if (b->host && !seen[{b->address() + offset, count}]++) {
      uint32_t most = 0;
      for (uint32_t i = 0; i < count; i++) most = std::max(most, index32 ? ((uint32_t *)(b->host + offset))[i] : ((uint16_t *)(b->host + offset))[i]);
      if (most > 3000000 || offset + uint64_t(count) * (index32 ? 4 : 2) > b->size)
        logLine("odd indices: most %u, %u at %llu of %llu, base vertex %d, buffer %llx, %s", most, count, offset, b->size, baseVertex, b->address(), c->pipeline->vertex->title.c_str());
    } else if (!b->host && !seen[{b->address(), 1}]++) logLine("indices without host copy: %s %u at %llu of %llu", c->pipeline->vertex->title.c_str(), count, offset, b->size);
  }
  uint32_t m = mark(c, "indexed", count, instances, offset, b->size);
  vkCmdDrawIndexed(c->cmd, count, instances, uint32_t(offset / (index32 ? 4 : 2)), baseVertex, baseInstance);
  markEnd(c->cmd, m);
}

void mvk_dispatch(MVKCommands *c, const uint32_t size[3], const uint32_t threads[3], int exact) {
  Pipeline *p = c->pipeline;
  if (c->encoder != Commands::Compute || !p || !p->compute) return;
  uint32_t local[3], groups[3];
  for (int i = 0; i < 3; i++) {
    local[i] = std::max(1u, threads[i]);
    groups[i] = size[i];
    if (!size[i]) return;
    if (exact && p->vertex->groupConstants[0]) groups[i] = (size[i] + local[i] - 1) / local[i];  // the kernel leaves out the surplus itself
    else if (exact) {
      // Vulkan has no partial threadgroups. Shrink them until they fill the grid.
      uint32_t a = size[i], b = local[i];
      while (b) { uint32_t r = a % b; a = b; b = r; }
      local[i] = a;
      groups[i] = size[i] / a;
    }
  }
  c->grid = exact && p->vertex->groupConstants[0] ? uint64_t(size[0]) | uint64_t(size[1]) << 21 | uint64_t(size[2]) << 42 : 0;
  VkPipeline k = p->kernel(local);
  if (!k) return;
  if (c->dispatched) memoryBarrier(c->cmd);  // Metal's encoders are serial by default
  c->dispatched = true;
  if (k != c->bound) { c->bound = k; vkCmdBindPipeline(c->cmd, VK_PIPELINE_BIND_POINT_COMPUTE, k); }
  c->resources();
  uint32_t m = mark(c, "dispatch", groups[0], groups[1], groups[2], 0);
  vkCmdDispatch(c->cmd, groups[0], groups[1], groups[2]);
  markEnd(c->cmd, m);
}
void mvk_barrier(MVKCommands *c) { if (c->encoder != Commands::Render) memoryBarrier(c->cmd); }

// Every copy is a pass of its own as far as hazards go.
void mvk_copy_texture(MVKCommands *c, MVKTexture *from, int slice, int level, const int o[3], const int size[3], MVKTexture *to, int toSlice, int toLevel, const int p[3]) {
  c->keep(from);
  c->keep(to);
  memoryBarrier(c->cmd);
  VkImageCopy r{part(from, slice, level), {o[0], o[1], o[2]}, part(to, toSlice, toLevel), {p[0], p[1], p[2]}, {uint32_t(size[0]), uint32_t(size[1]), uint32_t(size[2])}};
  vkCmdCopyImage(c->cmd, from->image, VK_IMAGE_LAYOUT_GENERAL, to->image, VK_IMAGE_LAYOUT_GENERAL, 1, &r);
}
void mvk_copy_buffer(MVKCommands *c, MVKBuffer *from, uint64_t offset, MVKBuffer *to, uint64_t toOffset, uint64_t length) {
  if (!length) return;
  c->keep(from);
  c->keep(to);
  to->share();
  memoryBarrier(c->cmd);
  VkBufferCopy r{from->start() + offset, to->start() + toOffset, length};
  vkCmdCopyBuffer(c->cmd, from->handle(), to->handle(), 1, &r);
}
void mvk_copy_buffer_texture(MVKCommands *c, MVKBuffer *b, uint64_t offset, uint64_t rowBytes, uint64_t imageBytes, const int size[3], MVKTexture *t, int slice, int level, const int o[3], int toBuffer) {
  if (t->fmt->astc) { logLine("ASTC data can only be given to replace(region:)"); return; }
  c->keep(b);
  c->keep(t);
  if (toBuffer) b->share();
  memoryBarrier(c->cmd);
  VkBufferImageCopy r{};
  int texel = t->fmt->vk == VK_FORMAT_D32_SFLOAT_S8_UINT ? 4 : t->fmt->bytes;
  r.bufferOffset = b->start() + offset;
  r.bufferRowLength = uint32_t(rowBytes / texel * t->fmt->block);
  r.bufferImageHeight = rowBytes && imageBytes ? uint32_t(imageBytes / rowBytes * t->fmt->blockHeight) : 0;
  r.imageSubresource = part(t, slice, level);
  r.imageOffset = {o[0], o[1], o[2]};
  r.imageExtent = {uint32_t(size[0]), uint32_t(size[1]), uint32_t(size[2])};
  if (toBuffer) vkCmdCopyImageToBuffer(c->cmd, t->image, VK_IMAGE_LAYOUT_GENERAL, b->handle(), 1, &r);
  else vkCmdCopyBufferToImage(c->cmd, b->handle(), t->image, VK_IMAGE_LAYOUT_GENERAL, 1, &r);
}
void mvk_fill(MVKCommands *c, MVKBuffer *b, uint64_t offset, uint64_t length, uint8_t value) {
  if (!length || offset + length > b->size) return;
  c->keep(b);
  b->share();
  memoryBarrier(c->cmd);
  uint64_t start = b->start() + offset;
  if (!(start & 3) && !(length & 3)) { vkCmdFillBuffer(c->cmd, b->handle(), start, length, value * 0x01010101u); return; }
  auto at = c->arena.take(length, 16);
  if (!at.data) return;
  memset(at.data, value, length);
  VkBufferCopy r{at.offset, start, length};
  vkCmdCopyBuffer(c->cmd, at.buffer, b->handle(), 1, &r);
}
void mvk_generate_mipmaps(MVKCommands *c, MVKTexture *t) {
  if (t->desc.levels < 2) return;
  c->keep(t);
  memoryBarrier(c->cmd);
  mipmaps(c->cmd, t);
}
void mvk_debug_group(MVKCommands *c, const char *name) {
  if (!vkCmdBeginDebugUtilsLabelEXT) return;
  VkDebugUtilsLabelEXT l{VK_STRUCTURE_TYPE_DEBUG_UTILS_LABEL_EXT, nullptr, name};
  if (name) vkCmdBeginDebugUtilsLabelEXT(c->cmd, &l);
  else vkCmdEndDebugUtilsLabelEXT(c->cmd);
}
