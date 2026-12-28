//! Associates macOS window-drag/resize input with the DeskTodo main window.
//!
//! `NSWindowWillMoveNotification` and
//! `NSWindowWillStartLiveResizeNotification` are posted by AppKit for native
//! user drags/resizes. Frame notifications are only attributed to this
//! window's gesture when the application's current event is a left-mouse drag
//! for the same window; programmatic `DidMove`, `DidResize`, and
//! `DidChangeBackingProperties` notifications never authorize geometry. Mouse
//! release, live-resize end, and the release fallback close the gesture but
//! never promote the snapshot read at that instant into a final frame. A final
//! frame already observed from real drag/resize input remains valid for one
//! late Moved/Resized readback, while cancellation, replacement, a new native
//! request, or recovery start clears residual authorization.

use crate::desktop::{DesktopState, UserWindowGestureFrameSource, UserWindowGestureKind};
use block2::RcBlock;
use core_graphics::display::CGDisplay;
use objc2::runtime::AnyObject;
use objc2_app_kit::{
    NSApplication, NSEvent, NSEventMask, NSEventType, NSView, NSWindow,
    NSWindowDidChangeBackingPropertiesNotification, NSWindowDidEndLiveResizeNotification,
    NSWindowDidMoveNotification, NSWindowDidResizeNotification, NSWindowWillMoveNotification,
    NSWindowWillStartLiveResizeNotification,
};
use objc2_foundation::{
    MainThreadMarker, NSNotification, NSNotificationCenter, NSNotificationName,
};
use std::ptr::NonNull;
use std::sync::Arc;
use tauri::WebviewWindow;

pub(crate) fn install(window: &WebviewWindow, state: &Arc<DesktopState>) {
    let Ok(raw_window) = window.ns_window() else {
        eprintln!("无法读取主窗口原生句柄，macOS 用户几何操作来源不可用");
        return;
    };
    if raw_window.is_null() {
        return;
    }
    let window_ptr = raw_window as usize;
    let window_number = unsafe { (&*(raw_window as *const NSWindow)).windowNumber() };
    state.set_user_window_gesture_window_number(window_number);

    let center = NSNotificationCenter::defaultCenter();
    let window_object: &AnyObject = unsafe { &*(raw_window as *const AnyObject) };

    let begin_move = {
        let weak = Arc::downgrade(state);
        RcBlock::new(move |_notification: NonNull<NSNotification>| {
            if let Some(state) = weak.upgrade() {
                state.begin_user_window_gesture(window_number, UserWindowGestureKind::Move);
            }
        })
    };
    observe(
        &center,
        unsafe { NSWindowWillMoveNotification },
        window_object,
        &begin_move,
    );

    let begin_resize = {
        let weak = Arc::downgrade(state);
        RcBlock::new(move |_notification: NonNull<NSNotification>| {
            if let Some(state) = weak.upgrade() {
                state.begin_user_window_gesture(window_number, UserWindowGestureKind::Resize);
            }
        })
    };
    observe(
        &center,
        unsafe { NSWindowWillStartLiveResizeNotification },
        window_object,
        &begin_resize,
    );

    let note_frame = {
        let weak = Arc::downgrade(state);
        RcBlock::new(move |_notification: NonNull<NSNotification>| {
            if let Some(state) = weak.upgrade() {
                if let Some(sample) = window_geometry_sample(window_ptr) {
                    let source = if current_event_is_main_window_drag(window_number) {
                        UserWindowGestureFrameSource::UserDragInput
                    } else {
                        UserWindowGestureFrameSource::ProgrammaticWindowUpdate
                    };
                    state.note_user_window_gesture_frame(window_number, sample, source);
                }
            }
        })
    };
    observe(
        &center,
        unsafe { NSWindowDidMoveNotification },
        window_object,
        &note_frame,
    );
    observe(
        &center,
        unsafe { NSWindowDidResizeNotification },
        window_object,
        &note_frame,
    );
    observe(
        &center,
        unsafe { NSWindowDidChangeBackingPropertiesNotification },
        window_object,
        &note_frame,
    );

    let end_resize = {
        let weak = Arc::downgrade(state);
        RcBlock::new(move |_notification: NonNull<NSNotification>| {
            if let Some(state) = weak.upgrade() {
                let release_sample = window_geometry_sample(window_ptr);
                state.complete_user_window_resize_gesture(window_number, release_sample);
            }
        })
    };
    observe(
        &center,
        unsafe { NSWindowDidEndLiveResizeNotification },
        window_object,
        &end_resize,
    );

    let local_mouse_up = {
        let weak = Arc::downgrade(state);
        RcBlock::new(move |event: NonNull<NSEvent>| -> *mut NSEvent {
            let event_ref = unsafe { event.as_ref() };
            match event_ref.r#type() {
                NSEventType::LeftMouseUp => {
                    if let Some(state) = weak.upgrade() {
                        if state.has_active_user_window_gesture_for(window_number) {
                            let release_sample = window_geometry_sample(window_ptr);
                            state.complete_user_window_gesture(window_number, release_sample);
                        }
                    }
                }
                NSEventType::MouseCancelled if event_ref.windowNumber() == window_number => {
                    if let Some(state) = weak.upgrade() {
                        state.cancel_user_window_gesture(window_number);
                    }
                }
                _ => {}
            }
            event.as_ptr()
        })
    };
    let mask = NSEventMask::LeftMouseUp | NSEventMask::MouseCancelled;
    match unsafe { NSEvent::addLocalMonitorForEventsMatchingMask_handler(mask, &local_mouse_up) } {
        Some(monitor) => {
            // One main window for the process lifetime; keep the returned
            // monitor token alive until process exit.
            std::mem::forget(monitor);
        }
        None => {
            eprintln!("无法安装 macOS 本窗口鼠标释放监视器");
        }
    }
}

/// Fallback when the local mouse-up monitor did not observe the release but
/// a native main-window gesture was already started by AppKit's drag/resize
/// notifications. Global button state never starts or authorizes a gesture:
/// only an already-active main-window gesture may end, and only once the
/// buttons are released. The snapshot read here is untrusted and can never
/// become the final frame by itself; the final candidate is the latest frame
/// already observed from this window's real drag/resize input.
#[cfg(not(test))]
pub(crate) fn complete_released_gesture_if_needed(window: &WebviewWindow, state: &DesktopState) {
    if !state.has_active_user_window_gesture() || NSEvent::pressedMouseButtons() != 0 {
        return;
    }
    let Ok(raw_window) = window.ns_window() else {
        return;
    };
    if raw_window.is_null() {
        return;
    }
    let window_ptr = raw_window as usize;
    let window_number = unsafe { (&*(raw_window as *const NSWindow)).windowNumber() };
    if !state.has_active_user_window_gesture_for(window_number) {
        return;
    }
    let release_sample = window_geometry_sample(window_ptr);
    state.complete_user_window_gesture_fallback(window_number, release_sample);
}

/// Programmatic frame changes post `DidMove`/`DidResize` notifications with
/// either no current event or an AppKit-defined one. Only a left-mouse drag
/// whose event targets this main window is evidence of a real user drag or
/// live resize for this window.
fn current_event_is_main_window_drag(window_number: isize) -> bool {
    let Some(mtm) = MainThreadMarker::new() else {
        return false;
    };
    let app = NSApplication::sharedApplication(mtm);
    let Some(event) = app.currentEvent() else {
        return false;
    };
    event.r#type() == NSEventType::LeftMouseDragged && event.windowNumber() == window_number
}

fn observe(
    center: &NSNotificationCenter,
    name: &NSNotificationName,
    window_object: &AnyObject,
    block: &block2::DynBlock<dyn Fn(NonNull<NSNotification>)>,
) {
    let observer = unsafe {
        center.addObserverForName_object_queue_usingBlock(
            Some(name),
            Some(window_object),
            None,
            block,
        )
    };
    // The app has one main window for the process lifetime.
    std::mem::forget(observer);
}

fn window_geometry_sample(window_ptr: usize) -> Option<(crate::window_layout::PixelRect, f64)> {
    let window = unsafe { &*(window_ptr as *const NSWindow) };
    let frame = window.frame();
    let content_view = window.contentView()?;
    let content_frame = NSView::frame(&content_view);
    let scale = window.backingScaleFactor();
    if !scale.is_finite() || !(0.25..=8.0).contains(&scale) {
        return None;
    }
    let main_display_height = CGDisplay::main().pixels_high() as f64;
    let rect = crate::window_layout::PixelRect {
        x: (frame.origin.x * scale).round(),
        y: ((main_display_height - (frame.origin.y + frame.size.height)) * scale).round(),
        width: (content_frame.size.width * scale).round(),
        height: (content_frame.size.height * scale).round(),
    };
    (rect.x.is_finite()
        && rect.y.is_finite()
        && rect.width.is_finite()
        && rect.height.is_finite()
        && rect.width > 0.0
        && rect.height > 0.0)
        .then_some((rect, scale))
}
