/**
 * True only when the WebView is hosted by the Tauri desktop shell.
 *
 * Desktop shells install native application-menu accelerators. In that runtime
 * the WebView keydown handler must stay out of the way so one key press does
 * not run the same shortcut twice; browser previews and jsdom tests keep the
 * in-page keydown fallback.
 */
export function isTauriRuntime(): boolean {
  if (typeof window === "undefined") return false;
  const internals = (
    window as unknown as { __TAURI_INTERNALS__?: unknown }
  ).__TAURI_INTERNALS__;
  return typeof internals === "object" && internals !== null;
}
