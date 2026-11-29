#include <windows.h>
#include <shlobj.h>
#include <mfapi.h>
#include <mfidl.h>
#include <mfreadwrite.h>
#include <mferror.h>
#include <wrl/client.h>
#include <filesystem>
#include <cstdio>
#include "DesktopId.h"

using Microsoft::WRL::ComPtr;
namespace fs = std::filesystem;
namespace {
const MFT_REGISTER_TYPE_INFO input{MFMediaType_Video, MFVideoFormat_HEVC};
const MFT_REGISTER_TYPE_INFO outputs[] = {{MFMediaType_Video,MFVideoFormat_NV12}, {MFMediaType_Video,MFVideoFormat_P010}};

void check(HRESULT hr, const char* action) {
    if (FAILED(hr)) { fprintf(stderr, "%s: HRESULT 0x%08lx\n", action, static_cast<unsigned long>(hr)); throw hr; }
}
void require(bool condition, const char* action) { if (!condition) check(E_FAIL, action); }

fs::path modulePath(HMODULE target) {
    WCHAR path[32768];
    DWORD len = GetModuleFileNameW(target, path, ARRAYSIZE(path));
    require(len && len < ARRAYSIZE(path), "Resolve module path");
    return {path};
}

fs::path installedDirectory() {
    PWSTR path = nullptr;
    check(SHGetKnownFolderPath(FOLDERID_ProgramFilesX64, KF_FLAG_DEFAULT, nullptr, &path), "Locate Program Files");
    fs::path parent(path);
    CoTaskMemFree(path);
    return parent / L"Better HEVC Desktop Codec";
}

void checkStreams(IMFTransform* transform) {
    DWORD in = 0, out = 0;
    check(transform->GetStreamCount(&in, &out), "Query decoder streams");
    require(in == 1 && out == 1, "Expected one input and one output stream");
}

bool enumerate(bool activate) {
    IMFActivate** entries = nullptr;
    UINT32 count = 0;
    check(MFTEnumEx(MFT_CATEGORY_VIDEO_DECODER, MFT_ENUM_FLAG_ALL, &input, nullptr, &entries, &count), "Enumerate HEVC MFTs");
    bool found = false;
    HRESULT activated = S_OK;
    for (UINT32 i=0; i<count; ++i) {
        GUID id{};
        if (SUCCEEDED(entries[i]->GetGUID(MFT_TRANSFORM_CLSID_Attribute, &id)) && id == CLSID_BetterHevcDesktop) {
            found = true;
            if (activate) {
                ComPtr<IMFTransform> transform;
                activated = entries[i]->ActivateObject(IID_PPV_ARGS(&transform));
                if (SUCCEEDED(activated)) {
                    DWORD in = 0, out = 0;
                    activated = transform->GetStreamCount(&in, &out);
                    if (SUCCEEDED(activated) && (in != 1 || out != 1)) activated = E_UNEXPECTED;
                }
                entries[i]->ShutdownObject();
            }
        }
        entries[i]->Release();
    }
    CoTaskMemFree(entries);
    printf("HEVC activations=%u desktop=%s\n", count, found ? "present" : "absent");
    check(activated, "Activate enumerated desktop decoder");
    return found;
}

void direct() {
    const auto directory = modulePath(nullptr).parent_path();
    const auto path = directory / L"BetterHevcDesktop.dll";
    HMODULE server = LoadLibraryExW(path.c_str(), nullptr, LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR | LOAD_LIBRARY_SEARCH_SYSTEM32);
    require(server != nullptr, "Load adjacent COM server");
    auto getFactory = reinterpret_cast<HRESULT (STDAPICALLTYPE*)(REFCLSID,REFIID,void**)>(GetProcAddress(server, "DllGetClassObject"));
    auto canUnload = reinterpret_cast<HRESULT (STDAPICALLTYPE*)()>(GetProcAddress(server, "DllCanUnloadNow"));
    require(getFactory && canUnload, "Locate COM exports");
    require(canUnload() == S_OK, "Fresh module should be idle");
    for (int i=0; i<2; ++i) {
        ComPtr<IClassFactory> factory;
        check(getFactory(CLSID_BetterHevcDesktop, IID_PPV_ARGS(&factory)), "Create factory");
        require(canUnload() == S_FALSE, "Factory should retain module");
        HMODULE lib = GetModuleHandleW(L"libde265.dll");
        require(lib && fs::equivalent(modulePath(lib), directory / L"libde265.dll"), "Resolve adjacent libde265");
        ComPtr<IMFTransform> transform;
        check(factory->CreateInstance(nullptr, IID_PPV_ARGS(&transform)), "Create desktop transform");
        factory.Reset();
        require(canUnload() == S_FALSE, "Live decoder should retain module");
        checkStreams(transform.Get());
        transform.Reset();
        require(canUnload() == S_OK, "Released decoder should allow unloading");
        require(!GetModuleHandleW(L"libde265.dll"), "Release private dependency");
    }
    FreeLibrary(server);
    puts("Registration-free COM activation, sibling resolution, lifetime and reload passed.");
}

void catalog(bool add) {
    const auto directory = installedDirectory();
    require(fs::equivalent(modulePath(nullptr).parent_path(), directory), "Run catalog changes only from dedicated Program Files directory");
    require(!(GetFileAttributesW(directory.c_str()) & FILE_ATTRIBUTE_REPARSE_POINT), "Reject redirected install directory");
    WCHAR comPath[32768]{};
    DWORD bytes = sizeof(comPath);
    const WCHAR* binding = L"SOFTWARE\\Classes\\CLSID\\{A2FA982A-9062-4165-A820-A9AF823DD572}\\InprocServer32";
    auto registered = RegGetValueW(HKEY_LOCAL_MACHINE,binding,nullptr,RRF_RT_REG_SZ,nullptr,comPath,&bytes);
    require(registered == ERROR_SUCCESS && _wcsicmp(comPath, (directory / L"BetterHevcDesktop.dll").c_str()) == 0, "Verify private COM class ownership");
    if (add) {
        MFT_REGISTER_TYPE_INFO in = input;
        MFT_REGISTER_TYPE_INFO out[] = {outputs[0], outputs[1]};
        check(MFTRegister(CLSID_BetterHevcDesktop,MFT_CATEGORY_VIDEO_DECODER,
              const_cast<LPWSTR>(L"Better HEVC Desktop Decoder"),MFT_ENUM_FLAG_SYNCMFT,1,&in,2,out,nullptr), "Register desktop MFT");
    } else if (enumerate(false)) {
        check(MFTUnregister(CLSID_BetterHevcDesktop), "Unregister desktop MFT");
    }
}

void autoDecode(const wchar_t* file, bool tenBit) {
    ComPtr<IMFSourceReader> reader;
    check(MFCreateSourceReaderFromURL(file, nullptr, &reader), "Open compressed movie");
    DWORD stream = 0;
    for (;; ++stream) {
        ComPtr<IMFMediaType> native;
        check(reader->GetNativeMediaType(stream, 0, &native), "Find HEVC stream");
        GUID major{}, sub{};
        if (SUCCEEDED(native->GetGUID(MF_MT_MAJOR_TYPE,&major)) && major == MFMediaType_Video &&
            SUCCEEDED(native->GetGUID(MF_MT_SUBTYPE,&sub)) && sub == MFVideoFormat_HEVC) break;
    }
    ComPtr<IMFMediaType> decoded;
    check(MFCreateMediaType(&decoded), "Create output request");
    check(decoded->SetGUID(MF_MT_MAJOR_TYPE,MFMediaType_Video), "Request video");
    check(decoded->SetGUID(MF_MT_SUBTYPE,tenBit ? MFVideoFormat_P010 : MFVideoFormat_NV12), "Request decoded pixels");
    check(reader->SetCurrentMediaType(stream,nullptr,decoded.Get()), "Negotiate default HEVC decoder");
    ComPtr<IMFMediaType> current;
    check(reader->GetCurrentMediaType(stream,&current), "Read negotiated format");
    UINT32 w=0,h=0;
    check(MFGetAttributeSize(current.Get(),MF_MT_FRAME_SIZE,&w,&h), "Check frame dimensions");
    require(w && h, "Expected nonempty frame");
    const UINT64 minimum = UINT64(w) * h * (tenBit ? 3 : 1) + (tenBit ? 0 : UINT64(w)*h/2);
    unsigned frames = 0;
    LONGLONG previous = LLONG_MIN;
    for (unsigned attempt=0; attempt<100 && frames<3; ++attempt) {
        ComPtr<IMFSample> sample;
        LONGLONG timestamp=0;
        DWORD flags=0;
        check(reader->ReadSample(stream,0,nullptr,&flags,&timestamp,&sample), "Decode ordinary Source Reader sample");
        require(!(flags & MF_SOURCE_READERF_ERROR), "Decoder signaled a stream error");
        if (sample) {
            DWORD bytes=0;
            check(sample->GetTotalLength(&bytes), "Get decoded sample size");
            require(bytes >= minimum && timestamp > previous, "Expected full frames with advancing timestamps");
            previous = timestamp;
            ++frames;
        }
        if (flags & MF_SOURCE_READERF_ENDOFSTREAM) break;
    }
    require(frames == 3, "Expected three decoded frames");
    ComPtr<IMFSourceReaderEx> extended;
    check(reader.As(&extended), "Inspect selected Source Reader transforms");
    const auto server = GetModuleHandleW(L"BetterHevcDesktop.dll");
    bool used = false;
    for (DWORD i=0; i<32; ++i) {
        GUID category{};
        ComPtr<IMFTransform> transform;
        if (FAILED(extended->GetTransformForStream(stream,i,&category,&transform))) break;
        HMODULE owner = nullptr;
        void* fn = (*reinterpret_cast<void***>(transform.Get()))[0];
        if (GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS|GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
                    reinterpret_cast<LPCWSTR>(fn), &owner)) {
            wprintf(L"Source Reader transform %u: %ls\n",i,modulePath(owner).c_str());
            if (owner == server && category == MFT_CATEGORY_VIDEO_DECODER) used = true;
        }
    }
    printf("Decoded %u frames at %u x %u; desktop transform selected=%s\n",frames,w,h, used ? "yes" : "no");
    require(used, "Decoder provenance not proven for automatic selection");
}

void localDecode(const wchar_t* file, bool tenBit) {
    const auto path = modulePath(nullptr).parent_path() / L"BetterHevcDesktop.dll";
    HMODULE server = LoadLibraryExW(path.c_str(),nullptr,LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR | LOAD_LIBRARY_SEARCH_SYSTEM32);
    require(server != nullptr,"Load local desktop COM server");
    auto getFactory = reinterpret_cast<HRESULT (STDAPICALLTYPE*)(REFCLSID,REFIID,void**)>(GetProcAddress(server,"DllGetClassObject"));
    require(getFactory != nullptr,"Find factory export");
    ComPtr<IClassFactory> factory;
    check(getFactory(CLSID_BetterHevcDesktop,IID_PPV_ARGS(&factory)),"Get local factory");
    MFT_REGISTER_TYPE_INFO in = input, out[] = {outputs[0],outputs[1]};
    check(MFTRegisterLocal(factory.Get(),MFT_CATEGORY_VIDEO_DECODER,L"Better HEVC process-only test",
        MFT_ENUM_FLAG_SYNCMFT,1,&in,2,out),"Register in test process");
    try { autoDecode(file,tenBit); }
    catch (...) { MFTUnregisterLocal(factory.Get()); throw; }
    check(MFTUnregisterLocal(factory.Get()),"Release process-only registration");
    // Module lifetime lasts to process exit while MF tears down its caches.
}
}

int wmain(int argc,wchar_t** argv) {
    if (argc < 2) return 2;
    if (FAILED(CoInitializeEx(nullptr,COINIT_MULTITHREADED))) return 1;
    if (FAILED(MFStartup(MF_VERSION))) { CoUninitialize(); return 1; }
    int result=0;
    try {
        const std::wstring command(argv[1]);
        if (command == L"direct") direct();
        else if (command == L"enumerate") require(enumerate(true),"Private decoder missing");
        else if (command == L"absent") require(!enumerate(false),"Private decoder already registered");
        else if (command == L"register") catalog(true);
        else if (command == L"unregister") catalog(false);
        else if (command == L"auto" && (argc==3 || argc==4)) autoDecode(argv[2],argc==4 && std::wstring(argv[3])==L"p010");
        else if (command == L"local" && (argc==3 || argc==4)) localDecode(argv[2],argc==4 && std::wstring(argv[3])==L"p010");
        else result=2;
    } catch (...) { result=1; }
    MFShutdown();
    CoUninitialize();
    return result;
}
