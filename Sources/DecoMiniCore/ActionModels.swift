import Foundation
import CoreGraphics

/// Modifier flags stored in configuration files as human-readable strings.
public enum ModifierKey: String, Codable, Sendable, CaseIterable, Hashable, Identifiable {
    case command
    case shift
    case option
    case control
    case function

    public var id: String { rawValue }

    public var symbol: String {
        switch self {
        case .control: return "⌃"
        case .option: return "⌥"
        case .shift: return "⇧"
        case .command: return "⌘"
        case .function: return "🌐"
        }
    }

    public var displayName: String {
        switch self {
        case .control: return "Control"
        case .option: return "Option"
        case .shift: return "Shift"
        case .command: return "Command"
        case .function: return "Fn"
        }
    }

    public var cgFlag: CGEventFlags {
        switch self {
        case .command: return .maskCommand
        case .shift: return .maskShift
        case .option: return .maskAlternate
        case .control: return .maskControl
        case .function: return .maskSecondaryFn
        }
    }

    public var virtualKeyCode: UInt16 {
        switch self {
        case .command: return 55   // kVK_Command
        case .shift: return 56     // kVK_Shift
        case .option: return 58    // kVK_Option
        case .control: return 59   // kVK_Control
        case .function: return 63  // kVK_Function
        }
    }

    /// Standard macOS visual order: ⌃ ⌥ ⇧ ⌘
    public static let displayOrder: [ModifierKey] = [.control, .option, .shift, .command, .function]

    public static func from(cgFlags: CGEventFlags) -> [ModifierKey] {
        displayOrder.filter { cgFlags.contains($0.cgFlag) }
    }

    public static func combinedCGFlags(_ modifiers: [ModifierKey]) -> CGEventFlags {
        modifiers.reduce(CGEventFlags()) { acc, mod in
            acc.union(mod.cgFlag)
        }
    }
}

/// A keyboard shortcut binding. When `keyCode` is `nil`, the binding acts as a pure modifier hold (e.g., hold `⇧ Shift`).
public struct KeyShortcut: Codable, Sendable, Equatable, Hashable {
    public var keyCode: UInt16?
    public var modifiers: [ModifierKey]

    public init(keyCode: UInt16? = nil, modifiers: [ModifierKey] = []) {
        self.keyCode = keyCode
        self.modifiers = ModifierKey.displayOrder.filter { modifiers.contains($0) }
    }

    public var isEmpty: Bool {
        keyCode == nil && modifiers.isEmpty
    }

    public var isModifierOnly: Bool {
        keyCode == nil && !modifiers.isEmpty
    }

    public var displayString: String {
        let mods = ModifierKey.displayOrder
            .filter { modifiers.contains($0) }
            .map(\.symbol)
            .joined()
        if let code = keyCode {
            let keyLabel = VirtualKeyCode.label(for: code)
            return mods.isEmpty ? keyLabel : "\(mods)\(keyLabel)"
        }
        if !modifiers.isEmpty {
            let names = ModifierKey.displayOrder
                .filter { modifiers.contains($0) }
                .map { "\($0.symbol) \($0.displayName)" }
                .joined(separator: " + ")
            return names
        }
        return "Unassigned"
    }
}

/// Mouse button action kinds.
public enum MouseButtonAction: String, Codable, Sendable, CaseIterable, Identifiable {
    case left
    case right
    case middle
    case doubleLeft
    case button4Back
    case button5Forward

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .left: return "Left Click"
        case .right: return "Right Click"
        case .middle: return "Middle Click"
        case .doubleLeft: return "Double Click"
        case .button4Back: return "Back (Button 4)"
        case .button5Forward: return "Forward (Button 5)"
        }
    }
}

/// Scroll direction for step-scroll key bindings.
public enum ScrollDirection: String, Codable, Sendable, CaseIterable, Identifiable {
    case up
    case down
    case left
    case right

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .up: return "Scroll Up"
        case .down: return "Scroll Down"
        case .left: return "Scroll Left"
        case .right: return "Scroll Right"
        }
    }
}

/// Action assignable to any express key (K1–K8) or pen barrel button (B1–B2).
public enum ButtonAction: Codable, Sendable, Equatable, Hashable {
    case disabled
    case keyShortcut(KeyShortcut)
    case mouseButton(MouseButtonAction)
    case scroll(direction: ScrollDirection, lines: Int)
    case panScroll
    case toggleEraser
    case holdEraser
    case cycleDisplay
    case toggleMappingMode
    case precisionMode

    public enum Category: String, CaseIterable, Identifiable, Sendable {
        case disabled = "Disabled"
        case keyShortcut = "Keyboard Shortcut"
        case mouseButton = "Mouse Button"
        case scroll = "Scroll Step"
        case panScroll = "Pan / Drag to Scroll"
        case toggleEraser = "Toggle Pen / Eraser"
        case holdEraser = "Hold for Eraser"
        case cycleDisplay = "Switch Display"
        case toggleMappingMode = "Toggle Absolute / Relative"
        case precisionMode = "Hold Precision Mode"

        public var id: String { rawValue }
    }

    public var category: Category {
        switch self {
        case .disabled: return .disabled
        case .keyShortcut: return .keyShortcut
        case .mouseButton: return .mouseButton
        case .scroll: return .scroll
        case .panScroll: return .panScroll
        case .toggleEraser: return .toggleEraser
        case .holdEraser: return .holdEraser
        case .cycleDisplay: return .cycleDisplay
        case .toggleMappingMode: return .toggleMappingMode
        case .precisionMode: return .precisionMode
        }
    }

    public static func defaultFor(category: Category) -> ButtonAction {
        switch category {
        case .disabled: return .disabled
        case .keyShortcut: return .keyShortcut(KeyShortcut(keyCode: VirtualKeyCode.z, modifiers: [.command]))
        case .mouseButton: return .mouseButton(.right)
        case .scroll: return .scroll(direction: .up, lines: 3)
        case .panScroll: return .panScroll
        case .toggleEraser: return .toggleEraser
        case .holdEraser: return .holdEraser
        case .cycleDisplay: return .cycleDisplay
        case .toggleMappingMode: return .toggleMappingMode
        case .precisionMode: return .precisionMode
        }
    }

    public var summary: String {
        switch self {
        case .disabled: return "Disabled"
        case .keyShortcut(let s): return s.displayString
        case .mouseButton(let m): return m.displayName
        case .scroll(let dir, let lines): return "\(dir.displayName) (\(lines))"
        case .panScroll: return "Pan / Scroll"
        case .toggleEraser: return "Toggle Eraser"
        case .holdEraser: return "Hold Eraser"
        case .cycleDisplay: return "Switch Display"
        case .toggleMappingMode: return "Abs / Rel Mode"
        case .precisionMode: return "Precision (Hold)"
        }
    }

    private enum CodingKeys: String, CodingKey {
        case type
        case shortcut
        case mouseButton
        case direction
        case lines
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(String.self, forKey: .type)
        switch type {
        case "disabled":
            self = .disabled
        case "keyShortcut":
            let shortcut = try container.decode(KeyShortcut.self, forKey: .shortcut)
            self = .keyShortcut(shortcut)
        case "mouseButton":
            let btn = try container.decode(MouseButtonAction.self, forKey: .mouseButton)
            self = .mouseButton(btn)
        case "scroll":
            let dir = try container.decode(ScrollDirection.self, forKey: .direction)
            let lines = try container.decodeIfPresent(Int.self, forKey: .lines) ?? 3
            self = .scroll(direction: dir, lines: max(1, min(lines, 24)))
        case "panScroll":
            self = .panScroll
        case "toggleEraser":
            self = .toggleEraser
        case "holdEraser":
            self = .holdEraser
        case "cycleDisplay":
            self = .cycleDisplay
        case "toggleMappingMode":
            self = .toggleMappingMode
        case "precisionMode":
            self = .precisionMode
        default:
            self = .disabled
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .disabled:
            try container.encode("disabled", forKey: .type)
        case .keyShortcut(let shortcut):
            try container.encode("keyShortcut", forKey: .type)
            try container.encode(shortcut, forKey: .shortcut)
        case .mouseButton(let button):
            try container.encode("mouseButton", forKey: .type)
            try container.encode(button, forKey: .mouseButton)
        case .scroll(let direction, let lines):
            try container.encode("scroll", forKey: .type)
            try container.encode(direction, forKey: .direction)
            try container.encode(lines, forKey: .lines)
        case .panScroll:
            try container.encode("panScroll", forKey: .type)
        case .toggleEraser:
            try container.encode("toggleEraser", forKey: .type)
        case .holdEraser:
            try container.encode("holdEraser", forKey: .type)
        case .cycleDisplay:
            try container.encode("cycleDisplay", forKey: .type)
        case .toggleMappingMode:
            try container.encode("toggleMappingMode", forKey: .type)
        case .precisionMode:
            try container.encode("precisionMode", forKey: .type)
        }
    }
}

/// Standard macOS ANSI virtual key codes (matching HIToolbox/Events.h `kVK_*` constants).
public enum VirtualKeyCode {
    public static let a: UInt16 = 0x00
    public static let s: UInt16 = 0x01
    public static let d: UInt16 = 0x02
    public static let f: UInt16 = 0x03
    public static let h: UInt16 = 0x04
    public static let g: UInt16 = 0x05
    public static let z: UInt16 = 0x06
    public static let x: UInt16 = 0x07
    public static let c: UInt16 = 0x08
    public static let v: UInt16 = 0x09
    public static let b: UInt16 = 0x0B
    public static let q: UInt16 = 0x0C
    public static let w: UInt16 = 0x0D
    public static let e: UInt16 = 0x0E
    public static let r: UInt16 = 0x0F
    public static let y: UInt16 = 0x10
    public static let t: UInt16 = 0x11
    public static let one: UInt16 = 0x12
    public static let two: UInt16 = 0x13
    public static let three: UInt16 = 0x14
    public static let four: UInt16 = 0x15
    public static let six: UInt16 = 0x16
    public static let five: UInt16 = 0x17
    public static let equal: UInt16 = 0x18
    public static let nine: UInt16 = 0x19
    public static let seven: UInt16 = 0x1A
    public static let minus: UInt16 = 0x1B
    public static let eight: UInt16 = 0x1C
    public static let zero: UInt16 = 0x1D
    public static let rightBracket: UInt16 = 0x1E
    public static let o: UInt16 = 0x1F
    public static let u: UInt16 = 0x20
    public static let leftBracket: UInt16 = 0x21
    public static let i: UInt16 = 0x22
    public static let p: UInt16 = 0x23
    public static let returnKey: UInt16 = 0x24
    public static let l: UInt16 = 0x25
    public static let j: UInt16 = 0x26
    public static let quote: UInt16 = 0x27
    public static let k: UInt16 = 0x28
    public static let semicolon: UInt16 = 0x29
    public static let backslash: UInt16 = 0x2A
    public static let comma: UInt16 = 0x2B
    public static let slash: UInt16 = 0x2C
    public static let n: UInt16 = 0x2D
    public static let m: UInt16 = 0x2E
    public static let period: UInt16 = 0x2F
    public static let tab: UInt16 = 0x30
    public static let space: UInt16 = 0x31
    public static let grave: UInt16 = 0x32
    public static let delete: UInt16 = 0x33
    public static let escape: UInt16 = 0x35
    public static let rightCommand: UInt16 = 0x36
    public static let command: UInt16 = 0x37
    public static let shift: UInt16 = 0x38
    public static let capsLock: UInt16 = 0x39
    public static let option: UInt16 = 0x3A
    public static let control: UInt16 = 0x3B
    public static let rightShift: UInt16 = 0x3C
    public static let rightOption: UInt16 = 0x3D
    public static let rightControl: UInt16 = 0x3E
    public static let function: UInt16 = 0x3F
    public static let f1: UInt16 = 0x7A
    public static let f2: UInt16 = 0x78
    public static let f3: UInt16 = 0x63
    public static let f4: UInt16 = 0x76
    public static let f5: UInt16 = 0x60
    public static let f6: UInt16 = 0x61
    public static let f7: UInt16 = 0x62
    public static let f8: UInt16 = 0x64
    public static let f9: UInt16 = 0x65
    public static let f10: UInt16 = 0x6D
    public static let f11: UInt16 = 0x67
    public static let f12: UInt16 = 0x6F
    public static let forwardDelete: UInt16 = 0x75
    public static let home: UInt16 = 0x73
    public static let end: UInt16 = 0x77
    public static let pageUp: UInt16 = 0x74
    public static let pageDown: UInt16 = 0x79
    public static let leftArrow: UInt16 = 0x7B
    public static let rightArrow: UInt16 = 0x7C
    public static let downArrow: UInt16 = 0x7D
    public static let upArrow: UInt16 = 0x7E

    public static let modifierKeyCodes: Set<UInt16> = [
        command, rightCommand, shift, rightShift,
        option, rightOption, control, rightControl,
        capsLock, function
    ]

    public static func isModifier(_ keyCode: UInt16) -> Bool {
        modifierKeyCodes.contains(keyCode)
    }

    public static func label(for keyCode: UInt16) -> String {
        labels[keyCode] ?? String(format: "Key 0x%02X", keyCode)
    }

    private static let labels: [UInt16: String] = [
        0x00: "A", 0x01: "S", 0x02: "D", 0x03: "F", 0x04: "H", 0x05: "G",
        0x06: "Z", 0x07: "X", 0x08: "C", 0x09: "V", 0x0B: "B", 0x0C: "Q",
        0x0D: "W", 0x0E: "E", 0x0F: "R", 0x10: "Y", 0x11: "T",
        0x12: "1", 0x13: "2", 0x14: "3", 0x15: "4", 0x16: "6", 0x17: "5",
        0x18: "=", 0x19: "9", 0x1A: "7", 0x1B: "-", 0x1C: "8", 0x1D: "0",
        0x1E: "]", 0x1F: "O", 0x20: "U", 0x21: "[", 0x22: "I", 0x23: "P",
        0x24: "↩", 0x25: "L", 0x26: "J", 0x27: "'", 0x28: "K", 0x29: ";",
        0x2A: "\\", 0x2B: ",", 0x2C: "/", 0x2D: "N", 0x2E: "M", 0x2F: ".",
        0x30: "⇥", 0x31: "Space", 0x32: "`", 0x33: "⌫", 0x35: "Esc",
        0x36: "⌘R", 0x37: "⌘", 0x38: "⇧", 0x39: "⇪", 0x3A: "⌥", 0x3B: "⌃",
        0x3C: "⇧R", 0x3D: "⌥R", 0x3E: "⌃R", 0x3F: "Fn",
        0x41: "Num.", 0x43: "Num*", 0x45: "Num+", 0x47: "Clear",
        0x4B: "Num/", 0x4C: "Enter", 0x4E: "Num-", 0x51: "Num=",
        0x52: "Num0", 0x53: "Num1", 0x54: "Num2", 0x55: "Num3", 0x56: "Num4",
        0x57: "Num5", 0x58: "Num6", 0x59: "Num7", 0x5B: "Num8", 0x5C: "Num9",
        0x60: "F5", 0x61: "F6", 0x62: "F7", 0x63: "F3", 0x64: "F8",
        0x65: "F9", 0x67: "F11", 0x6D: "F10", 0x6F: "F12",
        0x73: "Home", 0x74: "PgUp", 0x75: "⌦", 0x76: "F4", 0x77: "End",
        0x78: "F2", 0x79: "PgDn", 0x7A: "F1",
        0x7B: "←", 0x7C: "→", 0x7D: "↓", 0x7E: "↑"
    ]
}
