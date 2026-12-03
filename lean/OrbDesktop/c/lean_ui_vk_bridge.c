/* lean_ui_vk_bridge.c — thin Vulkan 1.3 call & strided transfer bridge (<= 220 LOC).
 *
 * LP64 SysV x86_64 / AAPCS64 sound 0..8 integer/pointer-arg trampolines plus
 * bounds-checked zero-allocation strided rectangle copies for staging & readback.
 * Zero external Vulkan header or link dependencies (libvulkan.so.1 via dlopen).
 */
#define _GNU_SOURCE
#include "lean_ui.h"
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

static lean_obj_res vk_io_err(const char *msg) {
  return lean_io_result_mk_error(lean_mk_io_user_error(lean_mk_string(msg)));
}

static int vk_fits_rows(size_t len, size_t off, size_t stride, size_t row_bytes, size_t rows) {
  if (rows == 0 || row_bytes == 0) return 1;
  return stride >= row_bytes && off <= len && row_bytes <= len - off &&
         rows - 1 <= (len - off - row_bytes) / stride;
}

typedef void (*vk_fn_void8_t)(uint64_t, uint64_t, uint64_t, uint64_t,
                              uint64_t, uint64_t, uint64_t, uint64_t);
typedef int32_t (*vk_fn_res8_t)(uint64_t, uint64_t, uint64_t, uint64_t,
                                uint64_t, uint64_t, uint64_t, uint64_t);

lean_obj_res lean_ui_vk_call_void8(size_t fn, b_lean_obj_arg args, lean_obj_arg w) {
  (void)w;
  if (!fn) return vk_io_err("lean_ui_vk_call_void8: null function pointer");
  if (lean_sarray_size(args) < 64)
    return vk_io_err("lean_ui_vk_call_void8: args requires 64 bytes (8 * u64)");
  uint64_t a[8];
  memcpy(a, lean_sarray_cptr(args), 64);
  vk_fn_void8_t f;
  memcpy(&f, &fn, sizeof(fn));
  f(a[0], a[1], a[2], a[3], a[4], a[5], a[6], a[7]);
  return lean_io_result_mk_ok(lean_box(0));
}

lean_obj_res lean_ui_vk_call_res8(size_t fn, b_lean_obj_arg args, lean_obj_arg w) {
  (void)w;
  if (!fn) return vk_io_err("lean_ui_vk_call_res8: null function pointer");
  if (lean_sarray_size(args) < 64)
    return vk_io_err("lean_ui_vk_call_res8: args requires 64 bytes (8 * u64)");
  uint64_t a[8];
  memcpy(a, lean_sarray_cptr(args), 64);
  vk_fn_res8_t f;
  memcpy(&f, &fn, sizeof(fn));
  int32_t res = f(a[0], a[1], a[2], a[3], a[4], a[5], a[6], a[7]);
  return lean_io_result_mk_ok(lean_box_uint32((uint32_t)res));
}

lean_obj_res lean_ui_vk_copy_rect(size_t dst_ptr, size_t dst_cap, b_lean_obj_arg src,
                                  size_t src_off, size_t src_stride, size_t row_bytes,
                                  size_t rows, lean_obj_arg w) {
  (void)w;
  if (rows == 0 || row_bytes == 0) return lean_io_result_mk_ok(lean_box(0));
  if (!dst_ptr) return vk_io_err("lean_ui_vk_copy_rect: null destination pointer");
  if (rows > dst_cap / row_bytes)
    return vk_io_err("lean_ui_vk_copy_rect: destination staging buffer overflow");
  if (!vk_fits_rows(lean_sarray_size(src), src_off, src_stride, row_bytes, rows))
    return vk_io_err("lean_ui_vk_copy_rect: source rectangle out of bounds");
  const uint8_t *s = lean_sarray_cptr(src) + src_off;
  uint8_t *d = (uint8_t *)dst_ptr;
  if (src_stride == row_bytes) {
    memcpy(d, s, rows * row_bytes);
  } else {
    for (size_t y = 0; y < rows; ++y)
      memcpy(d + y * row_bytes, s + y * src_stride, row_bytes);
  }
  return lean_io_result_mk_ok(lean_box(0));
}

lean_obj_res lean_ui_vk_read_rect(size_t src_ptr, size_t src_stride, size_t row_bytes,
                                  size_t rows, lean_obj_arg w) {
  (void)w;
  if (rows == 0 || row_bytes == 0)
    return lean_io_result_mk_ok(lean_alloc_sarray(1, 0, 0));
  if (!src_ptr) return vk_io_err("lean_ui_vk_read_rect: null source pointer");
  if (src_stride < row_bytes || rows > SIZE_MAX / row_bytes)
    return vk_io_err("lean_ui_vk_read_rect: invalid stride or size overflow");
  size_t total = rows * row_bytes;
  lean_obj_res out = lean_alloc_sarray(1, total, total);
  uint8_t *d = lean_sarray_cptr(out);
  const uint8_t *s = (const uint8_t *)src_ptr;
  if (src_stride == row_bytes) {
    memcpy(d, s, total);
  } else {
    for (size_t y = 0; y < rows; ++y)
      memcpy(d + y * row_bytes, s + y * src_stride, row_bytes);
  }
  return lean_io_result_mk_ok(out);
}

lean_obj_res lean_ui_present_argb_rect(size_t dst_ptr, size_t dst_cap, b_lean_obj_arg src,
                                       size_t x, size_t y, size_t w, size_t h,
                                       size_t stride_px, lean_obj_arg world) {
  (void)world;
  if (!w || !h) return lean_io_result_mk_ok(lean_box(0));
  if (!dst_ptr) return vk_io_err("lean_ui_present_argb_rect: null destination pointer");
  if (!stride_px || w > stride_px || x > stride_px - w)
    return vk_io_err("lean_ui_present_argb_rect: invalid rect bounds");
  size_t src_px = lean_sarray_size(src) / 4;
  size_t dst_px = dst_cap / 4;
  if (y > src_px / stride_px || h > src_px / stride_px - y ||
      y > dst_px / stride_px || h > dst_px / stride_px - y)
    return vk_io_err("lean_ui_present_argb_rect: out of framebuffer bounds");
  const uint8_t *restrict sbase = lean_sarray_cptr(src);
  uint8_t *restrict dbase = (uint8_t *)dst_ptr;
  for (size_t row = 0; row < h; ++row) {
    size_t off = ((y + row) * stride_px + x) * 4;
    const uint8_t *restrict s = sbase + off;
    uint8_t *restrict d = dbase + off;
    for (size_t col = 0; col < w * 4; col += 4) {
      d[col]     = s[col + 2];
      d[col + 1] = s[col + 1];
      d[col + 2] = s[col];
      d[col + 3] = s[col + 3];
    }
  }
  return lean_io_result_mk_ok(lean_box(0));
}

/* DMA-BUF fds for Vulkan import (vkAllocateMemory takes ownership of the fd it is given). */
lean_obj_res lean_ui_fd_dup(uint32_t fd, lean_obj_arg w) {
  (void)w;
  int d = fcntl((int)fd, F_DUPFD_CLOEXEC, 3);
  if (d < 0) return vk_io_err("lean_ui_fd_dup: dup failed");
  return lean_io_result_mk_ok(lean_box_uint32((uint32_t)d));
}

/* Whether two fds are the same open file (one DMA-BUF object), as Vulkan binds only one. */
lean_obj_res lean_ui_fd_same_file(uint32_t a, uint32_t b, lean_obj_arg w) {
  (void)w;
  struct stat sa, sb;
  if (fstat((int)a, &sa) != 0 || fstat((int)b, &sb) != 0) return vk_io_err("lean_ui_fd_same_file: fstat failed");
  return lean_io_result_mk_ok(lean_box(sa.st_dev == sb.st_dev && sa.st_ino == sb.st_ino));
}

lean_obj_res lean_ui_fd_close(uint32_t fd, lean_obj_arg w) {
  (void)w;
  close((int)fd);
  return lean_io_result_mk_ok(lean_box(0));
}

/* A memfd holding `bytes`: a LINEAR "DMA-BUF" for import tests (lavapipe accepts it). */
lean_obj_res lean_ui_memfd_from_bytes(b_lean_obj_arg bytes, lean_obj_arg w) {
  (void)w;
  size_t n = lean_sarray_size(bytes);
  int fd = memfd_create("leanui-test-dmabuf", MFD_CLOEXEC);
  if (fd < 0) return vk_io_err("lean_ui_memfd_from_bytes: memfd_create failed");
  if (write(fd, lean_sarray_cptr(bytes), n) != (ssize_t)n) {
    close(fd);
    return vk_io_err("lean_ui_memfd_from_bytes: short write");
  }
  return lean_io_result_mk_ok(lean_box_uint32((uint32_t)fd));
}

/* Premultiplied RGBA copy of a single-plane LINEAR 32-bit DMA-BUF (B,G,R,A bytes when `bgr`),
 * alpha forced to 255 when `opaque`: the path for a buffer Vulkan cannot import as-is. The
 * DMA_BUF_IOCTL_SYNC brackets wait for the producer and keep CPU reads coherent; a memfd (the
 * self-test's stand-in) has no such ioctl (ENOTTY) and needs none. */
struct leanui_dma_buf_sync { uint64_t flags; };
#define LEANUI_DMA_BUF_IOCTL_SYNC _IOW('b', 0, struct leanui_dma_buf_sync)
static int dmabuf_sync(int fd, uint64_t flags) {
  struct leanui_dma_buf_sync s = {flags};
  int r;
  do r = ioctl(fd, LEANUI_DMA_BUF_IOCTL_SYNC, &s); while (r < 0 && (errno == EINTR || errno == EAGAIN));
  return r < 0 && errno != ENOTTY ? -1 : 0;
}
lean_obj_res lean_ui_dmabuf_read_linear(uint32_t fd, uint32_t offset, uint32_t stride, uint32_t width,
                                        uint32_t height, uint8_t bgr, uint8_t opaque, lean_obj_arg w) {
  (void)w;
  size_t row = (size_t)width * 4, map_len = (size_t)offset + (size_t)stride * height;
  if (width == 0 || height == 0 || stride < row || height > (1u << 15) || width > (1u << 15))
    return vk_io_err("lean_ui_dmabuf_read_linear: bad geometry");
  off_t size = lseek((int)fd, 0, SEEK_END); /* a short buffer would fault (SIGBUS) mid-copy */
  if (size < 0 || (uint64_t)size < map_len) return vk_io_err("lean_ui_dmabuf_read_linear: buffer too small");
  const uint8_t *src = mmap(NULL, map_len, PROT_READ, MAP_SHARED, (int)fd, 0);
  if (src == MAP_FAILED) return vk_io_err("lean_ui_dmabuf_read_linear: mmap failed");
  if (dmabuf_sync((int)fd, 1 /* READ | START */) < 0) {
    munmap((void *)src, map_len);
    return vk_io_err("lean_ui_dmabuf_read_linear: DMA_BUF_IOCTL_SYNC start failed");
  }
  lean_obj_res out = lean_alloc_sarray(1, row * height, row * height);
  uint8_t *d = lean_sarray_cptr(out);
  for (uint32_t y = 0; y < height; y++) {
    const uint8_t *s = src + offset + (size_t)y * stride;
    for (uint32_t x = 0; x < width; x++, s += 4, d += 4) {
      d[0] = s[bgr ? 2 : 0], d[1] = s[1], d[2] = s[bgr ? 0 : 2], d[3] = opaque ? 255 : s[3];
    }
  }
  int end = dmabuf_sync((int)fd, 1 | 4 /* READ | END */);
  munmap((void *)src, map_len);
  if (end < 0) {
    lean_dec_ref(out);
    return vk_io_err("lean_ui_dmabuf_read_linear: DMA_BUF_IOCTL_SYNC end failed");
  }
  return lean_io_result_mk_ok(out);
}
