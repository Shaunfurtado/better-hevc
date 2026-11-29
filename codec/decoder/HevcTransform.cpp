#define NOMINMAX
#include <windows.h>
#include <mfapi.h>
#include <mferror.h>
#include <mfidl.h>
#include <wrl.h>
#include <libde265/de265.h>
#include "HevcTransform.h"
#include <algorithm>
#include <array>
#include <atomic>
#include <cstdint>
#include <cstring>
#include <memory>
#include <mutex>
#include <vector>

using Microsoft::WRL::ComPtr;
namespace {
std::atomic<unsigned> liveTransforms{0};
constexpr DWORD maxPacket = 32u * 1024 * 1024;
constexpr UINT32 maxPixels = 4096u * 2304;
constexpr HRESULT badStream = MF_E_INVALID_STREAM_DATA;
using Decoder = std::unique_ptr<de265_decoder_context, decltype(&de265_free_decoder)>;

struct BufferLock {
    IMFMediaBuffer *buffer;
    BYTE *bytes = nullptr;
    DWORD capacity = 0, used = 0;
    explicit BufferLock(IMFMediaBuffer *value) : buffer(value) {}
    HRESULT lock() { return buffer->Lock(&bytes, &capacity, &used); }
    ~BufferLock() {
        if (bytes)
            buffer->Unlock();
    }
};

bool annexB(const BYTE *p, size_t size) {
    size_t offset = 0;
    while (offset < size && p[offset] == 0)
        ++offset;
    return offset >= 2 && offset < size && p[offset] == 1;
}

HRESULT pushNal(de265_decoder_context *decoder, const BYTE *bytes, size_t size, LONGLONG pts) {
    if (size < 2 || size > maxPacket)
        return badStream;
    return de265_isOK(de265_push_NAL(decoder, bytes, static_cast<int>(size), pts, nullptr)) ? S_OK
                                                                                            : badStream;
}

// Windows usually delivers Annex B. Also accept an hvcC decoder configuration
// record and its matching length-prefixed samples from compatible demuxers.
HRESULT configure(de265_decoder_context *ctx, const std::vector<BYTE> &data, unsigned &prefix) {
    prefix = 0;
    if (data.empty())
        return S_OK;
    if (annexB(data.data(), data.size())) {
        if (!de265_isOK(de265_push_data(ctx, data.data(), static_cast<int>(data.size()), 0, nullptr)))
            return badStream;
        de265_push_end_of_NAL(ctx);
        return S_OK;
    }
    if (data.size() < 23 || data[0] != 1)
        return badStream;
    prefix = 1 + (data[21] & 3);
    size_t pos = 23;
    for (unsigned i = 0; i < data[22]; ++i) {
        if (data.size() - pos < 3)
            return badStream;
        unsigned count = (data[pos + 1] << 8) | data[pos + 2];
        pos += 3;
        for (unsigned j = 0; j < count; ++j) {
            if (data.size() - pos < 2)
                return badStream;
            size_t size = (data[pos] << 8) | data[pos + 1];
            pos += 2;
            if (size > data.size() - pos || FAILED(pushNal(ctx, data.data() + pos, size, 0)))
                return badStream;
            pos += size;
        }
    }
    return pos == data.size() ? S_OK : badStream;
}

HRESULT enqueue(de265_decoder_context *ctx, const BYTE *bytes, DWORD size, unsigned prefix, LONGLONG pts) {
    if (!size || size > maxPacket)
        return badStream;
    bool lengthCoded = prefix != 0;
    if (lengthCoded) {
        // A legal four-byte length such as 0x00000120 also starts like Annex B.
        size_t pos = 0;
        while (pos < size) {
            if (size - pos < prefix) {
                lengthCoded = false;
                break;
            }
            UINT32 length = 0;
            for (unsigned i = 0; i < prefix; ++i)
                length = (length << 8) | bytes[pos++];
            if (length < 2 || length > size - pos) {
                lengthCoded = false;
                break;
            }
            pos += length;
        }
    }
    if (!lengthCoded) {
        if (!annexB(bytes, size) || !de265_isOK(de265_push_data(ctx, bytes, size, pts, nullptr)))
            return badStream;
    } else {
        size_t pos = 0;
        while (pos < size) {
            if (size - pos < prefix)
                return badStream;
            UINT32 length = 0;
            for (unsigned j = 0; j < prefix; ++j)
                length = (length << 8) | bytes[pos++];
            if (length > size - pos || FAILED(pushNal(ctx, bytes + pos, length, pts)))
                return badStream;
            pos += length;
        }
    }
    // "end_of_frame" flushes libde265's reorder buffer, which would present B
    // pictures in decode order. Only drain flushes pictures between keyframes.
    de265_push_end_of_NAL(ctx);
    return S_OK;
}

struct Size {
    UINT32 width = 0, height = 0;
    DWORD bytes(bool p010) const { return width * height * 3 / 2 * (p010 ? 2 : 1); }
};
HRESULT dimensions(IMFMediaType *type, Size &s) {
    HRESULT hr = MFGetAttributeSize(type, MF_MT_FRAME_SIZE, &s.width, &s.height);
    if (FAILED(hr) || !s.width || !s.height || (s.width | s.height) % 2 || s.width > 8192 ||
        s.height > 8192 || UINT64(s.width) * s.height > maxPixels)
        return MF_E_INVALIDMEDIATYPE;
    return S_OK;
}

struct Plane {
    const BYTE *bytes;
    int pitch;
};
using Planes = std::array<Plane, 3>;

// libde265 exposes the visible crop separately from the coded output size.
// Validate all three visible planes before mapping them into a Windows sample.
bool getPlanes(const de265_image *pic, int w, int h, int depth, bool fullChroma, Planes &planes) {
    for (int i = 0; i < 3; ++i) {
        const int divisor = i == 0 || fullChroma ? 1 : 2;
        if (de265_get_image_width(pic, i) != w / divisor || de265_get_image_height(pic, i) != h / divisor ||
            de265_get_bits_per_pixel(pic, i) != depth)
            return false;
        planes[i].bytes = de265_get_image_plane(pic, i, &planes[i].pitch);
        if (!planes[i].bytes || planes[i].pitch < w / divisor * (depth == 8 ? 1 : 2))
            return false;
    }
    return true;
}

// NV12 and P010 use interleaved half-resolution chroma. For 4:4:4 input,
// average the corresponding 2x2 chroma block before the output conversion.
template <class S, class D>
void copyPicture(const Planes &planes, BYTE *bytes, Size size, int w, int h, int inputDepth,
                 bool fullChroma) {
    const int stride = size.width;
    auto dst = reinterpret_cast<D *>(bytes);
    if (w != int(size.width) || h != int(size.height)) {
        std::fill_n(dst, size_t(stride) * size.height, D(0));
        std::fill_n(dst + size_t(stride) * size.height, size_t(stride) * size.height / 2,
                    sizeof(D) == 2 ? D(32768) : D(128));
    }
    auto convert = [inputDepth](S value) -> D {
        if (sizeof(D) == 2)
            return D(unsigned(value) << (16 - inputDepth));
        return D(unsigned(value) >> (inputDepth - 8));
    };
    for (int y = 0; y < h; ++y) {
        const auto row = reinterpret_cast<const S *>(planes[0].bytes + size_t(y) * planes[0].pitch);
        D *out = dst + size_t(y) * stride;
        if (sizeof(S) == 1 && sizeof(D) == 1)
            std::memcpy(out, row, w);
        else
            for (int x = 0; x < w; ++x)
                out[x] = convert(row[x]);
    }
    dst += size_t(stride) * size.height;
    for (int y = 0; y < h / 2; ++y) {
        const int sourceY = fullChroma ? 2 * y : y;
        const auto u = reinterpret_cast<const S *>(planes[1].bytes + size_t(sourceY) * planes[1].pitch);
        const auto v = reinterpret_cast<const S *>(planes[2].bytes + size_t(sourceY) * planes[2].pitch);
        D *out = dst + size_t(y) * stride;
        if (fullChroma) {
            const auto nextU =
                reinterpret_cast<const S *>(planes[1].bytes + size_t(sourceY + 1) * planes[1].pitch);
            const auto nextV =
                reinterpret_cast<const S *>(planes[2].bytes + size_t(sourceY + 1) * planes[2].pitch);
            for (int x = 0; x < w; x += 2) {
                out[x] = convert(S((u[x] + u[x + 1] + nextU[x] + nextU[x + 1] + 2) / 4));
                out[x + 1] = convert(S((v[x] + v[x + 1] + nextV[x] + nextV[x + 1] + 2) / 4));
            }
            continue;
        }
        for (int x = 0; x < w / 2; ++x) {
            out[2 * x] = convert(u[x]);
            out[2 * x + 1] = convert(v[x]);
        }
    }
}

class Transform final
    : public Microsoft::WRL::RuntimeClass<Microsoft::WRL::RuntimeClassFlags<Microsoft::WRL::ClassicCom>,
                                          IMFTransform, Microsoft::WRL::FtmBase> {
    // First member is destroyed last, after worker threads and buffers.
    struct Lifetime {
        Lifetime() { ++liveTransforms; }
        ~Lifetime() { --liveTransforms; }
    } lifetime;
    std::mutex gate;
    ComPtr<IMFMediaType> input, output;
    Decoder decoder{nullptr, de265_free_decoder};
    std::vector<BYTE> headers;
    unsigned lengthPrefix = 0;
    Size size;
    bool tenBit = false, draining = false, discontinuity = true;
    struct Timing {
        LONGLONG pts = 0, duration = 0;
        bool valid = false;
    };
    std::array<Timing, 64> timings{};
    unsigned timingIndex = 0;
    LONGLONG nominalDuration = 0;

    HRESULT reset() {
        decoder.reset();
        draining = false;
        discontinuity = true;
        timings = {};
        timingIndex = 0;
        if (!input || !output)
            return S_OK;
        decoder.reset(de265_new_decoder());
        if (!decoder)
            return E_OUTOFMEMORY;
        auto limits = de265_get_security_limits(decoder.get());
        limits->max_image_size_pixels = maxPixels;
        limits->max_NAL_size_bytes = maxPacket;
        DWORD workerLimit = 8;
        if (!tenBit && UINT64(size.width) * size.height >= UINT64(3840) * 2160 &&
            MFGetAttributeUINT32(input.Get(), MF_MT_MPEG2_PROFILE, 0) == 1) {
            // 4K Main benefited from additional WPP workers on AC. The Main 10
            // gain was small relative to its extra CPU time at the same cap.
            SYSTEM_POWER_STATUS power{};
            if (GetSystemPowerStatus(&power) && power.ACLineStatus == 1)
                workerLimit = 16;
        }
        const int threads = std::min(workerLimit, GetActiveProcessorCount(ALL_PROCESSOR_GROUPS));
        if (threads > 1 && !de265_isOK(de265_start_worker_threads(decoder.get(), threads))) {
            decoder.reset();
            return E_FAIL;
        }
        HRESULT hr = configure(decoder.get(), headers, lengthPrefix);
        if (FAILED(hr))
            decoder.reset();
        return hr;
    }

    HRESULT pump() {
        while (!de265_peek_next_picture(decoder.get())) {
            int more = 0;
            auto result = de265_decode(decoder.get(), &more);
            if (result == DE265_ERROR_WAITING_FOR_INPUT_DATA)
                break;
            if (!de265_isOK(result))
                return badStream;
            if (!more)
                break;
        }
        return S_OK;
    }

    HRESULT offer(bool wide, IMFMediaType **result) {
        ComPtr<IMFMediaType> t;
        HRESULT hr = MFCreateMediaType(&t);
        if (FAILED(hr))
            return hr;
        // Preserve colorimetry, clean aperture, aspect ratio, rotation and timing.
        for (const GUID &key :
             {MF_MT_FRAME_RATE, MF_MT_PIXEL_ASPECT_RATIO, MF_MT_VIDEO_PRIMARIES, MF_MT_TRANSFER_FUNCTION,
              MF_MT_YUV_MATRIX, MF_MT_VIDEO_NOMINAL_RANGE, MF_MT_MINIMUM_DISPLAY_APERTURE,
              MF_MT_GEOMETRIC_APERTURE, MF_MT_VIDEO_ROTATION}) {
            PROPVARIANT v{};
            if (SUCCEEDED(input->GetItem(key, &v))) {
                hr = t->SetItem(key, v);
                PropVariantClear(&v);
                if (FAILED(hr))
                    return hr;
            }
        }
        if (FAILED(hr = t->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video)) ||
            FAILED(hr = t->SetGUID(MF_MT_SUBTYPE, wide ? MFVideoFormat_P010 : MFVideoFormat_NV12)) ||
            FAILED(hr = MFSetAttributeSize(t.Get(), MF_MT_FRAME_SIZE, size.width, size.height)) ||
            FAILED(hr = t->SetUINT32(MF_MT_DEFAULT_STRIDE, size.width * (wide ? 2 : 1))) ||
            FAILED(hr = t->SetUINT32(MF_MT_INTERLACE_MODE, MFVideoInterlace_Progressive)) ||
            FAILED(hr = t->SetUINT32(MF_MT_FIXED_SIZE_SAMPLES, TRUE)) ||
            FAILED(hr = t->SetUINT32(MF_MT_ALL_SAMPLES_INDEPENDENT, TRUE)) ||
            FAILED(hr = t->SetUINT32(MF_MT_SAMPLE_SIZE, size.bytes(wide))))
            return hr;
        return t.CopyTo(result);
    }

  public:
    STDMETHODIMP GetStreamLimits(DWORD *a, DWORD *b, DWORD *c, DWORD *d) override {
        if (!a || !b || !c || !d)
            return E_POINTER;
        *a = *b = *c = *d = 1;
        return S_OK;
    }
    STDMETHODIMP GetStreamCount(DWORD *a, DWORD *b) override {
        if (!a || !b)
            return E_POINTER;
        *a = *b = 1;
        return S_OK;
    }
    STDMETHODIMP GetStreamIDs(DWORD, DWORD *, DWORD, DWORD *) override { return E_NOTIMPL; }
    STDMETHODIMP GetInputStreamInfo(DWORD id, MFT_INPUT_STREAM_INFO *info) override {
        if (id)
            return MF_E_INVALIDSTREAMNUMBER;
        if (!info)
            return E_POINTER;
        *info = {};
        info->dwFlags = MFT_INPUT_STREAM_WHOLE_SAMPLES | MFT_INPUT_STREAM_SINGLE_SAMPLE_PER_BUFFER |
                        MFT_INPUT_STREAM_DOES_NOT_ADDREF;
        return S_OK;
    }
    STDMETHODIMP GetOutputStreamInfo(DWORD id, MFT_OUTPUT_STREAM_INFO *info) override {
        if (id)
            return MF_E_INVALIDSTREAMNUMBER;
        if (!info)
            return E_POINTER;
        std::lock_guard<std::mutex> lock(gate);
        *info = {};
        info->dwFlags = MFT_OUTPUT_STREAM_WHOLE_SAMPLES | MFT_OUTPUT_STREAM_FIXED_SAMPLE_SIZE |
                        MFT_OUTPUT_STREAM_SINGLE_SAMPLE_PER_BUFFER | MFT_OUTPUT_STREAM_PROVIDES_SAMPLES;
        info->cbSize = output ? size.bytes(tenBit) : 0;
        return S_OK;
    }
    STDMETHODIMP GetAttributes(IMFAttributes **) override { return E_NOTIMPL; }
    STDMETHODIMP GetInputStreamAttributes(DWORD, IMFAttributes **) override { return E_NOTIMPL; }
    STDMETHODIMP GetOutputStreamAttributes(DWORD, IMFAttributes **) override { return E_NOTIMPL; }
    STDMETHODIMP DeleteInputStream(DWORD) override { return E_NOTIMPL; }
    STDMETHODIMP AddInputStreams(DWORD, DWORD *) override { return E_NOTIMPL; }
    STDMETHODIMP GetInputAvailableType(DWORD id, DWORD index, IMFMediaType **t) override {
        if (id)
            return MF_E_INVALIDSTREAMNUMBER;
        if (!t)
            return E_POINTER;
        *t = nullptr;
        if (index)
            return MF_E_NO_MORE_TYPES;
        ComPtr<IMFMediaType> mt;
        HRESULT hr = MFCreateMediaType(&mt);
        if (FAILED(hr) || FAILED(hr = mt->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video)) ||
            FAILED(hr = mt->SetGUID(MF_MT_SUBTYPE, MFVideoFormat_HEVC)))
            return hr;
        return mt.CopyTo(t);
    }
    STDMETHODIMP GetOutputAvailableType(DWORD id, DWORD index, IMFMediaType **t) override {
        if (id)
            return MF_E_INVALIDSTREAMNUMBER;
        if (!t)
            return E_POINTER;
        *t = nullptr;
        std::lock_guard<std::mutex> lock(gate);
        if (!input)
            return MF_E_TRANSFORM_TYPE_NOT_SET;
        if (index > 1)
            return MF_E_NO_MORE_TYPES;
        bool preferWide = MFGetAttributeUINT32(input.Get(), MF_MT_MPEG2_PROFILE, 1) == 2;
        return offer(preferWide != (index == 1), t);
    }
    STDMETHODIMP SetInputType(DWORD id, IMFMediaType *t, DWORD flags) override {
        if (id)
            return MF_E_INVALIDSTREAMNUMBER;
        if (flags & ~MFT_SET_TYPE_TEST_ONLY)
            return E_INVALIDARG;
        std::lock_guard<std::mutex> lock(gate);
        GUID major{}, sub{};
        Size newSize;
        if (t) {
            const UINT32 mode = MFGetAttributeUINT32(t, MF_MT_INTERLACE_MODE, MFVideoInterlace_Unknown);
            if (mode != MFVideoInterlace_Unknown && mode != MFVideoInterlace_Progressive)
                return MF_E_INVALIDMEDIATYPE;
        }
        if (t && (FAILED(t->GetGUID(MF_MT_MAJOR_TYPE, &major)) || major != MFMediaType_Video ||
                  FAILED(t->GetGUID(MF_MT_SUBTYPE, &sub)) || sub != MFVideoFormat_HEVC ||
                  FAILED(dimensions(t, newSize))))
            return MF_E_INVALIDMEDIATYPE;
        if (flags)
            return S_OK;
        std::vector<BYTE> config;
        UINT32 count = 0;
        if (t && SUCCEEDED(t->GetBlobSize(MF_MT_MPEG_SEQUENCE_HEADER, &count)) && count) {
            if (count > maxPacket)
                return MF_E_INVALIDMEDIATYPE;
            try {
                config.resize(count);
            } catch (const std::bad_alloc &) {
                return E_OUTOFMEMORY;
            }
            HRESULT hr = t->GetBlob(MF_MT_MPEG_SEQUENCE_HEADER, config.data(), count, nullptr);
            if (FAILED(hr))
                return hr;
        }
        headers.swap(config);
        input = t;
        output.Reset();
        size = newSize;
        UINT32 n = 0, d = 0;
        nominalDuration =
            t && SUCCEEDED(MFGetAttributeRatio(t, MF_MT_FRAME_RATE, &n, &d)) && n ? 10000000LL * d / n : 0;
        return reset();
    }
    STDMETHODIMP SetOutputType(DWORD id, IMFMediaType *t, DWORD flags) override {
        if (id)
            return MF_E_INVALIDSTREAMNUMBER;
        if (flags & ~MFT_SET_TYPE_TEST_ONLY)
            return E_INVALIDARG;
        std::lock_guard<std::mutex> lock(gate);
        if (t && !input)
            return MF_E_TRANSFORM_TYPE_NOT_SET;
        GUID major{}, sub{};
        Size requested;
        if (t &&
            (FAILED(t->GetGUID(MF_MT_MAJOR_TYPE, &major)) || major != MFMediaType_Video ||
             FAILED(t->GetGUID(MF_MT_SUBTYPE, &sub)) ||
             (sub != MFVideoFormat_NV12 && sub != MFVideoFormat_P010) || FAILED(dimensions(t, requested)) ||
             requested.width != size.width || requested.height != size.height ||
             MFGetAttributeUINT32(t, MF_MT_DEFAULT_STRIDE,
                                  size.width * (sub == MFVideoFormat_P010 ? 2 : 1)) !=
                 size.width * (sub == MFVideoFormat_P010 ? 2 : 1)))
            return MF_E_INVALIDMEDIATYPE;
        if (flags)
            return S_OK;
        tenBit = sub == MFVideoFormat_P010;
        output = t;
        return reset();
    }
    STDMETHODIMP GetInputCurrentType(DWORD id, IMFMediaType **t) override { return current(id, t, true); }
    STDMETHODIMP GetOutputCurrentType(DWORD id, IMFMediaType **t) override { return current(id, t, false); }
    HRESULT current(DWORD id, IMFMediaType **t, bool in) {
        if (id)
            return MF_E_INVALIDSTREAMNUMBER;
        if (!t)
            return E_POINTER;
        *t = nullptr;
        std::lock_guard<std::mutex> lock(gate);
        const auto &type = in ? input : output;
        return type ? type.CopyTo(t) : MF_E_TRANSFORM_TYPE_NOT_SET;
    }
    STDMETHODIMP GetInputStatus(DWORD id, DWORD *flags) override {
        if (id)
            return MF_E_INVALIDSTREAMNUMBER;
        if (!flags)
            return E_POINTER;
        std::lock_guard<std::mutex> lock(gate);
        *flags = decoder && !draining && !de265_peek_next_picture(decoder.get())
                     ? MFT_INPUT_STATUS_ACCEPT_DATA
                     : 0;
        return S_OK;
    }
    STDMETHODIMP GetOutputStatus(DWORD *flags) override {
        if (!flags)
            return E_POINTER;
        std::lock_guard<std::mutex> lock(gate);
        *flags = decoder && de265_peek_next_picture(decoder.get()) ? MFT_OUTPUT_STATUS_SAMPLE_READY : 0;
        return S_OK;
    }
    STDMETHODIMP SetOutputBounds(LONGLONG, LONGLONG) override { return E_NOTIMPL; }
    STDMETHODIMP ProcessEvent(DWORD, IMFMediaEvent *) override { return E_NOTIMPL; }
    STDMETHODIMP ProcessMessage(MFT_MESSAGE_TYPE msg, ULONG_PTR) override {
        std::lock_guard<std::mutex> lock(gate);
        if (msg == MFT_MESSAGE_COMMAND_FLUSH || (msg == MFT_MESSAGE_NOTIFY_START_OF_STREAM && draining))
            return reset();
        if (msg == MFT_MESSAGE_COMMAND_DRAIN && decoder && !draining) {
            draining = true;
            if (!de265_isOK(de265_flush_data(decoder.get())))
                return badStream;
            return pump();
        }
        if (msg == MFT_MESSAGE_SET_D3D_MANAGER)
            return E_NOTIMPL;
        return S_OK;
    }
    STDMETHODIMP ProcessInput(DWORD id, IMFSample *sample, DWORD flags) override {
        if (id)
            return MF_E_INVALIDSTREAMNUMBER;
        if (!sample)
            return E_POINTER;
        if (flags)
            return E_INVALIDARG;
        std::lock_guard<std::mutex> lock(gate);
        if (!decoder)
            return MF_E_TRANSFORM_TYPE_NOT_SET;
        if (draining || de265_peek_next_picture(decoder.get()))
            return MF_E_NOTACCEPTING;
        if (MFGetAttributeUINT32(sample, MFSampleExtension_Discontinuity, FALSE)) {
            HRESULT hr = reset();
            if (FAILED(hr))
                return hr;
        }
        LONGLONG pts, duration = nominalDuration;
        HRESULT hr = sample->GetSampleTime(&pts);
        if (FAILED(hr))
            return hr;
        LONGLONG actual = 0;
        if (SUCCEEDED(sample->GetSampleDuration(&actual)) && actual > 0)
            duration = actual;
        DWORD total = 0;
        if (FAILED(hr = sample->GetTotalLength(&total)))
            return hr;
        if (!total || total > maxPacket)
            return badStream;
        ComPtr<IMFMediaBuffer> buffer;
        if (FAILED(hr = sample->ConvertToContiguousBuffer(&buffer)))
            return hr;
        BufferLock view(buffer.Get());
        if (FAILED(hr = view.lock()))
            return hr;
        hr = enqueue(decoder.get(), view.bytes, view.used, lengthPrefix, pts);
        if (SUCCEEDED(hr)) {
            timings[timingIndex++ % timings.size()] = {pts, duration, true};
            hr = pump();
        }
        if (FAILED(hr))
            reset();
        return hr;
    }
    STDMETHODIMP ProcessOutput(DWORD flags, DWORD count, MFT_OUTPUT_DATA_BUFFER *data,
                               DWORD *status) override {
        if (!data || !status)
            return E_POINTER;
        if (flags || count != 1 || data->dwStreamID || data->pSample)
            return E_INVALIDARG;
        std::lock_guard<std::mutex> lock(gate);
        if (!decoder)
            return MF_E_TRANSFORM_TYPE_NOT_SET;
        *status = 0;
        data->dwStatus = 0;
        data->pEvents = nullptr;
        HRESULT hr = pump();
        if (FAILED(hr))
            return hr;
        const auto pic = de265_peek_next_picture(decoder.get());
        if (!pic)
            return MF_E_TRANSFORM_NEED_MORE_INPUT;
        int w = de265_get_image_width(pic, 0), h = de265_get_image_height(pic, 0);
        int bits = de265_get_bits_per_pixel(pic, 0);
        const auto chroma = de265_get_chroma_format(pic);
        const bool fullChroma = chroma == de265_chroma_444;
        Planes planes{};
        if ((chroma != de265_chroma_420 && !fullChroma) || (bits != 8 && bits != 10) || w <= 0 || h <= 0 ||
            (w | h) % 2 || UINT32(w) > size.width || UINT32(h) > size.height ||
            !getPlanes(pic, w, h, bits, fullChroma, planes))
            return MF_E_INVALIDMEDIATYPE;
        ComPtr<IMFSample> sample;
        ComPtr<IMFMediaBuffer> buffer;
        DWORD bytes = size.bytes(tenBit);
        if (FAILED(hr = MFCreateSample(&sample)) || FAILED(hr = MFCreateMemoryBuffer(bytes, &buffer)))
            return hr;
        {
            BufferLock view(buffer.Get());
            if (FAILED(hr = view.lock()))
                return hr;
            if (bits == 8 && !tenBit)
                copyPicture<BYTE, BYTE>(planes, view.bytes, size, w, h, 8, fullChroma);
            else if (bits == 8)
                copyPicture<BYTE, UINT16>(planes, view.bytes, size, w, h, 8, fullChroma);
            else if (tenBit)
                copyPicture<UINT16, UINT16>(planes, view.bytes, size, w, h, 10, fullChroma);
            else
                copyPicture<UINT16, BYTE>(planes, view.bytes, size, w, h, 10, fullChroma);
        }
        LONGLONG pts = de265_get_image_PTS(pic), duration = nominalDuration;
        for (auto &record : timings)
            if (record.valid && record.pts == pts) {
                duration = record.duration;
                record.valid = false;
                break;
            }
        if (FAILED(hr = buffer->SetCurrentLength(bytes)) || FAILED(hr = sample->AddBuffer(buffer.Get())) ||
            FAILED(hr = sample->SetSampleTime(pts)) ||
            (duration > 0 && FAILED(hr = sample->SetSampleDuration(duration))) ||
            (discontinuity && FAILED(hr = sample->SetUINT32(MFSampleExtension_Discontinuity, TRUE))))
            return hr;
        discontinuity = false;
        de265_release_next_picture(decoder.get());
        data->pSample = sample.Detach();
        return S_OK;
    }
};
} // namespace

HRESULT CreateHevcTransform(IMFTransform **transform) {
    if (!transform)
        return E_POINTER;
    *transform = nullptr;
    auto decoder = Microsoft::WRL::Make<Transform>();
    return decoder ? decoder.CopyTo(transform) : E_OUTOFMEMORY;
}

bool HevcTransformsAlive() noexcept { return liveTransforms.load() != 0; }
