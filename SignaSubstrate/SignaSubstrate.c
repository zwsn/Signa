#include "SignaSubstrate.h"
#include "SignaSubstrateInternal.h"

#include <dlfcn.h>
#include <pthread.h>
#include <stdlib.h>

static pthread_mutex_t s_objc_hook_lock = PTHREAD_MUTEX_INITIALIZER;

static int signa_hook_objc_message(Class cls, SEL sel, IMP hook, IMP *old_out) {
    if (cls == NULL || sel == NULL || hook == NULL) {
        if (old_out != NULL) {
            *old_out = NULL;
        }
        return -1;
    }

    pthread_mutex_lock(&s_objc_hook_lock);
    Method method = class_getInstanceMethod(cls, sel);
    if (method == NULL) {
        pthread_mutex_unlock(&s_objc_hook_lock);
        if (old_out != NULL) {
            *old_out = NULL;
        }
        return -1;
    }

    IMP previous = method_getImplementation(method);
    if (old_out != NULL) {
        /* Publish the original IMP before mutating the method list. */
        *old_out = previous;
    }

    const char *types = method_getTypeEncoding(method);
    if (!class_addMethod(cls, sel, hook, types)) {
        IMP replaced = method_setImplementation(method, hook);
        if (old_out != NULL && replaced != NULL) {
            *old_out = replaced;
        }
    }

    pthread_mutex_unlock(&s_objc_hook_lock);
    return 0;
}

static void signa_hook_methods_for_class(Class target_class, Class hook_class, Class old_class) {
    if (target_class == NULL || hook_class == NULL) {
        return;
    }

    unsigned int count = 0;
    Method *methods = class_copyMethodList(hook_class, &count);
    if (methods == NULL) {
        return;
    }

    for (unsigned int i = 0; i < count; i++) {
        Method hook_method = methods[i];
        SEL sel = method_getName(hook_method);
        IMP hook_imp = method_getImplementation(hook_method);
        const char *types = method_getTypeEncoding(hook_method);

        IMP orig_imp = NULL;
        if (signa_hook_objc_message(target_class, sel, hook_imp, &orig_imp) == 0 &&
            old_class != NULL && orig_imp != NULL) {
            if (!class_addMethod(old_class, sel, orig_imp, types)) {
                Method existing = class_getInstanceMethod(old_class, sel);
                if (existing != NULL) {
                    method_setImplementation(existing, orig_imp);
                }
            }
        }
    }

    free(methods);
}

void MSHookMessageEx(Class _class, SEL message, IMP hook, IMP *old) {
    (void)signa_hook_objc_message(_class, message, hook, old);
}

void MSHookClassPair(Class _class, Class hook, Class old) {
    if (_class == NULL || hook == NULL) {
        return;
    }
    signa_hook_methods_for_class(_class, hook, old);
    Class target_meta = object_getClass((id)_class);
    Class hook_meta = object_getClass((id)hook);
    Class old_meta = old != NULL ? object_getClass((id)old) : NULL;
    if (target_meta != _class && hook_meta != hook) {
        signa_hook_methods_for_class(target_meta, hook_meta, old_meta);
    }
}

int LBHookMessage(Class objcClass, SEL selector, void *replacement, void *old_ptr) {
    return signa_hook_objc_message(objcClass, selector, (IMP)replacement, (IMP *)old_ptr);
}

int substitute_hook_objc_message(
    Class klass,
    SEL selector,
    void *replacement,
    void *old_ptr,
    bool *created_imp_ptr
) {
    if (created_imp_ptr != NULL) {
        *created_imp_ptr = false;
    }
    return signa_hook_objc_message(klass, selector, (IMP)replacement, (IMP *)old_ptr);
}

void MSHookFunction(void *symbol, void *replace, void **result) {
    if (result != NULL) {
        *result = symbol;
    }
    if (symbol == NULL || replace == NULL) {
        return;
    }

    Dl_info info;
    if (dladdr(symbol, &info) != 0 && info.dli_sname != NULL && info.dli_sname[0] != '\0') {
        signa_rebind_symbol(info.dli_sname, replace, result);
    }
}

int LHHookFunctions(const struct LHFunctionHook *hooks, int count) {
    if (hooks == NULL || count <= 0) {
        return 0;
    }
    int processed = 0;
    for (int i = 0; i < count; i++) {
        MSHookFunction(hooks[i].function, hooks[i].replacement, (void **)hooks[i].oldptr);
        processed++;
    }
    return processed;
}

int substitute_hook_functions(
    const struct substitute_function_hook *hooks,
    size_t nhooks,
    void **recordp,
    int options
) {
    (void)options;
    if (recordp != NULL) {
        *recordp = NULL;
    }
    if (hooks == NULL && nhooks > 0) {
        return -1;
    }
    for (size_t i = 0; i < nhooks; i++) {
        MSHookFunction(hooks[i].function, hooks[i].replacement, (void **)hooks[i].old_ptr);
    }
    return 0;
}

int substitute_interpose_imports(
    const struct substitute_import_hook *hooks,
    size_t nhooks,
    void **recordp,
    int options
) {
    (void)options;
    if (recordp != NULL) {
        *recordp = NULL;
    }
    if (hooks == NULL && nhooks > 0) {
        return -1;
    }
    for (size_t i = 0; i < nhooks; i++) {
        const char *name = hooks[i].name;
        if (name == NULL || name[0] == '\0' || hooks[i].replacement == NULL) {
            continue;
        }
        void **orig_out = (void **)hooks[i].old_ptr;
        if (orig_out != NULL) {
            const char *lookup = name[0] == '_' ? name + 1 : name;
            *orig_out = dlsym(RTLD_DEFAULT, lookup);
        }
        signa_rebind_symbol(name, hooks[i].replacement, orig_out);
    }
    return 0;
}

void MSHookMemory(void *target, const void *data, size_t size) {
    /* Jailed iOS prohibits modifying executable code pages; safely no-op. */
    (void)target;
    (void)data;
    (void)size;
}

int LHPatchMemory(const struct LHMemoryPatch *patches, int count) {
    /* Jailed iOS prohibits modifying executable code pages; safely no-op. */
    (void)patches;
    (void)count;
    return 0;
}

void substitute_free_created_imp(IMP imp) {
    (void)imp;
}
