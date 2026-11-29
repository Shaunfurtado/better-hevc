#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <shlobj.h>
#include <shobjidl.h>
#include <thumbcache.h>
#include <shlwapi.h>
#include <cstdio>
#include <algorithm>
#include <chrono>
#include <vector>
#include <wrl/client.h>

using Microsoft::WRL::ComPtr;
enum class Extraction { Normal, Force, Cached };
static HRESULT thumbnail(PCWSTR file, Extraction mode, HBITMAP *out) {
    if (mode != Extraction::Normal) {
        ComPtr<IShellItem> item;
        HRESULT result = SHCreateItemFromParsingName(file, nullptr, IID_PPV_ARGS(&item));
        if (FAILED(result)) return result;
        ComPtr<IThumbnailCache> cache;
        result = CoCreateInstance(CLSID_LocalThumbnailCache, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&cache));
        if (FAILED(result)) return result;
        ComPtr<ISharedBitmap> image;
        const WTS_FLAGS flags = mode == Extraction::Force ? WTS_FORCEEXTRACTION : WTS_INCACHEONLY;
        result = cache->GetThumbnail(item.Get(), 256, flags, &image, nullptr, nullptr);
        if (FAILED(result)) return result;
        return image->Detach(out);
    }
    ComPtr<IShellItemImageFactory> item;
    HRESULT result = SHCreateItemFromParsingName(file, nullptr, IID_PPV_ARGS(&item));
    if (FAILED(result)) return result;
    SIZE size{256,256};
    return item->GetImage(size, SIIGBF_THUMBNAILONLY, out);
}

static HRESULT timed(PCWSTR file, Extraction mode, double& elapsed) {
    HBITMAP bitmap = nullptr;
    const auto start = std::chrono::steady_clock::now();
    const HRESULT result = thumbnail(file, mode, &bitmap);
    elapsed = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - start).count();
    if (bitmap) DeleteObject(bitmap);
    return SUCCEEDED(result) && !bitmap ? E_UNEXPECTED : result;
}

static int benchmark(PCWSTR file) {
    double first = 0;
    if (FAILED(timed(file, Extraction::Force, first))) return 1;
    std::printf("First forced 256px extraction, ms: %.3f\n", first);
    for (auto mode : {Extraction::Force, Extraction::Cached}) {
        std::vector<double> samples(20);
        for (double& sample : samples) {
            const HRESULT result = timed(file,mode,sample);
            if (FAILED(result)) {
                std::printf("Thumbnail benchmark failed, HRESULT 0x%08lx\n",static_cast<unsigned long>(result));
                return 1;
            }
        }
        std::sort(samples.begin(),samples.end());
        std::printf("%s n=20, ms p50=%.3f p95=%.3f max=%.3f\n",
            mode == Extraction::Force ? "Force extraction" : "Cache only",
            (samples[9]+samples[10])/2.0, samples[18], samples.back());
    }
    return 0;
}

int wmain(int argc, wchar_t **argv) {
    if (argc != 2 && argc != 3) return 2;
    if (FAILED(CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED))) return 3;
    if (argc == 3 && wcscmp(argv[2],L"--benchmark") == 0) {
        const int result = benchmark(argv[1]);
        CoUninitialize();
        return result;
    }
    if (argc == 3 && wcscmp(argv[2],L"--force") != 0) { CoUninitialize(); return 2; }
    HBITMAP bitmap = nullptr;
    HRESULT result = thumbnail(argv[1], argc == 3 ? Extraction::Force : Extraction::Normal, &bitmap);
    if (FAILED(result) || !bitmap) {
        std::printf("No thumbnail, HRESULT 0x%08lx\n", static_cast<unsigned long>(result));
        CoUninitialize();
        return 1;
    }
    BITMAP info{};
    GetObjectW(bitmap, sizeof(info), &info);
    BITMAPINFO header{};
    header.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
    header.bmiHeader.biWidth = info.bmWidth;
    header.bmiHeader.biHeight = -info.bmHeight;
    header.bmiHeader.biPlanes = 1;
    header.bmiHeader.biBitCount = 32;
    header.bmiHeader.biCompression = BI_RGB;
    std::vector<DWORD> pixels(static_cast<size_t>(info.bmWidth)*info.bmHeight);
    HDC screen = GetDC(nullptr);
    int rows = GetDIBits(screen, bitmap, 0, info.bmHeight, pixels.data(), &header, DIB_RGB_COLORS);
    ReleaseDC(nullptr, screen);
    DeleteObject(bitmap);
    CoUninitialize();
    if (rows != info.bmHeight) return 4;
    auto mid = static_cast<size_t>(info.bmHeight/2)*info.bmWidth;
    DWORD left = pixels[mid + info.bmWidth/4];
    DWORD right = pixels[mid + 3*info.bmWidth/4];
    std::printf("Thumbnail %ld x %ld; left %06lx; right %06lx\n", info.bmWidth, info.bmHeight,
        static_cast<unsigned long>(left & 0xffffff), static_cast<unsigned long>(right & 0xffffff));
    const bool red = ((left >> 16) & 255) > 160 && (left & 255) < 70;
    const bool blue = (right & 255) > 160 && ((right >> 16) & 255) < 70;
    return red && blue ? 0 : 5;
}
