#include "SignaSubstrate.h"
#include "SignaSubstrateInternal.h"

#include <dlfcn.h>
#include <mach-o/dyld.h>
#include <mach-o/nlist.h>
#include <stdlib.h>
#include <string.h>

static bool signa_match_image_path(const char *image_name, const char *query) {
    if (image_name == NULL || query == NULL || query[0] == '\0') {
        return false;
    }
    if (strcmp(image_name, query) == 0) {
        return true;
    }

    const char *stripped = query;
    if (strncmp(query, "/var/jb/", 8) == 0) {
        stripped = query + 7;
        if (strcmp(image_name, stripped) == 0) {
            return true;
        }
    }

    const char *base = strrchr(stripped, '/');
    const char *suffix = (base != NULL && base[1] != '\0') ? base : stripped;
    size_t image_len = strlen(image_name);
    size_t suffix_len = strlen(suffix);
    if (suffix_len == 0 || image_len < suffix_len) {
        return false;
    }

    if (suffix[0] == '/') {
        return strcmp(image_name + image_len - suffix_len, suffix) == 0;
    }

    return image_len > suffix_len &&
           image_name[image_len - suffix_len - 1] == '/' &&
           strcmp(image_name + image_len - suffix_len, suffix) == 0;
}

bool signa_find_image_info(const char *path, const struct mach_header **out_header, intptr_t *out_slide) {
    if (path == NULL || path[0] == '\0') {
        return false;
    }

    uint32_t count = _dyld_image_count();
    for (uint32_t i = 0; i < count; i++) {
        const char *name = _dyld_get_image_name(i);
        if (name != NULL && strcmp(name, path) == 0) {
            if (out_header != NULL) *out_header = _dyld_get_image_header(i);
            if (out_slide != NULL) *out_slide = _dyld_get_image_vmaddr_slide(i);
            return true;
        }
    }

    for (uint32_t i = 0; i < count; i++) {
        const char *name = _dyld_get_image_name(i);
        if (signa_match_image_path(name, path)) {
            if (out_header != NULL) *out_header = _dyld_get_image_header(i);
            if (out_slide != NULL) *out_slide = _dyld_get_image_vmaddr_slide(i);
            return true;
        }
    }

    return false;
}

bool signa_find_slide_for_header(const struct mach_header *header, intptr_t *out_slide) {
    if (header == NULL) {
        return false;
    }
    uint32_t count = _dyld_image_count();
    for (uint32_t i = 0; i < count; i++) {
        if (_dyld_get_image_header(i) == header) {
            if (out_slide != NULL) *out_slide = _dyld_get_image_vmaddr_slide(i);
            return true;
        }
    }
    return false;
}

static bool signa_symbol_matches(const char *sym_name, size_t max_len, const char *query) {
    size_t sym_len = strnlen(sym_name, max_len);
    size_t query_len = strlen(query);
    if (sym_len == 0 || sym_len >= max_len || query_len == 0) {
        return false;
    }
    if (sym_len == query_len && memcmp(sym_name, query, query_len) == 0) {
        return true;
    }
    if (sym_name[0] == '_' && sym_len == query_len + 1 && memcmp(sym_name + 1, query, query_len) == 0) {
        return true;
    }
    if (query[0] == '_' && query_len == sym_len + 1 && memcmp(sym_name, query + 1, sym_len) == 0) {
        return true;
    }
    return false;
}

void *signa_find_symbol_in_header(const struct mach_header *header, intptr_t slide, const char *name) {
    if (header == NULL || name == NULL || name[0] == '\0') {
        return NULL;
    }
    if (header->magic != MH_MAGIC_64) {
        return NULL;
    }

    const struct mach_header_64 *header64 = (const struct mach_header_64 *)header;
    const uint8_t *cursor = (const uint8_t *)header64 + sizeof(struct mach_header_64);
    const struct segment_command_64 *linkedit = NULL;
    const struct symtab_command *symtab_cmd = NULL;

    for (uint32_t i = 0; i < header64->ncmds; i++) {
        const struct load_command *lc = (const struct load_command *)cursor;
        if (lc->cmdsize < sizeof(struct load_command)) {
            return NULL;
        }
        if (lc->cmd == LC_SEGMENT_64 && lc->cmdsize >= sizeof(struct segment_command_64)) {
            const struct segment_command_64 *seg = (const struct segment_command_64 *)lc;
            if (strncmp(seg->segname, SEG_LINKEDIT, sizeof(seg->segname)) == 0) {
                linkedit = seg;
            }
        } else if (lc->cmd == LC_SYMTAB && lc->cmdsize >= sizeof(struct symtab_command)) {
            symtab_cmd = (const struct symtab_command *)lc;
        }
        cursor += lc->cmdsize;
    }

    if (linkedit == NULL || symtab_cmd == NULL || symtab_cmd->strsize == 0 || symtab_cmd->nsyms == 0) {
        return NULL;
    }

    uintptr_t linkedit_base = (uintptr_t)slide + (uintptr_t)linkedit->vmaddr - (uintptr_t)linkedit->fileoff;
    const struct nlist_64 *symbols = (const struct nlist_64 *)(linkedit_base + symtab_cmd->symoff);
    const char *strings = (const char *)(linkedit_base + symtab_cmd->stroff);

    for (uint32_t i = 0; i < symtab_cmd->nsyms; i++) {
        const struct nlist_64 *sym = &symbols[i];
        if ((sym->n_type & N_STAB) != 0) {
            continue;
        }
        if ((sym->n_type & N_TYPE) != N_SECT || sym->n_value == 0) {
            continue;
        }
        uint32_t strx = sym->n_un.n_strx;
        if (strx == 0 || strx >= symtab_cmd->strsize) {
            continue;
        }
        if (signa_symbol_matches(strings + strx, symtab_cmd->strsize - strx, name)) {
            return (void *)((uintptr_t)slide + (uintptr_t)sym->n_value);
        }
    }

    return NULL;
}

static void *signa_find_symbol_global(const char *name) {
    if (name == NULL || name[0] == '\0') {
        return NULL;
    }

    const char *lookup = name[0] == '_' ? name + 1 : name;
    void *found = dlsym(RTLD_DEFAULT, lookup);
    if (found != NULL) {
        return found;
    }
    if (lookup != name) {
        found = dlsym(RTLD_DEFAULT, name);
        if (found != NULL) {
            return found;
        }
    }

    uint32_t count = _dyld_image_count();
    for (uint32_t i = 0; i < count; i++) {
        found = signa_find_symbol_in_header(
            _dyld_get_image_header(i),
            _dyld_get_image_vmaddr_slide(i),
            name
        );
        if (found != NULL) {
            return found;
        }
    }
    return NULL;
}

const void *MSGetImageByName(const char *file) {
    const struct mach_header *header = NULL;
    if (!signa_find_image_info(file, &header, NULL)) {
        return NULL;
    }
    return (const void *)header;
}

void MSCloseImage(const void *image) {
    (void)image;
}

void *MSFindSymbol(const void *image, const char *name) {
    if (name == NULL || name[0] == '\0') {
        return NULL;
    }
    if (image == NULL) {
        return signa_find_symbol_global(name);
    }
    const struct mach_header *header = (const struct mach_header *)image;
    intptr_t slide = 0;
    if (!signa_find_slide_for_header(header, &slide)) {
        return NULL;
    }
    return signa_find_symbol_in_header(header, slide, name);
}

const struct mach_header *LHOpenImage(const char *path) {
    const struct mach_header *header = NULL;
    if (!signa_find_image_info(path, &header, NULL)) {
        return NULL;
    }
    return header;
}

void LHCloseImage(const struct mach_header *lib) {
    (void)lib;
}

bool LHFindSymbols(
    const struct mach_header *lib,
    const char **search,
    void **searchSyms,
    size_t searchSymCount
) {
    if (search == NULL || searchSyms == NULL || searchSymCount == 0) {
        return false;
    }
    bool all_found = true;
    for (size_t i = 0; i < searchSymCount; i++) {
        void *resolved = MSFindSymbol((const void *)lib, search[i]);
        searchSyms[i] = resolved;
        if (resolved == NULL) {
            all_found = false;
        }
    }
    return all_found;
}

struct substitute_image *substitute_open_image(const char *filename) {
    const struct mach_header *header = NULL;
    intptr_t slide = 0;
    if (!signa_find_image_info(filename, &header, &slide)) {
        return NULL;
    }
    struct substitute_image *handle = (struct substitute_image *)malloc(sizeof(struct substitute_image));
    if (handle == NULL) {
        return NULL;
    }
    handle->header = header;
    handle->slide = slide;
    return handle;
}

void substitute_close_image(struct substitute_image *handle) {
    free(handle);
}

int substitute_find_private_syms(
    struct substitute_image *handle,
    const char **names,
    void **syms,
    size_t nsyms
) {
    if (names == NULL || syms == NULL) {
        return -1;
    }
    if (handle == NULL) {
        for (size_t i = 0; i < nsyms; i++) {
            syms[i] = signa_find_symbol_global(names[i]);
        }
        return 0;
    }
    for (size_t i = 0; i < nsyms; i++) {
        syms[i] = signa_find_symbol_in_header(handle->header, handle->slide, names[i]);
    }
    return 0;
}
