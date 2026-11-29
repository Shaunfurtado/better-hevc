#include <unknwn.h>
#include <activation.h>
#include <winstring.h>
#include <mftransform.h>
#include <winrt/Windows.ApplicationModel.AppService.h>
#include <winrt/Windows.ApplicationModel.Background.h>
#include <winrt/Windows.Foundation.Collections.h>
#include <winrt/Windows.Media.h>
#include "DiagnosticTrace.h"
#include <memory>
#include <mutex>
#include <string_view>

HRESULT CreateHevcTransform(IMFTransform** transform);
extern "C" HRESULT WINAPI GetMediaExtensionCommunicationFactory(void** factory);

namespace {
using namespace winrt;
using namespace Windows::ApplicationModel::AppService;
using namespace Windows::ApplicationModel::Background;
using namespace Windows::Media;
using Windows::Foundation::Collections::IPropertySet;

struct Codec : implements<Codec, IMediaExtension, ::IMFTransform> {
    explicit Codec(std::shared_ptr<DiagnosticTrace> log) : trace(std::move(log)) { check_hresult(CreateHevcTransform(decoder.put())); }
    void SetProperties(IPropertySet const&) {}

    HRESULT STDMETHODCALLTYPE GetStreamLimits(DWORD* minIn, DWORD* maxIn, DWORD* minOut, DWORD* maxOut) noexcept final {
        return decoder->GetStreamLimits(minIn, maxIn, minOut, maxOut);
    }
    HRESULT STDMETHODCALLTYPE GetStreamCount(DWORD* inputs, DWORD* outputs) noexcept final {
        return decoder->GetStreamCount(inputs, outputs);
    }
    HRESULT STDMETHODCALLTYPE GetStreamIDs(DWORD inputs, DWORD* inIds, DWORD outputs, DWORD* outIds) noexcept final {
        return decoder->GetStreamIDs(inputs, inIds, outputs, outIds);
    }
    HRESULT STDMETHODCALLTYPE GetInputStreamInfo(DWORD id, MFT_INPUT_STREAM_INFO* info) noexcept final {
        return decoder->GetInputStreamInfo(id, info);
    }
    HRESULT STDMETHODCALLTYPE GetOutputStreamInfo(DWORD id, MFT_OUTPUT_STREAM_INFO* info) noexcept final {
        return decoder->GetOutputStreamInfo(id, info);
    }
    HRESULT STDMETHODCALLTYPE GetAttributes(IMFAttributes** attrs) noexcept final {
        return decoder->GetAttributes(attrs);
    }
    HRESULT STDMETHODCALLTYPE GetInputStreamAttributes(DWORD id, IMFAttributes** attrs) noexcept final {
        return decoder->GetInputStreamAttributes(id, attrs);
    }
    HRESULT STDMETHODCALLTYPE GetOutputStreamAttributes(DWORD id, IMFAttributes** attrs) noexcept final {
        return decoder->GetOutputStreamAttributes(id, attrs);
    }
    HRESULT STDMETHODCALLTYPE DeleteInputStream(DWORD id) noexcept final {
        return decoder->DeleteInputStream(id);
    }
    HRESULT STDMETHODCALLTYPE AddInputStreams(DWORD count, DWORD* ids) noexcept final {
        return decoder->AddInputStreams(count, ids);
    }
    HRESULT STDMETHODCALLTYPE GetInputAvailableType(DWORD id, DWORD index, IMFMediaType** type) noexcept final {
        return decoder->GetInputAvailableType(id, index, type);
    }
    HRESULT STDMETHODCALLTYPE GetOutputAvailableType(DWORD id, DWORD index, IMFMediaType** type) noexcept final {
        return decoder->GetOutputAvailableType(id, index, type);
    }
    HRESULT STDMETHODCALLTYPE SetInputType(DWORD id, IMFMediaType* type, DWORD flags) noexcept final {
        return decoder->SetInputType(id, type, flags);
    }
    HRESULT STDMETHODCALLTYPE SetOutputType(DWORD id, IMFMediaType* type, DWORD flags) noexcept final {
        return decoder->SetOutputType(id, type, flags);
    }
    HRESULT STDMETHODCALLTYPE GetInputCurrentType(DWORD id, IMFMediaType** type) noexcept final {
        return decoder->GetInputCurrentType(id, type);
    }
    HRESULT STDMETHODCALLTYPE GetOutputCurrentType(DWORD id, IMFMediaType** type) noexcept final {
        return decoder->GetOutputCurrentType(id, type);
    }
    HRESULT STDMETHODCALLTYPE GetInputStatus(DWORD id, DWORD* flags) noexcept final {
        return decoder->GetInputStatus(id, flags);
    }
    HRESULT STDMETHODCALLTYPE GetOutputStatus(DWORD* flags) noexcept final {
        return decoder->GetOutputStatus(flags);
    }
    HRESULT STDMETHODCALLTYPE SetOutputBounds(LONGLONG lower, LONGLONG upper) noexcept final {
        return decoder->SetOutputBounds(lower, upper);
    }
    HRESULT STDMETHODCALLTYPE ProcessEvent(DWORD id, IMFMediaEvent* event) noexcept final {
        return decoder->ProcessEvent(id, event);
    }
    HRESULT STDMETHODCALLTYPE ProcessMessage(MFT_MESSAGE_TYPE message, ULONG_PTR parameter) noexcept final {
        return decoder->ProcessMessage(message, parameter);
    }
    HRESULT STDMETHODCALLTYPE ProcessInput(DWORD id, IMFSample* sample, DWORD flags) noexcept final {
        return decoder->ProcessInput(id, sample, flags);
    }
    HRESULT STDMETHODCALLTYPE ProcessOutput(DWORD flags, DWORD count, MFT_OUTPUT_DATA_BUFFER* buffers, DWORD* status) noexcept final {
        auto hr = decoder->ProcessOutput(flags, count, buffers, status);
        if (hr == S_OK && buffers && count && buffers[0].pSample) trace->Frame(buffers[0].pSample);
        return hr;
    }

private:
    com_ptr<::IMFTransform> decoder;
    std::shared_ptr<DiagnosticTrace> trace;
};

struct Session {
    explicit Session(BackgroundTaskDeferral const& value) : deferral(value) {}
    void Finish() noexcept {
        BackgroundTaskDeferral pending{nullptr};
        MediaExtensionManager release{nullptr};
        {
            std::lock_guard lock(mutex);
            pending = std::move(deferral);
            release = std::move(manager);
        }
        if (pending) {
            try { pending.Complete(); } catch (hresult_error const&) {}
        }
    }

    void Retain(MediaExtensionManager const& value) {
        std::lock_guard lock(mutex);
        if (deferral) manager = value;
    }

private:
    BackgroundTaskDeferral deferral;
    MediaExtensionManager manager{nullptr};
    std::mutex mutex;
};

struct BackgroundTask : implements<BackgroundTask, IBackgroundTask> {
    void Run(IBackgroundTaskInstance const& task) {
        auto session = std::make_shared<Session>(task.GetDeferral());
        std::shared_ptr<DiagnosticTrace> trace;
        try {
            auto details = task.TriggerDetails().as<AppServiceTriggerDetails>();
            auto connection = details.AppServiceConnection();
            trace = std::make_shared<DiagnosticTrace>(details.CallerPackageFamilyName());
            trace->Write("start");
            task.Canceled([session](auto const&, auto const&) { session->Finish(); });
            connection.ServiceClosed([session](auto const&, auto const&) { session->Finish(); });
            // Hold the communications factory through registration as required by CompPkgSup.
            com_ptr<::IUnknown> communications;
            check_hresult(GetMediaExtensionCommunicationFactory(communications.put_void()));
            MediaExtensionManager manager;
            manager.RegisterMediaExtensionForAppService(make<Codec>(trace), connection);
            session->Retain(manager);
            trace->Write("registered");
        } catch (...) {
            if (trace) trace->Write("failed", to_hresult());
            session->Finish();
            throw;
        }
    }
};

struct TaskFactory : implements<TaskFactory, Windows::Foundation::IActivationFactory> {
    Windows::Foundation::IInspectable ActivateInstance() { return make<BackgroundTask>(); }
};
} // namespace

extern "C" HRESULT WINAPI DllGetActivationFactory(HSTRING classId, ::IActivationFactory** result) noexcept {
    if (!result) return E_POINTER;
    *result = nullptr;
    UINT32 length = 0;
    auto name = WindowsGetStringRawBuffer(classId, &length);
    if (!name || std::wstring_view(name, length) != L"BetterHevc.Codec.BackgroundTask")
        return CLASS_E_CLASSNOTAVAILABLE;
    try {
        auto factory = winrt::make<TaskFactory>();
        *result = reinterpret_cast<::IActivationFactory*>(winrt::detach_abi(factory));
        return S_OK;
    } catch (...) { return winrt::to_hresult(); }
}

extern "C" HRESULT WINAPI DllCanUnloadNow() {
    return winrt::get_module_lock() ? S_FALSE : S_OK;
}
