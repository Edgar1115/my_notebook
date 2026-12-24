use std::fs;

fn main() {
    let output = std::env::args()
        .nth(1)
        .unwrap_or_else(|| "packages/contracts/src/index.ts".to_string());
    let generated = desktodo_contracts::generate_typescript_contract();
    if let Some(parent) = std::path::Path::new(&output).parent() {
        let _ = fs::create_dir_all(parent);
    }
    fs::write(&output, generated).expect("write TypeScript contract");
}
