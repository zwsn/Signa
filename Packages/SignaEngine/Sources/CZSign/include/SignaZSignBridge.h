#ifndef SIGNA_ZSIGN_BRIDGE_H
#define SIGNA_ZSIGN_BRIDGE_H

#include <stdbool.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    const char *app_folder_path;
    const char *p12_path;
    const char *p12_password;
    const char *mobileprovision_path;
    const char *bundle_id;
    const char *display_name;
    const char *bundle_version;
    const char *icon_path;
    const char *const *dylib_paths;
    size_t dylib_count;
    const char *const *remove_dylib_paths;
    size_t remove_dylib_count;
    bool weak_inject;
    bool remove_extensions;
    bool remove_watch_app;
    bool remove_ui_supported_devices;
    bool enable_documents;
    bool force_sign;
    const char *min_os_version;
} SignaZSignOptions;

/// Signs an extracted app folder (containing `Payload/*.app` or direct `.app`) using MIT zsign + OpenSSL.
/// Returns 0 on success, non-zero on failure (diagnostic copied into err_buf).
int signa_zsign_sign_folder(const SignaZSignOptions *options, char *err_buf, size_t err_buf_len);

/// Only use on disposable workspaces. The callback is polled synchronously at
/// safe boundaries; a nonzero return stops the operation, not a running primitive.
typedef int (*SignaZSignCancelCallback)(void *context);
enum { SIGNA_ZSIGN_CANCELLED = -6 };
int signa_zsign_sign_folder_cancellable(
    const SignaZSignOptions *options, SignaZSignCancelCallback cancel, void *context,
    char *err_buf, size_t err_buf_len
);

/// Both callbacks are synchronous on the calling thread. Their contexts are
/// borrowed only for this call. Progress runs from 0 to 1 on successful signing.
typedef void (*SignaZSignProgressCallback)(double fraction, void *context);
int signa_zsign_sign_folder_with_callbacks(
    const SignaZSignOptions *options, SignaZSignCancelCallback cancel, void *cancel_context,
    SignaZSignProgressCallback progress, void *progress_context, char *err_buf, size_t err_buf_len
);

/// Returns embedded Apple WWDR intermediate PEM string for generation 1..8, or NULL.
const char *signa_zsign_wwdr_pem_for_generation(int generation);

#ifdef __cplusplus
}
#endif

#endif /* SIGNA_ZSIGN_BRIDGE_H */
