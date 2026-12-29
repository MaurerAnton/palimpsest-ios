// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import PalimpsestCore
#if canImport(UIKit)
import UIKit
#endif

/// Ink-and-paper color scheme with light and dark fallbacks matching Theme.kt.
enum InkColors {
    static let primary = Color(red: 0x3F / 255.0, green: 0x51 / 255.0, blue: 0xB5 / 255.0)
    static let primaryContainer = Color(red: 0xDD / 255.0, green: 0xE1 / 255.0, blue: 0xFF / 255.0)
    static let secondaryContainer = Color(red: 0xE0 / 255.0, green: 0xE0 / 255.0, blue: 0xF9 / 255.0)
    static let tertiary = Color(red: 0x8E / 255.0, green: 0x4A / 255.0, blue: 0x6B / 255.0)
    static let backgroundLight = Color(red: 0xFB / 255.0, green: 0xF8 / 255.0, blue: 0xF3 / 255.0)
    static let surfaceLight = Color(red: 0xFB / 255.0, green: 0xF8 / 255.0, blue: 0xF3 / 255.0)
    static let surfaceContainerLow = Color(red: 0xF2 / 255.0, green: 0xEF / 255.0, blue: 0xEA / 255.0)
    static let surfaceContainerHigh = Color(red: 0xE8 / 255.0, green: 0xE4 / 255.0, blue: 0xDF / 255.0)
    static let surfaceContainerHighest = Color(red: 0xE4 / 255.0, green: 0xE1 / 255.0, blue: 0xEC / 255.0)
    static let outlineVariant = Color(red: 0xC7 / 255.0, green: 0xC5 / 255.0, blue: 0xD0 / 255.0)

    static let darkPrimary = Color(red: 0xB9 / 255.0, green: 0xC3 / 255.0, blue: 0xFF / 255.0)
    static let darkPrimaryContainer = Color(red: 0x2A / 255.0, green: 0x3B / 255.0, blue: 0xA0 / 255.0)
    static let darkSecondaryContainer = Color(red: 0x43 / 255.0, green: 0x46 / 255.0, blue: 0x59 / 255.0)
    static let darkTertiary = Color(red: 0xFF / 255.0, green: 0xB0 / 255.0, blue: 0xD3 / 255.0)
    static let backgroundDark = Color(red: 0x13 / 255.0, green: 0x13 / 255.0, blue: 0x16 / 255.0)
    static let surfaceDark = Color(red: 0x13 / 255.0, green: 0x13 / 255.0, blue: 0x16 / 255.0)
    static let surfaceVariantDark = Color(red: 0x33 / 255.0, green: 0x33 / 255.0, blue: 0x3D / 255.0)
    static let surfaceContainerHighestDark = Color(red: 0x34 / 255.0, green: 0x35 / 255.0, blue: 0x42 / 255.0)
    static let outlineVariantDark = Color(red: 0x46 / 255.0, green: 0x46 / 255.0, blue: 0x4F / 255.0)
}

/// Maps 0..=8 card color palette index to SwiftUI Color matching Glyphs.kt noteColor.
func noteColor(_ index: Int) -> Color {
    switch index {
    case 1: return Color(red: 1.0, green: 0.91, blue: 0.85) // Soft coral
    case 2: return Color(red: 1.0, green: 0.96, blue: 0.80) // Warm amber
    case 3: return Color(red: 0.87, green: 0.97, blue: 0.85) // Sage green
    case 4: return Color(red: 0.82, green: 0.95, blue: 0.96) // Mint teal
    case 5: return Color(red: 0.85, green: 0.91, blue: 1.0) // Sky blue
    case 6: return Color(red: 0.91, green: 0.86, blue: 1.0) // Lavender
    case 7: return Color(red: 1.0, green: 0.88, blue: 0.94) // Rose pink
    case 8: return Color(red: 0.91, green: 0.90, blue: 0.88) // Warm stone
    default: return Color.clear
    }
}

extension AppSettings.ThemeMode {
    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

/// Reading typography: serif with generous line height.
struct ReadingTypography {
    static let bodyFont = Font.system(size: 18, weight: .regular, design: .serif)
    static let heading1 = Font.system(size: 26, weight: .medium, design: .serif)
    static let heading2 = Font.system(size: 22, weight: .medium, design: .serif)
    static let heading3 = Font.system(size: 19, weight: .semibold, design: .serif)
}

/// Palette for syntax highlighted code blocks.
struct SwiftCodePalette {
    let keyword: Color
    let string: Color
    let number: Color
    let comment: Color
    let background: Color
    let foreground: Color
}

/// Label translations matching strings.xml for InsertItem labels.
func insertItemDisplayLabel(_ item: InsertItem) -> String {
    switch item {
    case .h1: return "Heading 1"
    case .h2: return "Heading 2"
    case .h3: return "Heading 3"
    case .bullets: return "Bulleted list"
    case .numbers: return "Numbered list"
    case .tasks: return "Checklist"
    case .toggle: return "Toggle list"
    case .quote: return "Quote"
    case .table: return "Table"
    case .code: return "Code block"
    case .formula: return "Formula block"
    case .divider: return "Divider"
    case .noteLink: return "Link to an entry"
    case .webLink: return "Link"
    case .date: return "Today's date"
    case .photo: return "Choose from gallery"
    case .camera: return "Take a photo"
    case .video: return "Video"
    case .file: return "File"
    case .voice: return "Record a voice note"
    }
}

/// Label for NodeKind matching strings.xml.
func nodeKindLabel(_ kind: NodeKind) -> String {
    switch kind {
    case .note: return "Notes"
    case .diary: return "Diary"
    case .todo: return "To-do"
    case .folder: return "Folder"
    }
}

/// Label for EntryKind matching strings.xml.
func sectionLabel(_ kind: EntryKind) -> String {
    switch kind {
    case .note: return "Notes"
    case .diary: return "Diary"
    case .todo: return "To-do"
    }
}

func sectionIcon(_ kind: EntryKind) -> String {
    switch kind {
    case .note: return "list.bullet"
    case .diary: return "calendar"
    case .todo: return "checkmark.circle"
    }
}
