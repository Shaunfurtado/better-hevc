#include <windows.h>
#include <mfapi.h>
#include <mfidl.h>
#include <mferror.h>
#include <mftransform.h>
#include <cwchar>
#include <cstdio>

// The decoder test calls this factory. Linking it here exercises the installed
// app-service activation object exclusively, even when Microsoft's codec is present.
HRESULT CreateHevcTransform(IMFTransform** result) {
    if (!result) return E_POINTER;
    *result = nullptr;
    MFT_REGISTER_TYPE_INFO input{MFMediaType_Video, MFVideoFormat_HEVC};
    IMFActivate** list = nullptr;
    UINT32 count = 0;
    HRESULT hr = MFTEnumEx(MFT_CATEGORY_VIDEO_DECODER, MFT_ENUM_FLAG_UNTRUSTED_STOREMFT,
                           &input, nullptr, &list, &count);
    if (FAILED(hr)) return hr;
    hr = MF_E_TOPO_CODEC_NOT_FOUND;
    for (UINT32 i = 0; i < count; ++i) {
        PWSTR name = nullptr;
        UINT32 length = 0;
        if (SUCCEEDED(list[i]->GetAllocatedString(MFT_FRIENDLY_NAME_Attribute, &name, &length))) {
            if (wcscmp(name, L"Better HEVC Service Decoder") == 0 && !*result)
                hr = list[i]->ActivateObject(IID_PPV_ARGS(result));
            CoTaskMemFree(name);
        }
        list[i]->Release();
    }
    CoTaskMemFree(list);
    return hr;
}
