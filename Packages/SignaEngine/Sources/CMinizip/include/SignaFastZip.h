#ifndef SIGNA_FAST_ZIP_H
#define SIGNA_FAST_ZIP_H

#include <stddef.h>
#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Invoked synchronously at each progress interval and at the last entry.
/// Return nonzero to stop after the current entry. The context is never retained.
typedef int (*SignaZipProgressCallback)(uint64_t processed_entries, uint64_t total_entries, void *context);

/// High-throughput ZIP extractor preserving Unix symlinks and executable permissions while blocking ZIP-slip paths.
/// Signing workspaces can request owner read/write permissions while the file is still open.
/// Returns 0 on success, non-zero on error (with diagnostic written to err_buf).
int signa_fast_unzip(
    const char *zip_path,
    const char *dest_dir,
    bool writable_for_signing,
    uint64_t progress_interval,
    SignaZipProgressCallback progress_cb,
    void *context,
    char *err_buf,
    size_t err_buf_len
);

/// High-throughput ZIP archiver preserving Unix symlinks and mode bits.
/// compression_level == 0 writes true ZIP Store (method 0, zero CPU deflate) for instant local OTA installs.
/// compression_level 1..9 writes Z_DEFLATED.
/// Returns 0 on success, non-zero on error (with diagnostic written to err_buf).
int signa_fast_zip(
    const char *source_dir,
    const char *output_zip_path,
    int compression_level,
    uint64_t progress_interval,
    SignaZipProgressCallback progress_cb,
    void *context,
    char *err_buf,
    size_t err_buf_len
);

#ifdef __cplusplus
}
#endif

#endif /* SIGNA_FAST_ZIP_H */
