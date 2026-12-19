// JobHUDModule.cpp - the native side of Job-HUD's nui window.
//
// Everything else (the hook, the renderer, the shared texture cache, the Lua API) is nui 1.3.1,
// compiled in unchanged from plugin/nui. Build it with build.sh / build.bat; the result is one
// self-contained 32-bit DLL in libs/_jobhud.dll.
#include <windows.h>

#include "host.hpp"

namespace {
// name: what nui's status() and the shared hook report for this addon (15 characters at most).
// Nexus finds managed addons by it: keep it "jobhud".
nui::HostConfig const kConfig {"jobhud", "1.0"};
}  // namespace

BOOL WINAPI DllMain(HINSTANCE, DWORD reason, LPVOID) {
    // host_detach() touches no Direct3D, takes no lock and waits on nothing, so it is safe here.
    if (reason == DLL_PROCESS_DETACH) nui::host_detach();
    return TRUE;
}

extern "C" __declspec(dllexport) int __cdecl luaopen__jobhud(lua_State* L) {
    return nui::host_open(L, kConfig);
}
