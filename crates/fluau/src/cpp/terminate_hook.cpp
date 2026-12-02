// Fluau diagnostics: terminate hook + best-effort C++ exception containment.
// Linked only when the `runtime` feature builds this translation unit.

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <exception>
#include <iostream>

extern "C" {

// Optional context set by Rust (UTF-8, may be null).
const char* fluau_current_plugin_op(void);

static void fluau_terminate_handler() {
    const char* ctx = fluau_current_plugin_op();
    if (ctx && ctx[0] != '\0') {
        std::cerr << "fluau: terminate while " << ctx << std::endl;
    }

    if (std::exception_ptr ep = std::current_exception()) {
        try {
            std::rethrow_exception(ep);
        } catch (const std::exception& e) {
            std::cerr << "fluau: uncaught exception: " << e.what() << std::endl;
        } catch (...) {
            std::cerr << "fluau: uncaught non-std exception" << std::endl;
        }
    } else {
        std::cerr << "fluau: terminate called with no active exception" << std::endl;
    }

    std::abort();
}

void fluau_install_terminate_hook(void) {
    static bool installed = false;
    if (installed) {
        return;
    }
    installed = true;
    std::set_terminate(fluau_terminate_handler);
}

typedef void (*fluau_protected_fn)(void* data);

// Run `fn(data)` inside a C++ try/catch. Returns 0 on success.
// On exception, writes `what()` (or a fallback) into err_out and returns 1.
// Best-effort: only helps when the exception can unwind to this frame.
int fluau_call_protected(
    fluau_protected_fn fn,
    void* data,
    char* err_out,
    size_t err_cap
) {
    try {
        fn(data);
        if (err_out != nullptr && err_cap > 0) {
            err_out[0] = '\0';
        }
        return 0;
    } catch (const std::exception& e) {
        if (err_out != nullptr && err_cap > 0) {
            std::snprintf(err_out, err_cap, "%s", e.what());
        }
        return 1;
    } catch (...) {
        if (err_out != nullptr && err_cap > 0) {
            std::snprintf(err_out, err_cap, "unknown C++ exception");
        }
        return 1;
    }
}

} // extern "C"
