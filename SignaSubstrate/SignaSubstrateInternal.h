#ifndef SIGNA_SUBSTRATE_INTERNAL_H
#define SIGNA_SUBSTRATE_INTERNAL_H

#include <mach-o/loader.h>
#include <stdbool.h>
#include <stdint.h>

struct substitute_image {
    const struct mach_header *header;
    intptr_t slide;
};

#define SIGNA_SUBSTRATE_HIDDEN __attribute__((visibility("hidden")))

SIGNA_SUBSTRATE_HIDDEN bool signa_find_image_info(const char *path, const struct mach_header **out_header, intptr_t *out_slide);
SIGNA_SUBSTRATE_HIDDEN bool signa_find_slide_for_header(const struct mach_header *header, intptr_t *out_slide);
SIGNA_SUBSTRATE_HIDDEN void *signa_find_symbol_in_header(const struct mach_header *header, intptr_t slide, const char *name);
SIGNA_SUBSTRATE_HIDDEN void signa_rebind_symbol(const char *name, void *replacement, void **out_original);

#endif /* SIGNA_SUBSTRATE_INTERNAL_H */
