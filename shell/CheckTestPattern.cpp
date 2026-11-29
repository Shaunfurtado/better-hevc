#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <shlobj.h>
#include <shobjidl.h>
#include <thumbcache.h>
#include <propsys.h>
#include <shlwapi.h>
#include <cstdio>
#include <algorithm>
#include <chrono>
#include <vector>
#include <string>
#include <wrl/client.h>
#include <mfapi.h>
#include <mfidl.h>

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

static constexpr wchar_t productId[]=L"{8119A163-FC83-4D02-B110-8CCCE6ABAFD5}";
static void diagnoseProvider(PCWSTR file) {
    CLSID id{};
    CLSIDFromString(productId,&id);
    ComPtr<IThumbnailProvider> provider;
    HRESULT hr=CoCreateInstance(id,nullptr,CLSCTX_INPROC_SERVER,IID_PPV_ARGS(&provider));
    std::printf("Direct per-user thumbnail COM activation: 0x%08lx\n",static_cast<unsigned long>(hr));
    if (FAILED(hr)) return;
    ComPtr<IInitializeWithStream> init;
    ComPtr<IStream> stream;
    hr=provider.As(&init);
    if (SUCCEEDED(hr)) hr=SHCreateStreamOnFileEx(file,STGM_READ|STGM_SHARE_DENY_WRITE,0,FALSE,nullptr,&stream);
    if (SUCCEEDED(hr)) hr=init->Initialize(stream.Get(),STGM_READ);
    HBITMAP bitmap=nullptr;
    WTS_ALPHATYPE alpha{};
    if (SUCCEEDED(hr)) hr=provider->GetThumbnail(256,&bitmap,&alpha);
    std::printf("Direct IInitializeWithStream and GetThumbnail: 0x%08lx, bitmap present=%s\n",
        static_cast<unsigned long>(hr),bitmap ? "yes" : "no");
    if (bitmap) DeleteObject(bitmap);
}

int wmain(int argc, wchar_t **argv) {
    if (argc != 2 && argc != 3) return 2;
    if (FAILED(CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED))) return 3;
    if (argc == 2 && wcscmp(argv[1],L"--clean-inventory") == 0) {
        ComPtr<IThumbnailCache> cache;
        HRESULT hr = CoCreateInstance(CLSID_LocalThumbnailCache,nullptr,CLSCTX_INPROC_SERVER,IID_PPV_ARGS(&cache));
        if (FAILED(hr)) {
            std::printf("Windows Shell thumbnail cache unavailable (HRESULT 0x%08lx).\n", static_cast<unsigned long>(hr));
            return 77;
        }
        if (FAILED(MFStartup(MF_VERSION))) return 3;
        MFT_REGISTER_TYPE_INFO input{MFMediaType_Video,MFVideoFormat_HEVC};
        IMFActivate** list = nullptr;
        UINT32 count=0;
        hr = MFTEnumEx(MFT_CATEGORY_VIDEO_DECODER,MFT_ENUM_FLAG_ALL,&input,nullptr,&list,&count);
        for (UINT32 i=0;i<count;++i) list[i]->Release();
        CoTaskMemFree(list);
        MFShutdown();
        cache.Reset();
        CoUninitialize();
        std::printf("Windows Shell cache available, HEVC MFT inventory count=%u, HRESULT 0x%08lx.\n",count,static_cast<unsigned long>(hr));
        return SUCCEEDED(hr) && count == 0 ? 0 : 6;
    }
    if (argc == 3 && wcscmp(argv[2],L"--benchmark") == 0) {
        const int result = benchmark(argv[1]);
        CoUninitialize();
        return result;
    }
    const std::wstring option=argc == 3 ? argv[2] : L"";
    const bool product=option==L"--product-bars" || option==L"--product-bars-force" || option==L"--product-red-blue" || option==L"--product-red-blue-force";
    const bool bars=option==L"--bars" || option==L"--bars-force" || option==L"--product-bars" || option==L"--product-bars-force";
    const bool force=option==L"--force" || option==L"--bars-force" || option==L"--product-bars-force" || option==L"--product-red-blue-force";
    if (argc == 3 && !bars && !force && !product) { CoUninitialize(); return 2; }
    if (bars || product) {
        wchar_t binding[128]{};
        DWORD count = ARRAYSIZE(binding);
        HRESULT query = AssocQueryStringW(ASSOCF_NONE,ASSOCSTR_SHELLEXTENSION,PathFindExtensionW(argv[1]),
            L"{E357FCCD-A995-4576-B01F-234630154E96}",binding,&count);
        std::printf("Shell association query: HRESULT 0x%08lx, handler %ls\n",static_cast<unsigned long>(query),binding);
        if (product && (FAILED(query) || _wcsicmp(binding,productId))) { CoUninitialize(); return 7; }
    }
    HBITMAP bitmap = nullptr;
    HRESULT result = thumbnail(argv[1], force ? Extraction::Force : Extraction::Normal, &bitmap);
    if (FAILED(result) || !bitmap) {
        std::printf("No thumbnail, HRESULT 0x%08lx\n", static_cast<unsigned long>(result));
        if (product) diagnoseProvider(argv[1]);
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
    if (bars) {
        // The source alternates these five bands and their mirror every second.
        const DWORD expected[] = {0xff00ff,0x0000ff,0xffff00,0x00ff00,0xff0000};
        bool forward=true, reverse=true;
        std::printf("Thumbnail %ld x %ld; sampled RGB",info.bmWidth,info.bmHeight);
        for (unsigned i=0;i<5;++i) {
            DWORD color = pixels[mid + (2*i+1)*info.bmWidth/10] & 0xffffff;
            std::printf(" %06lx",color);
            for (unsigned shift : {0,8,16}) {
                const int channel=(color>>shift)&0xff;
                forward &= abs(channel-int((expected[i]>>shift)&0xff))<72;
                reverse &= abs(channel-int((expected[4-i]>>shift)&0xff))<72;
            }
        }
        std::printf("\n");
        return info.bmWidth >= 32 && info.bmHeight >= 20 && (forward || reverse) ? 0 : 5;
    }
    DWORD left = pixels[mid + info.bmWidth/4];
    DWORD right = pixels[mid + 3*info.bmWidth/4];
    std::printf("Thumbnail %ld x %ld; left %06lx; right %06lx\n", info.bmWidth, info.bmHeight,
        static_cast<unsigned long>(left & 0xffffff), static_cast<unsigned long>(right & 0xffffff));
    const bool red = ((left >> 16) & 255) > 160 && (left & 255) < 70;
    const bool blue = (right & 255) > 160 && ((right >> 16) & 255) < 70;
    return red && blue ? 0 : 5;
}
