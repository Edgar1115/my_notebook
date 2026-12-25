import { useCallback, useEffect, useState } from "react";

/** Reserved global font-scale bounds matching Swift `FontScale`. */
export const FONT_SCALE = {
  minimum: 0.75,
  maximum: 2.0,
  step: 0.05,
  defaultValue: 1.0,
} as const;

export type AppearanceMode = "paper" | "system" | "dark";

export interface AppearanceSettings {
  fontScale: number;
  mode: AppearanceMode;
}

export const DEFAULT_APPEARANCE_SETTINGS: AppearanceSettings = {
  fontScale: FONT_SCALE.defaultValue,
  mode: "paper",
};

/** Platform shortcut label: Cmd on macOS, Ctrl on Windows/Linux. */
export function isMacPlatform(): boolean {
  if (typeof navigator === "undefined") return false;
  const platform = navigator.platform ?? "";
  const userAgent = navigator.userAgent ?? "";
  return /Mac|iPhone|iPad|iPod/i.test(`${platform} ${userAgent}`);
}

export function shortcutModifierLabel(): string {
  return isMacPlatform() ? "⌘" : "Ctrl";
}

function roundTwo(value: number): number {
  return Math.round(value * 100) / 100;
}

export function clampFontScale(value: number): number {
  const finite = Number.isFinite(value) ? value : FONT_SCALE.defaultValue;
  const bounded = Math.min(FONT_SCALE.maximum, Math.max(FONT_SCALE.minimum, finite));
  const stepped = Math.round(bounded / FONT_SCALE.step) * FONT_SCALE.step;
  return Math.min(FONT_SCALE.maximum, Math.max(FONT_SCALE.minimum, roundTwo(stepped)));
}

export function fontScalePercent(scale: number): number {
  return Math.round(clampFontScale(scale) * 100);
}

export function normalizeAppearanceSettings(
  settings: Partial<AppearanceSettings> | null | undefined,
): AppearanceSettings {
  const mode =
    settings?.mode === "system" || settings?.mode === "dark" || settings?.mode === "paper"
      ? settings.mode
      : DEFAULT_APPEARANCE_SETTINGS.mode;
  const fontScale =
    typeof settings?.fontScale === "number"
      ? clampFontScale(settings.fontScale)
      : DEFAULT_APPEARANCE_SETTINGS.fontScale;
  return { fontScale, mode };
}

/**
 * Single entry point for global typography and appearance preferences. The
 * CSS uses `--font-scale` and `data-appearance` so future appearance settings
 * can plug in without changing page components.
 */
export function applyAppearanceSettings(
  settings: Partial<AppearanceSettings> | null | undefined,
  root: HTMLElement = document.documentElement,
): AppearanceSettings {
  const normalized = normalizeAppearanceSettings(settings);
  root.style.setProperty("--font-scale", String(normalized.fontScale));
  root.dataset.appearance = normalized.mode;
  return normalized;
}

export function useAppearanceSettings(initial?: Partial<AppearanceSettings>) {
  const [settings, setSettings] = useState<AppearanceSettings>(() =>
    normalizeAppearanceSettings(initial ?? DEFAULT_APPEARANCE_SETTINGS),
  );

  useEffect(() => {
    applyAppearanceSettings(settings);
  }, [settings]);

  const setFontScale = useCallback((fontScale: number) => {
    setSettings((current) => ({ ...current, fontScale: clampFontScale(fontScale) }));
  }, []);

  const setMode = useCallback((mode: AppearanceMode) => {
    setSettings((current) => ({ ...current, mode }));
  }, []);

  const update = useCallback((next: Partial<AppearanceSettings>) => {
    setSettings((current) => {
      const normalized = normalizeAppearanceSettings({ ...current, ...next });
      return current.fontScale === normalized.fontScale && current.mode === normalized.mode
        ? current
        : normalized;
    });
  }, []);

  return { settings, setFontScale, setMode, update };
}
