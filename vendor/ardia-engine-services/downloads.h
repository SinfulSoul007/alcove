#ifndef ALCOVE_DOWNLOADS_SERVICE_H
#define ALCOVE_DOWNLOADS_SERVICE_H
#include "ac_engine.h"
#include <dlfcn.h>

/* Pinned public service ABI. Names are fixed by the host, never by input data. */
static inline ac_engine_call_t alcove_downloads_list_function(void) {
    return (ac_engine_call_t)dlsym(RTLD_DEFAULT, "ac_downloads_list");
}
static inline ac_engine_call_t alcove_downloads_command_function(void) {
    return (ac_engine_call_t)dlsym(RTLD_DEFAULT, "ac_downloads_command");
}
#endif
