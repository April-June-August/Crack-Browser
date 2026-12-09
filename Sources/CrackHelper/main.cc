// Entry point for every Chromium subprocess (renderer, GPU, utility, plugin,
// alerts). Loads the framework from the enclosing Crack.app bundle and hands
// control to CEF.
#include "include/cef_app.h"
#include "include/cef_sandbox_mac.h"
#include "include/wrapper/cef_library_loader.h"

int main(int argc, char* argv[]) {
  // Seatbelt must be installed before loading Chromium. This is unconditional:
  // a missing sandbox library or rejected policy must terminate the helper,
  // never continue with an unsandboxed renderer. CEF selects the policy for
  // each process type and retains its IPC context for the process lifetime.
  CefScopedSandboxContext sandbox_context;
  if (!sandbox_context.Initialize(argc, argv)) {
    return 1;
  }

  CefScopedLibraryLoader library_loader;
  if (!library_loader.LoadInHelper()) {
    return 1;
  }
  CefMainArgs main_args(argc, argv);
  return CefExecuteProcess(main_args, nullptr, nullptr);
}
