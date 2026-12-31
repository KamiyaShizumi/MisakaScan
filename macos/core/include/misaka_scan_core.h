#ifndef MISAKA_SCAN_CORE_H
#define MISAKA_SCAN_CORE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef enum MisakaStatus {
    MISAKA_STATUS_OK = 0,
    MISAKA_STATUS_INVALID_ARG = 1,
    MISAKA_STATUS_IO_ERROR = 2,
    MISAKA_STATUS_ALREADY_EXISTS = 3,
    MISAKA_STATUS_NOT_FOUND = 4,
    MISAKA_STATUS_CANCELLED = 5,
    MISAKA_STATUS_INVALID_FIRMWARE = 6,
    MISAKA_STATUS_INTERNAL_ERROR = 7
} MisakaStatus;

typedef struct MisakaFlowerInfo {
    uint32_t index;
    uint32_t next_index;
    char *slug;
    char *name_zh;
    char *name_en;
} MisakaFlowerInfo;

typedef struct MisakaPoint2 {
    double x;
    double y;
} MisakaPoint2;

typedef struct MisakaDetectedQuad {
    MisakaPoint2 corners[4];
    double angle_deg;
    double fill_ratio;
    double border_contrast;
    int is_axis_aligned;
    int found;
} MisakaDetectedQuad;

typedef struct MisakaFirmwareSummary {
    size_t total_len;
    size_t payload_len;
    int magic_ok;
    int matches_known_v550_hash;
    uint8_t computed_checksum;
    uint8_t embedded_last_byte;
    int checksum_matches_file;
    char *sha256_hex;
} MisakaFirmwareSummary;

typedef struct MisakaV550BootStatus {
    uint8_t raw_0;
    uint8_t raw_1;
    int firmware_loaded;
    int busy;
    int fatal_error;
    int cancel_or_cover;
    int mode_flag_08;
    int option_attached;
    uint8_t option_unit_code;
} MisakaV550BootStatus;

typedef struct MisakaBandInfo {
    uint32_t y_start;
    uint32_t rows;
    size_t byte_len;
    int finished;
} MisakaBandInfo;

typedef struct MisakaTileRect {
    uint32_t index;
    uint32_t row;
    uint32_t col;
    double x;
    double y;
    double width;
    double height;
    uint32_t capture_dpi;
} MisakaTileRect;

typedef struct MisakaPngWriter MisakaPngWriter;
typedef struct MisakaTiffWriter MisakaTiffWriter;
typedef struct MisakaBmpWriter MisakaBmpWriter;
typedef struct MisakaVirtualScanner MisakaVirtualScanner;

char *misaka_core_version(void);
void misaka_string_free(char *ptr);
void misaka_bytes_free(uint8_t *ptr, size_t len);

uint32_t misaka_flower_count(void);
MisakaStatus misaka_flower_advance(uint32_t stored_index, MisakaFlowerInfo *out_info);
void misaka_flower_info_free(MisakaFlowerInfo *info);

int misaka_normalize_legacy_format(const char *code);
int misaka_sanitize_reflective_source(int raw_source_code);
uint16_t misaka_sanitize_tiff_compression(uint16_t raw_tag);

MisakaStatus misaka_build_rtc_sync_payload(int64_t unix_seconds, uint8_t *out_buf);
MisakaStatus misaka_v550_decode_boot_status(uint8_t s0, uint8_t s1, MisakaV550BootStatus *out_status);
MisakaStatus misaka_v550_decode_ext_fault_65(uint8_t raw, int *out_is_fatal);
MisakaStatus misaka_v550_extract_identity_ascii(const uint8_t *raw_28, size_t len, char **out_ascii);
MisakaStatus misaka_verify_byo_firmware(const uint8_t *data, size_t len, MisakaFirmwareSummary *out_summary);
void misaka_firmware_summary_free(MisakaFirmwareSummary *summary);

MisakaStatus misaka_detect_document_rgb8(const uint8_t *rgb, uint32_t width, uint32_t height, MisakaDetectedQuad *out_quad);
MisakaStatus misaka_expand_border_mm(
    const MisakaPoint2 *corners,
    double img_w,
    double img_h,
    double dpi_x,
    double dpi_y,
    double margin_mm,
    MisakaPoint2 *out_corners,
    double *out_actual_mm
);
MisakaStatus misaka_deskew_quad_rgb8(
    const uint8_t *rgb,
    uint32_t width,
    uint32_t height,
    const MisakaPoint2 *corners,
    uint8_t **out_rgb,
    uint32_t *out_width,
    uint32_t *out_height,
    size_t *out_len
);

MisakaStatus misaka_png_writer_create(
    const char *path,
    uint32_t width,
    uint32_t height,
    double dpi_x,
    double dpi_y,
    int format_code,
    int invert_gray1,
    int input_little_endian,
    const uint8_t *icc_data,
    size_t icc_len,
    int overwrite,
    MisakaPngWriter **out_writer
);
MisakaStatus misaka_png_writer_write_row(MisakaPngWriter *writer, const uint8_t *row, size_t len);
MisakaStatus misaka_png_writer_finish(MisakaPngWriter *writer);
void misaka_png_writer_cancel(MisakaPngWriter *writer);

MisakaStatus misaka_tiff_writer_create(
    const char *path,
    uint32_t width,
    uint32_t height,
    double dpi_x,
    double dpi_y,
    uint16_t bits_per_sample,
    uint16_t samples_per_pixel,
    uint16_t compression_tag,
    int force_bigtiff,
    const uint8_t *icc_data,
    size_t icc_len,
    int overwrite,
    MisakaTiffWriter **out_writer
);
MisakaStatus misaka_tiff_writer_write_row(MisakaTiffWriter *writer, const uint8_t *row, size_t len);
MisakaStatus misaka_tiff_writer_finish(MisakaTiffWriter *writer, char **out_pixel_sha256);
void misaka_tiff_writer_cancel(MisakaTiffWriter *writer);

MisakaStatus misaka_bmp_writer_create(
    const char *path,
    uint32_t width,
    uint32_t height,
    double dpi_x,
    double dpi_y,
    int format_code,
    int invert_gray1,
    int overwrite,
    MisakaBmpWriter **out_writer
);
MisakaStatus misaka_bmp_writer_write_row(MisakaBmpWriter *writer, const uint8_t *row, size_t len);
MisakaStatus misaka_bmp_writer_finish(MisakaBmpWriter *writer);
void misaka_bmp_writer_cancel(MisakaBmpWriter *writer);

MisakaStatus misaka_virtual_scanner_create(
    uint32_t width,
    uint32_t height,
    uint32_t dpi,
    uint32_t band_rows,
    int format_code,
    MisakaVirtualScanner **out_scanner
);
MisakaStatus misaka_virtual_scanner_next_band(
    MisakaVirtualScanner *scanner,
    uint8_t *out_buf,
    size_t buf_cap,
    MisakaBandInfo *out_info
);
void misaka_virtual_scanner_cancel(MisakaVirtualScanner *scanner);
void misaka_virtual_scanner_free(MisakaVirtualScanner *scanner);

MisakaStatus misaka_sha256_file(const char *path, char **out_hex);
MisakaStatus misaka_plan_tiles(
    double x,
    double y,
    double width,
    double height,
    uint32_t dpi,
    double overlap_inches,
    uint64_t max_tile_pixels,
    MisakaTileRect *out_tiles,
    size_t max_tiles,
    size_t *out_count
);

#ifdef __cplusplus
}
#endif

#endif /* MISAKA_SCAN_CORE_H */
