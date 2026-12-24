use crate::model::JournalEntryKind;
use crate::validation::normalize_line;

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct RapidLogInput {
    pub kind: JournalEntryKind,
    pub text: String,
}

struct Prefix {
    token: &'static str,
    kind: JournalEntryKind,
}

// Longest tokens first so "- [ ] " wins over "-".
const PREFIXES: &[Prefix] = &[
    Prefix {
        token: "- [ ] ",
        kind: JournalEntryKind::Task,
    },
    Prefix {
        token: "•",
        kind: JournalEntryKind::Task,
    },
    Prefix {
        token: "·",
        kind: JournalEntryKind::Task,
    },
    Prefix {
        token: "* ",
        kind: JournalEntryKind::Task,
    },
    Prefix {
        token: "○",
        kind: JournalEntryKind::Event,
    },
    Prefix {
        token: "◯",
        kind: JournalEntryKind::Event,
    },
    Prefix {
        token: "o ",
        kind: JournalEntryKind::Event,
    },
    Prefix {
        token: "O ",
        kind: JournalEntryKind::Event,
    },
    Prefix {
        token: "–",
        kind: JournalEntryKind::Note,
    },
    Prefix {
        token: "—",
        kind: JournalEntryKind::Note,
    },
    Prefix {
        token: "- ",
        kind: JournalEntryKind::Note,
    },
    Prefix {
        token: "任务：",
        kind: JournalEntryKind::Task,
    },
    Prefix {
        token: "任务:",
        kind: JournalEntryKind::Task,
    },
    Prefix {
        token: "事件：",
        kind: JournalEntryKind::Event,
    },
    Prefix {
        token: "事件:",
        kind: JournalEntryKind::Event,
    },
    Prefix {
        token: "笔记：",
        kind: JournalEntryKind::Note,
    },
    Prefix {
        token: "笔记:",
        kind: JournalEntryKind::Note,
    },
];

/// Parses rapid-logging prefixes as well as keyboard-friendly forms.
/// The explicit UI kind is used when no prefix is present.
pub fn parse_rapid_log(raw: &str, default_kind: JournalEntryKind) -> Option<RapidLogInput> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return None;
    }
    for prefix in PREFIXES {
        if let Some(rest) = trimmed.strip_prefix(prefix.token) {
            let rest = rest.trim();
            if rest.is_empty() {
                return None;
            }
            let text = normalize_line(rest);
            if text.is_empty() {
                return None;
            }
            return Some(RapidLogInput {
                kind: prefix.kind,
                text,
            });
        }
    }
    let mut chars = trimmed.chars();
    if let Some(first) = chars.next() {
        if let Some(kind) = glyph_kind(first) {
            let rest = chars.as_str().trim();
            if rest.is_empty() {
                return None;
            }
            let text = normalize_line(rest);
            if text.is_empty() {
                return None;
            }
            return Some(RapidLogInput { kind, text });
        }
    }
    let text = normalize_line(trimmed);
    if text.is_empty() {
        None
    } else {
        Some(RapidLogInput {
            kind: default_kind,
            text,
        })
    }
}

fn glyph_kind(character: char) -> Option<JournalEntryKind> {
    match character {
        '•' | '*' => Some(JournalEntryKind::Task),
        '○' | '◯' => Some(JournalEntryKind::Event),
        '–' | '—' => Some(JournalEntryKind::Note),
        _ => None,
    }
}
