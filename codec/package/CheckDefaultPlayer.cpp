#include <unknwn.h>
#include <d3d11.h>
#include <windows.graphics.directx.direct3d11.interop.h>
#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Graphics.DirectX.Direct3D11.h>
#include <winrt/Windows.Media.Core.h>
#include <winrt/Windows.Media.Playback.h>
#include <winrt/Windows.Storage.h>

#include <algorithm>
#include <chrono>
#include <condition_variable>
#include <cstdio>
#include <filesystem>
#include <memory>
#include <mutex>
#include <set>

using namespace winrt;
using namespace winrt::Windows::Media::Playback;
using winrt::Windows::Graphics::DirectX::Direct3D11::IDirect3DSurface;

// Fixed-size offscreen output keeps readbacks bounded, even for 4K sources.
struct Capture {
    static constexpr UINT width = 96, height = 64;
    com_ptr<ID3D11Device> device;
    com_ptr<ID3D11DeviceContext> context;
    com_ptr<ID3D11Texture2D> output, staging;
    IDirect3DSurface surface{nullptr};
    char const* driver = "hardware";

    Capture() {
        auto create = [&](D3D_DRIVER_TYPE type) {
            return D3D11CreateDevice(nullptr, type, nullptr, D3D11_CREATE_DEVICE_BGRA_SUPPORT, nullptr, 0,
                                     D3D11_SDK_VERSION, device.put(), nullptr, context.put());
        };
        if (FAILED(create(D3D_DRIVER_TYPE_HARDWARE))) {
            driver = "WARP";
            check_hresult(create(D3D_DRIVER_TYPE_WARP));
        }
        D3D11_TEXTURE2D_DESC desc{};
        desc.Width = width;
        desc.Height = height;
        desc.MipLevels = desc.ArraySize = desc.SampleDesc.Count = 1;
        desc.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
        desc.BindFlags = D3D11_BIND_RENDER_TARGET | D3D11_BIND_SHADER_RESOURCE;
        check_hresult(device->CreateTexture2D(&desc, nullptr, output.put()));
        desc.BindFlags = 0;
        desc.Usage = D3D11_USAGE_STAGING;
        desc.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
        check_hresult(device->CreateTexture2D(&desc, nullptr, staging.put()));
        com_ptr<::IInspectable> inspectable;
        check_hresult(CreateDirect3D11SurfaceFromDXGISurface(output.as<IDXGISurface>().get(), inspectable.put()));
        surface = inspectable.as<IDirect3DSurface>();
    }

    uint64_t Picture(MediaPlayer const& player) {
        player.CopyFrameToVideoSurface(surface);
        context->CopyResource(staging.get(), output.get());
        D3D11_MAPPED_SUBRESOURCE mapped{};
        check_hresult(context->Map(staging.get(), 0, D3D11_MAP_READ, 0, &mapped));
        uint64_t hash = 14695981039346656037ull;
        unsigned low = 255, high = 0;
        for (UINT y = 0; y < height; ++y) {
            auto row = static_cast<BYTE const*>(mapped.pData) + y * mapped.RowPitch;
            for (UINT x = 0; x < width; ++x) {
                for (UINT channel = 0; channel < 3; ++channel) {
                    unsigned value = row[x * 4 + channel];
                    low = (std::min)(low, value);
                    high = (std::max)(high, value);
                    hash = (hash ^ value) * 1099511628211ull;
                }
            }
        }
        context->Unmap(staging.get(), 0);
        return high - low >= 8 ? hash : 0;
    }
};

struct State {
    Capture capture;
    std::mutex mutex;
    std::condition_variable changed;
    std::set<uint64_t> hashes;
    int64_t first = -1, last = -1;
    unsigned events = 0;
    HRESULT captureError = S_OK, playerError = S_OK;
    bool finished = false;

    bool Passed() const { return hashes.size() >= 3 && last - first >= 1000000; }
};

int wmain(int argc, wchar_t** argv) {
    if (argc != 2) {
        std::fprintf(stderr, "Usage: CheckDefaultPlayer.exe <changing-video-file>\n");
        return 2;
    }
    try {
        init_apartment();
        auto file = winrt::Windows::Storage::StorageFile::GetFileFromPathAsync(std::filesystem::absolute(argv[1]).wstring()).get();
        auto state = std::make_shared<State>();
        MediaPlayer player;
        player.IsMuted(true);
        player.IsVideoFrameServerEnabled(true);
        auto frames = player.VideoFrameAvailable(auto_revoke, [state](MediaPlayer const& sender, auto const&) {
            std::lock_guard lock(state->mutex);
            if (state->finished || state->Passed()) return;
            ++state->events;
            try {
                const auto hash = state->capture.Picture(sender);
                const auto position = sender.PlaybackSession().Position().count();
                if (hash) {
                    state->hashes.insert(hash);
                    if (state->first < 0) state->first = position;
                    state->last = position;
                }
            } catch (hresult_error const& e) {
                state->captureError = e.code();
                state->finished = true;
            }
            state->changed.notify_one();
        });
        auto errors = player.MediaFailed(auto_revoke, [state](auto const&, MediaPlayerFailedEventArgs const& failure) {
            std::lock_guard lock(state->mutex);
            state->playerError = failure.ExtendedErrorCode();
            if (SUCCEEDED(state->playerError)) state->playerError = E_FAIL;
            state->finished = true;
            state->changed.notify_one();
        });
        auto ended = player.MediaEnded(auto_revoke, [state](auto const&, auto const&) {
            std::lock_guard lock(state->mutex);
            state->finished = true;
            state->changed.notify_one();
        });
        player.Source(winrt::Windows::Media::Core::MediaSource::CreateFromStorageFile(file));
        player.Play();
        bool passed;
        {
            std::unique_lock lock(state->mutex);
            state->changed.wait_for(lock, std::chrono::seconds(20), [&] { return state->finished || state->Passed(); });
            passed = state->Passed();
            state->finished = true;
            std::printf("Default MediaPlayer: driver=%s events=%u distinctPictures=%zu position100ns=%lld..%lld playerHR=%08lX captureHR=%08lX result=%s\n",
                        state->capture.driver, state->events, state->hashes.size(), state->first, state->last,
                        state->playerError, state->captureError, passed ? "PASS" : "FAIL");
        }
        player.Pause();
        return passed ? 0 : 1;
    } catch (hresult_error const& e) {
        std::fwprintf(stderr, L"Default MediaPlayer initialization failed: 0x%08lX %ls\n",
                      static_cast<HRESULT>(e.code()), e.message().c_str());
        return 2;
    } catch (std::exception const& e) {
        std::fprintf(stderr, "Default MediaPlayer initialization failed: %s\n", e.what());
        return 2;
    }
}
