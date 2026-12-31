#include "SignaSubstrateInternal.h"

#include <dlfcn.h>
#include <mach/mach.h>
#include <mach-o/dyld.h>
#include <mach-o/nlist.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

struct signa_rebinding_entry {
    char *normalized_name;
    void *replacement;
    void **out_original;
};

static pthread_mutex_t s_rebind_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_once_t s_dyld_callback_once = PTHREAD_ONCE_INIT;
static struct signa_rebinding_entry *s_rebindings = NULL;
static size_t s_rebinding_count = 0;
static size_t s_rebinding_capacity = 0;

static const char *signa_normalize_symbol_name(const char *name) {
    if (name == NULL) {
        return "";
    }
    return name[0] == '_' ? name + 1 : name;
}

static bool signa_is_self_image(const struct mach_header *header) {
    Dl_info self_info;
    if (dladdr((const void *)&signa_rebind_symbol, &self_info) == 0) {
        return false;
    }
    return self_info.dli_fbase == (const void *)header;
}

static void signa_patch_pointer_slot(
    void **slot,
    void *replacement,
    void **out_original,
    bool segment_is_readonly
) {
    if (slot == NULL || *slot == replacement) {
        return;
    }

    uintptr_t page_size = (uintptr_t)getpagesize();
    uintptr_t page_start = (uintptr_t)slot & ~(page_size - 1);
    bool changed_prot = false;

    if (segment_is_readonly) {
        kern_return_t kr = vm_protect(
            mach_task_self(),
            (vm_address_t)page_start,
            (vm_size_t)page_size,
            FALSE,
            VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY
        );
        if (kr != KERN_SUCCESS) {
            return;
        }
        changed_prot = true;
    }

    if (out_original != NULL && *out_original == NULL && *slot != NULL) {
        *out_original = *slot;
    }
    *slot = replacement;

    if (changed_prot) {
        (void)vm_protect(
            mach_task_self(),
            (vm_address_t)page_start,
            (vm_size_t)page_size,
            FALSE,
            VM_PROT_READ
        );
    }
}

static void signa_rebind_section(
    const struct section_64 *section,
    intptr_t slide,
    const struct nlist_64 *symtab,
    uint32_t nsyms,
    const char *strtab,
    uint32_t strsize,
    const uint32_t *indirect_symtab,
    uint32_t nindirectsyms,
    bool segment_is_readonly,
    const struct signa_rebinding_entry *entries,
    size_t entry_count
) {
    uint32_t indirect_offset = section->reserved1;
    uint32_t pointer_count = (uint32_t)(section->size / sizeof(void *));
    if (indirect_offset >= nindirectsyms || pointer_count > nindirectsyms - indirect_offset) {
        return;
    }

    const uint32_t *indices = indirect_symtab + indirect_offset;
    void **bindings = (void **)((uintptr_t)slide + (uintptr_t)section->addr);

    for (uint32_t i = 0; i < pointer_count; i++) {
        uint32_t sym_index = indices[i];
        if (sym_index == INDIRECT_SYMBOL_ABS ||
            sym_index == INDIRECT_SYMBOL_LOCAL ||
            sym_index == (INDIRECT_SYMBOL_LOCAL | INDIRECT_SYMBOL_ABS) ||
            sym_index >= nsyms) {
            continue;
        }
        uint32_t strx = symtab[sym_index].n_un.n_strx;
        if (strx == 0 || strx >= strsize) {
            continue;
        }

        const char *raw_name = strtab + strx;
        size_t max_len = strsize - strx;
        size_t raw_len = strnlen(raw_name, max_len);
        if (raw_len == 0 || raw_len >= max_len) {
            continue;
        }
        const char *norm_name = raw_name[0] == '_' ? raw_name + 1 : raw_name;
        size_t norm_len = raw_name[0] == '_' ? raw_len - 1 : raw_len;

        for (size_t j = 0; j < entry_count; j++) {
            const char *target = entries[j].normalized_name;
            if (strlen(target) == norm_len && memcmp(target, norm_name, norm_len) == 0) {
                signa_patch_pointer_slot(
                    &bindings[i],
                    entries[j].replacement,
                    entries[j].out_original,
                    segment_is_readonly
                );
                break;
            }
        }
    }
}

static void signa_rebind_image_with_entries(
    const struct mach_header *header,
    intptr_t slide,
    const struct signa_rebinding_entry *entries,
    size_t entry_count
) {
    if (header == NULL || header->magic != MH_MAGIC_64 || entry_count == 0) {
        return;
    }
    if (signa_is_self_image(header)) {
        return;
    }

    const struct mach_header_64 *header64 = (const struct mach_header_64 *)header;
    const uint8_t *cursor = (const uint8_t *)header64 + sizeof(struct mach_header_64);
    const struct segment_command_64 *linkedit = NULL;
    const struct symtab_command *symtab_cmd = NULL;
    const struct dysymtab_command *dysymtab_cmd = NULL;

    for (uint32_t i = 0; i < header64->ncmds; i++) {
        const struct load_command *lc = (const struct load_command *)cursor;
        if (lc->cmdsize < sizeof(struct load_command)) {
            return;
        }
        if (lc->cmd == LC_SEGMENT_64 && lc->cmdsize >= sizeof(struct segment_command_64)) {
            const struct segment_command_64 *seg = (const struct segment_command_64 *)lc;
            if (strncmp(seg->segname, SEG_LINKEDIT, sizeof(seg->segname)) == 0) {
                linkedit = seg;
            }
        } else if (lc->cmd == LC_SYMTAB && lc->cmdsize >= sizeof(struct symtab_command)) {
            symtab_cmd = (const struct symtab_command *)lc;
        } else if (lc->cmd == LC_DYSYMTAB && lc->cmdsize >= sizeof(struct dysymtab_command)) {
            dysymtab_cmd = (const struct dysymtab_command *)lc;
        }
        cursor += lc->cmdsize;
    }

    if (linkedit == NULL || symtab_cmd == NULL || dysymtab_cmd == NULL ||
        dysymtab_cmd->nindirectsyms == 0 || symtab_cmd->nsyms == 0 || symtab_cmd->strsize == 0) {
        return;
    }

    uintptr_t linkedit_base = (uintptr_t)slide + (uintptr_t)linkedit->vmaddr - (uintptr_t)linkedit->fileoff;
    const struct nlist_64 *symtab = (const struct nlist_64 *)(linkedit_base + symtab_cmd->symoff);
    const char *strtab = (const char *)(linkedit_base + symtab_cmd->stroff);
    const uint32_t *indirect_symtab = (const uint32_t *)(linkedit_base + dysymtab_cmd->indirectsymoff);

    cursor = (const uint8_t *)header64 + sizeof(struct mach_header_64);
    for (uint32_t i = 0; i < header64->ncmds; i++) {
        const struct load_command *lc = (const struct load_command *)cursor;
        if (lc->cmd == LC_SEGMENT_64 && lc->cmdsize >= sizeof(struct segment_command_64)) {
            const struct segment_command_64 *seg = (const struct segment_command_64 *)lc;
            bool is_data_seg =
                strncmp(seg->segname, SEG_DATA, sizeof(seg->segname)) == 0 ||
                strncmp(seg->segname, "__DATA_CONST", sizeof(seg->segname)) == 0 ||
                strncmp(seg->segname, "__AUTH_CONST", sizeof(seg->segname)) == 0;
            if (is_data_seg) {
                bool is_readonly = (seg->initprot & VM_PROT_WRITE) == 0;
                const struct section_64 *sections = (const struct section_64 *)(cursor + sizeof(struct segment_command_64));
                for (uint32_t s = 0; s < seg->nsects; s++) {
                    uint32_t type = sections[s].flags & SECTION_TYPE;
                    if (type == S_LAZY_SYMBOL_POINTERS || type == S_NON_LAZY_SYMBOL_POINTERS) {
                        signa_rebind_section(
                            &sections[s],
                            slide,
                            symtab,
                            symtab_cmd->nsyms,
                            strtab,
                            symtab_cmd->strsize,
                            indirect_symtab,
                            dysymtab_cmd->nindirectsyms,
                            is_readonly,
                            entries,
                            entry_count
                        );
                    }
                }
            }
        }
        cursor += lc->cmdsize;
    }
}

static void signa_on_image_added(const struct mach_header *header, intptr_t slide) {
    pthread_mutex_lock(&s_rebind_lock);
    size_t count = s_rebinding_count;
    struct signa_rebinding_entry *snapshot = NULL;
    if (count > 0) {
        snapshot = (struct signa_rebinding_entry *)malloc(count * sizeof(struct signa_rebinding_entry));
        if (snapshot != NULL) {
            memcpy(snapshot, s_rebindings, count * sizeof(struct signa_rebinding_entry));
        }
    }
    pthread_mutex_unlock(&s_rebind_lock);

    if (snapshot != NULL) {
        signa_rebind_image_with_entries(header, slide, snapshot, count);
        free(snapshot);
    }
}

static void signa_register_dyld_callback(void) {
    _dyld_register_func_for_add_image(signa_on_image_added);
}

void signa_rebind_symbol(const char *name, void *replacement, void **out_original) {
    const char *normalized = signa_normalize_symbol_name(name);
    if (normalized[0] == '\0' || replacement == NULL) {
        return;
    }

    char *copy = strdup(normalized);
    if (copy == NULL) {
        return;
    }

    struct signa_rebinding_entry entry;
    entry.normalized_name = copy;
    entry.replacement = replacement;
    entry.out_original = out_original;

    pthread_mutex_lock(&s_rebind_lock);
    if (s_rebinding_count == s_rebinding_capacity) {
        size_t new_cap = s_rebinding_capacity == 0 ? 16 : s_rebinding_capacity * 2;
        struct signa_rebinding_entry *grown = (struct signa_rebinding_entry *)realloc(
            s_rebindings,
            new_cap * sizeof(struct signa_rebinding_entry)
        );
        if (grown == NULL) {
            pthread_mutex_unlock(&s_rebind_lock);
            free(copy);
            return;
        }
        s_rebindings = grown;
        s_rebinding_capacity = new_cap;
    }
    s_rebindings[s_rebinding_count++] = entry;
    pthread_mutex_unlock(&s_rebind_lock);

    /* Never invoke _dyld_register_func_for_add_image while holding s_rebind_lock. */
    pthread_once(&s_dyld_callback_once, signa_register_dyld_callback);

    uint32_t image_count = _dyld_image_count();
    for (uint32_t i = 0; i < image_count; i++) {
        signa_rebind_image_with_entries(
            _dyld_get_image_header(i),
            _dyld_get_image_vmaddr_slide(i),
            &entry,
            1
        );
    }
}
