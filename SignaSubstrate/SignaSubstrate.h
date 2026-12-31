#ifndef SIGNA_SUBSTRATE_H
#define SIGNA_SUBSTRATE_H

#include <stdbool.h>
#include <stddef.h>
#include <objc/runtime.h>
#include <mach-o/loader.h>

#ifdef __cplusplus
extern "C" {
#endif

#define SIGNA_SUBSTRATE_EXPORT __attribute__((visibility("default")))

/* CydiaSubstrate-compatible ABI */
SIGNA_SUBSTRATE_EXPORT void MSHookMessageEx(Class _class, SEL message, IMP hook, IMP *old);
SIGNA_SUBSTRATE_EXPORT void MSHookClassPair(Class _class, Class hook, Class old);
SIGNA_SUBSTRATE_EXPORT const void *MSGetImageByName(const char *file);
SIGNA_SUBSTRATE_EXPORT void MSCloseImage(const void *image);
SIGNA_SUBSTRATE_EXPORT void *MSFindSymbol(const void *image, const char *name);
SIGNA_SUBSTRATE_EXPORT void MSHookFunction(void *symbol, void *replace, void **result);
SIGNA_SUBSTRATE_EXPORT void MSHookMemory(void *target, const void *data, size_t size);

/* libhooker-compatible ABI */
struct LHFunctionHook {
    void *function;
    void *replacement;
    void *oldptr;
    void *options;
};

struct LHMemoryPatch {
    void *destination;
    const void *data;
    size_t size;
    void *options;
};

SIGNA_SUBSTRATE_EXPORT int LBHookMessage(Class objcClass, SEL selector, void *replacement, void *old_ptr);
SIGNA_SUBSTRATE_EXPORT const struct mach_header *LHOpenImage(const char *path);
SIGNA_SUBSTRATE_EXPORT void LHCloseImage(const struct mach_header *lib);
SIGNA_SUBSTRATE_EXPORT bool LHFindSymbols(
    const struct mach_header *lib,
    const char **search,
    void **searchSyms,
    size_t searchSymCount
);
SIGNA_SUBSTRATE_EXPORT int LHHookFunctions(const struct LHFunctionHook *hooks, int count);
SIGNA_SUBSTRATE_EXPORT int LHPatchMemory(const struct LHMemoryPatch *patches, int count);

/* Substitute-compatible ABI */
struct substitute_image;

struct substitute_function_hook {
    void *function;
    void *replacement;
    void *old_ptr;
    int options;
};

struct substitute_import_hook {
    const char *name;
    void *replacement;
    void *old_ptr;
    int options;
};

SIGNA_SUBSTRATE_EXPORT int substitute_hook_objc_message(
    Class klass,
    SEL selector,
    void *replacement,
    void *old_ptr,
    bool *created_imp_ptr
);
SIGNA_SUBSTRATE_EXPORT struct substitute_image *substitute_open_image(const char *filename);
SIGNA_SUBSTRATE_EXPORT void substitute_close_image(struct substitute_image *handle);
SIGNA_SUBSTRATE_EXPORT int substitute_find_private_syms(
    struct substitute_image *handle,
    const char **names,
    void **syms,
    size_t nsyms
);
SIGNA_SUBSTRATE_EXPORT int substitute_hook_functions(
    const struct substitute_function_hook *hooks,
    size_t nhooks,
    void **recordp,
    int options
);
SIGNA_SUBSTRATE_EXPORT int substitute_interpose_imports(
    const struct substitute_import_hook *hooks,
    size_t nhooks,
    void **recordp,
    int options
);
SIGNA_SUBSTRATE_EXPORT void substitute_free_created_imp(IMP imp);

#ifdef __cplusplus
}
#endif

#endif /* SIGNA_SUBSTRATE_H */
