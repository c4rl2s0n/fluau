// C ABI shim over Luau.Analysis — see fluau_analysis.h for security rules.

#include "fluau_analysis.h"

#include "Luau/AstQuery.h"
#include "Luau/Autocomplete.h"
#include "Luau/BuiltinDefinitions.h"
#include "Luau/ConfigResolver.h"
#include "Luau/Error.h"
#include "Luau/FileResolver.h"
#include "Luau/Frontend.h"
#include "Luau/ToString.h"
#include "Luau/Type.h"
#include "Luau/TypeArena.h"

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <exception>
#include <memory>
#include <optional>
#include <sstream>
#include <string>
#include <string_view>
#include <unordered_map>
#include <vector>

namespace {

constexpr double kModuleTimeLimitSec = 2.0;

std::string jsonEscape(std::string_view s)
{
    std::string out;
    out.reserve(s.size() + 8);
    for (unsigned char c : s)
    {
        switch (c)
        {
        case '"':
            out += "\\\"";
            break;
        case '\\':
            out += "\\\\";
            break;
        case '\b':
            out += "\\b";
            break;
        case '\f':
            out += "\\f";
            break;
        case '\n':
            out += "\\n";
            break;
        case '\r':
            out += "\\r";
            break;
        case '\t':
            out += "\\t";
            break;
        default:
            if (c < 0x20)
            {
                char buf[8];
                std::snprintf(buf, sizeof(buf), "\\u%04x", c);
                out += buf;
            }
            else
                out += static_cast<char>(c);
            break;
        }
    }
    return out;
}

char* dupBuffer(const std::string& s, size_t* out_len)
{
    char* buf = static_cast<char*>(std::malloc(s.size() + 1));
    if (!buf)
        return nullptr;
    std::memcpy(buf, s.data(), s.size());
    buf[s.size()] = '\0';
    if (out_len)
        *out_len = s.size();
    return buf;
}

bool validSlice(const char* p, size_t n)
{
    return n == 0 || p != nullptr;
}

bool tooLarge(size_t n)
{
    return n > FLUAU_ANALYSIS_MAX_SOURCE_BYTES;
}

std::string_view asView(const char* p, size_t n)
{
    return std::string_view(p ? p : "", n);
}

struct MemoryFileResolver : Luau::FileResolver
{
    std::unordered_map<Luau::ModuleName, std::string> sources;

    std::optional<Luau::SourceCode> readSource(const Luau::ModuleName& name) override
    {
        auto it = sources.find(name);
        if (it == sources.end())
            return std::nullopt;
        return Luau::SourceCode{it->second, Luau::SourceCode::Module};
    }

    // In-memory only: resolve require("name") / require('./x') against known modules.
    std::optional<Luau::ModuleInfo> resolveModule(
        const Luau::ModuleInfo* context,
        Luau::AstExpr* expr,
        const Luau::TypeCheckLimits&
    ) override
    {
        if (auto* s = expr->as<Luau::AstExprConstantString>())
        {
            std::string path(s->value.data, s->value.size);
            if (sources.count(path))
                return Luau::ModuleInfo{path};

            // Relative to current module URI directory when context is present.
            if (context && (path.rfind("./", 0) == 0 || path.rfind("../", 0) == 0))
            {
                std::string base = context->name;
                auto slash = base.find_last_of('/');
                if (slash != std::string::npos)
                    base = base.substr(0, slash);
                else
                    base.clear();

                // Naive join + normalize ".."
                std::vector<std::string> parts;
                auto pushPath = [&](const std::string& p) {
                    size_t i = 0;
                    while (i < p.size())
                    {
                        auto j = p.find('/', i);
                        std::string seg = p.substr(i, j == std::string::npos ? std::string::npos : j - i);
                        i = j == std::string::npos ? p.size() : j + 1;
                        if (seg.empty() || seg == ".")
                            continue;
                        if (seg == "..")
                        {
                            if (!parts.empty())
                                parts.pop_back();
                            continue;
                        }
                        parts.push_back(seg);
                    }
                };
                pushPath(base);
                pushPath(path);
                std::string joined;
                for (size_t i = 0; i < parts.size(); ++i)
                {
                    if (i)
                        joined += '/';
                    joined += parts[i];
                }
                // Also try with .luau suffix variants already stored as full URIs —
                // if exact key exists, use it; else scan for suffix match.
                if (sources.count(joined))
                    return Luau::ModuleInfo{joined};
                for (const auto& kv : sources)
                {
                    if (kv.first.size() >= joined.size() &&
                        kv.first.compare(kv.first.size() - joined.size(), joined.size(), joined) == 0)
                        return Luau::ModuleInfo{kv.first};
                }
            }

            // Allow bare module names that appear as URI suffixes.
            for (const auto& kv : sources)
            {
                if (kv.first == path)
                    return Luau::ModuleInfo{kv.first};
                auto slash = kv.first.find_last_of('/');
                std::string leaf = slash == std::string::npos ? kv.first : kv.first.substr(slash + 1);
                if (leaf == path || leaf == path + ".luau" || leaf == path + ".lua")
                    return Luau::ModuleInfo{kv.first};
            }
        }
        return std::nullopt;
    }
};

struct Session
{
    MemoryFileResolver files;
    Luau::NullConfigResolver config;
    std::unique_ptr<Luau::Frontend> frontend;
    bool globalsFrozen = false;

    Session()
    {
        config.defaultConfig.mode = Luau::Mode::Strict;

        Luau::FrontendOptions opts;
        opts.retainFullTypeGraphs = true;
        opts.runLintChecks = false;
        opts.moduleTimeLimitSec = kModuleTimeLimitSec;
        opts.applyInternalLimitScaling = true;

        frontend = std::make_unique<Luau::Frontend>(&files, &config, opts);
        Luau::registerBuiltinGlobals(*frontend, frontend->globals);
        Luau::registerBuiltinGlobals(*frontend, frontend->globalsForAutocomplete, /*typeCheckForAutocomplete*/ true);
        Luau::freeze(frontend->globals.globalTypes);
        Luau::freeze(frontend->globalsForAutocomplete.globalTypes);
        globalsFrozen = true;
    }

    void ensureUnfrozen()
    {
        if (globalsFrozen)
        {
            Luau::unfreeze(frontend->globals.globalTypes);
            Luau::unfreeze(frontend->globalsForAutocomplete.globalTypes);
            globalsFrozen = false;
        }
    }

    void ensureFrozen()
    {
        if (!globalsFrozen)
        {
            Luau::freeze(frontend->globals.globalTypes);
            Luau::freeze(frontend->globalsForAutocomplete.globalTypes);
            globalsFrozen = true;
        }
    }
};

int setErr(char** err_out, size_t* err_len, const std::string& msg)
{
    if (err_out)
    {
        *err_out = dupBuffer(msg, err_len);
        if (!*err_out)
            return FLUAU_ANALYSIS_OOM;
    }
    else if (err_len)
        *err_len = 0;
    return FLUAU_ANALYSIS_ERR;
}

std::string diagJson(const Luau::CheckResult& result)
{
    std::ostringstream oss;
    oss << '[';
    bool first = true;
    for (const Luau::TypeError& err : result.errors)
    {
        if (!first)
            oss << ',';
        first = false;
        std::string msg = Luau::toString(err);
        oss << '{'
            << "\"message\":\"" << jsonEscape(msg) << "\","
            << "\"severity\":\"error\","
            << "\"range\":{"
            << "\"start\":{\"line\":" << err.location.begin.line
            << ",\"character\":" << err.location.begin.column << "},"
            << "\"end\":{\"line\":" << err.location.end.line
            << ",\"character\":" << err.location.end.column << "}"
            << "}}";
    }
    oss << ']';
    return oss.str();
}

} // namespace

struct FluauAnalysisSession
{
    Session inner;
};

FLUAU_ANALYSIS_API FluauAnalysisSession* fluau_analysis_create(void)
{
    try
    {
        return new FluauAnalysisSession();
    }
    catch (...)
    {
        return nullptr;
    }
}

FLUAU_ANALYSIS_API void fluau_analysis_destroy(FluauAnalysisSession* session)
{
    try
    {
        delete session;
    }
    catch (...)
    {
    }
}

FLUAU_ANALYSIS_API int fluau_analysis_load_definition(
    FluauAnalysisSession* session,
    const char* name,
    size_t name_len,
    const char* source,
    size_t source_len,
    char** err_out,
    size_t* err_len
)
{
    if (!session || !validSlice(name, name_len) || !validSlice(source, source_len))
        return FLUAU_ANALYSIS_BAD_ARGS;
    if (tooLarge(source_len) || tooLarge(name_len))
        return FLUAU_ANALYSIS_TOO_LARGE;
    if (err_out)
        *err_out = nullptr;
    if (err_len)
        *err_len = 0;

    try
    {
        std::string packageName(asView(name, name_len));
        if (packageName.empty())
            packageName = "@defs";
        if (packageName[0] != '@')
            packageName = "@" + packageName;

        session->inner.ensureUnfrozen();
        auto result = session->inner.frontend->loadDefinitionFile(
            session->inner.frontend->globals,
            session->inner.frontend->globals.globalScope,
            asView(source, source_len),
            packageName,
            /*captureComments*/ false,
            /*typeCheckForAutocomplete*/ false
        );
        auto resultAc = session->inner.frontend->loadDefinitionFile(
            session->inner.frontend->globalsForAutocomplete,
            session->inner.frontend->globalsForAutocomplete.globalScope,
            asView(source, source_len),
            packageName,
            /*captureComments*/ false,
            /*typeCheckForAutocomplete*/ true
        );
        session->inner.ensureFrozen();

        if (!result.success)
        {
            std::string msg = "definition load failed for " + packageName;
            if (!result.parseResult.errors.empty())
                msg += ": " + result.parseResult.errors.front().getMessage();
            else if (result.module && !result.module->errors.empty())
                msg += ": " + Luau::toString(result.module->errors.front());
            return setErr(err_out, err_len, msg);
        }
        if (!resultAc.success)
            return setErr(err_out, err_len, "definition load failed for autocomplete globals: " + packageName);
        return FLUAU_ANALYSIS_OK;
    }
    catch (const std::exception& e)
    {
        return setErr(err_out, err_len, e.what()) == FLUAU_ANALYSIS_OOM ? FLUAU_ANALYSIS_OOM
                                                                        : FLUAU_ANALYSIS_EXCEPTION;
    }
    catch (...)
    {
        return setErr(err_out, err_len, "unknown C++ exception in load_definition") == FLUAU_ANALYSIS_OOM
                   ? FLUAU_ANALYSIS_OOM
                   : FLUAU_ANALYSIS_EXCEPTION;
    }
}

FLUAU_ANALYSIS_API int fluau_analysis_update_document(
    FluauAnalysisSession* session,
    const char* uri,
    size_t uri_len,
    const char* source,
    size_t source_len,
    char** err_out,
    size_t* err_len
)
{
    if (!session || !validSlice(uri, uri_len) || !validSlice(source, source_len) || uri_len == 0)
        return FLUAU_ANALYSIS_BAD_ARGS;
    if (tooLarge(source_len) || tooLarge(uri_len))
        return FLUAU_ANALYSIS_TOO_LARGE;
    if (err_out)
        *err_out = nullptr;
    if (err_len)
        *err_len = 0;

    try
    {
        Luau::ModuleName name(asView(uri, uri_len));
        session->inner.files.sources[name] = std::string(asView(source, source_len));
        session->inner.frontend->markDirty(name);
        return FLUAU_ANALYSIS_OK;
    }
    catch (const std::exception& e)
    {
        return setErr(err_out, err_len, e.what()) == FLUAU_ANALYSIS_OOM ? FLUAU_ANALYSIS_OOM
                                                                        : FLUAU_ANALYSIS_EXCEPTION;
    }
    catch (...)
    {
        return FLUAU_ANALYSIS_EXCEPTION;
    }
}

FLUAU_ANALYSIS_API int fluau_analysis_remove_document(
    FluauAnalysisSession* session,
    const char* uri,
    size_t uri_len
)
{
    if (!session || !validSlice(uri, uri_len) || uri_len == 0)
        return FLUAU_ANALYSIS_BAD_ARGS;
    try
    {
        Luau::ModuleName name(asView(uri, uri_len));
        session->inner.files.sources.erase(name);
        session->inner.frontend->markDirty(name);
        return FLUAU_ANALYSIS_OK;
    }
    catch (...)
    {
        return FLUAU_ANALYSIS_EXCEPTION;
    }
}

FLUAU_ANALYSIS_API int fluau_analysis_check(
    FluauAnalysisSession* session,
    const char* uri,
    size_t uri_len,
    char** json_out,
    size_t* json_len
)
{
    if (!session || !validSlice(uri, uri_len) || uri_len == 0 || !json_out)
        return FLUAU_ANALYSIS_BAD_ARGS;
    *json_out = nullptr;
    if (json_len)
        *json_len = 0;

    try
    {
        Luau::ModuleName name(asView(uri, uri_len));
        if (!session->inner.files.sources.count(name))
            return FLUAU_ANALYSIS_ERR;

        session->inner.ensureFrozen();
        Luau::CheckResult result = session->inner.frontend->check(name);
        std::string json = diagJson(result);
        *json_out = dupBuffer(json, json_len);
        return *json_out ? FLUAU_ANALYSIS_OK : FLUAU_ANALYSIS_OOM;
    }
    catch (const std::exception& e)
    {
        std::string json = std::string("[{\"message\":\"") + jsonEscape(e.what()) +
                           "\",\"severity\":\"error\",\"range\":{\"start\":{\"line\":0,\"character\":0},"
                           "\"end\":{\"line\":0,\"character\":0}}}]";
        *json_out = dupBuffer(json, json_len);
        return FLUAU_ANALYSIS_EXCEPTION;
    }
    catch (...)
    {
        return FLUAU_ANALYSIS_EXCEPTION;
    }
}

FLUAU_ANALYSIS_API int fluau_analysis_autocomplete(
    FluauAnalysisSession* session,
    const char* uri,
    size_t uri_len,
    uint32_t line,
    uint32_t character,
    char** json_out,
    size_t* json_len
)
{
    if (!session || !validSlice(uri, uri_len) || uri_len == 0 || !json_out)
        return FLUAU_ANALYSIS_BAD_ARGS;
    *json_out = nullptr;
    if (json_len)
        *json_len = 0;

    try
    {
        Luau::ModuleName name(asView(uri, uri_len));
        if (!session->inner.files.sources.count(name))
            return FLUAU_ANALYSIS_ERR;

        session->inner.ensureFrozen();
        // Autocomplete needs a checked module with type graphs.
        Luau::FrontendOptions opts = session->inner.frontend->options;
        opts.retainFullTypeGraphs = true;
        opts.forAutocomplete = true;
        opts.moduleTimeLimitSec = kModuleTimeLimitSec;
        session->inner.frontend->check(name, opts);

        Luau::Position pos{line, character};
        Luau::AutocompleteResult ac = Luau::autocomplete(
            *session->inner.frontend,
            name,
            pos,
            [](std::string, std::optional<const Luau::ExternType*>, std::optional<std::string>) {
                return std::nullopt;
            }
        );

        // Table keys / member access: Analysis also injects expression junk
        // (globals, keywords). Keep only real properties and singleton strings.
        const bool propertyContext = ac.context == Luau::AutocompleteContext::Property;

        std::ostringstream oss;
        oss << '[';
        bool first = true;
        for (const auto& entry : ac.entryMap)
        {
            const Luau::AutocompleteEntry& e = entry.second;
            if (propertyContext &&
                e.kind != Luau::AutocompleteEntryKind::Property &&
                e.kind != Luau::AutocompleteEntryKind::String)
            {
                continue;
            }
            if (!first)
                oss << ',';
            first = false;
            const std::string& label = entry.first;
            std::string detail;
            if (e.type)
                detail = Luau::toString(*e.type);
            std::string insert = e.insertText ? *e.insertText : label;
            const char* kind = "text";
            switch (e.kind)
            {
            case Luau::AutocompleteEntryKind::Property:
                kind = "property";
                break;
            case Luau::AutocompleteEntryKind::Binding:
                kind = "variable";
                break;
            case Luau::AutocompleteEntryKind::Keyword:
                kind = "keyword";
                break;
            case Luau::AutocompleteEntryKind::String:
                kind = "text";
                break;
            case Luau::AutocompleteEntryKind::Type:
                kind = "class";
                break;
            case Luau::AutocompleteEntryKind::Module:
                kind = "module";
                break;
            case Luau::AutocompleteEntryKind::GeneratedFunction:
                kind = "function";
                break;
            default:
                break;
            }
            oss << "{\"label\":\"" << jsonEscape(label) << "\",\"kind\":\"" << kind << "\"";
            if (!detail.empty())
                oss << ",\"detail\":\"" << jsonEscape(detail) << "\"";
            oss << ",\"insertText\":\"" << jsonEscape(insert) << "\"}";
        }
        oss << ']';
        *json_out = dupBuffer(oss.str(), json_len);
        return *json_out ? FLUAU_ANALYSIS_OK : FLUAU_ANALYSIS_OOM;
    }
    catch (...)
    {
        return FLUAU_ANALYSIS_EXCEPTION;
    }
}

FLUAU_ANALYSIS_API int fluau_analysis_hover(
    FluauAnalysisSession* session,
    const char* uri,
    size_t uri_len,
    uint32_t line,
    uint32_t character,
    char** json_out,
    size_t* json_len
)
{
    if (!session || !validSlice(uri, uri_len) || uri_len == 0 || !json_out)
        return FLUAU_ANALYSIS_BAD_ARGS;
    *json_out = nullptr;
    if (json_len)
        *json_len = 0;

    try
    {
        Luau::ModuleName name(asView(uri, uri_len));
        if (!session->inner.files.sources.count(name))
            return FLUAU_ANALYSIS_ERR;

        session->inner.ensureFrozen();
        Luau::FrontendOptions opts = session->inner.frontend->options;
        opts.retainFullTypeGraphs = true;
        opts.moduleTimeLimitSec = kModuleTimeLimitSec;
        session->inner.frontend->check(name, opts);

        const Luau::SourceModule* sourceModule = session->inner.frontend->getSourceModule(name);
        Luau::ModulePtr module = session->inner.frontend->moduleResolver.getModule(name);
        if (!sourceModule || !module)
        {
            *json_out = dupBuffer("{}", json_len);
            return *json_out ? FLUAU_ANALYSIS_OK : FLUAU_ANALYSIS_OOM;
        }

        Luau::Position pos{line, character};
        Luau::AstExpr* expr = Luau::findExprAtPosition(*sourceModule, pos);
        std::string contents;
        if (expr)
        {
            if (Luau::TypeId* ty = module->astTypes.find(expr))
                contents = Luau::toString(*ty);
        }
        std::string json = contents.empty() ? std::string("{}")
                                            : std::string("{\"contents\":\"") + jsonEscape(contents) + "\"}";
        *json_out = dupBuffer(json, json_len);
        return *json_out ? FLUAU_ANALYSIS_OK : FLUAU_ANALYSIS_OOM;
    }
    catch (...)
    {
        return FLUAU_ANALYSIS_EXCEPTION;
    }
}

FLUAU_ANALYSIS_API void fluau_analysis_free(char* buffer)
{
    std::free(buffer);
}
