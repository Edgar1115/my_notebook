use crate::adapters::paths::WebViewStoragePlan;
use crate::settings::{normalize_font_scale, SettingsStore, FONT_SCALE_DEFAULT, FONT_SCALE_STEP};
use crate::single_instance::{ActivationReport, ActivationResult, InstanceGuard};
use crate::window_layout::{
    best_monitor_index, default_frame, refit_frame, reset_position_frame, reset_size_frame,
    resolve_initial_frame, MonitorArea, PixelRect, DEFAULT_HEIGHT_LOGICAL, DEFAULT_WIDTH_LOGICAL,
    MIN_HEIGHT_LOGICAL, MIN_WIDTH_LOGICAL,
};
use desktodo_contracts::{
    DesktopSettingsView, SetAlwaysOnTopRequest, UpdateAppearanceRequest, WindowFrameState,
    DESKTOP_COMMAND_FOCUS_RAPID_LOG, DESKTOP_COMMAND_OPEN_APPEARANCE_SETTINGS,
    DESKTOP_COMMAND_SWITCH_COLLECTIONS, DESKTOP_COMMAND_SWITCH_INDEX,
    DESKTOP_COMMAND_SWITCH_JOURNAL, EVENT_DESKTOP_COMMAND, EVENT_DESKTOP_SETTINGS_CHANGED,
};
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{mpsc, Arc, Condvar, Mutex};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};
use tauri::menu::{
    CheckMenuItem, CheckMenuItemBuilder, Menu, MenuBuilder, MenuItemBuilder, SubmenuBuilder,
};
use tauri::tray::{TrayIcon, TrayIconBuilder};
use tauri::{
    AppHandle, Emitter, LogicalSize, Manager, PhysicalPosition, PhysicalSize, WebviewWindow,
    WebviewWindowBuilder, Wry,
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
const GEOMETRY_CONFIRM_TIMEOUT: Duration = Duration::from_millis(450);
const GEOMETRY_SUPERSEDED_SETTLE_TIMEOUT: Duration = Duration::from_millis(300);
const GEOMETRY_POLL_INTERVAL: Duration = Duration::from_millis(20);
const ACTIVATION_RECOVERY_TIMEOUT: Duration = Duration::from_millis(600);
const RECOVERY_REQUEST_UNCONFIRMED: &str = "主窗口恢复请求未在时限内确认完成，无法确认最终窗口几何";
const GEOMETRY_GRANT_MARKER: u64 = 1 << 63;
const GEOMETRY_EPOCH_MASK: u64 = 0x7fff_ffff;
const GEOMETRY_SERIAL_MASK: u64 = 0xffff_ffff;
const USER_WINDOW_GESTURE_DENIED_CAPACITY: usize = 32;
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
    /// Remembered readback token: `None` for trusted programmatic geometry,
    /// `Some(grant)` for an event explicitly accepted by validation, or a raw
    /// epoch for legacy stale/pre-queued test samples. Delayed save, flush
    /// and stop revalidate the token so superseded frames never reach disk.
    Frame {
        frame: WindowFrameState,
        event_token: Option<u64>,
    },
    /// Removes queued untrusted/legacy samples when a production sample is
    /// rejected; already accepted granted frames (for example queued C) are
    /// preserved.
    DiscardUntrusted,
    /// Test-only synchronization point that waits until prior messages were
    /// processed without forcing a debounced save.
    #[cfg(test)]
    Sync(mpsc::SyncSender<()>),
    Flush(mpsc::SyncSender<()>),
    Stop,
}

fn geometry_grant_token(epoch: u64, serial: u64) -> u64 {
    GEOMETRY_GRANT_MARKER | ((epoch & GEOMETRY_EPOCH_MASK) << 32) | (serial & GEOMETRY_SERIAL_MASK)
}

fn geometry_grant_epoch(token: u64) -> u64 {
    (token >> 32) & GEOMETRY_EPOCH_MASK
}

/// Windows and Linux keep their existing key-state source in this macOS-only
/// round. macOS production uses native main-window drag/resize events instead
/// (see `macos_geometry_gesture`); unit tests exercise that same tracker on
/// every platform through the production validation entry.
#[cfg(all(not(test), target_os = "windows"))]
fn platform_user_geometry_gesture_active() -> bool {
    #[link(name = "user32")]
    extern "system" {
        fn GetAsyncKeyState(vk: i32) -> i16;
    }
    // VK_LBUTTON = 0x01, VK_RBUTTON = 0x02; high bit means pressed.
    unsafe {
        let left = GetAsyncKeyState(0x01) as u16;
        let right = GetAsyncKeyState(0x02) as u16;
        (left | right) & 0x8000 != 0
    }
}

#[cfg(all(not(test), target_os = "linux"))]
fn platform_user_geometry_gesture_active() -> bool {
    use std::ffi::{c_char, c_int, c_uint, c_ulong, c_void};
    #[link(name = "X11")]
    extern "C" {
        fn XOpenDisplay(name: *const c_char) -> *mut c_void;
        fn XDefaultRootWindow(display: *mut c_void) -> c_ulong;
        fn XQueryPointer(
            display: *mut c_void,
            window: c_ulong,
            root_return: *mut c_ulong,
            child_return: *mut c_ulong,
            root_x: *mut c_int,
            root_y: *mut c_int,
            win_x: *mut c_int,
            win_y: *mut c_int,
            mask_return: *mut c_uint,
        ) -> c_int;
        fn XCloseDisplay(display: *mut c_void) -> c_int;
    }
    // Button1Mask=1<<8, Button2Mask=1<<9, Button3Mask=1<<10.
    unsafe {
        let display = XOpenDisplay(std::ptr::null());
        if display.is_null() {
            return false;
        }
        let root = XDefaultRootWindow(display);
        let (mut root_return, mut child, mut rx, mut ry, mut wx, mut wy, mut mask) =
            (0, 0, 0, 0, 0, 0, 0);
        let pointer_ok = XQueryPointer(
            display,
            root,
            &mut root_return,
            &mut child,
            &mut rx,
            &mut ry,
            &mut wx,
            &mut wy,
            &mut mask,
        ) != 0;
        XCloseDisplay(display);
        pointer_ok && mask & ((1 << 8) | (1 << 9) | (1 << 10)) != 0
    }
}

#[cfg(all(
    not(test),
    not(any(target_os = "macos", target_os = "windows", target_os = "linux"))
))]
fn platform_user_geometry_gesture_active() -> bool {
    false
}

type GeometryNotifier = Arc<dyn Fn(&SettingsStore) + Send + Sync>;

fn save_geometry_frame(
    settings: &Arc<SettingsStore>,
    notifier: &Arc<Mutex<Option<GeometryNotifier>>>,
    frame: WindowFrameState,
) {
    let before_error = settings.last_error();
    settings.set_frame(Some(frame));
    let after_error = settings.last_error();
    if before_error != after_error {
        let callback = notifier
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .clone();
        if let Some(callback) = callback {
            callback(settings);
        }
    }
}

/// Debounces position/size writes off the UI thread. Every write still goes
/// through `SettingsStore`'s atomic temp-file rename, and Flush/Stop make
/// hide/quit deterministic. Background write failures and recoveries notify
/// the frontend through the same settings-changed event as other settings.
struct GeometrySaver {
    tx: Mutex<mpsc::Sender<GeometryMessage>>,
    join: Mutex<Option<JoinHandle<()>>>,
    notifier: Arc<Mutex<Option<GeometryNotifier>>>,
}

impl GeometrySaver {
    fn new(settings: Arc<SettingsStore>, event_epoch: Arc<AtomicU64>) -> Self {
        let (tx, rx) = mpsc::channel::<GeometryMessage>();
        let notifier: Arc<Mutex<Option<GeometryNotifier>>> = Arc::new(Mutex::new(None));
        let thread_notifier = Arc::clone(&notifier);
        let thread_epoch = Arc::clone(&event_epoch);
        let join = thread::Builder::new()
            .name("desktodo-geometry".into())
            .spawn(move || {
                let token_is_valid = |token: u64| {
                    let current = thread_epoch.load(Ordering::SeqCst);
                    if token & GEOMETRY_GRANT_MARKER != 0 {
                        geometry_grant_epoch(token) == (current & GEOMETRY_EPOCH_MASK)
                    } else {
                        token == current
                    }
                };
                let frame_is_valid = |event_token: Option<u64>| match event_token {
                    None => true,
                    Some(token) => token_is_valid(token),
                };
                let mut pending: Vec<(WindowFrameState, Option<u64>)> = Vec::new();
                let mut deadline: Option<Instant> = None;
                let save_pending = |pending: &mut Vec<(WindowFrameState, Option<u64>)>| {
                    // The latest still-valid queued readback wins; rejected or
                    // superseded samples are skipped without discarding an
                    // older accepted frame queued before them.
                    while let Some((frame, event_token)) = pending.pop() {
                        if frame_is_valid(event_token) {
                            save_geometry_frame(&settings, &thread_notifier, frame);
                            break;
                        }
                    }
                    pending.clear();
                };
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
                            save_pending(&mut pending);
                            deadline = None;
                        }
                        Some(GeometryMessage::Frame { frame, event_token }) => {
                            if frame_is_valid(event_token) {
                                pending.push((frame, event_token));
                                while pending.len() > 32 {
                                    pending.remove(0);
                                }
                                deadline = Some(Instant::now() + GEOMETRY_DEBOUNCE);
                            }
                        }
                        Some(GeometryMessage::DiscardUntrusted) => {
                            pending.retain(|(_, token)| {
                                !matches!(token, Some(token) if token & GEOMETRY_GRANT_MARKER == 0)
                            });
                            if pending.is_empty() {
                                deadline = None;
                            }
                        }
                        #[cfg(test)]
                        Some(GeometryMessage::Sync(ack)) => {
                            let _ = ack.send(());
                        }
                        Some(GeometryMessage::Flush(ack)) => {
                            save_pending(&mut pending);
                            deadline = None;
                            let _ = ack.send(());
                        }
                        Some(GeometryMessage::Stop) => {
                            save_pending(&mut pending);
                            break;
                        }
                    }
                }
            })
            .expect("spawn geometry saver thread");
        Self {
            tx: Mutex::new(tx),
            join: Mutex::new(Some(join)),
            notifier,
        }
    }

    fn set_notifier(&self, notifier: GeometryNotifier) {
        *self
            .notifier
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner()) = Some(notifier);
    }

    fn queue(&self, frame: WindowFrameState) {
        let tx = self
            .tx
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let _ = tx.send(GeometryMessage::Frame {
            frame,
            event_token: None,
        });
    }

    fn queue_event(&self, frame: WindowFrameState, event_token: u64) {
        let tx = self
            .tx
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let _ = tx.send(GeometryMessage::Frame {
            frame,
            event_token: Some(event_token),
        });
    }

    fn discard_untrusted_event_frames(&self) {
        let tx = self
            .tx
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let _ = tx.send(GeometryMessage::DiscardUntrusted);
    }

    #[cfg(test)]
    fn sync_pending(&self) {
        let (ack_tx, ack_rx) = mpsc::sync_channel(1);
        {
            let tx = self
                .tx
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            if tx.send(GeometryMessage::Sync(ack_tx)).is_err() {
                return;
            }
        }
        let _ = ack_rx.recv_timeout(Duration::from_secs(2));
    }

    #[cfg(test)]
    fn flush_frame(&self, frame: WindowFrameState) {
        self.queue(frame);
        self.flush();
    }

    fn flush_event_frame(&self, frame: WindowFrameState, event_epoch: u64) {
        self.queue_event(frame, event_epoch);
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

#[cfg(test)]
pub(crate) const TEST_MAIN_WINDOW_NUMBER: isize = 42;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum UserWindowGestureKind {
    Move,
    Resize,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum UserWindowGestureMatch {
    None,
    Active,
    Completed,
    Conflict,
}

impl UserWindowGestureMatch {
    fn is_authorized(self) -> bool {
        matches!(self, Self::Active | Self::Completed)
    }

    fn is_conflict(self) -> bool {
        self == Self::Conflict
    }
}

/// How a main-window frame notification was attributed by the macOS layer.
/// The AppKit adapter checks both the event and the frame's relationship to
/// the pointer. A window notification alone does not provide that evidence.
#[cfg(any(test, target_os = "macos"))]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum UserWindowGestureFrameSource {
    UserDragInput,
    ProgrammaticWindowUpdate,
}

/// The native hook that ended an active gesture. Each hook can only end the
/// corresponding operation; none of them grants a final frame from the
/// geometry snapshot read at release time.
#[cfg(any(test, target_os = "macos"))]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum UserWindowGestureEndSource {
    MouseRelease,
    LiveResizeEnd,
    ReleaseFallback,
}

/// Native-input evidence for one drag or resize of the main window. Only
/// frames attributed to the actual drag/resize input of this window become
/// gesture evidence. Releasing the mouse, ending live resize, or the fallback
/// release check closes the gesture but never promotes the snapshot read at
/// that instant into a final frame. The completed phase keeps at most one
/// final frame already observed during this gesture so a Moved/Resized event
/// delivered after mouse-up can still save it; that authorization is consumed
/// once. Cancellation, replacement, a new native request, or recovery also
/// records residual frames as denied so they cannot later pass as novel strict
/// events.
#[cfg(any(test, target_os = "macos"))]
#[derive(Default)]
struct UserWindowGestureTracker {
    main_window_number: Option<isize>,
    active: Option<ActiveUserWindowGesture>,
    completed: Option<CompletedUserWindowGesture>,
    denied_frames: Vec<(PixelRect, f64)>,
}

#[cfg(any(test, target_os = "macos"))]
struct ActiveUserWindowGesture {
    kind: UserWindowGestureKind,
    latest_verified_frame: Option<(PixelRect, f64)>,
    last_authorized_frame: Option<(PixelRect, f64)>,
}

#[cfg(any(test, target_os = "macos"))]
struct CompletedUserWindowGesture {
    final_frame: (PixelRect, f64),
}

#[cfg(any(test, target_os = "macos"))]
impl UserWindowGestureTracker {
    #[cfg(test)]
    fn configured_for(window_number: isize) -> Self {
        Self {
            main_window_number: Some(window_number),
            ..Self::default()
        }
    }

    fn deny_frame(&mut self, sample: (PixelRect, f64)) {
        if self
            .denied_frames
            .iter()
            .any(|denied| observations_equal(*denied, sample))
        {
            return;
        }
        self.denied_frames.push(sample);
        while self.denied_frames.len() > USER_WINDOW_GESTURE_DENIED_CAPACITY {
            self.denied_frames.remove(0);
        }
    }

    fn deny_active_and_completed(&mut self) {
        if let Some(active) = self.active.take() {
            if let Some(frame) = active.latest_verified_frame {
                self.deny_frame(frame);
            }
            if let Some(frame) = active.last_authorized_frame {
                self.deny_frame(frame);
            }
        }
        if let Some(completed) = self.completed.take() {
            self.deny_frame(completed.final_frame);
        }
    }

    fn begin(&mut self, window_number: isize, kind: UserWindowGestureKind) {
        if self.main_window_number != Some(window_number) {
            return;
        }
        self.deny_active_and_completed();
        self.active = Some(ActiveUserWindowGesture {
            kind,
            latest_verified_frame: None,
            last_authorized_frame: None,
        });
    }

    fn has_active_for(&self, window_number: isize) -> bool {
        self.main_window_number == Some(window_number) && self.active.is_some()
    }

    fn has_active(&self) -> bool {
        self.active.is_some()
    }

    fn note_frame(
        &mut self,
        window_number: isize,
        sample: (PixelRect, f64),
        source: UserWindowGestureFrameSource,
    ) {
        if self.main_window_number != Some(window_number) {
            return;
        }
        match source {
            UserWindowGestureFrameSource::UserDragInput => {
                if let Some(active) = &mut self.active {
                    active.latest_verified_frame = Some(sample);
                }
            }
            UserWindowGestureFrameSource::ProgrammaticWindowUpdate => {
                // Programmatic updates never refresh the gesture frame. During
                // an active or completed gesture, remember a differing sample
                // as denied so its readback cannot later become authorized.
                if self.active.is_some() || self.completed.is_some() {
                    let matches_active = self
                        .active
                        .as_ref()
                        .and_then(|active| active.latest_verified_frame)
                        .is_some_and(|frame| observations_equal(frame, sample));
                    let matches_completed = self
                        .completed
                        .as_ref()
                        .is_some_and(|completed| observations_equal(completed.final_frame, sample));
                    if !matches_active && !matches_completed {
                        self.deny_frame(sample);
                    }
                }
            }
        }
    }

    fn finish(
        &mut self,
        active: ActiveUserWindowGesture,
        release_sample: Option<(PixelRect, f64)>,
    ) {
        // The snapshot read when the gesture ends is never a final frame of
        // its own. A differing release snapshot is recorded as denied so a
        // later readback of that stale mix cannot pass as a novel strict event.
        if let Some(release_sample) = release_sample {
            let matches_verified = active
                .latest_verified_frame
                .is_some_and(|frame| observations_equal(frame, release_sample));
            if !matches_verified {
                self.deny_frame(release_sample);
            }
        }
        match active.latest_verified_frame {
            Some(final_frame)
                if active
                    .last_authorized_frame
                    .is_some_and(|last| observations_equal(last, final_frame)) =>
            {
                // The final frame already observed during this gesture was
                // accepted while active, so no post-release authorization
                // should remain.
                self.deny_frame(final_frame);
                self.completed = None;
            }
            Some(final_frame) => {
                self.completed = Some(CompletedUserWindowGesture { final_frame });
            }
            None => {
                // No frame was attributed to real drag/resize input during
                // this gesture, so there is no final frame to authorize.
                self.completed = None;
            }
        }
    }

    fn complete(
        &mut self,
        window_number: isize,
        source: UserWindowGestureEndSource,
        release_sample: Option<(PixelRect, f64)>,
    ) {
        if self.main_window_number != Some(window_number) {
            return;
        }
        let Some(active) = self.active.as_ref() else {
            return;
        };
        if source == UserWindowGestureEndSource::LiveResizeEnd
            && active.kind != UserWindowGestureKind::Resize
        {
            return;
        }
        if source == UserWindowGestureEndSource::ReleaseFallback
            && active.kind == UserWindowGestureKind::Move
            && !release_sample
                .zip(active.latest_verified_frame)
                .is_some_and(|(readback, verified)| observations_equal(readback, verified))
        {
            // A queued Tauri move event can read the final frame before its
            // native notification arrives. Keep this press active until that
            // notification can verify the frame. An unmatched readback is
            // still a conflict, including during a synchronous save.
            return;
        }
        let active = self
            .active
            .take()
            .expect("active gesture was checked immediately above");
        self.finish(active, release_sample);
    }

    fn cancel(&mut self, window_number: isize) {
        if self.main_window_number != Some(window_number) {
            return;
        }
        self.deny_active_and_completed();
    }

    fn clear_authorization(&mut self) {
        self.deny_active_and_completed();
    }

    fn match_sample(&self, sample: (PixelRect, f64)) -> UserWindowGestureMatch {
        if let Some(active) = &self.active {
            let matches_latest = active
                .latest_verified_frame
                .is_some_and(|latest| observations_equal(latest, sample));
            return if matches_latest {
                UserWindowGestureMatch::Active
            } else {
                UserWindowGestureMatch::Conflict
            };
        }
        if let Some(completed) = &self.completed {
            return if observations_equal(completed.final_frame, sample) {
                UserWindowGestureMatch::Completed
            } else {
                UserWindowGestureMatch::Conflict
            };
        }
        if self
            .denied_frames
            .iter()
            .any(|denied| observations_equal(*denied, sample))
        {
            return UserWindowGestureMatch::Conflict;
        }
        UserWindowGestureMatch::None
    }

    fn mark_authorized(&mut self, sample: (PixelRect, f64)) {
        if let Some(active) = &mut self.active {
            if active
                .latest_verified_frame
                .is_some_and(|latest| observations_equal(latest, sample))
            {
                active.last_authorized_frame = Some(sample);
            }
            return;
        }
        if self
            .completed
            .as_ref()
            .is_some_and(|completed| observations_equal(completed.final_frame, sample))
        {
            self.completed = None;
            self.deny_frame(sample);
        }
    }
}

pub struct DesktopState {
    pub settings: Arc<SettingsStore>,
    tray_available: AtomicBool,
    geometry_ready: AtomicBool,
    quitting: Arc<AtomicBool>,
    tray: Mutex<Option<TrayIcon<Wry>>>,
    tray_pin_item: Mutex<Option<CheckMenuItem<Wry>>>,
    geometry: GeometrySaver,
    geometry_event_epoch: Arc<AtomicU64>,
    geometry_event_serial: AtomicU64,
    #[cfg(any(test, target_os = "macos"))]
    user_window_gesture: Mutex<UserWindowGestureTracker>,
    geometry_operation: Mutex<()>,
    geometry_gate: Mutex<()>,
    geometry_generation: AtomicU64,
    geometry_active_tasks: AtomicU64,
    native_geometry_requests: Mutex<NativeGeometryRequestTracker>,
    activation_recovery_active: AtomicBool,
    geometry_event: (Mutex<u64>, Condvar),
    last_monitor_signature: Mutex<Option<Vec<MonitorSignature>>>,
    _instance_guard: Mutex<Option<InstanceGuard>>,
}

impl DesktopState {
    pub fn new(
        settings_path: Option<PathBuf>,
        preview_scope: Option<PathBuf>,
        guard: Option<InstanceGuard>,
    ) -> Arc<Self> {
        let settings = Arc::new(SettingsStore::load_scoped(settings_path, preview_scope));
        let geometry_event_epoch = Arc::new(AtomicU64::new(0));
        let geometry = GeometrySaver::new(Arc::clone(&settings), Arc::clone(&geometry_event_epoch));
        // Share the exit flag with the single-instance guard so a confirmed
        // activation can never be acknowledged after exit has been requested.
        let quitting = guard
            .as_ref()
            .map(InstanceGuard::stop_signal)
            .unwrap_or_else(|| Arc::new(AtomicBool::new(false)));
        Arc::new(Self {
            settings,
            tray_available: AtomicBool::new(false),
            geometry_ready: AtomicBool::new(false),
            quitting,
            tray: Mutex::new(None),
            tray_pin_item: Mutex::new(None),
            geometry,
            geometry_event_epoch,
            geometry_event_serial: AtomicU64::new(0),
            #[cfg(any(test, target_os = "macos"))]
            user_window_gesture: Mutex::new({
                #[cfg(test)]
                {
                    UserWindowGestureTracker::configured_for(TEST_MAIN_WINDOW_NUMBER)
                }
                #[cfg(not(test))]
                {
                    UserWindowGestureTracker::default()
                }
            }),
            geometry_operation: Mutex::new(()),
            geometry_gate: Mutex::new(()),
            geometry_generation: AtomicU64::new(0),
            geometry_active_tasks: AtomicU64::new(0),
            native_geometry_requests: Mutex::new(NativeGeometryRequestTracker::default()),
            activation_recovery_active: AtomicBool::new(false),
            geometry_event: (Mutex::new(0), Condvar::new()),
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

    fn notify_geometry_event(&self) {
        let (lock, condvar) = &self.geometry_event;
        let mut generation = lock.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
        *generation = generation.wrapping_add(1);
        condvar.notify_all();
    }

    fn begin_quit(&self) -> bool {
        let guard = self
            ._instance_guard
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        match guard.as_ref() {
            Some(guard) => guard.begin_exit(),
            None => !self.quitting.swap(true, Ordering::SeqCst),
        }
    }

    fn release_instance_guard(&self) {
        let guard = self
            ._instance_guard
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .take();
        drop(guard);
    }

    #[cfg(test)]
    pub(crate) fn queue_geometry_frame_and_flush(&self, frame: WindowFrameState) {
        self.note_accepted_geometry_frame(&frame);
        self.geometry.queue(frame);
        self.geometry.flush();
    }

    #[cfg(any(test, target_os = "macos"))]
    pub(crate) fn set_user_window_gesture_window_number(&self, window_number: isize) {
        self.user_window_gesture
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .main_window_number = Some(window_number);
    }

    #[cfg(any(test, target_os = "macos"))]
    pub(crate) fn begin_user_window_gesture(
        &self,
        window_number: isize,
        kind: UserWindowGestureKind,
    ) {
        self.user_window_gesture
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .begin(window_number, kind);
    }

    #[cfg(any(test, target_os = "macos"))]
    pub(crate) fn has_active_user_window_gesture_for(&self, window_number: isize) -> bool {
        self.user_window_gesture
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .has_active_for(window_number)
    }

    #[cfg(any(test, target_os = "macos"))]
    pub(crate) fn has_active_user_window_gesture(&self) -> bool {
        self.user_window_gesture
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .has_active()
    }

    #[cfg(any(test, target_os = "macos"))]
    pub(crate) fn note_user_window_gesture_frame(
        &self,
        window_number: isize,
        sample: (PixelRect, f64),
        source: UserWindowGestureFrameSource,
    ) {
        self.user_window_gesture
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .note_frame(window_number, sample, source);
    }

    #[cfg(any(test, target_os = "macos"))]
    fn complete_user_window_gesture_from(
        &self,
        window_number: isize,
        source: UserWindowGestureEndSource,
        release_sample: Option<(PixelRect, f64)>,
    ) {
        self.user_window_gesture
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .complete(window_number, source, release_sample);
    }

    #[cfg(any(test, target_os = "macos"))]
    pub(crate) fn complete_user_window_gesture(
        &self,
        window_number: isize,
        release_sample: Option<(PixelRect, f64)>,
    ) {
        self.complete_user_window_gesture_from(
            window_number,
            UserWindowGestureEndSource::MouseRelease,
            release_sample,
        );
    }

    #[cfg(any(test, target_os = "macos"))]
    pub(crate) fn complete_user_window_resize_gesture(
        &self,
        window_number: isize,
        release_sample: Option<(PixelRect, f64)>,
    ) {
        self.complete_user_window_gesture_from(
            window_number,
            UserWindowGestureEndSource::LiveResizeEnd,
            release_sample,
        );
    }

    #[cfg(any(test, target_os = "macos"))]
    pub(crate) fn complete_user_window_gesture_fallback(
        &self,
        window_number: isize,
        release_sample: Option<(PixelRect, f64)>,
    ) {
        self.complete_user_window_gesture_from(
            window_number,
            UserWindowGestureEndSource::ReleaseFallback,
            release_sample,
        );
    }

    #[cfg(any(test, target_os = "macos"))]
    pub(crate) fn cancel_user_window_gesture(&self, window_number: isize) {
        self.user_window_gesture
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .cancel(window_number);
    }

    /// Clear any gesture-derived authorization left by the previous operation
    /// when a new native request or recovery begins. Residual frames stay
    /// denied so they cannot be re-admitted as novel strict events.
    fn clear_user_window_gesture_authorization(&self) {
        #[cfg(any(test, target_os = "macos"))]
        {
            self.user_window_gesture
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner())
                .clear_authorization();
        }
    }

    fn next_geometry_event_token(&self, epoch: u64) -> u64 {
        let serial = self
            .geometry_event_serial
            .fetch_add(1, Ordering::SeqCst)
            .wrapping_add(1)
            & GEOMETRY_SERIAL_MASK;
        geometry_grant_token(epoch, serial.max(1))
    }

    fn note_accepted_geometry_sample(&self, sample: (PixelRect, f64)) {
        self.native_geometry_requests
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .accepted_geometry = Some(sample);
    }

    fn note_accepted_geometry_frame(&self, frame: &WindowFrameState) {
        self.note_accepted_geometry_sample((
            PixelRect {
                x: frame.x,
                y: frame.y,
                width: frame.width,
                height: frame.height,
            },
            frame.scale_factor,
        ));
    }

    fn wait_geometry_event(&self, timeout: Duration) {
        let (lock, condvar) = &self.geometry_event;
        let generation = lock.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
        let _ = condvar.wait_timeout(generation, timeout);
    }

    fn next_geometry_generation(&self) -> u64 {
        self.geometry_generation.fetch_add(1, Ordering::SeqCst) + 1
    }

    fn is_current_geometry_generation(&self, generation: u64) -> bool {
        self.geometry_generation.load(Ordering::SeqCst) == generation
    }

    fn register_native_geometry_request(
        &self,
        desired: &PixelRect,
        apply: &GeometryApplyResult,
    ) -> Option<u64> {
        if !apply.expects_any() {
            return None;
        }
        // A new native geometry request starts a new operation; discard any
        // final-frame authorization left by an earlier user gesture.
        self.clear_user_window_gesture_authorization();
        let mut tracker = self
            .native_geometry_requests
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        tracker.next_id = tracker.next_id.wrapping_add(1);
        if tracker.next_id == 0 {
            tracker.next_id = 1;
        }
        let id = tracker.next_id;
        tracker.pending.push(PendingNativeGeometryRequest {
            id,
            desired: *desired,
            apply: apply.clone(),
        });
        drop(tracker);
        // Starting a native geometry operation invalidates any event readback
        // queued before it; its owner persists only a confirmed outcome.
        self.invalidate_geometry_event_frames();
        Some(id)
    }

    /// Marks exactly one submitted native request complete when the actual
    /// readback matches its expected axes. A newer request B never clears an
    /// older request A merely because A's id is smaller or B was confirmed;
    /// A stays pending until its own readback, reliable cancellation, or a
    /// later request's native ordering proves it ended.
    fn resolve_native_geometry_requests(&self, sample: Option<(PixelRect, f64)>) -> bool {
        let Some(sample) = sample else {
            return false;
        };
        if !valid_geometry_sample(&sample.0, sample.1) {
            return false;
        }
        let mut tracker = self
            .native_geometry_requests
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        // One readback observation can prove completion of at most one native
        // request that was already pending when it was consumed. Repeated
        // polling or a duplicate window event reading the exact same frame
        // must not become independent evidence for an older same-target or
        // overlapping request. A later request submitted after this
        // observation is still allowed to use the already-current frame.
        // Completion evidence for a native position/size request depends on
        // the observed position and size only. A DPI-only update of the same
        // frame is not a second independent window change for an older
        // overlapping request.
        let same_observation = tracker
            .consumed_observation
            .is_some_and(|(rect, _)| geometry_axes_equal(rect, sample.0));
        let minimum_id = if same_observation {
            tracker
                .consumed_observation
                .map_or(0, |(_, completed_id)| completed_id)
        } else {
            tracker.consumed_observation = None;
            0
        };
        let Some(completed_id) = tracker
            .pending
            .iter()
            .filter(|request| {
                request.id > minimum_id
                    && sample_matches_expected_axes(&request.desired, &request.apply, sample)
            })
            .map(|request| request.id)
            .max()
        else {
            return false;
        };
        let Some(index) = tracker
            .pending
            .iter()
            .position(|request| request.id == completed_id)
        else {
            return false;
        };
        let completed = tracker.pending.remove(index);
        tracker.consumed_observation = Some((sample.0, completed_id));
        // Remember this completed request's target/readback/axes to suppress
        // duplicate event deliveries and partial late effects from its native
        // operation even after the request leaves the pending list. The
        // short-lived duplicate sample list and queued-frame grants are
        // cleared per validation rules, while completed_fences stay active
        // to reject late old axes/DPI; only a source-verified user window
        // event may revisit historical geometry.
        tracker.stale_samples.push(StaleGeometrySample {
            rect: completed.desired,
            scale: None,
        });
        tracker.stale_samples.push(StaleGeometrySample {
            rect: sample.0,
            scale: Some(sample.1),
        });
        while tracker.stale_samples.len() > 32 {
            tracker.stale_samples.remove(0);
        }
        tracker.completed_fences.push(CompletedGeometryFence {
            target: completed.desired,
            expected_position: completed.apply.expects_position(),
            expected_size: completed.apply.expects_size(),
            observed: sample,
        });
        while tracker.completed_fences.len() > 32 {
            tracker.completed_fences.remove(0);
        }
        drop(tracker);
        self.invalidate_geometry_event_frames();
        self.notify_geometry_event();
        true
    }

    fn is_native_geometry_request_pending(&self, id: u64) -> bool {
        self.native_geometry_requests
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .pending
            .iter()
            .any(|request| request.id == id)
    }

    fn has_pending_native_geometry_requests(&self) -> bool {
        !self
            .native_geometry_requests
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .pending
            .is_empty()
    }

    fn current_geometry_event_epoch(&self) -> u64 {
        self.geometry_event_epoch.load(Ordering::SeqCst)
    }

    fn invalidate_geometry_event_frames(&self) {
        self.geometry_event_epoch.fetch_add(1, Ordering::SeqCst);
        self.native_geometry_requests
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .accepted_geometry = None;
    }

    /// Strict validation for native readbacks and hide/quit refresh. On
    /// macOS/test it still honors the main-window native gesture tracker:
    /// nonmatching frames during an active gesture (or while a released final
    /// waits for delivery) are rejected, and a matching released final may be
    /// saved by close/exit refresh once. Windows/Linux keep their previous
    /// strict behavior in this macOS-only round.
    fn validated_event_geometry(
        &self,
        sample: Option<(PixelRect, f64)>,
    ) -> Option<(WindowFrameState, u64)> {
        self.validate_geometry_readback(sample, false)
    }

    /// Production Moved/Resized entry. On macOS only native drag/resize
    /// evidence tied to the main window and matching this exact frame may
    /// revisit historical axes or an identical sample. A main-window gesture
    /// in progress (or a released final still waiting delivery) rejects any
    /// nonmatching late readback outright. Event order, first-hit, coordinates,
    /// and global mouse state never suffice.
    fn validated_window_event_geometry(
        &self,
        sample: Option<(PixelRect, f64)>,
    ) -> Option<(WindowFrameState, u64)> {
        self.validate_geometry_readback(sample, true)
    }

    fn validate_geometry_readback(
        &self,
        sample: Option<(PixelRect, f64)>,
        _from_window_event: bool,
    ) -> Option<(WindowFrameState, u64)> {
        let (rect, scale) = sample.filter(|(rect, scale)| valid_geometry_sample(rect, *scale))?;
        #[cfg(all(not(test), any(target_os = "windows", target_os = "linux")))]
        let gesture = if _from_window_event && platform_user_geometry_gesture_active() {
            UserWindowGestureMatch::Active
        } else {
            UserWindowGestureMatch::None
        };
        #[cfg(not(any(test, target_os = "macos", target_os = "windows", target_os = "linux")))]
        let gesture = UserWindowGestureMatch::None;
        let _gate = self
            .geometry_gate
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let sample = (rect, scale);
        let matched_pending = {
            let tracker = self
                .native_geometry_requests
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            tracker.pending.iter().any(|request| {
                sample_matches_expected_axes(&request.desired, &request.apply, sample)
            })
        };
        if matched_pending {
            self.resolve_native_geometry_requests(Some(sample));
            return None;
        }
        let persisted_baseline = self.settings.get().frame.map(|frame| {
            (
                PixelRect {
                    x: frame.x,
                    y: frame.y,
                    width: frame.width,
                    height: frame.height,
                },
                frame.scale_factor,
            )
        });
        // Keep the gesture match and consumption in the same critical section.
        // A cancellation or a new operation must not leave a cached match that
        // can issue a grant for the new geometry epoch.
        #[cfg(any(test, target_os = "macos"))]
        let mut gesture_tracker = self
            .user_window_gesture
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        #[cfg(any(test, target_os = "macos"))]
        let gesture = gesture_tracker.match_sample(sample);
        let user_gesture = gesture.is_authorized();
        let gesture_conflict = gesture.is_conflict();
        let rejected = {
            let mut tracker = self
                .native_geometry_requests
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            // Latest accepted legal geometry includes an event frame C that
            // is queued but not yet flushed to settings.json.
            let baseline = tracker.accepted_geometry.or(persisted_baseline);
            let baseline_repeat =
                baseline.is_some_and(|baseline| observations_equal(baseline, sample));
            let fence_stale = baseline.is_some_and(|baseline| {
                tracker
                    .completed_fences
                    .iter()
                    .any(|fence| fence.sample_is_stale(sample, baseline))
            }) || (baseline.is_none()
                && tracker
                    .completed_fences
                    .iter()
                    .any(|fence| fence.sample_matches_old_full(sample)));
            let stale_duplicate = tracker
                .stale_samples
                .iter()
                .any(|stale| stale.matches(sample));
            if !tracker.pending.is_empty()
                || self.activation_recovery_active.load(Ordering::SeqCst)
                || gesture_conflict
                || (!user_gesture && (baseline_repeat || fence_stale || stale_duplicate))
            {
                true
            } else {
                // A verified user operation may revisit historical axes or an
                // identical sample, and a novel strict event is also legal.
                // Completed fences remain active for later unverified late
                // old effects; only short duplicate samples are cleared.
                tracker.stale_samples.clear();
                tracker.accepted_geometry = Some(sample);
                false
            }
        };
        if rejected {
            // Do not invalidate the global epoch: a valid accepted frame C
            // queued before this stale sample must survive. Only untrusted
            // queued samples matching the rejected frame are discarded.
            self.geometry.discard_untrusted_event_frames();
            return None;
        }
        #[cfg(any(test, target_os = "macos"))]
        if user_gesture {
            gesture_tracker.mark_authorized(sample);
        }
        let epoch = self.current_geometry_event_epoch();
        let token = self.next_geometry_event_token(epoch);
        Some((frame_for_rect(rect, scale), token))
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

fn valid_geometry_sample(rect: &PixelRect, scale_factor: f64) -> bool {
    rect.x.is_finite()
        && rect.y.is_finite()
        && rect.width.is_finite()
        && rect.height.is_finite()
        && rect.width > 0.0
        && rect.height > 0.0
        && scale_factor.is_finite()
        && (0.25..=8.0).contains(&scale_factor)
}

fn current_rect(window: &WebviewWindow) -> Option<(PixelRect, f64)> {
    let position = window.outer_position().ok()?;
    let size = window.inner_size().ok()?;
    let scale_factor = window.scale_factor().ok()?;
    let rect = PixelRect {
        x: f64::from(position.x),
        y: f64::from(position.y),
        width: f64::from(size.width),
        height: f64::from(size.height),
    };
    valid_geometry_sample(&rect, scale_factor).then_some((rect, scale_factor))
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

#[derive(Clone, Debug, Default)]
struct GeometryApplyResult {
    size_error: Option<String>,
    position_error: Option<String>,
}

impl GeometryApplyResult {
    #[cfg(test)]
    fn from_result(result: Result<(), String>) -> Self {
        match result {
            Ok(()) => Self::default(),
            Err(error) => Self {
                size_error: Some(error),
                position_error: None,
            },
        }
    }

    fn expects_size(&self) -> bool {
        self.size_error.is_none()
    }

    fn expects_position(&self) -> bool {
        self.position_error.is_none()
    }

    fn expects_any(&self) -> bool {
        self.expects_size() || self.expects_position()
    }

    fn combined_error(&self) -> Option<String> {
        let mut errors = Vec::new();
        if let Some(error) = &self.size_error {
            errors.push(error.clone());
        }
        if let Some(error) = &self.position_error {
            errors.push(error.clone());
        }
        (!errors.is_empty()).then(|| errors.join("；"))
    }
}

fn apply_rect_with_parts<S, P>(
    rect: &PixelRect,
    set_size: S,
    set_position: P,
) -> GeometryApplyResult
where
    S: FnOnce(PhysicalSize<u32>) -> Result<(), String>,
    P: FnOnce(PhysicalPosition<i32>) -> Result<(), String>,
{
    let width = rect.width.round().max(1.0) as u32;
    let height = rect.height.round().max(1.0) as u32;
    let x = rect.x.round() as i32;
    let y = rect.y.round() as i32;
    let size_error = set_size(PhysicalSize::new(width, height))
        .err()
        .map(|error| format!("调整窗口大小失败：{error}"));
    let position_error = set_position(PhysicalPosition::new(x, y))
        .err()
        .map(|error| format!("调整窗口位置失败：{error}"));
    GeometryApplyResult {
        size_error,
        position_error,
    }
}

#[cfg(test)]
fn apply_rect_with<S, P>(rect: &PixelRect, set_size: S, set_position: P) -> Result<(), String>
where
    S: FnOnce(PhysicalSize<u32>) -> Result<(), String>,
    P: FnOnce(PhysicalPosition<i32>) -> Result<(), String>,
{
    apply_rect_with_parts(rect, set_size, set_position)
        .combined_error()
        .map_or(Ok(()), Err)
}

fn apply_rect_parts(window: &WebviewWindow, rect: &PixelRect) -> GeometryApplyResult {
    apply_rect_with_parts(
        rect,
        |size| window.set_size(size).map_err(|error| error.to_string()),
        |position| {
            window
                .set_position(position)
                .map_err(|error| error.to_string())
        },
    )
}

fn apply_rect(window: &WebviewWindow, rect: &PixelRect) -> Result<(), String> {
    apply_rect_parts(window, rect)
        .combined_error()
        .map_or(Ok(()), Err)
}

#[derive(Clone, Debug, PartialEq)]
struct GeometryOutcome {
    frame: Option<WindowFrameState>,
    error: Option<String>,
}

fn frame_matches_size(desired: &PixelRect, frame: &WindowFrameState) -> bool {
    let tolerance = 2.0;
    (desired.width.round().max(1.0) - frame.width).abs() <= tolerance
        && (desired.height.round().max(1.0) - frame.height).abs() <= tolerance
}

fn frame_matches_position(desired: &PixelRect, frame: &WindowFrameState) -> bool {
    let tolerance = 2.0;
    (desired.x.round() - frame.x).abs() <= tolerance
        && (desired.y.round() - frame.y).abs() <= tolerance
}

/// The only frame eligible for persistence is the one read back from the real
/// window. A failed or ignored geometry request keeps that actual frame (and
/// therefore never records the unconfirmed target) while surfacing an explicit
/// error for command feedback / logging. Size and position are reported
/// separately so partial success preserves the axis that did take effect.
fn geometry_outcome_with_apply(
    desired: &PixelRect,
    apply: &GeometryApplyResult,
    actual: Option<(PixelRect, f64)>,
) -> GeometryOutcome {
    let frame = actual
        .filter(|(rect, scale)| valid_geometry_sample(rect, *scale))
        .map(|(rect, scale)| frame_for_rect(rect, scale));
    let mut errors = Vec::new();
    if let Some(error) = &apply.size_error {
        errors.push(error.clone());
    }
    if let Some(error) = &apply.position_error {
        errors.push(error.clone());
    }
    match &frame {
        None => errors.push("无法读取窗口实际几何".to_string()),
        Some(frame) => {
            let size_matches = frame_matches_size(desired, frame);
            let position_matches = frame_matches_position(desired, frame);
            if !size_matches && !position_matches {
                if apply.expects_any() {
                    errors.push(format!(
                        "窗口管理器未应用目标窗口几何（当前 {}×{} @ {},{}）",
                        frame.width as i64, frame.height as i64, frame.x as i64, frame.y as i64
                    ));
                }
            } else if !size_matches && apply.expects_size() {
                errors.push(format!(
                    "窗口管理器未应用目标窗口大小（当前 {}×{}）",
                    frame.width as i64, frame.height as i64
                ));
            } else if !position_matches && apply.expects_position() {
                errors.push(format!(
                    "窗口管理器未应用目标窗口位置（当前 @ {},{}）",
                    frame.x as i64, frame.y as i64
                ));
            }
        }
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

#[cfg(test)]
fn geometry_outcome(
    desired: &PixelRect,
    apply: Result<(), String>,
    actual: Option<(PixelRect, f64)>,
) -> GeometryOutcome {
    geometry_outcome_with_apply(desired, &GeometryApplyResult::from_result(apply), actual)
}

fn sample_matches_expected_axes(
    desired: &PixelRect,
    apply: &GeometryApplyResult,
    sample: (PixelRect, f64),
) -> bool {
    let frame = frame_for_rect(sample.0, sample.1);
    (!apply.expects_size() || frame_matches_size(desired, &frame))
        && (!apply.expects_position() || frame_matches_position(desired, &frame))
}

/// Non-blocking confirmation state machine. Each `poll` performs at most one
/// bounded readback and returns either a suggested wait for the background
/// worker or the final outcome; it never sleeps, waits on a condition variable
/// or blocks the UI event loop itself.
enum GeometryPoll {
    Pending(Duration),
    Ready(GeometryOutcome),
}

struct GeometryConfirmation {
    desired: PixelRect,
    apply: GeometryApplyResult,
    deadline: Instant,
    poll_interval: Duration,
}

impl GeometryConfirmation {
    fn new(
        desired: &PixelRect,
        apply: GeometryApplyResult,
        deadline: Instant,
        poll_interval: Duration,
    ) -> Self {
        Self {
            desired: *desired,
            apply,
            deadline,
            poll_interval,
        }
    }

    fn poll<R>(&mut self, now: Instant, read_actual: &mut R) -> GeometryPoll
    where
        R: FnMut() -> Option<(PixelRect, f64)>,
    {
        let sample = read_actual().filter(|(rect, scale)| valid_geometry_sample(rect, *scale));
        if let Some(sample) = sample {
            if sample_matches_expected_axes(&self.desired, &self.apply, sample) {
                return GeometryPoll::Ready(geometry_outcome_with_apply(
                    &self.desired,
                    &self.apply,
                    Some(sample),
                ));
            }
        }
        if !self.apply.expects_any() || now >= self.deadline {
            return GeometryPoll::Ready(geometry_outcome_with_apply(
                &self.desired,
                &self.apply,
                sample,
            ));
        }
        GeometryPoll::Pending(
            self.poll_interval
                .min(self.deadline.saturating_duration_since(now)),
        )
    }
}

/// Drives a geometry confirmation to completion using window-event
/// notifications or bounded rechecks. Production code inlines the same loop
/// in `apply_and_confirm_rect_cancellable` so it can also abort when a newer
/// geometry generation supersedes the request; this wrapper keeps the test
/// API used by the confirmation tests.
#[cfg(test)]
fn confirm_geometry_on_worker<R, W>(
    desired: &PixelRect,
    apply: GeometryApplyResult,
    mut read_actual: R,
    mut wait: W,
    deadline: Instant,
    poll_interval: Duration,
) -> GeometryOutcome
where
    R: FnMut() -> Option<(PixelRect, f64)>,
    W: FnMut(Duration),
{
    let mut confirmation = GeometryConfirmation::new(desired, apply, deadline, poll_interval);
    loop {
        match confirmation.poll(Instant::now(), &mut read_actual) {
            GeometryPoll::Ready(outcome) => return outcome,
            GeometryPoll::Pending(duration) => wait(duration),
        }
    }
}

#[cfg(test)]
fn confirm_geometry_with<R, W>(
    desired: &PixelRect,
    apply: GeometryApplyResult,
    read_actual: R,
    wait: W,
    deadline: Instant,
    poll_interval: Duration,
) -> GeometryOutcome
where
    R: FnMut() -> Option<(PixelRect, f64)>,
    W: FnMut(Duration),
{
    confirm_geometry_on_worker(desired, apply, read_actual, wait, deadline, poll_interval)
}

enum ReadbackPoll {
    Pending(Duration),
    Ready(Option<(PixelRect, f64)>),
}

/// Non-blocking state machine for center fallback readback. The worker waits
/// for window events between polls so the main thread never sleeps.
struct ActualReadbackConfirmation {
    deadline: Instant,
    poll_interval: Duration,
    settle_until: Option<Instant>,
}

impl ActualReadbackConfirmation {
    fn new(deadline: Instant, poll_interval: Duration, settle_first: bool) -> Self {
        let settle_until = settle_first.then(|| (Instant::now() + poll_interval).min(deadline));
        Self {
            deadline,
            poll_interval,
            settle_until,
        }
    }

    fn poll<R>(&mut self, now: Instant, read_actual: &mut R) -> ReadbackPoll
    where
        R: FnMut() -> Option<(PixelRect, f64)>,
    {
        if let Some(until) = self.settle_until {
            if now < until {
                let remaining = self.deadline.saturating_duration_since(now);
                if !remaining.is_zero() {
                    return ReadbackPoll::Pending((until - now).min(remaining));
                }
            }
            self.settle_until = None;
        }
        if let Some(sample) =
            read_actual().filter(|(rect, scale)| valid_geometry_sample(rect, *scale))
        {
            return ReadbackPoll::Ready(Some(sample));
        }
        if now >= self.deadline {
            return ReadbackPoll::Ready(None);
        }
        ReadbackPoll::Pending(
            self.poll_interval
                .min(self.deadline.saturating_duration_since(now)),
        )
    }
}

fn lock_geometry_operation(state: &Arc<DesktopState>) -> std::sync::MutexGuard<'_, ()> {
    state
        .geometry_operation
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
}

/// Very short critical section serializing geometry generation changes with
/// (a) the check before submitting a native window operation, (b) adopting
/// confirmed actual geometry after activation, and (c) queueing a readback
/// frame into the settings saver. Never held while waiting for OS geometry
/// events or while flushing settings to disk.
fn lock_geometry_gate(state: &Arc<DesktopState>) -> std::sync::MutexGuard<'_, ()> {
    state
        .geometry_gate
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
}

#[derive(Clone, Debug)]
struct PendingNativeGeometryRequest {
    id: u64,
    desired: PixelRect,
    apply: GeometryApplyResult,
}

fn geometry_axes_equal(left: PixelRect, right: PixelRect) -> bool {
    (left.x - right.x).abs() <= 0.5
        && (left.y - right.y).abs() <= 0.5
        && (left.width - right.width).abs() <= 0.5
        && (left.height - right.height).abs() <= 0.5
}

fn observations_equal(left: (PixelRect, f64), right: (PixelRect, f64)) -> bool {
    geometry_axes_equal(left.0, right.0) && (left.1 - right.1).abs() <= 1e-9
}

#[derive(Clone, Copy, Debug)]
struct CompletedGeometryFence {
    target: PixelRect,
    expected_position: bool,
    expected_size: bool,
    observed: (PixelRect, f64),
}

impl CompletedGeometryFence {
    fn sample_is_stale(self, sample: (PixelRect, f64), baseline: (PixelRect, f64)) -> bool {
        let sample_frame = frame_for_rect(sample.0, sample.1);
        let base_position = frame_matches_position(&baseline.0, &sample_frame);
        let base_size = frame_matches_size(&baseline.0, &sample_frame);
        let base_rect = base_position && base_size;
        let base_scale = (baseline.1 - sample.1).abs() <= 1e-6;
        // A late old-DPI readback can carry the latest rectangle verbatim.
        if base_rect
            && !base_scale
            && (self.observed.1 - sample.1).abs() <= 1e-6
            && (self.observed.1 - baseline.1).abs() > 1e-6
        {
            return true;
        }
        let old_position =
            self.expected_position && frame_matches_position(&self.target, &sample_frame);
        let old_size = self.expected_size && frame_matches_size(&self.target, &sample_frame);
        if !old_position && !old_size {
            return false;
        }
        if base_rect && base_scale {
            // The whole persisted baseline matches; only a non-baseline old
            // observation (handled above) is stale.
            return false;
        }
        (old_position && base_size) || (old_size && base_position) || (old_position && old_size)
    }

    fn sample_matches_old_full(self, sample: (PixelRect, f64)) -> bool {
        let frame = frame_for_rect(sample.0, sample.1);
        self.expected_position
            && self.expected_size
            && frame_matches_position(&self.target, &frame)
            && frame_matches_size(&self.target, &frame)
    }
}

#[derive(Clone, Copy, Debug)]
struct StaleGeometrySample {
    rect: PixelRect,
    /// `Some` for an observed readback (including old DPI); `None` for a
    /// superseded request target whose late readback may arrive with any DPI.
    scale: Option<f64>,
}

impl StaleGeometrySample {
    fn matches(self, sample: (PixelRect, f64)) -> bool {
        (self.rect.x - sample.0.x).abs() <= 2.0
            && (self.rect.y - sample.0.y).abs() <= 2.0
            && (self.rect.width - sample.0.width).abs() <= 2.0
            && (self.rect.height - sample.0.height).abs() <= 2.0
            && self
                .scale
                .map_or(true, |scale| (scale - sample.1).abs() <= 1e-6)
    }
}

#[derive(Default)]
struct NativeGeometryRequestTracker {
    next_id: u64,
    pending: Vec<PendingNativeGeometryRequest>,
    /// Short-lived duplicate suppression for a request that was just
    /// confirmed: its own target/readback event deliveries remain rejected,
    /// but any newly accepted manual geometry clears this list so revisiting
    /// historical coordinates is saved normally.
    stale_samples: Vec<StaleGeometrySample>,
    /// Completed native operations whose late partial axis/DPI effects stay
    /// fenced against the latest accepted legal geometry even after a normal
    /// manual move is accepted. Only a production window event carrying
    /// verified user-gesture source evidence may revisit a historical axis or
    /// identical sample.
    completed_fences: Vec<CompletedGeometryFence>,
    /// Observation already consumed as completion evidence. Only observed
    /// position/size identify the frame; DPI-only updates are kept separate.
    /// While the same axes keep being read, only requests submitted after that
    /// evidence (larger id) may use it; older overlapping requests cannot.
    consumed_observation: Option<(PixelRect, u64)>,
    /// Latest accepted legal geometry, including a production event frame
    /// queued for debounced save but not yet written to settings.json.
    accepted_geometry: Option<(PixelRect, f64)>,
}

struct GeometryTaskActivity {
    state: Arc<DesktopState>,
}

impl Drop for GeometryTaskActivity {
    fn drop(&mut self) {
        self.state
            .geometry_active_tasks
            .fetch_sub(1, Ordering::SeqCst);
    }
}

/// Registers a geometry worker before it can submit any native operation so
/// activation can tell whether older tasks are queued or in flight.
fn register_geometry_task(state: &Arc<DesktopState>) -> (u64, GeometryTaskActivity) {
    let _gate = lock_geometry_gate(state);
    state.clear_user_window_gesture_authorization();
    let generation = state.next_geometry_generation();
    state.geometry_active_tasks.fetch_add(1, Ordering::SeqCst);
    (
        generation,
        GeometryTaskActivity {
            state: Arc::clone(state),
        },
    )
}

/// Applies a geometry request and confirms its actual readback off the UI
/// thread. The caller must hold `geometry_operation`. The generation check
/// and native submission are atomic with respect to activation adoption via
/// `geometry_gate`. Submitted native requests are tracked until their actual
/// readback matches the expected axes (or a newer confirmed operation covers
/// them). A superseded worker waits on `geometry_operation` only up to the
/// bounded settle window, then exits without persisting; if its request is
/// still unconfirmed the tracker keeps it pending so activation cannot treat
/// lock release or a transiently reachable frame as settlement.
fn apply_and_confirm_geometry_with<F, R>(
    state: &Arc<DesktopState>,
    desired: &PixelRect,
    generation: Option<u64>,
    apply: F,
    read_actual: R,
) -> Option<GeometryOutcome>
where
    F: FnOnce() -> GeometryApplyResult,
    R: FnMut() -> Option<(PixelRect, f64)>,
{
    let apply = {
        let _gate = lock_geometry_gate(state);
        if state.quitting.load(Ordering::SeqCst)
            || generation
                .is_some_and(|generation| !state.is_current_geometry_generation(generation))
        {
            return None;
        }
        state.clear_user_window_gesture_authorization();
        let apply = apply();
        let _ = state.register_native_geometry_request(desired, &apply);
        apply
    };
    let submitted_at = Instant::now();
    let deadline = submitted_at + GEOMETRY_CONFIRM_TIMEOUT;
    let superseded_settle_deadline =
        (submitted_at + GEOMETRY_SUPERSEDED_SETTLE_TIMEOUT).min(deadline);
    let mut confirmation =
        GeometryConfirmation::new(desired, apply, deadline, GEOMETRY_POLL_INTERVAL);
    let mut read_actual = read_actual;
    let mut read_tracked = || {
        let sample = read_actual();
        state.resolve_native_geometry_requests(sample);
        sample
    };
    let mut superseded_invalidated = false;
    loop {
        let now = Instant::now();
        let current = generation
            .map(|generation| state.is_current_geometry_generation(generation))
            .unwrap_or(true)
            && !state.quitting.load(Ordering::SeqCst);
        if !current {
            if !superseded_invalidated {
                state.invalidate_geometry_event_frames();
                superseded_invalidated = true;
            }
            if now >= superseded_settle_deadline {
                return None;
            }
            match confirmation.poll(now, &mut read_tracked) {
                GeometryPoll::Ready(_) => return None,
                GeometryPoll::Pending(duration) => {
                    let remaining = superseded_settle_deadline.saturating_duration_since(now);
                    state.wait_geometry_event(duration.min(remaining));
                }
            }
            continue;
        }
        match confirmation.poll(now, &mut read_tracked) {
            GeometryPoll::Ready(outcome) => return Some(outcome),
            GeometryPoll::Pending(duration) => state.wait_geometry_event(duration),
        }
    }
}

fn apply_and_confirm_rect_cancellable(
    window: &WebviewWindow,
    state: &Arc<DesktopState>,
    desired: &PixelRect,
    generation: Option<u64>,
) -> Option<GeometryOutcome> {
    apply_and_confirm_geometry_with(
        state,
        desired,
        generation,
        || apply_rect_parts(window, desired),
        || current_rect(window),
    )
}

fn queue_geometry_frame_if_current(
    state: &Arc<DesktopState>,
    generation: Option<u64>,
    frame: &WindowFrameState,
) -> bool {
    let _gate = lock_geometry_gate(state);
    if state.quitting.load(Ordering::SeqCst) {
        return false;
    }
    if let Some(generation) = generation {
        if !state.is_current_geometry_generation(generation) {
            return false;
        }
    }
    state.note_accepted_geometry_frame(frame);
    state.geometry.queue(frame.clone());
    true
}

fn persist_geometry_outcome_if_current(
    state: &Arc<DesktopState>,
    generation: Option<u64>,
    outcome: &GeometryOutcome,
) {
    let Some(frame) = outcome.frame.as_ref() else {
        return;
    };
    if queue_geometry_frame_if_current(state, generation, frame) {
        state.geometry.flush();
    }
}

#[cfg(test)]
fn persist_geometry_outcome(state: &Arc<DesktopState>, outcome: &GeometryOutcome) {
    persist_geometry_outcome_if_current(state, None, outcome);
}

/// Runs an older geometry task under `geometry_operation`. The generation
/// check + submission live in `apply_and_confirm_geometry_with`; persistence
/// is guarded by generation under `geometry_gate` so an activation that
/// adopted newer actual geometry is never overwritten by a stale task.
fn run_geometry_task_with<F, R>(
    state: &Arc<DesktopState>,
    desired: &PixelRect,
    generation: u64,
    apply: F,
    read_actual: R,
) -> Result<(), String>
where
    F: FnOnce() -> GeometryApplyResult,
    R: FnMut() -> Option<(PixelRect, f64)>,
{
    let _serial = lock_geometry_operation(state);
    if !state.is_current_geometry_generation(generation) || state.quitting.load(Ordering::SeqCst) {
        return Ok(());
    }
    let Some(outcome) =
        apply_and_confirm_geometry_with(state, desired, Some(generation), apply, read_actual)
    else {
        return Ok(());
    };
    persist_geometry_outcome_if_current(state, Some(generation), &outcome);
    outcome.error.map_or(Ok(()), Err)
}

/// Off-main-thread apply + bounded confirmation + persistence. Never call
/// this from the Tauri/GTK main thread.
fn apply_and_persist_rect_off_main(
    window: &WebviewWindow,
    state: &Arc<DesktopState>,
    desired: &PixelRect,
    generation: u64,
) -> Result<(), String> {
    run_geometry_task_with(
        state,
        desired,
        generation,
        || apply_rect_parts(window, desired),
        || current_rect(window),
    )
}

fn spawn_background_geometry(name: &'static str, job: impl FnOnce() + Send + 'static) {
    if let Err(error) = thread::Builder::new().name(name.into()).spawn(job) {
        eprintln!("无法启动窗口几何后台任务：{error}");
    }
}

fn spawn_apply_and_persist_rect(
    state: &Arc<DesktopState>,
    window: &WebviewWindow,
    desired: PixelRect,
    context: &'static str,
) {
    let (generation, activity) = register_geometry_task(state);
    let state = Arc::clone(state);
    let window = window.clone();
    spawn_background_geometry("desktodo-geometry-confirm", move || {
        let _activity = activity;
        if let Err(error) = apply_and_persist_rect_off_main(&window, &state, &desired, generation) {
            if state.is_current_geometry_generation(generation) {
                eprintln!("{context}：{error}");
            }
        }
    });
}

fn persist_actual_window_frame(
    window: &WebviewWindow,
    state: &Arc<DesktopState>,
) -> Option<WindowFrameState> {
    let (rect, scale) = current_rect(window)?;
    let frame = frame_for_rect(rect, scale);
    // Queueing is non-blocking: the debounced background saver owns the
    // atomic write and will flush on hide/quit.
    state.note_accepted_geometry_frame(&frame);
    state.geometry.queue(frame.clone());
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
    #[cfg(all(target_os = "macos", not(test)))]
    crate::macos_geometry_gesture::complete_released_gesture_if_needed(window, state);
    if let Some((frame, event_token)) = state.validated_window_event_geometry(current_rect(window))
    {
        state.geometry.queue_event(frame, event_token);
    }
}

/// Synchronous close/hide/exit refresh uses the same request-state validation
/// as Moved/Resized events and still revalidates any already queued frame.
fn sync_persist_geometry_sample(state: &Arc<DesktopState>, sample: Option<(PixelRect, f64)>) {
    if let Some((frame, event_token)) = state.validated_event_geometry(sample) {
        state.geometry.flush_event_frame(frame, event_token);
    } else {
        state.geometry.flush();
    }
}

fn persist_window_frame_sync(window: &WebviewWindow, state: &Arc<DesktopState>) {
    // Minimized windows report synthetic off-screen positions on some
    // platforms; keep the last valid saved frame instead.
    if window.is_minimized().unwrap_or(false) {
        return;
    }
    sync_persist_geometry_sample(state, current_rect(window));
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
        || state.activation_recovery_active.load(Ordering::SeqCst)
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
        spawn_apply_and_persist_rect(state, window, refitted, "无法将窗口恢复到可见工作区");
    }
}

/// Creates the main WebView from the declarative window config after the data
/// mode and preview scope have been resolved. `tauri.conf.json` marks the main
/// window `create: false` so Tauri cannot create its default app-local-data
/// WebView directory before read-only preview policy runs.
pub(crate) fn create_main_window(
    app: &tauri::App,
    storage: &WebViewStoragePlan,
) -> Result<WebviewWindow, String> {
    let config = app
        .config()
        .app
        .windows
        .iter()
        .find(|window| window.label == MAIN_WINDOW_LABEL)
        .cloned()
        .ok_or_else(|| "未找到主窗口配置".to_string())?;
    let mut builder = WebviewWindowBuilder::from_config(app.handle(), &config)
        .map_err(|error| format!("无法准备主窗口：{error}"))?;
    match storage {
        WebViewStoragePlan::Default => {}
        WebViewStoragePlan::IncognitoDefault => {
            builder = builder.incognito(true);
        }
        WebViewStoragePlan::Explicit {
            data_directory,
            incognito,
        } => {
            builder = builder.data_directory(data_directory.clone());
            if *incognito {
                builder = builder.incognito(true);
            }
        }
    }
    builder
        .build()
        .map_err(|error| format!("创建主窗口失败：{error}"))
}

/// Restores geometry and persisted pin state, installs the application menu
/// and tray, then shows the main window. Called once from Tauri setup after
/// the single-instance claim and journal bootstrap succeed.
pub fn initialize(
    app: &mut tauri::App,
    settings_path: Option<PathBuf>,
    preview_scope: Option<PathBuf>,
    guard: Option<InstanceGuard>,
) -> Result<Arc<DesktopState>, String> {
    let state = DesktopState::new(settings_path, preview_scope, guard);
    app.manage(Arc::clone(&state));
    let window = main_webview(app.handle()).ok_or_else(|| "未找到主窗口".to_string())?;
    #[cfg(target_os = "macos")]
    crate::macos_geometry_gesture::install(&window, &state);
    let target_rect = restore_window(app, &window, &state)?;
    let menu = build_app_menu(app)?;
    app.set_menu(menu).map_err(|error| error.to_string())?;
    build_tray(app, &state);
    let weak_state = Arc::downgrade(&state);
    let notifier_handle = app.handle().clone();
    state.geometry.set_notifier(Arc::new(move |_settings| {
        if let Some(state) = weak_state.upgrade() {
            let view = state.settings_view();
            emit_settings_changed(&notifier_handle, &view);
        }
    }));
    #[cfg(target_os = "macos")]
    {
        let _ = app.show();
    }
    let _ = window.show();
    if current_rect(&window).map_or(true, |(actual, _)| actual != target_rect) {
        spawn_apply_and_persist_rect(
            &state,
            &window,
            target_rect,
            "无法恢复窗口几何，将保留系统实际位置",
        );
    } else {
        persist_actual_window_frame(&window, &state);
    }
    let persisted = state.settings.get();
    if let Err(error) = window.set_always_on_top(persisted.pinned) {
        eprintln!("无法恢复始终置顶状态：{error}");
        let updated = state.settings.update(|settings| settings.pinned = false);
        sync_tray_pin_indicator(&state, updated.pinned);
    }
    let _ = window.set_focus();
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
            spawn_apply_and_persist_rect(state, window, rect, "无法适配窗口几何");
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

fn show_and_confirm_reachable<M, U, B, S, A, V, N>(
    is_minimized: M,
    unminimize: U,
    before_show: B,
    show: S,
    after_show: A,
    is_visible: V,
    is_minimized_after: N,
) -> Result<(), String>
where
    M: FnOnce() -> Result<bool, String>,
    U: FnOnce() -> Result<(), String>,
    B: FnOnce(),
    S: FnOnce() -> Result<(), String>,
    A: FnOnce(),
    V: FnOnce() -> Result<bool, String>,
    N: FnOnce() -> Result<bool, String>,
{
    if is_minimized()? {
        unminimize()?;
    }
    before_show();
    show()?;
    after_show();
    let visible = is_visible()?;
    let minimized = is_minimized_after()?;
    if !visible || minimized {
        return Err(format!(
            "主窗口尚未恢复可见可到达（visible={visible}, minimized={minimized}）"
        ));
    }
    Ok(())
}

/// Activation may finish immediately (on-screen/fast path) or continue on a
/// background worker while it waits for real geometry readback. Keeping the
/// wait off the main thread keeps the UI event loop running on every platform
/// (including GTK/Linux) while the secondary instance remains unanswered.
pub enum ActivationStart {
    Ready(ActivationResult),
    Pending(mpsc::Receiver<ActivationResult>),
}

#[derive(Clone, Debug, PartialEq)]
enum ActivationWait {
    Pending(Duration),
    Ready(std::result::Result<WindowFrameState, String>),
}

/// Pure reachability poll used by the background activation worker and unit
/// tests. Success requires a valid actual readback that overlaps a current
/// monitor work area and a visible, non-minimized window; focus is tracked
/// separately by the caller. It never sleeps or waits on a condition variable.
#[allow(clippy::too_many_arguments)]
fn activation_reachability_poll(
    now: Instant,
    deadline: Instant,
    poll_interval: Duration,
    geometry: Option<(PixelRect, f64)>,
    monitors: &[MonitorArea],
    visible: bool,
    minimized: bool,
    quitting: bool,
    apply_error: Option<&str>,
) -> ActivationWait {
    if quitting {
        return ActivationWait::Ready(Err("主实例正在退出".to_string()));
    }
    let reachable_frame = geometry.and_then(|(rect, scale)| {
        if !valid_geometry_sample(&rect, scale) {
            return None;
        }
        best_monitor_index(rect, monitors).map(|_| frame_for_rect(rect, scale))
    });
    if visible && !minimized {
        if let Some(frame) = reachable_frame {
            return ActivationWait::Ready(Ok(frame));
        }
    }
    if now >= deadline {
        let mut detail = if !visible {
            "窗口不可见".to_string()
        } else if minimized {
            "窗口已最小化".to_string()
        } else if monitors.is_empty() {
            "无法读取当前有效显示器工作区".to_string()
        } else if let Some((rect, scale)) = geometry {
            format!(
                "当前窗口 {}×{} @ {},{}（DPI {}）不在任何有效显示器的可用工作区内",
                rect.width as i64, rect.height as i64, rect.x as i64, rect.y as i64, scale
            )
        } else {
            "无法读取窗口实际几何".to_string()
        };
        if let Some(error) = apply_error.filter(|error| !error.is_empty()) {
            detail.push_str(&format!("；{error}"));
        }
        return ActivationWait::Ready(Err(format!(
            "主窗口未在时限内恢复到有效显示器工作区（{detail}）"
        )));
    }
    ActivationWait::Pending(poll_interval.min(deadline.saturating_duration_since(now)))
}

/// Computes the single recovery target used for one re-show: an off-screen
/// window is centered in the primary work area (or clamped into the monitor
/// hosting it when a monitor is available); an unreadable frame falls back to
/// the default frame on the primary monitor.
fn activation_recovery_target(
    current: Option<(PixelRect, f64)>,
    monitors: &[MonitorArea],
    primary: Option<usize>,
) -> Option<PixelRect> {
    if monitors.is_empty() {
        return None;
    }
    match current {
        Some((rect, scale)) => refit_frame(rect, scale, monitors, primary),
        None => {
            let index = primary.filter(|index| *index < monitors.len()).unwrap_or(0);
            let monitor = monitors[index];
            Some(default_frame(monitor.work_area, monitor.scale_factor))
        }
    }
}

#[derive(Clone, Debug, PartialEq)]
enum PostShowActivation {
    /// The window is already at the reachable pre-show frame; nothing to do.
    Keep,
    /// The platform moved an on-screen window while ordering it back in.
    /// Restore the single reachable pre-show target asynchronously.
    RestoreIntended(PixelRect),
    /// Accept and persist the actual readback (e.g. a stale off-screen
    /// pre-show frame was moved by the OS into a valid work area or the DPI
    /// changed on the same frame).
    PersistActual(WindowFrameState),
    /// The window is not yet reachable; run the bounded recovery worker
    /// toward this single target.
    Recover(PixelRect),
    Fail(String),
}

/// Decides what to do after a show, using only actual readbacks and a
/// pre-show frame that was verified reachable against current monitors. A
/// stale off-screen pre-show frame is never selected as a restore target.
fn decide_post_show_activation(
    after_show: Option<(PixelRect, f64)>,
    intended: Option<(PixelRect, f64)>,
    monitors: &[MonitorArea],
    primary: Option<usize>,
) -> PostShowActivation {
    let intended_sample = intended.filter(|(rect, scale)| {
        valid_geometry_sample(rect, *scale) && best_monitor_index(*rect, monitors).is_some()
    });
    let intended_rect = intended_sample.map(|(rect, _)| rect);
    let reachable_now = after_show.and_then(|(rect, scale)| {
        (valid_geometry_sample(&rect, scale) && best_monitor_index(rect, monitors).is_some())
            .then_some((rect, scale))
    });
    if let Some((rect, scale)) = reachable_now {
        if let Some(intended_rect) = intended_rect {
            let moved = (rect.x - intended_rect.x).abs() > 0.5
                || (rect.y - intended_rect.y).abs() > 0.5
                || (rect.width - intended_rect.width).abs() > 0.5
                || (rect.height - intended_rect.height).abs() > 0.5;
            if moved {
                return PostShowActivation::RestoreIntended(intended_rect);
            }
            let scale_changed = intended_sample
                .is_some_and(|(_, intended_scale)| (scale - intended_scale).abs() > 1e-6);
            if scale_changed {
                return PostShowActivation::PersistActual(frame_for_rect(rect, scale));
            }
            return PostShowActivation::Keep;
        }
        return PostShowActivation::PersistActual(frame_for_rect(rect, scale));
    }
    match intended_rect.or_else(|| activation_recovery_target(after_show, monitors, primary)) {
        Some(target) => PostShowActivation::Recover(target),
        None => PostShowActivation::Fail("无法确定有效的显示器工作区".to_string()),
    }
}

struct ActivationRecoveryFlag {
    state: Arc<DesktopState>,
}

impl Drop for ActivationRecoveryFlag {
    fn drop(&mut self) {
        self.state
            .activation_recovery_active
            .store(false, Ordering::SeqCst);
    }
}

fn persist_activation_frame_if_current(
    state: &Arc<DesktopState>,
    generation: u64,
    frame: WindowFrameState,
) -> bool {
    if queue_geometry_frame_if_current(state, Some(generation), &frame) {
        state.geometry.flush();
        true
    } else {
        false
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum GeometryAdoption {
    Fast,
    Coordinate(Option<u64>),
}

/// Synchronously makes older geometry tasks stale when no older task is
/// executing or submitting a native operation. If the gate is busy or an old
/// task is still registered, activation moves coordination to a background
/// worker so the UI thread never waits for geometry operations.
fn try_adopt_geometry_for_activation(
    state: &Arc<DesktopState>,
    queued_frame: Option<&WindowFrameState>,
) -> GeometryAdoption {
    let _gate = match state.geometry_gate.try_lock() {
        Ok(guard) => guard,
        Err(std::sync::TryLockError::Poisoned(poisoned)) => poisoned.into_inner(),
        Err(std::sync::TryLockError::WouldBlock) => {
            state.clear_user_window_gesture_authorization();
            state.invalidate_geometry_event_frames();
            return GeometryAdoption::Coordinate(None);
        }
    };
    state.clear_user_window_gesture_authorization();
    let generation = state.next_geometry_generation();
    if state.geometry_active_tasks.load(Ordering::SeqCst) > 0
        || state.has_pending_native_geometry_requests()
    {
        state.invalidate_geometry_event_frames();
        return GeometryAdoption::Coordinate(Some(generation));
    }
    if let Some(frame) = queued_frame {
        if !state.quitting.load(Ordering::SeqCst) {
            #[cfg(any(test, target_os = "macos"))]
            state.invalidate_geometry_event_frames();
            state.note_accepted_geometry_frame(frame);
            state.geometry.queue(frame.clone());
        }
    }
    GeometryAdoption::Fast
}

#[derive(Clone, Copy, Debug, PartialEq)]
enum ActivationGeometryPlan {
    /// Re-read actual geometry after older tasks settle and accept it only
    /// when visible, not minimized and reachable; otherwise recover toward
    /// the fallback target (or a computed work-area target).
    AdoptActual { fallback_target: Option<PixelRect> },
    /// Apply a single target after older tasks settle and confirm the actual
    /// readback reaches it.
    ApplyTarget { target: PixelRect },
}

trait ActivationGeometryIo {
    fn read_actual(&mut self) -> Option<(PixelRect, f64)>;
    fn is_visible(&mut self) -> bool;
    fn is_minimized(&mut self) -> bool;
    fn monitors(&mut self) -> (Vec<MonitorArea>, Option<usize>);
    fn apply(&mut self, target: &PixelRect) -> GeometryApplyResult;
}

struct WindowActivationGeometryIo<'a> {
    window: &'a WebviewWindow,
}

impl ActivationGeometryIo for WindowActivationGeometryIo<'_> {
    fn read_actual(&mut self) -> Option<(PixelRect, f64)> {
        current_rect(self.window)
    }

    fn is_visible(&mut self) -> bool {
        self.window.is_visible().unwrap_or(false)
    }

    fn is_minimized(&mut self) -> bool {
        self.window.is_minimized().unwrap_or(false)
    }

    fn monitors(&mut self) -> (Vec<MonitorArea>, Option<usize>) {
        monitor_areas_with_primary(self.window)
    }

    fn apply(&mut self, target: &PixelRect) -> GeometryApplyResult {
        apply_rect_parts(self.window, target)
    }
}

/// Waits on the background coordinator until every submitted native geometry
/// request has either matched its expected actual readback, been cancelled,
/// or been covered by a newer confirmed request. Worker exit at the settle cap
/// alone does not clear a request, and a transiently reachable frame is not
/// enough. Failure to resolve before `deadline` is an explicit activation
/// failure rather than a guessed success.
fn wait_for_pending_native_geometry_requests<R>(
    state: &Arc<DesktopState>,
    deadline: Instant,
    mut read_actual: R,
) -> Result<(), String>
where
    R: FnMut() -> Option<(PixelRect, f64)>,
{
    loop {
        if state.quitting.load(Ordering::SeqCst) {
            return Err("主实例正在退出".to_string());
        }
        let sample = read_actual();
        state.resolve_native_geometry_requests(sample);
        if !state.has_pending_native_geometry_requests() {
            return Ok(());
        }
        let now = Instant::now();
        if now >= deadline {
            return Err(
                "主窗口未在时限内确认旧的窗口几何请求已结束，无法确认当前窗口位置".to_string(),
            );
        }
        state.wait_geometry_event(
            GEOMETRY_POLL_INTERVAL.min(deadline.saturating_duration_since(now)),
        );
    }
}

/// Coordinates activation with geometry work that may already be queued or
/// submitted to the native window system. Older workers release
/// `geometry_operation` after their bounded settle window even when their
/// native request is still unconfirmed; this coordinator then waits on the
/// shared request tracker until the old request has a confirmed outcome (or
/// the bounded deadline expires and activation fails). Only after that may it
/// adopt actual geometry or apply the one recovery target and persist the
/// final actual readback/DPI.
fn run_activation_geometry_coordination<I: ActivationGeometryIo>(
    io: &mut I,
    state: &Arc<DesktopState>,
    adopted_generation: u64,
    plan: ActivationGeometryPlan,
    focused: bool,
) -> ActivationResult {
    state.clear_user_window_gesture_authorization();
    let _flag = ActivationRecoveryFlag {
        state: Arc::clone(state),
    };
    let deadline = Instant::now() + ACTIVATION_RECOVERY_TIMEOUT;
    let mut apply_error: Option<String> = None;
    let mut target_confirmation: Option<GeometryConfirmation> = None;
    let mut own_request_id: Option<u64> = None;
    {
        let _serial = lock_geometry_operation(state);
        if state.quitting.load(Ordering::SeqCst) {
            return Err("主实例正在退出".to_string());
        }
        wait_for_pending_native_geometry_requests(state, deadline, &mut || io.read_actual())?;
        if Instant::now() >= deadline {
            return Err(
                "主窗口未在时限内确认旧的窗口几何请求已结束，无法确认当前窗口位置".to_string(),
            );
        }
        match plan {
            ActivationGeometryPlan::AdoptActual { fallback_target } => {
                let visible = io.is_visible();
                let minimized = io.is_minimized();
                let geometry = io.read_actual();
                let (monitors, primary) = io.monitors();
                if let Some((rect, scale)) =
                    geometry.filter(|(rect, scale)| valid_geometry_sample(rect, *scale))
                {
                    if visible && !minimized && best_monitor_index(rect, &monitors).is_some() {
                        let frame = frame_for_rect(rect, scale);
                        let _ =
                            persist_activation_frame_if_current(state, adopted_generation, frame);
                        return Ok(ActivationReport { focused });
                    }
                }
                let target = fallback_target
                    .filter(|rect| best_monitor_index(*rect, &monitors).is_some())
                    .or_else(|| activation_recovery_target(geometry, &monitors, primary));
                let Some(target) = target else {
                    return Err(
                        "主窗口未在时限内恢复到有效显示器工作区（无法确定有效的显示器工作区）"
                            .to_string(),
                    );
                };
                let _gate = lock_geometry_gate(state);
                if state.is_current_geometry_generation(adopted_generation)
                    && !state.quitting.load(Ordering::SeqCst)
                {
                    let apply_result = io.apply(&target);
                    own_request_id = state.register_native_geometry_request(&target, &apply_result);
                    apply_error = apply_result.combined_error();
                }
            }
            ActivationGeometryPlan::ApplyTarget { target } => {
                let _gate = lock_geometry_gate(state);
                if state.is_current_geometry_generation(adopted_generation)
                    && !state.quitting.load(Ordering::SeqCst)
                {
                    let apply_result = io.apply(&target);
                    own_request_id = state.register_native_geometry_request(&target, &apply_result);
                    apply_error = apply_result.combined_error();
                    target_confirmation = Some(GeometryConfirmation::new(
                        &target,
                        apply_result,
                        deadline,
                        GEOMETRY_POLL_INTERVAL,
                    ));
                }
            }
        }
    }
    if let Some(mut confirmation) = target_confirmation {
        loop {
            if state.quitting.load(Ordering::SeqCst) {
                return Err("主实例正在退出".to_string());
            }
            match confirmation.poll(Instant::now(), &mut || {
                let sample = io.read_actual();
                state.resolve_native_geometry_requests(sample);
                sample
            }) {
                GeometryPoll::Ready(outcome) => {
                    if let Some(error) = outcome.error.as_deref() {
                        return Err(format!("主窗口恢复位置未在时限内生效（{error}）"));
                    }
                    let visible = io.is_visible();
                    let minimized = io.is_minimized();
                    let Some((rect, scale)) = io
                        .read_actual()
                        .filter(|(rect, scale)| valid_geometry_sample(rect, *scale))
                    else {
                        return Err(
                            "主窗口恢复位置未在时限内生效（无法读取窗口实际几何）".to_string()
                        );
                    };
                    let (monitors, _) = io.monitors();
                    if !visible || minimized || best_monitor_index(rect, &monitors).is_none() {
                        return Err("主窗口未在时限内恢复到有效显示器工作区".to_string());
                    }
                    if own_request_id.is_some_and(|id| state.is_native_geometry_request_pending(id))
                    {
                        return Err(RECOVERY_REQUEST_UNCONFIRMED.to_string());
                    }
                    let _ = persist_activation_frame_if_current(
                        state,
                        adopted_generation,
                        frame_for_rect(rect, scale),
                    );
                    return Ok(ActivationReport { focused });
                }
                GeometryPoll::Pending(duration) => state.wait_geometry_event(duration),
            }
        }
    }
    loop {
        let now = Instant::now();
        let visible = io.is_visible();
        let minimized = io.is_minimized();
        let geometry = io.read_actual();
        state.resolve_native_geometry_requests(geometry);
        let (monitors, _primary) = io.monitors();
        match activation_reachability_poll(
            now,
            deadline,
            GEOMETRY_POLL_INTERVAL,
            geometry,
            &monitors,
            visible,
            minimized,
            state.quitting.load(Ordering::SeqCst),
            apply_error.as_deref(),
        ) {
            ActivationWait::Pending(duration) => state.wait_geometry_event(duration),
            ActivationWait::Ready(Ok(frame)) => {
                if own_request_id.is_some_and(|id| state.is_native_geometry_request_pending(id)) {
                    if now >= deadline {
                        return Err(RECOVERY_REQUEST_UNCONFIRMED.to_string());
                    }
                    state.wait_geometry_event(
                        GEOMETRY_POLL_INTERVAL.min(deadline.saturating_duration_since(now)),
                    );
                    continue;
                }
                let _ = persist_activation_frame_if_current(state, adopted_generation, frame);
                return Ok(ActivationReport { focused });
            }
            ActivationWait::Ready(Err(error)) => return Err(error),
        }
    }
}

fn spawn_activation_geometry_coordination(
    window: &WebviewWindow,
    state: &Arc<DesktopState>,
    generation: Option<u64>,
    plan: ActivationGeometryPlan,
    focused: bool,
) -> Result<ActivationStart, String> {
    state.clear_user_window_gesture_authorization();
    state
        .activation_recovery_active
        .store(true, Ordering::SeqCst);
    let (result_tx, result_rx) = mpsc::sync_channel(1);
    let worker_window = window.clone();
    let worker_state = Arc::clone(state);
    let spawn_result = thread::Builder::new()
        .name("desktodo-activation-geometry".into())
        .spawn(move || {
            let adopted_generation = match generation {
                Some(generation) => generation,
                None => {
                    let _gate = lock_geometry_gate(&worker_state);
                    worker_state.next_geometry_generation()
                }
            };
            let mut io = WindowActivationGeometryIo {
                window: &worker_window,
            };
            let result = run_activation_geometry_coordination(
                &mut io,
                &worker_state,
                adopted_generation,
                plan,
                focused,
            );
            if result.is_err() {
                worker_state.invalidate_geometry_event_frames();
            }
            let _ = result_tx.send(result);
        });
    if let Err(error) = spawn_result {
        state
            .activation_recovery_active
            .store(false, Ordering::SeqCst);
        state.invalidate_geometry_event_frames();
        return Err(format!("无法启动窗口几何协调任务：{error}"));
    }
    Ok(ActivationStart::Pending(result_rx))
}

/// Drives apply + bounded reachability confirmation on a background worker.
/// The target is applied once under the geometry lock; only the actual
/// readback frame is persisted after it becomes reachable and the generation
/// is still current.
fn confirm_activation_recovery(
    window: &WebviewWindow,
    state: &Arc<DesktopState>,
    target: PixelRect,
    generation: u64,
    focused: bool,
) -> ActivationResult {
    state.clear_user_window_gesture_authorization();
    let _flag = ActivationRecoveryFlag {
        state: Arc::clone(state),
    };
    let deadline = Instant::now() + ACTIVATION_RECOVERY_TIMEOUT;
    let mut own_request_id = None;
    let apply_error = {
        let _serial = lock_geometry_operation(state);
        if state.quitting.load(Ordering::SeqCst) {
            return Err("主实例正在退出".to_string());
        }
        wait_for_pending_native_geometry_requests(state, deadline, &mut || current_rect(window))?;
        if Instant::now() >= deadline {
            return Err(
                "主窗口未在时限内确认旧的窗口几何请求已结束，无法确认当前窗口位置".to_string(),
            );
        }
        let _gate = lock_geometry_gate(state);
        if state.is_current_geometry_generation(generation) {
            let apply_result = apply_rect_parts(window, &target);
            own_request_id = state.register_native_geometry_request(&target, &apply_result);
            apply_result.combined_error()
        } else {
            // A newer geometry operation superseded this recovery before it
            // could apply; do not send an old target after it. We still wait
            // to observe whether the window becomes reachable.
            None
        }
    };
    loop {
        let now = Instant::now();
        let visible = window.is_visible().unwrap_or(false);
        let minimized = window.is_minimized().unwrap_or(false);
        let geometry = current_rect(window);
        state.resolve_native_geometry_requests(geometry);
        let (monitors, _primary) = monitor_areas_with_primary(window);
        match activation_reachability_poll(
            now,
            deadline,
            GEOMETRY_POLL_INTERVAL,
            geometry,
            &monitors,
            visible,
            minimized,
            state.quitting.load(Ordering::SeqCst),
            apply_error.as_deref(),
        ) {
            ActivationWait::Pending(duration) => state.wait_geometry_event(duration),
            ActivationWait::Ready(Ok(frame)) => {
                if own_request_id.is_some_and(|id| state.is_native_geometry_request_pending(id)) {
                    if now >= deadline {
                        return Err(RECOVERY_REQUEST_UNCONFIRMED.to_string());
                    }
                    state.wait_geometry_event(
                        GEOMETRY_POLL_INTERVAL.min(deadline.saturating_duration_since(now)),
                    );
                    continue;
                }
                let _ = persist_activation_frame_if_current(state, generation, frame);
                return Ok(ActivationReport { focused });
            }
            ActivationWait::Ready(Err(error)) => return Err(error),
        }
    }
}

fn begin_main_window_activation_ready(app: &AppHandle) -> Result<ActivationStart, String> {
    let state = desktop_state(app);
    if let Some(state) = &state {
        if state.quitting.load(Ordering::SeqCst) {
            return Err("主实例正在退出".to_string());
        }
    }
    let window = main_webview(app).ok_or_else(|| "主窗口尚未就绪".to_string())?;
    #[cfg(target_os = "macos")]
    {
        app.show()
            .map_err(|error| format!("显示应用失败：{error}"))?;
    }
    let focused = std::cell::Cell::new(false);
    let intended: std::cell::Cell<Option<(PixelRect, f64)>> = std::cell::Cell::new(None);
    show_and_confirm_reachable(
        || {
            window
                .is_minimized()
                .map_err(|error| format!("无法读取窗口最小化状态：{error}"))
        },
        || {
            window
                .unminimize()
                .map_err(|error| format!("取消最小化失败：{error}"))
        },
        || {
            // Capture the pre-show frame once. On-screen windows may be
            // repositioned by AppKit when ordered back in; only this
            // reachable target may be re-applied. A stale off-screen frame is
            // never re-submitted.
            intended.set(current_rect(&window));
        },
        || {
            window
                .show()
                .map_err(|error| format!("显示主窗口失败：{error}"))
        },
        || {
            if let Some(state) = &state {
                // Keep the persisted always-on-top level across hide/reopen
                // even if a platform resets window levels when ordering a
                // hidden window back in.
                let pinned = state.settings.get().pinned;
                if let Err(error) = window.set_always_on_top(pinned) {
                    eprintln!("无法恢复始终置顶状态：{error}");
                    state.settings.update(|settings| settings.pinned = false);
                }
                sync_tray_pin_indicator(state, state.settings.get().pinned);
                let view = state.settings_view();
                emit_settings_changed(app, &view);
            }
            let focused_now = match window.set_focus() {
                Ok(()) => true,
                Err(error) => {
                    eprintln!("主窗口已调用恢复，但未能获取焦点：{error}");
                    false
                }
            };
            focused.set(focused_now);
        },
        || {
            window
                .is_visible()
                .map_err(|error| format!("无法确认主窗口可见状态：{error}"))
        },
        || {
            window
                .is_minimized()
                .map_err(|error| format!("无法确认主窗口最小化状态：{error}"))
        },
    )?;
    let focused = focused.get();
    let after_show = current_rect(&window);
    let (monitors, primary) = monitor_areas_with_primary(&window);
    let target = match decide_post_show_activation(after_show, intended.get(), &monitors, primary) {
        PostShowActivation::Keep => {
            if let Some(state) = &state {
                if let GeometryAdoption::Coordinate(generation) =
                    try_adopt_geometry_for_activation(state, None)
                {
                    let fallback_target = after_show.map(|(rect, _)| rect);
                    return spawn_activation_geometry_coordination(
                        &window,
                        state,
                        generation,
                        ActivationGeometryPlan::AdoptActual { fallback_target },
                        focused,
                    );
                }
            }
            return Ok(ActivationStart::Ready(Ok(ActivationReport { focused })));
        }
        PostShowActivation::RestoreIntended(target) => {
            if let Some(state) = &state {
                match try_adopt_geometry_for_activation(state, None) {
                    GeometryAdoption::Fast => {
                        // On-screen fast path: the pre-show frame was
                        // reachable. Restore that single reachable target
                        // asynchronously when no older task is pending.
                        spawn_apply_and_persist_rect(
                            state,
                            &window,
                            target,
                            "重新显示窗口后未能恢复原几何",
                        );
                    }
                    GeometryAdoption::Coordinate(generation) => {
                        return spawn_activation_geometry_coordination(
                            &window,
                            state,
                            generation,
                            ActivationGeometryPlan::ApplyTarget { target },
                            focused,
                        );
                    }
                }
            }
            return Ok(ActivationStart::Ready(Ok(ActivationReport { focused })));
        }
        PostShowActivation::PersistActual(frame) => {
            // The pre-show frame was stale/off-screen but the platform moved
            // the window into a valid work area on show (or the DPI changed).
            // Invalidate older geometry tasks before accepting the actual
            // readback; if any are queued/submitted, coordinate on a worker.
            if let Some(state) = &state {
                match try_adopt_geometry_for_activation(state, Some(&frame)) {
                    GeometryAdoption::Fast => {}
                    GeometryAdoption::Coordinate(generation) => {
                        let fallback_target = after_show.map(|(rect, _)| rect);
                        return spawn_activation_geometry_coordination(
                            &window,
                            state,
                            generation,
                            ActivationGeometryPlan::AdoptActual { fallback_target },
                            focused,
                        );
                    }
                }
            }
            return Ok(ActivationStart::Ready(Ok(ActivationReport { focused })));
        }
        PostShowActivation::Recover(target) => target,
        PostShowActivation::Fail(error) => return Err(error),
    };
    let Some(state) = state else {
        return Err("桌面状态尚未就绪，无法确认窗口恢复".to_string());
    };
    state.clear_user_window_gesture_authorization();
    let generation = state.next_geometry_generation();
    state
        .activation_recovery_active
        .store(true, Ordering::SeqCst);
    let (result_tx, result_rx) = mpsc::sync_channel(1);
    let worker_window = window.clone();
    let worker_state = Arc::clone(&state);
    let spawn_result = thread::Builder::new()
        .name("desktodo-activation-recovery".into())
        .spawn(move || {
            let result = confirm_activation_recovery(
                &worker_window,
                &worker_state,
                target,
                generation,
                focused,
            );
            if result.is_err() {
                worker_state.invalidate_geometry_event_frames();
            }
            let _ = result_tx.send(result);
        });
    if let Err(error) = spawn_result {
        state
            .activation_recovery_active
            .store(false, Ordering::SeqCst);
        state.invalidate_geometry_event_frames();
        return Err(format!("无法启动窗口恢复确认任务：{error}"));
    }
    Ok(ActivationStart::Pending(result_rx))
}

/// Called on the Tauri main thread. Performs only the quick show/unminimize
/// and on-screen check; off-screen recovery is awaited by a background worker
/// so the UI event loop stays responsive and no pre-correction off-screen
/// coordinates are re-submitted.
pub fn begin_main_window_activation(app: &AppHandle) -> ActivationStart {
    match begin_main_window_activation_ready(app) {
        Ok(start) => start,
        Err(error) => {
            if let Some(state) = desktop_state(app) {
                state.invalidate_geometry_event_frames();
            }
            ActivationStart::Ready(Err(error))
        }
    }
}

pub fn show_main_window(app: &AppHandle) {
    match begin_main_window_activation(app) {
        ActivationStart::Ready(Ok(_)) => {}
        ActivationStart::Ready(Err(error)) => eprintln!("无法显示主窗口：{error}"),
        ActivationStart::Pending(result_rx) => {
            let _ = thread::Builder::new()
                .name("desktodo-show-result".into())
                .spawn(move || match result_rx.recv() {
                    Ok(Ok(_)) => {}
                    Ok(Err(error)) => eprintln!("无法显示主窗口：{error}"),
                    Err(_) => eprintln!("无法显示主窗口：窗口恢复结果通道已关闭"),
                });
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
    if !state.begin_quit() {
        return;
    }
    if let Some(window) = main_webview(app) {
        persist_window_frame_sync(&window, state);
    }
    state.geometry.shutdown();
    state.release_instance_guard();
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

fn perform_reset_window_size(
    window: &WebviewWindow,
    state: &Arc<DesktopState>,
) -> Result<(), String> {
    let (generation, _activity) = register_geometry_task(state);
    let _serial = lock_geometry_operation(state);
    if !state.is_current_geometry_generation(generation) {
        return Err("窗口几何操作已被更新的请求取代".to_string());
    }
    let scale_factor = window.scale_factor().unwrap_or(1.0);
    let (current, _) = current_rect(window).ok_or_else(|| "无法读取窗口尺寸".to_string())?;
    let (monitors, primary) = monitor_areas_with_primary(window);
    let target = reset_size_frame(current, &monitors, primary).unwrap_or(PixelRect {
        x: current.x,
        y: current.y,
        width: DEFAULT_WIDTH_LOGICAL * scale_factor,
        height: DEFAULT_HEIGHT_LOGICAL * scale_factor,
    });
    let Some(outcome) =
        apply_and_confirm_rect_cancellable(window, state, &target, Some(generation))
    else {
        return Err("窗口几何操作已被更新的请求取代".to_string());
    };
    persist_geometry_outcome_if_current(state, Some(generation), &outcome);
    outcome.error.map_or(Ok(()), Err)
}

pub async fn reset_window_size_async(
    app: AppHandle,
    state: Arc<DesktopState>,
) -> Result<DesktopSettingsView, String> {
    let window = main_webview(&app).ok_or_else(|| "未找到主窗口".to_string())?;
    let task_state = Arc::clone(&state);
    let result = tauri::async_runtime::spawn_blocking(move || {
        perform_reset_window_size(&window, &task_state)
    })
    .await
    .map_err(|error| format!("恢复默认窗口大小任务失败：{error}"))?;
    let view = state.settings_view();
    emit_settings_changed(&app, &view);
    result
        .map(|()| view)
        .map_err(|error| format!("无法恢复默认窗口大小：{error}"))
}

fn spawn_reset_window_size(app: &AppHandle, state: &Arc<DesktopState>) {
    let Some(window) = main_webview(app) else {
        eprintln!("未找到主窗口");
        return;
    };
    let app = app.clone();
    let state = Arc::clone(state);
    spawn_background_geometry("desktodo-reset-size", move || {
        if let Err(error) = perform_reset_window_size(&window, &state) {
            eprintln!("无法恢复默认窗口大小：{error}");
        }
        let view = state.settings_view();
        emit_settings_changed(&app, &view);
    });
}

fn perform_reset_window_position(
    window: &WebviewWindow,
    state: &Arc<DesktopState>,
) -> Result<(), String> {
    let (generation, _activity) = register_geometry_task(state);
    let _serial = lock_geometry_operation(state);
    if !state.is_current_geometry_generation(generation) {
        return Err("窗口几何操作已被更新的请求取代".to_string());
    }
    let (current, _) = current_rect(window).ok_or_else(|| "无法读取窗口位置".to_string())?;
    let (monitors, primary) = monitor_areas_with_primary(window);
    if let Some(target) = reset_position_frame(current, &monitors, primary) {
        let Some(outcome) =
            apply_and_confirm_rect_cancellable(window, state, &target, Some(generation))
        else {
            return Err("窗口几何操作已被更新的请求取代".to_string());
        };
        persist_geometry_outcome_if_current(state, Some(generation), &outcome);
        return outcome.error.map_or(Ok(()), Err);
    }
    window
        .center()
        .map_err(|error| format!("居中窗口失败：{error}"))?;
    let deadline = Instant::now() + GEOMETRY_CONFIRM_TIMEOUT;
    let mut confirmation = ActualReadbackConfirmation::new(deadline, GEOMETRY_POLL_INTERVAL, true);
    let sample = loop {
        if !state.is_current_geometry_generation(generation) {
            return Err("窗口几何操作已被更新的请求取代".to_string());
        }
        match confirmation.poll(Instant::now(), &mut || current_rect(window)) {
            ReadbackPoll::Pending(duration) => state.wait_geometry_event(duration),
            ReadbackPoll::Ready(sample) => break sample,
        }
    };
    match sample {
        Some((rect, scale)) => {
            let frame = frame_for_rect(rect, scale);
            if queue_geometry_frame_if_current(state, Some(generation), &frame) {
                state.geometry.flush();
            }
            Ok(())
        }
        None => Err("无法读取窗口实际位置".to_string()),
    }
}

pub async fn reset_window_position_async(
    app: AppHandle,
    state: Arc<DesktopState>,
) -> Result<DesktopSettingsView, String> {
    let window = main_webview(&app).ok_or_else(|| "未找到主窗口".to_string())?;
    let task_state = Arc::clone(&state);
    let result = tauri::async_runtime::spawn_blocking(move || {
        perform_reset_window_position(&window, &task_state)
    })
    .await
    .map_err(|error| format!("恢复默认位置任务失败：{error}"))?;
    let view = state.settings_view();
    emit_settings_changed(&app, &view);
    result
        .map(|()| view)
        .map_err(|error| format!("无法恢复默认位置：{error}"))
}

fn spawn_reset_window_position(app: &AppHandle, state: &Arc<DesktopState>) {
    let Some(window) = main_webview(app) else {
        eprintln!("未找到主窗口");
        return;
    };
    let app = app.clone();
    let state = Arc::clone(state);
    spawn_background_geometry("desktodo-reset-position", move || {
        if let Err(error) = perform_reset_window_position(&window, &state) {
            eprintln!("无法恢复默认位置：{error}");
        }
        let view = state.settings_view();
        emit_settings_changed(&app, &view);
    });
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
                spawn_reset_window_position(app, &state);
            }
        }
        MENU_ID_APPEARANCE => {
            show_main_window(app);
            emit_desktop_command(app, DESKTOP_COMMAND_OPEN_APPEARANCE_SETTINGS);
        }
        MENU_ID_RESET_SIZE => {
            if let Some(state) = desktop_state(app) {
                spawn_reset_window_size(app, &state);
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
            state.notify_geometry_event();
            if let Some(webview) = main_webview(app) {
                queue_window_frame(&webview, &state);
            }
        }
        tauri::WindowEvent::ScaleFactorChanged { .. } => {
            state.notify_geometry_event();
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
                state.release_instance_guard();
            }
        }
        _ => {}
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use desktodo_contracts::AppearanceMode;
    use std::fs;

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

    fn sample_reader(
        samples: Vec<Option<(PixelRect, f64)>>,
    ) -> impl FnMut() -> Option<(PixelRect, f64)> {
        let mut index = 0usize;
        move || {
            let sample = samples.get(index).copied().flatten();
            if index + 1 < samples.len() {
                index += 1;
            }
            sample
        }
    }

    #[test]
    fn geometry_confirmation_waits_for_delayed_actual_size_position_and_dpi() {
        let old = PixelRect {
            x: 100.0,
            y: 120.0,
            width: 640.0,
            height: 900.0,
        };
        let size_target = PixelRect {
            width: 752.0,
            height: 1240.0,
            ..old
        };
        let size_outcome = confirm_geometry_with(
            &size_target,
            GeometryApplyResult::default(),
            sample_reader(vec![Some((old, 1.0)), Some((size_target, 1.5))]),
            |_| {},
            Instant::now() + Duration::from_millis(200),
            Duration::from_millis(5),
        );
        assert_eq!(size_outcome.error, None);
        assert_eq!(
            size_outcome.frame,
            Some(frame_for_rect(size_target, 1.5)),
            "size-only reset persists the final actual size and DPI after delayed WM update"
        );

        let position_target = PixelRect {
            x: 260.0,
            y: 40.0,
            ..old
        };
        let position_outcome = confirm_geometry_with(
            &position_target,
            GeometryApplyResult::default(),
            sample_reader(vec![Some((old, 1.0)), Some((position_target, 2.0))]),
            |_| {},
            Instant::now() + Duration::from_millis(200),
            Duration::from_millis(5),
        );
        assert_eq!(position_outcome.error, None);
        assert_eq!(
            position_outcome.frame,
            Some(frame_for_rect(position_target, 2.0)),
            "position-only reset persists the final actual position and DPI"
        );
    }

    #[test]
    fn geometry_confirmation_reports_unapplied_request_and_partial_success() {
        let old = PixelRect {
            x: 100.0,
            y: 120.0,
            width: 640.0,
            height: 900.0,
        };
        let desired = PixelRect {
            x: 260.0,
            y: 40.0,
            width: 752.0,
            height: 1240.0,
        };
        let never_applied = confirm_geometry_with(
            &desired,
            GeometryApplyResult::default(),
            || Some((old, 1.0)),
            |duration| thread::sleep(duration.min(Duration::from_millis(3))),
            Instant::now() + Duration::from_millis(15),
            Duration::from_millis(4),
        );
        let error = never_applied.error.as_deref().unwrap_or("");
        assert!(error.contains("未应用目标窗口几何"), "{error}");
        assert_eq!(
            never_applied.frame,
            Some(frame_for_rect(old, 1.0)),
            "unapplied request persists only the real readback"
        );

        let size_failed = GeometryApplyResult {
            size_error: Some("调整窗口大小失败：unsupported".to_string()),
            position_error: None,
        };
        let new_position = PixelRect {
            x: desired.x,
            y: desired.y,
            ..old
        };
        let size_partial = confirm_geometry_with(
            &desired,
            size_failed,
            sample_reader(vec![Some((old, 1.0)), Some((new_position, 2.0))]),
            |_| {},
            Instant::now() + Duration::from_millis(200),
            Duration::from_millis(5),
        );
        let error = size_partial.error.as_deref().unwrap_or("");
        assert!(error.contains("调整窗口大小失败"), "{error}");
        assert!(!error.contains("未应用目标窗口位置"), "{error}");
        assert_eq!(
            size_partial.frame,
            Some(frame_for_rect(new_position, 2.0)),
            "partial success keeps the applied position and actual size"
        );

        let position_failed = GeometryApplyResult {
            size_error: None,
            position_error: Some("调整窗口位置失败：unsupported".to_string()),
        };
        let new_size = PixelRect {
            width: desired.width,
            height: desired.height,
            ..old
        };
        let position_partial = confirm_geometry_with(
            &desired,
            position_failed,
            sample_reader(vec![Some((old, 1.0)), Some((new_size, 1.25))]),
            |_| {},
            Instant::now() + Duration::from_millis(200),
            Duration::from_millis(5),
        );
        let error = position_partial.error.as_deref().unwrap_or("");
        assert!(error.contains("调整窗口位置失败"), "{error}");
        assert!(!error.contains("未应用目标窗口大小"), "{error}");
        assert_eq!(
            position_partial.frame,
            Some(frame_for_rect(new_size, 1.25)),
            "partial success keeps the applied size and actual DPI"
        );
    }

    #[test]
    fn geometry_final_readback_failure_preserves_last_confirmed_settings_frame() {
        let directory = tempfile::tempdir().unwrap();
        let state = DesktopState::new(Some(directory.path().join("settings.json")), None, None);
        let previous = WindowFrameState {
            x: 100.0,
            y: 120.0,
            width: 640.0,
            height: 900.0,
            scale_factor: 2.0,
        };
        state.settings.set_frame(Some(previous.clone()));
        let desired = PixelRect {
            x: 260.0,
            y: 40.0,
            width: 752.0,
            height: 1240.0,
        };
        let outcome = confirm_geometry_with(
            &desired,
            GeometryApplyResult::default(),
            sample_reader(vec![
                Some((
                    PixelRect {
                        x: previous.x,
                        y: previous.y,
                        width: previous.width,
                        height: previous.height,
                    },
                    2.0,
                )),
                None,
            ]),
            |duration| thread::sleep(duration.min(Duration::from_millis(3))),
            Instant::now() + Duration::from_millis(15),
            Duration::from_millis(4),
        );
        assert_eq!(outcome.frame, None);
        assert!(outcome
            .error
            .as_deref()
            .is_some_and(|error| error.contains("无法读取窗口实际几何")));
        persist_geometry_outcome(&state, &outcome);
        assert_eq!(
            state.settings.get().frame,
            Some(previous),
            "unreadable final readback must preserve the last confirmed frame"
        );
    }

    #[test]
    fn geometry_confirmation_polls_without_blocking_ui_loop_and_persists_delayed_actual_frame() {
        let directory = tempfile::tempdir().unwrap();
        let settings_path = directory.path().join("settings.json");
        let state = DesktopState::new(Some(settings_path.clone()), None, None);
        let old = PixelRect {
            x: 100.0,
            y: 120.0,
            width: 640.0,
            height: 900.0,
        };
        let desired = PixelRect {
            x: 260.0,
            y: 40.0,
            width: 752.0,
            height: 1240.0,
        };
        let base = Instant::now();
        let deadline = base + Duration::from_millis(40);
        let mut confirmation = GeometryConfirmation::new(
            &desired,
            GeometryApplyResult::default(),
            deadline,
            Duration::from_millis(5),
        );
        let mut samples = vec![Some((old, 1.0)), Some((desired, 1.5))].into_iter();
        let mut read_actual = || samples.next().flatten();

        // First immediate readback returns the old geometry; poll returns a
        // bounded delay instead of sleeping/blocking the caller's event loop.
        let poll_started = Instant::now();
        let first = confirmation.poll(base, &mut read_actual);
        assert!(matches!(first, GeometryPoll::Pending(_)));
        assert!(
            poll_started.elapsed() < Duration::from_millis(50),
            "poll must not wait on a condition variable or sleep"
        );

        // The UI loop stays free to process the actual window change event
        // before the next bounded poll reads the new geometry and DPI.
        let mut ui_events_processed = 0usize;
        ui_events_processed += 1;
        let second = confirmation.poll(base + Duration::from_millis(8), &mut read_actual);
        let GeometryPoll::Ready(outcome) = second else {
            panic!("matching actual readback after event must finish confirmation");
        };
        assert_eq!(ui_events_processed, 1);
        assert_eq!(outcome.error, None);
        let expected_frame = frame_for_rect(desired, 1.5);
        assert_eq!(outcome.frame, Some(expected_frame.clone()));

        persist_geometry_outcome(&state, &outcome);
        state.geometry.flush();
        let view = state.settings_view();
        assert_eq!(view.frame, Some(expected_frame.clone()));
        let disk = SettingsStore::load(Some(settings_path)).get();
        assert_eq!(disk.frame, Some(expected_frame));
        assert_eq!(disk.frame.unwrap().scale_factor, 1.5);
    }

    fn simulate_geometry_confirmation(
        desired: &PixelRect,
        apply: GeometryApplyResult,
        samples: Vec<Option<(PixelRect, f64)>>,
    ) -> GeometryOutcome {
        let base = Instant::now();
        let deadline = base + Duration::from_millis(20);
        let mut confirmation =
            GeometryConfirmation::new(desired, apply, deadline, Duration::from_millis(5));
        let mut index = 0usize;
        let mut now = base;
        loop {
            let sample = samples[index.min(samples.len() - 1)];
            match confirmation.poll(now, &mut || sample) {
                GeometryPoll::Ready(outcome) => return outcome,
                GeometryPoll::Pending(_) => {
                    assert!(index < samples.len(), "confirmation should not spin");
                    index += 1;
                    now = deadline;
                }
            }
        }
    }

    fn persisted_settings_frame(path: &std::path::Path) -> Option<WindowFrameState> {
        SettingsStore::load(Some(path.to_path_buf())).get().frame
    }

    #[test]
    fn geometry_confirmation_partial_unapplied_and_final_failure_persist_consistent_settings() {
        let old = PixelRect {
            x: 100.0,
            y: 120.0,
            width: 640.0,
            height: 900.0,
        };
        let desired = PixelRect {
            x: 260.0,
            y: 40.0,
            width: 752.0,
            height: 1240.0,
        };
        let previous = frame_for_rect(
            PixelRect {
                x: 300.0,
                y: 400.0,
                width: 500.0,
                height: 600.0,
            },
            2.0,
        );

        // Size applied, position ignored, DPI updated.
        let size_only = PixelRect {
            x: old.x,
            y: old.y,
            width: desired.width,
            height: desired.height,
        };
        let directory = tempfile::tempdir().unwrap();
        let settings_path = directory.path().join("settings.json");
        let state = DesktopState::new(Some(settings_path.clone()), None, None);
        state.geometry.flush_frame(previous.clone());
        let outcome = simulate_geometry_confirmation(
            &desired,
            GeometryApplyResult::default(),
            vec![Some((old, 1.0)), Some((size_only, 1.5))],
        );
        let error = outcome.error.as_deref().unwrap_or("");
        assert!(error.contains("未应用目标窗口位置"), "{error}");
        assert!(!error.contains("未应用目标窗口大小"), "{error}");
        let size_actual = frame_for_rect(size_only, 1.5);
        assert_eq!(outcome.frame, Some(size_actual.clone()));
        persist_geometry_outcome(&state, &outcome);
        state.geometry.flush();
        assert_eq!(state.settings_view().frame, Some(size_actual.clone()));
        assert_eq!(persisted_settings_frame(&settings_path), Some(size_actual));
        drop(state);

        // Position applied, size ignored, DPI updated.
        let position_only = PixelRect {
            x: desired.x,
            y: desired.y,
            width: old.width,
            height: old.height,
        };
        let directory = tempfile::tempdir().unwrap();
        let settings_path = directory.path().join("settings.json");
        let state = DesktopState::new(Some(settings_path.clone()), None, None);
        state.geometry.flush_frame(previous.clone());
        let outcome = simulate_geometry_confirmation(
            &desired,
            GeometryApplyResult::default(),
            vec![Some((old, 1.0)), Some((position_only, 1.25))],
        );
        let error = outcome.error.as_deref().unwrap_or("");
        assert!(error.contains("未应用目标窗口大小"), "{error}");
        assert!(!error.contains("未应用目标窗口位置"), "{error}");
        let position_actual = frame_for_rect(position_only, 1.25);
        assert_eq!(outcome.frame, Some(position_actual.clone()));
        persist_geometry_outcome(&state, &outcome);
        state.geometry.flush();
        assert_eq!(state.settings_view().frame, Some(position_actual.clone()));
        assert_eq!(
            persisted_settings_frame(&settings_path),
            Some(position_actual)
        );
        drop(state);

        // Window manager never applies the requested position or size.
        let directory = tempfile::tempdir().unwrap();
        let settings_path = directory.path().join("settings.json");
        let state = DesktopState::new(Some(settings_path.clone()), None, None);
        state.geometry.flush_frame(previous.clone());
        let outcome = simulate_geometry_confirmation(
            &desired,
            GeometryApplyResult::default(),
            vec![Some((old, 1.0))],
        );
        let error = outcome.error.as_deref().unwrap_or("");
        assert!(error.contains("未应用目标窗口几何"), "{error}");
        let old_actual = frame_for_rect(old, 1.0);
        assert_eq!(outcome.frame, Some(old_actual.clone()));
        persist_geometry_outcome(&state, &outcome);
        state.geometry.flush();
        assert_eq!(state.settings_view().frame, Some(old_actual.clone()));
        assert_eq!(persisted_settings_frame(&settings_path), Some(old_actual));
        drop(state);

        // Final readback fails: preserve the last confirmed settings frame.
        let directory = tempfile::tempdir().unwrap();
        let settings_path = directory.path().join("settings.json");
        let state = DesktopState::new(Some(settings_path.clone()), None, None);
        state.geometry.flush_frame(previous.clone());
        let outcome = simulate_geometry_confirmation(
            &desired,
            GeometryApplyResult::default(),
            vec![Some((old, 1.0)), None],
        );
        assert_eq!(outcome.frame, None);
        let error = outcome.error.as_deref().unwrap_or("");
        assert!(error.contains("无法读取窗口实际几何"), "{error}");
        persist_geometry_outcome(&state, &outcome);
        state.geometry.flush();
        assert_eq!(state.settings_view().frame, Some(previous.clone()));
        assert_eq!(persisted_settings_frame(&settings_path), Some(previous));
        drop(state);
    }

    #[test]
    fn actual_readback_confirmation_polls_without_blocking_and_reports_timeout() {
        let old = PixelRect {
            x: 100.0,
            y: 120.0,
            width: 640.0,
            height: 900.0,
        };
        let created = Instant::now();
        let mut confirmation = ActualReadbackConfirmation::new(
            created + Duration::from_millis(40),
            Duration::from_millis(5),
            true,
        );
        let mut reads = 0usize;
        let first = confirmation.poll(created, &mut || {
            reads += 1;
            Some((old, 1.0))
        });
        assert!(matches!(first, ReadbackPoll::Pending(_)));
        assert_eq!(
            reads, 0,
            "settle poll must return without sleeping or reading"
        );
        let second = confirmation.poll(created + Duration::from_millis(10), &mut || {
            reads += 1;
            Some((old, 1.0))
        });
        assert!(matches!(second, ReadbackPoll::Ready(Some(_))));
        assert_eq!(reads, 1);

        let mut timed_out = ActualReadbackConfirmation::new(
            Instant::now() + Duration::from_millis(5),
            Duration::from_millis(2),
            false,
        );
        let end = Instant::now() + Duration::from_millis(20);
        assert!(matches!(
            timed_out.poll(end, &mut || None),
            ReadbackPoll::Ready(None)
        ));
    }

    #[cfg(unix)]
    #[test]
    fn background_geometry_save_failure_and_recovery_notify_frontend_and_persist() {
        use std::os::unix::fs::PermissionsExt;

        let directory = tempfile::tempdir().unwrap();
        let settings_path = directory.path().join("settings.json");
        let journal_path = directory.path().join("journal.json");
        let journal_bytes = b"{\"version\":1,\"entries\":[]}";
        fs::write(&journal_path, journal_bytes).unwrap();
        let state = DesktopState::new(Some(settings_path.clone()), None, None);
        let notifications: Arc<Mutex<Vec<Option<String>>>> = Arc::new(Mutex::new(Vec::new()));
        let notifications_for_callback = Arc::clone(&notifications);
        state.geometry.set_notifier(Arc::new(move |settings| {
            notifications_for_callback
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner())
                .push(settings.last_error());
        }));

        let first = WindowFrameState {
            x: 140.0,
            y: 180.0,
            width: 500.0,
            height: 700.0,
            scale_factor: 1.0,
        };
        let second = WindowFrameState {
            x: 160.0,
            y: 200.0,
            width: 520.0,
            height: 720.0,
            scale_factor: 2.0,
        };
        fs::set_permissions(directory.path(), fs::Permissions::from_mode(0o555)).unwrap();
        state.geometry.queue(first.clone());
        let wait_for_notifications = |count: usize| {
            let deadline = Instant::now() + Duration::from_secs(2);
            while Instant::now() < deadline {
                if notifications
                    .lock()
                    .unwrap_or_else(|poisoned| poisoned.into_inner())
                    .len()
                    >= count
                {
                    return;
                }
                thread::sleep(Duration::from_millis(20));
            }
            panic!("timed out waiting for background geometry notification");
        };
        wait_for_notifications(1);
        assert!(state.settings.last_error().is_some());
        fs::set_permissions(directory.path(), fs::Permissions::from_mode(0o755)).unwrap();
        state.geometry.queue(second.clone());
        wait_for_notifications(2);
        state.geometry.flush();
        assert_eq!(state.settings.last_error(), None);

        let recorded = notifications
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .clone();
        assert!(
            recorded.len() >= 2,
            "failure and recovery must both emit settings-changed events"
        );
        assert!(recorded.first().is_some_and(Option::is_some));
        assert_eq!(recorded.last(), Some(&None));
        let reloaded = SettingsStore::load(Some(settings_path)).get();
        assert_eq!(reloaded.frame, Some(second));
        assert_eq!(fs::read(&journal_path).unwrap(), journal_bytes);
    }

    #[test]
    fn readonly_preview_desktop_state_never_writes_inside_preview_tree() {
        let root = tempfile::tempdir().unwrap();
        let preview = root.path().join("preview");
        fs::create_dir_all(&preview).unwrap();
        let journal_path = preview.join("journal.json");
        let journal_bytes = b"{\"version\":1,\"entries\":[]}";
        fs::write(&journal_path, journal_bytes).unwrap();
        let marker_path = preview.join("keep.txt");
        fs::write(&marker_path, b"preview-marker").unwrap();

        let state = DesktopState::new(
            Some(preview.join("settings.json")),
            Some(preview.clone()),
            None,
        );
        assert!(
            state.settings.path().is_none(),
            "settings path inside preview must degrade to memory-only"
        );
        let view = update_appearance_with(
            &state.settings,
            UpdateAppearanceRequest {
                font_scale: Some(1.5),
                appearance: Some(AppearanceMode::Dark),
            },
            state.tray_available(),
        );
        assert_eq!(view.font_scale, 1.5);
        assert_eq!(view.appearance, AppearanceMode::Dark);
        state.settings.update(|settings| settings.pinned = true);
        state.geometry.queue(WindowFrameState {
            x: 140.0,
            y: 180.0,
            width: 500.0,
            height: 700.0,
            scale_factor: 2.0,
        });
        state.geometry.flush();
        drop(state);

        let mut names: Vec<_> = fs::read_dir(&preview)
            .unwrap()
            .map(|entry| entry.unwrap().file_name().to_string_lossy().to_string())
            .collect();
        names.sort();
        assert_eq!(names, vec!["journal.json", "keep.txt"]);
        assert_eq!(fs::read(&journal_path).unwrap(), journal_bytes);
        assert_eq!(fs::read(&marker_path).unwrap(), b"preview-marker");
    }

    #[test]
    fn activation_requires_confirmed_visible_window_for_hidden_minimized_and_failures() {
        use std::cell::Cell;

        // Hidden window: it is not minimized, show makes it visible.
        let visible = Cell::new(false);
        let hidden = show_and_confirm_reachable(
            || Ok(false),
            || panic!("hidden window must not call unminimize"),
            || {},
            || {
                visible.set(true);
                Ok(())
            },
            || {},
            || Ok(visible.get()),
            || Ok(false),
        );
        assert_eq!(hidden, Ok(()));
        assert!(visible.get());

        // Minimized window: unminimize succeeds, show reveals it.
        let minimized = Cell::new(true);
        let visible = Cell::new(false);
        let minimized_result = show_and_confirm_reachable(
            || Ok(minimized.get()),
            || {
                minimized.set(false);
                Ok(())
            },
            || {},
            || {
                visible.set(true);
                Ok(())
            },
            || {},
            || Ok(visible.get()),
            || Ok(minimized.get()),
        );
        assert_eq!(minimized_result, Ok(()));
        assert!(visible.get() && !minimized.get());

        let not_ready = show_and_confirm_reachable(
            || Err("主窗口尚未就绪".to_string()),
            || Ok(()),
            || {},
            || Ok(()),
            || {},
            || Ok(true),
            || Ok(false),
        )
        .unwrap_err();
        assert!(not_ready.contains("尚未就绪"), "{not_ready}");

        let unminimize_failed = show_and_confirm_reachable(
            || Ok(true),
            || Err("取消最小化失败：unsupported".to_string()),
            || {},
            || Ok(()),
            || {},
            || Ok(true),
            || Ok(false),
        )
        .unwrap_err();
        assert!(
            unminimize_failed.contains("取消最小化失败"),
            "{unminimize_failed}"
        );

        let show_failed = show_and_confirm_reachable(
            || Ok(false),
            || Ok(()),
            || {},
            || Err("显示主窗口失败：unsupported".to_string()),
            || {},
            || Ok(true),
            || Ok(false),
        )
        .unwrap_err();
        assert!(show_failed.contains("显示主窗口失败"), "{show_failed}");

        let still_hidden = show_and_confirm_reachable(
            || Ok(false),
            || Ok(()),
            || {},
            || Ok(()),
            || {},
            || Ok(false),
            || Ok(false),
        )
        .unwrap_err();
        assert!(still_hidden.contains("尚未恢复可见"), "{still_hidden}");

        let still_minimized = show_and_confirm_reachable(
            || Ok(true),
            || Ok(()),
            || {},
            || Ok(()),
            || {},
            || Ok(true),
            || Ok(true),
        )
        .unwrap_err();
        assert!(
            still_minimized.contains("尚未恢复可见"),
            "{still_minimized}"
        );
    }

    #[test]
    fn activation_recovery_waits_for_delayed_actual_work_area_frame() {
        let created = Instant::now();
        let deadline = created + Duration::from_millis(600);
        let monitors = vec![MonitorArea::new(0.0, 0.0, 1440.0, 900.0, 2.0)];
        let stale_offscreen = PixelRect {
            x: 4200.0,
            y: 260.0,
            width: 700.0,
            height: 900.0,
        };
        let reachable = PixelRect {
            x: 320.0,
            y: 100.0,
            width: 700.0,
            height: 900.0,
        };

        // `show()` returned at the stale off-screen coordinates; no success
        // may be reported yet and the poll must not block the caller.
        let started = Instant::now();
        let first = activation_reachability_poll(
            created + Duration::from_millis(1),
            deadline,
            Duration::from_millis(20),
            Some((stale_offscreen, 2.0)),
            &monitors,
            true,
            false,
            false,
            None,
        );
        assert!(
            matches!(first, ActivationWait::Pending(duration) if duration <= Duration::from_millis(20))
        );
        assert!(started.elapsed() < Duration::from_millis(50));
        assert!(
            activation_recovery_target(Some((stale_offscreen, 2.0)), &monitors, Some(0))
                .is_some_and(|target| best_monitor_index(target, &monitors).is_some()),
            "single recovery target must land inside a valid work area"
        );

        // The next poll still observes the old coordinates while UI events
        // are being processed; it remains pending.
        let second = activation_reachability_poll(
            created + Duration::from_millis(20),
            deadline,
            Duration::from_millis(20),
            Some((stale_offscreen, 2.0)),
            &monitors,
            true,
            false,
            false,
            None,
        );
        assert!(matches!(second, ActivationWait::Pending(_)));

        // Only after the actual readback moves into the work area does the
        // worker return success with the actual frame and DPI.
        let ready = activation_reachability_poll(
            created + Duration::from_millis(60),
            deadline,
            Duration::from_millis(20),
            Some((reachable, 2.0)),
            &monitors,
            true,
            false,
            false,
            None,
        );
        match ready {
            ActivationWait::Ready(Ok(frame)) => {
                assert_eq!(frame, frame_for_rect(reachable, 2.0));
            }
            other => panic!("expected confirmed reachable frame, got {other:?}"),
        }
    }

    #[test]
    fn activation_recovery_fails_in_deadline_when_window_stays_offscreen() {
        let now = Instant::now();
        let deadline = now;
        let monitors = vec![MonitorArea::new(0.0, 0.0, 1440.0, 900.0, 2.0)];
        let offscreen = PixelRect {
            x: 5000.0,
            y: 5000.0,
            width: 700.0,
            height: 900.0,
        };
        let result = activation_reachability_poll(
            now,
            deadline,
            Duration::from_millis(20),
            Some((offscreen, 2.0)),
            &monitors,
            true,
            false,
            false,
            Some("调整窗口位置失败：unsupported"),
        );
        match result {
            ActivationWait::Ready(Err(error)) => {
                assert!(
                    error.contains("未在时限内恢复到有效显示器工作区"),
                    "{error}"
                );
                assert!(error.contains("当前窗口"), "{error}");
                assert!(error.contains("调整窗口位置失败"), "{error}");
            }
            other => panic!("offscreen window must not succeed: {other:?}"),
        }

        // Hidden or minimized windows also stay failures at the deadline.
        for (visible, minimized, expected) in
            [(false, false, "窗口不可见"), (true, true, "窗口已最小化")]
        {
            let result = activation_reachability_poll(
                now,
                deadline,
                Duration::from_millis(20),
                Some((offscreen, 2.0)),
                &monitors,
                visible,
                minimized,
                false,
                None,
            );
            match result {
                ActivationWait::Ready(Err(error)) => {
                    assert!(error.contains(expected), "{error}");
                }
                other => panic!("unreachable window must fail: {other:?}"),
            }
        }
    }

    #[test]
    fn activation_recovery_persists_actual_os_moved_frame_and_dpi_not_stale_target() {
        let now = Instant::now();
        let deadline = now + Duration::from_millis(600);
        let monitors = vec![
            MonitorArea::new(0.0, 0.0, 1440.0, 900.0, 2.0),
            MonitorArea::new(1440.0, 0.0, 1920.0, 1080.0, 1.5),
        ];
        let stale = PixelRect {
            x: 6000.0,
            y: 200.0,
            width: 700.0,
            height: 900.0,
        };
        let computed_target =
            activation_recovery_target(Some((stale, 2.0)), &monitors, Some(0)).unwrap();
        // The OS/display manager moves the window to a different valid
        // monitor and DPI during the race; the actual readback wins.
        let actual_moved = PixelRect {
            x: 1500.0,
            y: 80.0,
            width: 700.0,
            height: 900.0,
        };
        let result = activation_reachability_poll(
            now,
            deadline,
            Duration::from_millis(20),
            Some((actual_moved, 1.5)),
            &monitors,
            true,
            false,
            false,
            None,
        );
        match result {
            ActivationWait::Ready(Ok(frame)) => {
                assert_eq!(frame, frame_for_rect(actual_moved, 1.5));
                assert_eq!(frame.scale_factor, 1.5);
                assert_ne!((frame.x, frame.y), (computed_target.x, computed_target.y));
            }
            other => panic!("expected actual readback frame, got {other:?}"),
        }
    }

    #[test]
    fn activation_post_show_restores_onscreen_geometry_and_accepts_actual_os_moves() {
        let monitors = vec![
            MonitorArea::new(0.0, 0.0, 1440.0, 900.0, 2.0),
            MonitorArea::new(1440.0, 0.0, 1920.0, 1080.0, 1.5),
        ];
        let intended = PixelRect {
            x: 500.0,
            y: 120.0,
            width: 700.0,
            height: 900.0,
        };
        // AppKit repositions an on-screen window while ordering it back in:
        // the reachable pre-show frame remains the single restore target.
        let recentered = PixelRect {
            x: 370.0,
            y: 0.0,
            width: 700.0,
            height: 900.0,
        };
        assert_eq!(
            decide_post_show_activation(
                Some((recentered, 2.0)),
                Some((intended, 2.0)),
                &monitors,
                Some(0),
            ),
            PostShowActivation::RestoreIntended(intended)
        );
        // Same reachable frame with a changed DPI persists the actual readback.
        assert_eq!(
            decide_post_show_activation(
                Some((intended, 1.5)),
                Some((intended, 2.0)),
                &monitors,
                Some(0),
            ),
            PostShowActivation::PersistActual(frame_for_rect(intended, 1.5))
        );
        // Same frame and DPI: no geometry write is queued at all.
        assert_eq!(
            decide_post_show_activation(
                Some((intended, 2.0)),
                Some((intended, 2.0)),
                &monitors,
                Some(0),
            ),
            PostShowActivation::Keep
        );
        // A stale off-screen pre-show frame is never re-submitted; if the OS
        // moved the window to a valid monitor on show, the actual readback
        // wins instead.
        let stale = PixelRect {
            x: 6000.0,
            y: 200.0,
            width: 700.0,
            height: 900.0,
        };
        let os_moved = PixelRect {
            x: 1500.0,
            y: 80.0,
            width: 700.0,
            height: 900.0,
        };
        assert_eq!(
            decide_post_show_activation(
                Some((os_moved, 1.5)),
                Some((stale, 2.0)),
                &monitors,
                Some(0),
            ),
            PostShowActivation::PersistActual(frame_for_rect(os_moved, 1.5))
        );
        // Still off-screen after show: recover toward a target on a current
        // work area, not toward the stale pre-show coordinates.
        let recovery =
            decide_post_show_activation(Some((stale, 2.0)), Some((stale, 2.0)), &monitors, Some(0));
        let expected_target =
            activation_recovery_target(Some((stale, 2.0)), &monitors, Some(0)).unwrap();
        assert_eq!(recovery, PostShowActivation::Recover(expected_target));
        assert_ne!((expected_target.x, expected_target.y), (stale.x, stale.y));
        assert_eq!(
            decide_post_show_activation(None, None, &[], None),
            PostShowActivation::Fail("无法确定有效的显示器工作区".to_string())
        );
    }

    #[test]
    fn activation_recovery_aborts_during_exit_and_generation_cancels_stale_tasks() {
        let now = Instant::now();
        let monitors = vec![MonitorArea::new(0.0, 0.0, 1440.0, 900.0, 2.0)];
        let reachable = PixelRect {
            x: 200.0,
            y: 100.0,
            width: 700.0,
            height: 900.0,
        };
        let abort = activation_reachability_poll(
            now,
            now + Duration::from_millis(600),
            Duration::from_millis(20),
            Some((reachable, 2.0)),
            &monitors,
            true,
            false,
            true,
            None,
        );
        assert!(
            matches!(abort, ActivationWait::Ready(Err(ref error)) if error.contains("正在退出")),
            "{abort:?}"
        );

        let state = DesktopState::new(None, None, None);
        let old_generation = state.next_geometry_generation();
        assert!(state.is_current_geometry_generation(old_generation));
        let new_generation = state.next_geometry_generation();
        assert!(!state.is_current_geometry_generation(old_generation));
        assert!(state.is_current_geometry_generation(new_generation));
        state
            .activation_recovery_active
            .store(true, Ordering::SeqCst);
        {
            let _flag = ActivationRecoveryFlag {
                state: Arc::clone(&state),
            };
            assert!(state.activation_recovery_active.load(Ordering::SeqCst));
        }
        assert!(!state.activation_recovery_active.load(Ordering::SeqCst));
    }
    fn accept_user_window_event(
        state: &DesktopState,
        sample: (PixelRect, f64),
    ) -> Option<(WindowFrameState, u64)> {
        state.begin_user_window_gesture(TEST_MAIN_WINDOW_NUMBER, UserWindowGestureKind::Move);
        state.note_user_window_gesture_frame(
            TEST_MAIN_WINDOW_NUMBER,
            sample,
            UserWindowGestureFrameSource::UserDragInput,
        );
        let result = state.validated_window_event_geometry(Some(sample));
        state.complete_user_window_gesture(TEST_MAIN_WINDOW_NUMBER, Some(sample));
        result
    }

    fn complete_released_native_gesture(
        state: &DesktopState,
        kind: UserWindowGestureKind,
        live_frame: (PixelRect, f64),
        final_sample: (PixelRect, f64),
    ) {
        state.begin_user_window_gesture(TEST_MAIN_WINDOW_NUMBER, kind);
        state.note_user_window_gesture_frame(
            TEST_MAIN_WINDOW_NUMBER,
            live_frame,
            UserWindowGestureFrameSource::UserDragInput,
        );
        // The last real drag/resize notification of the operation arrives
        // before release; the corresponding Tao Moved/Resized readback may be
        // delivered only after mouse-up. The release snapshot matches it, but
        // does not create the final-frame evidence by itself.
        state.note_user_window_gesture_frame(
            TEST_MAIN_WINDOW_NUMBER,
            final_sample,
            UserWindowGestureFrameSource::UserDragInput,
        );
        match kind {
            UserWindowGestureKind::Resize => {
                state.complete_user_window_resize_gesture(
                    TEST_MAIN_WINDOW_NUMBER,
                    Some(final_sample),
                );
            }
            UserWindowGestureKind::Move => {
                state.complete_user_window_gesture(TEST_MAIN_WINDOW_NUMBER, Some(final_sample));
            }
        }
    }

    /// Waits for the background debounce thread to persist an expected frame.
    /// Polling rather than sleeping a fixed interval keeps the delayed-save
    /// path under test while tolerating scheduler delays on loaded runners.
    fn wait_for_persisted_frame(
        state: &DesktopState,
        settings_path: &std::path::Path,
        expected: &WindowFrameState,
    ) {
        let deadline = Instant::now() + Duration::from_secs(5);
        loop {
            let memory = state.settings.get().frame;
            let disk = SettingsStore::load(Some(settings_path.to_path_buf()))
                .get()
                .frame;
            if memory.as_ref() == Some(expected) && disk.as_ref() == Some(expected) {
                return;
            }
            if Instant::now() >= deadline {
                panic!(
                    "expected delayed geometry frame {expected:?} to persist; memory={memory:?}, disk={disk:?}"
                );
            }
            thread::sleep(Duration::from_millis(10));
        }
    }

    fn wait_for_pending_native_geometry_requests(state: &DesktopState) {
        let deadline = Instant::now() + Duration::from_secs(2);
        while !state.has_pending_native_geometry_requests() {
            if Instant::now() >= deadline {
                panic!("expected the recovery geometry request to be registered as pending");
            }
            thread::sleep(Duration::from_millis(5));
        }
    }

    #[derive(Clone)]
    struct TestGeometryState {
        rect: PixelRect,
        scale: f64,
        visible: bool,
        minimized: bool,
        monitors: Vec<MonitorArea>,
        primary: Option<usize>,
        apply_scale: f64,
        applied: Vec<PixelRect>,
    }

    impl TestGeometryState {
        fn new(rect: PixelRect, scale: f64) -> Self {
            Self {
                rect,
                scale,
                visible: true,
                minimized: false,
                monitors: vec![MonitorArea::new(0.0, 0.0, 1440.0, 900.0, 2.0)],
                primary: Some(0),
                apply_scale: 1.5,
                applied: Vec::new(),
            }
        }
    }

    struct TestActivationIo<'a> {
        window: &'a Arc<Mutex<TestGeometryState>>,
        read_observed: Option<mpsc::Sender<PixelRect>>,
        apply_gate: Option<mpsc::Receiver<()>>,
        apply_entered: Option<mpsc::Sender<()>>,
    }

    impl<'a> TestActivationIo<'a> {
        fn new(window: &'a Arc<Mutex<TestGeometryState>>) -> Self {
            Self {
                window,
                read_observed: None,
                apply_gate: None,
                apply_entered: None,
            }
        }
    }

    impl ActivationGeometryIo for TestActivationIo<'_> {
        fn read_actual(&mut self) -> Option<(PixelRect, f64)> {
            let window = self.window.lock().unwrap();
            if let Some(observed) = &self.read_observed {
                let _ = observed.send(window.rect);
            }
            Some((window.rect, window.scale))
        }

        fn is_visible(&mut self) -> bool {
            self.window.lock().unwrap().visible
        }

        fn is_minimized(&mut self) -> bool {
            self.window.lock().unwrap().minimized
        }

        fn monitors(&mut self) -> (Vec<MonitorArea>, Option<usize>) {
            let window = self.window.lock().unwrap();
            (window.monitors.clone(), window.primary)
        }

        fn apply(&mut self, target: &PixelRect) -> GeometryApplyResult {
            if let Some(entered) = self.apply_entered.take() {
                let _ = entered.send(());
            }
            if let Some(gate) = self.apply_gate.take() {
                let _ = gate.recv();
            }
            let mut window = self.window.lock().unwrap();
            let scale = window.apply_scale;
            window.applied.push(*target);
            window.rect = *target;
            window.scale = scale;
            GeometryApplyResult::default()
        }
    }

    struct DelayedRecoveryIo<'a> {
        window: &'a Arc<Mutex<TestGeometryState>>,
        applied: Arc<Mutex<Vec<PixelRect>>>,
        applied_tx: mpsc::Sender<()>,
    }

    impl ActivationGeometryIo for DelayedRecoveryIo<'_> {
        fn read_actual(&mut self) -> Option<(PixelRect, f64)> {
            let window = self.window.lock().unwrap();
            Some((window.rect, window.scale))
        }

        fn is_visible(&mut self) -> bool {
            self.window.lock().unwrap().visible
        }

        fn is_minimized(&mut self) -> bool {
            self.window.lock().unwrap().minimized
        }

        fn monitors(&mut self) -> (Vec<MonitorArea>, Option<usize>) {
            let window = self.window.lock().unwrap();
            (window.monitors.clone(), window.primary)
        }

        fn apply(&mut self, target: &PixelRect) -> GeometryApplyResult {
            self.applied.lock().unwrap().push(*target);
            let _ = self.applied_tx.send(());
            GeometryApplyResult::default()
        }
    }

    #[test]
    fn activation_adoption_invalidates_queued_old_task_before_it_applies_or_persists() {
        let directory = tempfile::tempdir().unwrap();
        let settings_path = directory.path().join("settings.json");
        let state = DesktopState::new(Some(settings_path.clone()), None, None);
        let safe_rect = PixelRect {
            x: 120.0,
            y: 100.0,
            width: 700.0,
            height: 900.0,
        };
        let old_target = PixelRect {
            x: 6000.0,
            y: 100.0,
            width: 700.0,
            height: 900.0,
        };
        let initial = frame_for_rect(
            PixelRect {
                x: 40.0,
                y: 40.0,
                width: 700.0,
                height: 900.0,
            },
            2.0,
        );
        state.geometry.flush_frame(initial.clone());
        let shared = Arc::new(Mutex::new(TestGeometryState::new(safe_rect, 2.0)));
        let old_applied = Arc::new(AtomicBool::new(false));
        let (old_generation, old_activity) = register_geometry_task(&state);
        let (ready_tx, ready_rx) = mpsc::channel();
        let (start_tx, start_rx) = mpsc::sync_channel::<()>(0);
        let old_state = Arc::clone(&state);
        let old_window = Arc::clone(&shared);
        let old_flag = Arc::clone(&old_applied);
        let (old_done_tx, old_done_rx) = mpsc::channel();
        let old_handle = thread::spawn(move || {
            let _activity = old_activity;
            ready_tx.send(()).unwrap();
            let _ = start_rx.recv();
            let result = run_geometry_task_with(
                &old_state,
                &old_target,
                old_generation,
                || {
                    old_flag.store(true, Ordering::SeqCst);
                    GeometryApplyResult::default()
                },
                || {
                    let window = old_window.lock().unwrap();
                    Some((window.rect, window.scale))
                },
            );
            let _ = old_done_tx.send(result);
        });
        ready_rx.recv_timeout(Duration::from_secs(2)).unwrap();
        // The old task is queued and paused before submission. Activation
        // adopts the system-restored actual geometry and invalidates it.
        let GeometryAdoption::Coordinate(Some(adopted_generation)) =
            try_adopt_geometry_for_activation(&state, None)
        else {
            panic!("active old task must move activation adoption to coordination");
        };
        let mut io = TestActivationIo::new(&shared);
        let result = run_activation_geometry_coordination(
            &mut io,
            &state,
            adopted_generation,
            ActivationGeometryPlan::AdoptActual {
                fallback_target: Some(safe_rect),
            },
            true,
        );
        assert_eq!(result, Ok(ActivationReport { focused: true }));
        let actual_frame = frame_for_rect(safe_rect, 2.0);
        assert_eq!(state.settings.get().frame, Some(actual_frame.clone()));

        // Release the old task now; it must observe the newer generation
        // before submission and never apply or persist its stale target.
        start_tx.send(()).unwrap();
        assert_eq!(
            old_done_rx.recv_timeout(Duration::from_secs(2)).unwrap(),
            Ok(())
        );
        old_handle.join().unwrap();
        assert!(!old_applied.load(Ordering::SeqCst));
        assert!(shared.lock().unwrap().applied.is_empty());
        assert_eq!(shared.lock().unwrap().rect, safe_rect);
        assert_eq!(state.settings.get().frame, Some(actual_frame.clone()));
        assert_eq!(
            SettingsStore::load(Some(settings_path)).get().frame,
            Some(actual_frame)
        );
    }

    #[test]
    fn activation_adoption_waits_for_submitted_old_request_and_persists_final_actual_dpi() {
        let directory = tempfile::tempdir().unwrap();
        let settings_path = directory.path().join("settings.json");
        let state = DesktopState::new(Some(settings_path.clone()), None, None);
        let safe_rect = PixelRect {
            x: 120.0,
            y: 100.0,
            width: 700.0,
            height: 900.0,
        };
        let old_target = PixelRect {
            x: 6000.0,
            y: 100.0,
            width: 700.0,
            height: 900.0,
        };
        let initial = frame_for_rect(
            PixelRect {
                x: 40.0,
                y: 40.0,
                width: 700.0,
                height: 900.0,
            },
            2.0,
        );
        state.geometry.flush_frame(initial.clone());
        let shared = Arc::new(Mutex::new(TestGeometryState::new(safe_rect, 2.0)));
        let (old_generation, old_activity) = register_geometry_task(&state);
        let (apply_started_tx, apply_started_rx) = mpsc::channel();
        let (old_done_tx, old_done_rx) = mpsc::channel();
        let old_state = Arc::clone(&state);
        let old_window = Arc::clone(&shared);
        let old_apply_count = Arc::new(AtomicU64::new(0));
        let old_count = Arc::clone(&old_apply_count);
        let old_handle = thread::spawn(move || {
            let _activity = old_activity;
            let result = run_geometry_task_with(
                &old_state,
                &old_target,
                old_generation,
                || {
                    old_count.fetch_add(1, Ordering::SeqCst);
                    let _ = apply_started_tx.send(());
                    GeometryApplyResult::default()
                },
                || {
                    let window = old_window.lock().unwrap();
                    Some((window.rect, window.scale))
                },
            );
            let _ = old_done_tx.send(result);
        });
        apply_started_rx
            .recv_timeout(Duration::from_secs(2))
            .expect("old task native request submitted");
        let adopted_generation = match try_adopt_geometry_for_activation(&state, None) {
            GeometryAdoption::Coordinate(Some(generation)) => generation,
            GeometryAdoption::Coordinate(None) => {
                let _gate = lock_geometry_gate(&state);
                state.next_geometry_generation()
            }
            GeometryAdoption::Fast => {
                panic!("submitted old task must move activation adoption to coordination")
            }
        };
        let (apply_entered_tx, apply_entered_rx) = mpsc::channel();
        let (apply_release_tx, apply_release_rx) = mpsc::channel::<()>();
        let coordinator_state = Arc::clone(&state);
        let coordinator_window = Arc::clone(&shared);
        let (result_tx, result_rx) = mpsc::channel();
        let coordinator_handle = thread::spawn(move || {
            let mut io = TestActivationIo {
                window: &coordinator_window,
                read_observed: None,
                apply_gate: Some(apply_release_rx),
                apply_entered: Some(apply_entered_tx),
            };
            let result = run_activation_geometry_coordination(
                &mut io,
                &coordinator_state,
                adopted_generation,
                ActivationGeometryPlan::AdoptActual {
                    fallback_target: Some(safe_rect),
                },
                true,
            );
            let _ = result_tx.send(result);
        });

        // The old native request is still submitted/in flight; no success
        // acknowledgement may be produced yet.
        thread::sleep(Duration::from_millis(60));
        assert!(
            result_rx.try_recv().is_err(),
            "activation ack must wait for the old native operation to settle"
        );

        // Deliver the late native event for the old target and its old DPI.
        let late_event_at = Instant::now();
        {
            let mut window = shared.lock().unwrap();
            window.rect = old_target;
            window.scale = 1.0;
        }
        state.notify_geometry_event();

        apply_entered_rx
            .recv_timeout(Duration::from_secs(2))
            .expect("coordinator reaches its final fallback apply");
        assert_eq!(
            old_done_rx.recv_timeout(Duration::from_secs(2)).unwrap(),
            Ok(())
        );
        old_handle.join().unwrap();
        assert_eq!(old_apply_count.load(Ordering::SeqCst), 1);

        // The stale task must not have persisted the late old frame; the
        // coordinator is paused before applying the restored work-area target.
        assert_eq!(state.settings.get().frame, Some(initial.clone()));
        assert_eq!(
            SettingsStore::load(Some(settings_path.clone())).get().frame,
            Some(initial.clone())
        );

        apply_release_tx.send(()).unwrap();
        let result = result_rx
            .recv_timeout(Duration::from_secs(2))
            .expect("coordinator result");
        assert_eq!(result, Ok(ActivationReport { focused: true }));
        assert!(
            Instant::now() >= late_event_at,
            "ack must not precede the final reachability confirmation after the late event"
        );
        coordinator_handle.join().unwrap();

        let final_frame = frame_for_rect(safe_rect, 1.5);
        assert_eq!(state.settings.get().frame, Some(final_frame.clone()));
        assert_eq!(
            SettingsStore::load(Some(settings_path)).get().frame,
            Some(final_frame)
        );
        let final_window = shared.lock().unwrap();
        assert_eq!(final_window.rect, safe_rect);
        assert_eq!(final_window.scale, 1.5);
        assert_eq!(final_window.applied, vec![safe_rect]);
    }

    #[test]
    fn activation_adoption_does_not_block_ui_while_old_geometry_gate_is_held() {
        let state = DesktopState::new(None, None, None);
        let (_, activity) = register_geometry_task(&state);
        let gate = lock_geometry_gate(&state);
        let started = Instant::now();
        let adoption = try_adopt_geometry_for_activation(&state, None);
        assert_eq!(adoption, GeometryAdoption::Coordinate(None));
        assert!(
            started.elapsed() < Duration::from_millis(100),
            "main-thread adoption must not wait for a busy geometry gate"
        );
        drop(gate);
        drop(activity);
    }

    #[test]
    fn activation_adoption_refuses_success_until_late_old_request_after_settle_cap_finishes() {
        let directory = tempfile::tempdir().unwrap();
        let settings_path = directory.path().join("settings.json");
        let state = DesktopState::new(Some(settings_path.clone()), None, None);
        let safe_rect = PixelRect {
            x: 120.0,
            y: 100.0,
            width: 700.0,
            height: 900.0,
        };
        let old_target = PixelRect {
            x: 6000.0,
            y: 100.0,
            width: 700.0,
            height: 900.0,
        };
        let initial = frame_for_rect(
            PixelRect {
                x: 40.0,
                y: 40.0,
                width: 700.0,
                height: 900.0,
            },
            2.0,
        );
        state.geometry.flush_frame(initial.clone());
        let shared = Arc::new(Mutex::new(TestGeometryState::new(safe_rect, 2.0)));
        let (old_generation, old_activity) = register_geometry_task(&state);
        let (apply_started_tx, apply_started_rx) = mpsc::channel();
        let (old_done_tx, old_done_rx) = mpsc::channel();
        let old_state = Arc::clone(&state);
        let old_window = Arc::clone(&shared);
        let old_apply_count = Arc::new(AtomicU64::new(0));
        let old_count = Arc::clone(&old_apply_count);
        let old_handle = thread::spawn(move || {
            let _activity = old_activity;
            let result = run_geometry_task_with(
                &old_state,
                &old_target,
                old_generation,
                || {
                    old_count.fetch_add(1, Ordering::SeqCst);
                    let _ = apply_started_tx.send(());
                    GeometryApplyResult::default()
                },
                || {
                    let window = old_window.lock().unwrap();
                    Some((window.rect, window.scale))
                },
            );
            let _ = old_done_tx.send(result);
        });
        apply_started_rx
            .recv_timeout(Duration::from_secs(2))
            .expect("old native request submitted");
        let adopted_generation = match try_adopt_geometry_for_activation(&state, None) {
            GeometryAdoption::Coordinate(Some(generation)) => generation,
            GeometryAdoption::Coordinate(None) => {
                let _gate = lock_geometry_gate(&state);
                state.next_geometry_generation()
            }
            GeometryAdoption::Fast => panic!("submitted old task must coordinate"),
        };

        // Let the old worker reach its settle cap before starting the
        // coordinator's separate deadline. Worker exit leaves the native
        // request pending even though the current frame is reachable.
        assert_eq!(
            old_done_rx.recv_timeout(Duration::from_secs(2)).unwrap(),
            Ok(())
        );
        old_handle.join().unwrap();
        assert!(state.has_pending_native_geometry_requests());

        let (read_observed_tx, read_observed_rx) = mpsc::channel();
        let (apply_entered_tx, apply_entered_rx) = mpsc::channel();
        let (apply_release_tx, apply_release_rx) = mpsc::channel::<()>();
        let coordinator_state = Arc::clone(&state);
        let coordinator_window = Arc::clone(&shared);
        let (result_tx, result_rx) = mpsc::channel();
        let coordinator_handle = thread::spawn(move || {
            let mut io = TestActivationIo {
                window: &coordinator_window,
                read_observed: Some(read_observed_tx),
                apply_gate: Some(apply_release_rx),
                apply_entered: Some(apply_entered_tx),
            };
            let result = run_activation_geometry_coordination(
                &mut io,
                &coordinator_state,
                adopted_generation,
                ActivationGeometryPlan::AdoptActual {
                    fallback_target: Some(safe_rect),
                },
                true,
            );
            let _ = result_tx.send(result);
        });

        // Observe repeated reachable readbacks before releasing the old effect.
        for _ in 0..2 {
            assert_eq!(
                read_observed_rx
                    .recv_timeout(Duration::from_secs(2))
                    .unwrap(),
                safe_rect
            );
        }
        assert_eq!(
            result_rx.try_recv(),
            Err(mpsc::TryRecvError::Empty),
            "old worker exit at the settle cap must not permit activation success"
        );
        assert_eq!(state.settings.get().frame, Some(initial.clone()));
        assert!(shared.lock().unwrap().applied.is_empty());

        // Deliver the old native effect only after the 300 ms cap: the old
        // request moves the window off-screen and changes DPI to 1.0.
        {
            let mut window = shared.lock().unwrap();
            window.rect = old_target;
            window.scale = 1.0;
        }
        state.notify_geometry_event();
        apply_entered_rx
            .recv_timeout(Duration::from_secs(2))
            .expect("coordinator recovers only after the old effect is confirmed");
        assert_eq!(
            result_rx.try_recv(),
            Err(mpsc::TryRecvError::Empty),
            "activation ack must wait for final recovery confirmation"
        );
        assert_eq!(state.settings.get().frame, Some(initial.clone()));
        apply_release_tx.send(()).unwrap();

        let result = result_rx
            .recv_timeout(Duration::from_secs(2))
            .expect("coordinator result");
        assert_eq!(result, Ok(ActivationReport { focused: true }));
        coordinator_handle.join().unwrap();
        let final_frame = frame_for_rect(safe_rect, 1.5);
        assert_eq!(state.settings.get().frame, Some(final_frame.clone()));
        assert_eq!(
            SettingsStore::load(Some(settings_path)).get().frame,
            Some(final_frame)
        );
        let final_window = shared.lock().unwrap();
        assert_eq!(final_window.rect, safe_rect);
        assert_eq!(final_window.scale, 1.5);
        assert_eq!(final_window.applied, vec![safe_rect]);
        assert_eq!(old_apply_count.load(Ordering::SeqCst), 1);
    }

    #[test]
    fn activation_adoption_fails_if_old_request_never_confirms_and_late_event_keeps_settings() {
        let directory = tempfile::tempdir().unwrap();
        let settings_path = directory.path().join("settings.json");
        let state = DesktopState::new(Some(settings_path.clone()), None, None);
        let safe_rect = PixelRect {
            x: 120.0,
            y: 100.0,
            width: 700.0,
            height: 900.0,
        };
        let old_target = PixelRect {
            x: 6000.0,
            y: 100.0,
            width: 700.0,
            height: 900.0,
        };
        let initial = frame_for_rect(
            PixelRect {
                x: 40.0,
                y: 40.0,
                width: 700.0,
                height: 900.0,
            },
            2.0,
        );
        state.geometry.flush_frame(initial.clone());
        let shared = Arc::new(Mutex::new(TestGeometryState::new(safe_rect, 2.0)));
        let (old_generation, old_activity) = register_geometry_task(&state);
        let (apply_started_tx, apply_started_rx) = mpsc::channel();
        let (old_done_tx, old_done_rx) = mpsc::channel();
        let old_state = Arc::clone(&state);
        let old_window = Arc::clone(&shared);
        let old_handle = thread::spawn(move || {
            let _activity = old_activity;
            let result = run_geometry_task_with(
                &old_state,
                &old_target,
                old_generation,
                || {
                    let _ = apply_started_tx.send(());
                    GeometryApplyResult::default()
                },
                || {
                    let window = old_window.lock().unwrap();
                    Some((window.rect, window.scale))
                },
            );
            let _ = old_done_tx.send(result);
        });
        apply_started_rx
            .recv_timeout(Duration::from_secs(2))
            .expect("old native request submitted");
        let adopted_generation = match try_adopt_geometry_for_activation(&state, None) {
            GeometryAdoption::Coordinate(Some(generation)) => generation,
            GeometryAdoption::Coordinate(None) => {
                let _gate = lock_geometry_gate(&state);
                state.next_geometry_generation()
            }
            GeometryAdoption::Fast => panic!("submitted old task must coordinate"),
        };
        let started = Instant::now();
        let coordinator_state = Arc::clone(&state);
        let coordinator_window = Arc::clone(&shared);
        let (result_tx, result_rx) = mpsc::channel();
        let coordinator_handle = thread::spawn(move || {
            let mut io = TestActivationIo::new(&coordinator_window);
            let result = run_activation_geometry_coordination(
                &mut io,
                &coordinator_state,
                adopted_generation,
                ActivationGeometryPlan::AdoptActual {
                    fallback_target: Some(safe_rect),
                },
                true,
            );
            let _ = result_tx.send(result);
        });

        // The window stays visible and reachable the entire time, but the
        // old native request never produces a confirming readback. The old
        // worker exits at its cap; activation must still fail explicitly at
        // its bounded deadline instead of acknowledging the transient frame.
        let result = result_rx
            .recv_timeout(Duration::from_secs(2))
            .expect("coordinator result");
        let elapsed = started.elapsed();
        assert!(
            matches!(&result, Err(error) if error.contains("旧的窗口几何请求")),
            "expected explicit unresolved-old-request failure, got {result:?}"
        );
        assert!(
            elapsed >= Duration::from_millis(450),
            "activation must wait for the bounded confirmation window, elapsed {elapsed:?}"
        );
        assert!(
            elapsed < Duration::from_millis(1_500),
            "activation failure must remain bounded, elapsed {elapsed:?}"
        );
        coordinator_handle.join().unwrap();
        assert_eq!(
            old_done_rx.recv_timeout(Duration::from_secs(2)).unwrap(),
            Ok(())
        );
        old_handle.join().unwrap();
        assert_eq!(state.settings.get().frame, Some(initial.clone()));
        assert_eq!(
            SettingsStore::load(Some(settings_path.clone())).get().frame,
            Some(initial.clone())
        );
        assert!(shared.lock().unwrap().applied.is_empty());

        // A late event for the old request after the failed activation must
        // not overwrite the last confirmed persisted position or DPI.
        {
            let mut window = shared.lock().unwrap();
            window.rect = old_target;
            window.scale = 1.0;
        }
        state.notify_geometry_event();
        thread::sleep(Duration::from_millis(60));
        assert_eq!(state.settings.get().frame, Some(initial.clone()));
        assert_eq!(
            SettingsStore::load(Some(settings_path)).get().frame,
            Some(initial)
        );
    }

    #[test]
    fn recovery_request_waits_at_alternate_reachable_frame_until_target_is_confirmed() {
        let directory = tempfile::tempdir().unwrap();
        let settings_path = directory.path().join("settings.json");
        let state = DesktopState::new(Some(settings_path.clone()), None, None);
        let offscreen = PixelRect {
            x: 6000.0,
            y: 100.0,
            width: 700.0,
            height: 900.0,
        };
        let target = PixelRect {
            x: 120.0,
            y: 100.0,
            width: 700.0,
            height: 900.0,
        };
        let alternate = PixelRect {
            x: 360.0,
            y: 220.0,
            width: 720.0,
            height: 920.0,
        };
        let initial = frame_for_rect(offscreen, 2.0);
        state.geometry.flush_frame(initial.clone());
        let shared = Arc::new(Mutex::new(TestGeometryState::new(offscreen, 2.0)));
        let applied = Arc::new(Mutex::new(Vec::new()));
        let (applied_tx, applied_rx) = mpsc::channel();
        let generation = state.next_geometry_generation();
        let coordinator_state = Arc::clone(&state);
        let coordinator_window = Arc::clone(&shared);
        let coordinator_applied = Arc::clone(&applied);
        let (result_tx, result_rx) = mpsc::channel();
        let handle = thread::spawn(move || {
            let mut io = DelayedRecoveryIo {
                window: &coordinator_window,
                applied: coordinator_applied,
                applied_tx,
            };
            let result = run_activation_geometry_coordination(
                &mut io,
                &coordinator_state,
                generation,
                ActivationGeometryPlan::AdoptActual {
                    fallback_target: Some(target),
                },
                true,
            );
            let _ = result_tx.send(result);
        });
        applied_rx
            .recv_timeout(Duration::from_secs(2))
            .expect("recovery request submitted");
        wait_for_pending_native_geometry_requests(&state);
        assert_eq!(*applied.lock().unwrap(), vec![target]);
        assert!(state.has_pending_native_geometry_requests());

        // The system moves the window to another valid position B before the
        // application's recovery target A takes effect. B is reachable, but
        // the submitted recovery request is still unconfirmed: no ack and no
        // persistence may use B.
        {
            let mut window = shared.lock().unwrap();
            window.rect = alternate;
            window.scale = 1.5;
        }
        state.notify_geometry_event();
        thread::sleep(Duration::from_millis(90));
        assert!(
            result_rx.try_recv().is_err(),
            "alternate reachable frame must not acknowledge an unconfirmed recovery request"
        );
        assert!(state.has_pending_native_geometry_requests());
        assert_eq!(state.settings.get().frame, Some(initial.clone()));
        assert_eq!(
            SettingsStore::load(Some(settings_path.clone())).get().frame,
            Some(initial.clone())
        );

        // Only after A actually takes effect and is read back may activation
        // succeed and save the final actual frame/DPI.
        {
            let mut window = shared.lock().unwrap();
            window.rect = target;
            window.scale = 1.25;
        }
        state.notify_geometry_event();
        let result = result_rx
            .recv_timeout(Duration::from_secs(2))
            .expect("coordinator result");
        assert_eq!(result, Ok(ActivationReport { focused: true }));
        handle.join().unwrap();
        let final_frame = frame_for_rect(target, 1.25);
        assert_eq!(state.settings.get().frame, Some(final_frame.clone()));
        assert_eq!(
            SettingsStore::load(Some(settings_path)).get().frame,
            Some(final_frame)
        );
        assert_eq!(*applied.lock().unwrap(), vec![target]);
    }

    #[test]
    fn recovery_request_never_confirmed_fails_bounded_and_blocks_fast_activation() {
        let directory = tempfile::tempdir().unwrap();
        let settings_path = directory.path().join("settings.json");
        let state = DesktopState::new(Some(settings_path.clone()), None, None);
        let offscreen = PixelRect {
            x: 6000.0,
            y: 100.0,
            width: 700.0,
            height: 900.0,
        };
        let target = PixelRect {
            x: 120.0,
            y: 100.0,
            width: 700.0,
            height: 900.0,
        };
        let alternate = PixelRect {
            x: 360.0,
            y: 220.0,
            width: 720.0,
            height: 920.0,
        };
        let initial = frame_for_rect(offscreen, 2.0);
        state.geometry.flush_frame(initial.clone());
        let shared = Arc::new(Mutex::new(TestGeometryState::new(offscreen, 2.0)));
        let applied = Arc::new(Mutex::new(Vec::new()));
        let (applied_tx, applied_rx) = mpsc::channel();
        let generation = state.next_geometry_generation();
        let started = Instant::now();
        let coordinator_state = Arc::clone(&state);
        let coordinator_window = Arc::clone(&shared);
        let coordinator_applied = Arc::clone(&applied);
        let (result_tx, result_rx) = mpsc::channel();
        let handle = thread::spawn(move || {
            let mut io = DelayedRecoveryIo {
                window: &coordinator_window,
                applied: coordinator_applied,
                applied_tx,
            };
            let result = run_activation_geometry_coordination(
                &mut io,
                &coordinator_state,
                generation,
                ActivationGeometryPlan::AdoptActual {
                    fallback_target: Some(target),
                },
                true,
            );
            let _ = result_tx.send(result);
        });
        applied_rx
            .recv_timeout(Duration::from_secs(2))
            .expect("recovery request submitted");
        wait_for_pending_native_geometry_requests(&state);
        // The window stays at another reachable frame B, while A never
        // produces confirming readback or cancellation evidence.
        {
            let mut window = shared.lock().unwrap();
            window.rect = alternate;
            window.scale = 1.5;
        }
        state.notify_geometry_event();
        let result = result_rx
            .recv_timeout(Duration::from_secs(2))
            .expect("coordinator result");
        let elapsed = started.elapsed();
        assert!(
            matches!(&result, Err(error) if error.contains("恢复请求未在时限内确认完成")),
            "expected explicit unconfirmed recovery request failure, got {result:?}"
        );
        assert!(elapsed >= Duration::from_millis(450), "{elapsed:?}");
        assert!(elapsed < Duration::from_millis(1_500), "{elapsed:?}");
        handle.join().unwrap();
        assert!(
            state.has_pending_native_geometry_requests(),
            "unconfirmed recovery request must stay tracked after failure"
        );
        assert_eq!(state.settings.get().frame, Some(initial.clone()));
        assert_eq!(
            SettingsStore::load(Some(settings_path)).get().frame,
            Some(initial)
        );
        assert_eq!(*applied.lock().unwrap(), vec![target]);
        // A later activation cannot take the synchronous Fast path because
        // the unconfirmed recovery request is still recorded.
        let adoption = try_adopt_geometry_for_activation(&state, None);
        assert!(
            matches!(adoption, GeometryAdoption::Coordinate(_)),
            "pending recovery request must force coordination, got {adoption:?}"
        );
    }

    #[test]
    fn late_window_events_after_failure_do_not_overwrite_confirmed_settings_but_manual_saves() {
        let directory = tempfile::tempdir().unwrap();
        let settings_path = directory.path().join("settings.json");
        let state = DesktopState::new(Some(settings_path.clone()), None, None);
        let confirmed_rect = PixelRect {
            x: 40.0,
            y: 40.0,
            width: 700.0,
            height: 900.0,
        };
        let initial = frame_for_rect(confirmed_rect, 2.0);
        state.geometry.flush_frame(initial.clone());
        let old_target = PixelRect {
            x: 6000.0,
            y: 100.0,
            width: 700.0,
            height: 900.0,
        };
        let old_sample = (old_target, 1.0);
        let old_request = state
            .register_native_geometry_request(&old_target, &GeometryApplyResult::default())
            .expect("old request tracked");

        // Simulate activation failure/supersede invalidating prior queued
        // event readbacks, then deliver production Moved/Resized readbacks at
        // the old off-screen geometry and DPI.
        state.invalidate_geometry_event_frames();
        assert!(state.validated_event_geometry(Some(old_sample)).is_none());
        assert!(!state.is_native_geometry_request_pending(old_request));
        assert!(state.validated_event_geometry(Some(old_sample)).is_none());
        sync_persist_geometry_sample(&state, Some(old_sample));
        assert_eq!(state.settings.get().frame, Some(initial.clone()));
        assert_eq!(
            SettingsStore::load(Some(settings_path.clone())).get().frame,
            Some(initial.clone())
        );

        // An old readback enqueued before failure is dropped when the event
        // epoch is invalidated, including when the daemon reaches its
        // delayed-save deadline.
        let stale_queued = frame_for_rect(
            PixelRect {
                x: 2400.0,
                y: 180.0,
                width: 700.0,
                height: 900.0,
            },
            1.25,
        );
        let stale_epoch = state.current_geometry_event_epoch();
        state.geometry.queue_event(stale_queued, stale_epoch);
        state.invalidate_geometry_event_frames();
        thread::sleep(Duration::from_millis(320));
        assert_eq!(state.settings.get().frame, Some(initial.clone()));
        assert_eq!(
            SettingsStore::load(Some(settings_path.clone())).get().frame,
            Some(initial.clone())
        );

        // Close/exit force-refresh path must also reject the stale readback
        // and drop any already queued invalid frame.
        let epoch_before_close = state.current_geometry_event_epoch();
        state.geometry.queue_event(
            frame_for_rect(
                PixelRect {
                    x: 2800.0,
                    y: 210.0,
                    width: 700.0,
                    height: 900.0,
                },
                1.0,
            ),
            epoch_before_close,
        );
        state.invalidate_geometry_event_frames();
        sync_persist_geometry_sample(&state, Some(old_sample));
        assert_eq!(state.settings.get().frame, Some(initial.clone()));
        assert_eq!(
            SettingsStore::load(Some(settings_path.clone())).get().frame,
            Some(initial)
        );

        // A normal manual move/resize with new geometry is accepted, saved
        // after the debounce delay, and survives restart readback.
        let manual_rect = PixelRect {
            x: 333.0,
            y: 222.0,
            width: 800.0,
            height: 950.0,
        };
        let (manual_frame, manual_epoch) = accept_user_window_event(&state, (manual_rect, 1.5))
            .expect("normal manual geometry accepted");
        state
            .geometry
            .queue_event(manual_frame.clone(), manual_epoch);
        wait_for_persisted_frame(&state, &settings_path, &manual_frame);
        assert_eq!(state.settings.get().frame, Some(manual_frame.clone()));
        assert_eq!(
            SettingsStore::load(Some(settings_path.clone())).get().frame,
            Some(manual_frame)
        );

        // A subsequent manual resize committed through close/exit force-refresh
        // is also saved immediately.
        let manual_rect_2 = PixelRect {
            x: 444.0,
            y: 250.0,
            width: 820.0,
            height: 930.0,
        };
        sync_persist_geometry_sample(&state, Some((manual_rect_2, 2.0)));
        let manual_frame_2 = frame_for_rect(manual_rect_2, 2.0);
        assert_eq!(state.settings.get().frame, Some(manual_frame_2.clone()));
        assert_eq!(
            SettingsStore::load(Some(settings_path)).get().frame,
            Some(manual_frame_2)
        );
    }

    #[test]
    fn newer_request_confirmation_keeps_older_pending_and_saves_only_final_reachable_frame() {
        let directory = tempfile::tempdir().unwrap();
        let settings_path = directory.path().join("settings.json");
        let state = DesktopState::new(Some(settings_path.clone()), None, None);
        let old_target = PixelRect {
            x: 6000.0,
            y: 100.0,
            width: 700.0,
            height: 900.0,
        };
        let newer_target = PixelRect {
            x: 360.0,
            y: 200.0,
            width: 720.0,
            height: 900.0,
        };
        let fallback = PixelRect {
            x: 120.0,
            y: 100.0,
            width: 700.0,
            height: 900.0,
        };
        let initial = frame_for_rect(
            PixelRect {
                x: 40.0,
                y: 40.0,
                width: 700.0,
                height: 900.0,
            },
            2.0,
        );
        state.geometry.flush_frame(initial.clone());
        let old_request = state
            .register_native_geometry_request(&old_target, &GeometryApplyResult::default())
            .unwrap();
        let newer_request = state
            .register_native_geometry_request(&newer_target, &GeometryApplyResult::default())
            .unwrap();
        // Only B's completion readback arrives first; the window is at a
        // reachable position and B is confirmed, but A remains pending.
        let shared = Arc::new(Mutex::new(TestGeometryState::new(newer_target, 2.0)));
        let generation = state.next_geometry_generation();
        let coordinator_state = Arc::clone(&state);
        let coordinator_window = Arc::clone(&shared);
        let (result_tx, result_rx) = mpsc::channel();
        let handle = thread::spawn(move || {
            let mut io = TestActivationIo::new(&coordinator_window);
            let result = run_activation_geometry_coordination(
                &mut io,
                &coordinator_state,
                generation,
                ActivationGeometryPlan::AdoptActual {
                    fallback_target: Some(fallback),
                },
                true,
            );
            let _ = result_tx.send(result);
        });
        let wait_until = Instant::now() + Duration::from_secs(1);
        while state.is_native_geometry_request_pending(newer_request) && Instant::now() < wait_until
        {
            thread::sleep(Duration::from_millis(5));
        }
        assert!(!state.is_native_geometry_request_pending(newer_request));
        assert!(
            state.is_native_geometry_request_pending(old_request),
            "confirming newer B must not clear older A"
        );
        thread::sleep(Duration::from_millis(80));
        assert!(
            result_rx.try_recv().is_err(),
            "activation must not succeed while A can still change the window"
        );
        assert_eq!(state.settings.get().frame, Some(initial.clone()));
        assert!(shared.lock().unwrap().applied.is_empty());

        // A arrives late and moves the window off-screen with an old DPI;
        // only after A ends and the window is recovered/re-read may
        // activation succeed with the final actual geometry/DPI.
        {
            let mut window = shared.lock().unwrap();
            window.rect = old_target;
            window.scale = 1.0;
        }
        state.notify_geometry_event();
        let result = result_rx
            .recv_timeout(Duration::from_secs(2))
            .expect("coordinator result");
        assert_eq!(result, Ok(ActivationReport { focused: true }));
        handle.join().unwrap();
        assert!(!state.is_native_geometry_request_pending(old_request));
        assert!(!state.is_native_geometry_request_pending(newer_request));
        let final_frame = frame_for_rect(fallback, 1.5);
        let final_window = shared.lock().unwrap();
        assert_eq!(final_window.rect, fallback);
        assert_eq!(final_window.scale, 1.5);
        assert_eq!(final_window.applied, vec![fallback]);
        drop(final_window);
        assert_eq!(state.settings.get().frame, Some(final_frame.clone()));
        assert_eq!(
            SettingsStore::load(Some(settings_path)).get().frame,
            Some(final_frame)
        );
    }

    #[test]
    fn older_request_never_confirmed_fails_activation_even_after_newer_confirms_and_window_reachable(
    ) {
        let directory = tempfile::tempdir().unwrap();
        let settings_path = directory.path().join("settings.json");
        let state = DesktopState::new(Some(settings_path.clone()), None, None);
        let old_target = PixelRect {
            x: 6000.0,
            y: 100.0,
            width: 700.0,
            height: 900.0,
        };
        let newer_target = PixelRect {
            x: 360.0,
            y: 200.0,
            width: 720.0,
            height: 900.0,
        };
        let initial = frame_for_rect(
            PixelRect {
                x: 40.0,
                y: 40.0,
                width: 700.0,
                height: 900.0,
            },
            2.0,
        );
        state.geometry.flush_frame(initial.clone());
        let old_request = state
            .register_native_geometry_request(&old_target, &GeometryApplyResult::default())
            .unwrap();
        let newer_request = state
            .register_native_geometry_request(&newer_target, &GeometryApplyResult::default())
            .unwrap();
        let shared = Arc::new(Mutex::new(TestGeometryState::new(newer_target, 2.0)));
        let generation = state.next_geometry_generation();
        let started = Instant::now();
        let coordinator_state = Arc::clone(&state);
        let coordinator_window = Arc::clone(&shared);
        let (result_tx, result_rx) = mpsc::channel();
        let handle = thread::spawn(move || {
            let mut io = TestActivationIo::new(&coordinator_window);
            let result = run_activation_geometry_coordination(
                &mut io,
                &coordinator_state,
                generation,
                ActivationGeometryPlan::AdoptActual {
                    fallback_target: Some(newer_target),
                },
                true,
            );
            let _ = result_tx.send(result);
        });
        let result = result_rx
            .recv_timeout(Duration::from_secs(2))
            .expect("coordinator result");
        let elapsed = started.elapsed();
        assert!(
            matches!(&result, Err(error) if error.contains("旧的窗口几何请求")),
            "expected unresolved older request failure, got {result:?}"
        );
        assert!(elapsed >= Duration::from_millis(450), "{elapsed:?}");
        assert!(elapsed < Duration::from_millis(1_500), "{elapsed:?}");
        handle.join().unwrap();
        assert!(!state.is_native_geometry_request_pending(newer_request));
        assert!(
            state.is_native_geometry_request_pending(old_request),
            "unconfirmed older request must stay tracked after failure"
        );
        assert_eq!(state.settings.get().frame, Some(initial.clone()));
        assert_eq!(
            SettingsStore::load(Some(settings_path)).get().frame,
            Some(initial)
        );
        assert!(shared.lock().unwrap().applied.is_empty());
        let adoption =
            try_adopt_geometry_for_activation(&state, Some(&frame_for_rect(newer_target, 2.0)));
        assert!(
            matches!(adoption, GeometryAdoption::Coordinate(_)),
            "pending A must prevent fast activation, got {adoption:?}"
        );
    }

    #[test]
    fn cancelled_or_confirmed_request_does_not_block_normal_activation() {
        let directory = tempfile::tempdir().unwrap();
        let settings_path = directory.path().join("settings.json");
        let state = DesktopState::new(Some(settings_path.clone()), None, None);
        let reachable = PixelRect {
            x: 120.0,
            y: 100.0,
            width: 700.0,
            height: 900.0,
        };
        let old_target = PixelRect {
            x: 6000.0,
            y: 100.0,
            width: 700.0,
            height: 900.0,
        };
        // Both API calls failed: the native request is cancelled at submission
        // and must not be tracked as pending.
        let cancelled = GeometryApplyResult {
            size_error: Some("已取消".to_string()),
            position_error: Some("已取消".to_string()),
        };
        assert!(state
            .register_native_geometry_request(&old_target, &cancelled)
            .is_none());
        assert!(!state.has_pending_native_geometry_requests());
        let shared = Arc::new(Mutex::new(TestGeometryState::new(reachable, 2.0)));
        let generation = state.next_geometry_generation();
        let started = Instant::now();
        let mut io = TestActivationIo::new(&shared);
        let result = run_activation_geometry_coordination(
            &mut io,
            &state,
            generation,
            ActivationGeometryPlan::AdoptActual {
                fallback_target: Some(reachable),
            },
            true,
        );
        assert_eq!(result, Ok(ActivationReport { focused: true }));
        // Allow slow CI scheduling around the short worker/setup path while
        // still catching a 600ms pending-request wait.
        assert!(started.elapsed() < Duration::from_millis(500));
        assert_eq!(
            state.settings.get().frame,
            Some(frame_for_rect(reachable, 2.0))
        );

        // A submitted request clears once its own readback confirms it; then
        // activation can use the normal fast path again.
        let confirmed = state
            .register_native_geometry_request(&old_target, &GeometryApplyResult::default())
            .unwrap();
        assert!(state.has_pending_native_geometry_requests());
        assert!(state.resolve_native_geometry_requests(Some((old_target, 1.0))));
        assert!(!state.is_native_geometry_request_pending(confirmed));
        assert!(!state.has_pending_native_geometry_requests());
        assert_eq!(
            try_adopt_geometry_for_activation(&state, Some(&frame_for_rect(reachable, 2.0))),
            GeometryAdoption::Fast
        );
    }

    #[test]
    fn partial_late_old_geometry_is_rejected_while_old_request_pending_and_on_close() {
        let directory = tempfile::tempdir().unwrap();
        let settings_path = directory.path().join("settings.json");
        let state = DesktopState::new(Some(settings_path.clone()), None, None);
        let old_target = PixelRect {
            x: 6000.0,
            y: 100.0,
            width: 700.0,
            height: 900.0,
        };
        let newer_target = PixelRect {
            x: 180.0,
            y: 140.0,
            width: 760.0,
            height: 940.0,
        };
        let initial = frame_for_rect(
            PixelRect {
                x: 40.0,
                y: 40.0,
                width: 700.0,
                height: 900.0,
            },
            2.0,
        );
        state.geometry.flush_frame(initial.clone());
        let old_request = state
            .register_native_geometry_request(&old_target, &GeometryApplyResult::default())
            .unwrap();
        let newer_request = state
            .register_native_geometry_request(&newer_target, &GeometryApplyResult::default())
            .unwrap();
        assert!(state.resolve_native_geometry_requests(Some((newer_target, 2.0))));
        assert!(!state.is_native_geometry_request_pending(newer_request));
        assert!(state.is_native_geometry_request_pending(old_request));
        let new_frame = frame_for_rect(newer_target, 2.0);
        state.geometry.flush_frame(new_frame.clone());

        let mixed_new_pos_old_size = PixelRect {
            x: newer_target.x,
            y: newer_target.y,
            width: old_target.width,
            height: old_target.height,
        };
        let mixed_old_pos_new_size = PixelRect {
            x: old_target.x,
            y: old_target.y,
            width: newer_target.width,
            height: newer_target.height,
        };
        let partial_samples = [
            (mixed_new_pos_old_size, 1.0),
            (mixed_old_pos_new_size, 1.0),
            (newer_target, 1.0),
        ];

        // Simulate a stale partial readback already queued before the late
        // production events arrive; delayed save and force refresh must drop
        // it and the partial production events themselves must be rejected.
        let stale_epoch = state.current_geometry_event_epoch();
        state
            .geometry
            .queue_event(frame_for_rect(mixed_new_pos_old_size, 1.0), stale_epoch);
        for sample in partial_samples {
            assert!(state.validated_event_geometry(Some(sample)).is_none());
        }
        thread::sleep(Duration::from_millis(320));
        assert_eq!(state.settings.get().frame, Some(new_frame.clone()));
        assert_eq!(
            SettingsStore::load(Some(settings_path.clone())).get().frame,
            Some(new_frame.clone())
        );
        assert!(state.is_native_geometry_request_pending(old_request));

        let queued_epoch = state.current_geometry_event_epoch();
        state
            .geometry
            .queue_event(frame_for_rect(mixed_old_pos_new_size, 1.0), queued_epoch);
        for sample in partial_samples {
            sync_persist_geometry_sample(&state, Some(sample));
        }
        assert_eq!(state.settings.get().frame, Some(new_frame.clone()));
        assert_eq!(
            SettingsStore::load(Some(settings_path.clone())).get().frame,
            Some(new_frame.clone())
        );
        assert!(state.is_native_geometry_request_pending(old_request));

        // Only a full A readback confirms A; its duplicate event is still
        // suppressed as a short-lived duplicate and must not replace B.
        assert!(state
            .validated_event_geometry(Some((old_target, 1.0)))
            .is_none());
        assert!(!state.is_native_geometry_request_pending(old_request));
        assert!(state
            .validated_event_geometry(Some((old_target, 1.0)))
            .is_none());
        sync_persist_geometry_sample(&state, Some((old_target, 1.0)));
        assert_eq!(state.settings.get().frame, Some(new_frame.clone()));
        assert_eq!(
            SettingsStore::load(Some(settings_path)).get().frame,
            Some(new_frame)
        );
    }

    #[test]
    fn manual_move_away_and_back_to_historical_requested_geometry_is_saved() {
        let directory = tempfile::tempdir().unwrap();
        let settings_path = directory.path().join("settings.json");
        let state = DesktopState::new(Some(settings_path.clone()), None, None);
        let historical = PixelRect {
            x: 180.0,
            y: 140.0,
            width: 760.0,
            height: 940.0,
        };
        let elsewhere = PixelRect {
            x: 420.0,
            y: 280.0,
            width: 820.0,
            height: 980.0,
        };
        let initial = frame_for_rect(
            PixelRect {
                x: 40.0,
                y: 40.0,
                width: 700.0,
                height: 900.0,
            },
            2.0,
        );
        state.geometry.flush_frame(initial);
        let request = state
            .register_native_geometry_request(&historical, &GeometryApplyResult::default())
            .unwrap();
        assert!(state.resolve_native_geometry_requests(Some((historical, 2.0))));
        assert!(!state.is_native_geometry_request_pending(request));
        let historical_frame = frame_for_rect(historical, 2.0);
        state.geometry.flush_frame(historical_frame.clone());
        assert_eq!(state.settings.get().frame, Some(historical_frame.clone()));

        // Manual move elsewhere is accepted and persisted.
        let (elsewhere_frame, elsewhere_epoch) =
            accept_user_window_event(&state, (elsewhere, 1.5)).expect("manual move away accepted");
        state
            .geometry
            .queue_event(elsewhere_frame.clone(), elsewhere_epoch);
        state.geometry.flush();
        assert_eq!(state.settings.get().frame, Some(elsewhere_frame.clone()));

        // Manual drag/resize back to the exact historical requested geometry
        // must still save; coordinates alone are not stale evidence.
        let (back_frame, back_epoch) = accept_user_window_event(&state, (historical, 2.0))
            .expect("manual return to historical geometry accepted");
        state.geometry.queue_event(back_frame.clone(), back_epoch);
        wait_for_persisted_frame(&state, &settings_path, &historical_frame);
        assert_eq!(state.settings.get().frame, Some(historical_frame.clone()));
        assert_eq!(
            SettingsStore::load(Some(settings_path)).get().frame,
            Some(historical_frame)
        );
    }

    #[test]
    fn repeated_same_frame_with_same_or_overlapping_targets_confirms_only_one_request() {
        let directory = tempfile::tempdir().unwrap();
        let settings_path = directory.path().join("settings.json");
        let state = DesktopState::new(Some(settings_path), None, None);
        let first_target = PixelRect {
            x: 180.0,
            y: 140.0,
            width: 760.0,
            height: 940.0,
        };
        let older = state
            .register_native_geometry_request(&first_target, &GeometryApplyResult::default())
            .unwrap();
        let newer = state
            .register_native_geometry_request(&first_target, &GeometryApplyResult::default())
            .unwrap();
        let shared_frame = (first_target, 2.0);
        assert!(state.resolve_native_geometry_requests(Some(shared_frame)));
        assert!(!state.is_native_geometry_request_pending(newer));
        assert!(
            state.is_native_geometry_request_pending(older),
            "one completion readback must not clear both same-target requests"
        );
        for _ in 0..6 {
            assert!(!state.resolve_native_geometry_requests(Some(shared_frame)));
        }
        assert!(state.validated_event_geometry(Some(shared_frame)).is_none());
        assert!(state.is_native_geometry_request_pending(older));

        // A genuinely different actual observation clears the consumed-frame
        // boundary; the old request can then be confirmed by its own evidence.
        let other_frame = (
            PixelRect {
                x: 520.0,
                y: 260.0,
                width: 700.0,
                height: 900.0,
            },
            2.0,
        );
        assert!(!state.resolve_native_geometry_requests(Some(other_frame)));
        assert!(state.resolve_native_geometry_requests(Some(shared_frame)));
        assert!(!state.is_native_geometry_request_pending(older));

        // Targets whose acceptance tolerance overlaps also must not let one
        // sampled frame clear the newer request and then the older one when
        // the exact same frame is polled or delivered by an event again.
        let overlap_older = PixelRect {
            x: 300.0,
            y: 200.0,
            width: 700.0,
            height: 900.0,
        };
        let overlap_newer = PixelRect {
            x: 301.0,
            y: 200.0,
            width: 700.0,
            height: 900.0,
        };
        let overlap_older_id = state
            .register_native_geometry_request(&overlap_older, &GeometryApplyResult::default())
            .unwrap();
        let overlap_newer_id = state
            .register_native_geometry_request(&overlap_newer, &GeometryApplyResult::default())
            .unwrap();
        let overlap_sample = (overlap_older, 2.0);
        assert!(state.resolve_native_geometry_requests(Some(overlap_sample)));
        assert!(!state.is_native_geometry_request_pending(overlap_newer_id));
        assert!(state.is_native_geometry_request_pending(overlap_older_id));
        for _ in 0..4 {
            assert!(!state.resolve_native_geometry_requests(Some(overlap_sample)));
        }
        assert!(state
            .validated_event_geometry(Some(overlap_sample))
            .is_none());
        assert!(state.is_native_geometry_request_pending(overlap_older_id));
        let distinct_old_sample = (
            PixelRect {
                x: 299.0,
                y: 200.0,
                width: 700.0,
                height: 900.0,
            },
            2.0,
        );
        assert!(state.resolve_native_geometry_requests(Some(distinct_old_sample)));
        assert!(!state.is_native_geometry_request_pending(overlap_older_id));
        assert!(!state.has_pending_native_geometry_requests());
    }

    #[test]
    fn activation_fails_when_shared_target_older_request_only_repeats_newer_frame() {
        let directory = tempfile::tempdir().unwrap();
        let settings_path = directory.path().join("settings.json");
        let state = DesktopState::new(Some(settings_path.clone()), None, None);
        let target = PixelRect {
            x: 120.0,
            y: 100.0,
            width: 700.0,
            height: 900.0,
        };
        let initial = frame_for_rect(
            PixelRect {
                x: 40.0,
                y: 40.0,
                width: 700.0,
                height: 900.0,
            },
            2.0,
        );
        state.geometry.flush_frame(initial.clone());
        let older = state
            .register_native_geometry_request(&target, &GeometryApplyResult::default())
            .unwrap();
        let newer = state
            .register_native_geometry_request(&target, &GeometryApplyResult::default())
            .unwrap();
        let shared = Arc::new(Mutex::new(TestGeometryState::new(target, 2.0)));
        let generation = state.next_geometry_generation();
        let started = Instant::now();
        let coordinator_state = Arc::clone(&state);
        let coordinator_window = Arc::clone(&shared);
        let (result_tx, result_rx) = mpsc::channel();
        let handle = thread::spawn(move || {
            let mut io = TestActivationIo::new(&coordinator_window);
            let result = run_activation_geometry_coordination(
                &mut io,
                &coordinator_state,
                generation,
                ActivationGeometryPlan::AdoptActual {
                    fallback_target: Some(target),
                },
                true,
            );
            let _ = result_tx.send(result);
        });
        let wait_until = Instant::now() + Duration::from_secs(1);
        while state.is_native_geometry_request_pending(newer) && Instant::now() < wait_until {
            thread::sleep(Duration::from_millis(5));
        }
        assert!(!state.is_native_geometry_request_pending(newer));
        assert!(state.is_native_geometry_request_pending(older));
        thread::sleep(Duration::from_millis(80));
        assert!(
            result_rx.try_recv().is_err(),
            "repeated reads of B's frame must not acknowledge activation while A stays pending"
        );
        let result = result_rx
            .recv_timeout(Duration::from_secs(2))
            .expect("coordinator result");
        let elapsed = started.elapsed();
        assert!(
            matches!(&result, Err(error) if error.contains("旧的窗口几何请求")),
            "expected explicit unresolved-old-request failure, got {result:?}"
        );
        assert!(elapsed >= Duration::from_millis(450), "{elapsed:?}");
        assert!(elapsed < Duration::from_millis(1_500), "{elapsed:?}");
        handle.join().unwrap();
        assert!(
            state.is_native_geometry_request_pending(older),
            "A must remain pending when only the same frame was observed"
        );
        assert_eq!(state.settings.get().frame, Some(initial.clone()));
        assert_eq!(
            SettingsStore::load(Some(settings_path)).get().frame,
            Some(initial)
        );
        assert!(shared.lock().unwrap().applied.is_empty());
    }

    #[test]
    fn shared_target_activation_succeeds_after_independent_readback_and_reachability() {
        let directory = tempfile::tempdir().unwrap();
        let settings_path = directory.path().join("settings.json");
        let state = DesktopState::new(Some(settings_path.clone()), None, None);
        let offscreen_target = PixelRect {
            x: 6000.0,
            y: 100.0,
            width: 700.0,
            height: 900.0,
        };
        let reachable = PixelRect {
            x: 120.0,
            y: 100.0,
            width: 700.0,
            height: 900.0,
        };
        let initial = frame_for_rect(
            PixelRect {
                x: 40.0,
                y: 40.0,
                width: 700.0,
                height: 900.0,
            },
            2.0,
        );
        state.geometry.flush_frame(initial.clone());
        let older = state
            .register_native_geometry_request(&offscreen_target, &GeometryApplyResult::default())
            .unwrap();
        let newer = state
            .register_native_geometry_request(&offscreen_target, &GeometryApplyResult::default())
            .unwrap();
        let shared = Arc::new(Mutex::new(TestGeometryState::new(offscreen_target, 2.0)));
        let generation = state.next_geometry_generation();
        let coordinator_state = Arc::clone(&state);
        let coordinator_window = Arc::clone(&shared);
        let (result_tx, result_rx) = mpsc::channel();
        let handle = thread::spawn(move || {
            let mut io = TestActivationIo::new(&coordinator_window);
            let result = run_activation_geometry_coordination(
                &mut io,
                &coordinator_state,
                generation,
                ActivationGeometryPlan::AdoptActual {
                    fallback_target: Some(reachable),
                },
                true,
            );
            let _ = result_tx.send(result);
        });
        let wait_until = Instant::now() + Duration::from_secs(1);
        while state.is_native_geometry_request_pending(newer) && Instant::now() < wait_until {
            thread::sleep(Duration::from_millis(5));
        }
        assert!(!state.is_native_geometry_request_pending(newer));
        assert!(state.is_native_geometry_request_pending(older));
        thread::sleep(Duration::from_millis(60));
        assert!(result_rx.try_recv().is_err());
        assert_eq!(state.settings.get().frame, Some(initial.clone()));

        // Moving the actual window to a distinct frame is independent
        // evidence; repeating the old frame alone never was.
        {
            let mut window = shared.lock().unwrap();
            window.rect = reachable;
            window.scale = 2.0;
        }
        state.notify_geometry_event();
        thread::sleep(Duration::from_millis(70));
        assert!(state.is_native_geometry_request_pending(older));
        assert!(result_rx.try_recv().is_err());
        {
            let mut window = shared.lock().unwrap();
            window.rect = offscreen_target;
            window.scale = 2.0;
        }
        state.notify_geometry_event();
        let result = result_rx
            .recv_timeout(Duration::from_secs(2))
            .expect("coordinator result");
        assert_eq!(result, Ok(ActivationReport { focused: true }));
        handle.join().unwrap();
        assert!(!state.has_pending_native_geometry_requests());
        let final_frame = frame_for_rect(reachable, 1.5);
        assert_eq!(state.settings.get().frame, Some(final_frame.clone()));
        assert_eq!(
            SettingsStore::load(Some(settings_path)).get().frame,
            Some(final_frame)
        );
        let final_window = shared.lock().unwrap();
        assert_eq!(final_window.rect, reachable);
        assert_eq!(final_window.scale, 1.5);
        assert_eq!(final_window.applied, vec![reachable]);
    }

    #[test]
    fn partial_late_old_geometry_after_requests_completed_is_rejected_and_manual_return_still_saves(
    ) {
        let directory = tempfile::tempdir().unwrap();
        let settings_path = directory.path().join("settings.json");
        let state = DesktopState::new(Some(settings_path.clone()), None, None);
        let old_target = PixelRect {
            x: 6000.0,
            y: 100.0,
            width: 700.0,
            height: 900.0,
        };
        let newer_target = PixelRect {
            x: 180.0,
            y: 140.0,
            width: 760.0,
            height: 940.0,
        };
        let initial = frame_for_rect(
            PixelRect {
                x: 40.0,
                y: 40.0,
                width: 700.0,
                height: 900.0,
            },
            2.0,
        );
        state.geometry.flush_frame(initial);
        let old_request = state
            .register_native_geometry_request(&old_target, &GeometryApplyResult::default())
            .unwrap();
        let newer_request = state
            .register_native_geometry_request(&newer_target, &GeometryApplyResult::default())
            .unwrap();
        assert!(state.resolve_native_geometry_requests(Some((old_target, 1.0))));
        assert!(state.resolve_native_geometry_requests(Some((newer_target, 2.0))));
        assert!(!state.is_native_geometry_request_pending(old_request));
        assert!(!state.is_native_geometry_request_pending(newer_request));
        assert!(!state.has_pending_native_geometry_requests());
        let confirmed_frame = frame_for_rect(newer_target, 2.0);
        state.geometry.flush_frame(confirmed_frame.clone());

        let mixed_new_pos_old_size = (
            PixelRect {
                x: newer_target.x,
                y: newer_target.y,
                width: old_target.width,
                height: old_target.height,
            },
            2.0,
        );
        let mixed_old_pos_new_size = (
            PixelRect {
                x: old_target.x,
                y: old_target.y,
                width: newer_target.width,
                height: newer_target.height,
            },
            2.0,
        );
        let old_dpi_with_new_rect = (newer_target, 1.0);
        let partial_samples = [
            mixed_new_pos_old_size,
            mixed_old_pos_new_size,
            old_dpi_with_new_rect,
        ];

        // Even though A and B already left the pending list, a stale frame
        // already queued in the saver is invalidated by each rejected partial
        // production event and cannot survive the delayed save.
        for sample in partial_samples {
            let queued_epoch = state.current_geometry_event_epoch();
            state
                .geometry
                .queue_event(frame_for_rect(sample.0, sample.1), queued_epoch);
            assert!(
                state.validated_event_geometry(Some(sample)).is_none(),
                "sample {sample:?} baseline {:?}",
                state.settings.get().frame
            );
            thread::sleep(Duration::from_millis(320));
            assert_eq!(state.settings.get().frame, Some(confirmed_frame.clone()));
            assert_eq!(
                SettingsStore::load(Some(settings_path.clone())).get().frame,
                Some(confirmed_frame.clone())
            );
        }

        // Close/exit force refresh also revalidates the partial sample and
        // drops an already queued stale frame without writing old geometry.
        for sample in partial_samples {
            let queued_epoch = state.current_geometry_event_epoch();
            state
                .geometry
                .queue_event(frame_for_rect(sample.0, sample.1), queued_epoch);
            sync_persist_geometry_sample(&state, Some(sample));
            assert_eq!(state.settings.get().frame, Some(confirmed_frame.clone()));
            assert_eq!(
                SettingsStore::load(Some(settings_path.clone())).get().frame,
                Some(confirmed_frame.clone())
            );
        }

        // A new accepted manual geometry establishes a fresh confirmation
        // boundary; dragging back to old historical position/size/DPI later
        // must still be saved.
        let elsewhere = (
            PixelRect {
                x: 420.0,
                y: 280.0,
                width: 820.0,
                height: 980.0,
            },
            1.5,
        );
        let (elsewhere_frame, elsewhere_epoch) = accept_user_window_event(&state, elsewhere)
            .expect("manual move after confirmed requests accepted");
        state
            .geometry
            .queue_event(elsewhere_frame.clone(), elsewhere_epoch);
        state.geometry.flush();
        assert_eq!(state.settings.get().frame, Some(elsewhere_frame.clone()));

        let historical = (old_target, 1.0);
        let (historical_frame, historical_epoch) = accept_user_window_event(&state, historical)
            .expect("manual return to historical geometry accepted after new boundary");
        state
            .geometry
            .queue_event(historical_frame.clone(), historical_epoch);
        wait_for_persisted_frame(&state, &settings_path, &historical_frame);
        assert_eq!(
            SettingsStore::load(Some(settings_path)).get().frame,
            Some(historical_frame)
        );
    }

    #[test]
    fn dpi_only_updates_do_not_confirm_same_or_overlapping_older_requests() {
        let directory = tempfile::tempdir().unwrap();
        let settings_path = directory.path().join("settings.json");
        let state = DesktopState::new(Some(settings_path), None, None);
        let target = PixelRect {
            x: 180.0,
            y: 140.0,
            width: 760.0,
            height: 940.0,
        };
        let older = state
            .register_native_geometry_request(&target, &GeometryApplyResult::default())
            .unwrap();
        let newer = state
            .register_native_geometry_request(&target, &GeometryApplyResult::default())
            .unwrap();
        assert!(state.resolve_native_geometry_requests(Some((target, 2.0))));
        assert!(!state.is_native_geometry_request_pending(newer));
        assert!(state.is_native_geometry_request_pending(older));
        for scale in [1.5, 1.25, 2.0, 1.5] {
            assert!(!state.resolve_native_geometry_requests(Some((target, scale))));
            assert!(state
                .validated_event_geometry(Some((target, scale)))
                .is_none());
        }
        assert!(
            state.is_native_geometry_request_pending(older),
            "a DPI-only update of B's frame must not confirm A"
        );
        // A genuinely distinct position/size observation clears the consumed
        // frame boundary and allows A's later independent completion at 1.5.
        let moved = PixelRect {
            x: 520.0,
            y: 260.0,
            width: 700.0,
            height: 900.0,
        };
        assert!(!state.resolve_native_geometry_requests(Some((moved, 1.5))));
        assert!(state.resolve_native_geometry_requests(Some((target, 1.5))));
        assert!(!state.is_native_geometry_request_pending(older));

        // Tolerance-overlapping targets behave the same: changing only the
        // DPI while the frame stays identical is not independent evidence.
        let overlap_older = PixelRect {
            x: 300.0,
            y: 200.0,
            width: 700.0,
            height: 900.0,
        };
        let overlap_newer = PixelRect {
            x: 301.0,
            y: 200.0,
            width: 700.0,
            height: 900.0,
        };
        let older_id = state
            .register_native_geometry_request(&overlap_older, &GeometryApplyResult::default())
            .unwrap();
        let newer_id = state
            .register_native_geometry_request(&overlap_newer, &GeometryApplyResult::default())
            .unwrap();
        assert!(state.resolve_native_geometry_requests(Some((overlap_older, 2.0))));
        assert!(!state.is_native_geometry_request_pending(newer_id));
        assert!(state.is_native_geometry_request_pending(older_id));
        assert!(!state.resolve_native_geometry_requests(Some((overlap_older, 1.5))));
        assert!(state
            .validated_event_geometry(Some((overlap_older, 1.5)))
            .is_none());
        assert!(state.is_native_geometry_request_pending(older_id));
        let distinct_overlap = (
            PixelRect {
                x: 299.0,
                y: 200.0,
                width: 700.0,
                height: 900.0,
            },
            1.5,
        );
        assert!(state.resolve_native_geometry_requests(Some(distinct_overlap)));
        assert!(!state.is_native_geometry_request_pending(older_id));
    }

    #[test]
    fn activation_fails_when_only_dpi_changes_after_shared_target_newer_confirmation() {
        let directory = tempfile::tempdir().unwrap();
        let settings_path = directory.path().join("settings.json");
        let state = DesktopState::new(Some(settings_path.clone()), None, None);
        let target = PixelRect {
            x: 120.0,
            y: 100.0,
            width: 700.0,
            height: 900.0,
        };
        let initial = frame_for_rect(
            PixelRect {
                x: 40.0,
                y: 40.0,
                width: 700.0,
                height: 900.0,
            },
            2.0,
        );
        state.geometry.flush_frame(initial.clone());
        let older = state
            .register_native_geometry_request(&target, &GeometryApplyResult::default())
            .unwrap();
        let newer = state
            .register_native_geometry_request(&target, &GeometryApplyResult::default())
            .unwrap();
        let shared = Arc::new(Mutex::new(TestGeometryState::new(target, 2.0)));
        let generation = state.next_geometry_generation();
        let started = Instant::now();
        let coordinator_state = Arc::clone(&state);
        let coordinator_window = Arc::clone(&shared);
        let (result_tx, result_rx) = mpsc::channel();
        let handle = thread::spawn(move || {
            let mut io = TestActivationIo::new(&coordinator_window);
            let result = run_activation_geometry_coordination(
                &mut io,
                &coordinator_state,
                generation,
                ActivationGeometryPlan::AdoptActual {
                    fallback_target: Some(target),
                },
                true,
            );
            let _ = result_tx.send(result);
        });
        let wait_until = Instant::now() + Duration::from_secs(1);
        while state.is_native_geometry_request_pending(newer) && Instant::now() < wait_until {
            thread::sleep(Duration::from_millis(5));
        }
        assert!(!state.is_native_geometry_request_pending(newer));
        assert!(state.is_native_geometry_request_pending(older));
        shared.lock().unwrap().scale = 1.5;
        state.notify_geometry_event();
        assert!(state
            .validated_event_geometry(Some((target, 1.5)))
            .is_none());
        thread::sleep(Duration::from_millis(90));
        assert!(
            result_rx.try_recv().is_err(),
            "DPI-only change must not acknowledge activation while A remains pending"
        );
        assert!(state.is_native_geometry_request_pending(older));
        assert_eq!(state.settings.get().frame, Some(initial.clone()));
        let result = result_rx
            .recv_timeout(Duration::from_secs(2))
            .expect("coordinator result");
        let elapsed = started.elapsed();
        assert!(
            matches!(&result, Err(error) if error.contains("旧的窗口几何请求")),
            "expected explicit unresolved-old-request failure, got {result:?}"
        );
        assert!(elapsed >= Duration::from_millis(450), "{elapsed:?}");
        assert!(elapsed < Duration::from_millis(1_500), "{elapsed:?}");
        handle.join().unwrap();
        assert!(state.is_native_geometry_request_pending(older));
        assert_eq!(state.settings.get().frame, Some(initial.clone()));
        assert_eq!(
            SettingsStore::load(Some(settings_path)).get().frame,
            Some(initial)
        );
        let window = shared.lock().unwrap();
        assert_eq!(window.rect, target);
        assert_eq!(window.scale, 1.5);
        assert!(window.applied.is_empty());
    }

    #[test]
    fn dpi_only_update_does_not_confirm_older_request_but_later_evidence_saves_actual_dpi() {
        let directory = tempfile::tempdir().unwrap();
        let settings_path = directory.path().join("settings.json");
        let state = DesktopState::new(Some(settings_path.clone()), None, None);
        let target = PixelRect {
            x: 120.0,
            y: 100.0,
            width: 700.0,
            height: 900.0,
        };
        let alternate = PixelRect {
            x: 220.0,
            y: 100.0,
            width: 700.0,
            height: 900.0,
        };
        let initial = frame_for_rect(
            PixelRect {
                x: 40.0,
                y: 40.0,
                width: 700.0,
                height: 900.0,
            },
            2.0,
        );
        state.geometry.flush_frame(initial.clone());
        let older = state
            .register_native_geometry_request(&target, &GeometryApplyResult::default())
            .unwrap();
        let newer = state
            .register_native_geometry_request(&target, &GeometryApplyResult::default())
            .unwrap();
        let shared = Arc::new(Mutex::new(TestGeometryState::new(target, 2.0)));
        let generation = state.next_geometry_generation();
        let coordinator_state = Arc::clone(&state);
        let coordinator_window = Arc::clone(&shared);
        let (result_tx, result_rx) = mpsc::channel();
        let handle = thread::spawn(move || {
            let mut io = TestActivationIo::new(&coordinator_window);
            let result = run_activation_geometry_coordination(
                &mut io,
                &coordinator_state,
                generation,
                ActivationGeometryPlan::AdoptActual {
                    fallback_target: Some(target),
                },
                true,
            );
            let _ = result_tx.send(result);
        });
        let wait_until = Instant::now() + Duration::from_secs(1);
        while state.is_native_geometry_request_pending(newer) && Instant::now() < wait_until {
            thread::sleep(Duration::from_millis(5));
        }
        assert!(!state.is_native_geometry_request_pending(newer));
        assert!(state.is_native_geometry_request_pending(older));
        shared.lock().unwrap().scale = 1.5;
        state.notify_geometry_event();
        assert!(state
            .validated_event_geometry(Some((target, 1.5)))
            .is_none());
        thread::sleep(Duration::from_millis(70));
        assert!(state.is_native_geometry_request_pending(older));
        assert!(result_rx.try_recv().is_err());
        assert_eq!(state.settings.get().frame, Some(initial.clone()));

        // Distinct position/size evidence is required before returning to the
        // shared target at the new DPI; then activation succeeds only with
        // the final reachable window and persists its actual DPI.
        shared.lock().unwrap().rect = alternate;
        state.notify_geometry_event();
        thread::sleep(Duration::from_millis(70));
        assert!(state.is_native_geometry_request_pending(older));
        assert!(result_rx.try_recv().is_err());
        {
            let mut window = shared.lock().unwrap();
            window.rect = target;
            window.scale = 1.5;
        }
        state.notify_geometry_event();
        let result = result_rx
            .recv_timeout(Duration::from_secs(2))
            .expect("coordinator result");
        assert_eq!(result, Ok(ActivationReport { focused: true }));
        handle.join().unwrap();
        assert!(!state.has_pending_native_geometry_requests());
        let final_frame = frame_for_rect(target, 1.5);
        assert_eq!(state.settings.get().frame, Some(final_frame.clone()));
        assert_eq!(
            SettingsStore::load(Some(settings_path)).get().frame,
            Some(final_frame)
        );
        let window = shared.lock().unwrap();
        assert_eq!(window.rect, target);
        assert_eq!(window.scale, 1.5);
        assert!(window.applied.is_empty());
    }

    #[test]
    fn legal_move_c_keeps_old_request_fences_for_partial_late_geometry_and_old_dpi() {
        let directory = tempfile::tempdir().unwrap();
        let settings_path = directory.path().join("settings.json");
        let state = DesktopState::new(Some(settings_path.clone()), None, None);
        let old_target = PixelRect {
            x: 6000.0,
            y: 100.0,
            width: 700.0,
            height: 900.0,
        };
        let newer_target = PixelRect {
            x: 180.0,
            y: 140.0,
            width: 760.0,
            height: 940.0,
        };
        let initial = frame_for_rect(
            PixelRect {
                x: 40.0,
                y: 40.0,
                width: 700.0,
                height: 900.0,
            },
            2.0,
        );
        state.geometry.flush_frame(initial);
        let old_request = state
            .register_native_geometry_request(&old_target, &GeometryApplyResult::default())
            .unwrap();
        let newer_request = state
            .register_native_geometry_request(&newer_target, &GeometryApplyResult::default())
            .unwrap();
        assert!(state.resolve_native_geometry_requests(Some((old_target, 1.0))));
        assert!(state.resolve_native_geometry_requests(Some((newer_target, 2.0))));
        assert!(!state.is_native_geometry_request_pending(old_request));
        assert!(!state.is_native_geometry_request_pending(newer_request));
        state
            .geometry
            .flush_frame(frame_for_rect(newer_target, 2.0));

        let moved_c = (
            PixelRect {
                x: 420.0,
                y: 280.0,
                width: 820.0,
                height: 980.0,
            },
            1.5,
        );
        let (c_frame, c_epoch) =
            accept_user_window_event(&state, moved_c).expect("legal manual move C accepted");
        state.geometry.queue_event(c_frame.clone(), c_epoch);
        state.geometry.flush();
        assert_eq!(state.settings.get().frame, Some(c_frame.clone()));

        let partial_samples = [
            (
                PixelRect {
                    x: moved_c.0.x,
                    y: moved_c.0.y,
                    width: old_target.width,
                    height: old_target.height,
                },
                moved_c.1,
            ),
            (
                PixelRect {
                    x: old_target.x,
                    y: old_target.y,
                    width: moved_c.0.width,
                    height: moved_c.0.height,
                },
                moved_c.1,
            ),
            (moved_c.0, 1.0),
        ];
        for sample in partial_samples {
            let queued_epoch = state.current_geometry_event_epoch();
            state
                .geometry
                .queue_event(frame_for_rect(sample.0, sample.1), queued_epoch);
            assert!(
                state.validated_event_geometry(Some(sample)).is_none(),
                "late old sample {sample:?} must not enter after C"
            );
            thread::sleep(Duration::from_millis(320));
            assert_eq!(state.settings.get().frame, Some(c_frame.clone()));
            assert_eq!(
                SettingsStore::load(Some(settings_path.clone())).get().frame,
                Some(c_frame.clone())
            );
        }
        for sample in partial_samples {
            let queued_epoch = state.current_geometry_event_epoch();
            state
                .geometry
                .queue_event(frame_for_rect(sample.0, sample.1), queued_epoch);
            sync_persist_geometry_sample(&state, Some(sample));
            assert_eq!(state.settings.get().frame, Some(c_frame.clone()));
            assert_eq!(
                SettingsStore::load(Some(settings_path.clone())).get().frame,
                Some(c_frame.clone())
            );
        }
    }

    #[test]
    fn direct_manual_return_to_historical_axis_saves_with_completed_request_fences() {
        let directory = tempfile::tempdir().unwrap();
        let settings_path = directory.path().join("settings.json");
        let historical = PixelRect {
            x: 80.0,
            y: 70.0,
            width: 640.0,
            height: 880.0,
        };
        let current = PixelRect {
            x: 320.0,
            y: 240.0,
            width: 820.0,
            height: 980.0,
        };
        let state = DesktopState::new(Some(settings_path.clone()), None, None);
        let request = state
            .register_native_geometry_request(&historical, &GeometryApplyResult::default())
            .unwrap();
        assert!(state.resolve_native_geometry_requests(Some((historical, 2.0))));
        assert!(!state.is_native_geometry_request_pending(request));
        state.geometry.flush_frame(frame_for_rect(current, 2.0));
        let direct_position_return = PixelRect {
            x: historical.x,
            y: historical.y,
            width: current.width,
            height: current.height,
        };
        let (returned_frame, returned_epoch) =
            accept_user_window_event(&state, (direct_position_return, 2.0))
                .expect("direct manual position return accepted with old fence present");
        state
            .geometry
            .queue_event(returned_frame.clone(), returned_epoch);
        wait_for_persisted_frame(&state, &settings_path, &returned_frame);
        assert_eq!(state.settings.get().frame, Some(returned_frame.clone()));
        assert_eq!(
            SettingsStore::load(Some(settings_path.clone())).get().frame,
            Some(returned_frame)
        );

        // Symmetric direct resize back to the historical size while keeping
        // the current position.
        let state = DesktopState::new(Some(settings_path.clone()), None, None);
        let request = state
            .register_native_geometry_request(&historical, &GeometryApplyResult::default())
            .unwrap();
        assert!(state.resolve_native_geometry_requests(Some((historical, 2.0))));
        assert!(!state.is_native_geometry_request_pending(request));
        state.geometry.flush_frame(frame_for_rect(current, 2.0));
        let direct_size_return = PixelRect {
            x: current.x,
            y: current.y,
            width: historical.width,
            height: historical.height,
        };
        let (returned_frame, returned_epoch) =
            accept_user_window_event(&state, (direct_size_return, 2.0))
                .expect("direct manual size return accepted with old fence present");
        state
            .geometry
            .queue_event(returned_frame.clone(), returned_epoch);
        wait_for_persisted_frame(&state, &settings_path, &returned_frame);
        assert_eq!(state.settings.get().frame, Some(returned_frame.clone()));
        assert_eq!(
            SettingsStore::load(Some(settings_path)).get().frame,
            Some(returned_frame)
        );
    }

    #[test]
    fn old_native_readback_of_same_mixed_geometry_is_suppressed_while_fresh_manual_return_saves() {
        let directory = tempfile::tempdir().unwrap();
        let settings_path = directory.path().join("settings.json");
        let historical = PixelRect {
            x: 80.0,
            y: 70.0,
            width: 640.0,
            height: 880.0,
        };
        let current = PixelRect {
            x: 320.0,
            y: 240.0,
            width: 820.0,
            height: 980.0,
        };
        let mixed_position = (
            PixelRect {
                x: historical.x,
                y: historical.y,
                width: current.width,
                height: current.height,
            },
            2.0,
        );
        let position_only = GeometryApplyResult {
            size_error: Some("位置请求未调整尺寸".to_string()),
            position_error: None,
        };
        let state = DesktopState::new(Some(settings_path.clone()), None, None);
        state.geometry.flush_frame(frame_for_rect(current, 2.0));
        let request = state
            .register_native_geometry_request(&historical, &position_only)
            .unwrap();
        assert!(state
            .validated_event_geometry(Some(mixed_position))
            .is_none());
        assert!(!state.is_native_geometry_request_pending(request));
        assert_eq!(
            state.settings.get().frame,
            Some(frame_for_rect(current, 2.0))
        );
        assert_eq!(
            SettingsStore::load(Some(settings_path.clone())).get().frame,
            Some(frame_for_rect(current, 2.0))
        );
        let (manual_frame, manual_epoch) = accept_user_window_event(&state, mixed_position)
            .expect("fresh manual return with the same geometry is accepted after readback");
        state
            .geometry
            .queue_event(manual_frame.clone(), manual_epoch);
        wait_for_persisted_frame(&state, &settings_path, &manual_frame);
        assert_eq!(state.settings.get().frame, Some(manual_frame.clone()));
        assert_eq!(
            SettingsStore::load(Some(settings_path.clone())).get().frame,
            Some(manual_frame)
        );

        // Symmetric size-only request: the native readback with the mixed
        // geometry is suppressed, then the same geometry from a fresh manual
        // resize is accepted and persisted.
        let mixed_size = (
            PixelRect {
                x: current.x,
                y: current.y,
                width: historical.width,
                height: historical.height,
            },
            2.0,
        );
        let size_only = GeometryApplyResult {
            size_error: None,
            position_error: Some("尺寸请求未调整位置".to_string()),
        };
        let state = DesktopState::new(Some(settings_path.clone()), None, None);
        state.geometry.flush_frame(frame_for_rect(current, 2.0));
        let request = state
            .register_native_geometry_request(&historical, &size_only)
            .unwrap();
        assert!(state.validated_event_geometry(Some(mixed_size)).is_none());
        assert!(!state.is_native_geometry_request_pending(request));
        assert_eq!(
            state.settings.get().frame,
            Some(frame_for_rect(current, 2.0))
        );
        let (manual_frame, manual_epoch) = accept_user_window_event(&state, mixed_size)
            .expect("fresh manual size return accepted after native readback");
        state
            .geometry
            .queue_event(manual_frame.clone(), manual_epoch);
        wait_for_persisted_frame(&state, &settings_path, &manual_frame);
        assert_eq!(state.settings.get().frame, Some(manual_frame.clone()));
        assert_eq!(
            SettingsStore::load(Some(settings_path)).get().frame,
            Some(manual_frame)
        );
    }

    #[test]
    fn queued_legal_move_c_survives_late_mixed_geometry_and_old_dpi() {
        let directory = tempfile::tempdir().unwrap();
        let old_target = PixelRect {
            x: 6000.0,
            y: 100.0,
            width: 700.0,
            height: 900.0,
        };
        let native_b = PixelRect {
            x: 180.0,
            y: 140.0,
            width: 760.0,
            height: 940.0,
        };
        let moved_c = PixelRect {
            x: 420.0,
            y: 280.0,
            width: 820.0,
            height: 980.0,
        };
        let b_frame = frame_for_rect(native_b, 2.0);
        let c_frame = frame_for_rect(moved_c, 1.5);
        let partial_samples = [
            (
                PixelRect {
                    x: moved_c.x,
                    y: moved_c.y,
                    width: old_target.width,
                    height: old_target.height,
                },
                1.5,
            ),
            (
                PixelRect {
                    x: old_target.x,
                    y: old_target.y,
                    width: moved_c.width,
                    height: moved_c.height,
                },
                1.5,
            ),
            (moved_c, 1.0),
        ];

        let setup = |name: &str| {
            let settings_path = directory.path().join(name);
            let state = DesktopState::new(Some(settings_path.clone()), None, None);
            let old_request = state
                .register_native_geometry_request(&old_target, &GeometryApplyResult::default())
                .unwrap();
            let newer_request = state
                .register_native_geometry_request(&native_b, &GeometryApplyResult::default())
                .unwrap();
            assert!(state.resolve_native_geometry_requests(Some((old_target, 1.0))));
            assert!(state.resolve_native_geometry_requests(Some((native_b, 2.0))));
            assert!(!state.is_native_geometry_request_pending(old_request));
            assert!(!state.is_native_geometry_request_pending(newer_request));
            state.geometry.flush_frame(b_frame.clone());
            let (frame, token) = accept_user_window_event(&state, (moved_c, 1.5))
                .expect("legal move C accepted through production event entry");
            state.geometry.queue_event(frame, token);
            state.geometry.sync_pending();
            assert_eq!(
                state.settings.get().frame,
                Some(b_frame.clone()),
                "C must still be queued, not persisted yet"
            );
            assert_eq!(
                SettingsStore::load(Some(settings_path.clone())).get().frame,
                Some(b_frame.clone()),
                "disk must still contain B while C is queued"
            );
            (state, settings_path)
        };

        // Delayed save for every partial late sample: queue C, also queue an
        // untrusted stale frame, reject the production old readback, and only
        // then let the 250ms debounce expire.
        for (index, sample) in partial_samples.into_iter().enumerate() {
            let (state, settings_path) = setup(&format!("delay-{index}.json"));
            let stale_epoch = state.current_geometry_event_epoch();
            state
                .geometry
                .queue_event(frame_for_rect(sample.0, sample.1), stale_epoch);
            assert!(state
                .validated_window_event_geometry(Some(sample))
                .is_none());
            state.geometry.sync_pending();
            assert_eq!(state.settings.get().frame, Some(b_frame.clone()));
            wait_for_persisted_frame(&state, &settings_path, &c_frame);
            assert_eq!(state.settings.get().frame, Some(c_frame.clone()));
            assert_eq!(
                SettingsStore::load(Some(settings_path)).get().frame,
                Some(c_frame.clone())
            );
        }

        // Explicit Flush preserves C.
        for (index, sample) in partial_samples.into_iter().enumerate() {
            let (state, settings_path) = setup(&format!("flush-{index}.json"));
            let stale_epoch = state.current_geometry_event_epoch();
            state
                .geometry
                .queue_event(frame_for_rect(sample.0, sample.1), stale_epoch);
            assert!(state
                .validated_window_event_geometry(Some(sample))
                .is_none());
            state.geometry.flush();
            assert_eq!(state.settings.get().frame, Some(c_frame.clone()));
            assert_eq!(
                SettingsStore::load(Some(settings_path)).get().frame,
                Some(c_frame.clone())
            );
        }

        // Stop (shutdown) preserves C.
        for (index, sample) in partial_samples.into_iter().enumerate() {
            let (state, settings_path) = setup(&format!("stop-{index}.json"));
            let stale_epoch = state.current_geometry_event_epoch();
            state
                .geometry
                .queue_event(frame_for_rect(sample.0, sample.1), stale_epoch);
            assert!(state
                .validated_window_event_geometry(Some(sample))
                .is_none());
            state.geometry.shutdown();
            assert_eq!(state.settings.get().frame, Some(c_frame.clone()));
            assert_eq!(
                SettingsStore::load(Some(settings_path)).get().frame,
                Some(c_frame.clone())
            );
        }

        // Close/exit force refresh whose readback is exactly the old mixed
        // frame still saves queued C rather than the stale sample.
        for (index, sample) in partial_samples.into_iter().enumerate() {
            let (state, settings_path) = setup(&format!("sync-{index}.json"));
            let stale_epoch = state.current_geometry_event_epoch();
            state
                .geometry
                .queue_event(frame_for_rect(sample.0, sample.1), stale_epoch);
            sync_persist_geometry_sample(&state, Some(sample));
            assert_eq!(state.settings.get().frame, Some(c_frame.clone()));
            assert_eq!(
                SettingsStore::load(Some(settings_path)).get().frame,
                Some(c_frame.clone())
            );
        }
    }

    #[test]
    fn verified_user_gesture_saves_direct_historical_axis_from_native_and_moved_baselines() {
        let directory = tempfile::tempdir().unwrap();
        let historical = PixelRect {
            x: 80.0,
            y: 70.0,
            width: 640.0,
            height: 880.0,
        };
        let native_b = PixelRect {
            x: 180.0,
            y: 140.0,
            width: 760.0,
            height: 940.0,
        };
        let moved_c = PixelRect {
            x: 420.0,
            y: 280.0,
            width: 820.0,
            height: 980.0,
        };
        for (name, from_moved_c, size_axis) in [
            ("native-pos", false, false),
            ("native-size", false, true),
            ("moved-pos", true, false),
            ("moved-size", true, true),
        ] {
            let settings_path = directory.path().join(format!("{name}.json"));
            let state = DesktopState::new(Some(settings_path.clone()), None, None);
            let old_request = state
                .register_native_geometry_request(&historical, &GeometryApplyResult::default())
                .unwrap();
            assert!(state.resolve_native_geometry_requests(Some((historical, 2.0))));
            assert!(!state.is_native_geometry_request_pending(old_request));
            let native_request = state
                .register_native_geometry_request(&native_b, &GeometryApplyResult::default())
                .unwrap();
            assert!(state.resolve_native_geometry_requests(Some((native_b, 2.0))));
            assert!(!state.is_native_geometry_request_pending(native_request));
            state.geometry.flush_frame(frame_for_rect(native_b, 2.0));
            let (baseline_rect, baseline_scale) = if from_moved_c {
                let (frame, token) = accept_user_window_event(&state, (moved_c, 1.5))
                    .expect("manual move C accepted");
                state.geometry.queue_event(frame.clone(), token);
                state.geometry.flush();
                assert_eq!(state.settings.get().frame, Some(frame.clone()));
                assert_eq!(
                    SettingsStore::load(Some(settings_path.clone())).get().frame,
                    Some(frame)
                );
                (moved_c, 1.5)
            } else {
                (native_b, 2.0)
            };
            let direct = if size_axis {
                PixelRect {
                    x: baseline_rect.x,
                    y: baseline_rect.y,
                    width: historical.width,
                    height: historical.height,
                }
            } else {
                PixelRect {
                    x: historical.x,
                    y: historical.y,
                    width: baseline_rect.width,
                    height: baseline_rect.height,
                }
            };
            let (frame, token) = accept_user_window_event(&state, (direct, baseline_scale))
                .expect("verified user gesture direct historical-axis return accepted");
            state.geometry.queue_event(frame.clone(), token);
            wait_for_persisted_frame(&state, &settings_path, &frame);
            assert_eq!(state.settings.get().frame, Some(frame.clone()));
            assert_eq!(
                SettingsStore::load(Some(settings_path)).get().frame,
                Some(frame)
            );
        }
    }

    #[test]
    fn duplicate_old_readback_never_enqueues_without_user_source_but_verified_source_saves() {
        let directory = tempfile::tempdir().unwrap();
        let settings_path = directory.path().join("settings.json");
        let state = DesktopState::new(Some(settings_path.clone()), None, None);
        let current = PixelRect {
            x: 180.0,
            y: 140.0,
            width: 760.0,
            height: 940.0,
        };
        let old_target = PixelRect {
            x: 80.0,
            y: 70.0,
            width: 640.0,
            height: 880.0,
        };
        let current_frame = frame_for_rect(current, 2.0);
        state.geometry.flush_frame(current_frame.clone());
        let old_request = state
            .register_native_geometry_request(&old_target, &GeometryApplyResult::default())
            .unwrap();
        let repeated_sample = (old_target, 2.0);
        // First readback confirms the old request but is suppressed from
        // settings because the request's owner has not persisted it.
        assert!(state
            .validated_event_geometry(Some(repeated_sample))
            .is_none());
        assert!(!state.is_native_geometry_request_pending(old_request));
        assert_eq!(state.settings.get().frame, Some(current_frame.clone()));

        // With no new user operation, the identical readback delivered again
        // through the production event entry, strict validation, and
        // close/exit force refresh never enters the save queue.
        for _ in 0..3 {
            assert!(state
                .validated_window_event_geometry(Some(repeated_sample))
                .is_none());
            assert!(state
                .validated_event_geometry(Some(repeated_sample))
                .is_none());
        }
        sync_persist_geometry_sample(&state, Some(repeated_sample));
        thread::sleep(Duration::from_millis(320));
        assert_eq!(state.settings.get().frame, Some(current_frame.clone()));
        assert_eq!(
            SettingsStore::load(Some(settings_path.clone())).get().frame,
            Some(current_frame.clone())
        );

        // Positive control: identical rectangle and DPI through the same
        // production entry is accepted only when the verified user-gesture
        // source is active.
        let (frame, token) = accept_user_window_event(&state, repeated_sample)
            .expect("same rect/DPI accepted with verified user gesture source");
        state.geometry.queue_event(frame.clone(), token);
        state.geometry.sync_pending();
        assert_eq!(state.settings.get().frame, Some(current_frame));
        wait_for_persisted_frame(&state, &settings_path, &frame);
        assert_eq!(state.settings.get().frame, Some(frame.clone()));
        assert_eq!(
            SettingsStore::load(Some(settings_path)).get().frame,
            Some(frame)
        );
    }

    #[test]
    fn queued_legal_move_c_survives_programmatic_main_notifications_during_active_gesture() {
        let directory = tempfile::tempdir().unwrap();
        let old_target = PixelRect {
            x: 6000.0,
            y: 100.0,
            width: 700.0,
            height: 900.0,
        };
        let native_b = PixelRect {
            x: 180.0,
            y: 140.0,
            width: 760.0,
            height: 940.0,
        };
        let moved_c = PixelRect {
            x: 420.0,
            y: 280.0,
            width: 820.0,
            height: 980.0,
        };
        let b_frame = frame_for_rect(native_b, 2.0);
        let c_frame = frame_for_rect(moved_c, 1.5);
        let partial_samples = [
            (
                PixelRect {
                    x: moved_c.x,
                    y: moved_c.y,
                    width: old_target.width,
                    height: old_target.height,
                },
                1.5,
            ),
            (
                PixelRect {
                    x: old_target.x,
                    y: old_target.y,
                    width: moved_c.width,
                    height: moved_c.height,
                },
                1.5,
            ),
            (moved_c, 1.0),
        ];

        let setup = |name: String, kind: UserWindowGestureKind| {
            let settings_path = directory.path().join(name);
            let state = DesktopState::new(Some(settings_path.clone()), None, None);
            let old_request = state
                .register_native_geometry_request(&old_target, &GeometryApplyResult::default())
                .unwrap();
            let newer_request = state
                .register_native_geometry_request(&native_b, &GeometryApplyResult::default())
                .unwrap();
            assert!(state.resolve_native_geometry_requests(Some((old_target, 1.0))));
            assert!(state.resolve_native_geometry_requests(Some((native_b, 2.0))));
            assert!(!state.is_native_geometry_request_pending(old_request));
            assert!(!state.is_native_geometry_request_pending(newer_request));
            state.geometry.flush_frame(b_frame.clone());
            state.begin_user_window_gesture(TEST_MAIN_WINDOW_NUMBER, kind);
            state.note_user_window_gesture_frame(
                TEST_MAIN_WINDOW_NUMBER,
                (moved_c, 1.5),
                UserWindowGestureFrameSource::UserDragInput,
            );
            assert!(state.has_active_user_window_gesture());
            assert!(state.has_active_user_window_gesture_for(TEST_MAIN_WINDOW_NUMBER));
            let (frame, token) = state
                .validated_window_event_geometry(Some((moved_c, 1.5)))
                .expect("active main-window C accepted through production event entry");
            state.geometry.queue_event(frame, token);
            state.geometry.sync_pending();
            assert_eq!(
                state.settings.get().frame,
                Some(b_frame.clone()),
                "C must still be queued, not persisted yet"
            );
            assert_eq!(
                SettingsStore::load(Some(settings_path.clone())).get().frame,
                Some(b_frame.clone()),
                "disk must still contain B while C is queued"
            );
            (state, settings_path)
        };

        for (kind, kind_name) in [
            (UserWindowGestureKind::Move, "move"),
            (UserWindowGestureKind::Resize, "resize"),
        ] {
            // Delayed save: queue C, queue an untrusted stale frame, reject the
            // overlapping old native readback during the active gesture, and
            // let the debounce expire. C survives and persisted B is untouched
            // until then.
            for (index, sample) in partial_samples.iter().copied().enumerate() {
                let (state, settings_path) =
                    setup(format!("active-delay-{kind_name}-{index}.json"), kind);
                let stale_epoch = state.current_geometry_event_epoch();
                state
                    .geometry
                    .queue_event(frame_for_rect(sample.0, sample.1), stale_epoch);
                // Same main-window native notification path: a programmatic
                // update posts DidMove/DidResize/DPI with no drag input, then
                // its readback arrives. It must neither update the active
                // gesture frame nor evict queued C.
                state.note_user_window_gesture_frame(
                    TEST_MAIN_WINDOW_NUMBER,
                    sample,
                    UserWindowGestureFrameSource::ProgrammaticWindowUpdate,
                );
                assert!(state
                    .validated_window_event_geometry(Some(sample))
                    .is_none());
                state.geometry.sync_pending();
                assert_eq!(state.settings.get().frame, Some(b_frame.clone()));
                assert_eq!(
                    SettingsStore::load(Some(settings_path.clone())).get().frame,
                    Some(b_frame.clone())
                );
                wait_for_persisted_frame(&state, &settings_path, &c_frame);
                assert_eq!(state.settings.get().frame, Some(c_frame.clone()));
                assert_eq!(
                    SettingsStore::load(Some(settings_path)).get().frame,
                    Some(c_frame.clone())
                );
            }

            // Explicit Flush preserves queued C while rejecting old overlap.
            for (index, sample) in partial_samples.iter().copied().enumerate() {
                let (state, settings_path) =
                    setup(format!("active-flush-{kind_name}-{index}.json"), kind);
                let stale_epoch = state.current_geometry_event_epoch();
                state
                    .geometry
                    .queue_event(frame_for_rect(sample.0, sample.1), stale_epoch);
                // Same main-window native notification path: a programmatic
                // update posts DidMove/DidResize/DPI with no drag input, then
                // its readback arrives. It must neither update the active
                // gesture frame nor evict queued C.
                state.note_user_window_gesture_frame(
                    TEST_MAIN_WINDOW_NUMBER,
                    sample,
                    UserWindowGestureFrameSource::ProgrammaticWindowUpdate,
                );
                assert!(state
                    .validated_window_event_geometry(Some(sample))
                    .is_none());
                state.geometry.flush();
                assert_eq!(state.settings.get().frame, Some(c_frame.clone()));
                assert_eq!(
                    SettingsStore::load(Some(settings_path)).get().frame,
                    Some(c_frame.clone())
                );
            }

            // Stop/shutdown preserves queued C.
            for (index, sample) in partial_samples.iter().copied().enumerate() {
                let (state, settings_path) =
                    setup(format!("active-stop-{kind_name}-{index}.json"), kind);
                let stale_epoch = state.current_geometry_event_epoch();
                state
                    .geometry
                    .queue_event(frame_for_rect(sample.0, sample.1), stale_epoch);
                // Same main-window native notification path: a programmatic
                // update posts DidMove/DidResize/DPI with no drag input, then
                // its readback arrives. It must neither update the active
                // gesture frame nor evict queued C.
                state.note_user_window_gesture_frame(
                    TEST_MAIN_WINDOW_NUMBER,
                    sample,
                    UserWindowGestureFrameSource::ProgrammaticWindowUpdate,
                );
                assert!(state
                    .validated_window_event_geometry(Some(sample))
                    .is_none());
                state.geometry.shutdown();
                assert_eq!(state.settings.get().frame, Some(c_frame.clone()));
                assert_eq!(
                    SettingsStore::load(Some(settings_path)).get().frame,
                    Some(c_frame.clone())
                );
            }

            // Close/exit synchronous refresh reading back the old mixed frame
            // still saves C, which remains the latest accepted legal frame.
            for (index, sample) in partial_samples.iter().copied().enumerate() {
                let (state, settings_path) =
                    setup(format!("active-sync-{kind_name}-{index}.json"), kind);
                let stale_epoch = state.current_geometry_event_epoch();
                state
                    .geometry
                    .queue_event(frame_for_rect(sample.0, sample.1), stale_epoch);
                state.note_user_window_gesture_frame(
                    TEST_MAIN_WINDOW_NUMBER,
                    sample,
                    UserWindowGestureFrameSource::ProgrammaticWindowUpdate,
                );
                sync_persist_geometry_sample(&state, Some(sample));
                assert_eq!(state.settings.get().frame, Some(c_frame.clone()));
                assert_eq!(
                    SettingsStore::load(Some(settings_path)).get().frame,
                    Some(c_frame.clone())
                );
            }
            // Positive control: after a programmatic notification and old
            // readback are rejected, a later frame attributed to this
            // window's real drag/resize input is still accepted and saved.
            let (state, settings_path) = setup(format!("active-followup-{kind_name}.json"), kind);
            let old_sample = partial_samples[0];
            state.note_user_window_gesture_frame(
                TEST_MAIN_WINDOW_NUMBER,
                old_sample,
                UserWindowGestureFrameSource::ProgrammaticWindowUpdate,
            );
            assert!(state
                .validated_window_event_geometry(Some(old_sample))
                .is_none());
            let followup = (
                PixelRect {
                    x: 520.0,
                    y: 300.0,
                    width: 900.0,
                    height: 1040.0,
                },
                1.75_f64,
            );
            state.note_user_window_gesture_frame(
                TEST_MAIN_WINDOW_NUMBER,
                followup,
                UserWindowGestureFrameSource::UserDragInput,
            );
            let (followup_frame, followup_token) = state
                .validated_window_event_geometry(Some(followup))
                .expect("later real user gesture frame accepted");
            assert_eq!(followup_frame, frame_for_rect(followup.0, followup.1));
            state
                .geometry
                .queue_event(followup_frame.clone(), followup_token);
            state.geometry.flush();
            assert_eq!(state.settings.get().frame, Some(followup_frame.clone()));
            assert_eq!(
                SettingsStore::load(Some(settings_path)).get().frame,
                Some(followup_frame)
            );
        }
    }

    #[test]
    fn native_main_window_gesture_rejects_unrelated_and_overlapping_old_readbacks() {
        let directory = tempfile::tempdir().unwrap();
        let settings_path = directory.path().join("settings.json");
        let state = DesktopState::new(Some(settings_path.clone()), None, None);
        let historical = PixelRect {
            x: 6000.0,
            y: 100.0,
            width: 700.0,
            height: 900.0,
        };
        let native_b = PixelRect {
            x: 180.0,
            y: 140.0,
            width: 760.0,
            height: 940.0,
        };
        let moved_c = PixelRect {
            x: 420.0,
            y: 280.0,
            width: 820.0,
            height: 980.0,
        };
        let stray_old = PixelRect {
            x: 1500.0,
            y: 900.0,
            width: 700.0,
            height: 900.0,
        };
        let b_frame = frame_for_rect(native_b, 2.0);
        let old_request = state
            .register_native_geometry_request(&historical, &GeometryApplyResult::default())
            .unwrap();
        let newer_request = state
            .register_native_geometry_request(&native_b, &GeometryApplyResult::default())
            .unwrap();
        assert!(state.resolve_native_geometry_requests(Some((historical, 1.0))));
        assert!(state.resolve_native_geometry_requests(Some((native_b, 2.0))));
        assert!(!state.is_native_geometry_request_pending(old_request));
        assert!(!state.is_native_geometry_request_pending(newer_request));
        state.geometry.flush_frame(b_frame.clone());

        // A mouse gesture tied to another window is ignored entirely: it
        // neither arms the main window nor authorizes its old readback.
        let other_window = TEST_MAIN_WINDOW_NUMBER + 1;
        state.begin_user_window_gesture(other_window, UserWindowGestureKind::Move);
        state.note_user_window_gesture_frame(
            other_window,
            (moved_c, 1.5),
            UserWindowGestureFrameSource::UserDragInput,
        );
        assert!(!state.has_active_user_window_gesture());
        assert!(!state.has_active_user_window_gesture_for(TEST_MAIN_WINDOW_NUMBER));
        state.complete_user_window_gesture(other_window, Some((moved_c, 1.5)));
        assert!(state
            .validated_window_event_geometry(Some((historical, 1.0)))
            .is_none());
        assert_eq!(state.settings.get().frame, Some(b_frame.clone()));
        assert_eq!(
            SettingsStore::load(Some(settings_path.clone())).get().frame,
            Some(b_frame.clone())
        );

        // Real main-window drag starts: before the native frame notification
        // no sample is authorized, and another window's notifications cannot
        // advance or end this gesture.
        state.begin_user_window_gesture(TEST_MAIN_WINDOW_NUMBER, UserWindowGestureKind::Move);
        assert!(state.has_active_user_window_gesture());
        assert!(state.has_active_user_window_gesture_for(TEST_MAIN_WINDOW_NUMBER));
        assert!(state
            .validated_window_event_geometry(Some((moved_c, 1.5)))
            .is_none());
        state.note_user_window_gesture_frame(
            TEST_MAIN_WINDOW_NUMBER,
            (moved_c, 1.5),
            UserWindowGestureFrameSource::UserDragInput,
        );
        state.note_user_window_gesture_frame(
            other_window,
            (historical, 1.0),
            UserWindowGestureFrameSource::UserDragInput,
        );
        state.complete_user_window_gesture(other_window, Some((historical, 1.0)));
        assert!(state.has_active_user_window_gesture());

        // Old native readbacks overlapping the active drag (full old target,
        // old size/position mixes, old DPI, and an unrelated stale sample)
        // must all be rejected; none enters the queue or persists.
        let overlapping_old_samples = [
            (historical, 1.0),
            (
                PixelRect {
                    x: moved_c.x,
                    y: moved_c.y,
                    width: historical.width,
                    height: historical.height,
                },
                1.5,
            ),
            (
                PixelRect {
                    x: historical.x,
                    y: historical.y,
                    width: moved_c.width,
                    height: moved_c.height,
                },
                1.5,
            ),
            (moved_c, 1.0),
            (stray_old, 1.5),
        ];
        for sample in overlapping_old_samples {
            assert!(
                state
                    .validated_window_event_geometry(Some(sample))
                    .is_none(),
                "active main-window drag must reject old sample {sample:?}"
            );
            assert_eq!(state.settings.get().frame, Some(b_frame.clone()));
        }
        // Strict close/exit refresh during the active drag also rejects a
        // nonmatching native readback instead of treating it as novel.
        assert!(state
            .validated_event_geometry(Some((stray_old, 1.5)))
            .is_none());
        assert_eq!(state.settings.get().frame, Some(b_frame.clone()));

        // The actual current frame of the active main-window drag is accepted
        // and remains protected while queued; a later overlapping old sample
        // cannot discard it.
        let (c_frame, c_token) = state
            .validated_window_event_geometry(Some((moved_c, 1.5)))
            .expect("current active main-window frame accepted");
        state.geometry.queue_event(c_frame.clone(), c_token);
        state.geometry.sync_pending();
        assert_eq!(state.settings.get().frame, Some(b_frame.clone()));
        assert_eq!(
            SettingsStore::load(Some(settings_path.clone())).get().frame,
            Some(b_frame.clone())
        );
        assert!(state
            .validated_window_event_geometry(Some((historical, 1.0)))
            .is_none());
        assert_eq!(state.settings.get().frame, Some(b_frame.clone()));
        state.geometry.flush();
        assert_eq!(state.settings.get().frame, Some(c_frame.clone()));
        assert_eq!(
            SettingsStore::load(Some(settings_path.clone())).get().frame,
            Some(c_frame.clone())
        );
        state.complete_user_window_gesture(TEST_MAIN_WINDOW_NUMBER, Some((moved_c, 1.5)));
        assert!(!state.has_active_user_window_gesture());
        // The confirmed old request and the consumed current gesture cannot
        // authorize repeated identical native readbacks.
        for _ in 0..3 {
            assert!(state
                .validated_window_event_geometry(Some((moved_c, 1.5)))
                .is_none());
            assert!(state
                .validated_window_event_geometry(Some((historical, 1.0)))
                .is_none());
        }
        assert_eq!(state.settings.get().frame, Some(c_frame.clone()));
        assert_eq!(
            SettingsStore::load(Some(settings_path.clone())).get().frame,
            Some(c_frame.clone())
        );

        // The same protection holds while a real main-window resize is live:
        // old native frames are rejected and the current resized frame is
        // accepted and persisted with its DPI.
        let resized = PixelRect {
            x: 520.0,
            y: 260.0,
            width: 760.0,
            height: 900.0,
        };
        let resized_frame = frame_for_rect(resized, 1.5);
        state.begin_user_window_gesture(TEST_MAIN_WINDOW_NUMBER, UserWindowGestureKind::Resize);
        state.note_user_window_gesture_frame(
            TEST_MAIN_WINDOW_NUMBER,
            (resized, 1.5),
            UserWindowGestureFrameSource::UserDragInput,
        );
        assert!(state.has_active_user_window_gesture_for(TEST_MAIN_WINDOW_NUMBER));
        for sample in [
            (historical, 1.0),
            (stray_old, 1.5),
            (
                PixelRect {
                    x: resized.x,
                    y: resized.y,
                    width: historical.width,
                    height: historical.height,
                },
                1.5,
            ),
        ] {
            assert!(state
                .validated_window_event_geometry(Some(sample))
                .is_none());
            assert!(state.validated_event_geometry(Some(sample)).is_none());
        }
        let (frame, token) = state
            .validated_window_event_geometry(Some((resized, 1.5)))
            .expect("current live-resize frame accepted");
        assert_eq!(frame, resized_frame);
        state.geometry.queue_event(frame, token);
        state.geometry.sync_pending();
        assert_eq!(state.settings.get().frame, Some(c_frame.clone()));
        state.complete_user_window_resize_gesture(TEST_MAIN_WINDOW_NUMBER, Some((resized, 1.5)));
        assert!(!state.has_active_user_window_gesture());
        state.geometry.flush();
        assert_eq!(state.settings.get().frame, Some(resized_frame.clone()));
        assert_eq!(
            SettingsStore::load(Some(settings_path)).get().frame,
            Some(resized_frame)
        );
    }

    #[test]
    fn released_native_gesture_final_frame_saves_historical_axis_from_native_and_moved_baselines() {
        let directory = tempfile::tempdir().unwrap();
        let historical = PixelRect {
            x: 80.0,
            y: 70.0,
            width: 640.0,
            height: 880.0,
        };
        let native_b = PixelRect {
            x: 180.0,
            y: 140.0,
            width: 760.0,
            height: 940.0,
        };
        let moved_c = PixelRect {
            x: 420.0,
            y: 280.0,
            width: 820.0,
            height: 980.0,
        };
        for (name, from_moved_c, size_axis) in [
            ("released-native-pos", false, false),
            ("released-native-size", false, true),
            ("released-moved-pos", true, false),
            ("released-moved-size", true, true),
        ] {
            let settings_path = directory.path().join(format!("{name}.json"));
            let state = DesktopState::new(Some(settings_path.clone()), None, None);
            let old_request = state
                .register_native_geometry_request(&historical, &GeometryApplyResult::default())
                .unwrap();
            assert!(state.resolve_native_geometry_requests(Some((historical, 2.0))));
            assert!(!state.is_native_geometry_request_pending(old_request));
            let native_request = state
                .register_native_geometry_request(&native_b, &GeometryApplyResult::default())
                .unwrap();
            assert!(state.resolve_native_geometry_requests(Some((native_b, 2.0))));
            assert!(!state.is_native_geometry_request_pending(native_request));
            state.geometry.flush_frame(frame_for_rect(native_b, 2.0));
            let (baseline_rect, baseline_scale) = if from_moved_c {
                let (frame, token) = accept_user_window_event(&state, (moved_c, 1.5))
                    .expect("manual move C accepted");
                state.geometry.queue_event(frame.clone(), token);
                state.geometry.flush();
                assert_eq!(state.settings.get().frame, Some(frame.clone()));
                assert_eq!(
                    SettingsStore::load(Some(settings_path.clone())).get().frame,
                    Some(frame)
                );
                (moved_c, 1.5)
            } else {
                (native_b, 2.0)
            };
            let direct = if size_axis {
                PixelRect {
                    x: baseline_rect.x,
                    y: baseline_rect.y,
                    width: historical.width,
                    height: historical.height,
                }
            } else {
                PixelRect {
                    x: historical.x,
                    y: historical.y,
                    width: baseline_rect.width,
                    height: baseline_rect.height,
                }
            };
            let kind = if size_axis {
                UserWindowGestureKind::Resize
            } else {
                UserWindowGestureKind::Move
            };
            let live_intermediate = if size_axis {
                PixelRect {
                    x: baseline_rect.x + 30.0,
                    y: baseline_rect.y + 20.0,
                    width: baseline_rect.width - 60.0,
                    height: baseline_rect.height - 40.0,
                }
            } else {
                PixelRect {
                    x: baseline_rect.x + 50.0,
                    y: baseline_rect.y + 40.0,
                    width: baseline_rect.width,
                    height: baseline_rect.height,
                }
            };

            // Native drag/resize reports intermediate frames during the
            // operation, then the button is released before the final frame
            // reaches Moved/Resized. The released final frame is authorized
            // once and saves the historical axis while preserving the other.
            complete_released_native_gesture(
                &state,
                kind,
                (live_intermediate, baseline_scale),
                (direct, baseline_scale),
            );
            assert!(!state.has_active_user_window_gesture());
            let expected = frame_for_rect(direct, baseline_scale);
            let (frame, token) = state
                .validated_window_event_geometry(Some((direct, baseline_scale)))
                .expect("released final frame accepted through production event entry");
            assert_eq!(frame, expected);
            state.geometry.queue_event(frame.clone(), token);
            wait_for_persisted_frame(&state, &settings_path, &frame);
            assert_eq!(state.settings.get().frame, Some(frame.clone()));
            assert_eq!(
                SettingsStore::load(Some(settings_path.clone())).get().frame,
                Some(frame.clone())
            );
            if size_axis {
                assert_eq!((frame.x, frame.y), (baseline_rect.x, baseline_rect.y));
                assert_eq!((frame.width, frame.height), (640.0, 880.0));
            } else {
                assert_eq!((frame.x, frame.y), (80.0, 70.0));
                assert_eq!(
                    (frame.width, frame.height),
                    (baseline_rect.width, baseline_rect.height)
                );
            }
            assert_eq!(frame.scale_factor, baseline_scale);

            // Once the released final frame has been delivered, repeating the
            // exact same rectangle/DPI cannot borrow the gesture evidence.
            assert!(state
                .validated_window_event_geometry(Some((direct, baseline_scale)))
                .is_none());
            assert!(state
                .validated_event_geometry(Some((direct, baseline_scale)))
                .is_none());
            state.geometry.sync_pending();
            assert_eq!(state.settings.get().frame, Some(expected.clone()));
            assert_eq!(
                SettingsStore::load(Some(settings_path)).get().frame,
                Some(expected)
            );
        }
    }

    #[test]
    fn released_native_final_saves_once_via_close_refresh_and_rejects_active_old_refresh() {
        let directory = tempfile::tempdir().unwrap();
        let settings_path = directory.path().join("settings.json");
        let state = DesktopState::new(Some(settings_path.clone()), None, None);
        let historical = PixelRect {
            x: 80.0,
            y: 70.0,
            width: 640.0,
            height: 880.0,
        };
        let native_b = PixelRect {
            x: 180.0,
            y: 140.0,
            width: 760.0,
            height: 940.0,
        };
        let old_request = state
            .register_native_geometry_request(&historical, &GeometryApplyResult::default())
            .unwrap();
        assert!(state.resolve_native_geometry_requests(Some((historical, 2.0))));
        assert!(!state.is_native_geometry_request_pending(old_request));
        state.geometry.flush_frame(frame_for_rect(native_b, 2.0));
        let direct_position = PixelRect {
            x: historical.x,
            y: historical.y,
            width: native_b.width,
            height: native_b.height,
        };
        let live_intermediate = PixelRect {
            x: native_b.x + 40.0,
            y: native_b.y + 30.0,
            width: native_b.width,
            height: native_b.height,
        };
        complete_released_native_gesture(
            &state,
            UserWindowGestureKind::Move,
            (live_intermediate, 2.0),
            (direct_position, 2.0),
        );
        // Close/exit synchronous refresh is strict, but it still honors the
        // single released native final matching the active window frame.
        sync_persist_geometry_sample(&state, Some((direct_position, 2.0)));
        let expected = frame_for_rect(direct_position, 2.0);
        assert_eq!(state.settings.get().frame, Some(expected.clone()));
        assert_eq!(
            SettingsStore::load(Some(settings_path.clone())).get().frame,
            Some(expected.clone())
        );
        // Repeating the same readback after consuming the released final
        // cannot save again or trigger a fresh authorization.
        assert!(state
            .validated_event_geometry(Some((direct_position, 2.0)))
            .is_none());
        assert!(state
            .validated_window_event_geometry(Some((direct_position, 2.0)))
            .is_none());
        sync_persist_geometry_sample(&state, Some((direct_position, 2.0)));
        assert_eq!(state.settings.get().frame, Some(expected.clone()));
        assert_eq!(
            SettingsStore::load(Some(settings_path)).get().frame,
            Some(expected)
        );
    }

    #[test]
    fn early_release_readback_waits_for_the_native_historical_move() {
        let directory = tempfile::tempdir().unwrap();
        let settings_path = directory.path().join("settings.json");
        let state = DesktopState::new(Some(settings_path.clone()), None, None);
        let historical = PixelRect {
            x: 3032.0,
            y: 116.0,
            width: 752.0,
            height: 1240.0,
        };
        let away = PixelRect {
            x: 978.0,
            y: 156.0,
            height: 874.0,
            ..historical
        };
        let final_rect = PixelRect {
            x: historical.x,
            y: historical.y,
            ..away
        };
        let intermediate = PixelRect {
            x: 3008.0,
            y: 124.0,
            ..away
        };
        let request = state
            .register_native_geometry_request(&historical, &GeometryApplyResult::default())
            .unwrap();
        assert!(state.resolve_native_geometry_requests(Some((historical, 2.0))));
        assert!(!state.is_native_geometry_request_pending(request));
        let away_frame = frame_for_rect(away, 2.0);
        state.geometry.flush_frame(away_frame.clone());

        state.begin_user_window_gesture(TEST_MAIN_WINDOW_NUMBER, UserWindowGestureKind::Move);
        state.note_user_window_gesture_frame(
            TEST_MAIN_WINDOW_NUMBER,
            (intermediate, 2.0),
            UserWindowGestureFrameSource::UserDragInput,
        );
        let final_sample = Some((final_rect, 2.0));
        state.complete_user_window_gesture_fallback(TEST_MAIN_WINDOW_NUMBER, final_sample);
        assert!(state.has_active_user_window_gesture());
        sync_persist_geometry_sample(&state, final_sample);
        assert_eq!(
            SettingsStore::load(Some(settings_path.clone())).get().frame,
            Some(away_frame)
        );

        state.note_user_window_gesture_frame(
            TEST_MAIN_WINDOW_NUMBER,
            (final_rect, 2.0),
            UserWindowGestureFrameSource::UserDragInput,
        );
        state.complete_user_window_gesture(TEST_MAIN_WINDOW_NUMBER, final_sample);
        let (frame, token) = state
            .validated_window_event_geometry(final_sample)
            .expect("verified native final move saves the historical position");
        state.geometry.flush_event_frame(frame, token);
        assert!(state
            .validated_window_event_geometry(final_sample)
            .is_none());
        assert_eq!(
            SettingsStore::load(Some(settings_path)).get().frame,
            Some(frame_for_rect(final_rect, 2.0))
        );
    }

    #[test]
    fn release_hooks_never_promote_old_mixed_snapshot_and_queued_c_survives_close() {
        let directory = tempfile::tempdir().unwrap();
        let old_target = PixelRect {
            x: 6000.0,
            y: 100.0,
            width: 700.0,
            height: 900.0,
        };
        let native_b = PixelRect {
            x: 180.0,
            y: 140.0,
            width: 760.0,
            height: 940.0,
        };
        let moved_c = PixelRect {
            x: 420.0,
            y: 280.0,
            width: 820.0,
            height: 980.0,
        };
        let b_frame = frame_for_rect(native_b, 2.0);
        let c_frame = frame_for_rect(moved_c, 1.5);
        let old_mixed_samples = [
            (
                PixelRect {
                    x: moved_c.x,
                    y: moved_c.y,
                    width: old_target.width,
                    height: old_target.height,
                },
                1.5,
            ),
            (
                PixelRect {
                    x: old_target.x,
                    y: old_target.y,
                    width: moved_c.width,
                    height: moved_c.height,
                },
                1.5,
            ),
            (moved_c, 1.0),
        ];

        let setup = |name: String, kind: UserWindowGestureKind| {
            let settings_path = directory.path().join(name);
            let state = DesktopState::new(Some(settings_path.clone()), None, None);
            let old_request = state
                .register_native_geometry_request(&old_target, &GeometryApplyResult::default())
                .unwrap();
            let newer_request = state
                .register_native_geometry_request(&native_b, &GeometryApplyResult::default())
                .unwrap();
            assert!(state.resolve_native_geometry_requests(Some((old_target, 1.0))));
            assert!(state.resolve_native_geometry_requests(Some((native_b, 2.0))));
            assert!(!state.is_native_geometry_request_pending(old_request));
            assert!(!state.is_native_geometry_request_pending(newer_request));
            state.geometry.flush_frame(b_frame.clone());
            state.begin_user_window_gesture(TEST_MAIN_WINDOW_NUMBER, kind);
            state.note_user_window_gesture_frame(
                TEST_MAIN_WINDOW_NUMBER,
                (moved_c, 1.5),
                UserWindowGestureFrameSource::UserDragInput,
            );
            let (frame, token) = state
                .validated_window_event_geometry(Some((moved_c, 1.5)))
                .expect("active main-window C accepted through production event entry");
            state.geometry.queue_event(frame, token);
            state.geometry.sync_pending();
            assert_eq!(state.settings.get().frame, Some(b_frame.clone()));
            assert_eq!(
                SettingsStore::load(Some(settings_path.clone())).get().frame,
                Some(b_frame.clone())
            );
            (state, settings_path)
        };

        for (hook, kind, hook_name) in [
            (
                UserWindowGestureEndSource::MouseRelease,
                UserWindowGestureKind::Move,
                "mouse-release",
            ),
            (
                UserWindowGestureEndSource::LiveResizeEnd,
                UserWindowGestureKind::Resize,
                "live-resize-end",
            ),
            (
                UserWindowGestureEndSource::ReleaseFallback,
                UserWindowGestureKind::Resize,
                "release-fallback",
            ),
        ] {
            for (index, release_sample) in old_mixed_samples.iter().copied().enumerate() {
                let (state, settings_path) =
                    setup(format!("release-old-mixed-{hook_name}-{index}.json"), kind);
                // The release hook happens to read an old mixed frame (C
                // position + old size, old position + C size, or C rect + old
                // DPI). Ending the gesture must not promote that snapshot.
                match hook {
                    UserWindowGestureEndSource::MouseRelease => state.complete_user_window_gesture(
                        TEST_MAIN_WINDOW_NUMBER,
                        Some(release_sample),
                    ),
                    UserWindowGestureEndSource::LiveResizeEnd => state
                        .complete_user_window_resize_gesture(
                            TEST_MAIN_WINDOW_NUMBER,
                            Some(release_sample),
                        ),
                    UserWindowGestureEndSource::ReleaseFallback => state
                        .complete_user_window_gesture_fallback(
                            TEST_MAIN_WINDOW_NUMBER,
                            Some(release_sample),
                        ),
                }
                assert!(!state.has_active_user_window_gesture());
                assert!(state
                    .validated_event_geometry(Some(release_sample))
                    .is_none());
                assert!(state
                    .validated_window_event_geometry(Some(release_sample))
                    .is_none());
                // Close/exit synchronous refresh reads the same old mixed
                // snapshot, rejects it, flushes from the queue, and keeps C.
                sync_persist_geometry_sample(&state, Some(release_sample));
                assert_eq!(state.settings.get().frame, Some(c_frame.clone()));
                assert_eq!(
                    SettingsStore::load(Some(settings_path)).get().frame,
                    Some(c_frame.clone())
                );
            }
        }
    }

    #[test]
    fn cancel_replacement_request_and_recovery_clear_residual_gesture_authorization() {
        let directory = tempfile::tempdir().unwrap();
        let baseline = PixelRect {
            x: 180.0,
            y: 140.0,
            width: 760.0,
            height: 940.0,
        };
        let baseline_frame = frame_for_rect(baseline, 2.0);
        let residual = PixelRect {
            x: 420.0,
            y: 280.0,
            width: 820.0,
            height: 980.0,
        };
        let residual_sample = (residual, 1.5);
        let new_rect = PixelRect {
            x: 300.0,
            y: 220.0,
            width: 800.0,
            height: 960.0,
        };

        let fresh_state = |name: &str| {
            let settings_path = directory.path().join(name);
            let state = DesktopState::new(Some(settings_path.clone()), None, None);
            state.geometry.flush_frame(baseline_frame.clone());
            (state, settings_path)
        };

        // Active gesture cancelled before any readback: its latest observed
        // frame is denied and can never become a strict or production frame.
        let (state, settings_path) = fresh_state("cancel-active.json");
        state.begin_user_window_gesture(TEST_MAIN_WINDOW_NUMBER, UserWindowGestureKind::Move);
        state.note_user_window_gesture_frame(
            TEST_MAIN_WINDOW_NUMBER,
            residual_sample,
            UserWindowGestureFrameSource::UserDragInput,
        );
        state.cancel_user_window_gesture(TEST_MAIN_WINDOW_NUMBER);
        assert!(!state.has_active_user_window_gesture());
        assert!(state
            .validated_window_event_geometry(Some(residual_sample))
            .is_none());
        assert!(state
            .validated_event_geometry(Some(residual_sample))
            .is_none());
        sync_persist_geometry_sample(&state, Some(residual_sample));
        assert_eq!(state.settings.get().frame, Some(baseline_frame.clone()));
        assert_eq!(
            SettingsStore::load(Some(settings_path)).get().frame,
            Some(baseline_frame.clone())
        );

        // A completed gesture left an unconsumed final-frame authorization;
        // cancelling clears and denies that residual final frame too.
        let (state, settings_path) = fresh_state("cancel-completed.json");
        state.begin_user_window_gesture(TEST_MAIN_WINDOW_NUMBER, UserWindowGestureKind::Move);
        state.note_user_window_gesture_frame(
            TEST_MAIN_WINDOW_NUMBER,
            residual_sample,
            UserWindowGestureFrameSource::UserDragInput,
        );
        state.complete_user_window_gesture(TEST_MAIN_WINDOW_NUMBER, Some(residual_sample));
        state.cancel_user_window_gesture(TEST_MAIN_WINDOW_NUMBER);
        assert!(state
            .validated_window_event_geometry(Some(residual_sample))
            .is_none());
        assert!(state
            .validated_event_geometry(Some(residual_sample))
            .is_none());
        sync_persist_geometry_sample(&state, Some(residual_sample));
        assert_eq!(state.settings.get().frame, Some(baseline_frame.clone()));
        assert_eq!(
            SettingsStore::load(Some(settings_path)).get().frame,
            Some(baseline_frame.clone())
        );

        // A new move or resize must replace the old move even when AppKit
        // consumed the first gesture's mouse-up in its tracking loop.
        for kind in [UserWindowGestureKind::Move, UserWindowGestureKind::Resize] {
            let (state, settings_path) = fresh_state(&format!("replace-active-{kind:?}.json"));
            state.begin_user_window_gesture(TEST_MAIN_WINDOW_NUMBER, UserWindowGestureKind::Move);
            state.note_user_window_gesture_frame(
                TEST_MAIN_WINDOW_NUMBER,
                residual_sample,
                UserWindowGestureFrameSource::UserDragInput,
            );
            state.begin_user_window_gesture(TEST_MAIN_WINDOW_NUMBER, kind);
            assert!(state.has_active_user_window_gesture());
            assert!(state
                .validated_window_event_geometry(Some(residual_sample))
                .is_none());
            assert!(state
                .validated_event_geometry(Some(residual_sample))
                .is_none());
            sync_persist_geometry_sample(&state, Some(residual_sample));
            assert_eq!(state.settings.get().frame, Some(baseline_frame.clone()));
            assert_eq!(
                SettingsStore::load(Some(settings_path)).get().frame,
                Some(baseline_frame.clone())
            );
        }

        // Starting a new native request clears the previous gesture's
        // unconsumed final grant. Even after D is confirmed and saved, the
        // old gesture frame A delivered again cannot enter the queue or
        // overwrite D.
        let (state, settings_path) = fresh_state("new-request.json");
        state.begin_user_window_gesture(TEST_MAIN_WINDOW_NUMBER, UserWindowGestureKind::Move);
        state.note_user_window_gesture_frame(
            TEST_MAIN_WINDOW_NUMBER,
            residual_sample,
            UserWindowGestureFrameSource::UserDragInput,
        );
        state.complete_user_window_gesture(TEST_MAIN_WINDOW_NUMBER, Some(residual_sample));
        let request = state
            .register_native_geometry_request(&new_rect, &GeometryApplyResult::default())
            .expect("new native geometry request registered");
        assert!(state.resolve_native_geometry_requests(Some((new_rect, 1.25))));
        assert!(!state.is_native_geometry_request_pending(request));
        let new_frame = frame_for_rect(new_rect, 1.25);
        state.queue_geometry_frame_and_flush(new_frame.clone());
        assert_eq!(state.settings.get().frame, Some(new_frame.clone()));
        assert_eq!(
            SettingsStore::load(Some(settings_path.clone())).get().frame,
            Some(new_frame.clone())
        );
        assert!(state
            .validated_window_event_geometry(Some(residual_sample))
            .is_none());
        assert!(state
            .validated_event_geometry(Some(residual_sample))
            .is_none());
        sync_persist_geometry_sample(&state, Some(residual_sample));
        thread::sleep(Duration::from_millis(320));
        state.geometry.sync_pending();
        assert_eq!(state.settings.get().frame, Some(new_frame.clone()));
        assert_eq!(
            SettingsStore::load(Some(settings_path)).get().frame,
            Some(new_frame.clone())
        );

        // Recovery start (activation adoption forced into coordination)
        // clears the same residual authorization as well.
        let (state, settings_path) = fresh_state("recovery-start.json");
        state.begin_user_window_gesture(TEST_MAIN_WINDOW_NUMBER, UserWindowGestureKind::Move);
        state.note_user_window_gesture_frame(
            TEST_MAIN_WINDOW_NUMBER,
            residual_sample,
            UserWindowGestureFrameSource::UserDragInput,
        );
        state.complete_user_window_gesture(TEST_MAIN_WINDOW_NUMBER, Some(residual_sample));
        let gate = lock_geometry_gate(&state);
        assert_eq!(
            try_adopt_geometry_for_activation(&state, None),
            GeometryAdoption::Coordinate(None)
        );
        drop(gate);
        assert!(state
            .validated_window_event_geometry(Some(residual_sample))
            .is_none());
        assert!(state
            .validated_event_geometry(Some(residual_sample))
            .is_none());
        sync_persist_geometry_sample(&state, Some(residual_sample));
        assert_eq!(state.settings.get().frame, Some(baseline_frame.clone()));
        assert_eq!(
            SettingsStore::load(Some(settings_path)).get().frame,
            Some(baseline_frame.clone())
        );

        // Fast adoption can replace settings without registering a native
        // request. It must still deny the previous gesture's pending final.
        let (state, settings_path) = fresh_state("fast-adoption.json");
        state.begin_user_window_gesture(TEST_MAIN_WINDOW_NUMBER, UserWindowGestureKind::Move);
        state.note_user_window_gesture_frame(
            TEST_MAIN_WINDOW_NUMBER,
            residual_sample,
            UserWindowGestureFrameSource::UserDragInput,
        );
        state.complete_user_window_gesture(TEST_MAIN_WINDOW_NUMBER, Some(residual_sample));
        let new_frame = frame_for_rect(new_rect, 1.25);
        assert_eq!(
            try_adopt_geometry_for_activation(&state, Some(&new_frame)),
            GeometryAdoption::Fast
        );
        state.geometry.flush();
        assert_eq!(state.settings.get().frame, Some(new_frame.clone()));
        assert!(state
            .validated_window_event_geometry(Some(residual_sample))
            .is_none());
        sync_persist_geometry_sample(&state, Some(residual_sample));
        assert_eq!(state.settings.get().frame, Some(new_frame.clone()));
        assert_eq!(
            SettingsStore::load(Some(settings_path)).get().frame,
            Some(new_frame)
        );
    }
}
