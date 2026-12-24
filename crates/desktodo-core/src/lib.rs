pub mod legacy;
pub mod model;
pub mod rapid_log;
pub mod service;
pub mod validation;

pub use legacy::{
    decode_legacy_todos, decode_legacy_todos_in_zone, decode_legacy_weekly,
    decode_legacy_weekly_in_zone, LegacyError, LegacyTodosResult, LegacyWeeklyResult,
};
pub use model::*;
pub use rapid_log::{parse_rapid_log, RapidLogInput};
pub use service::{JournalData, JournalIndexItem, JournalIndexTarget, JournalSaveOutcome};
pub use validation::{
    collection_name_issue, normalize_color_hex, normalize_line, normalize_multiline,
};
