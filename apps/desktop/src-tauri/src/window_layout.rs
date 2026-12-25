use desktodo_contracts::WindowFrameState;

/// Pure physical-pixel window geometry. Tauri reports monitor work areas and
/// window frames in physical pixels relative to the primary monitor's origin,
/// with y growing downward. All logical constants below are converted with the
/// target monitor's scale factor.
pub const DEFAULT_WIDTH_LOGICAL: f64 = 376.0;
pub const DEFAULT_HEIGHT_LOGICAL: f64 = 620.0;
/// Minimum usable size is independent of the font scale: text can scroll or
/// reflow inside the window while the user resizes horizontally or vertically.
pub const MIN_WIDTH_LOGICAL: f64 = 320.0;
pub const MIN_HEIGHT_LOGICAL: f64 = 380.0;
pub const EDGE_MARGIN_LOGICAL: f64 = 8.0;
pub const DEFAULT_POSITION_MARGIN_LOGICAL: f64 = 28.0;
pub const MIN_VISIBLE_SIDE_LOGICAL: f64 = 64.0;

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct PixelRect {
    pub x: f64,
    pub y: f64,
    pub width: f64,
    pub height: f64,
}

impl PixelRect {
    fn right(self) -> f64 {
        self.x + self.width
    }

    fn bottom(self) -> f64 {
        self.y + self.height
    }

    fn rounded(self) -> Self {
        Self {
            x: self.x.round(),
            y: self.y.round(),
            width: self.width.round().max(1.0),
            height: self.height.round().max(1.0),
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct MonitorArea {
    pub work_area: PixelRect,
    pub scale_factor: f64,
}

impl MonitorArea {
    pub fn new(x: f64, y: f64, width: f64, height: f64, scale_factor: f64) -> Self {
        Self {
            work_area: PixelRect {
                x,
                y,
                width,
                height,
            },
            scale_factor: valid_scale(scale_factor),
        }
    }

    fn scale(&self) -> f64 {
        valid_scale(self.scale_factor)
    }
}

fn valid_scale(scale: f64) -> f64 {
    if scale.is_finite() && (0.25..=8.0).contains(&scale) {
        scale
    } else {
        1.0
    }
}

pub fn intersection_area(a: PixelRect, b: PixelRect) -> f64 {
    let width = (a.right().min(b.right()) - a.x.max(b.x)).max(0.0);
    let height = (a.bottom().min(b.bottom()) - a.y.max(b.y)).max(0.0);
    width * height
}

fn maximum_size(work: PixelRect, scale: f64) -> (f64, f64) {
    let margin = EDGE_MARGIN_LOGICAL * scale;
    (
        (work.width - margin * 2.0).max(1.0),
        (work.height - margin * 2.0).max(1.0),
    )
}

fn effective_minimum_size(work: PixelRect, scale: f64) -> (f64, f64) {
    let (max_width, max_height) = maximum_size(work, scale);
    (
        (MIN_WIDTH_LOGICAL * scale).min(max_width).max(1.0),
        (MIN_HEIGHT_LOGICAL * scale).min(max_height).max(1.0),
    )
}

/// Clamp a frame into the monitor's work area, enforcing the fixed minimum
/// size (scaled only by DPI, never by the font scale) and the visible margin.
pub fn clamp_to_work_area(frame: PixelRect, work: PixelRect, scale: f64) -> PixelRect {
    let scale = valid_scale(scale);
    let margin = EDGE_MARGIN_LOGICAL * scale;
    let (max_width, max_height) = maximum_size(work, scale);
    let (min_width, min_height) = effective_minimum_size(work, scale);

    let width = if frame.width.is_finite() {
        frame.width.clamp(min_width, max_width)
    } else {
        (DEFAULT_WIDTH_LOGICAL * scale).clamp(min_width, max_width)
    };
    let height = if frame.height.is_finite() {
        frame.height.clamp(min_height, max_height)
    } else {
        (DEFAULT_HEIGHT_LOGICAL * scale).clamp(min_height, max_height)
    };

    let min_x = work.x + margin;
    let max_x = (work.right() - margin - width).max(min_x);
    let min_y = work.y + margin;
    let max_y = (work.bottom() - margin - height).max(min_y);
    let x = if frame.x.is_finite() {
        frame.x.clamp(min_x, max_x)
    } else {
        max_x
    };
    let y = if frame.y.is_finite() {
        frame.y.clamp(min_y, max_y)
    } else {
        max_y
    };
    PixelRect {
        x,
        y,
        width,
        height,
    }
    .rounded()
}

/// Default size placed near the top-right corner of the work area (28 logical
/// pixels from the top/right, 8 from the left/bottom edges).
pub fn default_frame(work: PixelRect, scale: f64) -> PixelRect {
    let scale = valid_scale(scale);
    let margin = EDGE_MARGIN_LOGICAL * scale;
    let position_margin = DEFAULT_POSITION_MARGIN_LOGICAL * scale;
    let (max_width, max_height) = maximum_size(work, scale);
    let (min_width, min_height) = effective_minimum_size(work, scale);
    let width = (DEFAULT_WIDTH_LOGICAL * scale).clamp(min_width, max_width);
    let height = (DEFAULT_HEIGHT_LOGICAL * scale).clamp(min_height, max_height);

    let min_x = work.x + margin;
    let max_x = (work.right() - margin - width).max(min_x);
    let x = (work.right() - position_margin - width).clamp(min_x, max_x);
    let min_y = work.y + margin;
    let max_y = (work.bottom() - margin - height).max(min_y);
    let y = (work.y + position_margin).clamp(min_y, max_y);
    PixelRect {
        x,
        y,
        width,
        height,
    }
    .rounded()
}

/// Index of the monitor whose work area has the largest qualifying overlap.
/// Matches the Swift rule of at least 64×64 logical points visible.
pub fn best_monitor_index(frame: PixelRect, monitors: &[MonitorArea]) -> Option<usize> {
    let mut best: Option<(usize, f64)> = None;
    for (index, monitor) in monitors.iter().enumerate() {
        let area = intersection_area(frame, monitor.work_area);
        let min_side = MIN_VISIBLE_SIDE_LOGICAL * monitor.scale();
        if area >= min_side * min_side && best.map_or(true, |(_, best_area)| area > best_area) {
            best = Some((index, area));
        }
    }
    best.map(|(index, _)| index)
}

fn primary_index(monitors: &[MonitorArea], primary_index: Option<usize>) -> Option<usize> {
    if monitors.is_empty() {
        None
    } else {
        Some(
            primary_index
                .filter(|index| *index < monitors.len())
                .unwrap_or(0),
        )
    }
}

/// Restore a saved physical frame onto the matching monitor. If the saved
/// monitor is gone (unplugged) or the window is completely off-screen, fall
/// back to the primary monitor's default top-right frame. When the target
/// monitor has a different DPI scale than the saved frame, resize the frame so
/// its logical dimensions stay the same.
pub fn resolve_initial_frame(
    saved: Option<&WindowFrameState>,
    monitors: &[MonitorArea],
    primary: Option<usize>,
) -> Option<PixelRect> {
    let primary = primary_index(monitors, primary)?;
    if let Some(saved) = saved {
        if saved.x.is_finite()
            && saved.y.is_finite()
            && saved.width > 0.0
            && saved.height > 0.0
            && saved.scale_factor.is_finite()
            && saved.scale_factor > 0.0
        {
            let saved_rect = PixelRect {
                x: saved.x,
                y: saved.y,
                width: saved.width,
                height: saved.height,
            };
            if let Some(index) = best_monitor_index(saved_rect, monitors) {
                let monitor = monitors[index];
                let target_scale = monitor.scale();
                let saved_scale = valid_scale(saved.scale_factor);
                let factor = target_scale / saved_scale;
                let rescaled = PixelRect {
                    x: saved.x,
                    y: saved.y,
                    width: saved.width * factor,
                    height: saved.height * factor,
                };
                return Some(clamp_to_work_area(
                    rescaled,
                    monitor.work_area,
                    target_scale,
                ));
            }
        }
    }
    let monitor = monitors[primary];
    Some(default_frame(monitor.work_area, monitor.scale()))
}

/// Re-clamp an existing window after the display arrangement (monitor
/// unplugged, resolution/work area changed) or DPI changed. A window that is
/// still visible on a monitor stays there; otherwise it is centered at its
/// previous logical size on the primary monitor.
pub fn refit_frame(
    current: PixelRect,
    current_scale: f64,
    monitors: &[MonitorArea],
    primary: Option<usize>,
) -> Option<PixelRect> {
    let primary = primary_index(monitors, primary)?;
    if let Some(index) = best_monitor_index(current, monitors) {
        let monitor = monitors[index];
        return Some(clamp_to_work_area(
            current,
            monitor.work_area,
            monitor.scale(),
        ));
    }
    let monitor = monitors[primary];
    let target_scale = monitor.scale();
    let scale_ratio = target_scale / valid_scale(current_scale);
    let work = monitor.work_area;
    let (max_width, max_height) = maximum_size(work, target_scale);
    let width = (current.width * scale_ratio).min(max_width).max(1.0);
    let height = (current.height * scale_ratio).min(max_height).max(1.0);
    let centered = PixelRect {
        x: work.x + (work.width - width) / 2.0,
        y: work.y + (work.height - height) / 2.0,
        width,
        height,
    };
    Some(clamp_to_work_area(centered, work, target_scale))
}

fn monitor_index_for_frame(
    frame: PixelRect,
    monitors: &[MonitorArea],
    primary: Option<usize>,
) -> Option<usize> {
    if monitors.is_empty() {
        return None;
    }
    if let Some(index) = best_monitor_index(frame, monitors) {
        return Some(index);
    }
    primary_index(monitors, primary)
}

/// Restore the default window size on the monitor hosting the window while
/// preserving its position as far as the work area allows.
pub fn reset_size_frame(
    current: PixelRect,
    monitors: &[MonitorArea],
    primary: Option<usize>,
) -> Option<PixelRect> {
    let index = monitor_index_for_frame(current, monitors, primary)?;
    let monitor = monitors[index];
    let scale = monitor.scale();
    let work = monitor.work_area;
    let (max_width, max_height) = maximum_size(work, scale);
    let (min_width, min_height) = effective_minimum_size(work, scale);
    let width = (DEFAULT_WIDTH_LOGICAL * scale).clamp(min_width, max_width);
    let height = (DEFAULT_HEIGHT_LOGICAL * scale).clamp(min_height, max_height);
    if best_monitor_index(current, monitors).is_none() {
        // Off-screen window: place the default size near the top-right.
        return Some(default_frame(work, scale));
    }
    let desired = PixelRect {
        x: current.x,
        y: current.y,
        width,
        height,
    };
    Some(clamp_to_work_area(desired, work, scale))
}

/// Move the window to the top-right default position of its monitor while
/// keeping the current (clamped) size.
pub fn reset_position_frame(
    current: PixelRect,
    monitors: &[MonitorArea],
    primary: Option<usize>,
) -> Option<PixelRect> {
    let index = monitor_index_for_frame(current, monitors, primary)?;
    let monitor = monitors[index];
    let scale = monitor.scale();
    let work = monitor.work_area;
    let margin = EDGE_MARGIN_LOGICAL * scale;
    let position_margin = DEFAULT_POSITION_MARGIN_LOGICAL * scale;
    let (max_width, max_height) = maximum_size(work, scale);
    let (min_width, min_height) = effective_minimum_size(work, scale);
    let width = current.width.clamp(min_width, max_width);
    let height = current.height.clamp(min_height, max_height);
    let min_x = work.x + margin;
    let max_x = (work.right() - margin - width).max(min_x);
    let x = (work.right() - position_margin - width).clamp(min_x, max_x);
    let min_y = work.y + margin;
    let max_y = (work.bottom() - margin - height).max(min_y);
    let y = (work.y + position_margin).clamp(min_y, max_y);
    Some(
        PixelRect {
            x,
            y,
            width,
            height,
        }
        .rounded(),
    )
}

pub fn frame_from_window(
    x: i32,
    y: i32,
    width: u32,
    height: u32,
    scale_factor: f64,
) -> WindowFrameState {
    WindowFrameState {
        x: f64::from(x),
        y: f64::from(y),
        width: f64::from(width),
        height: f64::from(height),
        scale_factor: valid_scale(scale_factor),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn monitor(x: f64, y: f64, width: f64, height: f64, scale: f64) -> MonitorArea {
        MonitorArea::new(x, y, width, height, scale)
    }

    #[test]
    fn default_frame_is_top_right_and_independent_of_font_scale() {
        let frame = default_frame(
            PixelRect {
                x: 0.0,
                y: 0.0,
                width: 1440.0,
                height: 900.0,
            },
            1.0,
        );
        assert_eq!(
            frame,
            PixelRect {
                x: 1036.0,
                y: 28.0,
                width: 376.0,
                height: 620.0
            }
        );
        // Retina monitor: all metrics scale by DPI only.
        let retina = default_frame(
            PixelRect {
                x: 0.0,
                y: 0.0,
                width: 2880.0,
                height: 1800.0,
            },
            2.0,
        );
        assert_eq!(
            retina,
            PixelRect {
                x: 2072.0,
                y: 56.0,
                width: 752.0,
                height: 1240.0
            }
        );
        assert_eq!(retina.width / 2.0, frame.width);
        assert_eq!(retina.height / 2.0, frame.height);
    }

    #[test]
    fn default_frame_works_on_negative_coordinate_and_small_work_areas() {
        let left_monitor = default_frame(
            PixelRect {
                x: -1920.0,
                y: 0.0,
                width: 1920.0,
                height: 1080.0,
            },
            1.0,
        );
        assert_eq!(left_monitor.x, -1920.0 + 1920.0 - 376.0 - 28.0);
        assert_eq!(left_monitor.y, 28.0);
        let small = default_frame(
            PixelRect {
                x: 0.0,
                y: 0.0,
                width: 300.0,
                height: 360.0,
            },
            1.0,
        );
        assert_eq!(small.width, 284.0);
        assert_eq!(small.height, 344.0);
        assert!(small.x >= 8.0 && small.right() <= 292.0);
        assert!(small.y >= 8.0 && small.bottom() <= 352.0);
    }

    #[test]
    fn clamp_keeps_window_inside_work_area_and_enforces_fixed_minimum() {
        let work = PixelRect {
            x: 0.0,
            y: 25.0,
            width: 1440.0,
            height: 875.0,
        };
        let offscreen = clamp_to_work_area(
            PixelRect {
                x: 5000.0,
                y: 5000.0,
                width: 200.0,
                height: 100.0,
            },
            work,
            1.0,
        );
        assert_eq!(offscreen.width, 320.0);
        assert_eq!(offscreen.height, 380.0);
        assert_eq!(offscreen.right(), 1440.0 - 8.0);
        assert_eq!(offscreen.bottom(), 900.0 - 8.0);

        let top_left = clamp_to_work_area(
            PixelRect {
                x: -500.0,
                y: -500.0,
                width: 3000.0,
                height: 3000.0,
            },
            work,
            1.0,
        );
        assert_eq!(top_left.x, 8.0);
        assert_eq!(top_left.y, 33.0);
        assert_eq!(top_left.width, 1424.0);
        assert_eq!(top_left.height, 859.0);
    }

    #[test]
    fn best_monitor_uses_overlap_area_and_rejects_tiny_slivers() {
        let monitors = vec![
            monitor(0.0, 0.0, 1440.0, 900.0, 1.0),
            monitor(1440.0, 0.0, 1920.0, 1080.0, 1.0),
        ];
        assert_eq!(
            best_monitor_index(
                PixelRect {
                    x: 1500.0,
                    y: 100.0,
                    width: 376.0,
                    height: 620.0
                },
                &monitors
            ),
            Some(1)
        );
        assert_eq!(
            best_monitor_index(
                PixelRect {
                    x: 1400.0,
                    y: 100.0,
                    width: 376.0,
                    height: 620.0
                },
                &monitors
            ),
            Some(1),
            "the larger overlap wins when a window straddles two monitors"
        );
        assert_eq!(
            best_monitor_index(
                PixelRect {
                    x: 4000.0,
                    y: 0.0,
                    width: 376.0,
                    height: 620.0
                },
                &monitors
            ),
            None
        );
        // Only 5×620 visible: its 3100px² overlap is below the 64×64 threshold.
        assert_eq!(
            best_monitor_index(
                PixelRect {
                    x: 1435.0,
                    y: 100.0,
                    width: 376.0,
                    height: 620.0
                },
                &[monitor(0.0, 0.0, 1440.0, 900.0, 1.0)]
            ),
            None
        );
    }

    #[test]
    fn saved_frame_restores_on_secondary_monitor_and_rescales_for_dpi() {
        let monitors = vec![
            monitor(0.0, 0.0, 1440.0, 900.0, 1.0),
            monitor(1440.0, 0.0, 2560.0, 1440.0, 2.0),
        ];
        let saved = WindowFrameState {
            x: 2000.0,
            y: 100.0,
            width: 752.0,
            height: 1240.0,
            scale_factor: 2.0,
        };
        let restored = resolve_initial_frame(Some(&saved), &monitors, Some(0)).unwrap();
        assert_eq!(restored.width, 752.0);
        assert_eq!(restored.height, 1240.0);
        assert_eq!(restored.x, 2000.0);
        assert_eq!(restored.y, 100.0);

        // Same saved physical size now lands on a 1x monitor: convert to the
        // equivalent logical size instead of showing an oversized window.
        let moved_to_1x = WindowFrameState {
            x: 100.0,
            y: 100.0,
            ..saved.clone()
        };
        let mut single_1x = vec![monitor(0.0, 0.0, 1440.0, 900.0, 1.0)];
        let restored = resolve_initial_frame(Some(&moved_to_1x), &single_1x, Some(0)).unwrap();
        assert_eq!(restored.width, 376.0);
        assert_eq!(restored.height, 620.0);
        // A 1440x900 work area minus 8px margins caps at 1424x884.
        assert!(restored.right() <= 1432.0 && restored.bottom() <= 892.0);

        // Saved frame from an unplugged 2x monitor: fresh default on primary.
        single_1x = vec![monitor(0.0, 0.0, 1440.0, 900.0, 1.0)];
        let disconnected = WindowFrameState {
            x: 2500.0,
            y: 100.0,
            width: 752.0,
            height: 1240.0,
            scale_factor: 2.0,
        };
        let restored = resolve_initial_frame(Some(&disconnected), &single_1x, Some(0)).unwrap();
        assert_eq!(restored, default_frame(single_1x[0].work_area, 1.0));
    }

    #[test]
    fn refit_moves_offscreen_window_to_primary_and_clamps_partial_visibility() {
        let monitors = vec![
            monitor(0.0, 0.0, 1440.0, 900.0, 1.0),
            monitor(1440.0, 0.0, 1920.0, 1080.0, 2.0),
        ];
        let unplugged = PixelRect {
            x: 2200.0,
            y: 200.0,
            width: 752.0,
            height: 1240.0,
        };
        let refitted = refit_frame(unplugged, 2.0, &monitors[..1], Some(0)).unwrap();
        assert_eq!(refitted.width, 376.0);
        assert_eq!(refitted.height, 620.0);
        assert_eq!(refitted.x, (1440.0 - 376.0) / 2.0);
        assert_eq!(refitted.y, (900.0 - 620.0) / 2.0);
        assert!(intersection_area(refitted, monitors[0].work_area) > 0.0);

        let partially = PixelRect {
            x: 2600.0,
            y: 900.0,
            width: 376.0,
            height: 620.0,
        };
        let clamped = refit_frame(partially, 1.0, &monitors, Some(0)).unwrap();
        // On the 2x monitor the fixed minimum becomes 640x760 physical and the
        // 8 logical point margin becomes 16 physical pixels.
        assert_eq!(clamped.width, 640.0);
        assert_eq!(clamped.height, 760.0);
        assert_eq!(clamped.x, 2600.0);
        assert_eq!(clamped.right(), 3240.0);
        assert!(clamped.right() <= 1440.0 + 1920.0 - 16.0);
        assert_eq!(clamped.bottom(), 1080.0 - 16.0);
    }

    #[test]
    fn reset_size_and_position_entries_restore_defaults_without_font_coupling() {
        let monitors = vec![
            monitor(0.0, 0.0, 1440.0, 900.0, 1.0),
            monitor(1440.0, 0.0, 2880.0, 1800.0, 2.0),
        ];
        let custom = PixelRect {
            x: 2000.0,
            y: 150.0,
            width: 900.0,
            height: 1000.0,
        };
        let resized = reset_size_frame(custom, &monitors, Some(0)).unwrap();
        assert_eq!(resized.x, 2000.0);
        assert_eq!(resized.y, 150.0);
        assert_eq!(resized.width, 752.0);
        assert_eq!(resized.height, 1240.0);

        let repositioned = reset_position_frame(custom, &monitors, Some(0)).unwrap();
        assert_eq!(repositioned.width, 900.0);
        assert_eq!(repositioned.height, 1000.0);
        assert_eq!(repositioned.x, 1440.0 + 2880.0 - 56.0 - 900.0);
        assert_eq!(repositioned.y, 56.0);

        let offscreen = PixelRect {
            x: 9000.0,
            y: 9000.0,
            width: 752.0,
            height: 1240.0,
        };
        assert_eq!(
            reset_size_frame(offscreen, &monitors, Some(0)).unwrap(),
            default_frame(monitors[0].work_area, 1.0)
        );
        let offscreen_small = PixelRect {
            x: 9000.0,
            y: 9000.0,
            width: 400.0,
            height: 500.0,
        };
        let moved = reset_position_frame(offscreen_small, &monitors, Some(0)).unwrap();
        assert_eq!(moved.width, 400.0);
        assert_eq!(moved.height, 500.0);
        assert_eq!(moved.x, 1440.0 - 28.0 - 400.0);
        assert_eq!(moved.y, 28.0);
    }

    #[test]
    fn primary_index_fallback_and_empty_monitor_list_are_safe() {
        assert_eq!(resolve_initial_frame(None, &[], None), None);
        assert_eq!(
            refit_frame(
                PixelRect {
                    x: 0.0,
                    y: 0.0,
                    width: 376.0,
                    height: 620.0
                },
                1.0,
                &[],
                None
            ),
            None
        );
        let monitors = vec![monitor(0.0, 0.0, 1000.0, 800.0, 1.0)];
        assert_eq!(
            resolve_initial_frame(None, &monitors, Some(99)),
            Some(default_frame(monitors[0].work_area, 1.0))
        );
    }
}
