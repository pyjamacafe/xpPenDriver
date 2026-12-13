import XCTest
import CoreGraphics
@testable import DecoMiniCore

final class HIDReportParserTests: XCTestCase {
    func testDecodesPenReportV2WithMaxPressureAndNegativeTilt() {
        // Report ID 0x02, status 0xA3 (in-range 0x20 | tip 0x01 | B1 0x02 | bit7 0x80)
        // X = 35595 (0x8B0B), Y = 22219 (0x56CB), Pressure = 16383 (0x3FFF)
        // TiltX = -45 (0xD3), TiltY = +60 (0x3C), overflow X=0, Y=0
        let raw: [UInt8] = [
            0x02, 0xA3,
            0x0B, 0x8B,
            0xCB, 0x56,
            0xFF, 0x3F,
            0xD3, 0x3C,
            0x00, 0x00
        ]

        let packet = HIDReportParser.parse(raw)
        guard case .pen(let pen) = packet else {
            return XCTFail("Expected .pen packet, got \(packet)")
        }
        XCTAssertEqual(pen.rawX, 35595)
        XCTAssertEqual(pen.rawY, 22219)
        XCTAssertEqual(pen.rawPressure, 16383)
        XCTAssertEqual(pen.tiltX, -45)
        XCTAssertEqual(pen.tiltY, 60)
        XCTAssertTrue(pen.tipSwitch)
        XCTAssertTrue(pen.button1)
        XCTAssertFalse(pen.button2)
        XCTAssertFalse(pen.eraser)
        XCTAssertTrue(pen.inRange)
    }

    func testDecodesOverflowCoordinates() {
        // X = 0x010002 = 65538, Y = 0x020005 = 131077
        let raw: [UInt8] = [
            0x02, 0xA0,
            0x02, 0x00,
            0x05, 0x00,
            0x00, 0x00,
            0x00, 0x00,
            0x01, 0x02
        ]
        guard case .pen(let pen) = HIDReportParser.parse(raw) else {
            return XCTFail("Expected .pen packet")
        }
        XCTAssertEqual(pen.rawX, 65538)
        XCTAssertEqual(pen.rawY, 131077)
        XCTAssertFalse(pen.tipSwitch)
        XCTAssertTrue(pen.inRange)
    }

    func testDecodesEraserAndBarrelButton2() {
        // 0xA0 | 0x04 (B2) | 0x08 (Eraser) = 0xAC
        let raw: [UInt8] = [0x02, 0xAC, 0x10, 0x00, 0x20, 0x00, 0x00, 0x00, 0x05, 0xFB, 0x00, 0x00]
        guard case .pen(let pen) = HIDReportParser.parse(raw) else {
            return XCTFail("Expected .pen packet")
        }
        XCTAssertFalse(pen.button1)
        XCTAssertTrue(pen.button2)
        XCTAssertTrue(pen.eraser)
        XCTAssertEqual(pen.tiltX, 5)
        XCTAssertEqual(pen.tiltY, -5)
    }

    func testDecodesAuxExpressKeysK1ThroughK8() {
        // K1 (bit 0), K4 (bit 3), K8 (bit 7) pressed -> 0b1000_1001 = 0x89
        let raw: [UInt8] = [0x02, 0xF0, 0x89, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]
        guard case .aux(let aux) = HIDReportParser.parse(raw) else {
            return XCTFail("Expected .aux packet")
        }
        XCTAssertEqual(aux.pressedIndices(count: 8), [0, 3, 7])
        XCTAssertTrue(aux.isPressed(keyIndex: 0))
        XCTAssertFalse(aux.isPressed(keyIndex: 1))
        XCTAssertTrue(aux.isPressed(keyIndex: 7))

        // Key release packet
        let release: [UInt8] = [0x02, 0xF0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]
        guard case .aux(let auxRel) = HIDReportParser.parse(release) else {
            return XCTFail("Expected .aux release")
        }
        XCTAssertTrue(auxRel.pressedIndices(count: 8).isEmpty)
    }

    func testControlAndIdleReports() {
        XCTAssertEqual(HIDReportParser.parse([0x02, 0xC0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]), .outOfRange)
        XCTAssertEqual(HIDReportParser.parse([0x02, 0x80, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]), .outOfRange)
        XCTAssertEqual(HIDReportParser.parse([0x02, 0xB4, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]), .initEcho(status: 0xB4))
        XCTAssertEqual(HIDReportParser.parse([0x02, 0xB0, 0x04, 0, 0, 0, 0, 0, 0, 0, 0, 0]), .initEcho(status: 0xB0))
        // Regression test for actual Deco mini7 V2 ACK packet (`02 B1 04 ...`) observed on hardware.
        XCTAssertEqual(HIDReportParser.parse([0x02, 0xB1, 0x04, 0, 0, 0, 0, 0, 0, 0, 0, 0]), .initEcho(status: 0xB1))
        XCTAssertEqual(HIDReportParser.parse([0x02, 0xF2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]), .idle(status: 0xF2))
        XCTAssertEqual(HIDReportParser.parse([0x02, 0xF8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]), .idle(status: 0xF8))
        if case .ignored = HIDReportParser.parse([0x02, 0xD0, 0x01, 0, 0, 0, 0, 0, 0, 0, 0, 0]) {
            // ok
        } else {
            XCTFail("Expected unknown status 0xD0 to be ignored")
        }
    }

    func testNormalizesStrippedReportID() {
        let stripped: [UInt8] = [0xA1, 0x10, 0x00, 0x20, 0x00, 0x00, 0x10, 0x00, 0x00, 0x00, 0x00]
        let normalized = stripped.withUnsafeBufferPointer { buf in
            HIDReportParser.normalizeReport(reportID: 0x02, bytes: buf, expectedLength: 12)
        }
        XCTAssertEqual(normalized.count, 12)
        XCTAssertEqual(normalized[0], 0x02)
        XCTAssertEqual(normalized[1], 0xA1)
    }

    func testRejectsShortOrWrongReportID() {
        if case .ignored = HIDReportParser.parse([0x02, 0xA0, 0x00]) {
            // ok
        } else {
            XCTFail("Expected short report to be ignored")
        }
        if case .ignored = HIDReportParser.parse([0x07, 0xA0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]) {
            // ok
        } else {
            XCTFail("Expected non-0x02 report ID to be ignored")
        }
    }
}

final class PressureCurveTests: XCTestCase {
    func testLinearCurveMatchesIdentity() {
        let curve = PressureCurveConfig.preset(.linear, tipThreshold: 0.0, maxClamp: 1.0)
        for step in 0...20 {
            let x = Double(step) / 20.0
            XCTAssertEqual(curve.evaluate(normalized: x), x, accuracy: 1e-4)
        }
    }

    func testSoftAndFirmCurveOrdering() {
        let soft = PressureCurveConfig.preset(.soft, tipThreshold: 0.0, maxClamp: 1.0)
        let linear = PressureCurveConfig.preset(.linear, tipThreshold: 0.0, maxClamp: 1.0)
        let firm = PressureCurveConfig.preset(.firm, tipThreshold: 0.0, maxClamp: 1.0)

        let midSoft = soft.evaluate(normalized: 0.5)
        let midLinear = linear.evaluate(normalized: 0.5)
        let midFirm = firm.evaluate(normalized: 0.5)

        XCTAssertGreaterThan(midSoft, midLinear)
        XCTAssertLessThan(midFirm, midLinear)
    }

    func testAllPresetsAreMonotonicAndBounded() {
        for preset in PressureCurvePreset.allCases {
            let curve = PressureCurveConfig.preset(preset, tipThreshold: 0.02, maxClamp: 0.95)
            XCTAssertEqual(curve.evaluate(normalized: 0.0), 0.0, accuracy: 1e-9)
            XCTAssertEqual(curve.evaluate(normalized: 0.02), 0.0, accuracy: 1e-9)
            XCTAssertEqual(curve.evaluate(normalized: 0.95), 1.0, accuracy: 1e-9)
            XCTAssertEqual(curve.evaluate(normalized: 1.0), 1.0, accuracy: 1e-9)

            var prev = -1.0
            for i in 0...100 {
                let y = curve.evaluate(normalized: Double(i) / 100.0)
                XCTAssertGreaterThanOrEqual(y, 0.0)
                XCTAssertLessThanOrEqual(y, 1.0)
                XCTAssertGreaterThanOrEqual(y + 1e-6, prev, "Preset \(preset) not monotonic at step \(i)")
                prev = y
            }
        }
    }

    func testRawPressureScalingForV2() {
        let curve = PressureCurveConfig.preset(.linear, tipThreshold: 0.0, maxClamp: 1.0)
        XCTAssertEqual(curve.evaluate(rawPressure: 16383, maxPressure: 16383), 1.0, accuracy: 1e-6)
        XCTAssertEqual(curve.evaluate(rawPressure: 0, maxPressure: 16383), 0.0, accuracy: 1e-6)
    }
}

final class CoordinateMapperTests: XCTestCase {
    private let spec = DeviceSpec.decoMini7V2
    private let displays = [
        DisplayDescriptor(id: 1, name: "Built-in", bounds: CGRect(x: 0, y: 0, width: 1600, height: 1000), isPrimary: true),
        DisplayDescriptor(id: 2, name: "External", bounds: CGRect(x: 1600, y: 0, width: 1920, height: 1080), isPrimary: false)
    ]

    func testAbsoluteFullAreaRotations() {
        var mapper = CoordinateMapper()
        let base = AreaMappingConfig(mode: .absolute, rotation: .deg0, displayTarget: .primary)

        let topLeft = mapper.map(rawX: 0, rawY: 0, spec: spec, config: base, displays: displays, currentCursor: .zero, precisionActive: false)
        XCTAssertEqual(topLeft.x, 0, accuracy: 1)
        XCTAssertEqual(topLeft.y, 0, accuracy: 1)

        var rot180 = base
        rot180.rotation = .deg180
        let flipped = mapper.map(rawX: 0, rawY: 0, spec: spec, config: rot180, displays: displays, currentCursor: .zero, precisionActive: false)
        XCTAssertEqual(flipped.x, 1599.5, accuracy: 1)
        XCTAssertEqual(flipped.y, 999.5, accuracy: 1)

        var rot90 = base
        rot90.rotation = .deg90
        let cw = mapper.map(rawX: 0, rawY: 0, spec: spec, config: rot90, displays: displays, currentCursor: .zero, precisionActive: false)
        XCTAssertEqual(cw.x, 1599.5, accuracy: 1)
        XCTAssertEqual(cw.y, 0, accuracy: 1)

        var rot270 = base
        rot270.rotation = .deg270
        let ccw = mapper.map(rawX: 0, rawY: 0, spec: spec, config: rot270, displays: displays, currentCursor: .zero, precisionActive: false)
        XCTAssertEqual(ccw.x, 0, accuracy: 1)
        XCTAssertEqual(ccw.y, 999.5, accuracy: 1)
    }

    func testSecondaryDisplayOffset() {
        var mapper = CoordinateMapper()
        let cfg = AreaMappingConfig(
            mode: .absolute,
            displayTarget: .display(id: 2, name: "External")
        )
        let center = mapper.map(
            rawX: spec.maxX / 2,
            rawY: spec.maxY / 2,
            spec: spec,
            config: cfg,
            displays: displays,
            currentCursor: .zero,
            precisionActive: false
        )
        XCTAssertEqual(center.x, 1600 + 960, accuracy: 2)
        XCTAssertEqual(center.y, 540, accuracy: 2)
    }

    func testAspectRatioLockPreservesProportions() {
        let target = CGRect(x: 0, y: 0, width: 1920, height: 1080) // 16:9 (~1.778)
        let cfg = AreaMappingConfig(lockAspectRatio: true, tabletArea: .full)
        let eff = CoordinateMapper.effectiveTabletArea(config: cfg, spec: spec, targetScreenRect: target)
        let effWidthMM = eff.width * spec.widthMM
        let effHeightMM = eff.height * spec.heightMM
        XCTAssertEqual(effWidthMM / effHeightMM, 16.0 / 9.0, accuracy: 0.01)
    }

    func testRelativeModeAccumulatesDeltas() {
        var mapper = CoordinateMapper()
        let cfg = AreaMappingConfig(mode: .relative, relativeSensitivity: 10.0)
        let start = CGPoint(x: 500, y: 500)

        let p1 = mapper.map(rawX: 10000, rawY: 10000, spec: spec, config: cfg, displays: displays, currentCursor: start, precisionActive: false)
        XCTAssertEqual(p1, start)

        // Move +10% across width (~17.8 mm * 10 pt/mm = ~178 pt right)
        let deltaRawX = UInt32(Double(spec.maxX) * 0.1)
        let p2 = mapper.map(rawX: 10000 + deltaRawX, rawY: 10000, spec: spec, config: cfg, displays: displays, currentCursor: p1, precisionActive: false)
        XCTAssertEqual(p2.x, 500 + spec.widthMM * 0.1 * 10.0, accuracy: 1.5)
        XCTAssertEqual(p2.y, 500, accuracy: 0.5)
    }
}

final class OneEuroFilterTests: XCTestCase {
    func testAttenuatesSmallHighFrequencyJitter() {
        var smoother = PointSmoother()
        // Seed initial point at baseline 100.0 so we measure steady-state jitter attenuation.
        _ = smoother.filter(x: 100.0, y: 200.0, timestamp: 0.0, strength: 0.7)
        var outputs: [Double] = []
        for i in 1...60 {
            let jitter = (i % 2 == 0) ? 1.0 : -1.0
            let pt = smoother.filter(x: 100.0 + jitter, y: 200.0, timestamp: Double(i) * 0.004, strength: 0.7)
            if i >= 10 {
                outputs.append(pt.x)
            }
        }
        let maxDeviation = outputs.map { abs($0 - 100.0) }.max() ?? 10.0
        XCTAssertLessThan(maxDeviation, 0.15)
    }

    func testTracksFastMotionWithLowLag() {
        var smoother = PointSmoother()
        var lastX = 0.0
        // Simulate a fast 1500 pt/s swipe over 60ms at 250 Hz.
        for i in 0...15 {
            let t = Double(i) * 0.004
            let targetX = t * 1500.0
            lastX = smoother.filter(x: targetX, y: 100.0, timestamp: t, strength: 0.5).x
        }
        XCTAssertGreaterThan(lastX, 65.0) // targetX = 90.0
    }

    func testZeroStrengthBypassesFilter() {
        var smoother = PointSmoother()
        let out = smoother.filter(x: 42.5, y: 99.25, timestamp: 1.0, strength: 0.0)
        XCTAssertEqual(out.x, 42.5)
        XCTAssertEqual(out.y, 99.25)
    }
}

final class ConfigStoreTests: XCTestCase {
    func testSaveLoadRoundTrip() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("DecoMiniTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let fileURL = tmpDir.appendingPathComponent("config.json")

        let store = ConfigStore(fileURL: fileURL)
        var config = DriverConfig.makeDefault()
        config.dryRunMode = true
        config.showMenuBarIcon = false
        config.profiles.append(TabletProfile.makeDrawingPreset())
        config.profiles[0].mapping.rotation = .deg180
        config.profiles[0].mapping.smoothing = 0.42
        config.profiles[0].pen.button1Action = .panScroll
        config.profiles[0].expressKeys[0] = .keyShortcut(KeyShortcut(keyCode: nil, modifiers: [.shift, .command]))
        config.profiles[0].expressKeys[1] = .scroll(direction: .down, lines: 5)

        try store.save(config)
        let loaded = store.loadOrCreate()
        XCTAssertNil(loaded.error)
        XCTAssertEqual(loaded.config, config)

        // Verify valid pretty-printed JSON with sorted keys.
        let text = try String(contentsOf: fileURL, encoding: .utf8)
        XCTAssertTrue(text.contains("\"schemaVersion\" : 1"))
        XCTAssertTrue(text.contains("\"showMenuBarIcon\" : false"))
        XCTAssertTrue(text.contains("\"panScroll\""))
    }

    func testLegacyConfigWithoutShowMenuBarIconDefaultsToTrue() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("DecoMiniTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let fileURL = tmpDir.appendingPathComponent("config.json")

        let store = ConfigStore(fileURL: fileURL)
        var original = DriverConfig.makeDefault()
        original.profiles[0].mapping.smoothing = 0.38
        try store.save(original)

        // Strip `showMenuBarIcon` to simulate a config created before this option existed.
        let data = try Data(contentsOf: fileURL)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        json.removeValue(forKey: "showMenuBarIcon")
        let legacyData = try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted])
        try legacyData.write(to: fileURL)

        let loaded = store.loadOrCreate()
        XCTAssertNil(loaded.error)
        XCTAssertTrue(loaded.config.showMenuBarIcon)
        XCTAssertEqual(loaded.config.profiles[0].mapping.smoothing, 0.38, accuracy: 1e-6)
        XCTAssertEqual(loaded.config.activeProfileID, original.activeProfileID)
    }
}

final class PermissionStatusTests: XCTestCase {
    func testInputMonitoringStatePrecedenceAndBannerLogic() {
        let granted = PermissionStatus(accessibilityGranted: true, inputMonitoringGranted: true, inputMonitoringDenied: false)
        XCTAssertEqual(granted.inputMonitoringState(hasReceivedInputPackets: false, hidAccessDenied: false), .granted)
        XCTAssertFalse(granted.needsAttentionBanner(hasReceivedInputPackets: false, hidAccessDenied: false))
        // Explicit HID kIOReturnNotPermitted overrides even a granted preflight check.
        XCTAssertEqual(granted.inputMonitoringState(hasReceivedInputPackets: true, hidAccessDenied: true), .blocked)
        XCTAssertTrue(granted.needsAttentionBanner(hasReceivedInputPackets: true, hidAccessDenied: true))

        let denied = PermissionStatus(accessibilityGranted: true, inputMonitoringGranted: false, inputMonitoringDenied: true)
        XCTAssertEqual(denied.inputMonitoringState(hasReceivedInputPackets: false, hidAccessDenied: false), .denied)
        XCTAssertTrue(denied.needsAttentionBanner(hasReceivedInputPackets: false, hidAccessDenied: false))
        // Live vendor 0xFF0A input packets suppress the menu bar warning when Accessibility is granted.
        XCTAssertEqual(denied.inputMonitoringState(hasReceivedInputPackets: true, hidAccessDenied: false), .activeViaVendorHID)
        XCTAssertFalse(denied.needsAttentionBanner(hasReceivedInputPackets: true, hidAccessDenied: false))

        let missingAX = PermissionStatus(accessibilityGranted: false, inputMonitoringGranted: false, inputMonitoringDenied: false)
        XCTAssertEqual(missingAX.inputMonitoringState(hasReceivedInputPackets: false, hidAccessDenied: false), .unknown)
        XCTAssertTrue(missingAX.needsAttentionBanner(hasReceivedInputPackets: true, hidAccessDenied: false))
    }
}

final class UpdateReleaseHelperTests: XCTestCase {
    func testSemVerParsingAndOrdering() throws {
        let v1 = try XCTUnwrap(SemVer("v1.2"))
        let v1Stable = try XCTUnwrap(SemVer("V1.2.0+build.42"))
        let v1Beta = try XCTUnwrap(SemVer("1.2.0-beta.1"))
        let v1Beta2 = try XCTUnwrap(SemVer("1.2.0-beta.2"))
        let v1Beta10 = try XCTUnwrap(SemVer("1.2.0-beta.10"))
        let v1Patch = try XCTUnwrap(SemVer("1.2.1"))
        let v2 = try XCTUnwrap(SemVer("2.0"))

        XCTAssertEqual(v1, v1Stable)
        XCTAssertLessThan(v1Beta, v1Beta2)
        XCTAssertLessThan(v1Beta2, v1Beta10)
        XCTAssertLessThan(v1Beta10, v1Stable)
        XCTAssertLessThan(v1Stable, v1Patch)
        XCTAssertLessThan(v1Patch, v2)

        XCTAssertNil(SemVer(""))
        XCTAssertNil(SemVer("v1.2.3.4"))
        XCTAssertNil(SemVer("1.2-"))
        XCTAssertNil(SemVer("abc"))
    }

    func testParseSHA256SumsHandlesFormatsAndIgnoresInvalidEntries() {
        let validA = String(repeating: "a", count: 64)
        let validB = String(repeating: "B", count: 64)
        let validC = String(repeating: "0123456789abcdef", count: 4)
        let shortDigest = String(repeating: "f", count: 63)
        let nonHex = String(repeating: "g", count: 64)

        let text = """
        # Comment line
        \(validA)  DecoMiniDriver-1.1.0-macOS-arm64.zip
        \(validB)\t*DecoMiniDriver-1.1.0-macOS-arm64.dmg
        \(validC) dist/DecoMiniDriver-1.1.0-macOS-universal.zip
        \(shortDigest)  short.zip
        \(nonHex)  nonhex.zip
        malformedlinewithoutspaces
        """

        let table = UpdateReleaseHelper.parseSHA256Sums(text)
        XCTAssertEqual(table["DecoMiniDriver-1.1.0-macOS-arm64.zip"], validA)
        XCTAssertEqual(table["DecoMiniDriver-1.1.0-macOS-arm64.dmg"], validB.lowercased())
        XCTAssertEqual(table["dist/DecoMiniDriver-1.1.0-macOS-universal.zip"], validC)
        XCTAssertEqual(table["DecoMiniDriver-1.1.0-macOS-universal.zip"], validC)
        XCTAssertNil(table["short.zip"])
        XCTAssertNil(table["nonhex.zip"])
    }

    func testSelectMacAssetsPrefersMacOSIgnoresIOSAndFindsChecksums() {
        let base = URL(string: "https://example.com")!
        let assets = [
            GitHubAsset(name: "DecoMiniDriver-1.1.0-iOS.zip", browserDownloadURL: base.appendingPathComponent("ios.zip"), size: 100),
            GitHubAsset(name: "DecoMiniDriver-1.1.0-iOS.ipa", browserDownloadURL: base.appendingPathComponent("ios.ipa"), size: 100),
            GitHubAsset(name: "DecoMiniDriver-1.1.0-macOS-arm64.dmg", browserDownloadURL: base.appendingPathComponent("mac.dmg"), size: 200),
            GitHubAsset(name: "DecoMiniDriver-1.1.0-macOS-arm64.zip", browserDownloadURL: base.appendingPathComponent("mac.zip"), size: 180),
            GitHubAsset(name: "SHA256SUMS.txt", browserDownloadURL: base.appendingPathComponent("SHA256SUMS.txt"), size: 50)
        ]

        let selected = UpdateReleaseHelper.selectMacAssets(from: assets)
        XCTAssertEqual(selected.zip?.name, "DecoMiniDriver-1.1.0-macOS-arm64.zip")
        XCTAssertEqual(selected.dmg?.name, "DecoMiniDriver-1.1.0-macOS-arm64.dmg")
        XCTAssertEqual(selected.checksum?.name, "SHA256SUMS.txt")
    }

    func testEvaluateLatestReleaseFiltersDraftPrereleaseAndSkipped() {
        let url = URL(string: "https://github.com/pyjamacafe/xpPenDriver/releases/tag/v1.2.0")!
        let current = SemVer(major: 1, minor: 1, patch: 0)

        let draft = GitHubRelease(tagName: "v1.2.0", htmlURL: url, draft: true)
        XCTAssertNil(UpdateReleaseHelper.evaluateLatestRelease(draft, currentVersion: current))

        let pre = GitHubRelease(tagName: "v1.2.0-rc.1", htmlURL: url, prerelease: true)
        XCTAssertNil(UpdateReleaseHelper.evaluateLatestRelease(pre, currentVersion: current))

        let stable = GitHubRelease(tagName: "v1.2.0", name: "Release 1.2.0", body: "Notes", htmlURL: url)
        XCTAssertNil(UpdateReleaseHelper.evaluateLatestRelease(stable, currentVersion: current, skippedVersion: "1.2.0", ignoreSkipped: false))
        let forced = UpdateReleaseHelper.evaluateLatestRelease(stable, currentVersion: current, skippedVersion: "1.2.0", ignoreSkipped: true)
        XCTAssertEqual(forced?.version, SemVer(major: 1, minor: 2, patch: 0))
    }

    func testPrivilegedAppleScriptShellQuotingHandlesSpacesAndApostrophes() {
        let app = "/Applications/Piyush's Apps/Deco Mini Driver.app"
        let backup = "/Applications/Piyush's Apps/Deco Mini Driver.app.backup.123"
        let staged = "/tmp/Stage Dir/O'Brien/DecoMiniDriver.app"
        let stageDir = "/tmp/Stage Dir/O'Brien"
        let zip = "/tmp/Update's File.zip"

        let cmd = UpdateReleaseHelper.buildPrivilegedSwapCommand(
            appPath: app,
            backupPath: backup,
            newAppPath: staged,
            stagePath: stageDir,
            zipPath: zip
        )
        XCTAssertTrue(cmd.contains("'/Applications/Piyush'\\''s Apps/Deco Mini Driver.app'"))
        XCTAssertTrue(cmd.contains("'/tmp/Stage Dir/O'\\''Brien/DecoMiniDriver.app'"))
        XCTAssertTrue(cmd.contains("/usr/bin/ditto"))
        XCTAssertTrue(cmd.contains("/usr/bin/xattr -dr com.apple.quarantine"))

        let appleScript = UpdateReleaseHelper.buildPrivilegedAppleScriptSource(
            appPath: app,
            backupPath: backup,
            newAppPath: staged,
            stagePath: stageDir,
            zipPath: zip
        )
        XCTAssertTrue(appleScript.hasPrefix("do shell script \""))
        XCTAssertTrue(appleScript.hasSuffix("\" with administrator privileges"))
        // Backslashes inside POSIX escaped apostrophes must be double-escaped for AppleScript strings.
        XCTAssertTrue(appleScript.contains("'\\\\''"))
    }
}

final class SyntheticModifierTrackerTests: XCTestCase {
    func testMultiModifierPressAndReleaseClearsStaleSystemFlags() {
        var tracker = SyntheticModifierTracker(pendingClearWindow: 0.08)

        // Press Shift + Command (e.g. Pen Button 1 bound to ⇧⌘A).
        let shiftDown = tracker.press(.shift, rawSystemFlags: [], now: 10.000)
        XCTAssertEqual(shiftDown, ModifierFlagsTransition(modifier: .shift, keyDown: true, flags: [.maskShift]))

        let cmdDown = tracker.press(.command, rawSystemFlags: [.maskShift], now: 10.000)
        XCTAssertEqual(cmdDown, ModifierFlagsTransition(modifier: .command, keyDown: true, flags: [.maskShift, .maskCommand]))

        // Key down/up while held sees Shift + Command.
        XCTAssertEqual(
            tracker.activeEventFlags(rawSystemFlags: [.maskShift, .maskCommand], now: 10.010),
            [.maskShift, .maskCommand]
        )

        // Release in reverse order while .combinedSessionState still reports stale Shift + Command.
        let cmdUp = tracker.release(.command, rawSystemFlags: [.maskShift, .maskCommand], now: 10.040)
        XCTAssertEqual(cmdUp, ModifierFlagsTransition(modifier: .command, keyDown: false, flags: [.maskShift]))

        let shiftUp = tracker.release(.shift, rawSystemFlags: [.maskShift, .maskCommand], now: 10.040)
        XCTAssertEqual(shiftUp, ModifierFlagsTransition(modifier: .shift, keyDown: false, flags: []))

        // Immediately after release (WindowServer hasn't flushed yet), mouseMoved must NOT get stale mods=SM.
        XCTAssertEqual(
            tracker.activeEventFlags(rawSystemFlags: [.maskShift, .maskCommand], now: 10.044),
            []
        )

        // Once WindowServer flushes to [], pending-clear markers drop immediately and physical Shift works right away.
        XCTAssertEqual(tracker.activeEventFlags(rawSystemFlags: [], now: 10.048), [])
        XCTAssertEqual(tracker.activeEventFlags(rawSystemFlags: [.maskShift], now: 10.055), [.maskShift])
    }

    func testReleasePreservesPhysicallyHeldModifiers() {
        var tracker = SyntheticModifierTracker(pendingClearWindow: 0.08)

        // Physical Option is already held by user on keyboard.
        let shiftDown = tracker.press(.shift, rawSystemFlags: [.maskAlternate], now: 1.000)
        XCTAssertEqual(shiftDown?.flags, [.maskAlternate, .maskShift])

        let cmdDown = tracker.press(.command, rawSystemFlags: [.maskAlternate, .maskShift], now: 1.000)
        XCTAssertEqual(cmdDown?.flags, [.maskAlternate, .maskShift, .maskCommand])

        // Releasing synthetic Cmd and Shift preserves physical Option even with stale combinedSessionState.
        let cmdUp = tracker.release(.command, rawSystemFlags: [.maskAlternate, .maskShift, .maskCommand], now: 1.050)
        XCTAssertEqual(cmdUp?.flags, [.maskAlternate, .maskShift])

        let shiftUp = tracker.release(.shift, rawSystemFlags: [.maskAlternate, .maskShift, .maskCommand], now: 1.050)
        XCTAssertEqual(shiftUp?.flags, [.maskAlternate])

        XCTAssertEqual(
            tracker.activeEventFlags(rawSystemFlags: [.maskAlternate, .maskShift, .maskCommand], now: 1.055),
            [.maskAlternate]
        )
    }

    func testPhysicallyHeldModifierIsNotHijackedOrReasserted() {
        var tracker = SyntheticModifierTracker(pendingClearWindow: 0.08)

        // User physically holds Shift, then presses tablet ⇧⌘A.
        XCTAssertNil(tracker.press(.shift, rawSystemFlags: [.maskShift], now: 2.000))
        let cmdDown = tracker.press(.command, rawSystemFlags: [.maskShift], now: 2.000)
        XCTAssertEqual(cmdDown, ModifierFlagsTransition(modifier: .command, keyDown: true, flags: [.maskShift, .maskCommand]))

        // User releases physical Shift BEFORE releasing tablet ⇧⌘A (raw system only has our synthetic Cmd).
        let cmdUp = tracker.release(.command, rawSystemFlags: [.maskCommand], now: 2.040)
        XCTAssertEqual(cmdUp, ModifierFlagsTransition(modifier: .command, keyDown: false, flags: []))
        XCTAssertNil(tracker.release(.shift, rawSystemFlags: [], now: 2.040))
    }

    func testOverlappingShortcutsShareModifierRefCount() {
        var tracker = SyntheticModifierTracker(pendingClearWindow: 0.08)

        // Hold K5 (⌘Z)
        let cmdDown = tracker.press(.command, rawSystemFlags: [], now: 3.000)
        XCTAssertEqual(cmdDown?.flags, [.maskCommand])

        // Also press K6 (⇧⌘Z)
        let shiftDown = tracker.press(.shift, rawSystemFlags: [.maskCommand], now: 3.010)
        XCTAssertEqual(shiftDown?.flags, [.maskCommand, .maskShift])
        XCTAssertNil(tracker.press(.command, rawSystemFlags: [.maskCommand, .maskShift], now: 3.010))

        // Release K6: Cmd refcount drops 2 -> 1 (stays down), Shift clears to [.maskCommand].
        XCTAssertNil(tracker.release(.command, rawSystemFlags: [.maskCommand, .maskShift], now: 3.030))
        let shiftUp = tracker.release(.shift, rawSystemFlags: [.maskCommand, .maskShift], now: 3.030)
        XCTAssertEqual(shiftUp, ModifierFlagsTransition(modifier: .shift, keyDown: false, flags: [.maskCommand]))

        // Release K5: Cmd refcount drops 1 -> 0 and clears to [].
        let cmdUp = tracker.release(.command, rawSystemFlags: [.maskCommand], now: 3.060)
        XCTAssertEqual(cmdUp, ModifierFlagsTransition(modifier: .command, keyDown: false, flags: []))
    }

    func testReleaseAllSweepsRemainingSyntheticModifiersCleanly() {
        var tracker = SyntheticModifierTracker(pendingClearWindow: 0.08)

        _ = tracker.press(.shift, rawSystemFlags: [.maskControl], now: 5.000)
        _ = tracker.press(.command, rawSystemFlags: [.maskControl, .maskShift], now: 5.000)

        let transitions = tracker.releaseAll(
            rawSystemFlags: [.maskControl, .maskShift, .maskCommand],
            now: 5.050
        )
        XCTAssertEqual(transitions, [
            ModifierFlagsTransition(modifier: .command, keyDown: false, flags: [.maskControl, .maskShift]),
            ModifierFlagsTransition(modifier: .shift, keyDown: false, flags: [.maskControl])
        ])
        XCTAssertFalse(tracker.hasHeldModifiers)
        XCTAssertEqual(
            tracker.activeEventFlags(rawSystemFlags: [.maskControl, .maskShift, .maskCommand], now: 5.055),
            [.maskControl]
        )
    }
}

final class DecoMWProtocolTests: XCTestCase {
    func testDeviceSpecMatchesDecoMWUSBAndBluetoothByTransport() {
        let usbSpec = DeviceSpec.match(
            vendorID: 0x28BD,
            productID: 0x0936,
            usagePage: 0xFF0A,
            usage: 0x01,
            transportString: "USB"
        )
        XCTAssertEqual(usbSpec, .decoMW)

        let bleSpec = DeviceSpec.match(
            vendorID: 0x28BD,
            productID: 0x0936,
            usagePage: 0x0001,
            usage: 0x02,
            transportString: "Bluetooth Low Energy"
        )
        XCTAssertEqual(bleSpec, .decoMWBluetooth)

        // USB mouse collection (Page 0x01 / Usage 0x02, Transport="USB") must NOT match the BLE spec.
        let usbMouseMismatch = DeviceSpec.match(
            vendorID: 0x28BD,
            productID: 0x0936,
            usagePage: 0x0001,
            usage: 0x02,
            transportString: "USB"
        )
        XCTAssertNil(usbMouseMismatch)

        // USB vendor mode should take precedence over Bluetooth HOGP when both are present.
        XCTAssertGreaterThan(DeviceSpec.decoMW.connectionPriority, DeviceSpec.decoMWBluetooth.connectionPriority)
    }

    func testDecoMWUSBMasksPressureOffsetBits() {
        // 14-byte Deco MW USB report with pressure offset bit 13 set (0x2000 | 4096 = 0x3000).
        let raw: [UInt8] = [
            0x02, 0xA1,
            0xC0, 0x9E, // X = 40640 (0x9EC0)
            0x38, 0x63, // Y = 25400 (0x6338)
            0x00, 0x30, // Raw word 0x3000 -> masked & 0x1FFF = 0x1000 (4096)
            0xE2, 0x1E, // Tilt (-30, +30)
            0x00, 0x00, // Overflow bytes
            0x00, 0x00
        ]

        guard case .pen(let pen) = HIDReportParser.parse(raw, spec: .decoMW) else {
            return XCTFail("Expected pen packet for Deco MW USB")
        }
        XCTAssertEqual(pen.rawX, 40640)
        XCTAssertEqual(pen.rawY, 25400)
        XCTAssertEqual(pen.rawPressure, 4096)
        XCTAssertEqual(pen.tiltX, -30)
        XCTAssertEqual(pen.tiltY, 30)
        XCTAssertTrue(pen.tipSwitch)
    }

    func testDecoMWBluetoothReport07PenAndOutOfRange() {
        // Real captured BLE HOGP Report ID 0x07 hover packet (status 0xA0).
        let hoverRaw: [UInt8] = [
            0x07, 0xA0,
            0x50, 0x57, // X = 22352 (0x5750)
            0x92, 0x36, // Y = 13970 (0x3692)
            0x00, 0x00,
            0xE2, 0x2D  // Tilt (-30, +45)
        ]
        guard case .pen(let hover) = HIDReportParser.parse(hoverRaw, spec: .decoMWBluetooth) else {
            return XCTFail("Expected hover pen packet for Deco MW BLE Report 0x07")
        }
        XCTAssertEqual(hover.rawX, 22352)
        XCTAssertEqual(hover.rawY, 13970)
        XCTAssertEqual(hover.rawPressure, 0)
        XCTAssertEqual(hover.tiltX, -30)
        XCTAssertEqual(hover.tiltY, 45)
        XCTAssertFalse(hover.tipSwitch)
        XCTAssertFalse(hover.button1)
        XCTAssertFalse(hover.button2)
        XCTAssertTrue(hover.inRange)

        // Physical lower barrel button (B1) sends status 0xA4 (bit 2 = 0x04, Usage 0x45 Eraser).
        for status: UInt8 in [0xA4, 0xA8, 0x24] {
            let b1Raw: [UInt8] = [0x07, status, 0x00, 0x10, 0x00, 0x10, 0x00, 0x00, 0x00, 0x00]
            guard case .pen(let b1Pen) = HIDReportParser.parse(b1Raw, spec: .decoMWBluetooth) else {
                return XCTFail("Expected pen packet for B1 status 0x\(String(status, radix: 16))")
            }
            XCTAssertTrue(b1Pen.button1, "Expected B1 for status 0x\(String(status, radix: 16))")
            XCTAssertFalse(b1Pen.button2, "Expected !B2 for status 0x\(String(status, radix: 16))")
        }

        // Physical upper barrel button (B2) sends status 0xA2 (bit 1 = 0x02, Usage 0x44 Barrel Switch).
        for status: UInt8 in [0xA2, 0x22] {
            let b2Raw: [UInt8] = [0x07, status, 0x00, 0x10, 0x00, 0x10, 0x00, 0x00, 0x00, 0x00]
            guard case .pen(let b2Pen) = HIDReportParser.parse(b2Raw, spec: .decoMWBluetooth) else {
                return XCTFail("Expected pen packet for B2 status 0x\(String(status, radix: 16))")
            }
            XCTAssertFalse(b2Pen.button1, "Expected !B1 for status 0x\(String(status, radix: 16))")
            XCTAssertTrue(b2Pen.button2, "Expected B2 for status 0x\(String(status, radix: 16))")
        }

        // Tip + B2 + max pressure (0xA3 = 0xA0 | 0x01 | 0x02).
        let tipB2Raw: [UInt8] = [0x07, 0xA3, 0x50, 0x57, 0x92, 0x36, 0xFF, 0x1F, 0x00, 0x00]
        guard case .pen(let tipB2) = HIDReportParser.parse(tipB2Raw, spec: .decoMWBluetooth) else {
            return XCTFail("Expected pen packet for Tip + B2")
        }
        XCTAssertTrue(tipB2.tipSwitch)
        XCTAssertFalse(tipB2.button1)
        XCTAssertTrue(tipB2.button2)
        XCTAssertEqual(tipB2.rawPressure, 8191)

        // Tip + B1 (0xA5 = 0xA0 | 0x01 | 0x04).
        let tipB1Raw: [UInt8] = [0x07, 0xA5, 0x50, 0x57, 0x92, 0x36, 0x40, 0x04, 0x00, 0x00]
        guard case .pen(let tipB1) = HIDReportParser.parse(tipB1Raw, spec: .decoMWBluetooth) else {
            return XCTFail("Expected pen packet for Tip + B1")
        }
        XCTAssertTrue(tipB1.tipSwitch)
        XCTAssertTrue(tipB1.button1)
        XCTAssertFalse(tipB1.button2)

        // Out-of-range packets: captured 0xC0 as well as 0x00.
        let oorCaptured: [UInt8] = [0x07, 0xC0, 0x3D, 0x2C, 0xEB, 0x22, 0x00, 0x00, 0x00, 0x00]
        XCTAssertEqual(HIDReportParser.parse(oorCaptured, spec: .decoMWBluetooth), .outOfRange)
        let oorZero: [UInt8] = [0x07, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]
        XCTAssertEqual(HIDReportParser.parse(oorZero, spec: .decoMWBluetooth), .outOfRange)

        // Stripped 9-byte payload normalization for Report ID 0x07.
        let stripped = Array(tipB2Raw.dropFirst())
        let normalized = stripped.withUnsafeBufferPointer {
            HIDReportParser.normalizeReport(reportID: 0x07, bytes: $0, expectedLength: 10, protocolKind: .standardHIDDigitizer)
        }
        XCTAssertEqual(normalized, tipB2Raw)
    }

    func testDecoMWBluetoothReport06ExpressKeysAndReport09Fallback() {
        // Empirically captured Deco MW BLE Express Keys K1..K8 (Report ID 0x06).
        let capturedExpressKeys: [(keyIndex: Int, report: [UInt8])] = [
            (0, [0x06, 0x00, 0x05, 0x00, 0x00, 0x00, 0x00, 0x00]), // K1: B
            (1, [0x06, 0x00, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00]), // K2: E
            (2, [0x06, 0x04, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]), // K3: Left Alt / Option
            (3, [0x06, 0x00, 0x2C, 0x00, 0x00, 0x00, 0x00, 0x00]), // K4: Space
            (4, [0x06, 0x01, 0x16, 0x00, 0x00, 0x00, 0x00, 0x00]), // K5: Ctrl+S
            (5, [0x06, 0x01, 0x1D, 0x00, 0x00, 0x00, 0x00, 0x00]), // K6: Ctrl+Z
            (6, [0x06, 0x01, 0x57, 0x00, 0x00, 0x00, 0x00, 0x00]), // K7: Ctrl+Keypad+
            (7, [0x06, 0x01, 0x56, 0x00, 0x00, 0x00, 0x00, 0x00]), // K8: Ctrl+Keypad-
        ]

        for entry in capturedExpressKeys {
            guard case .aux(let aux) = HIDReportParser.parse(entry.report, spec: .decoMWBluetooth) else {
                return XCTFail("Expected .aux packet for BLE Express Key K\(entry.keyIndex + 1)")
            }
            XCTAssertEqual(aux.buttonMask, UInt32(1) << entry.keyIndex)
            XCTAssertEqual(aux.pressedIndices(), [entry.keyIndex])
            XCTAssertEqual(HIDReportParser.describe(.aux(aux)), "AUX K\(entry.keyIndex + 1)")
        }

        // All-zero release report decodes to .aux(buttonMask: 0).
        let releaseRaw: [UInt8] = [0x06, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]
        guard case .aux(let relAux) = HIDReportParser.parse(releaseRaw, spec: .decoMWBluetooth) else {
            return XCTFail("Expected .aux release for zeroed Report ID 0x06")
        }
        XCTAssertEqual(relAux.buttonMask, 0)
        XCTAssertEqual(HIDReportParser.describe(.aux(relAux)), "AUX release")

        // Unmapped Report ID 0x06 combo (⇧⌘Z) still falls back to .hidKeyboard.
        let kbRaw: [UInt8] = [0x06, 0x0A, 0x1D, 0x00, 0x00, 0x00, 0x00, 0x00]
        guard case .hidKeyboard(let kb) = HIDReportParser.parse(kbRaw, spec: .decoMWBluetooth) else {
            return XCTFail("Expected hidKeyboard fallback for unmapped BLE Report 0x06")
        }
        XCTAssertFalse(kb.isEmpty)
        XCTAssertEqual(kb.toKeyShortcut(), KeyShortcut(keyCode: VirtualKeyCode.z, modifiers: [.shift, .command]))

        // Stripped 7-byte payload normalization for Report ID 0x06.
        let strippedKB = Array(kbRaw.dropFirst())
        let normalizedKB = strippedKB.withUnsafeBufferPointer {
            HIDReportParser.normalizeReport(reportID: 0x06, bytes: $0, expectedLength: 10, protocolKind: .standardHIDDigitizer)
        }
        XCTAssertEqual(normalizedKB, kbRaw)

        // Report ID 0x09 pointer fallback scaling max values (32767, 32767, 2047) -> (22352, 13970, 8191).
        let ptrRaw: [UInt8] = [0x09, 0x01, 0xFF, 0x7F, 0xFF, 0x7F, 0xFF, 0x07]
        guard case .pen(let ptr) = HIDReportParser.parse(ptrRaw, spec: .decoMWBluetooth) else {
            return XCTFail("Expected pen packet for BLE Report 0x09 fallback")
        }
        XCTAssertEqual(ptr.rawX, 22352)
        XCTAssertEqual(ptr.rawY, 13970)
        XCTAssertEqual(ptr.rawPressure, 8191)
        XCTAssertTrue(ptr.tipSwitch)
    }

    func testDiagnosticLogFormatterFiltersHoverAndWritesMetadata() {
        let entries = [
            RawPacketLogEntry(id: 1, timestamp: 10.100, reportID: 0x07, bytes: [0x07, 0xA0, 0x01, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00], summary: "PEN x=1 y=1 p=0 tilt=(0,0) [HOVER]"),
            RawPacketLogEntry(id: 2, timestamp: 10.200, reportID: 0x07, bytes: [0x07, 0xA4, 0x01, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00], summary: "PEN x=1 y=1 p=0 tilt=(0,0) [B1]"),
            RawPacketLogEntry(id: 3, timestamp: 10.300, reportID: 0x06, bytes: [0x06, 0x00, 0x05, 0x00, 0x00, 0x00, 0x00, 0x00], summary: "AUX K1")
        ]

        XCTAssertTrue(entries[0].isHoverPacket)
        XCTAssertFalse(entries[1].isHoverPacket)
        XCTAssertFalse(entries[2].isHoverPacket)

        let filtered = DiagnosticLogFormatter.filter(entries, hideHover: true)
        XCTAssertEqual(filtered.map(\.id), [2, 3])

        let meta = DiagnosticLogMetadata(
            generatedAt: Date(timeIntervalSince1970: 1_700_000_000),
            appVersion: "1.3.1",
            buildNumber: "6",
            osVersion: "macOS 15.0",
            deviceSummary: "XP-Pen Deco MW (Bluetooth)",
            batterySummary: "85% (Bluetooth GATT)",
            accessibilityGranted: true,
            inputMonitoringGranted: true,
            profileSummary: "Default [K1=F8]"
        )
        let logText = DiagnosticLogFormatter.format(entries: entries, hideHover: true, metadata: meta)
        XCTAssertTrue(logText.contains("DecoMiniDriver HID Diagnostic Log"))
        XCTAssertTrue(logText.contains("App Version: 1.3.1 (build 6)"))
        XCTAssertTrue(logText.contains("Battery: 85% (Bluetooth GATT)"))
        XCTAssertTrue(logText.contains("Packets: 2 exported (3 buffered, hideHover=true)"))
        XCTAssertFalse(logText.contains("[HOVER]"))
        XCTAssertTrue(logText.contains("#2 [10.200] 07 A4 01 00 01 00 00 00 00 00 | PEN x=1 y=1 p=0 tilt=(0,0) [B1]"))
        XCTAssertTrue(logText.contains("#3 [10.300] 06 00 05 00 00 00 00 00 | AUX K1"))
    }

    func testVendorBatteryReportAndBluetoothGATTBatteryParsing() {
        // Real captured XP-Pen Deco LW/MW battery heartbeat: 02 F2 01 64 01 ... (100%, charging)
        let chargingPacket: [UInt8] = [0x02, 0xF2, 0x01, 0x64, 0x01, 0x00, 0x00, 0x08, 0x01, 0x40, 0x00, 0x00]
        guard case .battery(let charging) = HIDReportParser.parse(chargingPacket, spec: .decoMW) else {
            return XCTFail("Expected battery packet for 02 F2 01 64 01")
        }
        XCTAssertEqual(charging.percentage, 100)
        XCTAssertTrue(charging.isCharging)
        XCTAssertEqual(HIDReportParser.describe(.battery(charging)), "BATTERY 100% (charging)")

        // Discharging at 18% (0x12).
        let lowPacket: [UInt8] = [0x02, 0xF2, 0x01, 0x12, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]
        guard case .battery(let low) = HIDReportParser.parse(lowPacket, spec: .decoMW) else {
            return XCTFail("Expected discharging battery packet")
        }
        XCTAssertEqual(low.percentage, 18)
        XCTAssertFalse(low.isCharging)
        XCTAssertEqual(HIDReportParser.describe(.battery(low)), "BATTERY 18%")

        // Pure 0xF2 idle heartbeat (sub-byte != 0x01) remains .idle.
        let idlePacket: [UInt8] = [0x02, 0xF2, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]
        XCTAssertEqual(HIDReportParser.parse(idlePacket, spec: .decoMW), .idle(status: 0xF2))

        // CoreBluetooth GATT 0x2A19 1-byte battery level parsing.
        XCTAssertEqual(BluetoothBatteryReader.parseBatteryLevelData(Data([0])), 0)
        XCTAssertEqual(BluetoothBatteryReader.parseBatteryLevelData(Data([73])), 73)
        XCTAssertEqual(BluetoothBatteryReader.parseBatteryLevelData(Data([100])), 100)
        XCTAssertNil(BluetoothBatteryReader.parseBatteryLevelData(Data([101])))
        XCTAssertNil(BluetoothBatteryReader.parseBatteryLevelData(Data()))

        // Empirically captured XP-Pen Deco MW BLE vendor GATT FFE0/0003 battery notification.
        let bleVendorDischarging = Data([0x02, 0xF2, 0x01, 0x63, 0x00, 0x00, 0x00, 0x08, 0x01, 0x40])
        let parsedDischarging = BluetoothBatteryReader.parseVendorBatteryData(bleVendorDischarging)
        XCTAssertEqual(parsedDischarging?.percentage, 99)
        XCTAssertEqual(parsedDischarging?.isCharging, false)

        let bleVendorCharging = Data([0x02, 0xF2, 0x01, 0x54, 0x01, 0x00, 0x00, 0x08, 0x01, 0x40])
        let parsedCharging = BluetoothBatteryReader.parseVendorBatteryData(bleVendorCharging)
        XCTAssertEqual(parsedCharging?.percentage, 84)
        XCTAssertEqual(parsedCharging?.isCharging, true)

        XCTAssertNil(BluetoothBatteryReader.parseVendorBatteryData(Data([0x02, 0xF2, 0x00, 0x63, 0x00])))
        XCTAssertNil(BluetoothBatteryReader.parseVendorBatteryData(Data([0x02, 0xF2, 0x01, 0x65, 0x00])))
        XCTAssertNil(BluetoothBatteryReader.parseVendorBatteryData(Data([0x02, 0xF2, 0x01])))

        // BatteryStatus UI presentation helpers.
        let lowStatus = BatteryStatus(percentage: 15, isCharging: false, source: .bluetoothGATT)
        XCTAssertTrue(lowStatus.isLow)
        XCTAssertFalse(lowStatus.isCritical)
        XCTAssertEqual(lowStatus.symbolName, "battery.25")
        XCTAssertEqual(lowStatus.displayText, "15%")

        let chargingStatus = BatteryStatus(percentage: 10, isCharging: true, source: .vendorHID)
        XCTAssertFalse(chargingStatus.isLow)
        XCTAssertFalse(chargingStatus.isCritical)
        XCTAssertEqual(chargingStatus.symbolName, "battery.100.bolt")
        XCTAssertEqual(chargingStatus.displayText, "10% (Charging)")
    }
}
