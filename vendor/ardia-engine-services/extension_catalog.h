#ifndef ALCOVE_EXTENSION_CATALOG_SERVICE_H
#define ALCOVE_EXTENSION_CATALOG_SERVICE_H
#include "ac_engine.h"
#include <dlfcn.h>

/* The pinned binary exposes the individual service ABI. Keep the operation
 * fixed here; no caller, webpage or response supplies a symbol/service name. */
static inline ac_engine_call_t alcove_extension_catalog_function(void) {
    return (ac_engine_call_t)dlsym(RTLD_DEFAULT, "ac_extensions_list");
}
#endif
