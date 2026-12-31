#define _GNU_SOURCE
#include <ctype.h>
#include <dirent.h>
#include <dlfcn.h>
#include <errno.h>
#include <inttypes.h>
#include <limits.h>
#include <math.h>
#include <setjmp.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <unistd.h>
#include <jpeglib.h>
#include <png.h>
#include <webp/decode.h>

#include "onnxruntime/onnxruntime_c_api.h"
#include "qs-paths.h"

#define MODEL_FILENAME "depth_anything_v2_vits.onnx"
#define MODEL_URL "https://huggingface.co/onnx-community/depth-anything-v2-small/resolve/main/onnx/model.onnx"
#define MAX_OUT_W 1920
#define MAX_OUT_H 1080
#define TARGET_SHORT_SIDE 392

typedef struct {
    uint8_t *rgb;
    int width;
    int height;
} RgbImage;

typedef struct {
    struct jpeg_error_mgr pub;
    jmp_buf setjmp_buf;
} JpegErrCtx;

static void jpeg_err_exit(j_common_ptr cinfo) {
    JpegErrCtx *err = (JpegErrCtx *)cinfo->err;
    longjmp(err->setjmp_buf, 1);
}

static void free_rgb_image(RgbImage *img) {
    if (!img) return;
    if (img->rgb) {
        free(img->rgb);
        img->rgb = NULL;
    }
    img->width = 0;
    img->height = 0;
}

static int ensure_dir_recursive(const char *path) {
    if (!path || path[0] == '\0') return -1;
    char tmp[PATH_MAX] = {0};
    int n = snprintf(tmp, sizeof(tmp), "%s", path);
    if (n <= 0 || (size_t)n >= sizeof(tmp)) return -1;

    for (char *p = tmp + 1; *p != '\0'; p++) {
        if (*p == '/') {
            *p = '\0';
            if (mkdir(tmp, 0755) != 0 && errno != EEXIST) {
                return -1;
            }
            *p = '/';
        }
    }
    if (mkdir(tmp, 0755) != 0 && errno != EEXIST) {
        return -1;
    }
    return 0;
}

static uint64_t fnv1a_64_str(const char *s) {
    uint64_t h = 14695981039346656037ULL;
    if (!s) return h;
    for (const unsigned char *p = (const unsigned char *)s; *p != '\0'; p++) {
        h ^= (uint64_t)(*p);
        h *= 1099511628211ULL;
    }
    return h;
}

static int read_entire_file(const char *path, uint8_t **out_buf, size_t *out_len) {
    if (!path || !out_buf || !out_len) return -1;
    *out_buf = NULL;
    *out_len = 0;

    FILE *fp = fopen(path, "rb");
    if (!fp) return -1;

    if (fseeko(fp, 0, SEEK_END) != 0) {
        fclose(fp);
        return -1;
    }
    off_t sz = ftello(fp);
    if (sz <= 0 || sz > 128 * 1024 * 1024) {
        fclose(fp);
        return -1;
    }
    if (fseeko(fp, 0, SEEK_SET) != 0) {
        fclose(fp);
        return -1;
    }

    uint8_t *buf = malloc((size_t)sz);
    if (!buf) {
        fclose(fp);
        return -1;
    }
    size_t got = fread(buf, 1, (size_t)sz, fp);
    fclose(fp);
    if (got != (size_t)sz) {
        free(buf);
        return -1;
    }
    *out_buf = buf;
    *out_len = got;
    return 0;
}

static int decode_jpeg_file(const char *path, RgbImage *out) {
    FILE *fp = fopen(path, "rb");
    if (!fp) return -1;

    struct jpeg_decompress_struct cinfo;
    JpegErrCtx jerr;
    uint8_t *buf = NULL;
    int rc = -1;

    memset(&cinfo, 0, sizeof(cinfo));
    cinfo.err = jpeg_std_error(&jerr.pub);
    jerr.pub.error_exit = jpeg_err_exit;

    if (setjmp(jerr.setjmp_buf)) {
        goto cleanup;
    }

    jpeg_create_decompress(&cinfo);
    jpeg_stdio_src(&cinfo, fp);
    if (jpeg_read_header(&cinfo, TRUE) != JPEG_HEADER_OK) {
        goto cleanup;
    }
    cinfo.out_color_space = JCS_RGB;
    jpeg_start_decompress(&cinfo);

    if (cinfo.output_width == 0 || cinfo.output_height == 0 ||
        cinfo.output_width > 16384 || cinfo.output_height > 16384 ||
        cinfo.output_components != 3) {
        goto cleanup;
    }

    size_t row_stride = (size_t)cinfo.output_width * 3U;
    size_t total_bytes = 0;
    if (__builtin_mul_overflow(row_stride, (size_t)cinfo.output_height, &total_bytes)) {
        goto cleanup;
    }

    buf = malloc(total_bytes);
    if (!buf) goto cleanup;

    while (cinfo.output_scanline < cinfo.output_height) {
        uint8_t *row_ptr = buf + (size_t)cinfo.output_scanline * row_stride;
        jpeg_read_scanlines(&cinfo, &row_ptr, 1);
    }

    jpeg_finish_decompress(&cinfo);
    out->rgb = buf;
    out->width = (int)cinfo.output_width;
    out->height = (int)cinfo.output_height;
    buf = NULL;
    rc = 0;

cleanup:
    jpeg_destroy_decompress(&cinfo);
    if (fp) fclose(fp);
    if (buf) free(buf);
    return rc;
}

static int decode_png_file(const char *path, RgbImage *out) {
    FILE *fp = fopen(path, "rb");
    if (!fp) return -1;

    png_structp png_ptr = NULL;
    png_infop info_ptr = NULL;
    png_bytep *row_ptrs = NULL;
    uint8_t *buf = NULL;
    int rc = -1;

    uint8_t sig[8] = {0};
    if (fread(sig, 1, 8, fp) != 8 || png_sig_cmp(sig, 0, 8) != 0) {
        goto cleanup;
    }

    png_ptr = png_create_read_struct(PNG_LIBPNG_VER_STRING, NULL, NULL, NULL);
    if (!png_ptr) goto cleanup;
    info_ptr = png_create_info_struct(png_ptr);
    if (!info_ptr) goto cleanup;

    if (setjmp(png_jmpbuf(png_ptr))) {
        goto cleanup;
    }

    png_init_io(png_ptr, fp);
    png_set_sig_bytes(png_ptr, 8);
    png_read_info(png_ptr, info_ptr);

    png_uint_32 w = png_get_image_width(png_ptr, info_ptr);
    png_uint_32 h = png_get_image_height(png_ptr, info_ptr);
    png_byte color_type = png_get_color_type(png_ptr, info_ptr);
    png_byte bit_depth = png_get_bit_depth(png_ptr, info_ptr);

    if (w == 0 || h == 0 || w > 16384 || h > 16384) goto cleanup;

    if (bit_depth == 16) png_set_strip_16(png_ptr);
    if (color_type == PNG_COLOR_TYPE_PALETTE) png_set_palette_to_rgb(png_ptr);
    if (color_type == PNG_COLOR_TYPE_GRAY && bit_depth < 8) png_set_expand_gray_1_2_4_to_8(png_ptr);
    if (png_get_valid(png_ptr, info_ptr, PNG_INFO_tRNS)) png_set_tRNS_to_alpha(png_ptr);
    if (color_type == PNG_COLOR_TYPE_GRAY || color_type == PNG_COLOR_TYPE_GRAY_ALPHA) png_set_gray_to_rgb(png_ptr);
    if (color_type & PNG_COLOR_MASK_ALPHA) png_set_strip_alpha(png_ptr);

    png_read_update_info(png_ptr, info_ptr);

    size_t row_bytes = png_get_rowbytes(png_ptr, info_ptr);
    size_t total_bytes = 0;
    if (row_bytes != (size_t)w * 3U || __builtin_mul_overflow(row_bytes, (size_t)h, &total_bytes)) {
        goto cleanup;
    }

    buf = malloc(total_bytes);
    row_ptrs = malloc(sizeof(png_bytep) * (size_t)h);
    if (!buf || !row_ptrs) goto cleanup;

    for (png_uint_32 y = 0; y < h; y++) {
        row_ptrs[y] = buf + (size_t)y * row_bytes;
    }
    png_read_image(png_ptr, row_ptrs);
    png_read_end(png_ptr, NULL);

    out->rgb = buf;
    out->width = (int)w;
    out->height = (int)h;
    buf = NULL;
    rc = 0;

cleanup:
    if (row_ptrs) free(row_ptrs);
    if (buf) free(buf);
    if (png_ptr) png_destroy_read_struct(&png_ptr, info_ptr ? &info_ptr : NULL, NULL);
    if (fp) fclose(fp);
    return rc;
}

static int decode_webp_file(const char *path, RgbImage *out) {
    uint8_t *raw = NULL;
    size_t raw_len = 0;
    if (read_entire_file(path, &raw, &raw_len) != 0) return -1;

    int w = 0, h = 0;
    uint8_t *decoded = WebPDecodeRGB(raw, raw_len, &w, &h);
    free(raw);
    if (!decoded || w <= 0 || h <= 0 || w > 16384 || h > 16384) {
        if (decoded) WebPFree(decoded);
        return -1;
    }

    size_t total = (size_t)w * (size_t)h * 3U;
    uint8_t *buf = malloc(total);
    if (!buf) {
        WebPFree(decoded);
        return -1;
    }
    memcpy(buf, decoded, total);
    WebPFree(decoded);

    out->rgb = buf;
    out->width = w;
    out->height = h;
    return 0;
}

static int decode_image_auto(const char *path, RgbImage *out) {
    if (!path || !out) return -1;
    memset(out, 0, sizeof(*out));

    uint8_t hdr[12] = {0};
    FILE *fp = fopen(path, "rb");
    if (!fp) return -1;
    size_t n = fread(hdr, 1, sizeof(hdr), fp);
    fclose(fp);
    if (n < 4) return -1;

    if (hdr[0] == 0xFF && hdr[1] == 0xD8) {
        return decode_jpeg_file(path, out);
    }
    if (n >= 8 && hdr[0] == 0x89 && hdr[1] == 'P' && hdr[2] == 'N' && hdr[3] == 'G') {
        return decode_png_file(path, out);
    }
    if (n >= 12 && memcmp(hdr, "RIFF", 4) == 0 && memcmp(hdr + 8, "WEBP", 4) == 0) {
        return decode_webp_file(path, out);
    }
    if (decode_jpeg_file(path, out) == 0) return 0;
    if (decode_png_file(path, out) == 0) return 0;
    return decode_webp_file(path, out);
}

static int write_rgba_png(const char *path, const uint8_t *rgba, int w, int h) {
    if (!path || !rgba || w <= 0 || h <= 0) return -1;
    char tmp_path[PATH_MAX] = {0};
    int pn = snprintf(tmp_path, sizeof(tmp_path), "%.3900s.tmp.%d", path, (int)getpid());
    if (pn <= 0 || (size_t)pn >= sizeof(tmp_path)) return -1;

    FILE *fp = fopen(tmp_path, "wb");
    if (!fp) return -1;

    png_structp png_ptr = NULL;
    png_infop info_ptr = NULL;
    png_bytep *row_ptrs = NULL;
    int rc = -1;

    png_ptr = png_create_write_struct(PNG_LIBPNG_VER_STRING, NULL, NULL, NULL);
    if (!png_ptr) goto cleanup;
    info_ptr = png_create_info_struct(png_ptr);
    if (!info_ptr) goto cleanup;

    if (setjmp(png_jmpbuf(png_ptr))) {
        goto cleanup;
    }

    png_init_io(png_ptr, fp);
    png_set_compression_level(png_ptr, 1);
    png_set_filter(png_ptr, 0, PNG_FILTER_NONE);
    png_set_IHDR(png_ptr, info_ptr, (png_uint_32)w, (png_uint_32)h, 8,
                 PNG_COLOR_TYPE_RGBA, PNG_INTERLACE_NONE,
                 PNG_COMPRESSION_TYPE_DEFAULT, PNG_FILTER_TYPE_DEFAULT);
    png_write_info(png_ptr, info_ptr);

    row_ptrs = malloc(sizeof(png_bytep) * (size_t)h);
    if (!row_ptrs) goto cleanup;
    size_t row_bytes = (size_t)w * 4U;
    for (int y = 0; y < h; y++) {
        row_ptrs[y] = (png_bytep)(rgba + (size_t)y * row_bytes);
    }
    png_write_image(png_ptr, row_ptrs);
    png_write_end(png_ptr, NULL);
    fclose(fp);
    fp = NULL;

    if (rename(tmp_path, path) != 0) {
        goto cleanup;
    }
    rc = 0;

cleanup:
    if (row_ptrs) free(row_ptrs);
    if (png_ptr) png_destroy_write_struct(&png_ptr, info_ptr ? &info_ptr : NULL);
    if (fp) fclose(fp);
    if (rc != 0) unlink(tmp_path);
    return rc;
}

static void resize_rgb_bilinear(const RgbImage *src, int dst_w, int dst_h, uint8_t *dst_rgb) {
    float sx = (float)src->width / (float)dst_w;
    float sy = (float)src->height / (float)dst_h;

    for (int y = 0; y < dst_h; y++) {
        float fy = ((float)y + 0.5f) * sy - 0.5f;
        if (fy < 0.0f) fy = 0.0f;
        if (fy > (float)(src->height - 1)) fy = (float)(src->height - 1);
        int y0 = (int)fy;
        int y1 = (y0 + 1 < src->height) ? y0 + 1 : y0;
        float wy = fy - (float)y0;

        for (int x = 0; x < dst_w; x++) {
            float fx = ((float)x + 0.5f) * sx - 0.5f;
            if (fx < 0.0f) fx = 0.0f;
            if (fx > (float)(src->width - 1)) fx = (float)(src->width - 1);
            int x0 = (int)fx;
            int x1 = (x0 + 1 < src->width) ? x0 + 1 : x0;
            float wx = fx - (float)x0;

            const uint8_t *p00 = src->rgb + ((size_t)y0 * (size_t)src->width + (size_t)x0) * 3U;
            const uint8_t *p10 = src->rgb + ((size_t)y0 * (size_t)src->width + (size_t)x1) * 3U;
            const uint8_t *p01 = src->rgb + ((size_t)y1 * (size_t)src->width + (size_t)x0) * 3U;
            const uint8_t *p11 = src->rgb + ((size_t)y1 * (size_t)src->width + (size_t)x1) * 3U;

            uint8_t *out = dst_rgb + ((size_t)y * (size_t)dst_w + (size_t)x) * 3U;
            for (int c = 0; c < 3; c++) {
                float top = (float)p00[c] * (1.0f - wx) + (float)p10[c] * wx;
                float bot = (float)p01[c] * (1.0f - wx) + (float)p11[c] * wx;
                float val = top * (1.0f - wy) + bot * wy;
                int iv = (int)(val + 0.5f);
                out[c] = (uint8_t)(iv < 0 ? 0 : (iv > 255 ? 255 : iv));
            }
        }
    }
}

static float sample_bilinear_float(const float *src, int sw, int sh, float fx, float fy) {
    if (fx < 0.0f) fx = 0.0f;
    if (fy < 0.0f) fy = 0.0f;
    if (fx > (float)(sw - 1)) fx = (float)(sw - 1);
    if (fy > (float)(sh - 1)) fy = (float)(sh - 1);
    int x0 = (int)fx;
    int y0 = (int)fy;
    int x1 = (x0 + 1 < sw) ? x0 + 1 : x0;
    int y1 = (y0 + 1 < sh) ? y0 + 1 : y0;
    float wx = fx - (float)x0;
    float wy = fy - (float)y0;

    float v00 = src[(size_t)y0 * (size_t)sw + (size_t)x0];
    float v10 = src[(size_t)y0 * (size_t)sw + (size_t)x1];
    float v01 = src[(size_t)y1 * (size_t)sw + (size_t)x0];
    float v11 = src[(size_t)y1 * (size_t)sw + (size_t)x1];
    return (v00 * (1.0f - wx) + v10 * wx) * (1.0f - wy) +
           (v01 * (1.0f - wx) + v11 * wx) * wy;
}

static float smoothstepf(float edge0, float edge1, float x) {
    if (edge1 <= edge0) return (x >= edge1) ? 1.0f : 0.0f;
    float t = (x - edge0) / (edge1 - edge0);
    if (t < 0.0f) t = 0.0f;
    if (t > 1.0f) t = 1.0f;
    return t * t * (3.0f - 2.0f * t);
}

static int download_model_if_missing(const char *model_path) {
    struct stat st;
    if (stat(model_path, &st) == 0 && st.st_size > 1000000) {
        return 0;
    }

    char dir_copy[PATH_MAX] = {0};
    snprintf(dir_copy, sizeof(dir_copy), "%s", model_path);
    char *slash = strrchr(dir_copy, '/');
    if (slash) {
        *slash = '\0';
        if (ensure_dir_recursive(dir_copy) != 0) return -1;
    }

    char tmp_path[PATH_MAX] = {0};
    snprintf(tmp_path, sizeof(tmp_path), "%.3900s.tmp.%d", model_path, (int)getpid());

    pid_t pid = fork();
    if (pid < 0) return -1;
    if (pid == 0) {
        execlp("curl", "curl", "-fsSL", "--connect-timeout", "15", "-o", tmp_path, MODEL_URL, (char *)NULL);
        _exit(127);
    }

    int status = 0;
    while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {}
    if (!WIFEXITED(status) || WEXITSTATUS(status) != 0) {
        unlink(tmp_path);
        return -1;
    }
    if (stat(tmp_path, &st) != 0 || st.st_size < 1000000) {
        unlink(tmp_path);
        return -1;
    }
    if (rename(tmp_path, model_path) != 0) {
        unlink(tmp_path);
        return -1;
    }
    return 0;
}

#define ORT_CHECK(ort_ptr, st_expr, label) do { \
    OrtStatus *st_ = (st_expr); \
    if (st_) { \
        fprintf(stderr, "[qs-depth] %s: %s\n", (label), (ort_ptr)->GetErrorMessage(st_)); \
        (ort_ptr)->ReleaseStatus(st_); \
        goto cleanup; \
    } \
} while (0)

static void *try_dlopen_onnxruntime(const char *candidate) {
    if (!candidate || candidate[0] == '\0') return NULL;
    void *handle = dlopen(candidate, RTLD_NOW | RTLD_GLOBAL);
    if (!handle) return NULL;
    if (!dlsym(handle, "OrtGetApiBase")) {
        dlclose(handle);
        return NULL;
    }
    return handle;
}

static void *open_onnxruntime_library(void) {
    static const char *const direct_names[] = {
        "libonnxruntime.so",
        "libonnxruntime.so.1",
        "libonnxruntime.so.1.32",
        "libonnxruntime.so.1.23"
    };
    for (size_t i = 0; i < sizeof(direct_names) / sizeof(direct_names[0]); i++) {
        void *handle = try_dlopen_onnxruntime(direct_names[i]);
        if (handle) return handle;
    }

    const char *local_lib = qs_hpath(".local/lib");
    const char *search_dirs[5] = {
        "/usr/lib/x86_64-linux-gnu",
        "/usr/lib",
        "/usr/lib64",
        "/usr/local/lib",
        local_lib
    };

    for (size_t d = 0; d < sizeof(search_dirs) / sizeof(search_dirs[0]); d++) {
        const char *dir_path = search_dirs[d];
        if (!dir_path || dir_path[0] == '\0') continue;

        DIR *dir = opendir(dir_path);
        if (!dir) continue;

        struct dirent *ent = NULL;
        while ((ent = readdir(dir)) != NULL) {
            if (strncmp(ent->d_name, "libonnxruntime.so.", 18) != 0) continue;
            if (strstr(ent->d_name, "providers") != NULL) continue;

            char full_path[PATH_MAX] = {0};
            int n = snprintf(full_path, sizeof(full_path), "%.511s/%.255s", dir_path, ent->d_name);
            if (n <= 0 || (size_t)n >= sizeof(full_path)) continue;

            void *handle = try_dlopen_onnxruntime(full_path);
            if (handle) {
                closedir(dir);
                return handle;
            }
        }
        closedir(dir);
    }
    return NULL;
}

static int run_depth_inference(const char *model_path, const uint8_t *in_rgb, int in_w, int in_h,
                               float **out_depth, int *out_w, int *out_h) {
    void *ort_lib = NULL;
    const OrtApi *ort = NULL;
    OrtEnv *env = NULL;
    OrtSessionOptions *opts = NULL;
    OrtSession *session = NULL;
    OrtAllocator *allocator = NULL;
    OrtMemoryInfo *mem_info = NULL;
    OrtValue *input_tensor = NULL;
    OrtValue *output_tensor = NULL;
    OrtTensorTypeAndShapeInfo *out_info = NULL;
    char *input_name = NULL;
    char *output_name = NULL;
    float *input_nchw = NULL;
    float *depth_copy = NULL;
    int rc = -1;

    ort_lib = open_onnxruntime_library();
    if (!ort_lib) {
        fprintf(stderr, "[qs-depth] dlopen failed: %s\n", dlerror());
        goto cleanup;
    }

    const OrtApiBase *(*get_base)(void) = NULL;
    *(void **)(&get_base) = dlsym(ort_lib, "OrtGetApiBase");
    if (!get_base) goto cleanup;

    const OrtApiBase *base = get_base();
    if (!base) goto cleanup;
    ort = base->GetApi(ORT_API_VERSION);
    if (!ort) ort = base->GetApi(14);
    if (!ort) goto cleanup;

    ORT_CHECK(ort, ort->CreateEnv(ORT_LOGGING_LEVEL_ERROR, "qs-depth", &env), "CreateEnv");
    ORT_CHECK(ort, ort->CreateSessionOptions(&opts), "CreateSessionOptions");
    {
        OrtStatus *s1 = ort->SetIntraOpNumThreads(opts, 4);
        if (s1) ort->ReleaseStatus(s1);
        OrtStatus *s2 = ort->SetInterOpNumThreads(opts, 1);
        if (s2) ort->ReleaseStatus(s2);
        OrtStatus *s3 = ort->SetSessionGraphOptimizationLevel(opts, ORT_ENABLE_ALL);
        if (s3) ort->ReleaseStatus(s3);
    }

    ORT_CHECK(ort, ort->CreateSession(env, model_path, opts, &session), "CreateSession");
    ORT_CHECK(ort, ort->GetAllocatorWithDefaultOptions(&allocator), "GetAllocator");
    ORT_CHECK(ort, ort->SessionGetInputName(session, 0, allocator, &input_name), "GetInputName");
    ORT_CHECK(ort, ort->SessionGetOutputName(session, 0, allocator, &output_name), "GetOutputName");

    size_t hw = (size_t)in_w * (size_t)in_h;
    size_t nchw_elems = 0;
    if (__builtin_mul_overflow(hw, (size_t)3U, &nchw_elems)) goto cleanup;
    input_nchw = malloc(nchw_elems * sizeof(float));
    if (!input_nchw) goto cleanup;

    static const float mean[3] = {0.485f, 0.456f, 0.406f};
    static const float stdv[3] = {0.229f, 0.224f, 0.225f};
    for (size_t i = 0; i < hw; i++) {
        const uint8_t *px = in_rgb + i * 3U;
        input_nchw[i]          = ((float)px[0] / 255.0f - mean[0]) / stdv[0];
        input_nchw[hw + i]     = ((float)px[1] / 255.0f - mean[1]) / stdv[1];
        input_nchw[2 * hw + i] = ((float)px[2] / 255.0f - mean[2]) / stdv[2];
    }

    ORT_CHECK(ort, ort->CreateCpuMemoryInfo(OrtArenaAllocator, OrtMemTypeDefault, &mem_info), "CreateCpuMemoryInfo");

    int64_t input_shape[4] = {1, 3, (int64_t)in_h, (int64_t)in_w};
    ORT_CHECK(ort, ort->CreateTensorWithDataAsOrtValue(mem_info, input_nchw, nchw_elems * sizeof(float),
                                                        input_shape, 4, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT,
                                                        &input_tensor), "CreateTensor");

    const char *in_names[1] = {input_name};
    const char *out_names[1] = {output_name};
    ORT_CHECK(ort, ort->Run(session, NULL, in_names, (const OrtValue *const *)&input_tensor, 1,
                            out_names, 1, &output_tensor), "Run");

    ORT_CHECK(ort, ort->GetTensorTypeAndShape(output_tensor, &out_info), "GetTensorTypeAndShape");

    size_t ndims = 0;
    ORT_CHECK(ort, ort->GetDimensionsCount(out_info, &ndims), "GetDimensionsCount");
    if (ndims < 2 || ndims > 4) goto cleanup;

    int64_t out_dims[4] = {0, 0, 0, 0};
    ORT_CHECK(ort, ort->GetDimensions(out_info, out_dims, ndims), "GetDimensions");

    int oh = (int)out_dims[ndims - 2];
    int ow = (int)out_dims[ndims - 1];
    if (oh <= 0 || ow <= 0 || oh > 4096 || ow > 4096) goto cleanup;

    float *raw_out = NULL;
    ORT_CHECK(ort, ort->GetTensorMutableData(output_tensor, (void **)&raw_out), "GetTensorMutableData");
    if (!raw_out) goto cleanup;

    size_t out_elems = (size_t)oh * (size_t)ow;
    depth_copy = malloc(out_elems * sizeof(float));
    if (!depth_copy) goto cleanup;
    memcpy(depth_copy, raw_out, out_elems * sizeof(float));

    *out_depth = depth_copy;
    *out_w = ow;
    *out_h = oh;
    depth_copy = NULL;
    rc = 0;

cleanup:
    if (depth_copy) free(depth_copy);
    if (out_info && ort) ort->ReleaseTensorTypeAndShapeInfo(out_info);
    if (output_tensor && ort) ort->ReleaseValue(output_tensor);
    if (input_tensor && ort) ort->ReleaseValue(input_tensor);
    if (mem_info && ort) ort->ReleaseMemoryInfo(mem_info);
    if (input_nchw) free(input_nchw);
    if (input_name && allocator) (void)allocator->Free(allocator, input_name);
    if (output_name && allocator) (void)allocator->Free(allocator, output_name);
    if (session && ort) ort->ReleaseSession(session);
    if (opts && ort) ort->ReleaseSessionOptions(opts);
    if (env && ort) ort->ReleaseEnv(env);
    if (ort_lib) dlclose(ort_lib);
    return rc;
}

static void analyze_clock_band_threshold(const float *depth, int w, int h,
                                         float *out_thresh, int *out_has_subject,
                                         float *out_occ_ratio) {
    *out_thresh = 0.5f;
    *out_has_subject = 0;
    *out_occ_ratio = 0.0f;

    // Faixa superior onde fica o relógio estilo iOS (y: 4%..42%, x: 16%..84%)
    int y0 = (int)(0.04f * (float)h);
    int y1 = (int)(0.42f * (float)h);
    int x0 = (int)(0.16f * (float)w);
    int x1 = (int)(0.84f * (float)w);
    if (y1 <= y0 || x1 <= x0) return;

    int hist[256] = {0};
    int total = 0;
    float sum_all = 0.0f;

    for (int y = y0; y < y1; y++) {
        for (int x = x0; x < x1; x++) {
            float d = depth[(size_t)y * (size_t)w + (size_t)x];
            if (d < 0.0f) d = 0.0f;
            if (d > 1.0f) d = 1.0f;
            int b = (int)(d * 255.0f + 0.5f);
            if (b > 255) b = 255;
            hist[b]++;
            sum_all += (float)b;
            total++;
        }
    }
    if (total == 0) return;

    // Otsu na faixa do relógio para separar céu/fundo de pico/sujeito em primeiro plano
    float sum_bg = 0.0f;
    int w_bg = 0;
    float max_var = -1.0f;
    int best_bin = 128;

    for (int t = 0; t < 256; t++) {
        w_bg += hist[t];
        if (w_bg == 0) continue;
        int w_fg = total - w_bg;
        if (w_fg == 0) break;

        sum_bg += (float)(t * hist[t]);
        float m_bg = sum_bg / (float)w_bg;
        float m_fg = (sum_all - sum_bg) / (float)w_fg;
        float diff = m_bg - m_fg;
        float var = (float)w_bg * (float)w_fg * diff * diff;
        if (var > max_var) {
            max_var = var;
            best_bin = t;
        }
    }

    // Contraste entre fundo e primeiro plano na faixa do relógio
    int bg_cnt = 0, fg_cnt = 0;
    float bg_sum = 0.0f, fg_sum = 0.0f;
    for (int t = 0; t < 256; t++) {
        if (t <= best_bin) {
            bg_cnt += hist[t];
            bg_sum += (float)t * (float)hist[t];
        } else {
            fg_cnt += hist[t];
            fg_sum += (float)t * (float)hist[t];
        }
    }
    float contrast = 0.0f;
    if (bg_cnt > 0 && fg_cnt > 0) {
        contrast = (fg_sum / (float)fg_cnt - bg_sum / (float)bg_cnt) / 255.0f;
    }

    float thresh = (float)best_bin / 255.0f;

    // Verifica cobertura especificamente na caixa do texto do relógio (y: 8%..32%, x: 25%..75%)
    int cy0 = (int)(0.08f * (float)h);
    int cy1 = (int)(0.32f * (float)h);
    int cx0 = (int)(0.25f * (float)w);
    int cx1 = (int)(0.75f * (float)w);
    int c_total = 0;
    int c_hist[256] = {0};

    for (int y = cy0; y < cy1; y++) {
        for (int x = cx0; x < cx1; x++) {
            float d = depth[(size_t)y * (size_t)w + (size_t)x];
            int b = (int)(d * 255.0f + 0.5f);
            if (b < 0) b = 0;
            if (b > 255) b = 255;
            c_hist[b]++;
            c_total++;
        }
    }

    if (c_total > 0) {
        int c_fg = 0;
        int tb = (int)(thresh * 255.0f + 0.5f);
        for (int b = tb + 1; b < 256; b++) c_fg += c_hist[b];
        float occ = (float)c_fg / (float)c_total;

        // Se o sujeito cobrir > 60% da caixa do relógio, eleva o limiar para manter legibilidade parcial
        if (occ > 0.60f) {
            int target_fg = (int)(0.45f * (float)c_total);
            int acc = 0;
            for (int b = 255; b >= 0; b--) {
                acc += c_hist[b];
                if (acc >= target_fg) {
                    thresh = (float)b / 255.0f;
                    occ = (float)acc / (float)c_total;
                    break;
                }
            }
        }

        *out_thresh = thresh;
        *out_occ_ratio = occ;
        *out_has_subject = (contrast >= 0.11f && occ >= 0.025f) ? 1 : 0;
    }
}

typedef struct {
    char magic[4];
    uint32_t width;
    uint32_t height;
    float auto_thresh;
    float occ_ratio;
    int32_t auto_has_subject;
    float sky_cut;
    float level_thresholds[101];
} QsdHeader;

static float clampf_unit(float v, float lo, float hi) {
    if (v < lo) return lo;
    if (v > hi) return hi;
    return v;
}

static int compute_refined_depth_u16(const uint8_t *out_rgb, int out_w, int out_h,
                                     const float *depth_norm, int dw, int dh,
                                     uint16_t **out_depth_u16) {
    size_t px_count = 0;
    if (__builtin_mul_overflow((size_t)out_w, (size_t)out_h, &px_count)) return -1;

    float *up_depth = malloc(px_count * sizeof(float));
    uint16_t *depth_u16 = malloc(px_count * sizeof(uint16_t));
    if (!up_depth || !depth_u16) {
        if (up_depth) free(up_depth);
        if (depth_u16) free(depth_u16);
        return -1;
    }

    float sx = (float)dw / (float)out_w;
    float sy = (float)dh / (float)out_h;

    for (int y = 0; y < out_h; y++) {
        float fy = ((float)y + 0.5f) * sy - 0.5f;
        for (int x = 0; x < out_w; x++) {
            float fx = ((float)x + 0.5f) * sx - 0.5f;
            up_depth[(size_t)y * (size_t)out_w + (size_t)x] = sample_bilinear_float(depth_norm, dw, dh, fx, fy);
        }
    }

    // Kernel bilateral cruzado esparso (alcance radius=3 para casar com ~2.75x de upsample)
    // com sigma_color mais fechado (14.0) para manter silhuetas nítidas entre montanhas e céu
    static const int offsets[5] = {-3, -1, 0, 1, 3};
    const float sigma_color = 14.0f;
    const float inv_2sc2 = 1.0f / (2.0f * sigma_color * sigma_color);

    float color_lut[4096];
    for (int i = 0; i < 4096; i++) {
        color_lut[i] = expf(-(float)i * inv_2sc2);
    }

    for (int y = 0; y < out_h; y++) {
        for (int x = 0; x < out_w; x++) {
            size_t idx = (size_t)y * (size_t)out_w + (size_t)x;
            float d_c = up_depth[idx];
            const uint8_t *c_px = out_rgb + idx * 3U;

            float wsum = 0.0f;
            float dsum = 0.0f;
            for (int oy = 0; oy < 5; oy++) {
                int ny = y + offsets[oy];
                if (ny < 0 || ny >= out_h) continue;
                for (int ox = 0; ox < 5; ox++) {
                    int nx = x + offsets[ox];
                    if (nx < 0 || nx >= out_w) continue;
                    size_t nidx = (size_t)ny * (size_t)out_w + (size_t)nx;
                    const uint8_t *n_px = out_rgb + nidx * 3U;
                    int dr = (int)c_px[0] - (int)n_px[0];
                    int dg = (int)c_px[1] - (int)n_px[1];
                    int db = (int)c_px[2] - (int)n_px[2];
                    int dist2 = dr * dr + dg * dg + db * db;
                    float w = (dist2 < 4096) ? color_lut[dist2] : 0.0f;
                    wsum += w;
                    dsum += w * up_depth[nidx];
                }
            }
            float d_refined = (wsum > 1e-6f) ? (dsum / wsum) : d_c;
            float d_clamped = clampf_unit(d_refined, 0.0f, 1.0f);
            int id = (int)(d_clamped * 65535.0f + 0.5f);
            if (id < 0) id = 0;
            if (id > 65535) id = 65535;
            depth_u16[idx] = (uint16_t)id;
        }
    }

    free(up_depth);
    *out_depth_u16 = depth_u16;
    return 0;
}

static float quantile_from_hist4096(const uint64_t hist[4096], uint64_t total, float q) {
    if (total == 0) return 0.5f;
    float cq = clampf_unit(q, 0.0f, 1.0f);
    uint64_t target = (uint64_t)((double)cq * (double)(total - 1));
    uint64_t acc = 0;
    for (int b = 0; b < 4096; b++) {
        acc += hist[b];
        if (acc > target) {
            return ((float)b + 0.5f) / 4095.0f;
        }
    }
    return 1.0f;
}

static float level_to_scene_quantile(int level) {
    // Mapeamento calibrado por camadas reais de profundidade:
    //   0%: 1.00 (acima de tudo)
    //  1..30%: objetos/árvores mais à frente e nítidos (quantil 0.96 -> 0.65)
    // 30..50%: árvores em segunda camada / médio-frontal (0.65 -> 0.45)
    // 50..80%: morros e montanhas intermediárias (0.45 -> 0.16)
    // 80..99%: montanhas muito ao fundo (0.16 -> 0.01)
    if (level <= 0) return 1.0f;
    if (level >= 100) return 0.0f;
    float l = (float)level;
    if (l <= 30.0f) {
        float t = l / 30.0f;
        return 0.97f * (1.0f - t) + 0.65f * t;
    }
    if (l <= 50.0f) {
        float t = (l - 30.0f) / 20.0f;
        return 0.65f * (1.0f - t) + 0.45f * t;
    }
    if (l <= 80.0f) {
        float t = (l - 50.0f) / 30.0f;
        return 0.45f * (1.0f - t) + 0.16f * t;
    }
    float t = (l - 80.0f) / 19.0f;
    if (t > 1.0f) t = 1.0f;
    return 0.16f * (1.0f - t) + 0.008f * t;
}

static void build_scene_layer_table(const uint16_t *depth_u16, int w, int h, QsdHeader *hdr) {
    if (!depth_u16 || !hdr || w <= 0 || h <= 0) return;

    // 1. Detecta piso do céu nos 38% superiores
    int sky_rows = (int)(0.38f * (float)h);
    if (sky_rows < 1) sky_rows = 1;
    uint64_t sky_hist[4096] = {0};
    uint64_t sky_total = 0;
    uint64_t near_zero = 0;

    for (int y = 0; y < sky_rows; y++) {
        const uint16_t *row = depth_u16 + (size_t)y * (size_t)w;
        for (int x = 0; x < w; x++) {
            int b = (int)(row[x] >> 4);
            sky_hist[b]++;
            sky_total++;
            if (b <= 65) near_zero++; // <= ~0.016
        }
    }

    float sky_cut = 0.013f;
    if (sky_total > 0 && ((double)near_zero / (double)sky_total) >= 0.12) {
        // Procura o vale entre o modo do céu (bin 0..20) e as montanhas distantes (bin 40..140)
        uint64_t min_cnt = UINT64_MAX;
        int valley_bin = 52; // ~0.0127
        for (int b = 28; b <= 90; b++) {
            uint64_t smoothed = sky_hist[b - 1] + sky_hist[b] + sky_hist[b + 1];
            if (smoothed < min_cnt) {
                min_cnt = smoothed;
                valley_bin = b;
            }
        }
        sky_cut = clampf_unit((float)valley_bin / 4095.0f, 0.010f, 0.022f);
    }

    int sky_bin_cut = (int)(sky_cut * 4095.0f + 0.5f);
    if (sky_bin_cut < 1) sky_bin_cut = 1;

    // 2. Constrói CDF apenas com pixels não-céu na faixa cênica superior/média (y < 56%),
    // ignorando lago/chão muito próximo no rodapé para não achatar camadas de árvores/montanhas
    int band_rows = (int)(0.56f * (float)h);
    if (band_rows < 1) band_rows = h;

    uint64_t scene_hist[4096] = {0};
    uint64_t nz_total = 0;

    for (int y = 0; y < band_rows; y++) {
        const uint16_t *row = depth_u16 + (size_t)y * (size_t)w;
        for (int x = 0; x < w; x++) {
            int b = (int)(row[x] >> 4);
            if (b > sky_bin_cut) {
                scene_hist[b]++;
                nz_total++;
            }
        }
    }

    // Se o céu ocupar quase toda a metade superior (>90%), amplia até 78% para capturar sujeitos baixos
    if (nz_total < (uint64_t)((double)w * (double)band_rows * 0.10)) {
        memset(scene_hist, 0, sizeof(scene_hist));
        nz_total = 0;
        int ext_rows = (int)(0.78f * (float)h);
        for (int y = 0; y < ext_rows; y++) {
            const uint16_t *row = depth_u16 + (size_t)y * (size_t)w;
            for (int x = 0; x < w; x++) {
                int b = (int)(row[x] >> 4);
                if (b > sky_bin_cut) {
                    scene_hist[b]++;
                    nz_total++;
                }
            }
        }
    }

    // Fallback final caso sky_cut tenha sido alto demais para uma montanha muito tênue
    if (nz_total < (uint64_t)((double)w * (double)h * 0.03)) {
        sky_cut = 0.005f;
        sky_bin_cut = (int)(sky_cut * 4095.0f + 0.5f);
        memset(scene_hist, 0, sizeof(scene_hist));
        nz_total = 0;
        for (int y = 0; y < band_rows; y++) {
            const uint16_t *row = depth_u16 + (size_t)y * (size_t)w;
            for (int x = 0; x < w; x++) {
                int b = (int)(row[x] >> 4);
                if (b > sky_bin_cut) {
                    scene_hist[b]++;
                    nz_total++;
                }
            }
        }
    }

    hdr->sky_cut = sky_cut;
    hdr->level_thresholds[0] = 1.05f;
    for (int lvl = 1; lvl <= 99; lvl++) {
        float q = level_to_scene_quantile(lvl);
        float th = quantile_from_hist4096(scene_hist, nz_total, q);
        if (th <= sky_cut + 0.002f) th = sky_cut + 0.002f;
        hdr->level_thresholds[lvl] = th;
    }
    hdr->level_thresholds[100] = sky_cut + 0.001f;

    // Refina Auto: se Otsu caiu muito fundo nas montanhas (> nível 70) mas há camadas frontais,
    // traz o Auto para ~nível 42 (atrás dos sujeitos/árvores frontais, na frente do fundo distante)
    if (hdr->auto_has_subject && hdr->auto_thresh < hdr->level_thresholds[70]) {
        hdr->auto_thresh = hdr->level_thresholds[42];
    }
}

static int write_qsd_cache(const char *qsd_path, const QsdHeader *hdr,
                           const uint16_t *depth_u16, const uint8_t *rgb) {
    if (!qsd_path || !hdr || !depth_u16 || !rgb || hdr->width == 0 || hdr->height == 0) return -1;
    char tmp_path[PATH_MAX] = {0};
    int pn = snprintf(tmp_path, sizeof(tmp_path), "%.3900s.tmp.%d", qsd_path, (int)getpid());
    if (pn <= 0 || (size_t)pn >= sizeof(tmp_path)) return -1;

    FILE *fp = fopen(tmp_path, "wb");
    if (!fp) return -1;

    size_t px = (size_t)hdr->width * (size_t)hdr->height;
    int ok = (fwrite(hdr, sizeof(*hdr), 1, fp) == 1 &&
              fwrite(depth_u16, sizeof(uint16_t), px, fp) == px &&
              fwrite(rgb, 1, px * 3U, fp) == px * 3U);
    fclose(fp);

    if (!ok || rename(tmp_path, qsd_path) != 0) {
        unlink(tmp_path);
        return -1;
    }
    return 0;
}

static int read_qsd_cache(const char *qsd_path, QsdHeader *out_hdr,
                          uint16_t **out_depth_u16, uint8_t **out_rgb) {
    if (!qsd_path || !out_hdr || !out_depth_u16 || !out_rgb) return -1;
    *out_depth_u16 = NULL;
    *out_rgb = NULL;

    FILE *fp = fopen(qsd_path, "rb");
    if (!fp) return -1;

    QsdHeader hdr;
    memset(&hdr, 0, sizeof(hdr));
    if (fread(&hdr, sizeof(hdr), 1, fp) != 1 ||
        memcmp(hdr.magic, "QSD2", 4) != 0 ||
        hdr.width == 0 || hdr.height == 0 ||
        hdr.width > 4096 || hdr.height > 4096) {
        fclose(fp);
        return -1;
    }

    size_t px = (size_t)hdr.width * (size_t)hdr.height;
    size_t depth_bytes = 0;
    size_t rgb_bytes = 0;
    if (__builtin_mul_overflow(px, sizeof(uint16_t), &depth_bytes) ||
        __builtin_mul_overflow(px, (size_t)3U, &rgb_bytes)) {
        fclose(fp);
        return -1;
    }

    uint16_t *depth_u16 = malloc(depth_bytes);
    uint8_t *rgb = malloc(rgb_bytes);
    if (!depth_u16 || !rgb) {
        if (depth_u16) free(depth_u16);
        if (rgb) free(rgb);
        fclose(fp);
        return -1;
    }

    if (fread(depth_u16, sizeof(uint16_t), px, fp) != px || fread(rgb, 1, rgb_bytes, fp) != rgb_bytes) {
        free(depth_u16);
        free(rgb);
        fclose(fp);
        return -1;
    }

    fclose(fp);
    *out_hdr = hdr;
    *out_depth_u16 = depth_u16;
    *out_rgb = rgb;
    return 0;
}

static float map_depth_level_to_threshold(int level, const QsdHeader *hdr) {
    if (!hdr) return 0.5f;
    if (level < 0) return hdr->auto_thresh;
    if (level <= 0) return 1.05f;
    if (level >= 100) return hdr->level_thresholds[100];
    return hdr->level_thresholds[level];
}

static void cleanup_old_level_pngs(const char *masks_dir, uint64_t hash, const char *keep_png) {
    DIR *d = opendir(masks_dir);
    if (!d) return;

    char prefix[32] = {0};
    snprintf(prefix, sizeof(prefix), "%016" PRIx64 "_d", hash);
    size_t plen = strlen(prefix);

    struct dirent *ent = NULL;
    while ((ent = readdir(d)) != NULL) {
        if (strncmp(ent->d_name, prefix, plen) != 0) continue;
        char full[PATH_MAX] = {0};
        snprintf(full, sizeof(full), "%.3800s/%.255s", masks_dir, ent->d_name);
        if (strcmp(full, keep_png) != 0) {
            unlink(full);
        }
    }
    closedir(d);
}

static int build_cutout_from_u16(const uint8_t *rgb, const uint16_t *depth_u16, int w, int h,
                                 float thresh, uint8_t **out_rgba, int *out_nonempty) {
    size_t px = (size_t)w * (size_t)h;
    size_t rgba_bytes = 0;
    if (__builtin_mul_overflow(px, (size_t)4U, &rgba_bytes)) return -1;

    uint8_t *rgba = malloc(rgba_bytes);
    if (!rgba) return -1;

    // Feather proporcional à profundidade da camada para evitar halo nas montanhas ao fundo
    float feather = clampf_unit(thresh * 0.11f, 0.0022f, 0.015f);
    int nonempty = 0;

    for (size_t i = 0; i < px; i++) {
        float d = (float)depth_u16[i] / 65535.0f;
        float alpha = smoothstepf(thresh - feather, thresh + feather, d);
        int ia = (int)(alpha * 255.0f + 0.5f);
        if (ia < 0) ia = 0;
        if (ia > 255) ia = 255;
        if (ia > 8) nonempty = 1;

        const uint8_t *src_px = rgb + i * 3U;
        uint8_t *dst = rgba + i * 4U;
        dst[0] = src_px[0];
        dst[1] = src_px[1];
        dst[2] = src_px[2];
        dst[3] = (uint8_t)ia;
    }

    *out_rgba = rgba;
    if (out_nonempty) *out_nonempty = nonempty;
    return 0;
}

static void escape_json_str(const char *s, char *out, size_t out_sz) {
    if (!out || out_sz == 0) return;
    size_t j = 0;
    if (!s) {
        out[0] = '\0';
        return;
    }
    for (size_t i = 0; s[i] != '\0' && j + 2 < out_sz; i++) {
        if (s[i] == '"' || s[i] == '\\') {
            if (j + 3 >= out_sz) break;
            out[j++] = '\\';
        }
        out[j++] = s[i];
    }
    out[j] = '\0';
}

static void print_json_file(const char *json_path) {
    FILE *fp = fopen(json_path, "r");
    if (!fp) return;
    char buf[1024];
    while (fgets(buf, sizeof(buf), fp) != NULL) {
        fputs(buf, stdout);
    }
    fclose(fp);
}

static int json_has_occ_grid(const char *json_path) {
    FILE *fp = fopen(json_path, "r");
    if (!fp) return 0;
    char buf[1024] = {0};
    size_t n = fread(buf, 1, sizeof(buf) - 1, fp);
    fclose(fp);
    if (n == 0) return 0;
    buf[n] = '\0';
    return strstr(buf, "\"occ_grid\"") != NULL;
}

static void compute_occ_grid_hex(const uint16_t *depth_u16, int w, int h,
                                 float thresh, int has_subject, char out_hex[145]) {
    static const char hex_chars[17] = "0123456789abcdef";
    memset(out_hex, '0', 144);
    out_hex[144] = '\0';
    if (!has_subject || !depth_u16 || w <= 0 || h <= 0) return;

    int step_x = (w >= 256) ? (w / 128) : 1;
    int step_y = (h >= 144) ? (h / 72) : 1;
    if (step_x < 1) step_x = 1;
    if (step_y < 1) step_y = 1;

    for (int gy = 0; gy < 9; gy++) {
        int y0 = (gy * h) / 9;
        int y1 = ((gy + 1) * h) / 9;
        for (int gx = 0; gx < 16; gx++) {
            int x0 = (gx * w) / 16;
            int x1 = ((gx + 1) * w) / 16;
            int cnt = 0;
            int occ = 0;
            for (int y = y0; y < y1; y += step_y) {
                const uint16_t *row = depth_u16 + (size_t)y * (size_t)w;
                for (int x = x0; x < x1; x += step_x) {
                    float d = (float)row[x] / 65535.0f;
                    if (d >= thresh) occ++;
                    cnt++;
                }
            }
            int v = 0;
            if (cnt > 0) {
                v = (int)(((float)occ / (float)cnt) * 15.0f + 0.5f);
                if (v < 0) v = 0;
                if (v > 15) v = 15;
            }
            out_hex[gy * 16 + gx] = hex_chars[v];
        }
    }
}

static int emit_mask_for_level(const char *real_img, const char *masks_dir, uint64_t hash,
                               int level, const QsdHeader *hdr,
                               const uint16_t *depth_u16, const uint8_t *rgb) {
    float thresh = map_depth_level_to_threshold(level, hdr);
    int has_subject = (level < 0) ? (hdr->auto_has_subject != 0) : (level > 0);

    char png_path[PATH_MAX] = {0};
    char json_path[PATH_MAX] = {0};
    if (level < 0) {
        snprintf(png_path, sizeof(png_path), "%.3800s/%016" PRIx64 ".png", masks_dir, hash);
        snprintf(json_path, sizeof(json_path), "%.3800s/%016" PRIx64 ".json", masks_dir, hash);
    } else {
        snprintf(png_path, sizeof(png_path), "%.3800s/%016" PRIx64 "_d%d.png", masks_dir, hash, level);
        snprintf(json_path, sizeof(json_path), "%.3800s/%016" PRIx64 "_d%d.json", masks_dir, hash, level);
    }

    if (has_subject) {
        uint8_t *out_rgba = NULL;
        int nonempty = 0;
        if (build_cutout_from_u16(rgb, depth_u16, (int)hdr->width, (int)hdr->height, thresh, &out_rgba, &nonempty) != 0) {
            return -1;
        }
        if (!nonempty) {
            has_subject = 0;
        } else if (write_rgba_png(png_path, out_rgba, (int)hdr->width, (int)hdr->height) != 0) {
            free(out_rgba);
            return -1;
        }
        free(out_rgba);
        cleanup_old_level_pngs(masks_dir, hash, has_subject ? png_path : "");
    } else {
        cleanup_old_level_pngs(masks_dir, hash, "");
    }

    char occ_grid[145] = {0};
    compute_occ_grid_hex(depth_u16, (int)hdr->width, (int)hdr->height, thresh, has_subject, occ_grid);

    char esc_src[PATH_MAX * 2] = {0};
    char esc_png[PATH_MAX * 2] = {0};
    escape_json_str(real_img, esc_src, sizeof(esc_src));
    escape_json_str(has_subject ? png_path : "", esc_png, sizeof(esc_png));

    FILE *jf = fopen(json_path, "w");
    if (jf) {
        fprintf(jf,
                "{\"status\":\"ok\",\"source\":\"%s\",\"mask\":\"%s\","
                "\"has_subject\":%s,\"occluded_ratio\":%.3f,\"threshold\":%.3f,"
                "\"level\":%d,\"width\":%u,\"height\":%u,\"occ_grid\":\"%s\"}\n",
                esc_src, esc_png, has_subject ? "true" : "false",
                hdr->occ_ratio, thresh, level, hdr->width, hdr->height, occ_grid);
        fclose(jf);
    }

    printf("{\"status\":\"ok\",\"source\":\"%s\",\"mask\":\"%s\","
           "\"has_subject\":%s,\"occluded_ratio\":%.3f,\"threshold\":%.3f,"
           "\"level\":%d,\"width\":%u,\"height\":%u,\"occ_grid\":\"%s\"}\n",
           esc_src, esc_png, has_subject ? "true" : "false",
           hdr->occ_ratio, thresh, level, hdr->width, hdr->height, occ_grid);
    return 0;
}

static int parse_depth_level(const char *arg) {
    if (!arg || arg[0] == '\0' || strcmp(arg, "auto") == 0) return -1;
    errno = 0;
    char *end = NULL;
    long v = strtol(arg, &end, 10);
    if (end == arg || errno == ERANGE) return -1;
    if (v < 0) return -1;
    if (v > 100) return 100;
    return (int)v;
}

static int cmd_ensure(const char *image_path, int level) {
    if (!image_path || image_path[0] == '\0') {
        printf("{\"status\":\"error\",\"error\":\"missing_path\"}\n");
        return 1;
    }

    char real_img[PATH_MAX] = {0};
    if (!realpath(image_path, real_img)) {
        printf("{\"status\":\"error\",\"error\":\"file_not_found\"}\n");
        return 1;
    }

    struct stat img_st;
    if (stat(real_img, &img_st) != 0) {
        printf("{\"status\":\"error\",\"error\":\"stat_failed\"}\n");
        return 1;
    }

    const char *masks_dir = qs_cpath("depth_masks");
    const char *models_dir = qs_cpath("models");
    if (ensure_dir_recursive(masks_dir) != 0 || ensure_dir_recursive(models_dir) != 0) {
        printf("{\"status\":\"error\",\"error\":\"cache_dir_failed\"}\n");
        return 1;
    }

    char key_buf[PATH_MAX + 64] = {0};
    snprintf(key_buf, sizeof(key_buf), "%s|%" PRId64 "|%" PRId64 "|v3",
             real_img, (int64_t)img_st.st_size, (int64_t)img_st.st_mtime);
    uint64_t hash = fnv1a_64_str(key_buf);

    char qsd_path[PATH_MAX] = {0};
    char json_path[PATH_MAX] = {0};
    char png_path[PATH_MAX] = {0};
    char model_path[PATH_MAX] = {0};
    snprintf(qsd_path, sizeof(qsd_path), "%.3800s/%016" PRIx64 ".qsd", masks_dir, hash);
    if (level < 0) {
        snprintf(json_path, sizeof(json_path), "%.3800s/%016" PRIx64 ".json", masks_dir, hash);
        snprintf(png_path, sizeof(png_path), "%.3800s/%016" PRIx64 ".png", masks_dir, hash);
    } else {
        snprintf(json_path, sizeof(json_path), "%.3800s/%016" PRIx64 "_d%d.json", masks_dir, hash, level);
        snprintf(png_path, sizeof(png_path), "%.3800s/%016" PRIx64 "_d%d.png", masks_dir, hash, level);
    }
    snprintf(model_path, sizeof(model_path), "%.3800s/%s", models_dir, MODEL_FILENAME);

    struct stat json_st;
    struct stat png_st;
    if (stat(json_path, &json_st) == 0 && json_st.st_size > 10 &&
        json_has_occ_grid(json_path) &&
        (level == 0 || stat(png_path, &png_st) == 0 || level < 0)) {
        print_json_file(json_path);
        return 0;
    }

    // Caminho rápido sem ONNX se o mapa .qsd já estiver em cache
    QsdHeader cached_hdr;
    uint16_t *cached_depth = NULL;
    uint8_t *cached_rgb = NULL;
    if (read_qsd_cache(qsd_path, &cached_hdr, &cached_depth, &cached_rgb) == 0) {
        int err = emit_mask_for_level(real_img, masks_dir, hash, level, &cached_hdr, cached_depth, cached_rgb);
        free(cached_depth);
        free(cached_rgb);
        if (err == 0) return 0;
    }

    if (download_model_if_missing(model_path) != 0) {
        printf("{\"status\":\"error\",\"error\":\"model_download_failed\"}\n");
        return 1;
    }

    RgbImage src = {0};
    uint8_t *in_rgb = NULL;
    uint8_t *out_rgb = NULL;
    uint16_t *depth_u16 = NULL;
    float *depth_raw = NULL;
    int rc = 1;

    if (decode_image_auto(real_img, &src) != 0) {
        printf("{\"status\":\"error\",\"error\":\"decode_failed\"}\n");
        goto cleanup;
    }

    // Dimensões múltiplas de 14 preservando proporção para Depth Anything V2
    int in_w = 0, in_h = 0;
    if (src.width >= src.height) {
        in_h = TARGET_SHORT_SIDE;
        in_w = (int)roundf((float)src.width * (float)in_h / (float)src.height / 14.0f) * 14;
    } else {
        in_w = TARGET_SHORT_SIDE;
        in_h = (int)roundf((float)src.height * (float)in_w / (float)src.width / 14.0f) * 14;
    }
    if (in_w < 224) in_w = 224;
    if (in_h < 224) in_h = 224;
    if (in_w > 784) in_w = 784;
    if (in_h > 784) in_h = 784;

    in_rgb = malloc((size_t)in_w * (size_t)in_h * 3U);
    if (!in_rgb) goto cleanup;
    resize_rgb_bilinear(&src, in_w, in_h, in_rgb);

    int dw = 0, dh = 0;
    if (run_depth_inference(model_path, in_rgb, in_w, in_h, &depth_raw, &dw, &dh) != 0) {
        printf("{\"status\":\"error\",\"error\":\"inference_failed\"}\n");
        goto cleanup;
    }

    size_t d_len = (size_t)dw * (size_t)dh;
    float min_d = depth_raw[0], max_d = depth_raw[0];
    for (size_t i = 1; i < d_len; i++) {
        if (depth_raw[i] < min_d) min_d = depth_raw[i];
        if (depth_raw[i] > max_d) max_d = depth_raw[i];
    }
    float span = max_d - min_d;
    if (span < 1e-5f) span = 1.0f;
    for (size_t i = 0; i < d_len; i++) {
        depth_raw[i] = (depth_raw[i] - min_d) / span;
    }

    float auto_thresh = 0.5f;
    int auto_has_subject = 0;
    float occ_ratio = 0.0f;
    analyze_clock_band_threshold(depth_raw, dw, dh, &auto_thresh, &auto_has_subject, &occ_ratio);

    int out_w = src.width;
    int out_h = src.height;
    if (out_w > MAX_OUT_W || out_h > MAX_OUT_H) {
        float scale_w = (float)MAX_OUT_W / (float)out_w;
        float scale_h = (float)MAX_OUT_H / (float)out_h;
        float scale = (scale_w < scale_h) ? scale_w : scale_h;
        out_w = (int)roundf((float)out_w * scale);
        out_h = (int)roundf((float)out_h * scale);
        if (out_w < 1) out_w = 1;
        if (out_h < 1) out_h = 1;
    }

    if (out_w == src.width && out_h == src.height) {
        out_rgb = src.rgb;
        src.rgb = NULL;
    } else {
        out_rgb = malloc((size_t)out_w * (size_t)out_h * 3U);
        if (!out_rgb) goto cleanup;
        resize_rgb_bilinear(&src, out_w, out_h, out_rgb);
    }

    if (compute_refined_depth_u16(out_rgb, out_w, out_h, depth_raw, dw, dh, &depth_u16) != 0) {
        printf("{\"status\":\"error\",\"error\":\"cutout_failed\"}\n");
        goto cleanup;
    }

    QsdHeader hdr;
    memset(&hdr, 0, sizeof(hdr));
    memcpy(hdr.magic, "QSD2", 4);
    hdr.width = (uint32_t)out_w;
    hdr.height = (uint32_t)out_h;
    hdr.auto_thresh = auto_thresh;
    hdr.occ_ratio = occ_ratio;
    hdr.auto_has_subject = (int32_t)auto_has_subject;
    build_scene_layer_table(depth_u16, out_w, out_h, &hdr);

    write_qsd_cache(qsd_path, &hdr, depth_u16, out_rgb);

    if (emit_mask_for_level(real_img, masks_dir, hash, level, &hdr, depth_u16, out_rgb) != 0) {
        printf("{\"status\":\"error\",\"error\":\"png_write_failed\"}\n");
        goto cleanup;
    }
    rc = 0;

cleanup:
    free_rgb_image(&src);
    if (in_rgb) free(in_rgb);
    if (out_rgb) free(out_rgb);
    if (depth_u16) free(depth_u16);
    if (depth_raw) free(depth_raw);
    return rc;
}

static int cmd_status(void) {
    char model_path[PATH_MAX] = {0};
    snprintf(model_path, sizeof(model_path), "%.3800s/%s", qs_cpath("models"), MODEL_FILENAME);
    struct stat st;
    int ready = (stat(model_path, &st) == 0 && st.st_size > 1000000);
    printf("{\"status\":\"ok\",\"model_ready\":%s}\n", ready ? "true" : "false");
    return 0;
}

int main(int argc, char **argv) {
    if (argc < 2) {
        printf("{\"status\":\"error\",\"error\":\"usage: qs-depth <ensure <path> [auto|0..100]|status|download-model>\"}\n");
        return 1;
    }
    if (strcmp(argv[1], "status") == 0) {
        return cmd_status();
    }
    if (strcmp(argv[1], "download-model") == 0) {
        char model_path[PATH_MAX] = {0};
        snprintf(model_path, sizeof(model_path), "%.3800s/%s", qs_cpath("models"), MODEL_FILENAME);
        if (download_model_if_missing(model_path) == 0) {
            printf("{\"status\":\"ok\",\"model_ready\":true}\n");
            return 0;
        }
        printf("{\"status\":\"error\",\"error\":\"download_failed\"}\n");
        return 1;
    }
    if (strcmp(argv[1], "ensure") == 0) {
        if (argc < 3) {
            printf("{\"status\":\"error\",\"error\":\"missing_path\"}\n");
            return 1;
        }
        int level = (argc >= 4) ? parse_depth_level(argv[3]) : -1;
        return cmd_ensure(argv[2], level);
    }
    printf("{\"status\":\"error\",\"error\":\"unknown_command\"}\n");
    return 1;
}
