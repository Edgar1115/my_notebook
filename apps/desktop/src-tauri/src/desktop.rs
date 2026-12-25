use crate::settings::{normalize_font_scale, SettingsStore, FONT_SCALE_DEFAULT, FONT_SCALE_STEP};
use crate::single_instance::InstanceGuard;
use crate::window_layout::{
    best_monitor_index, refit_frame, reset_position_frame, reset_size_frame, resolve_initial_frame,
    MonitorArea, PixelRect, DEFAULT_HEIGHT_LOGICAL, DEFAULT_WIDTH_LOGICAL, MIN_HEIGHT_LOGICAL,
    MIN_WIDTH_LOGICAL,
};
use desktodo_contracts::{
    DesktopSettingsView, SetAlwaysOnTopRequest, UpdateAppearanceRequest, WindowFrameState,
    DESKTOP_COMMAND_FOCUS_RAPID_LOG, DESKTOP_COMMAND_OPEN_APPEARANCE_SETTINGS,
    DESKTOP_COMMAND_SWITCH_COLLECTIONS, DESKTOP_COMMAND_SWITCH_INDEX,
    DESKTOP_COMMAND_SWITCH_JOURNAL, EVENT_DESKTOP_COMMAND, EVENT_DESKTOP_SETTINGS_CHANGED,
};
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{mpsc, Arc, Mutex};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};
use tauri::menu::{
    CheckMenuItem, CheckMenuItemBuilder, Menu, MenuBuilder, MenuItemBuilder, SubmenuBuilder,
};
use tauri::tray::{TrayIcon, TrayIconBuilder};
use tauri::{
    AppHandle, Emitter, LogicalSize, Manager, PhysicalPosition, PhysicalSize, WebviewWindow, Wry,
};

pub const MAIN_WINDOW_LABEL: &str = "main";
pub const TRAY_ID: &str = "desktodo-tray";

const MENU_ID_SHOW: &str = "desktop-show";
const MENU_ID_HIDE: &str = "desktop-hide";
const MENU_ID_PIN: &str = "desktop-pin";
const MENU_ID_RESET_POSITION: &str = "desktop-reset-position";
const MENU_ID_APPEARANCE: &str = "desktop-appearance";
const MENU_ID_RESET_SIZE: &str = "desktop-reset-size";
const MENU_ID_QUIT: &str = "desktop-quit";
const MENU_ID_FOCUS_RAPID: &str = "desktop-focus-rapid";
const MENU_ID_TAB_JOURNAL: &str = "desktop-tab-journal";
const MENU_ID_TAB_COLLECTIONS: &str = "desktop-tab-collections";
const MENU_ID_TAB_INDEX: &str = "desktop-tab-index";
const MENU_ID_CLOSE_WINDOW: &str = "desktop-close-window";
const MENU_ID_FONT_INCREASE: &str = "desktop-font-increase";
const MENU_ID_FONT_DECREASE: &str = "desktop-font-decrease";
const MENU_ID_FONT_RESET: &str = "desktop-font-reset";

const GEOMETRY_DEBOUNCE: Duration = Duration::from_millis(250);
const TRAY_TOOLTIP: &str = "Desk Todo";
const TRAY_TOOLTIP_PINNED: &str = "Desk Todo · 已置顶";

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum FontAdjustment {
    Increase,
    Decrease,
    Reset,
}

pub fn adjusted_font_scale(current: f64, adjustment: FontAdjustment) -> f64 {
    let normalized = normalize_font_scale(current);
    match adjustment {
        FontAdjustment::Increase => normalize_font_scale(normalized + FONT_SCALE_STEP),
        FontAdjustment::Decrease => normalize_font_scale(normalized - FONT_SCALE_STEP),
        FontAdjustment::Reset => FONT_SCALE_DEFAULT,
    }
}

/// Applies an appearance update to the separate settings store. Window size is
/// intentionally never touched here: font scale and window geometry stay
/// decoupled, and persistence errors keep the in-memory update active.
pub fn update_appearance_with(
    store: &SettingsStore,
    request: UpdateAppearanceRequest,
    tray_available: bool,
) -> DesktopSettingsView {
    let _ = store.update(|settings| {
        if let Some(font_scale) = request.font_scale {
            settings.font_scale = normalize_font_scale(font_scale);
        }
        if let Some(appearance) = request.appearance {
            settings.appearance = appearance;
        }
    });
    store.view(tray_available)
}

enum GeometryMessage {
    Frame(WindowFrameState),
    Flush(mpsc::SyncSender<()>),
    Stop,
}

/// Debounces position/size writes off the UI thread. Every write still goes
/// through `SettingsStore`'s atomic temp-file rename, and Flush/Stop make
/// hide/quit deterministic.
struct GeometrySaver {
    tx: Mutex<mpsc::Sender<GeometryMessage>>,
    join: Mutex<Option<JoinHandle<()>>>,
}

impl GeometrySaver {
    fn new(settings: Arc<SettingsStore>) -> Self {
        let (tx, rx) = mpsc::channel::<GeometryMessage>();
        let join = thread::Builder::new()
            .name("desktodo-geometry".into())
            .spawn(move || {
                let mut pending: Option<WindowFrameState> = None;
                let mut deadline: Option<Instant> = None;
                loop {
                    let message = match deadline {
                        Some(target) => {
                            let timeout = target.saturating_duration_since(Instant::now());
                            match rx.recv_timeout(timeout) {
                                Ok(message) => Some(message),
                                Err(mpsc::RecvTimeoutError::Timeout) => None,
                                Err(mpsc::RecvTimeoutError::Disconnected) => break,
                            }
                        }
                        None => match rx.recv() {
                            Ok(message) => Some(message),
                            Err(_) => break,
                        },
                    };
                    match message {
                        None => {
                            if let Some(frame) = pending.take() {
                                settings.set_frame(Some(frame));
                            }
                            deadline = None;
                        }
                        Some(GeometryMessage::Frame(frame)) => {
                            pending = Some(frame);
                            deadline = Some(Instant::now() + GEOMETRY_DEBOUNCE);
                        }
                        Some(GeometryMessage::Flush(ack)) => {
                            if let Some(frame) = pending.take() {
                                settings.set_frame(Some(frame));
                            }
                            deadline = None;
                            let _ = ack.send(());
                        }
                        Some(GeometryMessage::Stop) => {
                            if let Some(frame) = pending.take() {
                                settings.set_frame(Some(frame));
                            }
                            break;
                        }
                    }
                }
            })
            .expect("spawn geometry saver thread");
        Self {
            tx: Mutex::new(tx),
            join: Mutex::new(Some(join)),
        }
    }

    fn queue(&self, frame: WindowFrameState) {
        let tx = self
            .tx
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let _ = tx.send(GeometryMessage::Frame(frame));
    }

    fn flush_frame(&self, frame: WindowFrameState) {
        self.queue(frame);
        self.flush();
    }

    fn flush(&self) {
        let (ack_tx, ack_rx) = mpsc::sync_channel(1);
        {
            let tx = self
                .tx
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            if tx.send(GeometryMessage::Flush(ack_tx)).is_err() {
                return;
            }
        }
        let _ = ack_rx.recv_timeout(Duration::from_secs(2));
    }

    fn shutdown(&self) {
        {
            let tx = self
                .tx
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            let _ = tx.send(GeometryMessage::Stop);
        }
        let mut join = self
            .join
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        if let Some(handle) = join.take() {
            let _ = handle.join();
        }
    }
}

impl Drop for GeometrySaver {
    fn drop(&mut self) {
        self.shutdown();
    }
}

type MonitorSignature = (i32, i32, u32, u32, u64);

pub struct DesktopState {
    pub settings: Arc<SettingsStore>,
    tray_available: AtomicBool,
    geometry_ready: AtomicBool,
    quitting: AtomicBool,
    tray: Mutex<Option<TrayIcon<Wry>>>,
    tray_pin_item: Mutex<Option<CheckMenuItem<Wry>>>,
    geometry: GeometrySaver,
    last_monitor_signature: Mutex<Option<Vec<MonitorSignature>>>,
    _instance_guard: Mutex<Option<InstanceGuard>>,
}

impl DesktopState {
    pub fn new(settings_path: Option<PathBuf>, guard: Option<InstanceGuard>) -> Arc<Self> {
        let settings = Arc::new(SettingsStore::load(settings_path));
        let geometry = GeometrySaver::new(Arc::clone(&settings));
        Arc::new(Self {
            settings,
            tray_available: AtomicBool::new(false),
            geometry_ready: AtomicBool::new(false),
            quitting: AtomicBool::new(false),
            tray: Mutex::new(None),
            tray_pin_item: Mutex::new(None),
            geometry,
            last_monitor_signature: Mutex::new(None),
            _instance_guard: Mutex::new(guard),
        })
    }

    pub fn tray_available(&self) -> bool {
        self.tray_available.load(Ordering::SeqCst)
    }

    pub fn settings_view(&self) -> DesktopSettingsView {
        self.settings.view(self.tray_available())
    }
}

fn desktop_state(app: &AppHandle) -> Option<Arc<DesktopState>> {
    app.try_state::<Arc<DesktopState>>()
        .map(|state| state.inner().clone())
}

fn main_webview(app: &AppHandle) -> Option<WebviewWindow> {
    app.get_webview_window(MAIN_WINDOW_LABEL)
}

fn monitor_areas_with_primary(window: &WebviewWindow) -> (Vec<MonitorArea>, Option<usize>) {
    let mut available = window.available_monitors().unwrap_or_default();
    let primary = window.primary_monitor().ok().flatten();
    if available.is_empty() {
        if let Some(primary) = &primary {
            available.push(primary.clone());
        }
    }
    let areas: Vec<MonitorArea> = available
        .iter()
        .map(|monitor| {
            let work = monitor.work_area();
            MonitorArea::new(
                f64::from(work.position.x),
                f64::from(work.position.y),
                f64::from(work.size.width),
                f64::from(work.size.height),
                monitor.scale_factor(),
            )
        })
        .collect();
    let primary_index = primary.and_then(|primary| {
        available.iter().position(|monitor| {
            monitor.position() == primary.position() && monitor.size() == primary.size()
        })
    });
    (areas, primary_index)
}

fn current_rect(window: &WebviewWindow) -> Option<(PixelRect, f64)> {
    let position = window.outer_position().ok()?;
    let size = window.inner_size().ok()?;
    let scale_factor = window.scale_factor().ok()?;
    Some((
        PixelRect {
            x: f64::from(position.x),
            y: f64::from(position.y),
            width: f64::from(size.width),
            height: f64::from(size.height),
        },
        scale_factor,
    ))
}

fn frame_for_rect(rect: PixelRect, scale_factor: f64) -> WindowFrameState {
    WindowFrameState {
        x: rect.x.round(),
        y: rect.y.round(),
        width: rect.width.round().max(1.0),
        height: rect.height.round().max(1.0),
        scale_factor,
    }
}

fn apply_rect_with<S, P>(rect: &PixelRect, set_size: S, set_position: P) -> Result<(), String>
where
    S: FnOnce(PhysicalSize<u32>) -> Result<(), String>,
    P: FnOnce(PhysicalPosition<i32>) -> Result<(), String>,
{
    let width = rect.width.round().max(1.0) as u32;
    let height = rect.height.round().max(1.0) as u32;
    let x = rect.x.round() as i32;
    let y = rect.y.round() as i32;
    let mut errors = Vec::new();
    if let Err(error) = set_size(PhysicalSize::new(width, height)) {
        errors.push(format!("调整窗口大小失败：{error}"));
    }
    if let Err(error) = set_position(PhysicalPosition::new(x, y)) {
        errors.push(format!("调整窗口位置失败：{error}"));
    }
    if errors.is_empty() {
        Ok(())
    } else {
        Err(errors.join("；"))
    }
}

fn apply_rect(window: &WebviewWindow, rect: &PixelRect) -> Result<(), String> {
    apply_rect_with(
        rect,
        |size| window.set_size(size).map_err(|error| error.to_string()),
        |position| {
            window
                .set_position(position)
                .map_err(|error| error.to_string())
        },
    )
}

#[derive(Clone, Debug, PartialEq)]
struct GeometryOutcome {
    frame: Option<WindowFrameState>,
    error: Option<String>,
}

fn frame_matches_desired(desired: &PixelRect, frame: &WindowFrameState) -> bool {
    let tolerance = 2.0;
    (desired.x.round() - frame.x).abs() <= tolerance
        && (desired.y.round() - frame.y).abs() <= tolerance
        && (desired.width.round().max(1.0) - frame.width).abs() <= tolerance
        && (desired.height.round().max(1.0) - frame.height).abs() <= tolerance
}

/// The only frame eligible for persistence is the one read back from the real
/// window. A failed or ignored geometry request keeps that actual frame (and
/// therefore never records the unconfirmed target) while surfacing an explicit
/// error for command feedback / logging.
fn geometry_outcome(
    desired: &PixelRect,
    apply: Result<(), String>,
    actual: Option<(PixelRect, f64)>,
) -> GeometryOutcome {
    let frame = actual.map(|(rect, scale)| frame_for_rect(rect, scale));
    let mut errors = Vec::new();
    if let Err(error) = apply {
        errors.push(error);
    }
    match &frame {
        None => errors.push("无法读取窗口实际几何".to_string()),
        Some(frame) if errors.is_empty() && !frame_matches_desired(desired, frame) => {
            errors.push(format!(
                "窗口管理器未应用目标窗口几何（当前 {}×{} @ {},{}）",
                frame.width as i64, frame.height as i64, frame.x as i64, frame.y as i64
            ));
        }
        Some(_) => {}
    }
    GeometryOutcome {
        frame,
        error: if errors.is_empty() {
            None
        } else {
            Some(errors.join("；"))
        },
    }
}

fn persist_geometry_outcome(state: &Arc<DesktopState>, outcome: &GeometryOutcome) {
    if let Some(frame) = outcome.frame.clone() {
        state.geometry.flush_frame(frame);
    }
}

fn apply_and_persist_rect(
    window: &WebviewWindow,
    state: &Arc<DesktopState>,
    desired: &PixelRect,
) -> Result<(), String> {
    let apply = apply_rect(window, desired);
    let outcome = geometry_outcome(desired, apply, current_rect(window));
    persist_geometry_outcome(state, &outcome);
    outcome.error.map_or(Ok(()), Err)
}

fn persist_actual_window_frame(
    window: &WebviewWindow,
    state: &Arc<DesktopState>,
) -> Option<WindowFrameState> {
    let (rect, scale) = current_rect(window)?;
    let frame = frame_for_rect(rect, scale);
    state.geometry.flush_frame(frame.clone());
    Some(frame)
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
enum HideStrategy {
    HideToTray,
    Minimize,
}

/// Building a tray icon is not proof that the desktop shell will display it
/// (Linux appindicator support varies by environment). Conservatively keep
/// Linux' close/hide path on minimize so the window stays reachable from the
/// taskbar even when an icon was constructed but is not visible; relaunching
/// the app also re-activates any hidden/minimized primary via single-instance.
fn hide_strategy(target_os: &str, tray_available: bool) -> HideStrategy {
    if target_os == "linux" {
        HideStrategy::Minimize
    } else if tray_available {
        HideStrategy::HideToTray
    } else {
        HideStrategy::Minimize
    }
}

fn queue_window_frame(window: &WebviewWindow, state: &Arc<DesktopState>) {
    if !state.geometry_ready.load(Ordering::SeqCst)
        || state.quitting.load(Ordering::SeqCst)
        || window.is_minimized().unwrap_or(false)
    {
        return;
    }
    if let Some((rect, scale_factor)) = current_rect(window) {
        state.geometry.queue(frame_for_rect(rect, scale_factor));
    }
}

fn persist_window_frame_sync(window: &WebviewWindow, state: &Arc<DesktopState>) {
    // Minimized windows report synthetic off-screen positions on some
    // platforms; keep the last valid saved frame instead.
    if window.is_minimized().unwrap_or(false) {
        return;
    }
    if let Some((rect, scale_factor)) = current_rect(window) {
        state
            .geometry
            .flush_frame(frame_for_rect(rect, scale_factor));
    }
}

fn emit_settings_changed(app: &AppHandle, view: &DesktopSettingsView) {
    let _ = app.emit(EVENT_DESKTOP_SETTINGS_CHANGED, view);
}

fn emit_desktop_command(app: &AppHandle, command: &'static str) {
    let _ = app.emit(EVENT_DESKTOP_COMMAND, command);
}

fn sync_tray_pin_indicator(state: &Arc<DesktopState>, pinned: bool) {
    if let Some(item) = state
        .tray_pin_item
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
        .as_ref()
    {
        let _ = item.set_checked(pinned);
    }
    if let Some(tray) = state
        .tray
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
        .as_ref()
    {
        let _ = tray.set_tooltip(Some(if pinned {
            TRAY_TOOLTIP_PINNED
        } else {
            TRAY_TOOLTIP
        }));
    }
}

fn restore_window(
    app: &tauri::App,
    window: &WebviewWindow,
    state: &Arc<DesktopState>,
) -> Result<PixelRect, String> {
    let settings = state.settings.get();
    let scale_factor = window.scale_factor().unwrap_or(1.0);
    let (monitors, primary) = monitor_areas_with_primary(window);
    let mut rect =
        resolve_initial_frame(settings.frame.as_ref(), &monitors, primary).unwrap_or(PixelRect {
            x: 0.0,
            y: 0.0,
            width: DEFAULT_WIDTH_LOGICAL * scale_factor,
            height: DEFAULT_HEIGHT_LOGICAL * scale_factor,
        });
    if !rect.width.is_finite()
        || rect.width <= 0.0
        || !rect.height.is_finite()
        || rect.height <= 0.0
    {
        rect.width = DEFAULT_WIDTH_LOGICAL * scale_factor;
        rect.height = DEFAULT_HEIGHT_LOGICAL * scale_factor;
    }
    let _ = window.set_min_size(Some(LogicalSize::new(
        MIN_WIDTH_LOGICAL,
        MIN_HEIGHT_LOGICAL,
    )));
    // Some window managers (including macOS AppKit) override the frame of a
    // still-hidden window when it is first shown, so the same target is
    // applied again immediately after showing in `initialize`. Failures here
    // are non-fatal: initialize re-reads and persists the real window frame.
    if let Err(error) = apply_rect(window, &rect) {
        eprintln!("无法预应用窗口几何：{error}");
    }
    match window.set_always_on_top(settings.pinned) {
        Ok(()) => {}
        Err(error) => {
            eprintln!("无法恢复始终置顶状态：{error}");
            state.settings.update(|settings| settings.pinned = false);
        }
    }
    let _ = app;
    Ok(rect)
}

fn build_app_menu(app: &tauri::App) -> Result<Menu<Wry>, String> {
    let build = || -> tauri::Result<Menu<Wry>> {
        let quit_item = MenuItemBuilder::with_id(MENU_ID_QUIT, "退出 Desk Todo")
            .accelerator("CmdOrCtrl+Q")
            .build(app)?;
        let focus_rapid = MenuItemBuilder::with_id(MENU_ID_FOCUS_RAPID, "快速记录")
            .accelerator("CmdOrCtrl+N")
            .build(app)?;
        let tab_journal = MenuItemBuilder::with_id(MENU_ID_TAB_JOURNAL, "日志")
            .accelerator("CmdOrCtrl+1")
            .build(app)?;
        let tab_collections = MenuItemBuilder::with_id(MENU_ID_TAB_COLLECTIONS, "合集")
            .accelerator("CmdOrCtrl+2")
            .build(app)?;
        let tab_index = MenuItemBuilder::with_id(MENU_ID_TAB_INDEX, "索引")
            .accelerator("CmdOrCtrl+3")
            .build(app)?;
        let close_window = MenuItemBuilder::with_id(MENU_ID_CLOSE_WINDOW, "关闭窗口")
            .accelerator("CmdOrCtrl+W")
            .build(app)?;
        let appearance = MenuItemBuilder::with_id(MENU_ID_APPEARANCE, "外观设置…")
            .accelerator("CmdOrCtrl+,")
            .build(app)?;
        let font_increase = MenuItemBuilder::with_id(MENU_ID_FONT_INCREASE, "放大字体")
            .accelerator("CmdOrCtrl+=")
            .build(app)?;
        let font_decrease = MenuItemBuilder::with_id(MENU_ID_FONT_DECREASE, "缩小字体")
            .accelerator("CmdOrCtrl+-")
            .build(app)?;
        let font_reset = MenuItemBuilder::with_id(MENU_ID_FONT_RESET, "恢复默认字体（100%）")
            .accelerator("CmdOrCtrl+0")
            .build(app)?;
        let reset_size =
            MenuItemBuilder::with_id(MENU_ID_RESET_SIZE, "恢复默认窗口大小").build(app)?;
        let reset_position =
            MenuItemBuilder::with_id(MENU_ID_RESET_POSITION, "恢复默认位置").build(app)?;

        let edit_menu = SubmenuBuilder::new(app, "编辑")
            .undo()
            .redo()
            .separator()
            .cut()
            .copy()
            .paste()
            .select_all()
            .build()?;
        let journal_menu = SubmenuBuilder::new(app, "日志")
            .item(&focus_rapid)
            .separator()
            .item(&tab_journal)
            .item(&tab_collections)
            .item(&tab_index)
            .separator()
            .item(&close_window)
            .build()?;
        let appearance_menu = SubmenuBuilder::new(app, "外观")
            .item(&appearance)
            .separator()
            .item(&font_increase)
            .item(&font_decrease)
            .item(&font_reset)
            .separator()
            .item(&reset_size)
            .item(&reset_position)
            .build()?;

        let mut builder = MenuBuilder::new(app);
        #[cfg(target_os = "macos")]
        {
            let app_menu = SubmenuBuilder::new(app, "Desk Todo")
                .about(None)
                .separator()
                .services()
                .separator()
                .hide()
                .hide_others()
                .show_all()
                .separator()
                .item(&quit_item)
                .build()?;
            builder = builder.item(&app_menu);
        }
        #[cfg(not(target_os = "macos"))]
        {
            let file_menu = SubmenuBuilder::new(app, "文件").item(&quit_item).build()?;
            builder = builder.item(&file_menu);
        }
        builder
            .item(&edit_menu)
            .item(&journal_menu)
            .item(&appearance_menu)
            .build()
    };
    build().map_err(|error| error.to_string())
}

fn build_tray(app: &tauri::App, state: &Arc<DesktopState>) -> bool {
    let pinned = state.settings.get().pinned;
    let build = || -> tauri::Result<(TrayIcon<Wry>, CheckMenuItem<Wry>)> {
        let show = MenuItemBuilder::with_id(MENU_ID_SHOW, "显示窗口").build(app)?;
        let hide = MenuItemBuilder::with_id(MENU_ID_HIDE, "隐藏窗口").build(app)?;
        let pin = CheckMenuItemBuilder::with_id(MENU_ID_PIN, "始终置顶")
            .checked(pinned)
            .build(app)?;
        let reset_position =
            MenuItemBuilder::with_id(MENU_ID_RESET_POSITION, "恢复默认位置").build(app)?;
        let appearance = MenuItemBuilder::with_id(MENU_ID_APPEARANCE, "外观设置…").build(app)?;
        let reset_size =
            MenuItemBuilder::with_id(MENU_ID_RESET_SIZE, "恢复默认窗口大小").build(app)?;
        let quit = MenuItemBuilder::with_id(MENU_ID_QUIT, "退出 Desk Todo").build(app)?;
        let menu = MenuBuilder::new(app)
            .item(&show)
            .item(&hide)
            .item(&pin)
            .separator()
            .item(&reset_position)
            .item(&appearance)
            .item(&reset_size)
            .separator()
            .item(&quit)
            .build()?;
        let mut builder = TrayIconBuilder::with_id(TRAY_ID)
            .menu(&menu)
            .tooltip(if pinned {
                TRAY_TOOLTIP_PINNED
            } else {
                TRAY_TOOLTIP
            })
            .show_menu_on_left_click(true);
        if let Some(icon) = app.default_window_icon() {
            #[cfg(target_os = "macos")]
            {
                builder = builder.icon_templated(icon.clone());
            }
            #[cfg(not(target_os = "macos"))]
            {
                builder = builder.icon(icon.clone());
            }
        }
        let tray = builder.build(app)?;
        Ok((tray, pin))
    };
    match build() {
        Ok((tray, pin)) => {
            *state
                .tray
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner()) = Some(tray);
            *state
                .tray_pin_item
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner()) = Some(pin);
            state.tray_available.store(true, Ordering::SeqCst);
            true
        }
        Err(error) => {
            eprintln!("系统托盘不可用，将以最小化方式降级：{error}");
            state.tray_available.store(false, Ordering::SeqCst);
            false
        }
    }
}

fn monitor_signature(window: &WebviewWindow) -> Option<Vec<MonitorSignature>> {
    let monitors = window.available_monitors().ok()?;
    let mut signatures: Vec<MonitorSignature> = monitors
        .iter()
        .map(|monitor| {
            let work = monitor.work_area();
            (
                work.position.x,
                work.position.y,
                work.size.width,
                work.size.height,
                monitor.scale_factor().to_bits(),
            )
        })
        .collect();
    signatures.sort();
    Some(signatures)
}

fn poll_display_changes(app: &AppHandle, state: &Arc<DesktopState>) {
    if state.quitting.load(Ordering::SeqCst) || !state.geometry_ready.load(Ordering::SeqCst) {
        return;
    }
    let Some(window) = main_webview(app) else {
        return;
    };
    let Some(signature) = monitor_signature(&window) else {
        return;
    };
    if signature.is_empty() {
        return;
    }
    let changed = {
        let mut last = state
            .last_monitor_signature
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let changed = last.as_ref().is_some_and(|previous| previous != &signature);
        *last = Some(signature);
        changed
    };
    if changed {
        refit_window(&window, state, true);
    }
}

/// Tauri does not expose a cross-platform display-arrangement event, so a
/// light main-thread poll notices unplugged monitors or changed work areas
/// (dock/taskbar moves, resolution changes) and refits the window promptly.
fn start_display_watch(app: AppHandle, state: Arc<DesktopState>) {
    let _ = thread::Builder::new()
        .name("desktodo-display-watch".into())
        .spawn(move || loop {
            thread::sleep(Duration::from_millis(1500));
            if state.quitting.load(Ordering::SeqCst) {
                break;
            }
            let handle = app.clone();
            let state_for_thread = Arc::clone(&state);
            let (done_tx, done_rx) = mpsc::sync_channel::<()>(1);
            let result = app.run_on_main_thread(move || {
                poll_display_changes(&handle, &state_for_thread);
                let _ = done_tx.send(());
            });
            if result.is_err() {
                break;
            }
            let _ = done_rx.recv_timeout(Duration::from_secs(2));
        });
}

fn ensure_window_visible(window: &WebviewWindow, state: &Arc<DesktopState>) {
    if state.quitting.load(Ordering::SeqCst)
        || !state.geometry_ready.load(Ordering::SeqCst)
        || window.is_minimized().unwrap_or(false)
    {
        return;
    }
    let Some((rect, scale_factor)) = current_rect(window) else {
        return;
    };
    let (monitors, primary) = monitor_areas_with_primary(window);
    if monitors.is_empty() || best_monitor_index(rect, &monitors).is_some() {
        return;
    }
    if let Some(refitted) = refit_frame(rect, scale_factor, &monitors, primary) {
        if let Err(error) = apply_and_persist_rect(window, state, &refitted) {
            eprintln!("无法将窗口恢复到可见工作区：{error}");
        }
    }
}

/// Restores geometry and persisted pin state, installs the application menu
/// and tray, then shows the main window. Called once from Tauri setup after
/// the single-instance claim and journal bootstrap succeed.
pub fn initialize(
    app: &mut tauri::App,
    settings_path: Option<PathBuf>,
    guard: Option<InstanceGuard>,
) -> Result<Arc<DesktopState>, String> {
    let state = DesktopState::new(settings_path, guard);
    app.manage(Arc::clone(&state));
    let window = main_webview(app.handle()).ok_or_else(|| "未找到主窗口".to_string())?;
    let target_rect = restore_window(app, &window, &state)?;
    let menu = build_app_menu(app)?;
    app.set_menu(menu).map_err(|error| error.to_string())?;
    build_tray(app, &state);
    #[cfg(target_os = "macos")]
    {
        let _ = app.show();
    }
    let _ = window.show();
    if current_rect(&window).map_or(true, |(actual, _)| actual != target_rect) {
        if let Err(error) = apply_rect(&window, &target_rect) {
            eprintln!("无法恢复窗口几何，将保留系统实际位置：{error}");
        }
    }
    let persisted = state.settings.get();
    if let Err(error) = window.set_always_on_top(persisted.pinned) {
        eprintln!("无法恢复始终置顶状态：{error}");
        let updated = state.settings.update(|settings| settings.pinned = false);
        sync_tray_pin_indicator(&state, updated.pinned);
    }
    let _ = window.set_focus();
    // Persist only the frame read back from the real window, never the
    // unconfirmed target computed above.
    persist_actual_window_frame(&window, &state);
    state.geometry_ready.store(true, Ordering::SeqCst);
    start_display_watch(app.handle().clone(), Arc::clone(&state));
    Ok(state)
}

fn refit_window(window: &WebviewWindow, state: &Arc<DesktopState>, persist: bool) {
    if window.is_minimized().unwrap_or(false) {
        return;
    }
    let (monitors, primary) = monitor_areas_with_primary(window);
    if monitors.is_empty() {
        return;
    }
    let Some((current, scale_factor)) = current_rect(window) else {
        return;
    };
    if let Some(rect) = refit_frame(current, scale_factor, &monitors, primary) {
        let changed = (rect.x - current.x).abs() > 0.5
            || (rect.y - current.y).abs() > 0.5
            || (rect.width - current.width).abs() > 0.5
            || (rect.height - current.height).abs() > 0.5;
        if changed {
            if let Err(error) = apply_and_persist_rect(window, state, &rect) {
                eprintln!("无法适配窗口几何：{error}");
            }
        } else if persist {
            persist_actual_window_frame(window, state);
        }
    }
}

fn schedule_screen_refit(app: &AppHandle, state: &Arc<DesktopState>) {
    let app_handle = app.clone();
    let state = Arc::clone(state);
    let _ = thread::Builder::new()
        .name("desktodo-screen-refit".into())
        .spawn(move || {
            thread::sleep(Duration::from_millis(120));
            let handle = app_handle.clone();
            let _ = app_handle.run_on_main_thread(move || {
                if let Some(window) = main_webview(&handle) {
                    refit_window(&window, &state, true);
                }
            });
        });
}

/// Shows and focuses the main window (from Dock reopen, tray, menu, or a
/// duplicate launch). If the window ended up outside every monitor's work
/// area it is first refitted onto the primary monitor.
pub fn show_main_window(app: &AppHandle) {
    let Some(window) = main_webview(app) else {
        return;
    };
    let state = desktop_state(app);
    #[cfg(target_os = "macos")]
    {
        let _ = app.show();
    }
    let _ = window.unminimize();
    if let Some(state) = &state {
        ensure_window_visible(&window, state);
    }
    // AppKit can reposition a window that was ordered out when it is ordered
    // back in (notably when the app is re-activated). Remember the intended
    // frame and re-apply it if the compositor moved the window on show.
    let intended = current_rect(&window);
    let _ = window.show();
    if let Some(state) = &state {
        // Keep the persisted always-on-top level across hide/reopen even if a
        // platform resets window levels when ordering a hidden window back in.
        let pinned = state.settings.get().pinned;
        if let Err(error) = window.set_always_on_top(pinned) {
            eprintln!("无法恢复始终置顶状态：{error}");
            state.settings.update(|settings| settings.pinned = false);
        }
        sync_tray_pin_indicator(state, state.settings.get().pinned);
        let view = state.settings_view();
        emit_settings_changed(app, &view);
    }
    let _ = window.set_focus();
    if let Some((intended_rect, intended_scale)) = intended {
        let after_show = current_rect(&window);
        if after_show.map_or(true, |(actual, _)| actual != intended_rect) {
            let apply = apply_rect(&window, &intended_rect);
            let outcome = geometry_outcome(&intended_rect, apply, current_rect(&window));
            if let Some(state) = &state {
                persist_geometry_outcome(state, &outcome);
            }
            if let Some(error) = outcome.error {
                eprintln!("重新显示窗口后未能恢复原几何：{error}");
            }
        } else if let (Some(state), Some((_, actual_scale))) = (&state, after_show) {
            if (actual_scale - intended_scale).abs() > 1e-6 {
                persist_actual_window_frame(&window, state);
            }
        }
    }
}

/// Hides the window to the tray. If this desktop has no usable tray, the
/// window is minimized instead so it stays reachable from the taskbar/Dock
/// and never strands a hidden background process.
pub fn hide_main_window(app: &AppHandle) {
    let state = desktop_state(app);
    let Some(window) = main_webview(app) else {
        return;
    };
    if let Some(state) = &state {
        persist_window_frame_sync(&window, state);
    }
    let tray_available = state
        .as_ref()
        .map(|state| state.tray_available())
        .unwrap_or(false);
    if hide_strategy(std::env::consts::OS, tray_available) == HideStrategy::HideToTray
        && window.hide().is_ok()
    {
        return;
    }
    if let Err(error) = window.minimize() {
        eprintln!("无法最小化窗口：{error}");
    }
}

pub fn quit_app(app: &AppHandle, state: &Arc<DesktopState>) {
    if state.quitting.swap(true, Ordering::SeqCst) {
        return;
    }
    if let Some(window) = main_webview(app) {
        persist_window_frame_sync(&window, state);
    }
    state.geometry.shutdown();
    app.exit(0);
}

fn set_pinned(
    app: &AppHandle,
    state: &Arc<DesktopState>,
    pinned: bool,
) -> Result<DesktopSettingsView, String> {
    let window = main_webview(app).ok_or_else(|| "未找到主窗口".to_string())?;
    window
        .set_always_on_top(pinned)
        .map_err(|error| format!("无法切换始终置顶：{error}"))?;
    state.settings.update(|settings| settings.pinned = pinned);
    sync_tray_pin_indicator(state, state.settings.get().pinned);
    let view = state.settings_view();
    emit_settings_changed(app, &view);
    Ok(view)
}

pub fn set_always_on_top(
    app: &AppHandle,
    state: &Arc<DesktopState>,
    request: SetAlwaysOnTopRequest,
) -> Result<DesktopSettingsView, String> {
    set_pinned(app, state, request.pinned)
}

pub fn update_appearance(
    app: &AppHandle,
    state: &Arc<DesktopState>,
    request: UpdateAppearanceRequest,
) -> DesktopSettingsView {
    let view = update_appearance_with(&state.settings, request, state.tray_available());
    emit_settings_changed(app, &view);
    view
}

fn adjust_font_menu(app: &AppHandle, state: &Arc<DesktopState>, adjustment: FontAdjustment) {
    let current = state.settings.get().font_scale;
    let next = adjusted_font_scale(current, adjustment);
    if (next - current).abs() > 1e-9 {
        state.settings.update(|settings| settings.font_scale = next);
    }
    let view = state.settings_view();
    emit_settings_changed(app, &view);
}

pub fn retry_settings_save(app: &AppHandle, state: &Arc<DesktopState>) -> DesktopSettingsView {
    // An unchanged update with a pending last_error retries the atomic write
    // and clears the error on success while keeping the in-memory value.
    state.settings.update(|_| {});
    let view = state.settings_view();
    emit_settings_changed(app, &view);
    view
}

pub fn reset_window_size(
    app: &AppHandle,
    state: &Arc<DesktopState>,
) -> Result<DesktopSettingsView, String> {
    let window = main_webview(app).ok_or_else(|| "未找到主窗口".to_string())?;
    let scale_factor = window.scale_factor().unwrap_or(1.0);
    let (current, _) = current_rect(&window).ok_or_else(|| "无法读取窗口尺寸".to_string())?;
    let (monitors, primary) = monitor_areas_with_primary(&window);
    let target = reset_size_frame(current, &monitors, primary).unwrap_or(PixelRect {
        x: current.x,
        y: current.y,
        width: DEFAULT_WIDTH_LOGICAL * scale_factor,
        height: DEFAULT_HEIGHT_LOGICAL * scale_factor,
    });
    let result = apply_and_persist_rect(&window, state, &target);
    let view = state.settings_view();
    emit_settings_changed(app, &view);
    result
        .map(|()| view)
        .map_err(|error| format!("无法恢复默认窗口大小：{error}"))
}

pub fn reset_window_position(
    app: &AppHandle,
    state: &Arc<DesktopState>,
) -> Result<DesktopSettingsView, String> {
    let window = main_webview(app).ok_or_else(|| "未找到主窗口".to_string())?;
    let (current, _) = current_rect(&window).ok_or_else(|| "无法读取窗口位置".to_string())?;
    let (monitors, primary) = monitor_areas_with_primary(&window);
    let result = if let Some(target) = reset_position_frame(current, &monitors, primary) {
        apply_and_persist_rect(&window, state, &target)
    } else {
        window
            .center()
            .map_err(|error| format!("居中窗口失败：{error}"))
            .and_then(|()| {
                persist_actual_window_frame(&window, state)
                    .map(|_| ())
                    .ok_or_else(|| "无法读取窗口实际位置".to_string())
            })
    };
    let view = state.settings_view();
    emit_settings_changed(app, &view);
    result
        .map(|()| view)
        .map_err(|error| format!("无法恢复默认位置：{error}"))
}

pub fn hide_main_window_command(app: &AppHandle) {
    hide_main_window(app);
}

pub fn quit_app_command(app: &AppHandle) {
    if let Some(state) = desktop_state(app) {
        quit_app(app, &state);
    } else {
        app.exit(0);
    }
}

/// Handles native application menu and tray menu events through one path so
/// accelerated shortcuts and tray clicks keep identical semantics.
pub fn handle_menu_event(app: &AppHandle, id: &str) {
    match id {
        MENU_ID_SHOW => show_main_window(app),
        MENU_ID_HIDE | MENU_ID_CLOSE_WINDOW => hide_main_window(app),
        MENU_ID_PIN => {
            if let Some(state) = desktop_state(app) {
                let next = !state.settings.get().pinned;
                if let Err(error) = set_pinned(app, &state, next) {
                    eprintln!("{error}");
                    // The native check item toggled itself before dispatch;
                    // put it and the UI back on the confirmed setting.
                    sync_tray_pin_indicator(&state, state.settings.get().pinned);
                    emit_settings_changed(app, &state.settings_view());
                }
            }
        }
        MENU_ID_RESET_POSITION => {
            if let Some(state) = desktop_state(app) {
                if let Err(error) = reset_window_position(app, &state) {
                    eprintln!("{error}");
                }
            }
        }
        MENU_ID_APPEARANCE => {
            show_main_window(app);
            emit_desktop_command(app, DESKTOP_COMMAND_OPEN_APPEARANCE_SETTINGS);
        }
        MENU_ID_RESET_SIZE => {
            if let Some(state) = desktop_state(app) {
                if let Err(error) = reset_window_size(app, &state) {
                    eprintln!("{error}");
                }
            }
        }
        MENU_ID_QUIT => quit_app_command(app),
        MENU_ID_FOCUS_RAPID => {
            show_main_window(app);
            emit_desktop_command(app, DESKTOP_COMMAND_FOCUS_RAPID_LOG);
        }
        MENU_ID_TAB_JOURNAL => {
            show_main_window(app);
            emit_desktop_command(app, DESKTOP_COMMAND_SWITCH_JOURNAL);
        }
        MENU_ID_TAB_COLLECTIONS => {
            show_main_window(app);
            emit_desktop_command(app, DESKTOP_COMMAND_SWITCH_COLLECTIONS);
        }
        MENU_ID_TAB_INDEX => {
            show_main_window(app);
            emit_desktop_command(app, DESKTOP_COMMAND_SWITCH_INDEX);
        }
        MENU_ID_FONT_INCREASE | MENU_ID_FONT_DECREASE | MENU_ID_FONT_RESET => {
            if let Some(state) = desktop_state(app) {
                let adjustment = match id {
                    MENU_ID_FONT_INCREASE => FontAdjustment::Increase,
                    MENU_ID_FONT_DECREASE => FontAdjustment::Decrease,
                    _ => FontAdjustment::Reset,
                };
                adjust_font_menu(app, &state, adjustment);
            }
        }
        _ => {}
    }
}

pub fn handle_window_event(window: &tauri::Window, event: &tauri::WindowEvent) {
    if window.label() != MAIN_WINDOW_LABEL {
        return;
    }
    let app = window.app_handle();
    let Some(state) = desktop_state(app) else {
        return;
    };
    match event {
        tauri::WindowEvent::CloseRequested { api, .. } => {
            if state.quitting.load(Ordering::SeqCst) {
                return;
            }
            // Closing the window is distinct from quitting the app: keep the
            // background process alive and hide/minimize the window instead.
            api.prevent_close();
            hide_main_window(app);
        }
        tauri::WindowEvent::Moved(_) | tauri::WindowEvent::Resized(_) => {
            if let Some(webview) = main_webview(app) {
                queue_window_frame(&webview, &state);
            }
        }
        tauri::WindowEvent::ScaleFactorChanged { .. } => {
            schedule_screen_refit(app, &state);
        }
        tauri::WindowEvent::Focused(true) => {
            if let Some(webview) = main_webview(app) {
                ensure_window_visible(&webview, &state);
            }
        }
        _ => {}
    }
}

pub fn handle_run_event(app: &AppHandle, event: &tauri::RunEvent) {
    match event {
        #[cfg(target_os = "macos")]
        tauri::RunEvent::Reopen { .. } => show_main_window(app),
        tauri::RunEvent::ExitRequested { .. } => {
            if let Some(state) = desktop_state(app) {
                if !state.quitting.load(Ordering::SeqCst) {
                    if let Some(window) = main_webview(app) {
                        persist_window_frame_sync(&window, &state);
                    }
                }
            }
        }
        tauri::RunEvent::Exit => {
            if let Some(state) = desktop_state(app) {
                state.geometry.shutdown();
            }
        }
        _ => {}
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use desktodo_contracts::AppearanceMode;

    fn temp_store() -> (tempfile::TempDir, Arc<SettingsStore>) {
        let directory = tempfile::tempdir().unwrap();
        let store = Arc::new(SettingsStore::load(Some(
            directory.path().join("settings.json"),
        )));
        (directory, store)
    }

    #[test]
    fn geometry_apply_reports_failures_and_never_persists_unconfirmed_targets() {
        let desired = PixelRect {
            x: 100.0,
            y: 120.0,
            width: 752.0,
            height: 1240.0,
        };
        let actual = PixelRect {
            x: 260.0,
            y: 180.0,
            width: 640.0,
            height: 900.0,
        };

        let applied = geometry_outcome(&desired, Ok(()), Some((desired, 2.0)));
        assert_eq!(applied.error, None);
        assert_eq!(
            applied.frame,
            Some(frame_for_rect(desired, 2.0)),
            "matching readback keeps actual frame and scale factor"
        );

        let clamped = geometry_outcome(&desired, Ok(()), Some((actual, 2.0)));
        assert_eq!(
            clamped.frame,
            Some(frame_for_rect(actual, 2.0)),
            "window-manager override persists readback rather than target"
        );
        assert_ne!(clamped.frame, Some(frame_for_rect(desired, 2.0)));
        assert!(clamped
            .error
            .as_deref()
            .is_some_and(|error| error.contains("未应用目标窗口几何")));

        let failed = geometry_outcome(
            &desired,
            Err("调整窗口大小失败：unsupported".into()),
            Some((actual, 2.0)),
        );
        assert_eq!(failed.frame, Some(frame_for_rect(actual, 2.0)));
        assert!(failed
            .error
            .as_deref()
            .is_some_and(|error| error.contains("调整窗口大小失败：unsupported")));

        let unreadable = geometry_outcome(&desired, Ok(()), None);
        assert_eq!(unreadable.frame, None);
        assert!(unreadable
            .error
            .as_deref()
            .is_some_and(|error| error.contains("无法读取窗口实际几何")));
    }

    #[test]
    fn apply_rect_with_attempts_both_axes_and_collects_errors() {
        let target = PixelRect {
            x: 10.0,
            y: 20.0,
            width: 300.0,
            height: 400.0,
        };
        let size_failed = apply_rect_with(
            &target,
            |size| {
                assert_eq!(size, PhysicalSize::new(300, 400));
                Err("size unsupported".to_string())
            },
            |position| {
                assert_eq!(position, PhysicalPosition::new(10, 20));
                Ok(())
            },
        )
        .unwrap_err();
        assert!(size_failed.contains("调整窗口大小失败：size unsupported"));
        assert!(!size_failed.contains("调整窗口位置失败"));

        let mut sized = false;
        let mut positioned = false;
        let both_failed = apply_rect_with(
            &target,
            |_| {
                sized = true;
                Err("no size".to_string())
            },
            |_| {
                positioned = true;
                Err("no position".to_string())
            },
        )
        .unwrap_err();
        assert!(
            sized && positioned,
            "both axes are attempted even if one fails"
        );
        assert!(both_failed.contains("no size"));
        assert!(both_failed.contains("no position"));
    }

    #[test]
    fn hide_strategy_does_not_trust_tray_build_success_on_linux() {
        assert_eq!(hide_strategy("linux", true), HideStrategy::Minimize);
        assert_eq!(hide_strategy("linux", false), HideStrategy::Minimize);
        assert_eq!(hide_strategy("macos", true), HideStrategy::HideToTray);
        assert_eq!(hide_strategy("macos", false), HideStrategy::Minimize);
        assert_eq!(hide_strategy("windows", true), HideStrategy::HideToTray);
        assert_eq!(hide_strategy("windows", false), HideStrategy::Minimize);
    }

    #[test]
    fn font_adjustments_step_clamp_and_reset_without_touching_geometry() {
        let (_dir, store) = temp_store();
        store.set_frame(Some(WindowFrameState {
            x: 100.0,
            y: 80.0,
            width: 500.0,
            height: 700.0,
            scale_factor: 2.0,
        }));
        let view = update_appearance_with(
            &store,
            UpdateAppearanceRequest {
                font_scale: Some(1.5),
                appearance: Some(AppearanceMode::Dark),
            },
            true,
        );
        assert_eq!(view.font_scale, 1.5);
        assert_eq!(view.appearance, AppearanceMode::Dark);
        assert_eq!(
            view.frame,
            Some(WindowFrameState {
                x: 100.0,
                y: 80.0,
                width: 500.0,
                height: 700.0,
                scale_factor: 2.0,
            }),
            "changing font scale must not alter saved window geometry"
        );

        assert_eq!(adjusted_font_scale(2.0, FontAdjustment::Increase), 2.0);
        assert_eq!(adjusted_font_scale(0.75, FontAdjustment::Decrease), 0.75);
        assert_eq!(adjusted_font_scale(1.0, FontAdjustment::Increase), 1.05);
        assert_eq!(adjusted_font_scale(1.0, FontAdjustment::Decrease), 0.95);
        assert_eq!(adjusted_font_scale(1.75, FontAdjustment::Increase), 1.8);
        assert_eq!(adjusted_font_scale(1.8, FontAdjustment::Reset), 1.0);

        // Out-of-range and off-step values are normalized on write and persist.
        let clamped = update_appearance_with(
            &store,
            UpdateAppearanceRequest {
                font_scale: Some(9.0),
                appearance: Some(AppearanceMode::System),
            },
            true,
        );
        assert_eq!(clamped.font_scale, 2.0);
        assert_eq!(clamped.appearance, AppearanceMode::System);
        let reloaded = SettingsStore::load(store.path().map(std::path::Path::to_path_buf));
        assert_eq!(reloaded.get().font_scale, 2.0);
        assert_eq!(reloaded.get().appearance, AppearanceMode::System);
        assert_eq!(reloaded.get().frame, view.frame);
    }

    #[test]
    fn appearance_update_never_repairs_or_rewrites_pinned_or_frame_fields() {
        let (_dir, store) = temp_store();
        let pinned = store.update(|settings| settings.pinned = true);
        assert!(pinned.pinned);
        let view = update_appearance_with(
            &store,
            UpdateAppearanceRequest {
                font_scale: None,
                appearance: Some(AppearanceMode::Dark),
            },
            false,
        );
        assert!(view.pinned);
        assert_eq!(view.appearance, AppearanceMode::Dark);
        assert_eq!(view.font_scale, 1.0);
        assert!(!view.tray_available);
    }
}
