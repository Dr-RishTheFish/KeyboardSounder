import AVFoundation
import Foundation
import os

// MARK: - Manifest Models

/// Distinguishes keyboard switch packs from mouse button click packs.
public enum SoundPackKind: String, Codable, Hashable, Sendable {
    case keyboard
    case mouse
}

/// Relative audio file lists for the down and up phases of a key or button stroke.
public struct StrokeSoundFiles: Codable, Hashable, Sendable {
    public var down: [String]
    public var up: [String]

    public init(down: [String] = [], up: [String] = []) {
        self.down = down
        self.up = up
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.down = try container.decodeIfPresent([String].self, forKey: .down) ?? []
        self.up = try container.decodeIfPresent([String].self, forKey: .up) ?? []
    }

    public var isEmpty: Bool {
        down.isEmpty && up.isEmpty
    }

    private enum CodingKeys: String, CodingKey {
        case down
        case up
    }
}

/// Normalized `pack.json` manifest for a keyboard sound pack.
public struct KeyboardPackManifest: Codable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let subtitle: String
    public let accentHex: String
    public let kind: SoundPackKind
    public let categories: [String: StrokeSoundFiles]
    public let keyOverrides: [String: StrokeSoundFiles]?

    public init(
        id: String,
        name: String,
        subtitle: String = "",
        accentHex: String = "#6366F1",
        kind: SoundPackKind = .keyboard,
        categories: [String: StrokeSoundFiles],
        keyOverrides: [String: StrokeSoundFiles]? = nil
    ) {
        self.id = id
        self.name = name
        self.subtitle = subtitle
        self.accentHex = accentHex
        self.kind = kind
        self.categories = categories
        self.keyOverrides = keyOverrides
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedKind = try container.decodeIfPresent(SoundPackKind.self, forKey: .kind) ?? .keyboard
        guard decodedKind == .keyboard else {
            throw DecodingError.dataCorruptedError(
                forKey: .kind,
                in: container,
                debugDescription: "Expected keyboard pack manifest, found '\(decodedKind.rawValue)'"
            )
        }
        self.id = try container.decode(String.self, forKey: .id)
        self.name = try container.decode(String.self, forKey: .name)
        self.subtitle = try container.decodeIfPresent(String.self, forKey: .subtitle) ?? ""
        self.accentHex = try container.decodeIfPresent(String.self, forKey: .accentHex) ?? "#6366F1"
        self.kind = decodedKind
        self.categories = try container.decodeIfPresent([String: StrokeSoundFiles].self, forKey: .categories) ?? [:]
        self.keyOverrides = try container.decodeIfPresent([String: StrokeSoundFiles].self, forKey: .keyOverrides)
    }

    public func toSummary(isBuiltIn: Bool, directoryURL: URL?) -> SoundPackSummary {
        SoundPackSummary(
            id: id,
            name: name,
            subtitle: subtitle,
            accentHex: accentHex,
            isBuiltIn: isBuiltIn,
            directoryURL: directoryURL
        )
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case subtitle
        case accentHex
        case kind
        case categories
        case keyOverrides
    }
}

/// Normalized `pack.json` manifest for a mouse sound pack.
public struct MousePackManifest: Codable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let subtitle: String
    public let kind: SoundPackKind
    public let buttons: [String: StrokeSoundFiles]

    public init(
        id: String,
        name: String,
        subtitle: String = "",
        kind: SoundPackKind = .mouse,
        buttons: [String: StrokeSoundFiles]
    ) {
        self.id = id
        self.name = name
        self.subtitle = subtitle
        self.kind = kind
        self.buttons = buttons
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedKind = try container.decodeIfPresent(SoundPackKind.self, forKey: .kind) ?? .mouse
        guard decodedKind == .mouse else {
            throw DecodingError.dataCorruptedError(
                forKey: .kind,
                in: container,
                debugDescription: "Expected mouse pack manifest, found '\(decodedKind.rawValue)'"
            )
        }
        self.id = try container.decode(String.self, forKey: .id)
        self.name = try container.decode(String.self, forKey: .name)
        self.subtitle = try container.decodeIfPresent(String.self, forKey: .subtitle) ?? ""
        self.kind = decodedKind
        self.buttons = try container.decode([String: StrokeSoundFiles].self, forKey: .buttons)
    }

    public func toSummary(isBuiltIn: Bool, directoryURL: URL?) -> MousePackSummary {
        MousePackSummary(
            id: id,
            name: name,
            subtitle: subtitle,
            isBuiltIn: isBuiltIn,
            directoryURL: directoryURL
        )
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case subtitle
        case kind
        case buttons
    }
}

// MARK: - Errors

/// Errors raised during sound pack discovery, decoding, import, or deletion.
public enum SoundPackError: Error, LocalizedError, Equatable, Sendable {
    case packNotFound(String)
    case invalidManifest(String)
    case unsupportedAudioFormat(String)
    case audioDecodingFailed(String)
    case importFailed(String)
    case ffmpegUnavailable
    case transcodingFailed(String)
    case cannotDeleteBuiltInPack(String)
    case invalidPackPath(String)

    public var errorDescription: String? {
        switch self {
        case .packNotFound(let id):
            return "Sound pack '\(id)' could not be found."
        case .invalidManifest(let message):
            return "Invalid sound pack manifest: \(message)"
        case .unsupportedAudioFormat(let ext):
            return "Unsupported audio file format: '\(ext)'."
        case .audioDecodingFailed(let message):
            return "Failed to decode audio file: \(message)"
        case .importFailed(let message):
            return "Failed to import sound pack: \(message)"
        case .ffmpegUnavailable:
            return "OGG transcoding requires ffmpeg (not found at /opt/homebrew/bin/ffmpeg or in PATH)."
        case .transcodingFailed(let message):
            return "Audio transcoding failed: \(message)"
        case .cannotDeleteBuiltInPack(let id):
            return "Built-in sound pack '\(id)' cannot be deleted."
        case .invalidPackPath(let path):
            return "Invalid or unsafe sound pack file path: '\(path)'."
        }
    }
}

// MARK: - Path Validation

/// Validates relative paths inside a pack directory to prevent directory traversal.
public enum SoundPackPathValidator: Sendable {
    public static func resolveSafeFileURL(relativePath: String, inside directory: URL) throws -> URL {
        let trimmed = relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("/") else {
            throw SoundPackError.invalidPackPath(relativePath)
        }
        let components = trimmed.split(separator: "/")
        guard !components.contains("..") else {
            throw SoundPackError.invalidPackPath(relativePath)
        }

        let canonicalRoot = directory.standardizedFileURL.resolvingSymlinksInPath()
        let candidate = directory.appendingPathComponent(trimmed).standardizedFileURL.resolvingSymlinksInPath()
        let rootPath = canonicalRoot.path
        let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        guard candidate.path.hasPrefix(prefix) else {
            throw SoundPackError.invalidPackPath(relativePath)
        }
        return candidate
    }
}

// MARK: - Audio Decoding & WAV Utilities

/// Decodes supported audio formats into 48 kHz mono Float32 `AudioSampleBuffer`s.
public enum AudioDecoder: Sendable {
    public static let targetSampleRate: Double = 48_000.0
    public static let supportedExtensions: Set<String> = [
        "wav", "aiff", "aif", "caf", "mp3", "m4a", "flac"
    ]

    public static func isSupportedAudioFile(_ url: URL) -> Bool {
        supportedExtensions.contains(url.pathExtension.lowercased())
    }

    /// Decodes `.wav`/`.aiff`/`.caf`/`.mp3`/`.m4a`/`.flac` into 48 kHz mono Float32 PCM.
    public static func decode(url: URL) throws -> AudioSampleBuffer {
        let ext = url.pathExtension.lowercased()
        guard supportedExtensions.contains(ext) else {
            throw SoundPackError.unsupportedAudioFormat(ext.isEmpty ? url.lastPathComponent : ext)
        }

        let audioFile: AVAudioFile
        do {
            audioFile = try AVAudioFile(forReading: url)
        } catch {
            throw SoundPackError.audioDecodingFailed("\(url.lastPathComponent): \(error.localizedDescription)")
        }

        let processingFormat = audioFile.processingFormat
        let channelCount = Int(processingFormat.channelCount)
        guard channelCount > 0, processingFormat.sampleRate > 0 else {
            throw SoundPackError.audioDecodingFailed("\(url.lastPathComponent) has invalid audio stream parameters")
        }

        let monoSamples = try readAndDownmixToMono(audioFile: audioFile, format: processingFormat)
        guard !monoSamples.isEmpty else {
            return AudioSampleBuffer(samples: [], sampleRate: targetSampleRate)
        }

        if abs(processingFormat.sampleRate - targetSampleRate) < 0.01 {
            return AudioSampleBuffer(samples: monoSamples, sampleRate: targetSampleRate)
        }

        let resampled = try resampleMono(
            monoSamples,
            fromSampleRate: processingFormat.sampleRate,
            toSampleRate: targetSampleRate
        )
        return AudioSampleBuffer(samples: resampled, sampleRate: targetSampleRate)
    }

    /// Extracts a sub-range `[offsetMs, offsetMs + durationMs)` from a decoded sample buffer.
    public static func slice(
        buffer: AudioSampleBuffer,
        offsetMs: Double,
        durationMs: Double
    ) -> AudioSampleBuffer {
        guard offsetMs.isFinite, durationMs.isFinite, offsetMs >= 0, durationMs > 0 else {
            return AudioSampleBuffer(samples: [], sampleRate: buffer.sampleRate)
        }
        let totalCount = buffer.samples.count
        let startSample = Int(min(Double(totalCount), (offsetMs / 1000.0 * buffer.sampleRate).rounded()))
        let frameCount = Int(min(Double(totalCount - startSample), (durationMs / 1000.0 * buffer.sampleRate).rounded()))
        let endSample = min(totalCount, startSample + frameCount)
        guard startSample < endSample else {
            return AudioSampleBuffer(samples: [], sampleRate: buffer.sampleRate)
        }
        return AudioSampleBuffer(
            samples: Array(buffer.samples[startSample..<endSample]),
            sampleRate: buffer.sampleRate
        )
    }

    /// Writes a mono Float32 `AudioSampleBuffer` as a 16-bit signed PCM WAV file.
    public static func writePCM16WAV(buffer: AudioSampleBuffer, to url: URL) throws {
        guard !buffer.samples.isEmpty else {
            throw SoundPackError.audioDecodingFailed("Cannot write empty audio buffer to \(url.lastPathComponent)")
        }

        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: buffer.sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]

        do {
            let outputFile = try AVAudioFile(
                forWriting: url,
                settings: settings,
                commonFormat: .pcmFormatFloat32,
                interleaved: false
            )
            let frameCount = AVAudioFrameCount(buffer.samples.count)
            guard let pcmBuffer = AVAudioPCMBuffer(
                pcmFormat: outputFile.processingFormat,
                frameCapacity: frameCount
            ), let channel = pcmBuffer.floatChannelData?[0] else {
                throw SoundPackError.audioDecodingFailed("Unable to allocate PCM buffer for \(url.lastPathComponent)")
            }
            pcmBuffer.frameLength = frameCount
            for i in 0..<buffer.samples.count {
                let sample = buffer.samples[i]
                channel[i] = sample.isFinite ? min(1.0, max(-1.0, sample)) : 0.0
            }
            try outputFile.write(from: pcmBuffer)
        } catch let error as SoundPackError {
            throw error
        } catch {
            throw SoundPackError.audioDecodingFailed("Failed to write WAV \(url.lastPathComponent): \(error.localizedDescription)")
        }
    }

    private static func readAndDownmixToMono(
        audioFile: AVAudioFile,
        format: AVAudioFormat
    ) throws -> [Float] {
        let chunkFrames: AVAudioFrameCount = 8192
        guard let readBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunkFrames) else {
            throw SoundPackError.audioDecodingFailed("Unable to allocate read buffer")
        }

        let channelCount = Int(format.channelCount)
        let channelScale = 1.0 / Float(channelCount)
        var monoSamples: [Float] = []
        if audioFile.length > 0 {
            monoSamples.reserveCapacity(Int(audioFile.length))
        }

        while audioFile.framePosition < audioFile.length {
            let remaining = audioFile.length - audioFile.framePosition
            let framesToRead = AVAudioFrameCount(min(Int64(chunkFrames), remaining))
            guard framesToRead > 0 else { break }

            readBuffer.frameLength = 0
            do {
                try audioFile.read(into: readBuffer, frameCount: framesToRead)
            } catch let nsError as NSError where nsError.domain == NSOSStatusErrorDomain && nsError.code == -39 {
                // eofErr (-39): reached physical end of file (e.g. estimated compressed length)
                break
            } catch {
                throw SoundPackError.audioDecodingFailed(error.localizedDescription)
            }

            let framesRead = Int(readBuffer.frameLength)
            if framesRead == 0 {
                break
            }

            guard let channelData = readBuffer.floatChannelData else {
                throw SoundPackError.audioDecodingFailed("Missing float PCM channel data")
            }

            if channelCount == 1 {
                monoSamples.append(contentsOf: UnsafeBufferPointer(start: channelData[0], count: framesRead))
            } else {
                let startOffset = monoSamples.count
                monoSamples.append(contentsOf: repeatElement(Float(0), count: framesRead))
                for ch in 0..<channelCount {
                    let src = channelData[ch]
                    for i in 0..<framesRead {
                        monoSamples[startOffset + i] += src[i] * channelScale
                    }
                }
            }
        }

        return monoSamples
    }

    private static func resampleMono(
        _ inputSamples: [Float],
        fromSampleRate sourceRate: Double,
        toSampleRate targetRate: Double
    ) throws -> [Float] {
        guard let inputFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sourceRate,
            channels: 1,
            interleaved: false
        ), let outputFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: targetRate,
            channels: 1,
            interleaved: false
        ), let converter = AVAudioConverter(from: inputFormat, to: outputFormat) else {
            throw SoundPackError.audioDecodingFailed("Unable to initialize AVAudioConverter")
        }

        let chunkCapacity: AVAudioFrameCount = 8192
        guard let outBuffer = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: chunkCapacity) else {
            throw SoundPackError.audioDecodingFailed("Unable to allocate converter output buffer")
        }

        let totalFrames = inputSamples.count
        let stateLock = OSAllocatedUnfairLock(initialState: (offset: 0, sentEndOfStream: false))
        var outputSamples: [Float] = []
        let estimatedFrames = Int((Double(totalFrames) * (targetRate / sourceRate)).rounded()) + 128
        outputSamples.reserveCapacity(max(estimatedFrames, 0))

        convertLoop: while true {
            outBuffer.frameLength = 0
            var convertError: NSError?

            let status = converter.convert(to: outBuffer, error: &convertError) { requestedFrames, outStatus in
                let sliceRange: Range<Int>? = stateLock.withLock { state in
                    guard state.offset < totalFrames else {
                        state.sentEndOfStream = true
                        return nil
                    }
                    let count = max(1, min(Int(requestedFrames), totalFrames - state.offset))
                    let range = state.offset..<(state.offset + count)
                    state.offset += count
                    return range
                }

                guard let range = sliceRange else {
                    outStatus.pointee = .endOfStream
                    return nil
                }

                guard let inBuffer = AVAudioPCMBuffer(
                    pcmFormat: inputFormat,
                    frameCapacity: AVAudioFrameCount(range.count)
                ), let dst = inBuffer.floatChannelData?[0] else {
                    outStatus.pointee = .noDataNow
                    return nil
                }

                inBuffer.frameLength = AVAudioFrameCount(range.count)
                inputSamples.withUnsafeBufferPointer { srcPtr in
                    if let base = srcPtr.baseAddress {
                        dst.update(from: base.advanced(by: range.lowerBound), count: range.count)
                    }
                }
                outStatus.pointee = .haveData
                return inBuffer
            }

            if let convertError {
                throw SoundPackError.audioDecodingFailed(convertError.localizedDescription)
            }

            let produced = Int(outBuffer.frameLength)
            if produced > 0, let channelData = outBuffer.floatChannelData?[0] {
                outputSamples.append(contentsOf: UnsafeBufferPointer(start: channelData, count: produced))
            }

            switch status {
            case .haveData:
                if produced == 0 {
                    break convertLoop
                }
                continue convertLoop
            case .inputRanDry:
                let alreadyEnded = stateLock.withLock { $0.sentEndOfStream }
                if alreadyEnded {
                    break convertLoop
                }
                continue convertLoop
            case .endOfStream:
                break convertLoop
            case .error:
                throw SoundPackError.audioDecodingFailed("AVAudioConverter reported conversion error")
            @unknown default:
                break convertLoop
            }
        }

        return outputSamples
    }
}
