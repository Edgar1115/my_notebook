import { useId } from "react";
import {
  FONT_SCALE,
  fontScalePercent,
  shortcutModifierLabel,
  type AppearanceMode,
  type AppearanceSettings,
} from "./appearance";
import { EditorialSelect, type EditorialSelectOption } from "./EditorialSelect";

const APPEARANCE_MODE_OPTIONS: EditorialSelectOption[] = [
  { value: "paper", label: "纸面" },
  { value: "system", label: "跟随系统" },
  { value: "dark", label: "深色" },
];

export interface AppearanceSettingsDialogProps {
  appearance: AppearanceSettings;
  trayAvailable: boolean;
  settingsError: string | null;
  onRetrySettingsSave: () => void;
  onFontScaleChange: (fontScale: number) => void;
  onModeChange: (mode: AppearanceMode) => void;
  onResetFont: () => void;
  onResetWindowSize: () => void;
  onResetWindowPosition: () => void;
  onQuit: () => void;
  onClose: () => void;
}

/**
 * Global appearance sheet. Every change previews immediately on the app root
 * (`--font-scale` / `data-appearance`) while persistence is serialized through
 * the Rust settings store, separate from journal data and its write protection.
 */
export function AppearanceSettingsDialog({
  appearance,
  trayAvailable,
  settingsError,
  onRetrySettingsSave,
  onFontScaleChange,
  onModeChange,
  onResetFont,
  onResetWindowSize,
  onResetWindowPosition,
  onQuit,
  onClose,
}: AppearanceSettingsDialogProps) {
  const sliderId = useId();
  const modeId = useId();
  const titleId = useId();
  const textareaScale = fontScalePercent(appearance.fontScale);
  const modifier = shortcutModifierLabel();

  return (
    <div
      className="appearance-backdrop"
      onMouseDown={(event) => {
        if (event.target === event.currentTarget) onClose();
      }}
    >
      <section
        className="appearance-dialog"
        role="dialog"
        aria-modal="true"
        aria-labelledby={titleId}
        aria-label="外观设置"
      >
        <header className="appearance-dialog-header">
          <div className="appearance-dialog-heading">
            <span className="page-kicker" aria-hidden="true">
              EDITORIAL OFFICE · 版务设置
            </span>
            <h2 id={titleId} className="appearance-dialog-title">
              外观设置
            </h2>
          </div>
          <button
            type="button"
            className="pill-button appearance-done"
            onClick={onClose}
          >
            完成
          </button>
        </header>
        <p className="hint appearance-intro">
          字体大小会即时应用到日志、合集、索引、反思编辑与操作面板；窗口大小可单独拖动调整，两者互不绑定。
        </p>

        <div className="appearance-field">
          <label htmlFor={sliderId} className="appearance-label">
            当前字体大小：
            <output htmlFor={sliderId} aria-live="polite">
              {textareaScale}%
            </output>
          </label>
          <input
            id={sliderId}
            className="appearance-slider"
            type="range"
            min={FONT_SCALE.minimum * 100}
            max={FONT_SCALE.maximum * 100}
            step={FONT_SCALE.step * 100}
            value={textareaScale}
            aria-label="字体大小"
            aria-valuetext={`${textareaScale}%`}
            onChange={(event) => {
              const value = Number(event.target.value);
              if (Number.isFinite(value)) onFontScaleChange(value / 100);
            }}
          />
          <p className="hint">
            拖动滑块调整字体大小（75%–200%，每次 5%）· {modifier} + 放大 ·{" "}
            {modifier} - 缩小 · {modifier} 0 恢复默认
          </p>
        </div>

        <div className="appearance-preview" aria-label="字体预览">
          <span className="appearance-preview-label">预览：</span>
          <span>• 写下一件事</span>
          <span>○ 周五分享</span>
          <span>– 灵感记录 · 合集「阅读」</span>
        </div>

        <div className="appearance-field">
          <label htmlFor={modeId} className="appearance-label">
            外观模式
          </label>
          <EditorialSelect
            id={modeId}
            label="外观模式"
            menuHeading="外观索引 · EDITIONS"
            value={appearance.mode}
            options={APPEARANCE_MODE_OPTIONS}
            onChange={(value) => onModeChange(value as AppearanceMode)}
          />
        </div>

        <div className="appearance-actions">
          <button type="button" className="pill-button" onClick={onResetFont}>
            恢复默认字体（100%）
          </button>
          <button
            type="button"
            className="pill-button"
            onClick={onResetWindowSize}
          >
            恢复默认窗口大小
          </button>
          <button
            type="button"
            className="pill-button"
            onClick={onResetWindowPosition}
          >
            恢复默认位置
          </button>
        </div>

        {settingsError ? (
          <section
            className="appearance-settings-error"
            role="alert"
            aria-label="设置尚未持久化提示"
          >
            <p>
              设置尚未持久化：{settingsError}。当前更改仅在本次运行内生效，不会写入 journal.json。
            </p>
            <button
              type="button"
              className="pill-button prominent"
              onClick={onRetrySettingsSave}
            >
              重试保存设置
            </button>
          </section>
        ) : null}

        <p className="hint appearance-background-hint">
          关闭窗口后应用继续在后台运行，可从系统托盘、Dock 或再次启动恢复窗口；退出应用请使用{" "}
          {modifier} Q 或系统托盘/应用菜单中的「退出 Desk Todo」。
          {trayAvailable
            ? ""
            : " 当前桌面环境不支持系统托盘，关闭窗口时会最小化到任务栏。"}
        </p>
        <div className="appearance-quit-row">
          <button
            type="button"
            className="pill-button appearance-quit"
            onClick={onQuit}
          >
            退出 Desk Todo
          </button>
        </div>
      </section>
    </div>
  );
}
