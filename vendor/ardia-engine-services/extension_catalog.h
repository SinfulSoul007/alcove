#ifndef ALCOVE_EXTENSION_CATALOG_SERVICE_H
#define ALCOVE_EXTENSION_CATALOG_SERVICE_H
#include "ac_engine.h"
#include <dlfcn.h>

/* The pinned binary exposes the individual service ABI. Keep the operation
 * fixed here; no caller, webpage or response supplies a symbol/service name. */
static inline ac_engine_call_t alcove_extension_catalog_function(void) {
    return (ac_engine_call_t)dlsym(RTLD_DEFAULT, "ac_extensions_list");
}
static inline ac_engine_call_t alcove_extension_set_enabled_function(void) {
    return (ac_engine_call_t)dlsym(RTLD_DEFAULT, "ac_extensions_set_enabled");
}
static inline ac_engine_call_t alcove_extension_configure_function(void) {
    return (ac_engine_call_t)dlsym(RTLD_DEFAULT, "ac_extensions_configure");
}
static inline ac_engine_call_t alcove_extension_reload_function(void) {
    return (ac_engine_call_t)dlsym(RTLD_DEFAULT, "ac_extensions_reload");
}
static inline ac_engine_call_t alcove_extension_uninstall_function(void) {
    return (ac_engine_call_t)dlsym(RTLD_DEFAULT, "ac_extensions_uninstall");
}
#endif
