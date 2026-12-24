use crate::model::JournalCollection;
use uuid::Uuid;

/// Single-line normalization for rapid-log entries and collection names.
pub fn normalize_line(raw: &str) -> String {
    raw.split_whitespace().collect::<Vec<_>>().join(" ")
}

/// Reflections keep intentional line breaks while trimming outer whitespace.
pub fn normalize_multiline(raw: &str) -> String {
    raw.trim().to_string()
}

/// Returns `None` when the collection name is valid.
pub fn collection_name_issue(
    raw: &str,
    excluding: Option<Uuid>,
    collections: &[JournalCollection],
) -> Option<String> {
    let name = normalize_line(raw);
    if name.is_empty() {
        return Some("合集名称不能为空".to_string());
    }
    let key = name.to_lowercase();
    if collections.iter().any(|collection| {
        Some(collection.id) != excluding && normalize_line(&collection.name).to_lowercase() == key
    }) {
        return Some("合集名称重复".to_string());
    }
    None
}

/// Accepts `#RRGGBB` (with or without leading `#`) and normalizes to uppercase.
pub fn normalize_color_hex(raw: Option<&str>) -> Option<String> {
    let raw = raw?;
    let trimmed = raw.trim().to_uppercase();
    let value = trimmed.strip_prefix('#').unwrap_or(&trimmed);
    if value.len() == 6 && value.chars().all(|character| character.is_ascii_hexdigit()) {
        Some(format!("#{value}"))
    } else {
        None
    }
}
