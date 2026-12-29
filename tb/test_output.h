#pragma once

#include <cstdlib>
#include <string>

#ifdef LM_STANDALONE
#include <filesystem>
#endif

inline std::string lm_default_hex(const char* executable)
{
#ifdef LM_STANDALONE
    namespace fs = std::filesystem;
    // Resolve PATH and symlink launches on Linux, independent of the working directory.
    std::error_code ec;
    auto path = fs::read_symlink("/proc/self/exe", ec);
    if (ec) path = fs::absolute(executable);
    return (path.parent_path() / "lm-add-smoke.hex").string();
#else
    (void)executable;
    return "../tests/dhrystone.hex";
#endif
}

// CTest supplies an absolute waveform path; direct invocation keeps its default.
inline const char* lm_fst_path(const char* fallback)
{
    const char* path = std::getenv("LM_FST_FILE");
    return path && *path ? path : fallback;
}

// Keep coverage prefixes (including U-mode tags) used by the existing collectors.
// Different CTests can run the same HEX/model, so the HEX basename alone is not unique.
inline std::string lm_coverage_path(std::string fallback)
{
    const char* name = std::getenv("LM_CTEST_NAME");
    if (name && *name) fallback.insert(fallback.size() - 4, std::string("_") + name);
    const char* directory = std::getenv("LM_COVERAGE_DIR");
    if (directory && *directory) return std::string(directory) + "/" + fallback;
    return fallback;
}
