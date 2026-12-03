/* Minimal C ABI over Luau.Analysis for fluau_ide_lsp.
 *
 * Security: length-prefixed UTF-8 only; no path open APIs; no eval.
 * All entry points catch C++ exceptions. Caller frees buffers via fluau_analysis_free.
 */
#pragma once

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#ifndef FLUAU_ANALYSIS_API
#define FLUAU_ANALYSIS_API
#endif

/* Return codes */
enum {
    FLUAU_ANALYSIS_OK = 0,
    FLUAU_ANALYSIS_ERR = 1,          /* Analysis/logic error; message in *out when set */
    FLUAU_ANALYSIS_BAD_ARGS = -2,
    FLUAU_ANALYSIS_OOM = -3,
    FLUAU_ANALYSIS_TOO_LARGE = -4,
    FLUAU_ANALYSIS_EXCEPTION = -1
};

/* Max UTF-8 bytes for a single source or definition blob. */
#define FLUAU_ANALYSIS_MAX_SOURCE_BYTES (2u * 1024u * 1024u)

typedef struct FluauAnalysisSession FluauAnalysisSession;

FLUAU_ANALYSIS_API FluauAnalysisSession* fluau_analysis_create(void);
FLUAU_ANALYSIS_API void fluau_analysis_destroy(FluauAnalysisSession* session);

/* Load a global definition package (`.d.luau` declare syntax). name/source length-prefixed. */
FLUAU_ANALYSIS_API int fluau_analysis_load_definition(
    FluauAnalysisSession* session,
    const char* name,
    size_t name_len,
    const char* source,
    size_t source_len,
    char** err_out,
    size_t* err_len
);

/* Upsert an in-memory module (URI → source). No filesystem access. */
FLUAU_ANALYSIS_API int fluau_analysis_update_document(
    FluauAnalysisSession* session,
    const char* uri,
    size_t uri_len,
    const char* source,
    size_t source_len,
    char** err_out,
    size_t* err_len
);

/* Remove an in-memory module. */
FLUAU_ANALYSIS_API int fluau_analysis_remove_document(
    FluauAnalysisSession* session,
    const char* uri,
    size_t uri_len
);

/*
 * Typecheck `uri`. On success, *json_out is a JSON array of diagnostics
 * (LSP-shaped range, message, severity). Empty array if clean.
 * Caller must fluau_analysis_free(*json_out).
 */
FLUAU_ANALYSIS_API int fluau_analysis_check(
    FluauAnalysisSession* session,
    const char* uri,
    size_t uri_len,
    char** json_out,
    size_t* json_len
);

/*
 * Autocomplete at 0-based line/character. *json_out is JSON array of items.
 */
FLUAU_ANALYSIS_API int fluau_analysis_autocomplete(
    FluauAnalysisSession* session,
    const char* uri,
    size_t uri_len,
    uint32_t line,
    uint32_t character,
    char** json_out,
    size_t* json_len
);

/*
 * Hover at position. *json_out is JSON object {"contents":"..."} or empty object.
 */
FLUAU_ANALYSIS_API int fluau_analysis_hover(
    FluauAnalysisSession* session,
    const char* uri,
    size_t uri_len,
    uint32_t line,
    uint32_t character,
    char** json_out,
    size_t* json_len
);

FLUAU_ANALYSIS_API void fluau_analysis_free(char* buffer);

#ifdef __cplusplus
}
#endif
