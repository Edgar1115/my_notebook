//! Associates macOS window-drag/resize input with the DeskTodo main window.
//!
//! `NSWindowWillMoveNotification` and
//! `NSWindowWillStartLiveResizeNotification` are posted by AppKit for native
//! user drags/resizes. A move is tied to the main window's title-bar press or
//! AppKit's will-move notification, then to movement of the physical pointer
//! during that same press. WindowServer can drag the window without updating
//! AppKit's current event. Resizing still uses AppKit's live-resize input.
//! A release snapshot by itself does not grant geometry. A final
//! frame already observed from real drag/resize input remains valid for one
//! late Moved/Resized readback, while cancellation, replacement, a new native
//! request, or recovery start clears residual authorization.

use crate::desktop::{DesktopState, UserWindowGestureFrameSource, UserWindowGestureKind};
use block2::RcBlock;
use core_graphics::display::CGDisplay;
use core_graphics::event::CGEventType;
use core_graphics::event_source::CGEventSourceStateID;
use objc2::runtime::AnyObject;
use objc2_app_kit::{
    NSApplication, NSEvent, NSEventMask, NSEventType, NSView, NSWindow,
    NSWindowDidChangeBackingPropertiesNotification, NSWindowDidEndLiveResizeNotification,
    NSWindowDidMoveNotification, NSWindowDidResizeNotification, NSWindowWillMoveNotification,
    NSWindowWillStartLiveResizeNotification,
};
use objc2_foundation::{
    MainThreadMarker, NSNotification, NSNotificationCenter, NSNotificationName, NSPoint, NSRect,
};
use std::cell::Cell;
use std::ptr::NonNull;
use std::rc::Rc;
use std::sync::Arc;
use tauri::WebviewWindow;

// AppKit reports the window and pointer in screen points. Compare in that
// space so changing the window's backing scale does not change the drag delta.
const DRAG_TOLERANCE: f64 = 3.0;
const FIXED_EDGE_TOLERANCE: f64 = 0.5;
const RESIZE_EDGE_INSET: f64 = 16.0;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct MouseSequence {
    down: u32,
    drag: u32,
    up: u32,
}

impl MouseSequence {
    fn read() -> Self {
        #[link(name = "CoreGraphics", kind = "framework")]
        extern "C" {
            fn CGEventSourceCounterForEventType(
                state: CGEventSourceStateID,
                event_type: CGEventType,
            ) -> u32;
        }
        let count = |event_type| unsafe {
            CGEventSourceCounterForEventType(CGEventSourceStateID::HIDSystemState, event_type)
        };
        Self {
            down: count(CGEventType::LeftMouseDown),
            drag: count(CGEventType::LeftMouseDragged),
            up: count(CGEventType::LeftMouseUp),
        }
    }

    fn released_since(self, start: Self) -> bool {
        self.down == start.down && self.up.wrapping_sub(start.up) == 1
    }
}

#[derive(Clone, Copy)]
struct DragStart {
    frame: NSRect,
    pointer: NSPoint,
    scale: f64,
}

impl DragStart {
    fn read(window: &NSWindow) -> Self {
        Self {
            frame: window.frame(),
            pointer: NSEvent::mouseLocation(),
            scale: window.backingScaleFactor(),
        }
    }
}

#[derive(Clone, Copy)]
struct MouseDown {
    geometry: DragStart,
    sequence: MouseSequence,
}

#[derive(Clone, Copy, PartialEq)]
enum DragInput {
    Move(MouseSequence),
    Resize((isize, f64)),
}

struct NativeDrag {
    start: DragStart,
    kind: UserWindowGestureKind,
    move_press: Option<MouseSequence>,
    last_input: Option<DragInput>,
    last: DragStart,
}

impl NativeDrag {
    fn new(start: DragStart, kind: UserWindowGestureKind) -> Self {
        Self {
            start,
            kind,
            move_press: None,
            last_input: None,
            last: start,
        }
    }

    fn moving(press: MouseDown) -> Self {
        Self {
            move_press: Some(press.sequence),
            ..Self::new(press.geometry, UserWindowGestureKind::Move)
        }
    }

    fn accepts(&mut self, actual: DragStart, input: DragInput, screen_scale: Option<f64>) -> bool {
        let released = match (input, self.kind, self.move_press) {
            (DragInput::Move(sequence), UserWindowGestureKind::Move, Some(press))
                if sequence.down == press.down && sequence.drag != press.drag =>
            {
                if sequence.up != press.up && !sequence.released_since(press) {
                    return false;
                }
                sequence.released_since(press)
            }
            (DragInput::Resize(_), UserWindowGestureKind::Resize, _) => false,
            _ => return false,
        };
        let scale_changed = actual.scale != self.last.scale;
        if scale_changed && screen_scale != Some(actual.scale) {
            return false;
        }
        if actual.frame == self.last.frame {
            // A backing update may follow the move notification for the
            // same logical frame. Use the actual destination screen's scale.
            if scale_changed && self.last_input.is_some() {
                self.last.scale = actual.scale;
                return true;
            }
            return false;
        }
        if self.last_input == Some(input) || (!released && actual.pointer == self.last.pointer) {
            return false;
        }
        if let (true, DragInput::Move(now), Some(DragInput::Move(last))) =
            (released, input, self.last_input)
        {
            let pointer_moved = (actual.pointer.x - self.last.pointer.x).abs() > DRAG_TOLERANCE
                || (actual.pointer.y - self.last.pointer.y).abs() > DRAG_TOLERANCE;
            if now.drag == last.drag && pointer_moved {
                // The pointer moved again after the last drag event. That
                // position cannot corroborate a terminal window adjustment.
                return false;
            }
        }
        let start = self.start;
        let dx = actual.pointer.x - start.pointer.x;
        let dy = actual.pointer.y - start.pointer.y;
        let same = |a: f64, b: f64| (a - b).abs() <= DRAG_TOLERANCE;
        let frame = actual.frame;
        let was = start.frame;
        let matches = match self.kind {
            UserWindowGestureKind::Move => {
                (frame.size.width - was.size.width).abs() <= FIXED_EDGE_TOLERANCE
                    && (frame.size.height - was.size.height).abs() <= FIXED_EDGE_TOLERANCE
                    && same(frame.origin.x - was.origin.x, dx)
                    && same(frame.origin.y - was.origin.y, dy)
            }
            UserWindowGestureKind::Resize => {
                frame.size != self.last.frame.size
                    && resize_axis_follows_pointer(
                        was.origin.x,
                        was.size.width,
                        frame.origin.x,
                        frame.size.width,
                        start.pointer.x,
                        dx,
                    )
                    && resize_axis_follows_pointer(
                        was.origin.y,
                        was.size.height,
                        frame.origin.y,
                        frame.size.height,
                        start.pointer.y,
                        dy,
                    )
            }
        };
        if matches {
            self.last_input = Some(input);
            self.last = actual;
        }
        matches
    }
}

fn resize_axis_follows_pointer(
    start: f64,
    length: f64,
    origin: f64,
    size: f64,
    pointer: f64,
    delta: f64,
) -> bool {
    let low = origin - start;
    let high = origin + size - (start + length);
    let stays_fixed = |delta: f64| delta.abs() <= FIXED_EDGE_TOLERANCE;
    let follows_pointer = |edge_delta: f64| (edge_delta - delta).abs() <= DRAG_TOLERANCE;
    // Only the edge grabbed on this axis can move. Accept a clamped edge
    // (such as at the minimum size) if it remains fixed on this axis.
    (stays_fixed(low) && stays_fixed(high))
        || ((pointer - start).abs() <= RESIZE_EDGE_INSET
            && stays_fixed(high)
            && follows_pointer(low))
        || ((pointer - (start + length)).abs() <= RESIZE_EDGE_INSET
            && stays_fixed(low)
            && follows_pointer(high))
}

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
    let mouse_down = Rc::new(Cell::new(None::<MouseDown>));
    let drag = Rc::new(Cell::new(None::<NativeDrag>));

    let begin_move = {
        let weak = Arc::downgrade(state);
        let mouse_down = Rc::clone(&mouse_down);
        let drag = Rc::clone(&drag);
        RcBlock::new(move |_notification: NonNull<NSNotification>| {
            let window = unsafe { &*(window_ptr as *const NSWindow) };
            if window.inLiveResize() || NSEvent::pressedMouseButtons() & 1 == 0 {
                return;
            }
            if let Some(state) = weak.upgrade() {
                let sequence = MouseSequence::read();
                let current = drag.take();
                if current.as_ref().is_some_and(|move_drag| {
                    move_drag
                        .move_press
                        .is_some_and(|press| press.down == sequence.down && press.up == sequence.up)
                }) {
                    drag.set(current);
                    return;
                }
                let press = mouse_down
                    .get()
                    .filter(|press| press.sequence.down == sequence.down)
                    .unwrap_or_else(|| MouseDown {
                        geometry: DragStart::read(window),
                        sequence,
                    });
                drag.set(Some(NativeDrag::moving(press)));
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
        let mouse_down = Rc::clone(&mouse_down);
        let drag = Rc::clone(&drag);
        RcBlock::new(move |_notification: NonNull<NSNotification>| {
            if NSEvent::pressedMouseButtons() & 1 == 0 {
                return;
            }
            if let Some(state) = weak.upgrade() {
                let window = unsafe { &*(window_ptr as *const NSWindow) };
                let start = mouse_down
                    .get()
                    .map(|press| press.geometry)
                    .unwrap_or_else(|| DragStart::read(window));
                drag.set(Some(NativeDrag::new(start, UserWindowGestureKind::Resize)));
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
        let drag = Rc::clone(&drag);
        RcBlock::new(move |_notification: NonNull<NSNotification>| {
            if let Some(state) = weak.upgrade() {
                if let Some(sample) = window_geometry_sample(window_ptr) {
                    let mut current_drag = drag.take();
                    let mut released_move = false;
                    let verified = current_drag.as_mut().is_some_and(|drag| {
                        let input = match drag.kind {
                            UserWindowGestureKind::Move => {
                                let sequence = MouseSequence::read();
                                released_move = drag
                                    .move_press
                                    .is_some_and(|press| sequence.released_since(press));
                                Some(DragInput::Move(sequence))
                            }
                            UserWindowGestureKind::Resize => {
                                current_drag_event(window_number).map(DragInput::Resize)
                            }
                        };
                        input.is_some_and(|input| {
                            let window = unsafe { &*(window_ptr as *const NSWindow) };
                            let screen_scale =
                                window.screen().map(|screen| screen.backingScaleFactor());
                            drag.accepts(DragStart::read(window), input, screen_scale)
                        })
                    });
                    drag.set(current_drag);
                    let source = if verified {
                        UserWindowGestureFrameSource::UserDragInput
                    } else {
                        UserWindowGestureFrameSource::ProgrammaticWindowUpdate
                    };
                    state.note_user_window_gesture_frame(window_number, sample, source);
                    if released_move && verified {
                        drag.set(None);
                        state.complete_user_window_gesture(window_number, Some(sample));
                    }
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
        let drag = Rc::clone(&drag);
        RcBlock::new(move |_notification: NonNull<NSNotification>| {
            let current_drag = drag.take();
            drag.set(current_drag.filter(|drag| drag.kind != UserWindowGestureKind::Resize));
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

    let local_mouse = {
        let weak = Arc::downgrade(state);
        RcBlock::new(move |event: NonNull<NSEvent>| -> *mut NSEvent {
            let event_ref = unsafe { event.as_ref() };
            match event_ref.r#type() {
                NSEventType::LeftMouseDown => {
                    // A new press ends the previous operation even if AppKit
                    // consumed its mouse-up in a nested tracking loop.
                    let previous_drag = drag.take();
                    if let Some(state) = weak.upgrade() {
                        if previous_drag.is_some() || event_ref.windowNumber() == window_number {
                            state.cancel_user_window_gesture(window_number);
                        }
                    }
                    let press = (event_ref.windowNumber() == window_number).then(|| {
                        let window = unsafe { &*(window_ptr as *const NSWindow) };
                        let press = MouseDown {
                            geometry: DragStart::read(window),
                            sequence: MouseSequence::read(),
                        };
                        // AppKit can handle a title-bar drag in WindowServer
                        // before delivering a will-move notification.
                        let point = event_ref.locationInWindow();
                        let content = window.contentLayoutRect();
                        if point.y >= content.origin.y + content.size.height {
                            if let Some(state) = weak.upgrade() {
                                drag.set(Some(NativeDrag::moving(press)));
                                state.begin_user_window_gesture(
                                    window_number,
                                    UserWindowGestureKind::Move,
                                );
                            }
                        }
                        press
                    });
                    mouse_down.set(press);
                }
                NSEventType::LeftMouseUp => {
                    mouse_down.set(None);
                    let current = drag.take();
                    if let Some(press) = current.as_ref().and_then(|drag| drag.move_press) {
                        let sequence = MouseSequence::read();
                        if sequence.down == press.down && sequence.drag != press.drag {
                            // A last DidMove may be delivered after mouse-up.
                            // Keep the press evidence for that notification.
                            drag.set(current);
                        } else if let Some(state) = weak.upgrade() {
                            state.cancel_user_window_gesture(window_number);
                        }
                        return event.as_ptr();
                    }
                    if let Some(state) = weak.upgrade() {
                        if state.has_active_user_window_gesture_for(window_number) {
                            let release_sample = window_geometry_sample(window_ptr);
                            state.complete_user_window_gesture(window_number, release_sample);
                        }
                    }
                }
                NSEventType::MouseCancelled if event_ref.windowNumber() == window_number => {
                    mouse_down.set(None);
                    drag.set(None);
                    if let Some(state) = weak.upgrade() {
                        state.cancel_user_window_gesture(window_number);
                    }
                }
                _ => {}
            }
            event.as_ptr()
        })
    };
    let mask = NSEventMask::LeftMouseDown | NSEventMask::LeftMouseUp | NSEventMask::MouseCancelled;
    match unsafe { NSEvent::addLocalMonitorForEventsMatchingMask_handler(mask, &local_mouse) } {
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

/// AppKit can keep returning this event during later programmatic changes.
/// The caller must also verify that the frame follows this operation's pointer.
fn current_drag_event(window_number: isize) -> Option<(isize, f64)> {
    if NSEvent::pressedMouseButtons() & 1 == 0 {
        return None;
    }
    let mtm = MainThreadMarker::new()?;
    let app = NSApplication::sharedApplication(mtm);
    let event = app.currentEvent()?;
    (event.r#type() == NSEventType::LeftMouseDragged && event.windowNumber() == window_number)
        .then(|| (event.eventNumber(), event.timestamp()))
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

#[cfg(test)]
mod tests {
    use super::*;
    use objc2_foundation::NSSize;

    const PRESS: MouseSequence = MouseSequence {
        down: 50,
        drag: 100,
        up: 49,
    };

    fn move_input(drag: u32) -> DragInput {
        DragInput::Move(MouseSequence { drag, ..PRESS })
    }

    #[test]
    fn remembered_move_input_cannot_authorize_a_programmatic_frame() {
        let start = DragStart {
            frame: NSRect::new(NSPoint::new(100.0, 200.0), NSSize::new(400.0, 500.0)),
            pointer: NSPoint::new(200.0, 685.0),
            scale: 2.0,
        };
        let mut drag = NativeDrag::moving(MouseDown {
            geometry: start,
            sequence: PRESS,
        });
        let moved = DragStart {
            frame: NSRect::new(NSPoint::new(145.0, 220.0), start.frame.size),
            pointer: NSPoint::new(245.0, 705.0),
            ..start
        };
        let old = DragStart {
            frame: NSRect::new(moved.frame.origin, NSSize::new(380.0, 470.0)),
            ..moved
        };
        assert!(!drag.accepts(old, move_input(101), Some(2.0)));
        assert!(drag.accepts(moved, move_input(101), Some(2.0)));
        // The same event remains current when an unrelated window update runs.
        assert!(!drag.accepts(start, move_input(101), Some(2.0)));
        let unrelated_position = DragStart {
            frame: start.frame,
            ..moved
        };
        assert!(!drag.accepts(unrelated_position, move_input(102), Some(2.0)));
        assert!(drag.accepts(start, move_input(102), Some(2.0)));
    }

    #[test]
    fn windowserver_move_reaches_historical_position_after_mouse_release() {
        // The screen-space coordinates from the failing physical run have
        // been converted from top-left to AppKit's bottom-left origin.
        let start = DragStart {
            frame: NSRect::new(NSPoint::new(489.0, 565.0), NSSize::new(376.0, 437.0)),
            pointer: NSPoint::new(565.0, 990.0),
            scale: 2.0,
        };
        let mut drag = NativeDrag::moving(MouseDown {
            geometry: start,
            sequence: PRESS,
        });
        let moved = DragStart {
            frame: NSRect::new(NSPoint::new(1504.0, 581.0), start.frame.size),
            pointer: NSPoint::new(1580.0, 1006.0),
            ..start
        };
        let historical = DragStart {
            frame: NSRect::new(NSPoint::new(1516.0, 585.0), start.frame.size),
            pointer: NSPoint::new(1592.0, 1010.0),
            ..start
        };
        let released = DragInput::Move(MouseSequence {
            drag: 102,
            up: 50,
            ..PRESS
        });
        assert!(!drag.accepts(moved, move_input(100), Some(2.0)));
        assert!(drag.accepts(moved, move_input(101), Some(2.0)));
        assert!(drag.accepts(historical, released, Some(2.0)));
        assert!(!drag.accepts(historical, released, Some(2.0)));

        // A later click cannot lend this press's native move evidence to an
        // old notification, even when the frame follows the pointer.
        let unrelated = DragInput::Move(MouseSequence {
            down: 51,
            drag: 103,
            up: 50,
        });
        assert!(!drag.accepts(moved, unrelated, Some(2.0)));
    }

    #[test]
    fn move_release_cannot_promote_a_programmatic_snapshot() {
        let start = DragStart {
            frame: NSRect::new(NSPoint::new(100.0, 200.0), NSSize::new(400.0, 500.0)),
            pointer: NSPoint::new(200.0, 685.0),
            scale: 2.0,
        };
        let mut drag = NativeDrag::moving(MouseDown {
            geometry: start,
            sequence: PRESS,
        });
        let moved = DragStart {
            frame: NSRect::new(NSPoint::new(145.0, 220.0), start.frame.size),
            pointer: NSPoint::new(245.0, 705.0),
            ..start
        };
        assert!(drag.accepts(moved, move_input(101), Some(2.0)));
        let release = DragInput::Move(MouseSequence {
            drag: 101,
            up: 50,
            ..PRESS
        });
        let old = DragStart {
            frame: start.frame,
            ..moved
        };
        assert!(!drag.accepts(old, release, Some(2.0)));
        assert!(!drag.accepts(start, release, Some(2.0)));
    }

    #[test]
    fn resize_requires_the_grabbed_edge_to_follow_the_pointer() {
        let start = DragStart {
            frame: NSRect::new(NSPoint::new(100.0, 200.0), NSSize::new(400.0, 500.0)),
            pointer: NSPoint::new(498.0, 384.0),
            scale: 2.0,
        };
        let mut drag = NativeDrag::new(start, UserWindowGestureKind::Resize);
        let resized = DragStart {
            frame: NSRect::new(start.frame.origin, NSSize::new(365.0, 500.0)),
            pointer: NSPoint::new(463.0, 384.0),
            ..start
        };
        let old = DragStart {
            frame: NSRect::new(NSPoint::new(135.0, 200.0), resized.frame.size),
            ..resized
        };
        let first = DragInput::Resize((1, 1.0));
        assert!(!drag.accepts(old, first, Some(2.0)));
        assert!(drag.accepts(resized, first, Some(2.0)));
        assert!(!drag.accepts(start, first, Some(2.0)));
        assert!(drag.accepts(start, DragInput::Resize((2, 2.0)), Some(2.0)));
    }

    #[test]
    fn backing_change_uses_the_current_screen_for_an_already_verified_frame() {
        let start = DragStart {
            frame: NSRect::new(NSPoint::new(100.0, 200.0), NSSize::new(400.0, 500.0)),
            pointer: NSPoint::new(200.0, 685.0),
            scale: 2.0,
        };
        let mut drag = NativeDrag::moving(MouseDown {
            geometry: start,
            sequence: PRESS,
        });
        let moved = DragStart {
            frame: NSRect::new(NSPoint::new(145.0, 220.0), start.frame.size),
            pointer: NSPoint::new(245.0, 705.0),
            ..start
        };
        let on_new_screen = DragStart {
            scale: 1.0,
            ..moved
        };
        assert!(drag.accepts(moved, move_input(101), Some(2.0)));
        assert!(!drag.accepts(on_new_screen, move_input(101), Some(2.0)));
        assert!(drag.accepts(on_new_screen, move_input(101), Some(1.0)));
        assert!(!drag.accepts(moved, move_input(101), Some(1.0)));
    }
}
