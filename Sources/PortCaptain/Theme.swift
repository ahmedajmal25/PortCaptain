import AppKit
import PortCore
import SwiftUI

/// A color with one tone per appearance, both readable as text on their own pale tint.
struct Tone: Equatable {
    let light: UInt32, dark: UInt32
    var color: Color {
        let l = Self.ns(light), d = Self.ns(dark)
        return Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? d : l })
    }
    private static func ns(_ v: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
    }

    /// The one main color. Everything else is grey unless it carries a meaning.
    static let accent = Tone(light: 0x2456C7, dark: 0x86B4FF)
    static let danger = Tone(light: 0xC81E1E, dark: 0xFF7B72)
    static let caution = Tone(light: 0x9A5200, dark: 0xFFC45C)
    static let good = Tone(light: 0x15803D, dark: 0x6FDD8B)
    static let neutral = Tone(light: 0x5B6170, dark: 0xA9B0BF)
    static let claude = Tone(light: 0xB8432B, dark: 0xFF9D85)
}

extension Tool {
    var tone: Tone {
        switch self {
        case .claude: return .claude
        case .grok: return Tone(light: 0x6D28D9, dark: 0xB79CFF)
        case .vscode: return .accent
        case .cursor: return Tone(light: 0x0E7490, dark: 0x62D3F2)
        case .terminal: return .good
        case .codex, .opencode: return .neutral
        case .gemini, .jetbrains: return Tone(light: 0x6D28D9, dark: 0xB79CFF)
        case .copilot, .zed, .portcaptain: return .accent
        case .windsurf, .aider: return Tone(light: 0x0E7490, dark: 0x62D3F2)
        }
    }
    var icon: String {
        switch self {
        case .claude: return "sparkle"
        case .grok: return "bolt.fill"
        case .codex, .gemini, .copilot, .opencode, .aider: return "sparkle"
        case .portcaptain: return "powerplug.fill"
        case .vscode, .cursor, .windsurf, .zed, .jetbrains: return "chevron.left.forwardslash.chevron.right"
        case .terminal: return "terminal.fill"
        }
    }
}
