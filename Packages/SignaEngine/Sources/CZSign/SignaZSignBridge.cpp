#include "SignaZSignBridge.h"
#include "bundle.h"
#include "common.h"
#include "log.h"
#include "openssl.h"

#include <cstdio>
#include <cstring>
#include <string>
#include <vector>

static void write_err(char *buf, size_t len, const char *msg) {
    if (!buf || len == 0) {
        return;
    }
    std::snprintf(buf, len, "%s", msg ? msg : "Unknown zsign error");
}

int signa_zsign_sign_folder(const SignaZSignOptions *options, char *err_buf, size_t err_buf_len) {
    return signa_zsign_sign_folder_cancellable(options, nullptr, nullptr, err_buf, err_buf_len);
}

int signa_zsign_sign_folder_cancellable(
    const SignaZSignOptions *options, SignaZSignCancelCallback cancel, void *context,
    char *err_buf, size_t err_buf_len
) {
    return signa_zsign_sign_folder_with_callbacks(
        options, cancel, context, nullptr, nullptr, err_buf, err_buf_len
    );
}

int signa_zsign_sign_folder_with_callbacks(
    const SignaZSignOptions *options, SignaZSignCancelCallback cancel, void *cancel_context,
    SignaZSignProgressCallback progress, void *progress_context, char *err_buf, size_t err_buf_len
) {
    if (!options || !options->app_folder_path || !options->p12_path || !options->mobileprovision_path) {
        write_err(err_buf, err_buf_len, "Missing required signing paths.");
        return -1;
    }

    try {
        ZBundle bundle(cancel, cancel_context, progress, progress_context);
        if (bundle.CheckCancelled()) return SIGNA_ZSIGN_CANCELLED;
        ZLog::SetLogLever(ZLog::E_ERROR);

        std::string p12Path(options->p12_path);
        std::string provPath(options->mobileprovision_path);
        std::string password(options->p12_password ? options->p12_password : "");
        std::string appFolder(options->app_folder_path);

        ZSignAsset asset;
        if (!asset.Init(
                "",
                p12Path,
                provPath,
                "",
                password,
                false, // bAdhoc
                false, // bSHA256Only
                false  // bSingleBinary
            )) {
            write_err(err_buf, err_buf_len, "Failed to initialize signing identity or provisioning profile.");
            return -2;
        }

        bundle.m_bEnableDocuments = options->enable_documents;
        bundle.m_bRemoveExtensions = options->remove_extensions;
        bundle.m_bRemoveWatchApp = options->remove_watch_app;
        bundle.m_bRemoveUISupportedDevices = options->remove_ui_supported_devices;
        if (options->icon_path && options->icon_path[0] != '\0') {
            bundle.m_strIconFile = options->icon_path;
        }
        if (options->min_os_version && options->min_os_version[0] != '\0') {
            bundle.m_strMinVersion = options->min_os_version;
        }

        std::vector<std::string> dylibs;
        if (options->dylib_paths && options->dylib_count > 0) {
            dylibs.reserve(options->dylib_count);
            for (size_t i = 0; i < options->dylib_count; i++) {
                if (options->dylib_paths[i] && options->dylib_paths[i][0] != '\0') {
                    dylibs.emplace_back(options->dylib_paths[i]);
                }
            }
        }
        std::vector<std::string> removeDylibs;
        if (options->remove_dylib_paths && options->remove_dylib_count > 0) {
            removeDylibs.reserve(options->remove_dylib_count);
            for (size_t i = 0; i < options->remove_dylib_count; i++) {
                if (options->remove_dylib_paths[i] && options->remove_dylib_paths[i][0] != '\0') {
                    removeDylibs.emplace_back(options->remove_dylib_paths[i]);
                }
            }
        }

        std::string bundleId = options->bundle_id ? options->bundle_id : "";
        std::string bundleVersion = options->bundle_version ? options->bundle_version : "";
        std::string displayName = options->display_name ? options->display_name : "";

        bool ok = bundle.SignFolder(
            &asset,
            appFolder,
            bundleId,
            bundleVersion,
            displayName,
            dylibs,
            removeDylibs,
            options->force_sign,
            options->weak_inject,
            false, // bEnableCache
            false  // bRemoveProvision (NEVER strip embedded.mobileprovision!)
        );
        if (bundle.CheckCancelled()) return SIGNA_ZSIGN_CANCELLED;
        if (!ok) {
            write_err(err_buf, err_buf_len, "zsign failed while signing the app bundle.");
            return -3;
        }
        return 0;
    } catch (const std::exception &ex) {
        write_err(err_buf, err_buf_len, ex.what());
        return -4;
    } catch (...) {
        write_err(err_buf, err_buf_len, "Unhandled C++ exception inside zsign.");
        return -5;
    }
}

const char *signa_zsign_wwdr_pem_for_generation(int generation) {
    switch (generation) {
    case 1: return ZSignAsset::s_szAppleDevCACert;
    case 2: return ZSignAsset::s_szAppleDevCACertG2;
    case 3: return ZSignAsset::s_szAppleDevCACertG3;
    case 4: return ZSignAsset::s_szAppleDevCACertG4;
    case 5: return ZSignAsset::s_szAppleDevCACertG5;
    case 6: return ZSignAsset::s_szAppleDevCACertG6;
    case 7: return ZSignAsset::s_szAppleDevCACertG7;
    case 8: return ZSignAsset::s_szAppleDevCACertG8;
    default: return nullptr;
    }
}
