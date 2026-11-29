#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <winsafer.h>
#include <cstdio>
#include <filesystem>
#include <string>

// The hosted build process is elevated. Windows ignores per-user COM classes
// for elevated clients. Run the fixed acceptance harness in its own normal
// user process, keeping the original desktop, profile and output handles.
namespace fs = std::filesystem;
static int fail(const char* where) {
    std::fprintf(stderr,"%s failed, Windows error %lu.\n",where,GetLastError());
    return 1;
}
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
    SAFER_LEVEL_HANDLE level{};
    if (!SaferCreateLevel(SAFER_SCOPEID_USER,SAFER_LEVELID_NORMALUSER,SAFER_LEVEL_OPEN,&level,nullptr)) return fail("Create standard-user level");
    HANDLE token{};
    const auto got = SaferComputeTokenFromLevel(level,nullptr,&token,0,nullptr);
    SaferCloseLevel(level);
    if (!got) return fail("Create standard-user token");
    SID_IDENTIFIER_AUTHORITY mandatory = SECURITY_MANDATORY_LABEL_AUTHORITY;
    PSID medium{};
    if (!AllocateAndInitializeSid(&mandatory,1,SECURITY_MANDATORY_MEDIUM_RID,0,0,0,0,0,0,0,&medium)) return fail("Allocate medium integrity label");
    TOKEN_MANDATORY_LABEL label{{medium,SE_GROUP_INTEGRITY}};
    if (!SetTokenInformation(token,TokenIntegrityLevel,&label,sizeof(label)+GetLengthSid(medium))) return fail("Set medium integrity");
    FreeSid(medium);
    STARTUPINFOW startup{sizeof(startup)};
    PROCESS_INFORMATION child{};
    startup.dwFlags = STARTF_USESTDHANDLES;
    startup.hStdInput = GetStdHandle(STD_INPUT_HANDLE);
    startup.hStdOutput = GetStdHandle(STD_OUTPUT_HANDLE);
    startup.hStdError = GetStdHandle(STD_ERROR_HANDLE);
    if (!CreateProcessAsUserW(token,harness.c_str(),cmd.data(),nullptr,nullptr,TRUE,0,nullptr,nullptr,&startup,&child))
        return fail("Launch standard-user shell test");
    CloseHandle(token);
    CloseHandle(child.hThread);
    DWORD result=1;
    if (WaitForSingleObject(child.hProcess,280000) == WAIT_OBJECT_0) GetExitCodeProcess(child.hProcess,&result);
    else { TerminateProcess(child.hProcess,1); std::fprintf(stderr,"Hosted thumbnail test timed out.\n"); }
    CloseHandle(child.hProcess);
    return static_cast<int>(result);
}
