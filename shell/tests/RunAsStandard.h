#pragma once
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <winsafer.h>
#include <cstdio>
#include <filesystem>
#include <string>

static int fail(const char* where) {
    std::fprintf(stderr,"%s failed, Windows error %lu.\n",where,GetLastError());
    return 1;
}
inline int RunAsStandard(const std::filesystem::path& executable, std::wstring command, DWORD timeout) {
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
    STARTUPINFOW startup{}; startup.cb=sizeof(startup);
    PROCESS_INFORMATION child{};
    startup.dwFlags = STARTF_USESTDHANDLES;
    startup.hStdInput = GetStdHandle(STD_INPUT_HANDLE);
    startup.hStdOutput = GetStdHandle(STD_OUTPUT_HANDLE);
    startup.hStdError = GetStdHandle(STD_ERROR_HANDLE);
    if (!CreateProcessAsUserW(token,executable.c_str(),command.data(),nullptr,nullptr,TRUE,0,nullptr,nullptr,&startup,&child))
        return fail("Launch standard-user shell test");
    CloseHandle(token);
    CloseHandle(child.hThread);
    DWORD result=1;
    if (WaitForSingleObject(child.hProcess,timeout) == WAIT_OBJECT_0) GetExitCodeProcess(child.hProcess,&result);
    else { TerminateProcess(child.hProcess,1); std::fprintf(stderr,"Hosted test timed out.\n"); }
    CloseHandle(child.hProcess);
    return static_cast<int>(result);
}
