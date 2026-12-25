import type { AppearanceMode, DesktopSettingsView } from "@desktodo/contracts";

export interface DesktopAppearancePatch {
  fontScale?: number;
  appearance?: AppearanceMode;
}

export interface DesktopAppearanceRequest {
  token: number;
  patch: DesktopAppearancePatch;
}

export interface DesktopPinRequest {
  token: number;
  pinned: boolean;
}

export interface DesktopSettingsResolution {
  /** Authoritative snapshot overlaid with still-pending optimistic changes. */
  view: DesktopSettingsView;
  appearancePending: boolean;
  pinPending: boolean;
}

/**
 * Decides which desktop-settings snapshot the UI should show when command
 * responses and backend `desktop-settings-changed` events arrive in any order.
 *
 * Rules:
 * - Snapshots carry the settings store's monotonic `revision`; a snapshot older
 *   than the one already accepted is ignored so a slow response cannot roll
 *   back a newer menu/tray action or a newer command response.
 * - Optimistic font and appearance edits are tracked independently by
 *   request token. Each field stays visible until its own matching request
 *   settles; a failed latest request drops only that field's override so the
 *   last confirmed state shows while the other pending preview is preserved.
 * - Overrides from older requests never hide newer ones, and responses for
 *   superseded tokens never clear a newer pending edit.
 */
export class DesktopSettingsArbiter {
  private authoritative: DesktopSettingsView | null = null;
  private pendingFontScale: { token: number; value: number } | null = null;
  private pendingAppearance: { token: number; value: AppearanceMode } | null =
    null;
  private pin: DesktopPinRequest | null = null;
  private nextToken = 0;

  /** Returns true when the snapshot was new enough to become authoritative. */
  accept(view: DesktopSettingsView): boolean {
    if (this.authoritative && view.revision < this.authoritative.revision) {
      return false;
    }
    this.authoritative = view;
    return true;
  }

  beginAppearance(patch: DesktopAppearancePatch): DesktopAppearanceRequest {
    this.nextToken += 1;
    const token = this.nextToken;
    if (patch.fontScale !== undefined) {
      this.pendingFontScale = { token, value: patch.fontScale };
    }
    if (patch.appearance !== undefined) {
      this.pendingAppearance = { token, value: patch.appearance };
    }
    return { token, patch };
  }

  /**
   * Clears each field override only when `token` is that field's newest
   * request. Returns true when this request still owns at least one field
   * the UI was showing.
   */
  settleAppearance(token: number): boolean {
    let latest = false;
    if (this.pendingFontScale?.token === token) {
      this.pendingFontScale = null;
      latest = true;
    }
    if (this.pendingAppearance?.token === token) {
      this.pendingAppearance = null;
      latest = true;
    }
    return latest;
  }

  beginPinToggle(): DesktopPinRequest {
    this.nextToken += 1;
    const currentPin = this.pin
      ? this.pin.pinned
      : this.authoritative
        ? this.authoritative.pinned
        : false;
    const request = { token: this.nextToken, pinned: !currentPin };
    this.pin = request;
    return request;
  }

  /**
   * Clears the pin override only when `token` is the newest request.
   * Returns true when this request is still the latest one the UI shows.
   */
  settlePin(token: number): boolean {
    if (this.pin?.token !== token) return false;
    this.pin = null;
    return true;
  }

  snapshot(): DesktopSettingsView | null {
    return this.authoritative;
  }

  resolve(): DesktopSettingsResolution | null {
    if (!this.authoritative) return null;
    const view: DesktopSettingsView = { ...this.authoritative };
    if (this.pendingFontScale) {
      view.fontScale = this.pendingFontScale.value;
    }
    if (this.pendingAppearance) {
      view.appearance = this.pendingAppearance.value;
    }
    if (this.pin) {
      view.pinned = this.pin.pinned;
    }
    return {
      view,
      appearancePending:
        this.pendingFontScale !== null || this.pendingAppearance !== null,
      pinPending: this.pin !== null,
    };
  }
}
