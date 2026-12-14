import Foundation
import os

/// Discovers, decodes, imports, and manages built-in and custom keyboard/mouse sound packs.
public final class SoundPackManager: SoundPackProviding, @unchecked Sendable {
    /// Default directory for user-imported custom sound packs (`~/Library/Application Support/KeyboardSounder/Packs`).
    public static var customPacksDirectoryURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
                "Library/Application Support",
                isDirectory: true
            )
        return appSupport
            .appendingPathComponent("KeyboardSounder", isDirectory: true)
            .appendingPathComponent("Packs", isDirectory: true)
    }

    private struct KeyboardEntry: Sendable {
        let manifest: KeyboardPackManifest
        let summary: SoundPackSummary
        let directoryURL: URL
    }

    private struct MouseEntry: Sendable {
        let manifest: MousePackManifest
        let summary: MousePackSummary
        let directoryURL: URL
    }

    private struct State: Sendable {
        var builtInKeyboard: [String: KeyboardEntry] = [:]
        var customKeyboard: [String: KeyboardEntry] = [:]
        var mouse: [String: MouseEntry] = [:]
        var payloadCache: [String: SoundBankPayload] = [:]
    }

    private static let builtInKeyboardOrder: [String: Int] = [
        "crystal_purple": 0,
        "oreo": 1,
        "nk_cream": 2,
        "milky_yellow": 3,
        "mx_blue": 4,
        "mx_brown": 5,
        "topre_ec": 6,
        "japanese_black": 7
    ]

    private static let builtInMouseOrder: [String: Int] = [
        "omron_d2f": 0,
        "kailh_gm8": 1,
        "silent_tactile": 2
    ]

    private let bundle: Bundle
    private let customPacksDirectory: URL
    private let stateLock = OSAllocatedUnfairLock(initialState: State())

    public init(
        bundle: Bundle = Bundle(for: SoundPackManager.self),
        customPacksDirectory: URL = SoundPackManager.customPacksDirectoryURL
    ) {
        self.bundle = bundle
        self.customPacksDirectory = customPacksDirectory
    }

    // MARK: - SoundPackProviding

    public func availableKeyboardPacks() async -> [SoundPackSummary] {
        await Task.detached(priority: .userInitiated) { [self] in
            self.rescanManifests(clearPayloadCache: false)
            return self.sortedKeyboardSummaries()
        }.value
    }

    public func availableMousePacks() async -> [MousePackSummary] {
        await Task.detached(priority: .userInitiated) { [self] in
            self.rescanManifests(clearPayloadCache: false)
            return self.sortedMouseSummaries()
        }.value
    }

    public func loadKeyboardPack(id: String) async throws -> SoundBankPayload {
        try await Task.detached(priority: .userInitiated) { [self] in
            let cacheKey = "kb:\(id)"
            if let cached = self.stateLock.withLock({ $0.payloadCache[cacheKey] }) {
                return cached
            }

            self.rescanManifests(clearPayloadCache: false)
            let entry: KeyboardEntry? = self.stateLock.withLock { state in
                state.customKeyboard[id] ?? state.builtInKeyboard[id]
            }
            guard let entry else {
                throw SoundPackError.packNotFound(id)
            }

            let payload = try Self.decodeKeyboardPayload(manifest: entry.manifest, directory: entry.directoryURL)
            self.stateLock.withLock { $0.payloadCache[cacheKey] = payload }
            return payload
        }.value
    }

    public func loadMousePack(id: String) async throws -> SoundBankPayload {
        try await Task.detached(priority: .userInitiated) { [self] in
            let cacheKey = "mouse:\(id)"
            if let cached = self.stateLock.withLock({ $0.payloadCache[cacheKey] }) {
                return cached
            }

            self.rescanManifests(clearPayloadCache: false)
            let entry: MouseEntry? = self.stateLock.withLock { $0.mouse[id] }
            guard let entry else {
                throw SoundPackError.packNotFound(id)
            }

            let payload = try Self.decodeMousePayload(manifest: entry.manifest, directory: entry.directoryURL)
            self.stateLock.withLock { $0.payloadCache[cacheKey] = payload }
            return payload
        }.value
    }

    private func reservedPackIDs() -> Set<String> {
        rescanManifests(clearPayloadCache: false)
        return stateLock.withLock { state in
            Set(state.builtInKeyboard.keys).union(state.customKeyboard.keys).union(state.mouse.keys)
        }
    }

    public func importMousePack(from url: URL) async throws -> MousePackSummary {
        try await Task.detached(priority: .userInitiated) { [self] in
            let summary = try MechvibesImporter.importMousePack(
                from: url, into: self.customPacksDirectory, reservedIDs: self.reservedPackIDs()
            )
            self.stateLock.withLock { _ = $0.payloadCache.removeValue(forKey: "mouse:\(summary.id)") }
            self.rescanManifests(clearPayloadCache: false)
            return summary
        }.value
    }

    public func importKeyboardPack(from url: URL) async throws -> SoundPackSummary {
        try await Task.detached(priority: .userInitiated) { [self] in
            let reservedIDs = self.reservedPackIDs()
            let summary = try MechvibesImporter.importPack(
                from: url,
                into: self.customPacksDirectory,
                reservedIDs: reservedIDs
            )
            self.stateLock.withLock { _ = $0.payloadCache.removeValue(forKey: "kb:\(summary.id)") }
            self.rescanManifests(clearPayloadCache: false)
            return summary
        }.value
    }

    public func deleteCustomKeyboardPack(id: String) async throws {
        try await Task.detached(priority: .userInitiated) { [self] in
            self.rescanManifests(clearPayloadCache: false)
            let lookup: (custom: KeyboardEntry?, isBuiltIn: Bool) = self.stateLock.withLock { state in
                (state.customKeyboard[id], state.builtInKeyboard[id] != nil)
            }

            if lookup.custom == nil {
                if lookup.isBuiltIn {
                    throw SoundPackError.cannotDeleteBuiltInPack(id)
                }
                throw SoundPackError.packNotFound(id)
            }

            guard let entry = lookup.custom else {
                throw SoundPackError.packNotFound(id)
            }

            let canonicalRoot = self.customPacksDirectory.standardizedFileURL.resolvingSymlinksInPath()
            let canonicalTarget = entry.directoryURL.standardizedFileURL.resolvingSymlinksInPath()
            let rootPrefix = canonicalRoot.path.hasSuffix("/") ? canonicalRoot.path : canonicalRoot.path + "/"
            guard canonicalTarget.path.hasPrefix(rootPrefix) else {
                throw SoundPackError.invalidPackPath(entry.directoryURL.path)
            }

            try FileManager.default.removeItem(at: entry.directoryURL)
            self.stateLock.withLock { state in
                state.customKeyboard.removeValue(forKey: id)
                state.payloadCache.removeValue(forKey: "kb:\(id)")
            }
            self.rescanManifests(clearPayloadCache: false)
        }.value
    }

    public func refreshPacks() async {
        await Task.detached(priority: .userInitiated) { [self] in
            self.rescanManifests(clearPayloadCache: true)
        }.value
    }

    // MARK: - Discovery

    private func rescanManifests(clearPayloadCache: Bool) {
        let bundledRoot = resolveBundledSoundPacksRoot()
        let fileManager = FileManager.default
        let decoder = JSONDecoder()

        var builtInKeyboard: [String: KeyboardEntry] = [:]
        var mouse: [String: MouseEntry] = [:]

        if let bundledRoot {
            let keyboardRoot = bundledRoot.appendingPathComponent("Keyboard", isDirectory: true)
            for dir in immediateSubdirectories(of: keyboardRoot, fileManager: fileManager) {
                let manifestURL = dir.appendingPathComponent("pack.json")
                guard let data = try? Data(contentsOf: manifestURL),
                      let manifest = try? decoder.decode(KeyboardPackManifest.self, from: data) else {
                    continue
                }
                let summary = manifest.toSummary(isBuiltIn: true, directoryURL: dir)
                builtInKeyboard[manifest.id] = KeyboardEntry(
                    manifest: manifest,
                    summary: summary,
                    directoryURL: dir
                )
            }

            let mouseRoot = bundledRoot.appendingPathComponent("Mouse", isDirectory: true)
            for dir in immediateSubdirectories(of: mouseRoot, fileManager: fileManager) {
                let manifestURL = dir.appendingPathComponent("pack.json")
                guard let data = try? Data(contentsOf: manifestURL),
                      let manifest = try? decoder.decode(MousePackManifest.self, from: data) else {
                    continue
                }
                let summary = manifest.toSummary(isBuiltIn: true, directoryURL: dir)
                mouse[manifest.id] = MouseEntry(
                    manifest: manifest,
                    summary: summary,
                    directoryURL: dir
                )
            }
        }

        var customKeyboard: [String: KeyboardEntry] = [:]
        for dir in immediateSubdirectories(of: customPacksDirectory, fileManager: fileManager) {
            let manifestURL = dir.appendingPathComponent("pack.json")
            guard let data = try? Data(contentsOf: manifestURL) else { continue }
            if let manifest = try? decoder.decode(MousePackManifest.self, from: data) {
                guard mouse[manifest.id] == nil else { continue }
                mouse[manifest.id] = MouseEntry(
                    manifest: manifest, summary: manifest.toSummary(isBuiltIn: false, directoryURL: dir),
                    directoryURL: dir
                )
                continue
            }
            guard let manifest = try? decoder.decode(KeyboardPackManifest.self, from: data) else { continue }
            // Do not allow custom packs to overwrite built-in pack IDs.
            guard builtInKeyboard[manifest.id] == nil else {
                continue
            }
            let summary = manifest.toSummary(isBuiltIn: false, directoryURL: dir)
            customKeyboard[manifest.id] = KeyboardEntry(
                manifest: manifest,
                summary: summary,
                directoryURL: dir
            )
        }

        let finalBuiltInKeyboard = builtInKeyboard
        let finalCustomKeyboard = customKeyboard
        let finalMouse = mouse

        stateLock.withLock { state in
            state.builtInKeyboard = finalBuiltInKeyboard
            state.customKeyboard = finalCustomKeyboard
            state.mouse = finalMouse
            if clearPayloadCache {
                state.payloadCache.removeAll()
            }
        }
    }

    private func resolveBundledSoundPacksRoot() -> URL? {
        let candidates: [Bundle] = bundle == Bundle.main ? [bundle] : [bundle, Bundle.main]
        let fileManager = FileManager.default

        for candidate in candidates {
            if let direct = candidate.url(forResource: "SoundPacks", withExtension: nil),
               hasKeyboardOrMouseSubdirectory(at: direct, fileManager: fileManager) {
                return direct
            }
            if let resourceRoot = candidate.resourceURL?.appendingPathComponent("SoundPacks", isDirectory: true),
               hasKeyboardOrMouseSubdirectory(at: resourceRoot, fileManager: fileManager) {
                return resourceRoot
            }
        }
        return nil
    }

    private func hasKeyboardOrMouseSubdirectory(at root: URL, fileManager: FileManager) -> Bool {
        var isKeyboardDir: ObjCBool = false
        let keyboardExists = fileManager.fileExists(
            atPath: root.appendingPathComponent("Keyboard", isDirectory: true).path,
            isDirectory: &isKeyboardDir
        ) && isKeyboardDir.boolValue

        var isMouseDir: ObjCBool = false
        let mouseExists = fileManager.fileExists(
            atPath: root.appendingPathComponent("Mouse", isDirectory: true).path,
            isDirectory: &isMouseDir
        ) && isMouseDir.boolValue

        return keyboardExists || mouseExists
    }

    private func immediateSubdirectories(of root: URL, fileManager: FileManager) -> [URL] {
        guard fileManager.fileExists(atPath: root.path),
              let contents = try? fileManager.contentsOfDirectory(
                  at: root,
                  includingPropertiesForKeys: [.isDirectoryKey],
                  options: [.skipsHiddenFiles]
              ) else {
            return []
        }

        return contents.filter { url in
            let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            return isDirectory
        }
    }

    private func sortedKeyboardSummaries() -> [SoundPackSummary] {
        let (builtIn, custom) = stateLock.withLock { state in
            (state.builtInKeyboard.values.map(\.summary), state.customKeyboard.values.map(\.summary))
        }

        let sortedBuiltIn = builtIn.sorted { lhs, rhs in
            let lhsOrder = Self.builtInKeyboardOrder[lhs.id] ?? Int.max
            let rhsOrder = Self.builtInKeyboardOrder[rhs.id] ?? Int.max
            if lhsOrder != rhsOrder {
                return lhsOrder < rhsOrder
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }

        let sortedCustom = custom.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }

        return sortedBuiltIn + sortedCustom
    }

    private func sortedMouseSummaries() -> [MousePackSummary] {
        let allMouse = stateLock.withLock { $0.mouse.values.map(\.summary) }
        return allMouse.sorted { lhs, rhs in
            let lhsOrder = Self.builtInMouseOrder[lhs.id] ?? Int.max
            let rhsOrder = Self.builtInMouseOrder[rhs.id] ?? Int.max
            if lhsOrder != rhsOrder {
                return lhsOrder < rhsOrder
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    // MARK: - Payload Decoding

    private struct SampleTableBuilder {
        let packDirectory: URL
        private(set) var samples: [AudioSampleBuffer] = []
        private var indexByResolvedPath: [String: Int] = [:]

        mutating func phaseMap(for files: StrokeSoundFiles) throws -> [StrokePhase: [Int]] {
            var map: [StrokePhase: [Int]] = [:]
            let downIndices = try indices(for: files.down)
            if !downIndices.isEmpty {
                map[.down] = downIndices
            }
            let upIndices = try indices(for: files.up)
            if !upIndices.isEmpty {
                map[.up] = upIndices
            }
            return map
        }

        private mutating func indices(for relativePaths: [String]) throws -> [Int] {
            var result: [Int] = []
            result.reserveCapacity(relativePaths.count)
            for relativePath in relativePaths {
                let sampleURL = try SoundPackPathValidator.resolveSafeFileURL(
                    relativePath: relativePath,
                    inside: packDirectory
                )
                let key = sampleURL.path
                if let existingIndex = indexByResolvedPath[key] {
                    result.append(existingIndex)
                } else {
                    let buffer = try AudioDecoder.decode(url: sampleURL)
                    let newIndex = samples.count
                    samples.append(buffer)
                    indexByResolvedPath[key] = newIndex
                    result.append(newIndex)
                }
            }
            return result
        }
    }

    private static func decodeKeyboardPayload(
        manifest: KeyboardPackManifest,
        directory: URL
    ) throws -> SoundBankPayload {
        var builder = SampleTableBuilder(packDirectory: directory)

        var categoryIndices: [KeyCategory: [StrokePhase: [Int]]] = [:]
        for key in manifest.categories.keys.sorted() {
            guard let category = KeyCategory(rawValue: key),
                  let phaseFiles = manifest.categories[key] else {
                continue
            }
            let phaseMap = try builder.phaseMap(for: phaseFiles)
            if !phaseMap.isEmpty {
                categoryIndices[category] = phaseMap
            }
        }

        var keyOverrideIndices: [UInt16: [StrokePhase: [Int]]] = [:]
        if let overrides = manifest.keyOverrides {
            for key in overrides.keys.sorted() {
                guard let keyCode = UInt16(key),
                      let phaseFiles = overrides[key] else {
                    continue
                }
                let phaseMap = try builder.phaseMap(for: phaseFiles)
                if !phaseMap.isEmpty {
                    keyOverrideIndices[keyCode] = phaseMap
                }
            }
        }

        return SoundBankPayload(
            id: manifest.id,
            samples: builder.samples,
            categoryIndices: categoryIndices,
            keyOverrideIndices: keyOverrideIndices,
            mouseIndices: [:]
        )
    }

    private static func decodeMousePayload(
        manifest: MousePackManifest,
        directory: URL
    ) throws -> SoundBankPayload {
        var builder = SampleTableBuilder(packDirectory: directory)

        var mouseIndices: [MouseButtonKind: [StrokePhase: [Int]]] = [:]
        for key in manifest.buttons.keys.sorted() {
            guard let button = MouseButtonKind(rawValue: key),
                  let phaseFiles = manifest.buttons[key] else {
                continue
            }
            let phaseMap = try builder.phaseMap(for: phaseFiles)
            if !phaseMap.isEmpty {
                mouseIndices[button] = phaseMap
            }
        }

        return SoundBankPayload(
            id: manifest.id,
            samples: builder.samples,
            categoryIndices: [:],
            keyOverrideIndices: [:],
            mouseIndices: mouseIndices
        )
    }
}
