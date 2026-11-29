#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <objbase.h>
#include <cwchar>

// Our class ID reserves a distinct reversible shell registration. The media
// implementation and its native class factory belong to the published Icaros DLL.
static const CLSID betterThumbnail = {0x8119a163, 0xfc83, 0x4d02, {0xb1,0x10,0x8c,0xcc,0xe6,0xab,0xaf,0xd5}};
static const CLSID icarosThumbnail = {0xc5aec3ec, 0xe812, 0x4677, {0xa9,0xa7,0x4f,0xee,0x1f,0x9a,0xa0,0x00}};

typedef HRESULT (STDAPICALLTYPE *GetFactory)(REFCLSID, REFIID, void **);
typedef HRESULT (STDAPICALLTYPE *CanUnload)();
static HMODULE shim;
static HMODULE engine;
static SRWLOCK engineLock = SRWLOCK_INIT;
static GetFactory factory;
static CanUnload canUnload;

class Locked {
public:
    Locked() { AcquireSRWLockExclusive(&engineLock); }
    ~Locked() { ReleaseSRWLockExclusive(&engineLock); }
};

static HRESULT loadEngine() {
    if (engine) return S_OK;
    wchar_t file[32768];
    DWORD size = GetModuleFileNameW(shim, file, ARRAYSIZE(file));
    if (size == 0 || size == ARRAYSIZE(file)) return HRESULT_FROM_WIN32(ERROR_BAD_PATHNAME);
    wchar_t *name = wcsrchr(file, L'\\');
    if (!name) return E_UNEXPECTED;
    ++name;
    constexpr wchar_t relative[] = L"Icaros\\64-bit\\IcarosThumbnailProvider.dll";
    if (static_cast<size_t>(name - file) + ARRAYSIZE(relative) > ARRAYSIZE(file))
        return HRESULT_FROM_WIN32(ERROR_FILENAME_EXCED_RANGE);
    CopyMemory(name, relative, sizeof(relative));
    HMODULE lib = LoadLibraryExW(file, nullptr, LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR | LOAD_LIBRARY_SEARCH_SYSTEM32);
    if (!lib) return HRESULT_FROM_WIN32(GetLastError());
    factory = reinterpret_cast<GetFactory>(GetProcAddress(lib, "DllGetClassObject"));
    canUnload = reinterpret_cast<CanUnload>(GetProcAddress(lib, "DllCanUnloadNow"));
    if (!factory || !canUnload) {
        FreeLibrary(lib);
        return HRESULT_FROM_WIN32(ERROR_PROC_NOT_FOUND);
    }
    engine = lib;
    return S_OK;
}

STDAPI DllGetClassObject(REFCLSID clsid, REFIID iid, void **out) {
    if (!out) return E_POINTER;
    *out = nullptr;
    if (!IsEqualCLSID(clsid, betterThumbnail)) return CLASS_E_CLASSNOTAVAILABLE;
    Locked lock;
    HRESULT result = loadEngine();
    return FAILED(result) ? result : factory(icarosThumbnail, iid, out);
}

STDAPI DllCanUnloadNow() {
    Locked lock;
    if (!engine) return S_OK;
    HRESULT result = canUnload();
    if (result == S_OK) {
        FreeLibrary(engine);
        engine = nullptr;
        factory = nullptr;
        canUnload = nullptr;
    }
    return result;
}

BOOL WINAPI DllMain(HINSTANCE module, DWORD reason, LPVOID) {
    if (reason == DLL_PROCESS_ATTACH) {
        shim = module;
        DisableThreadLibraryCalls(module);
    }
    return TRUE;
}
