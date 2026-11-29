#define WIN32_LEAN_AND_MEAN
#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0A00
#endif
#include <windows.h>
#include <mfapi.h>
#include <mferror.h>
#include <mfidl.h>
#include <mfreadwrite.h>
#include <wrl/client.h>

#include <cstdio>
#include <cwchar>
#include <filesystem>
#include <stdexcept>

using Microsoft::WRL::ComPtr;

namespace {
constexpr DWORD videoStream = static_cast<DWORD>(MF_SOURCE_READER_FIRST_VIDEO_STREAM);
constexpr LONGLONG oneSecond = 10000000; // Media Foundation uses 100-nanosecond units.

struct MediaError {
    const char* operation;
    HRESULT result;
};

void check(HRESULT result, const char* operation) {
    if (FAILED(result)) throw MediaError{operation, result};
}

void reportError(const MediaError& error) {
    std::fprintf(stderr, "%s failed (HRESULT 0x%08lX).\n",
                 error.operation, static_cast<unsigned long>(error.result));
    switch (error.result) {
    case MF_E_TOPO_CODEC_NOT_FOUND:
        std::fputs("Media Foundation could not find a decoder for this stream.\n", stderr);
        break;
    case MF_E_INVALIDMEDIATYPE:
        std::fputs("The requested media type was rejected. Check the stream's HEVC profile, "
                   "chroma format and the requested NV12 or P010 output.\n", stderr);
        break;
    case MF_E_UNSUPPORTED_FORMAT:
        std::fputs("Windows does not support this media format in the selected pipeline.\n", stderr);
        break;
    case MF_E_UNSUPPORTED_BYTESTREAM_TYPE:
        std::fputs("Windows could not identify a supported container for this file.\n", stderr);
        break;
    default:
        break;
    }
}

DWORD describeOutput(IMFSourceReader* reader, const GUID& requestedSubtype) {
    ComPtr<IMFMediaType> type;
    check(reader->GetCurrentMediaType(videoStream, &type), "Inspect negotiated video type");
    GUID subtype{};
    check(type->GetGUID(MF_MT_SUBTYPE, &subtype), "Read negotiated pixel format");
    if (subtype != requestedSubtype) throw std::runtime_error("Unexpected negotiated pixel format.");
    UINT32 width = 0, height = 0;
    check(MFGetAttributeSize(type.Get(), MF_MT_FRAME_SIZE, &width, &height), "Read output dimensions");
    UINT32 minimumBytes = 0;
    check(MFCalculateImageSize(subtype, width, height, &minimumBytes), "Calculate raw frame size");
    if (minimumBytes == 0) throw std::runtime_error("The negotiated frame size is zero.");
    std::printf("Output %s, %u x %u\n", subtype == MFVideoFormat_P010 ? "P010" : "NV12", width, height);
    return minimumBytes;
}

void probe(const wchar_t* file, bool forceP010) {
    if (!std::filesystem::is_regular_file(file)) throw std::runtime_error("Choose an existing local video file.");
    auto path = std::filesystem::absolute(file);
    ComPtr<IMFSourceReader> reader;
    check(MFCreateSourceReaderFromURL(path.c_str(), nullptr, &reader), "Open media source");
    check(reader->SetStreamSelection(static_cast<DWORD>(MF_SOURCE_READER_ALL_STREAMS), FALSE), "Deselect streams");
    check(reader->SetStreamSelection(videoStream, TRUE), "Select the first video stream");

    ComPtr<IMFMediaType> source;
    check(reader->GetNativeMediaType(videoStream, 0, &source), "Inspect native stream type");
    GUID subtype{};
    check(source->GetGUID(MF_MT_SUBTYPE, &subtype), "Read compressed stream subtype");
    if (subtype != MFVideoFormat_HEVC && subtype != MFVideoFormat_HEVC_ES)
        throw std::runtime_error("The first video stream is not HEVC.");
    UINT32 width = 0, height = 0;
    check(MFGetAttributeSize(source.Get(), MF_MT_FRAME_SIZE, &width, &height), "Read coded dimensions");
    std::printf("Input HEVC, %u x %u coded\n", width, height);
    UINT32 profile = 0;
    if (SUCCEEDED(source->GetUINT32(MF_MT_MPEG2_PROFILE, &profile))) std::printf("HEVC profile ID %u\n", profile);

    // Profile ID 2 is Main 10. Some containers omit the profile attribute.
    const GUID& outputSubtype = (forceP010 || profile == 2) ? MFVideoFormat_P010 : MFVideoFormat_NV12;
    ComPtr<IMFMediaType> request;
    check(MFCreateMediaType(&request), "Create raw video type");
    check(request->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video), "Set video type");
    check(request->SetGUID(MF_MT_SUBTYPE, outputSubtype), "Set raw pixel format");
    check(reader->SetCurrentMediaType(videoStream, nullptr, request.Get()), "Negotiate decoded HEVC output");
    DWORD minimumBytes = 0;

    PROPVARIANT position{};
    position.vt = VT_I8;
    position.hVal.QuadPart = oneSecond;
    check(reader->SetCurrentPosition(GUID_NULL, position), "Seek to one second");

    unsigned frames = 0;
    LONGLONG previousTime = -1;
    for (unsigned attempts = 0; attempts < 2048 && frames < 3; ++attempts) {
        ComPtr<IMFSample> sample;
        DWORD flags = 0;
        LONGLONG timestamp = 0;
        check(reader->ReadSample(videoStream, 0, nullptr, &flags, &timestamp, &sample), "Read decoded sample");
        if (flags & MF_SOURCE_READERF_ERROR) throw std::runtime_error("Media Foundation set its stream error flag.");
        if (flags & MF_SOURCE_READERF_CURRENTMEDIATYPECHANGED) minimumBytes = 0;
        if (sample && timestamp >= oneSecond) {
            if (!minimumBytes) minimumBytes = describeOutput(reader.Get(), outputSubtype);
            if (timestamp <= previousTime) throw std::runtime_error("Frame timestamps did not advance.");
            ComPtr<IMFMediaBuffer> buffer;
            check(sample->ConvertToContiguousBuffer(&buffer), "Access the raw frame buffer");
            BYTE* pixels = nullptr;
            DWORD bytes = 0;
            check(buffer->Lock(&pixels, nullptr, &bytes), "Map the raw frame");
            const bool complete = pixels != nullptr && bytes >= minimumBytes;
            check(buffer->Unlock(), "Unmap the raw frame");
            if (!complete) throw std::runtime_error("The raw frame is shorter than the negotiated image size.");
            std::printf("Frame %u at %.3f s, %lu mapped bytes\n", ++frames,
                        static_cast<double>(timestamp) / oneSecond, static_cast<unsigned long>(bytes));
            previousTime = timestamp;
        }
        if (flags & MF_SOURCE_READERF_ENDOFSTREAM) break;
    }
    if (frames != 3) throw std::runtime_error("Fewer than three frames were observed after the one-second seek.");
    for (const auto* module : {L"HEVCDECODER_STORE.dll", L"hevcdecoder.dll"})
        if (GetModuleHandleW(module)) std::printf("Loaded decoder module: %ls\n", module);
}
} // namespace

int wmain(int argc, wchar_t** argv) {
    if (argc < 2 || argc > 3 || (argc == 3 && std::wcscmp(argv[2], L"--p010") != 0)) {
        std::fputs("Usage: mf_probe.exe <local-video-file> [--p010]\n", stderr);
        return 2;
    }
    bool comStarted = false, mediaStarted = false;
    int status = 1;
    try {
        check(CoInitializeEx(nullptr, COINIT_MULTITHREADED), "Initialize COM");
        comStarted = true;
        check(MFStartup(MF_VERSION), "Start Media Foundation");
        mediaStarted = true;
        probe(argv[1], argc == 3);
        status = 0;
    } catch (const MediaError& error) {
        reportError(error);
    } catch (const std::exception& error) {
        std::fprintf(stderr, "%s\n", error.what());
    }
    if (mediaStarted) MFShutdown();
    if (comStarted) CoUninitialize();
    return status;
}
