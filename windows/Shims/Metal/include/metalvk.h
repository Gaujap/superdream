// C interface of the Vulkan core behind the Metal module. Every handle is a
// reference counted object. Creation returns one reference for the caller.
// Command buffers keep what they use alive until the GPU has finished.
#pragma once
#include <stdint.h>
#include <stddef.h>
#ifdef __cplusplus
extern "C" {
#endif

typedef struct MVKBuffer MVKBuffer;
typedef struct MVKTexture MVKTexture;
typedef struct MVKSampler MVKSampler;
typedef struct MVKShader MVKShader;
typedef struct MVKDepthState MVKDepthState;
typedef struct MVKPipeline MVKPipeline;
typedef struct MVKCommands MVKCommands;

typedef struct {
  char name[256];
  uint64_t deviceMemory, budget, maxBuffer;
  uint32_t vendor, sampleCounts, subgroup, anisotropy;
  int resizableBar, hostImport;
} MVKDeviceInfo;

// Device. mvk_init is idempotent and thread safe. Returns 0 and a reason on failure.
int mvk_init(char *reason, size_t capacity);
void mvk_device_info(MVKDeviceInfo *out);
int mvk_validation_errors(void);
double mvk_now(void);  // seconds, on the clock of gpuStartTime
void mvk_wait_idle(void);
void mvk_save_pipeline_cache(void);
uint64_t mvk_allocated_bytes(void);

// Any handle.
void mvk_retain(void *object);
void mvk_release(void *object);
void mvk_set_label(void *object, const char *label);

// Buffers. storage: 0 shared, 1 managed, 2 private, 3 memoryless.
// external: memory of the caller that contents() returns. Its bytes are copied now.
MVKBuffer *mvk_buffer_create(const void *bytes, uint64_t length, int storage, void *external);
void *mvk_buffer_contents(MVKBuffer *b);
void mvk_buffer_did_modify(MVKBuffer *b, uint64_t offset, uint64_t length);
uint64_t mvk_buffer_address(MVKBuffer *b);
uint64_t mvk_buffer_allocated(MVKBuffer *b);

// Textures. format is an MTLPixelFormat, type an MTLTextureType, usage an MTLTextureUsage.
typedef struct {
  int type, format, width, height, depth, layers, levels, samples, usage, storage;
  uint8_t swizzle[4];  // MTLTextureSwizzle
} MVKTextureDesc;
MVKTexture *mvk_texture_create(const MVKTextureDesc *d);
MVKTexture *mvk_texture_view(MVKTexture *t, int format, int type, int level, int levels, int slice, int slices);
void mvk_texture_replace(MVKTexture *t, int x, int y, int z, int w, int h, int d, int level, int slice,
                         const void *bytes, uint64_t rowBytes, uint64_t imageBytes);
int mvk_texture_read(MVKTexture *t, int x, int y, int z, int w, int h, int d, int level, int slice,
                     void *bytes, uint64_t rowBytes, uint64_t imageBytes);
int mvk_lost(void);  // 1 after the driver reset the graphics card: nothing can be drawn any more
void mvk_texture_make_mipmaps(MVKTexture *t);  // queued like replace, before the next commit
uint64_t mvk_texture_allocated(MVKTexture *t);
int mvk_format_supported(int format);
int mvk_format_bytes(int format, int *blockWidth, int *blockHeight);

// Shaders.
typedef struct { int min, mag, mip, addressS, addressT, addressR, compare, anisotropy, normalized, border; float lodMin, lodMax; } MVKSamplerDesc;
typedef struct { int index, binding, storage; } MVKTextureSlot;
typedef struct { int index, binding; MVKSamplerDesc state; } MVKSamplerSlot;  // index < 0: state is fixed
typedef struct { uint32_t id, size; uint8_t data[16]; } MVKConstant;
typedef struct {
  int stage;  // 0 vertex, 1 fragment, 2 kernel
  const char *name;
  const uint32_t *code; size_t codeBytes;
  uint32_t bufferMask, writeMask;
  const MVKTextureSlot *textures; int textureCount;
  const MVKSamplerSlot *samplers; int samplerCount;
  const MVKConstant *constants; int constantCount;
  int threadgroup[3];
  int groupConstants[3];  // specialization constants of the threadgroup size. 0: LocalSize in the code is rewritten
  // Framebuffer fetch: bit N is set if the shader reads a copy of colour attachment N, at binding 112 + N.
  uint32_t fetchMask;
  const uint32_t *sampledCode; size_t sampledBytes;  // the variant for multisampled attachments
} MVKShaderDesc;
MVKShader *mvk_shader_create(const MVKShaderDesc *d);
MVKSampler *mvk_sampler_create(const MVKSamplerDesc *d);

typedef struct { int compare, fail, depthFail, pass; uint32_t readMask, writeMask; } MVKStencil;
typedef struct { int compare, write, stencil; MVKStencil front, back; } MVKDepthDesc;
MVKDepthState *mvk_depth_state_create(const MVKDepthDesc *d);

// Enumerations below have Metal's raw values.
typedef struct { int format, blend, rgbOp, alphaOp, srcRGB, dstRGB, srcAlpha, dstAlpha, writeMask; } MVKColorDesc;
typedef struct {
  MVKShader *vertex, *fragment;
  MVKColorDesc colors[8];
  int depthFormat, stencilFormat, samples, alphaToCoverage, alphaToOne, rasterization, topologyClass;
  const char *label;
} MVKRenderPipelineDesc;
MVKPipeline *mvk_render_pipeline_create(const MVKRenderPipelineDesc *d, char *reason, size_t capacity);
MVKPipeline *mvk_compute_pipeline_create(MVKShader *kernel, char *reason, size_t capacity);

// Command buffers. One encoder at a time.
typedef void (*MVKCompletion)(void *context, int failed, double gpuStart, double gpuEnd);
MVKCommands *mvk_commands_create(void);
void mvk_commands_commit(MVKCommands *c, MVKCompletion done, void *context);

typedef struct { MVKTexture *texture, *resolve; int level, slice, plane, resolveLevel, resolveSlice, resolvePlane, load, store; double clear[4]; } MVKAttachment;
typedef struct {
  MVKAttachment colors[8], depth, stencil;
  int depthResolveFilter, layers, width, height;
} MVKPassDesc;
int mvk_render_begin(MVKCommands *c, const MVKPassDesc *p, const char *label);
void mvk_compute_begin(MVKCommands *c, const char *label);
void mvk_blit_begin(MVKCommands *c, const char *label);
void mvk_end_encoding(MVKCommands *c);

// Resource tables. stage: 0 vertex, 1 fragment, 2 kernel.
void mvk_set_pipeline(MVKCommands *c, MVKPipeline *p);
void mvk_set_buffer(MVKCommands *c, int stage, MVKBuffer *b, uint64_t offset, int index);
void mvk_set_buffer_offset(MVKCommands *c, int stage, uint64_t offset, int index);
void mvk_set_bytes(MVKCommands *c, int stage, const void *bytes, uint64_t length, int index);
void mvk_set_texture(MVKCommands *c, int stage, MVKTexture *t, int index);
void mvk_set_sampler(MVKCommands *c, int stage, MVKSampler *s, int index);

void mvk_set_depth_state(MVKCommands *c, MVKDepthState *d);
void mvk_set_stencil_reference(MVKCommands *c, uint32_t front, uint32_t back);
void mvk_set_viewport(MVKCommands *c, double x, double y, double w, double h, double znear, double zfar);
void mvk_set_scissor(MVKCommands *c, int x, int y, int w, int h);
void mvk_set_cull(MVKCommands *c, int mode);
void mvk_set_winding(MVKCommands *c, int counterClockwise);
void mvk_set_depth_bias(MVKCommands *c, float bias, float slope, float clamp);
void mvk_set_depth_clamp(MVKCommands *c, int clamp);
void mvk_set_fill(MVKCommands *c, int lines);
void mvk_set_blend_color(MVKCommands *c, float r, float g, float b, float a);
void mvk_draw(MVKCommands *c, int type, uint32_t first, uint32_t count, uint32_t instances, uint32_t baseInstance);
void mvk_draw_indexed(MVKCommands *c, int type, uint32_t count, int index32, MVKBuffer *indices, uint64_t offset,
                      uint32_t instances, int32_t baseVertex, uint32_t baseInstance);

// groups: threadgroup counts if exact is 0, otherwise a grid of threads.
void mvk_dispatch(MVKCommands *c, const uint32_t size[3], const uint32_t threads[3], int exact);
void mvk_barrier(MVKCommands *c);

void mvk_copy_texture(MVKCommands *c, MVKTexture *from, int slice, int level, const int origin[3], const int size[3],
                      MVKTexture *to, int toSlice, int toLevel, const int toOrigin[3]);
void mvk_copy_buffer(MVKCommands *c, MVKBuffer *from, uint64_t offset, MVKBuffer *to, uint64_t toOffset, uint64_t length);
void mvk_copy_buffer_texture(MVKCommands *c, MVKBuffer *b, uint64_t offset, uint64_t rowBytes, uint64_t imageBytes,
                             const int size[3], MVKTexture *t, int slice, int level, const int origin[3], int toBuffer);
void mvk_fill(MVKCommands *c, MVKBuffer *b, uint64_t offset, uint64_t length, uint8_t value);
void mvk_generate_mipmaps(MVKCommands *c, MVKTexture *t);
void mvk_debug_group(MVKCommands *c, const char *name);  // null closes the group

// Window. mode: 0 fifo, 1 mailbox, 2 immediate.
int mvk_attach_window(void *hinstance, void *hwnd, int width, int height, char *reason, size_t capacity);
void mvk_detach_window(void);
void mvk_resize_window(int width, int height);
void mvk_set_present_mode(int mode);
int mvk_present(MVKTexture *t);  // 1 if a picture went to the window

// Pictures. Pixels are RGBA or BGRA rows from the top, 8 bits a channel, alpha not multiplied.
int mvk_png_write(const char *path, int width, int height, const void *bgra, size_t rowBytes);
// channels: 1 grey, 4 RGBA. Free with mvk_free.
uint8_t *mvk_image_decode(const char *path, const void *bytes, size_t length, int *width, int *height, int *channels);
void mvk_free(void *p);

#ifdef __cplusplus
}
#endif
