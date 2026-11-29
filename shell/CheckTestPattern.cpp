#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <shlobj.h>
#include <shobjidl.h>
#include <thumbcache.h>
#include <shlwapi.h>
#include <cstdio>
#include <vector>
#include <wrl/client.h>

using Microsoft::WRL::ComPtr;
static HRESULT thumbnail(PCWSTR file, bool force, HBITMAP *out) {
    if (force) {
        ComPtr<IShellItem> item;
        HRESULT result = SHCreateItemFromParsingName(file, nullptr, IID_PPV_ARGS(&item));
        if (FAILED(result)) return result;
        ComPtr<IThumbnailCache> cache;
        result = CoCreateInstance(CLSID_LocalThumbnailCache, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&cache));
        if (FAILED(result)) return result;
        ComPtr<ISharedBitmap> image;
        result = cache->GetThumbnail(item.Get(), 256, WTS_FORCEEXTRACTION, &image, nullptr, nullptr);
        if (FAILED(result)) return result;
        return image->Detach(out);
    }
    ComPtr<IShellItemImageFactory> item;
    HRESULT result = SHCreateItemFromParsingName(file, nullptr, IID_PPV_ARGS(&item));
    if (FAILED(result)) return result;
    SIZE size{256,256};
    return item->GetImage(size, SIIGBF_THUMBNAILONLY, out);
}

int wmain(int argc, wchar_t **argv) {
    if (argc != 2 && argc != 3) return 2;
    if (FAILED(CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED))) return 3;
    HBITMAP bitmap = nullptr;
    HRESULT result = thumbnail(argv[1], argc == 3, &bitmap);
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
