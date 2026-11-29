#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <shobjidl.h>
#include <shlguid.h>
#include <mferror.h>
#include "raw_frame.h"
#include <cstdio>
#include <cstring>
#include <cwchar>
#include <filesystem>

using Microsoft::WRL::ComPtr;
namespace {
struct Checks {
    HRESULT thumbnail = E_FAIL, decode = E_FAIL;
    LONG thumbnailWidth = 0, thumbnailHeight = 0;
    raw_frame::Format frame;
    const char* decodeStatus = "failed";
    bool hevc = false;
    UINT32 profile = 0;
};

HRESULT thumbnail(const wchar_t* path, Checks& result) {
    ComPtr<IShellItemImageFactory> image;
    HRESULT hr = SHCreateItemFromParsingName(path, nullptr, IID_PPV_ARGS(&image));
    if (FAILED(hr)) return hr;
    HBITMAP handle = nullptr;
    hr = image->GetImage({256, 256}, SIIGBF_THUMBNAILONLY, &handle);
    if (SUCCEEDED(hr)) {
        BITMAP bitmap{};
        if (handle && GetObjectW(handle, sizeof(bitmap), &bitmap) && bitmap.bmWidth > 0 && bitmap.bmHeight > 0) {
            result.thumbnailWidth = bitmap.bmWidth;
            result.thumbnailHeight = bitmap.bmHeight;
        } else hr = E_UNEXPECTED;
    }
    if (handle) DeleteObject(handle);
    return hr;
}

HRESULT decodeFrame(const wchar_t* path, Checks& result) {
    ComPtr<IMFSourceReader> reader;
    HRESULT hr = MFCreateSourceReaderFromURL(path, nullptr, &reader);
    if (FAILED(hr)) return hr;
    hr = reader->SetStreamSelection(static_cast<DWORD>(MF_SOURCE_READER_ALL_STREAMS), FALSE);
    if (SUCCEEDED(hr)) hr = reader->SetStreamSelection(raw_frame::firstVideo, TRUE);
    ComPtr<IMFMediaType> source;
    if (SUCCEEDED(hr)) hr = reader->GetNativeMediaType(raw_frame::firstVideo, 0, &source);
    GUID subtype{};
    if (SUCCEEDED(hr)) hr = source->GetGUID(MF_MT_SUBTYPE, &subtype);
    if (FAILED(hr)) return hr;
    if (subtype != MFVideoFormat_HEVC && subtype != MFVideoFormat_HEVC_ES) {
        result.decodeStatus = "not-hevc";
        return MF_E_INVALIDMEDIATYPE;
    }
    result.hevc = true;
    source->GetUINT32(MF_MT_MPEG2_PROFILE, &result.profile);
    // Containers may omit the Main 10 profile attribute. Try both native outputs.
    hr = raw_frame::request(reader.Get(), result.profile == 2 ? MFVideoFormat_P010 : MFVideoFormat_NV12);
    if (FAILED(hr)) hr = raw_frame::request(reader.Get(), result.profile == 2 ? MFVideoFormat_NV12 : MFVideoFormat_P010);
    if (FAILED(hr)) return hr;
    for (unsigned attempt = 0; attempt != 1024; ++attempt) {
        DWORD flags = 0;
        ComPtr<IMFSample> sample;
        hr = reader->ReadSample(raw_frame::firstVideo, 0, nullptr, &flags, nullptr, &sample);
        if (FAILED(hr)) return hr;
        if (flags & MF_SOURCE_READERF_ERROR) return E_FAIL;
        if (sample) {
            hr = raw_frame::describe(reader.Get(), result.frame);
            if (FAILED(hr)) return hr;
            if (result.frame.subtype != MFVideoFormat_NV12 && result.frame.subtype != MFVideoFormat_P010)
                return MF_E_INVALIDMEDIATYPE;
            DWORD bytes = 0;
            hr = raw_frame::map(sample.Get(), result.frame.minimumBytes, bytes);
            if (SUCCEEDED(hr)) result.decodeStatus = "ok";
            return hr;
        }
        if (flags & MF_SOURCE_READERF_ENDOFSTREAM) return MF_E_END_OF_STREAM;
    }
    return HRESULT_FROM_WIN32(ERROR_TIMEOUT);
}

HRESULT activate(const wchar_t* app, const std::filesystem::path& path) {
    ComPtr<IShellItem> item;
    HRESULT hr = SHCreateItemFromParsingName(path.c_str(), nullptr, IID_PPV_ARGS(&item));
    ComPtr<IDataObject> data;
    if (SUCCEEDED(hr)) hr = item->BindToHandler(nullptr, BHID_DataObject, IID_PPV_ARGS(&data));
    ComPtr<IEnumAssocHandlers> handlers;
    if (SUCCEEDED(hr)) hr = SHAssocEnumHandlers(path.extension().c_str(), ASSOC_FILTER_NONE, &handlers);
    if (FAILED(hr)) return hr;
    // Use the same activation contract as Explorer's Open with menu. Packaged
    // desktop applications can advertise different verbs from UWP file activation.
    ComPtr<IAssocHandler> handler;
    while ((hr = handlers->Next(1, handler.ReleaseAndGetAddressOf(), nullptr)) == S_OK) {
        ComPtr<IObjectWithAppUserModelID> identity;
        PWSTR id = nullptr;
        if (FAILED(handler.As(&identity)) || FAILED(identity->GetAppID(&id))) continue;
        bool matches = id && std::wcscmp(id, app) == 0;
        CoTaskMemFree(id);
        if (matches) return handler->Invoke(data.Get());
    }
    return FAILED(hr) ? hr : HRESULT_FROM_WIN32(ERROR_NO_ASSOCIATION);
}

const char* jsonBool(HRESULT result) { return SUCCEEDED(result) ? "true" : "false"; }
unsigned long hex(HRESULT result) { return static_cast<unsigned long>(result); }
}

int wmain(int argc, wchar_t** argv) {
    if (argc == 2 && std::wcscmp(argv[1], L"--register-oem") == 0) {
        // This Microsoft API registers an already-staged package for the current
        // user. Load from System32 at runtime so older builds can still run checks.
        HMODULE support = LoadLibraryExW(L"comppkgsup.dll", nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32);
        HRESULT hr = HRESULT_FROM_WIN32(ERROR_CALL_NOT_IMPLEMENTED);
        if (support) {
            FARPROC address = GetProcAddress(support, "RegisterMediaExtensionPackage");
            if (address) {
                using Register = HRESULT (WINAPI*)(PCWSTR);
                Register registerPackage = nullptr;
                static_assert(sizeof(address) == sizeof(registerPackage));
                std::memcpy(&registerPackage, &address, sizeof(address));
                hr = registerPackage(L"Microsoft.HEVCVideoExtension_8wekyb3d8bbwe");
                if (hr > S_FALSE) hr = HRESULT_FROM_WIN32(hr);
            }
            FreeLibrary(support);
        }
        std::printf("{\"registered\":%s,\"hresult\":\"0x%08lX\"}\n", jsonBool(hr), hex(hr));
        return SUCCEEDED(hr) ? 0 : 1;
    }
    const wchar_t* app = nullptr;
    if (argc == 3 && std::wcscmp(argv[1], L"--photos") == 0)
        app = L"Microsoft.Windows.Photos_8wekyb3d8bbwe!App";
    else if (argc == 3 && std::wcscmp(argv[1], L"--media-player") == 0)
        app = L"Microsoft.ZuneMusic_8wekyb3d8bbwe!Microsoft.ZuneMusic";
    else if (argc != 2 || argv[1][0] == L'\0' || std::wcsncmp(argv[1], L"--", 2) == 0) {
        std::fputs("Usage: BetterHevc.Check.exe [--photos | --media-player] <video file>\n", stderr);
        return 2;
    }

    std::error_code error;
    auto path = std::filesystem::absolute(argv[argc - 1], error);
    bool fileAvailable = !error && std::filesystem::is_regular_file(path, error);
    HRESULT com = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE);
    HRESULT ready = fileAvailable ? com : HRESULT_FROM_WIN32(error ? error.value() : ERROR_FILE_NOT_FOUND);
    int exitCode;
    if (app) {
        HRESULT hr = SUCCEEDED(ready) ? activate(app, path) : ready;
        std::printf("{\"launched\":%s,\"hresult\":\"0x%08lX\"}\n", jsonBool(hr), hex(hr));
        exitCode = SUCCEEDED(hr) ? 0 : 1;
    } else {
        Checks result;
        result.thumbnail = SUCCEEDED(ready) ? thumbnail(path.c_str(), result) : ready;
        result.decode = SUCCEEDED(ready) ? MFStartup(MF_VERSION) : ready;
        if (SUCCEEDED(result.decode)) {
            result.decode = decodeFrame(path.c_str(), result);
            MFShutdown();
        }
        const char* pixels = !SUCCEEDED(result.decode) ? "" : result.frame.subtype == MFVideoFormat_P010 ? "P010" : "NV12";
        std::printf("{\"hevc\":%s,\"hevcProfile\":%u,\"thumbnail\":%s,\"thumbnailWidth\":%ld,\"thumbnailHeight\":%ld,"
                    "\"thumbnailStatus\":\"%s\",\"thumbnailHresult\":\"0x%08lX\","
                    "\"decoded\":%s,\"frameWidth\":%u,\"frameHeight\":%u,"
                    "\"decodeStatus\":\"%s\",\"decodeHresult\":\"0x%08lX\",\"pixelFormat\":\"%s\"}\n",
                    result.hevc ? "true" : "false", result.profile, jsonBool(result.thumbnail), result.thumbnailWidth, result.thumbnailHeight,
                    !fileAvailable ? "file-unavailable" : SUCCEEDED(result.thumbnail) ? "ok" : "failed", hex(result.thumbnail),
                    jsonBool(result.decode), result.frame.width, result.frame.height,
                    fileAvailable ? result.decodeStatus : "file-unavailable", hex(result.decode), pixels);
        exitCode = SUCCEEDED(result.thumbnail) && SUCCEEDED(result.decode) ? 0 : 1;
    }
    if (SUCCEEDED(com)) CoUninitialize();
    return exitCode;
}
