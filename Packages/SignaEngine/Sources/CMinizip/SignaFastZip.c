#include "SignaFastZip.h"
#include "unzip.h"
#include "zip.h"

#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#define SIGNA_ZIP_BUFFER_SIZE (256 * 1024)
#define SIGNA_MAX_SYMLINK_LEN 4096
#define SIGNA_POLL_BYTES (1024 * 1024)
#define SIGNA_POLL_ENTRIES 64

typedef struct {
    SignaZipCancelCallback check;
    void *context;
    size_t bytes;
} Cancellation;

static bool cancelled_at_entry(Cancellation *cancel, uint64_t count) {
    return cancel->check && count % SIGNA_POLL_ENTRIES == 0 && cancel->check(cancel->context);
}

// Carry the budget across files. Progress remains tied to completed entries only.
static bool cancelled_after_bytes(Cancellation *cancel, size_t count) {
    if (!cancel->check || (cancel->bytes += count) < SIGNA_POLL_BYTES) return false;
    cancel->bytes -= SIGNA_POLL_BYTES;
    return cancel->check(cancel->context);
}

static void set_error(char *buf, size_t len, const char *fmt, ...) {
    if (!buf || len == 0) {
        return;
    }
    va_list args;
    va_start(args, fmt);
    vsnprintf(buf, len, fmt, args);
    va_end(args);
}

static bool has_unsafe_component(const char *path) {
    if (!path || path[0] == '\0') {
        return true;
    }
    if (path[0] == '/' || path[0] == '\\') {
        return true;
    }
    const char *p = path;
    while (*p != '\0') {
        if (*p == '\\') {
            return true;
        }
        const char *slash = strchr(p, '/');
        size_t seg_len = slash ? (size_t)(slash - p) : strlen(p);
        if (seg_len == 2 && p[0] == '.' && p[1] == '.') {
            return true;
        }
        if (!slash) {
            break;
        }
        p = slash + 1;
    }
    return false;
}

static bool is_macos_metadata(const char *path) {
    return strncmp(path, "__MACOSX/", 9) == 0 || strcmp(path, "__MACOSX") == 0;
}

static bool is_safe_symlink_target(const char *entry_rel_path, const char *target) {
    if (!target || target[0] == '\0' || target[0] == '/') {
        return false;
    }
    // Compute virtual normalized depth inside dest_dir to ensure symlink never escapes root.
    int depth = 0;
    const char *p = entry_rel_path;
    while (*p != '\0') {
        const char *slash = strchr(p, '/');
        if (!slash) {
            break; // stop before filename itself
        }
        size_t seg_len = (size_t)(slash - p);
        if (seg_len > 0 && !(seg_len == 1 && p[0] == '.')) {
            if (seg_len == 2 && p[0] == '.' && p[1] == '.') {
                depth--;
            } else {
                depth++;
            }
        }
        p = slash + 1;
    }

    p = target;
    while (*p != '\0') {
        const char *slash = strchr(p, '/');
        size_t seg_len = slash ? (size_t)(slash - p) : strlen(p);
        if (seg_len == 2 && p[0] == '.' && p[1] == '.') {
            depth--;
            if (depth < 0) {
                return false;
            }
        } else if (seg_len > 0 && !(seg_len == 1 && p[0] == '.')) {
            depth++;
        }
        if (!slash) {
            break;
        }
        p = slash + 1;
    }
    return true;
}

static int mkdir_p(const char *path, mode_t mode) {
    char tmp[PATH_MAX];
    size_t len = strlen(path);
    if (len == 0 || len >= sizeof(tmp)) {
        return -1;
    }
    // Most entries share a parent that already exists. Only walk its ancestors
    // when creating the directory directly failed because a parent is missing.
    if (mkdir(path, mode) == 0 || errno == EEXIST) {
        return 0;
    }
    if (errno != ENOENT) {
        return -1;
    }
    memcpy(tmp, path, len + 1);
    while (len > 1 && tmp[len - 1] == '/') {
        tmp[--len] = '\0';
    }
    for (char *p = tmp + 1; *p; p++) {
        if (*p == '/') {
            *p = '\0';
            if (mkdir(tmp, mode) != 0 && errno != EEXIST) {
                return -1;
            }
            *p = '/';
        }
    }
    if (mkdir(tmp, mode) != 0 && errno != EEXIST) {
        return -1;
    }
    return 0;
}

static int ensure_parent_dir(const char *full_path) {
    char parent[PATH_MAX];
    size_t len = strlen(full_path);
    if (len == 0 || len >= sizeof(parent)) {
        return -1;
    }
    memcpy(parent, full_path, len + 1);
    char *slash = strrchr(parent, '/');
    if (!slash || slash == parent) {
        return 0;
    }
    *slash = '\0';
    return mkdir_p(parent, 0755);
}

int signa_fast_unzip(
    const char *zip_path,
    const char *dest_dir,
    bool writable_for_signing,
    uint64_t progress_interval,
    SignaZipProgressCallback progress_cb,
    void *context,
    char *err_buf,
    size_t err_buf_len
) {
    return signa_fast_unzip_cancellable(zip_path, dest_dir, writable_for_signing, progress_interval,
                                        progress_cb, context, NULL, NULL, err_buf, err_buf_len);
}

int signa_fast_unzip_cancellable(
    const char *zip_path, const char *dest_dir, bool writable_for_signing,
    uint64_t progress_interval, SignaZipProgressCallback progress_cb, void *context,
    SignaZipCancelCallback cancel_cb, void *cancel_context, char *err_buf, size_t err_buf_len
) {
    Cancellation cancel = {cancel_cb, cancel_context, 0};
    if (!zip_path || !dest_dir) {
        set_error(err_buf, err_buf_len, "Invalid unzip arguments");
        return -1;
    }
    if (mkdir_p(dest_dir, 0755) != 0) {
        set_error(err_buf, err_buf_len, "Failed to create destination directory: %s", strerror(errno));
        return -1;
    }

    unzFile uf = unzOpen64(zip_path);
    if (!uf) {
        set_error(err_buf, err_buf_len, "Failed to open ZIP archive: %s", zip_path);
        return -1;
    }

    unz_global_info64 gi;
    if (unzGetGlobalInfo64(uf, &gi) != UNZ_OK) {
        unzClose(uf);
        set_error(err_buf, err_buf_len, "Failed to read ZIP global info");
        return -1;
    }

    uint8_t *io_buf = (uint8_t *)malloc(SIGNA_ZIP_BUFFER_SIZE);
    if (!io_buf) {
        unzClose(uf);
        set_error(err_buf, err_buf_len, "Out of memory allocating unzip buffer");
        return -1;
    }

    int rc = 0;
    uint64_t total = (uint64_t)gi.number_entry;
    if (total > 0 && unzGoToFirstFile(uf) != UNZ_OK) {
        set_error(err_buf, err_buf_len, "Failed to read first ZIP entry");
        rc = -1;
    } else {
        for (uint64_t i = 0; i < total; i++) {
            if (cancelled_at_entry(&cancel, i + 1)) {
                rc = SIGNA_ZIP_CANCELLED;
                break;
            }
            unz_file_info64 fi;
            char entry_name[PATH_MAX];
            if (unzGetCurrentFileInfo64(uf, &fi, entry_name, sizeof(entry_name) - 1, NULL, 0, NULL, 0) != UNZ_OK) {
                set_error(err_buf, err_buf_len, "Failed to read ZIP entry metadata");
                rc = -1;
                break;
            }
            entry_name[sizeof(entry_name) - 1] = '\0';

            if (!is_macos_metadata(entry_name)) {
                if (has_unsafe_component(entry_name)) {
                    set_error(err_buf, err_buf_len, "Blocked unsafe ZIP path: %s", entry_name);
                    rc = -1;
                    break;
                }

                char out_path[PATH_MAX];
                int written = snprintf(out_path, sizeof(out_path), "%s/%s", dest_dir, entry_name);
                if (written < 0 || (size_t)written >= sizeof(out_path)) {
                    set_error(err_buf, err_buf_len, "Entry path too long: %s", entry_name);
                    rc = -1;
                    break;
                }

                size_t name_len = strlen(entry_name);
                uint32_t unix_mode = (uint32_t)(fi.external_fa >> 16);
                bool is_dir = (name_len > 0 && entry_name[name_len - 1] == '/')
                    || ((unix_mode & S_IFMT) == S_IFDIR);
                bool is_symlink = ((unix_mode & S_IFMT) == S_IFLNK);

                if (is_dir) {
                    if (mkdir_p(out_path, 0755) != 0) {
                        set_error(err_buf, err_buf_len, "Failed to create directory %s: %s", entry_name, strerror(errno));
                        rc = -1;
                        break;
                    }
                } else if (is_symlink) {
                    if (ensure_parent_dir(out_path) != 0) {
                        set_error(err_buf, err_buf_len, "Failed to create parent directory for symlink %s", entry_name);
                        rc = -1;
                        break;
                    }
                    if (unzOpenCurrentFile(uf) != UNZ_OK) {
                        set_error(err_buf, err_buf_len, "Failed to open symlink entry %s", entry_name);
                        rc = -1;
                        break;
                    }
                    char target[SIGNA_MAX_SYMLINK_LEN];
                    int bytes_read = unzReadCurrentFile(uf, target, sizeof(target) - 1);
                    int close_rc = unzCloseCurrentFile(uf);
                    if (bytes_read <= 0 || (uint64_t)bytes_read != fi.uncompressed_size || close_rc != UNZ_OK) {
                        set_error(err_buf, err_buf_len, "Failed to read symlink target for %s", entry_name);
                        rc = -1;
                        break;
                    }
                    target[bytes_read] = '\0';
                    if (!is_safe_symlink_target(entry_name, target)) {
                        set_error(err_buf, err_buf_len, "Blocked unsafe symlink target %s -> %s", entry_name, target);
                        rc = -1;
                        break;
                    }
                    unlink(out_path);
                    if (symlink(target, out_path) != 0) {
                        set_error(err_buf, err_buf_len, "Failed to create symlink %s: %s", entry_name, strerror(errno));
                        rc = -1;
                        break;
                    }
                } else {
                    if (ensure_parent_dir(out_path) != 0) {
                        set_error(err_buf, err_buf_len, "Failed to create parent directory for %s", entry_name);
                        rc = -1;
                        break;
                    }
                    if (unzOpenCurrentFile(uf) != UNZ_OK) {
                        set_error(err_buf, err_buf_len, "Failed to open ZIP entry %s", entry_name);
                        rc = -1;
                        break;
                    }
                    FILE *fp = fopen(out_path, "wb");
                    if (!fp) {
                        unzCloseCurrentFile(uf);
                        set_error(err_buf, err_buf_len, "Failed to create file %s: %s", entry_name, strerror(errno));
                        rc = -1;
                        break;
                    }
                    int nread;
                    while ((nread = unzReadCurrentFile(uf, io_buf, SIGNA_ZIP_BUFFER_SIZE)) > 0) {
                        if (fwrite(io_buf, 1, (size_t)nread, fp) != (size_t)nread) {
                            set_error(err_buf, err_buf_len, "Write failed for %s: %s", entry_name, strerror(errno));
                            rc = -1;
                            break;
                        }
                        if (cancelled_after_bytes(&cancel, (size_t)nread)) {
                            rc = SIGNA_ZIP_CANCELLED;
                            break;
                        }
                    }
                    // Restore the mode on the open descriptor. Directories are created
                    // as 0755; neither they nor links need a second permissions walk.
                    mode_t perm = (mode_t)(unix_mode & 0777);
                    if (perm != 0 && rc == 0) {
                        if (writable_for_signing) perm |= S_IRUSR | S_IWUSR;
                        if (fchmod(fileno(fp), perm) != 0) {
                            set_error(err_buf, err_buf_len, "Cannot set file permissions for %s: %s", entry_name, strerror(errno));
                            rc = -1;
                        }
                    }
                    // Buffered writes may succeed even when the final flush runs out of space.
                    if (fclose(fp) != 0 && rc == 0) {
                        set_error(err_buf, err_buf_len, "Failed to flush extracted file %s: %s", entry_name, strerror(errno));
                        rc = -1;
                    }
                    int close_rc = unzCloseCurrentFile(uf);
                    if (rc != 0 || nread < 0 || close_rc != UNZ_OK) {
                        if (rc == SIGNA_ZIP_CANCELLED) unlink(out_path);
                        if (rc == 0) {
                            set_error(err_buf, err_buf_len, "Failed to extract entry %s", entry_name);
                            rc = -1;
                        }
                        break;
                    }
                }
            }

            if (progress_cb && (i + 1 == total || progress_interval <= 1 || (i + 1) % progress_interval == 0)
                && progress_cb(i + 1, total, context)) {
                rc = SIGNA_ZIP_CANCELLED;
                break;
            }
            if (i + 1 < total && unzGoToNextFile(uf) != UNZ_OK) {
                set_error(err_buf, err_buf_len, "Failed advancing to next ZIP entry");
                rc = -1;
                break;
            }
        }
    }

    free(io_buf);
    unzClose(uf);
    return rc;
}

static void fill_zip_fileinfo(const struct stat *st, zip_fileinfo *zi) {
    memset(zi, 0, sizeof(*zi));
    struct tm tm_buf;
    if (localtime_r(&st->st_mtime, &tm_buf)) {
        zi->tmz_date.tm_sec = tm_buf.tm_sec;
        zi->tmz_date.tm_min = tm_buf.tm_min;
        zi->tmz_date.tm_hour = tm_buf.tm_hour;
        zi->tmz_date.tm_mday = tm_buf.tm_mday;
        zi->tmz_date.tm_mon = tm_buf.tm_mon;
        zi->tmz_date.tm_year = tm_buf.tm_year + 1900;
    }
    zi->external_fa = ((uint32_t)st->st_mode) << 16;
}

typedef struct {
    char **items;
    size_t count;
    size_t capacity;
} PathList;

static int path_list_push(PathList *list, const char *rel_path) {
    if (list->count == list->capacity) {
        size_t new_cap = list->capacity == 0 ? 64 : list->capacity * 2;
        char **next = (char **)realloc(list->items, new_cap * sizeof(char *));
        if (!next) {
            return -1;
        }
        list->items = next;
        list->capacity = new_cap;
    }
    size_t len = strlen(rel_path);
    char *copy = (char *)malloc(len + 1);
    if (!copy) {
        return -1;
    }
    memcpy(copy, rel_path, len + 1);
    list->items[list->count++] = copy;
    return 0;
}

static void path_list_free(PathList *list) {
    for (size_t i = 0; i < list->count; i++) {
        free(list->items[i]);
    }
    free(list->items);
    list->items = NULL;
    list->count = 0;
    list->capacity = 0;
}

static int collect_entries(const char *root_dir, const char *rel_dir, PathList *list, Cancellation *cancel) {
    const size_t root_len = strlen(root_dir);
    char full_dir[PATH_MAX];
    int n = (rel_dir[0] == '\0')
        ? snprintf(full_dir, sizeof(full_dir), "%s", root_dir)
        : snprintf(full_dir, sizeof(full_dir), "%s/%s", root_dir, rel_dir);
    if (n < 0 || (size_t)n >= sizeof(full_dir)) {
        return -1;
    }

    DIR *dir = opendir(full_dir);
    if (!dir) {
        return -1;
    }

    int rc = 0;
    for (;;) {
        errno = 0;
        struct dirent *ent = readdir(dir);
        if (!ent) {
            if (errno != 0) rc = -1;
            break;
        }
        if (strcmp(ent->d_name, ".") == 0 || strcmp(ent->d_name, "..") == 0) {
            continue;
        }
        if (cancelled_at_entry(cancel, list->count + 1)) {
            rc = SIGNA_ZIP_CANCELLED;
            break;
        }
        char rel_path[PATH_MAX];
        n = (rel_dir[0] == '\0')
            ? snprintf(rel_path, sizeof(rel_path), "%s", ent->d_name)
            : snprintf(rel_path, sizeof(rel_path), "%s/%s", rel_dir, ent->d_name);
        // Also bound the absolute path the writer will construct later.
        if (n < 0 || root_len + 1 + (size_t)n >= PATH_MAX) {
            rc = -1;
            break;
        }

        // APFS normally supplies the type in readdir. The ZIP writer still stats
        // each entry once for the exact metadata when it opens the archive.
        unsigned char type = ent->d_type;
        if (type == DT_UNKNOWN) {
            struct stat st;
            if (fstatat(dirfd(dir), ent->d_name, &st, AT_SYMLINK_NOFOLLOW) != 0) {
                rc = -1;
                break;
            }
            type = IFTODT(st.st_mode);
        }

        if (type == DT_DIR) {
            rel_path[n] = '/';
            rel_path[n + 1] = '\0';
            rc = path_list_push(list, rel_path);
            rel_path[n] = '\0';
            if (rc == 0) rc = collect_entries(root_dir, rel_path, list, cancel);
            if (rc != 0) break;
        } else if (type == DT_LNK || type == DT_REG) {
            if (path_list_push(list, rel_path) != 0) {
                rc = -1;
                break;
            }
        }
    }

    closedir(dir);
    return rc;
}

int signa_fast_zip(
    const char *source_dir,
    const char *output_zip_path,
    int compression_level,
    uint64_t progress_interval,
    SignaZipProgressCallback progress_cb,
    void *context,
    char *err_buf,
    size_t err_buf_len
) {
    return signa_fast_zip_cancellable(source_dir, output_zip_path, compression_level, progress_interval,
                                      progress_cb, context, NULL, NULL, err_buf, err_buf_len);
}

int signa_fast_zip_cancellable(
    const char *source_dir, const char *output_zip_path, int compression_level,
    uint64_t progress_interval, SignaZipProgressCallback progress_cb, void *context,
    SignaZipCancelCallback cancel_cb, void *cancel_context, char *err_buf, size_t err_buf_len
) {
    Cancellation cancel = {cancel_cb, cancel_context, 0};
    if (!source_dir || !output_zip_path) {
        set_error(err_buf, err_buf_len, "Invalid zip arguments");
        return -1;
    }
    if (compression_level < 0 || compression_level > 9) {
        set_error(err_buf, err_buf_len, "Invalid compression level: %d", compression_level);
        return -1;
    }

    PathList list = {0};
    int rc = collect_entries(source_dir, "", &list, &cancel);
    if (rc != 0) {
        path_list_free(&list);
        if (rc == SIGNA_ZIP_CANCELLED) return rc;
        set_error(err_buf, err_buf_len, "Failed to enumerate directory: %s", source_dir);
        return -1;
    }

    zipFile zf = zipOpen64(output_zip_path, 0);
    if (!zf) {
        path_list_free(&list);
        set_error(err_buf, err_buf_len, "Failed to create output ZIP: %s", output_zip_path);
        return -1;
    }

    uint8_t *io_buf = (uint8_t *)malloc(SIGNA_ZIP_BUFFER_SIZE);
    if (!io_buf) {
        zipClose(zf, NULL);
        path_list_free(&list);
        set_error(err_buf, err_buf_len, "Out of memory allocating zip buffer");
        return -1;
    }

    int method = (compression_level == 0) ? 0 : Z_DEFLATED;
    const uLong version_made_by = (3UL << 8) | 20UL; // UNIX, PKZIP 2.0

    for (size_t i = 0; i < list.count; i++) {
        if (cancelled_at_entry(&cancel, i + 1)) {
            rc = SIGNA_ZIP_CANCELLED;
            break;
        }
        const char *rel = list.items[i];
        size_t rel_len = strlen(rel);
        bool is_dir = (rel_len > 0 && rel[rel_len - 1] == '/');

        char full_path[PATH_MAX];
        if (is_dir) {
            char rel_no_slash[PATH_MAX];
            size_t copy_len = rel_len - 1;
            memcpy(rel_no_slash, rel, copy_len);
            rel_no_slash[copy_len] = '\0';
            snprintf(full_path, sizeof(full_path), "%s/%s", source_dir, rel_no_slash);
        } else {
            snprintf(full_path, sizeof(full_path), "%s/%s", source_dir, rel);
        }

        struct stat st;
        if (lstat(full_path, &st) != 0) {
            set_error(err_buf, err_buf_len, "lstat failed for %s: %s", rel, strerror(errno));
            rc = -1;
            break;
        }

        zip_fileinfo zi;
        fill_zip_fileinfo(&st, &zi);
        int is_zip64 = (!is_dir && st.st_size >= 0xFFFFFFFFLL) ? 1 : 0;
        int entry_method = is_dir ? 0 : (S_ISLNK(st.st_mode) ? 0 : method);
        int entry_level = (entry_method == 0) ? 0 : compression_level;

        if (zipOpenNewFileInZip4_64(
                zf,
                rel,
                &zi,
                NULL,
                0,
                NULL,
                0,
                NULL,
                entry_method,
                entry_level,
                0,
                -MAX_WBITS,
                DEF_MEM_LEVEL,
                Z_DEFAULT_STRATEGY,
                NULL,
                0,
                version_made_by,
                0,
                is_zip64
            ) != ZIP_OK) {
            set_error(err_buf, err_buf_len, "Failed to open new ZIP entry: %s", rel);
            rc = -1;
            break;
        }

        if (S_ISLNK(st.st_mode)) {
            char target[SIGNA_MAX_SYMLINK_LEN];
            ssize_t tlen = readlink(full_path, target, sizeof(target) - 1);
            if (tlen < 0) {
                zipCloseFileInZip(zf);
                set_error(err_buf, err_buf_len, "readlink failed for %s: %s", rel, strerror(errno));
                rc = -1;
                break;
            }
            if (zipWriteInFileInZip(zf, target, (unsigned int)tlen) < 0) {
                zipCloseFileInZip(zf);
                set_error(err_buf, err_buf_len, "Failed writing symlink %s", rel);
                rc = -1;
                break;
            }
        } else if (!is_dir) {
            FILE *fp = fopen(full_path, "rb");
            if (!fp) {
                zipCloseFileInZip(zf);
                set_error(err_buf, err_buf_len, "Failed opening file %s: %s", rel, strerror(errno));
                rc = -1;
                break;
            }
            size_t nread;
            while ((nread = fread(io_buf, 1, SIGNA_ZIP_BUFFER_SIZE, fp)) > 0) {
                if (zipWriteInFileInZip(zf, io_buf, (unsigned int)nread) < 0) {
                    set_error(err_buf, err_buf_len, "Failed writing ZIP data for %s", rel);
                    rc = -1;
                    break;
                }
                if (cancelled_after_bytes(&cancel, nread)) {
                    rc = SIGNA_ZIP_CANCELLED;
                    break;
                }
            }
            if (ferror(fp)) {
                set_error(err_buf, err_buf_len, "File read error for %s", rel);
                rc = -1;
            }
            fclose(fp);
        }

        if (zipCloseFileInZip(zf) != ZIP_OK && rc == 0) {
            set_error(err_buf, err_buf_len, "Failed closing ZIP entry %s", rel);
            rc = -1;
        }
        if (rc != 0) {
            break;
        }
        if (progress_cb && (i + 1 == list.count || progress_interval <= 1 || (i + 1) % progress_interval == 0)
            && progress_cb((uint64_t)(i + 1), (uint64_t)list.count, context)) {
            rc = SIGNA_ZIP_CANCELLED;
            break;
        }
    }

    free(io_buf);
    if (zipClose(zf, NULL) != ZIP_OK && rc == 0) {
        set_error(err_buf, err_buf_len, "Failed finalizing ZIP archive");
        rc = -1;
    }
    path_list_free(&list);
    if (rc == SIGNA_ZIP_CANCELLED) unlink(output_zip_path);
    return rc;
}
