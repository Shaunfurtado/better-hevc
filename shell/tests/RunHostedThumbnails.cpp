#include "RunAsStandard.h"
namespace fs = std::filesystem;
int wmain(int argc, wchar_t** argv) {
    wchar_t flag[16]{};
    if (argc != 5 || !GetEnvironmentVariableW(L"BETTER_HEVC_HOSTED_THUMBNAILS",flag,16) || wcscmp(flag,L"disposable")) return 2;
    const auto harness = fs::path(argv[0]).parent_path().parent_path() / L"HostedChecks.exe";
    if (!fs::is_regular_file(harness)) return 2;
    std::wstring cmd = L"\"" + harness.wstring() + L"\"";
    for (int i=1;i<argc;++i) {
        if (wcschr(argv[i],L'\"')) return 2;
        cmd += L" \"" + std::wstring(argv[i]) + L"\"";
    }
    return RunAsStandard(harness,cmd,280000);
}
