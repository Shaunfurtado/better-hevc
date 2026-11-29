#pragma once

#include <winrt/Windows.Storage.h>
#include <atomic>
#include <string>

// Diagnostics are opt-in and local to this package. Capture the caller identity
// and first returned frame so playback via another installed codec is distinguishable.
class DiagnosticTrace {
public:
    explicit DiagnosticTrace(winrt::hstring const& caller) noexcept {
        try {
            auto folder = std::wstring(winrt::Windows::Storage::ApplicationData::Current().LocalFolder().Path());
            if (GetFileAttributesW((folder + L"\\trace.enable").c_str()) == INVALID_FILE_ATTRIBUTES) return;
            GUID id{};
            if (FAILED(CoCreateGuid(&id))) return;
            wchar_t stamp[40]{};
            StringFromGUID2(id, stamp, ARRAYSIZE(stamp));
            prefix = winrt::to_string(stamp) + " caller=" + winrt::to_string(caller) + " ";
            file = folder + L"\\codec-trace.txt";
        } catch (...) { file.clear(); }
    }

    void Write(char const* message, HRESULT result = S_OK) const noexcept {
        if (file.empty()) return;
        try {
            char code[16]{};
            sprintf_s(code, "%08lX", static_cast<unsigned long>(result));
            auto line = prefix + message + " hr=" + code + "\r\n";
            auto handle = CreateFileW(file.c_str(), FILE_APPEND_DATA, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                                      nullptr, OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
            if (handle == INVALID_HANDLE_VALUE) return;
            DWORD written = 0;
            WriteFile(handle, line.data(), static_cast<DWORD>(line.size()), &written, nullptr);
            CloseHandle(handle);
        } catch (...) {}
    }

    void Frame(IMFSample* sample) noexcept {
        if (file.empty()) return;
        auto count = frames.fetch_add(1, std::memory_order_relaxed) + 1;
        if (count != 1 && count != 3 && count % 24 != 0) return;
        LONGLONG time = -1;
        sample->GetSampleTime(&time);
        char message[96]{};
        sprintf_s(message, "frame count=%u pts100ns=%lld", count, time);
        Write(message);
    }

private:
    std::wstring file;
    std::string prefix;
    std::atomic<unsigned> frames{0};
};
