#include <unknwn.h>
#include <mfapi.h>
#include <mfidl.h>
#include <mftransform.h>
#include <winrt/Windows.ApplicationModel.AppService.h>
#include <winrt/Windows.Foundation.Collections.h>
#include <winrt/Windows.Media.Core.h>
#include <chrono>
#include <cstdio>
#include <string_view>

using namespace winrt;
using namespace Windows::ApplicationModel::AppService;
using namespace Windows::Media::Core;

bool QueryCatalog() {
    bool found = false;
    auto codecs = CodecQuery().FindAllAsync(CodecKind::Video, CodecCategory::Decoder, L"HEVC").get();
    for (auto const& codec : codecs) {
        wprintf(L"CodecQuery  %ls  trusted=%d\n", codec.DisplayName().c_str(), codec.IsTrusted());
        found |= codec.DisplayName() == L"Better HEVC Service Decoder";
    }
    return found;
}

bool ActivateTransform(UINT32 flags) {
    MFT_REGISTER_TYPE_INFO in{MFMediaType_Video, MFVideoFormat_HEVC};
    IMFActivate** transforms = nullptr;
    UINT32 count = 0;
    check_hresult(MFTEnumEx(MFT_CATEGORY_VIDEO_DECODER, flags, &in, nullptr, &transforms, &count));
    bool activated = false;
    for (UINT32 i = 0; i < count; ++i) {
        PWSTR name = nullptr;
        UINT32 length = 0;
        if (SUCCEEDED(transforms[i]->GetAllocatedString(MFT_FRIENDLY_NAME_Attribute, &name, &length))) {
            wprintf(L"MFTEnumEx[%04X]  %ls\n", flags, name);
            if (std::wstring_view(name) == L"Better HEVC Service Decoder") {
                com_ptr<IMFTransform> transform;
                auto hr = transforms[i]->ActivateObject(IID_PPV_ARGS(transform.put()));
                DWORD inputs = 0, outputs = 0;
                if (SUCCEEDED(hr)) hr = transform->GetStreamCount(&inputs, &outputs);
                wprintf(L"Named transform activation  hr=%08lX inputs=%lu outputs=%lu\n", hr, inputs, outputs);
                activated = SUCCEEDED(hr) && inputs == 1 && outputs == 1;
                transforms[i]->ShutdownObject();
            }
            CoTaskMemFree(name);
        }
        transforms[i]->Release();
    }
    CoTaskMemFree(transforms);
    return activated;
}

int wmain(int argc, wchar_t** argv) {
    try {
        init_apartment();
        check_hresult(MFStartup(MF_VERSION));
        bool listed = QueryCatalog();
        ActivateTransform(MFT_ENUM_FLAG_ALL);
        bool transform = ActivateTransform(MFT_ENUM_FLAG_UNTRUSTED_STOREMFT);
        bool opened = false;
        if (argc == 2) {
            AppServiceConnection connection;
            connection.AppServiceName(L"BetterHevc.Codec");
            connection.PackageFamilyName(argv[1]);
            auto attempt = connection.OpenAsync();
            if (attempt.wait_for(std::chrono::seconds(15)) == Windows::Foundation::AsyncStatus::Completed) {
                auto status = attempt.GetResults();
                wprintf(L"Direct app service OpenAsync  status=%d\n", static_cast<int>(status));
                opened = status == AppServiceConnectionStatus::Success;
            } else {
                attempt.Cancel();
                wprintf(L"Direct app service OpenAsync  timed out or failed\n");
            }
            if (opened) Sleep(1000); // Keep the connection open while the background task starts.
            connection.Close();
        }
        wprintf(L"Better HEVC  listed=%d namedTransform=%d directService=%d\n", listed, transform, opened);
        MFShutdown();
        return listed && transform ? 0 : 2;
    } catch (hresult_error const& e) {
        fwprintf(stderr, L"Probe error  %08lX %ls\n", static_cast<HRESULT>(e.code()), e.message().c_str());
        return 1;
    }
}
