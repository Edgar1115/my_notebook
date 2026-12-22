import Foundation
import DeskTodoCore

struct FrameState: Codable, Equatable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double

    init(_ rect: CGRect) {
        x = Double(rect.origin.x)
        y = Double(rect.origin.y)
        width = Double(rect.size.width)
        height = Double(rect.size.height)
    }

    var rect: CGRect {
        CGRect(x: x, y: y, width: width, height: height)
    }
}

struct AppSettings: Codable, Equatable {
    var frame: FrameState?
    /// False (default) keeps the card on the desktop; true keeps it always-on-top.
    var pinned: Bool = false
    /// Global font multiplier, 0.75–2.0 in 0.05 steps (1.0 = 100%).
    var fontScale: Double = FontScale.defaultValue

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        frame = try container.decodeIfPresent(FrameState.self, forKey: .frame)
        pinned = try container.decodeIfPresent(Bool.self, forKey: .pinned) ?? false
        // Files written before appearance settings existed have no fontScale.
        let decodedScale = try container.decodeIfPresent(Double.self, forKey: .fontScale)
        fontScale = FontScale.normalized(decodedScale)
    }
}

final class SettingsStore {
    let fileURL: URL
    private(set) var settings: AppSettings
    private let fileManager: FileManager

    init(directory: URL, fileManager: FileManager = .default) {
        self.fileURL = directory.appendingPathComponent("settings.json")
        self.fileManager = fileManager
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode(AppSettings.self, from: data) {
            self.settings = decoded
        } else {
            self.settings = AppSettings()
        }
    }

    func update(_ mutate: (inout AppSettings) -> Void) {
        mutate(&settings)
        settings.fontScale = FontScale.normalized(settings.fontScale)
        save()
    }

    func save() {
        do {
            try fileManager.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(settings)
            try data.write(to: fileURL, options: [.atomic])
        } catch {
            fputs("Desk Todo: 保存窗口设置失败：\(error.localizedDescription)\n", stderr)
        }
    }
}
