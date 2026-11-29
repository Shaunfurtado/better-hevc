#include <windows.h>
#include <mfapi.h>
#include <mfidl.h>
#include <mfreadwrite.h>
#include <mferror.h>
#include <bcrypt.h>
#include <psapi.h>
#include <wrl.h>
#include "HevcTransform.h"
#include <array>
#include <chrono>
#include <cstdio>
using Microsoft::WRL::ComPtr;

static void check(HRESULT hr) {
    if (FAILED(hr))
        throw hr;
}

// Read compressed access units from the container. Only the factory under test
// can produce pictures here; the source reader has conversion disabled.
struct Run {
    ComPtr<IMFTransform> decoder;
    BCRYPT_ALG_HANDLE alg = nullptr;
    BCRYPT_HASH_HANDLE hash = nullptr;
    unsigned frames = 0;
    LONGLONG lastPts = LLONG_MIN;
    UINT32 codedWidth = 0, codedHeight = 0;
    UINT32 visibleWidth = 0, visibleHeight = 0;
    bool visibleOnly = false, wideSamples = false, timing = false;
    using Clock = std::chrono::steady_clock;
    Clock::time_point start, firstFrame;
    ULONGLONG cpuStart = 0;

    static ULONGLONG cpuTicks() {
        FILETIME created{}, exited{}, kernel{}, user{};
        if (!GetProcessTimes(GetCurrentProcess(), &created, &exited, &kernel, &user))
            throw HRESULT_FROM_WIN32(GetLastError());
        auto ticks = [](FILETIME value) {
            return (static_cast<ULONGLONG>(value.dwHighDateTime) << 32) | value.dwLowDateTime;
        };
        return ticks(kernel) + ticks(user);
    }

    void reportTiming() const {
        const auto end = Clock::now();
        const auto ms = [](Clock::duration d) { return std::chrono::duration<double, std::milli>(d).count(); };
        const double total = ms(end - start);
        PROCESS_MEMORY_COUNTERS memory{};
        memory.cb = sizeof(memory);
        if (!GetProcessMemoryInfo(GetCurrentProcess(), &memory, sizeof(memory)))
            throw HRESULT_FROM_WIN32(GetLastError());
        std::printf("{\"frames\":%u,\"format\":\"%s\",\"codedWidth\":%u,\"codedHeight\":%u,"
                    "\"visibleWidth\":%u,\"visibleHeight\":%u,\"firstFrameMs\":%.3f,\"totalMs\":%.3f,"
                    "\"fps\":%.3f,\"clientCpuMs\":%.3f,\"peakClientWorkingSetBytes\":%llu}\n",
                    frames, wideSamples ? "P010" : "NV12", codedWidth, codedHeight, visibleWidth, visibleHeight,
                    ms(firstFrame - start), total, 1000.0 * frames / total, (cpuTicks() - cpuStart) / 10000.0,
                    static_cast<unsigned long long>(memory.PeakWorkingSetSize));
    }
    void setGeometry(IMFMediaType *type) {
        check(MFGetAttributeSize(type, MF_MT_FRAME_SIZE, &codedWidth, &codedHeight));
        visibleWidth = codedWidth;
        visibleHeight = codedHeight;
        MFVideoArea area{};
        for (const GUID &key : {MF_MT_MINIMUM_DISPLAY_APERTURE, MF_MT_GEOMETRIC_APERTURE}) {
            if (SUCCEEDED(type->GetBlob(key, reinterpret_cast<BYTE *>(&area), sizeof(area), nullptr))) {
                if (area.OffsetX.value || area.OffsetX.fract || area.OffsetY.value || area.OffsetY.fract ||
                    area.Area.cx <= 0 || area.Area.cy <= 0 || UINT32(area.Area.cx) > codedWidth ||
                    UINT32(area.Area.cy) > codedHeight || (area.Area.cx | area.Area.cy) % 2) {
                    if (visibleOnly)
                        throw MF_E_INVALIDMEDIATYPE;
                    return;
                }
                visibleWidth = area.Area.cx;
                visibleHeight = area.Area.cy;
                return;
            }
        }
    }
    HRESULT hashBuffer(BYTE *bytes, DWORD size) {
        if (!visibleOnly)
            return BCryptHashData(hash, bytes, size, 0);
        const UINT32 stride = codedWidth * (wideSamples ? 2 : 1);
        const UINT32 rowBytes = visibleWidth * (wideSamples ? 2 : 1);
        if (size != UINT64(stride) * codedHeight * 3 / 2)
            return MF_E_INVALIDMEDIATYPE;
        for (unsigned plane = 0; plane < 2; ++plane) {
            const UINT32 rows = plane ? visibleHeight / 2 : visibleHeight;
            BYTE *first = plane ? bytes + stride * codedHeight : bytes;
            if (stride == rowBytes) {
                HRESULT hr = BCryptHashData(hash, first, rowBytes * rows, 0);
                if (FAILED(hr))
                    return hr;
            } else {
                for (UINT32 y = 0; y < rows; ++y) {
                    HRESULT hr = BCryptHashData(hash, first + y * stride, rowBytes, 0);
                    if (FAILED(hr))
                        return hr;
                }
            }
        }
        return S_OK;
    }
    ~Run() {
        if (hash)
            BCryptDestroyHash(hash);
        if (alg)
            BCryptCloseAlgorithmProvider(alg, 0);
    }
    void pull() {
        for (;;) {
            MFT_OUTPUT_DATA_BUFFER out{};
            DWORD status = 0;
            HRESULT hr = decoder->ProcessOutput(0, 1, &out, &status);
            if (hr == MF_E_TRANSFORM_NEED_MORE_INPUT)
                return;
            check(hr);
            ComPtr<IMFSample> sample;
            sample.Attach(out.pSample);
            if (!sample)
                throw MF_E_INVALID_STREAM_DATA;
            LONGLONG pts;
            check(sample->GetSampleTime(&pts));
            if (pts < lastPts)
                throw MF_E_INVALID_TIMESTAMP;
            lastPts = pts;
            if (timing) {
                DWORD bytes = 0;
                check(sample->GetTotalLength(&bytes));
                const UINT64 required = UINT64(codedWidth) * codedHeight * (wideSamples ? 2 : 1) * 3 / 2;
                if (bytes != required)
                    throw MF_E_INVALID_STREAM_DATA;
                if (!frames)
                    firstFrame = Clock::now();
                ++frames;
                continue;
            }
            ComPtr<IMFMediaBuffer> buf;
            check(sample->ConvertToContiguousBuffer(&buf));
            BYTE *bytes = nullptr;
            DWORD size = 0;
            check(buf->Lock(&bytes, nullptr, &size));
            auto hashed = hashBuffer(bytes, size);
            check(buf->Unlock());
            check(hashed);
            ++frames;
        }
    }
    void file(const wchar_t *path, bool wide) {
        wideSamples = wide;
        if (timing) {
            cpuStart = cpuTicks();
            start = Clock::now();
        } else {
            check(BCryptOpenAlgorithmProvider(&alg, BCRYPT_SHA256_ALGORITHM, nullptr, 0));
            check(BCryptCreateHash(alg, &hash, nullptr, 0, nullptr, 0, 0));
        }
        ComPtr<IMFAttributes> attr;
        check(MFCreateAttributes(&attr, 1));
        check(attr->SetUINT32(MF_READWRITE_DISABLE_CONVERTERS, TRUE));
        ComPtr<IMFSourceReader> r;
        check(MFCreateSourceReaderFromURL(path, attr.Get(), &r));
        const DWORD stream = MF_SOURCE_READER_FIRST_VIDEO_STREAM;
        check(r->SetStreamSelection(MF_SOURCE_READER_ALL_STREAMS, FALSE));
        check(r->SetStreamSelection(stream, TRUE));
        ComPtr<IMFMediaType> in;
        check(r->GetNativeMediaType(stream, 0, &in));
        check(r->SetCurrentMediaType(stream, nullptr, in.Get()));
        check(CreateHevcTransform(&decoder));
        check(decoder->SetInputType(0, in.Get(), 0));
        ComPtr<IMFMediaType> out;
        for (DWORD i = 0; i < 2; ++i) {
            out.Reset();
            check(decoder->GetOutputAvailableType(0, i, &out));
            GUID sub{};
            check(out->GetGUID(MF_MT_SUBTYPE, &sub));
            if (sub == (wide ? MFVideoFormat_P010 : MFVideoFormat_NV12))
                break;
        }
        check(decoder->SetOutputType(0, out.Get(), 0));
        setGeometry(out.Get());
        check(decoder->ProcessMessage(MFT_MESSAGE_COMMAND_FLUSH, 0));
        check(decoder->ProcessMessage(MFT_MESSAGE_NOTIFY_BEGIN_STREAMING, 0));
        check(decoder->ProcessMessage(MFT_MESSAGE_NOTIFY_START_OF_STREAM, 0));
        for (;;) {
            ComPtr<IMFSample> compressed;
            DWORD flags = 0;
            check(r->ReadSample(stream, 0, nullptr, &flags, nullptr, &compressed));
            if (flags & MF_SOURCE_READERF_ERROR)
                throw E_FAIL;
            if (compressed) {
                check(decoder->ProcessInput(0, compressed.Get(), 0));
                pull();
            }
            if (flags & MF_SOURCE_READERF_ENDOFSTREAM)
                break;
        }
        check(decoder->ProcessMessage(MFT_MESSAGE_NOTIFY_END_OF_STREAM, 0));
        check(decoder->ProcessMessage(MFT_MESSAGE_COMMAND_DRAIN, 0));
        pull();
        if (!frames)
            throw MF_E_INVALID_STREAM_DATA;
        if (timing) {
            reportTiming();
            return;
        }
        std::array<BYTE, 32> digest{};
        check(BCryptFinishHash(hash, digest.data(), DWORD(digest.size()), 0));
        UINT32 width = 0, height = 0;
        check(MFGetAttributeSize(out.Get(), MF_MT_FRAME_SIZE, &width, &height));
        std::printf("frames=%u size=%ux%u format=%s sha256=", frames, width, height,
                    wide ? "P010" : "NV12");
        for (auto value : digest)
            std::printf("%02x", value);
        if (visibleOnly)
            std::printf(" visible=%ux%u", visibleWidth, visibleHeight);
        std::putchar('\n');
    }
};
int wmain(int argc, wchar_t **argv) {
    if (argc < 2 || argc > 5)
        return 2;
    bool wide = false, visible = false, timing = false;
    for (int i = 2; i < argc; ++i) {
        if (!wcscmp(argv[i], L"--p010"))
            wide = true;
        else if (!wcscmp(argv[i], L"--timing"))
            timing = true;
        else if (!wcscmp(argv[i], L"--visible"))
            visible = true;
        else
            return 2;
    }
    if (FAILED(CoInitializeEx(nullptr, COINIT_MULTITHREADED)))
        return 1;
    HRESULT startup = MFStartup(MF_VERSION);
    int code = 1;
    if (SUCCEEDED(startup)) {
        try {
            Run test;
            test.visibleOnly = visible;
            test.timing = timing;
            test.file(argv[1], wide);
            code = 0;
        } catch (HRESULT hr) {
            std::fprintf(stderr, "Decode failed (0x%08lX)\n", hr);
        }
        MFShutdown();
    }
    CoUninitialize();
    return code;
}
