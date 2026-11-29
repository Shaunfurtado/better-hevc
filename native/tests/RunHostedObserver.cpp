#include "../../shell/tests/RunAsStandard.h"
namespace fs = std::filesystem;

int wmain(int argc, wchar_t** argv) {
    wchar_t flag[16]{};
    if (argc != 3 || GetEnvironmentVariableW(L"BETTER_HEVC_HOSTED_STOCK_APPS",flag,16) != 10 || wcscmp(flag,L"disposable")) return 2;
    const std::wstring profile = argv[1];
    if (profile != L"Main" && profile != L"Main10" && profile != L"444" && profile != L"H264") return 2;
    const auto target = fs::absolute(argv[2]).lexically_normal();
    const auto name = target.filename().wstring();
    if (name.find(L"better-hevc-normal-") != 0 || target.extension() != L".json" ||
        !fs::equivalent(target.parent_path(), fs::temp_directory_path()) ||
        target.wstring().find(L'"') != std::wstring::npos || fs::exists(target)) return 2;
    wchar_t system[MAX_PATH]{};
    if (!GetSystemDirectoryW(system,MAX_PATH)) return 2;
    const auto shell = fs::path(system) / L"WindowsPowerShell/v1.0/powershell.exe";
    const auto root = fs::absolute(argv[0]).parent_path().parent_path().parent_path();
    const auto script = root / L".github/scripts/Observe-HostedStockApps.ps1";
    if (!fs::is_regular_file(script)) return 2;
    return RunAsStandard(shell, L"\"" + shell.wstring() + L"\" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File \"" +
        script.wstring() + L"\" -Profile " + profile + L" -ResultFile \"" + target.wstring() + L"\"", 150000);
}
