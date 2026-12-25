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
 * - Optimistic appearance and pin edits are tracked separately by request
 *   token. They stay visible until the matching request settles; a failed
 *   latest request drops only its override so the last confirmed state shows.
 * - Overrides from older requests never hide newer ones, and responses for
 *   superseded tokens never clear a newer pending edit.
 */
export class DesktopSettingsArbiter {
  private authoritative: DesktopSettingsView | null = null;
  private appearance: DesktopAppearanceRequest | null = null;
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
    const request = { token: this.nextToken, patch };
    this.appearance = request;
    return request;
  }

  /**
   * Clears the appearance override only when `token` is the newest request.
   * Returns true when this request is still the latest one the UI shows.
   */
  settleAppearance(token: number): boolean {
    if (this.appearance?.token !== token) return false;
    this.appearance = null;
    return true;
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
    if (this.appearance) {
      if (this.appearance.patch.fontScale !== undefined) {
        view.fontScale = this.appearance.patch.fontScale;
      }
      if (this.appearance.patch.appearance !== undefined) {
        view.appearance = this.appearance.patch.appearance;
      }
    }
    if (this.pin) {
      view.pinned = this.pin.pinned;
    }
    return {
      view,
      appearancePending: this.appearance !== null,
      pinPending: this.pin !== null,
    };
  }
}
