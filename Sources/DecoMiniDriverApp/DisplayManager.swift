import Foundation
import AppKit
import CoreGraphics
import DecoMiniCore

/// Enumerates active macOS displays in Quartz global coordinates (origin at primary top-left, +Y down).
@MainActor
final class DisplayManager {
    static func currentDisplays() -> [DisplayDescriptor] {
        let screens = NSScreen.screens
        guard !screens.isEmpty else {
            return [
                DisplayDescriptor(
                    id: CGMainDisplayID(),
                    name: "Primary Display",
                    bounds: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                    isPrimary: true
                )
            ]
        }

        let mainID = CGMainDisplayID()
        var results: [DisplayDescriptor] = []
        results.reserveCapacity(screens.count)

        for (index, screen) in screens.enumerated() {
            let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            let displayID = number?.uint32Value ?? (index == 0 ? mainID : UInt32(index + 1))
            let cgBounds = CGDisplayBounds(displayID)
            let isPrimary = displayID == mainID
            let rawName = screen.localizedName.trimmingCharacters(in: .whitespacesAndNewlines)
            let label = rawName.isEmpty ? "Display \(index + 1)" : rawName
            let displayName = isPrimary && screens.count > 1 ? "\(label) (Main)" : label

            results.append(DisplayDescriptor(
                id: displayID,
                name: displayName,
                bounds: cgBounds,
                isPrimary: isPrimary
            ))
        }

        // Keep primary display first, then left-to-right.
        return results.sorted { a, b in
            if a.isPrimary != b.isPrimary { return a.isPrimary }
            if a.bounds.minX != b.bounds.minX { return a.bounds.minX < b.bounds.minX }
            return a.bounds.minY < b.bounds.minY
        }
    }
}
