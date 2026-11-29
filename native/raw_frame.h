#pragma once
#include <mfapi.h>
#include <mfidl.h>
#include <mfreadwrite.h>
#include <wrl/client.h>

namespace raw_frame {
using Microsoft::WRL::ComPtr;
constexpr DWORD firstVideo = static_cast<DWORD>(MF_SOURCE_READER_FIRST_VIDEO_STREAM);

struct Format {
    GUID subtype{};
    UINT32 width = 0;
    UINT32 height = 0;
    UINT32 minimumBytes = 0;
};

inline HRESULT request(IMFSourceReader* reader, const GUID& subtype) {
    ComPtr<IMFMediaType> type;
    HRESULT hr = MFCreateMediaType(&type);
    if (SUCCEEDED(hr)) hr = type->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video);
    if (SUCCEEDED(hr)) hr = type->SetGUID(MF_MT_SUBTYPE, subtype);
    if (SUCCEEDED(hr)) hr = reader->SetCurrentMediaType(firstVideo, nullptr, type.Get());
    return hr;
}

inline HRESULT describe(IMFSourceReader* reader, Format& format) {
    ComPtr<IMFMediaType> type;
    HRESULT hr = reader->GetCurrentMediaType(firstVideo, &type);
    if (SUCCEEDED(hr)) hr = type->GetGUID(MF_MT_SUBTYPE, &format.subtype);
    if (SUCCEEDED(hr)) hr = MFGetAttributeSize(type.Get(), MF_MT_FRAME_SIZE, &format.width, &format.height);
    if (SUCCEEDED(hr)) hr = MFCalculateImageSize(format.subtype, format.width, format.height, &format.minimumBytes);
    if (SUCCEEDED(hr) && !format.minimumBytes) return E_UNEXPECTED;
    return hr;
}

inline HRESULT map(IMFSample* sample, DWORD minimumBytes, DWORD& bytes) {
    ComPtr<IMFMediaBuffer> buffer;
    HRESULT hr = sample->ConvertToContiguousBuffer(&buffer);
    if (FAILED(hr)) return hr;
    BYTE* pixels = nullptr;
    hr = buffer->Lock(&pixels, nullptr, &bytes);
    if (FAILED(hr)) return hr;
    bool complete = pixels != nullptr && bytes >= minimumBytes;
    hr = buffer->Unlock();
    return SUCCEEDED(hr) && !complete ? E_UNEXPECTED : hr;
}
}
