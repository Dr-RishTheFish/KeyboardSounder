import AVFoundation
import Carbon.HIToolbox
@testable import KeyboardSounderCore
import XCTest

final class SoundPackTests: XCTestCase {
    // MARK: - Helpers

    private func makeTempDirectory(prefix: String = "SoundPackTests") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    private func sineSamples(
        frequency: Double,
        sampleRate: Double = 48_000,
        durationSeconds: Double,
        amplitude: Float
    ) -> [Float] {
        let count = Int((sampleRate * durationSeconds).rounded())
        return (0..<count).map { i in
            let phase = 2.0 * Double.pi * frequency * Double(i) / sampleRate
            return amplitude * Float(sin(phase))
        }
    }

    private func writeWAV(
        channels: [[Float]],
        sampleRate: Double,
        to url: URL
    ) throws {
        precondition(!channels.isEmpty)
        let channelCount = channels.count
        let frameCount = channels[0].count
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: channelCount,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        let file = try AVAudioFile(
            forWriting: url,
            settings: settings,
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        )
        guard let buffer = AVAudioPCMBuffer(
            pcmFormat: file.processingFormat,
            frameCapacity: AVAudioFrameCount(frameCount)
        ), let floatData = buffer.floatChannelData else {
            XCTFail("Failed to allocate AVAudioPCMBuffer")
            return
        }
        buffer.frameLength = AVAudioFrameCount(frameCount)
        for ch in 0..<channelCount {
            for i in 0..<frameCount {
                floatData[ch][i] = channels[ch][i]
            }
        }
        try file.write(from: buffer)
    }

    private func createSyntheticBundle(at bundleURL: URL) throws -> Bundle {
        let contentsDir = bundleURL.appendingPathComponent("Contents", isDirectory: true)
        let resourcesDir = contentsDir.appendingPathComponent("Resources", isDirectory: true)
        try FileManager.default.createDirectory(at: resourcesDir, withIntermediateDirectories: true)

        let plist: [String: Any] = [
            "CFBundleIdentifier": "com.keyboardsounder.testbundle",
            "CFBundleName": "TestPacks",
            "CFBundlePackageType": "BNDL",
            "CFBundleShortVersionString": "1.0"
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try plistData.write(to: contentsDir.appendingPathComponent("Info.plist"))

        guard let bundle = Bundle(url: bundleURL) else {
            throw SoundPackError.invalidPackPath(bundleURL.path)
        }
        return bundle
    }

    private func writeJSON<T: Encodable>(_ value: T, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(value)
        try data.write(to: url)
    }

    private func rms(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        let sumSq = samples.reduce(Float(0)) { $0 + $1 * $1 }
        return sqrt(sumSq / Float(samples.count))
    }

    private func peak(_ samples: [Float]) -> Float {
        samples.reduce(Float(0)) { max($0, abs($1)) }
    }

    // MARK: - AudioDecoder Tests

    func testAudioDecoderResamplesAndDownmixesTo48kHzMono() throws {
        let tempDir = try makeTempDirectory()

        // 48 kHz mono passthrough
        let monoURL = tempDir.appendingPathComponent("mono48.wav")
        let monoInput = sineSamples(frequency: 440, sampleRate: 48_000, durationSeconds: 0.1, amplitude: 0.5)
        try writeWAV(channels: [monoInput], sampleRate: 48_000, to: monoURL)

        let decodedMono = try AudioDecoder.decode(url: monoURL)
        XCTAssertEqual(decodedMono.sampleRate, 48_000, accuracy: 0.1)
        XCTAssertEqual(decodedMono.frameCount, 4_800)
        XCTAssertGreaterThan(rms(decodedMono.samples), 0.25)

        // 44.1 kHz stereo -> 48 kHz mono via AVAudioConverter
        let stereoURL = tempDir.appendingPathComponent("stereo441.wav")
        let left = sineSamples(frequency: 523.25, sampleRate: 44_100, durationSeconds: 0.1, amplitude: 0.6)
        let right = sineSamples(frequency: 523.25, sampleRate: 44_100, durationSeconds: 0.1, amplitude: 0.4)
        try writeWAV(channels: [left, right], sampleRate: 44_100, to: stereoURL)

        let decodedStereo = try AudioDecoder.decode(url: stereoURL)
        XCTAssertEqual(decodedStereo.sampleRate, 48_000, accuracy: 0.1)
        XCTAssertTrue((4_700...4_900).contains(decodedStereo.frameCount), "Unexpected frameCount \(decodedStereo.frameCount)")
        XCTAssertTrue(decodedStereo.samples.allSatisfy(\.isFinite))
        XCTAssertGreaterThan(rms(decodedStereo.samples), 0.2)
        XCTAssertLessThanOrEqual(peak(decodedStereo.samples), 1.0)

        // Unsupported format error
        let txtURL = tempDir.appendingPathComponent("notes.txt")
        try Data("not audio".utf8).write(to: txtURL)
        XCTAssertThrowsError(try AudioDecoder.decode(url: txtURL)) { error in
            XCTAssertEqual(error as? SoundPackError, .unsupportedAudioFormat("txt"))
        }
    }

    // MARK: - Native Bundle Pack Loading Tests

    func testNativeBundleKeyboardAndMousePackLoading() async throws {
        let tempDir = try makeTempDirectory()
        let customDir = tempDir.appendingPathComponent("CustomPacks", isDirectory: true)
        let bundleDir = tempDir.appendingPathComponent("TestPacks.bundle", isDirectory: true)

        let kbDir = bundleDir.appendingPathComponent("Contents/Resources/SoundPacks/Keyboard/test_tactile", isDirectory: true)
        let mouseDir = bundleDir.appendingPathComponent("Contents/Resources/SoundPacks/Mouse/test_mouse", isDirectory: true)
        try FileManager.default.createDirectory(at: kbDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: mouseDir, withIntermediateDirectories: true)

        try writeWAV(channels: [sineSamples(frequency: 300, durationSeconds: 0.04, amplitude: 0.4)], sampleRate: 48_000, to: kbDir.appendingPathComponent("alpha_down.wav"))
        try writeWAV(channels: [sineSamples(frequency: 420, durationSeconds: 0.03, amplitude: 0.3)], sampleRate: 48_000, to: kbDir.appendingPathComponent("alpha_up.wav"))
        try writeWAV(channels: [sineSamples(frequency: 180, durationSeconds: 0.05, amplitude: 0.6)], sampleRate: 48_000, to: kbDir.appendingPathComponent("space_down.wav"))
        try writeWAV(channels: [sineSamples(frequency: 240, durationSeconds: 0.05, amplitude: 0.55)], sampleRate: 48_000, to: kbDir.appendingPathComponent("enter_override.wav"))

        let kbManifest = KeyboardPackManifest(
            id: "test_tactile",
            name: "Test Tactile",
            subtitle: "Crisp • Test",
            accentHex: "#9B6BFF",
            kind: .keyboard,
            categories: [
                "alpha": StrokeSoundFiles(down: ["alpha_down.wav"], up: ["alpha_up.wav"]),
                "space": StrokeSoundFiles(down: ["space_down.wav"], up: ["alpha_up.wav"]),
                "enter": StrokeSoundFiles(down: ["alpha_down.wav"], up: ["alpha_up.wav"]),
                "backspace": StrokeSoundFiles(down: ["alpha_down.wav"], up: ["alpha_up.wav"]),
                "modifier": StrokeSoundFiles(down: ["alpha_down.wav"], up: ["alpha_up.wav"]),
                "capslock": StrokeSoundFiles(down: ["alpha_down.wav"], up: ["alpha_up.wav"])
            ],
            keyOverrides: [
                String(kVK_Return): StrokeSoundFiles(down: ["enter_override.wav"], up: [])
            ]
        )
        try writeJSON(kbManifest, to: kbDir.appendingPathComponent("pack.json"))

        try writeWAV(channels: [sineSamples(frequency: 900, durationSeconds: 0.02, amplitude: 0.5)], sampleRate: 48_000, to: mouseDir.appendingPathComponent("left_down.wav"))
        try writeWAV(channels: [sineSamples(frequency: 1100, durationSeconds: 0.02, amplitude: 0.35)], sampleRate: 48_000, to: mouseDir.appendingPathComponent("left_up.wav"))

        let mouseManifest = MousePackManifest(
            id: "test_mouse",
            name: "Test Click",
            subtitle: "Snappy",
            kind: .mouse,
            buttons: [
                "left": StrokeSoundFiles(down: ["left_down.wav"], up: ["left_up.wav"]),
                "right": StrokeSoundFiles(down: ["left_down.wav"], up: ["left_up.wav"]),
                "other": StrokeSoundFiles(down: ["left_down.wav"], up: ["left_up.wav"])
            ]
        )
        try writeJSON(mouseManifest, to: mouseDir.appendingPathComponent("pack.json"))

        let bundle = try createSyntheticBundle(at: bundleDir)
        let manager = SoundPackManager(bundle: bundle, customPacksDirectory: customDir)

        let kbPacks = await manager.availableKeyboardPacks()
        XCTAssertEqual(kbPacks.count, 1)
        XCTAssertEqual(kbPacks.first?.id, "test_tactile")
        XCTAssertEqual(kbPacks.first?.isBuiltIn, true)

        let mousePacks = await manager.availableMousePacks()
        XCTAssertEqual(mousePacks.count, 1)
        XCTAssertEqual(mousePacks.first?.id, "test_mouse")
        XCTAssertEqual(mousePacks.first?.isBuiltIn, true)

        let kbPayload = try await manager.loadKeyboardPack(id: "test_tactile")
        XCTAssertEqual(kbPayload.totalSampleCount, 4) // Deduplicated shared files
        XCTAssertEqual(
            kbPayload.sampleIndices(forKeyCode: UInt16(kVK_Return), category: .enter, phase: .down).count,
            1
        )
        let overrideIdx = kbPayload.sampleIndices(forKeyCode: UInt16(kVK_Return), category: .enter, phase: .down)[0]
        let enterCatIdx = kbPayload.sampleIndices(for: .enter, phase: .down)[0]
        XCTAssertNotEqual(overrideIdx, enterCatIdx)

        let mousePayload = try await manager.loadMousePack(id: "test_mouse")
        XCTAssertEqual(mousePayload.totalSampleCount, 2)
        XCTAssertFalse(mousePayload.mouseSampleIndices(for: .left, phase: .down).isEmpty)
        XCTAssertFalse(mousePayload.mouseSampleIndices(for: .right, phase: .up).isEmpty)

        // Built-in packs cannot be deleted
        do {
            try await manager.deleteCustomKeyboardPack(id: "test_tactile")
            XCTFail("Expected cannotDeleteBuiltInPack error")
        } catch let error as SoundPackError {
            XCTAssertEqual(error, .cannotDeleteBuiltInPack("test_tactile"))
        }
    }

    // MARK: - Mechvibes "single" Sprite Import Tests

    func testMechvibesSingleSpriteImportAndSlicing() async throws {
        let tempDir = try makeTempDirectory()
        let emptyBundleDir = tempDir.appendingPathComponent("Empty.bundle", isDirectory: true)
        let bundle = try createSyntheticBundle(at: emptyBundleDir)
        let customDir = tempDir.appendingPathComponent("CustomPacks", isDirectory: true)
        let mechSourceDir = tempDir.appendingPathComponent("MechSingle", isDirectory: true)
        try FileManager.default.createDirectory(at: mechSourceDir, withIntermediateDirectories: true)

        // Construct a 500 ms (24,000 samples @ 48 kHz) deterministic sprite WAV
        var sprite = [Float](repeating: 0, count: 24_000)
        func writeBurst(into buffer: inout [Float], startMs: Int, durationMs: Int, freq: Double, amp: Float) {
            let start = startMs * 48
            let count = durationMs * 48
            for i in 0..<count where start + i < buffer.count {
                buffer[start + i] = amp * Float(sin(2.0 * Double.pi * freq * Double(i) / 48_000.0))
            }
        }
        writeBurst(into: &sprite, startMs: 0, durationMs: 60, freq: 500, amp: 0.70)    // A (30)
        writeBurst(into: &sprite, startMs: 120, durationMs: 80, freq: 220, amp: 0.45)  // Space (57)
        writeBurst(into: &sprite, startMs: 250, durationMs: 50, freq: 340, amp: 0.55)  // Enter (28)
        writeBurst(into: &sprite, startMs: 340, durationMs: 45, freq: 410, amp: 0.35)  // Backspace (14)
        writeBurst(into: &sprite, startMs: 420, durationMs: 50, freq: 620, amp: 0.25)  // LShift (42)

        try writeWAV(channels: [sprite], sampleRate: 48_000, to: mechSourceDir.appendingPathComponent("sprite.wav"))

        let configJSON = """
        {
          "id": "Sprite Pack Demo",
          "name": "Sprite Pack Demo",
          "key_define_type": "single",
          "sound": "sprite.wav",
          "defines": {
            "30": [0, 60],
            "31": [0, 60],
            "57": [120, 80],
            "28": [250, 50],
            "14": [340, 45],
            "42": [420, 50],
            "3639": null
          }
        }
        """
        try Data(configJSON.utf8).write(to: mechSourceDir.appendingPathComponent("config.json"))

        let manager = SoundPackManager(bundle: bundle, customPacksDirectory: customDir)
        let summary = try await manager.importKeyboardPack(from: mechSourceDir)

        XCTAssertEqual(summary.id, "sprite_pack_demo")
        XCTAssertEqual(summary.name, "Sprite Pack Demo")
        XCTAssertFalse(summary.isBuiltIn)

        let packDir = customDir.appendingPathComponent(summary.id, isDirectory: true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: packDir.appendingPathComponent("pack.json").path))

        let payload = try await manager.loadKeyboardPack(id: summary.id)
        // 5 unique slices (key 30 and 31 share [0, 60] and should be deduplicated)
        XCTAssertEqual(payload.totalSampleCount, 5)

        let aIndices = payload.sampleIndices(forKeyCode: UInt16(kVK_ANSI_A), category: .alpha, phase: .down)
        let sIndices = payload.sampleIndices(forKeyCode: UInt16(kVK_ANSI_S), category: .alpha, phase: .down)
        XCTAssertEqual(aIndices.count, 1)
        XCTAssertEqual(aIndices, sIndices)

        if let aSample = payload.sample(at: aIndices[0]) {
            XCTAssertEqual(aSample.sampleRate, 48_000, accuracy: 0.1)
            XCTAssertEqual(aSample.frameCount, 60 * 48)
            XCTAssertGreaterThan(peak(aSample.samples), 0.6)
        } else {
            XCTFail("Missing decoded A key slice")
        }

        let spaceIndices = payload.sampleIndices(forKeyCode: UInt16(kVK_Space), category: .space, phase: .down)
        XCTAssertEqual(spaceIndices.count, 1)
        if let spaceSample = payload.sample(at: spaceIndices[0]) {
            XCTAssertEqual(spaceSample.frameCount, 80 * 48)
            XCTAssertLessThan(peak(spaceSample.samples), 0.55)
            XCTAssertGreaterThan(peak(spaceSample.samples), 0.35)
        }

        // All 6 KeyCategory fallback buckets must be populated
        for category in KeyCategory.allCases {
            XCTAssertFalse(
                payload.sampleIndices(for: category, phase: .down).isEmpty,
                "Expected non-empty category bucket for \(category.rawValue)"
            )
        }
    }

    // MARK: - Mechvibes "multi" Import & Delete Tests

    func testMechvibesMultiImportAndDelete() async throws {
        let tempDir = try makeTempDirectory()
        let bundle = try createSyntheticBundle(at: tempDir.appendingPathComponent("Empty.bundle", isDirectory: true))
        let customDir = tempDir.appendingPathComponent("CustomPacks", isDirectory: true)
        let mechMultiDir = tempDir.appendingPathComponent("MechMulti", isDirectory: true)
        try FileManager.default.createDirectory(at: mechMultiDir, withIntermediateDirectories: true)

        try writeWAV(channels: [sineSamples(frequency: 440, durationSeconds: 0.04, amplitude: 0.5)], sampleRate: 48_000, to: mechMultiDir.appendingPathComponent("a.wav"))
        // Include a 44.1 kHz stereo file to ensure multi-sample-rate files import cleanly
        let space441 = sineSamples(frequency: 190, sampleRate: 44_100, durationSeconds: 0.05, amplitude: 0.6)
        try writeWAV(channels: [space441, space441], sampleRate: 44_100, to: mechMultiDir.appendingPathComponent("space.wav"))
        try writeWAV(channels: [sineSamples(frequency: 280, durationSeconds: 0.04, amplitude: 0.55)], sampleRate: 48_000, to: mechMultiDir.appendingPathComponent("enter.wav"))
        try writeWAV(channels: [sineSamples(frequency: 360, durationSeconds: 0.04, amplitude: 0.45)], sampleRate: 48_000, to: mechMultiDir.appendingPathComponent("backspace.wav"))
        try writeWAV(channels: [sineSamples(frequency: 520, durationSeconds: 0.03, amplitude: 0.35)], sampleRate: 48_000, to: mechMultiDir.appendingPathComponent("shift.wav"))
        try writeWAV(channels: [sineSamples(frequency: 600, durationSeconds: 0.03, amplitude: 0.40)], sampleRate: 48_000, to: mechMultiDir.appendingPathComponent("caps.wav"))
        try writeWAV(channels: [sineSamples(frequency: 700, durationSeconds: 0.03, amplitude: 0.30)], sampleRate: 48_000, to: mechMultiDir.appendingPathComponent("arrow.wav"))

        let configJSON = """
        {
          "id": "custom-multi-mx",
          "name": "Custom Multi MX",
          "key_define_type": "multi",
          "defines": {
            "30": "a.wav",
            "57": "space.wav",
            "28": "enter.wav",
            "14": "backspace.wav",
            "42": "shift.wav",
            "58": "caps.wav",
            "57416": "arrow.wav",
            "60999": null
          }
        }
        """
        try Data(configJSON.utf8).write(to: mechMultiDir.appendingPathComponent("config.json"))

        let manager = SoundPackManager(bundle: bundle, customPacksDirectory: customDir)
        let summary = try await manager.importKeyboardPack(from: mechMultiDir)
        XCTAssertEqual(summary.id, "custom-multi-mx")

        let listed = await manager.availableKeyboardPacks()
        XCTAssertEqual(listed.map(\.id), ["custom-multi-mx"])

        let payload = try await manager.loadKeyboardPack(id: "custom-multi-mx")
        XCTAssertEqual(payload.totalSampleCount, 7)
        XCTAssertFalse(payload.keyOverrideIndices[UInt16(kVK_ANSI_A)]?[.down]?.isEmpty ?? true)
        XCTAssertFalse(payload.keyOverrideIndices[UInt16(kVK_Space)]?[.down]?.isEmpty ?? true)
        XCTAssertFalse(payload.keyOverrideIndices[UInt16(kVK_Return)]?[.down]?.isEmpty ?? true)
        XCTAssertFalse(payload.keyOverrideIndices[UInt16(kVK_Delete)]?[.down]?.isEmpty ?? true)
        XCTAssertFalse(payload.keyOverrideIndices[UInt16(kVK_Shift)]?[.down]?.isEmpty ?? true)
        XCTAssertFalse(payload.keyOverrideIndices[UInt16(kVK_CapsLock)]?[.down]?.isEmpty ?? true)
        XCTAssertFalse(payload.keyOverrideIndices[UInt16(kVK_UpArrow)]?[.down]?.isEmpty ?? true)

        for category in KeyCategory.allCases {
            XCTAssertFalse(payload.sampleIndices(for: category, phase: .down).isEmpty)
        }

        try await manager.deleteCustomKeyboardPack(id: "custom-multi-mx")
        let remaining = await manager.availableKeyboardPacks()
        XCTAssertTrue(remaining.isEmpty)

        do {
            _ = try await manager.loadKeyboardPack(id: "custom-multi-mx")
            XCTFail("Expected packNotFound after deletion")
        } catch let error as SoundPackError {
            XCTAssertEqual(error, .packNotFound("custom-multi-mx"))
        }
    }

    // MARK: - Native Pack Folder Import Tests

    func testImportNativePackFolderDeduplicatesIDs() async throws {
        let tempDir = try makeTempDirectory()
        let bundle = try createSyntheticBundle(at: tempDir.appendingPathComponent("Empty.bundle", isDirectory: true))
        let customDir = tempDir.appendingPathComponent("CustomPacks", isDirectory: true)
        let nativeSource = tempDir.appendingPathComponent("NativeFolder", isDirectory: true)
        try FileManager.default.createDirectory(at: nativeSource, withIntermediateDirectories: true)

        try writeWAV(channels: [sineSamples(frequency: 330, durationSeconds: 0.03, amplitude: 0.45)], sampleRate: 48_000, to: nativeSource.appendingPathComponent("hit.wav"))
        let manifest = KeyboardPackManifest(
            id: "native_custom",
            name: "Native Custom",
            subtitle: "Imported Native",
            accentHex: "#38BDF8",
            kind: .keyboard,
            categories: [
                "alpha": StrokeSoundFiles(down: ["hit.wav"], up: []),
                "space": StrokeSoundFiles(down: ["hit.wav"], up: []),
                "enter": StrokeSoundFiles(down: ["hit.wav"], up: []),
                "backspace": StrokeSoundFiles(down: ["hit.wav"], up: []),
                "modifier": StrokeSoundFiles(down: ["hit.wav"], up: []),
                "capslock": StrokeSoundFiles(down: ["hit.wav"], up: [])
            ]
        )
        try writeJSON(manifest, to: nativeSource.appendingPathComponent("pack.json"))

        let manager = SoundPackManager(bundle: bundle, customPacksDirectory: customDir)
        let first = try await manager.importKeyboardPack(from: nativeSource)
        let second = try await manager.importKeyboardPack(from: nativeSource.appendingPathComponent("pack.json"))

        XCTAssertEqual(first.id, "native_custom")
        XCTAssertEqual(second.id, "native_custom-2")

        let payload = try await manager.loadKeyboardPack(id: second.id)
        XCTAssertEqual(payload.totalSampleCount, 1)

        // Path traversal guard & customPacksDirectoryURL check
        XCTAssertThrowsError(
            try SoundPackPathValidator.resolveSafeFileURL(relativePath: "../escape.wav", inside: nativeSource)
        ) { error in
            XCTAssertEqual(error as? SoundPackError, .invalidPackPath("../escape.wav"))
        }
        let defaultDirPath = SoundPackManager.customPacksDirectoryURL.path
        XCTAssertTrue(defaultDirPath.hasSuffix("Library/Application Support/KeyboardSounder/Packs"))
    }

    // MARK: - OGG Transcoding via ffmpeg (when installed)

    func testMechvibesOGGImportWhenFFmpegAvailable() async throws {
        let ffmpegPaths = ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"]
        guard let ffmpegPath = ffmpegPaths.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            return
        }

        let tempDir = try makeTempDirectory()
        let bundle = try createSyntheticBundle(at: tempDir.appendingPathComponent("Empty.bundle", isDirectory: true))
        let customDir = tempDir.appendingPathComponent("CustomPacks", isDirectory: true)
        let mechOGGDir = tempDir.appendingPathComponent("MechOGG", isDirectory: true)
        try FileManager.default.createDirectory(at: mechOGGDir, withIntermediateDirectories: true)

        let seedWAV = tempDir.appendingPathComponent("seed.wav")
        try writeWAV(channels: [sineSamples(frequency: 480, durationSeconds: 0.06, amplitude: 0.5)], sampleRate: 48_000, to: seedWAV)

        let oggURL = mechOGGDir.appendingPathComponent("click.ogg")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: ffmpegPath)
        process.arguments = ["-y", "-loglevel", "error", "-i", seedWAV.path, "-c:a", "libopus", oggURL.path]
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: oggURL.path))

        let configJSON = """
        {
          "id": "ogg_pack",
          "name": "OGG Pack",
          "key_define_type": "multi",
          "defines": {
            "30": "click.ogg",
            "57": "click.ogg"
          }
        }
        """
        try Data(configJSON.utf8).write(to: mechOGGDir.appendingPathComponent("config.json"))

        let manager = SoundPackManager(bundle: bundle, customPacksDirectory: customDir)
        let summary = try await manager.importKeyboardPack(from: mechOGGDir)
        let transcodedWAV = customDir.appendingPathComponent(summary.id).appendingPathComponent("click.wav")
        XCTAssertTrue(FileManager.default.fileExists(atPath: transcodedWAV.path))

        let payload = try await manager.loadKeyboardPack(id: summary.id)
        XCTAssertEqual(payload.totalSampleCount, 1)
        XCTAssertGreaterThan(rms(payload.samples[0].samples), 0.1)
    }

    func testV2MultiImportsWholeFilesAndSeparatePressReleaseSlices() async throws {
        let dir = try makeTempDirectory()
        try writeWAV(channels: [Array(repeating: 0.5, count: 4800)], sampleRate: 48000,
                     to: dir.appendingPathComponent("sound.wav"))
        let json = """
        {"name":"Multi","definition_method":"multi","audio_file":"sound.wav","defs":{
          "KeyA":{"timing":[[10,30],[40,90]]},
          "ShiftRight":{"audio_file":"./sound.wav"}
        }}
        """
        let config = dir.appendingPathComponent("config.json")
        try Data(json.utf8).write(to: config)
        let manager = SoundPackManager(customPacksDirectory: dir.appendingPathComponent("installed"))
        let pack = try await manager.importKeyboardPack(from: config)
        let bank = try await manager.loadKeyboardPack(id: pack.id)
        func frames(_ key: Int, _ phase: StrokePhase) -> [Int] {
            bank.sampleIndices(forKeyCode: UInt16(key), category: .alpha, phase: phase)
                .map { bank.samples[$0].frameCount }
        }
        XCTAssertEqual(frames(kVK_ANSI_A, .down), [960])
        XCTAssertEqual(frames(kVK_ANSI_A, .up), [2400])
        XCTAssertEqual(frames(kVK_RightShift, .down), [4800])
        XCTAssertEqual(frames(kVK_RightShift, .up), [])
        XCTAssertEqual(frames(kVK_ANSI_B, .down), [])
    }

    func testImportV2SingleSpriteFromWrappedZip() async throws {
        let dir = try makeTempDirectory()
        let source = dir.appendingPathComponent("Keyboard", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try writeWAV(channels: [Array(repeating: 0.3, count: 4800)], sampleRate: 48000,
                     to: source.appendingPathComponent("keys.wav"))
        let json = """
        {"name":"Keyboard","audio_file":"keys.wav","definition_method":"single",
         "definitions":{"Space":{"timing":[[10,20],[30,60]]}}}
        """
        try Data(json.utf8).write(to: source.appendingPathComponent("config.json"))
        let zip = dir.appendingPathComponent("download.zip")
        let archive = Process()
        archive.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        archive.arguments = ["-c", "-k", "--keepParent", source.path, zip.path]
        try archive.run()
        archive.waitUntilExit()
        XCTAssertEqual(archive.terminationStatus, 0)
        let manager = SoundPackManager(customPacksDirectory: dir.appendingPathComponent("installed"))
        let imported = try await manager.importKeyboardPack(from: zip)
        let bank = try await manager.loadKeyboardPack(id: imported.id)
        let space = try XCTUnwrap(bank.keyOverrideIndices[UInt16(kVK_Space)])
        XCTAssertEqual(space[.down]?.map { bank.samples[$0].frameCount }, [480])
        XCTAssertEqual(space[.up]?.map { bank.samples[$0].frameCount }, [1440])
    }

    func testMouseImportPersistsButtonsAndWheelSeparately() async throws {
        let dir = try makeTempDirectory()
        let library = dir.appendingPathComponent("Packs")
        let config = dir.appendingPathComponent("config.json")
        let json = """
        {"name":"Mouse","audio_file":"click.wav","definitions":{
          "MouseLeft":{"timing":[[0,20],[20,30]]},
          "MouseRight":{"timing":[[30,60]]},
          "MouseMiddle":{"timing":[[0,40]]},
          "Mouse4":{"timing":[[0,50]]},
          "Mouse5":{"timing":[[0,60]]},
          "MouseWheelUp":{"timing":[[0,5]]}
        }}
        """
        try Data(json.utf8).write(to: config)
        try writeWAV(channels: [Array(repeating: 0.4, count: 4800)], sampleRate: 48000,
                     to: dir.appendingPathComponent("click.wav"))
        let manager = SoundPackManager(customPacksDirectory: library)
        let pack = try await manager.importMousePack(from: config)
        let reopened = SoundPackManager(customPacksDirectory: library)
        let profiles = await reopened.availableMousePacks()
        XCTAssertTrue(profiles.contains { $0.id == pack.id && !$0.isBuiltIn })
        let keyboards = await reopened.availableKeyboardPacks()
        XCTAssertFalse(keyboards.contains { $0.id == pack.id })
        let bank = try await reopened.loadMousePack(id: pack.id)
        func frames(_ button: MouseButtonKind, _ phase: StrokePhase = .down) -> [Int] {
            bank.mouseSampleIndices(for: button, phase: phase).map { bank.samples[$0].frameCount }
        }
        XCTAssertEqual(frames(.left, .up), [480])
        XCTAssertEqual(frames(.right), [1440])
        XCTAssertEqual(frames(.right, .up), [])
        XCTAssertEqual(frames(.other), [1920])
        XCTAssertEqual(frames(.button4), [2400])
        XCTAssertEqual(frames(.button5), [2880])
        XCTAssertEqual(frames(.wheelUp), [240])
        XCTAssertEqual(frames(.wheelDown), [])
    }

    // MARK: - Bundled SoundPacks Validation (when present)

    func testBundledSoundPacksWhenPresent() async throws {
        let tempDir = try makeTempDirectory()
        let customDir = tempDir.appendingPathComponent("CustomPacks", isDirectory: true)
        let manager = SoundPackManager(customPacksDirectory: customDir)

        let keyboardPacks = await manager.availableKeyboardPacks()
        let mousePacks = await manager.availableMousePacks()

        if keyboardPacks.isEmpty && mousePacks.isEmpty {
            return
        }

        XCTAssertEqual(keyboardPacks.count, 8, "Expected 8 bundled keyboard sound packs")
        for pack in keyboardPacks {
            XCTAssertTrue(pack.isBuiltIn)
            XCTAssertFalse(pack.name.isEmpty)
            let payload = try await manager.loadKeyboardPack(id: pack.id)
            XCTAssertFalse(payload.isEmpty, "Keyboard pack \(pack.id) has no samples")

            for category in KeyCategory.allCases {
                XCTAssertFalse(
                    payload.sampleIndices(for: category, phase: .down).isEmpty,
                    "Keyboard pack \(pack.id) missing down samples for \(category.rawValue)"
                )
                XCTAssertFalse(
                    payload.sampleIndices(for: category, phase: .up).isEmpty,
                    "Keyboard pack \(pack.id) missing up samples for \(category.rawValue)"
                )
            }

            for sample in payload.samples {
                XCTAssertEqual(sample.sampleRate, 48_000, accuracy: 0.1)
                XCTAssertFalse(sample.isEmpty)
                XCTAssertTrue(sample.samples.allSatisfy(\.isFinite))
                XCTAssertLessThanOrEqual(peak(sample.samples), 0.90)
                XCTAssertGreaterThan(rms(sample.samples), 0.0001)
            }
        }

        XCTAssertEqual(mousePacks.count, 3, "Expected 3 bundled mouse sound packs")
        for mousePack in mousePacks {
            XCTAssertTrue(mousePack.isBuiltIn)
            let payload = try await manager.loadMousePack(id: mousePack.id)
            XCTAssertFalse(payload.isEmpty, "Mouse pack \(mousePack.id) has no samples")

            for button in [MouseButtonKind.left, .right, .other] {
                XCTAssertFalse(
                    payload.mouseSampleIndices(for: button, phase: .down).isEmpty,
                    "Mouse pack \(mousePack.id) missing down samples for \(button.rawValue)"
                )
                XCTAssertFalse(
                    payload.mouseSampleIndices(for: button, phase: .up).isEmpty,
                    "Mouse pack \(mousePack.id) missing up samples for \(button.rawValue)"
                )
            }

            for sample in payload.samples {
                XCTAssertEqual(sample.sampleRate, 48_000, accuracy: 0.1)
                XCTAssertFalse(sample.isEmpty)
                XCTAssertTrue(sample.samples.allSatisfy(\.isFinite))
                XCTAssertLessThanOrEqual(peak(sample.samples), 0.90)
                XCTAssertGreaterThan(rms(sample.samples), 0.0001)
            }
        }
    }
}
