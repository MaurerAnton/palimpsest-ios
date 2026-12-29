// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// App-wide settings stored outside every vault (format-spec.md §10).
public final class AppSettings {
    public enum ThemeMode: String, Codable, CaseIterable, Hashable, Sendable {
        case system = "SYSTEM"
        case light = "LIGHT"
        case dark = "DARK"
    }

    public enum SortOrder: String, Codable, CaseIterable, Hashable, Sendable {
        case updated = "UPDATED"
        case created = "CREATED"
        case title = "TITLE"
    }

    public enum TodoView: String, Codable, CaseIterable, Hashable, Sendable {
        case list = "LIST"
        case today = "TODAY"
        case calendar = "CALENDAR"
        case board = "BOARD"
    }

    public struct Values: Equatable, Codable, Sendable {
        public var theme: ThemeMode
        public var sort: SortOrder
        public var lockOnScreenOff: Bool
        /// 0 = never.
        public var idleLockMinutes: Int
        /// 0 = immediately, NEVER = only on screen off, idle or by hand.
        public var backgroundLockSeconds: Int
        public var clearClipboard: Bool
        public var blockCopy: Bool
        public var incognitoKeyboard: Bool
        public var hideMarkdown: Bool
        public var allowScreenshots: Bool
        public var swipeSections: Bool
        public var diaryCalendar: Bool
        public var todoView: TodoView
        public var shakeLock: Bool
        public var volumeLock: Bool
        public var syncUri: String?
        public var syncName: String?

        public init(
            theme: ThemeMode = .system,
            sort: SortOrder = .updated,
            lockOnScreenOff: Bool = true,
            idleLockMinutes: Int = 5,
            backgroundLockSeconds: Int = 60,
            clearClipboard: Bool = true,
            blockCopy: Bool = false,
            incognitoKeyboard: Bool = true,
            hideMarkdown: Bool = true,
            allowScreenshots: Bool = false,
            swipeSections: Bool = true,
            diaryCalendar: Bool = false,
            todoView: TodoView = .list,
            shakeLock: Bool = false,
            volumeLock: Bool = false,
            syncUri: String? = nil,
            syncName: String? = nil
        ) {
            self.theme = theme
            self.sort = sort
            self.lockOnScreenOff = lockOnScreenOff
            self.idleLockMinutes = idleLockMinutes
            self.backgroundLockSeconds = backgroundLockSeconds
            self.clearClipboard = clearClipboard
            self.blockCopy = blockCopy
            self.incognitoKeyboard = incognitoKeyboard
            self.hideMarkdown = hideMarkdown
            self.allowScreenshots = allowScreenshots
            self.swipeSections = swipeSections
            self.diaryCalendar = diaryCalendar
            self.todoView = todoView
            self.shakeLock = shakeLock
            self.volumeLock = volumeLock
            self.syncUri = syncUri
            self.syncName = syncName
        }
    }

    public static let idleOptions = [1, 5, 15, 0]
    public static let never = -1
    public static let backgroundOptions = [0, 60, 300, 900, 3600, 4 * 3600, 24 * 3600, never]

    private let defaults: UserDefaults
    private let suiteName: String

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.suiteName = "app.palimpsest.settings"
    }

    public var current: Values {
        Values(
            theme: ThemeMode(rawValue: defaults.string(forKey: Keys.theme) ?? "") ?? .system,
            sort: SortOrder(rawValue: defaults.string(forKey: Keys.sort) ?? "") ?? .updated,
            lockOnScreenOff: defaults.object(forKey: Keys.screenOff) != nil ? defaults.bool(forKey: Keys.screenOff) : true,
            idleLockMinutes: defaults.object(forKey: Keys.idle) != nil ? defaults.integer(forKey: Keys.idle) : 5,
            backgroundLockSeconds: defaults.object(forKey: Keys.background) != nil ? defaults.integer(forKey: Keys.background) : 60,
            clearClipboard: defaults.object(forKey: Keys.clearClipboard) != nil ? defaults.bool(forKey: Keys.clearClipboard) : true,
            blockCopy: defaults.bool(forKey: Keys.blockCopy),
            incognitoKeyboard: defaults.object(forKey: Keys.incognitoKeyboard) != nil ? defaults.bool(forKey: Keys.incognitoKeyboard) : true,
            hideMarkdown: defaults.object(forKey: Keys.hideMarkdown) != nil ? defaults.bool(forKey: Keys.hideMarkdown) : true,
            allowScreenshots: defaults.bool(forKey: Keys.screenshots),
            swipeSections: defaults.object(forKey: Keys.swipe) != nil ? defaults.bool(forKey: Keys.swipe) : true,
            diaryCalendar: defaults.bool(forKey: Keys.diaryCalendar),
            todoView: TodoView(rawValue: defaults.string(forKey: Keys.todoView) ?? "") ?? .list,
            shakeLock: defaults.bool(forKey: Keys.shakeLock),
            volumeLock: defaults.bool(forKey: Keys.volumeLock),
            syncUri: defaults.string(forKey: Keys.syncUri),
            syncName: defaults.string(forKey: Keys.syncName)
        )
    }

    public func update(_ v: Values) {
        defaults.set(v.theme.rawValue, forKey: Keys.theme)
        defaults.set(v.sort.rawValue, forKey: Keys.sort)
        defaults.set(v.lockOnScreenOff, forKey: Keys.screenOff)
        defaults.set(v.idleLockMinutes, forKey: Keys.idle)
        defaults.set(v.backgroundLockSeconds, forKey: Keys.background)
        defaults.set(v.clearClipboard, forKey: Keys.clearClipboard)
        defaults.set(v.blockCopy, forKey: Keys.blockCopy)
        defaults.set(v.incognitoKeyboard, forKey: Keys.incognitoKeyboard)
        defaults.set(v.hideMarkdown, forKey: Keys.hideMarkdown)
        defaults.set(v.allowScreenshots, forKey: Keys.screenshots)
        defaults.set(v.swipeSections, forKey: Keys.swipe)
        defaults.set(v.diaryCalendar, forKey: Keys.diaryCalendar)
        defaults.set(v.todoView.rawValue, forKey: Keys.todoView)
        defaults.set(v.shakeLock, forKey: Keys.shakeLock)
        defaults.set(v.volumeLock, forKey: Keys.volumeLock)
        defaults.set(v.syncUri, forKey: Keys.syncUri)
        defaults.set(v.syncName, forKey: Keys.syncName)
    }

    public func reset() {
        for key in Keys.all {
            defaults.removeObject(forKey: key)
        }
    }

    private enum Keys {
        static let theme = "theme"
        static let sort = "sort"
        static let screenOff = "lock_on_screen_off"
        static let idle = "idle_lock_minutes"
        static let background = "background_lock_seconds"
        static let clearClipboard = "clear_clipboard"
        static let blockCopy = "block_copy"
        static let incognitoKeyboard = "incognito_keyboard"
        static let hideMarkdown = "hide_markdown"
        static let screenshots = "allow_screenshots"
        static let swipe = "swipe_sections"
        static let diaryCalendar = "diary_calendar"
        static let todoView = "todo_view"
        static let shakeLock = "shake_lock"
        static let volumeLock = "volume_lock"
        static let syncUri = "sync_uri"
        static let syncName = "sync_name"

        static let all = [
            theme, sort, screenOff, idle, background, clearClipboard, blockCopy,
            incognitoKeyboard, hideMarkdown, screenshots, swipe, diaryCalendar,
            todoView, shakeLock, volumeLock, syncUri, syncName
        ]
    }
}
