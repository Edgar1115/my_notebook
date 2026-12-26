use crate::desktop::{self, DesktopState};
use desktodo_contracts::{DesktopSettingsView, SetAlwaysOnTopRequest, UpdateAppearanceRequest};
use std::sync::Arc;
use tauri::{AppHandle, State};

#[tauri::command]
pub fn get_desktop_settings(state: State<'_, Arc<DesktopState>>) -> DesktopSettingsView {
    state.settings_view()
}

#[tauri::command]
pub fn update_appearance(
    app: AppHandle,
    state: State<'_, Arc<DesktopState>>,
    request: UpdateAppearanceRequest,
) -> DesktopSettingsView {
    desktop::update_appearance(&app, &state, request)
}

#[tauri::command]
pub fn set_always_on_top(
    app: AppHandle,
    state: State<'_, Arc<DesktopState>>,
    request: SetAlwaysOnTopRequest,
) -> Result<DesktopSettingsView, String> {
    desktop::set_always_on_top(&app, &state, request)
}

#[tauri::command]
pub async fn reset_window_size(
    app: AppHandle,
    state: State<'_, Arc<DesktopState>>,
) -> Result<DesktopSettingsView, String> {
    let state = state.inner().clone();
    desktop::reset_window_size_async(app, state).await
}

#[tauri::command]
pub async fn reset_window_position(
    app: AppHandle,
    state: State<'_, Arc<DesktopState>>,
) -> Result<DesktopSettingsView, String> {
    let state = state.inner().clone();
    desktop::reset_window_position_async(app, state).await
}

#[tauri::command]
pub fn retry_settings_save(
    app: AppHandle,
    state: State<'_, Arc<DesktopState>>,
) -> DesktopSettingsView {
    desktop::retry_settings_save(&app, &state)
}

#[tauri::command]
pub fn hide_main_window(app: AppHandle) {
    desktop::hide_main_window_command(&app);
}

#[tauri::command]
pub fn quit_app(app: AppHandle) {
    desktop::quit_app_command(&app);
}
