#include <windows.h>
#include <delayimp.h>
#include <mfapi.h>
#include <wrl/client.h>
#include <atomic>
#include <cwchar>
#include <new>
#include "DesktopId.h"
#include "../decoder/HevcTransform.h"

namespace {
HMODULE module;
std::atomic<ULONG> factories{0}, locks{0};
SRWLOCK loaderLock = SRWLOCK_INIT;

FARPROC WINAPI ResolveDecoder(unsigned event, PDelayLoadInfo info) {
    if (event != dliNotePreLoadLibrary || _stricmp(info->szDll, "libde265.dll") != 0) return nullptr;
    WCHAR path[32768];
    DWORD count = GetModuleFileNameW(module, path, ARRAYSIZE(path));
    WCHAR* leaf = count && count < ARRAYSIZE(path) ? wcsrchr(path, L'\\') : nullptr;
    if (leaf && wcscpy_s(leaf + 1, ARRAYSIZE(path) - (leaf + 1 - path), L"libde265.dll") == 0) {
        HMODULE decoder = LoadLibraryExW(path, nullptr, LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR | LOAD_LIBRARY_SEARCH_SYSTEM32);
        if (decoder) return reinterpret_cast<FARPROC>(decoder);
    }
    // Returning null would let the delay loader fall back to a bare DLL name.
    RaiseException(VcppException(ERROR_SEVERITY_ERROR, ERROR_MOD_NOT_FOUND), 0, 0, nullptr);
    return nullptr;
}

HRESULT LoadDecoder() noexcept {
    __try { return __HrLoadAllImportsForDll("libde265.dll"); }
    __except(GetExceptionCode() == VcppException(ERROR_SEVERITY_ERROR, ERROR_MOD_NOT_FOUND) ||
             GetExceptionCode() == VcppException(ERROR_SEVERITY_ERROR, ERROR_PROC_NOT_FOUND) ?
             EXCEPTION_EXECUTE_HANDLER : EXCEPTION_CONTINUE_SEARCH) {
        return HRESULT_FROM_WIN32(HRESULT_CODE(GetExceptionCode()));
    }
}

class Factory final : public IClassFactory {
    std::atomic<ULONG> references{1};
public:
    Factory() { ++factories; }
    ~Factory() { --factories; }
    STDMETHODIMP QueryInterface(REFIID iid, void** result) override {
        if (!result) return E_POINTER;
        *result = nullptr;
        if (iid != IID_IUnknown && iid != IID_IClassFactory) return E_NOINTERFACE;
        *result = static_cast<IClassFactory*>(this);
        AddRef();
        return S_OK;
    }
    STDMETHODIMP_(ULONG) AddRef() override { return ++references; }
    STDMETHODIMP_(ULONG) Release() override {
        ULONG remaining = --references;
        if (!remaining) delete this;
        return remaining;
    }
    STDMETHODIMP CreateInstance(IUnknown* outer, REFIID iid, void** result) override {
        if (!result) return E_POINTER;
        *result = nullptr;
        if (outer) return CLASS_E_NOAGGREGATION;
        try {
            Microsoft::WRL::ComPtr<IMFTransform> transform;
            HRESULT hr = CreateHevcTransform(&transform);
            return FAILED(hr) ? hr : transform->QueryInterface(iid, result);
        } catch (const std::bad_alloc&) { return E_OUTOFMEMORY; }
        catch (...) { return E_FAIL; }
    }
    STDMETHODIMP LockServer(BOOL lock) override {
        if (lock) ++locks;
        else {
            ULONG value = locks.load();
            while (value && !locks.compare_exchange_weak(value, value - 1)) {}
            if (!value) return E_UNEXPECTED;
        }
        return S_OK;
    }
};
}

extern "C" const PfnDliHook __pfnDliNotifyHook2 = ResolveDecoder;

BOOL WINAPI DllMain(HINSTANCE instance, DWORD reason, void*) {
    if (reason == DLL_PROCESS_ATTACH) module = instance;
    return TRUE;
}

STDAPI DllGetClassObject(REFCLSID clsid, REFIID iid, void** result) {
    if (!result) return E_POINTER;
    *result = nullptr;
    if (clsid != CLSID_BetterHevcDesktop) return CLASS_E_CLASSNOTAVAILABLE;
    AcquireSRWLockExclusive(&loaderLock);
    HRESULT hr = LoadDecoder();
    if (SUCCEEDED(hr)) {
        auto* factory = new(std::nothrow) Factory;
        hr = factory ? factory->QueryInterface(iid, result) : E_OUTOFMEMORY;
        if (factory) factory->Release();
    }
    ReleaseSRWLockExclusive(&loaderLock);
    return hr;
}

STDAPI DllCanUnloadNow() {
    AcquireSRWLockExclusive(&loaderLock);
    bool idle = !factories.load() && !locks.load() && !HevcTransformsAlive();
    if (idle) __FUnloadDelayLoadedDLL2("libde265.dll");
    ReleaseSRWLockExclusive(&loaderLock);
    return idle ? S_OK : S_FALSE;
}
