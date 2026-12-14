import CoreAudio
import Foundation
import os

/// CoreAudio device enumerator and passive metadata monitor for output routing,
/// headphone detection, and active microphone sensing.
public final class AudioDeviceService: AudioDeviceManaging, @unchecked Sendable {
    private struct ListenerRegistration: @unchecked Sendable {
        let objectID: AudioObjectID
        let address: AudioObjectPropertyAddress
        let block: AudioObjectPropertyListenerBlock
    }

    private struct MonitorState: @unchecked Sendable {
        var onChange: (@Sendable () -> Void)?
        var systemListeners: [ListenerRegistration] = []
        var deviceListeners: [ListenerRegistration] = []
        var isMonitoring: Bool = false
    }

    private let stateLock = OSAllocatedUnfairLock(initialState: MonitorState())
    private let monitorQueue = DispatchQueue(label: "com.keyboardsounder.audio-device-monitor")

    public init() {}

    deinit {
        stopMonitoring()
    }

    public func outputDevices() -> [AudioOutputDevice] {
        let defaultID = Self.defaultOutputDeviceID()
        let deviceIDs = Self.allDeviceIDs()
        var devices: [AudioOutputDevice] = []
        devices.reserveCapacity(deviceIDs.count)

        for deviceID in deviceIDs {
            guard Self.channelCount(for: deviceID, scope: kAudioObjectPropertyScopeOutput) > 0 else {
                continue
            }
            if let device = Self.makeOutputDevice(deviceID: deviceID, defaultID: defaultID) {
                devices.append(device)
            }
        }

        devices.sort { lhs, rhs in
            let order = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            if order != .orderedSame {
                return order == .orderedAscending
            }
            return lhs.uid < rhs.uid
        }
        return devices
    }

    public func defaultOutputDevice() -> AudioOutputDevice? {
        if let defaultID = Self.defaultOutputDeviceID(),
           Self.channelCount(for: defaultID, scope: kAudioObjectPropertyScopeOutput) > 0,
           let device = Self.makeOutputDevice(deviceID: defaultID, defaultID: defaultID) {
            return device
        }
        return outputDevices().first(where: \.isDefault)
    }

    public func isHeadphonesOrExternalActive() -> Bool {
        defaultOutputDevice()?.isHeadphonesOrExternal ?? false
    }

    /// Queries CoreAudio metadata (`kAudioDevicePropertyDeviceIsRunningSomewhere`) without
    /// opening any audio input stream or triggering microphone privacy prompts.
    public func isMicrophoneActive() -> Bool {
        for deviceID in Self.allDeviceIDs() {
            let inputChannels = Self.channelCount(for: deviceID, scope: kAudioObjectPropertyScopeInput)
            guard inputChannels > 0 else { continue }

            let outputChannels = Self.channelCount(for: deviceID, scope: kAudioObjectPropertyScopeOutput)
            if outputChannels == 0 {
                let runningInput = Self.uint32Property(
                    deviceID: deviceID,
                    selector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                    scope: kAudioObjectPropertyScopeInput
                ) ?? Self.uint32Property(
                    deviceID: deviceID,
                    selector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                    scope: kAudioObjectPropertyScopeGlobal
                )
                if let runningInput, runningInput != 0 {
                    return true
                }
            } else {
                let runningInput = Self.uint32Property(
                    deviceID: deviceID,
                    selector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                    scope: kAudioObjectPropertyScopeInput
                ) ?? 0
                let runningOutput = Self.uint32Property(
                    deviceID: deviceID,
                    selector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                    scope: kAudioObjectPropertyScopeOutput
                ) ?? 0
                if runningInput != 0 && runningOutput == 0 {
                    return true
                }
            }
        }
        return false
    }

    public func startMonitoring(onChange: @escaping @Sendable () -> Void) {
        stopMonitoring()

        let systemSelectors: [AudioObjectPropertySelector] = [
            kAudioHardwarePropertyDevices,
            kAudioHardwarePropertyDefaultOutputDevice,
            kAudioHardwarePropertyDefaultInputDevice
        ]

        var registeredSystem: [ListenerRegistration] = []
        let systemObjectID = AudioObjectID(kAudioObjectSystemObject)

        for selector in systemSelectors {
            var address = AudioObjectPropertyAddress(
                mSelector: selector,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            let isDeviceListSelector = (selector == kAudioHardwarePropertyDevices)
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                guard let self else { return }
                if isDeviceListSelector {
                    self.refreshDeviceListeners()
                }
                self.notifyChange()
            }
            let status = AudioObjectAddPropertyListenerBlock(systemObjectID, &address, monitorQueue, block)
            if status == noErr {
                registeredSystem.append(
                    ListenerRegistration(objectID: systemObjectID, address: address, block: block)
                )
            }
        }

        stateLock.withLockUnchecked { state in
            state.onChange = onChange
            state.systemListeners = registeredSystem
            state.isMonitoring = true
        }

        refreshDeviceListeners()
    }

    public func stopMonitoring() {
        let toRemove: [ListenerRegistration] = stateLock.withLockUnchecked { state in
            state.isMonitoring = false
            state.onChange = nil
            let listeners = state.systemListeners + state.deviceListeners
            state.systemListeners.removeAll()
            state.deviceListeners.removeAll()
            return listeners
        }

        for registration in toRemove {
            var address = registration.address
            AudioObjectRemovePropertyListenerBlock(
                registration.objectID,
                &address,
                monitorQueue,
                registration.block
            )
        }
    }

    private func notifyChange() {
        let callback = stateLock.withLockUnchecked { state in
            state.isMonitoring ? state.onChange : nil
        }
        callback?()
    }

    private func refreshDeviceListeners() {
        let shouldContinue = stateLock.withLockUnchecked { $0.isMonitoring }
        guard shouldContinue else { return }

        let oldDeviceListeners = stateLock.withLockUnchecked { state -> [ListenerRegistration] in
            let existing = state.deviceListeners
            state.deviceListeners.removeAll()
            return existing
        }

        for registration in oldDeviceListeners {
            var address = registration.address
            AudioObjectRemovePropertyListenerBlock(
                registration.objectID,
                &address,
                monitorQueue,
                registration.block
            )
        }

        let stillMonitoring = stateLock.withLockUnchecked { $0.isMonitoring }
        guard stillMonitoring else { return }

        var newListeners: [ListenerRegistration] = []
        for deviceID in Self.allDeviceIDs() {
            let outputChannels = Self.channelCount(for: deviceID, scope: kAudioObjectPropertyScopeOutput)
            let inputChannels = Self.channelCount(for: deviceID, scope: kAudioObjectPropertyScopeInput)

            if outputChannels > 0 {
                let outputAddresses: [AudioObjectPropertyAddress] = [
                    AudioObjectPropertyAddress(
                        mSelector: kAudioDevicePropertyDataSource,
                        mScope: kAudioObjectPropertyScopeOutput,
                        mElement: kAudioObjectPropertyElementMain
                    ),
                    AudioObjectPropertyAddress(
                        mSelector: kAudioDevicePropertyJackIsConnected,
                        mScope: kAudioObjectPropertyScopeOutput,
                        mElement: kAudioObjectPropertyElementMain
                    )
                ]
                for candidate in outputAddresses {
                    var address = candidate
                    guard AudioObjectHasProperty(deviceID, &address) else { continue }
                    let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                        self?.notifyChange()
                    }
                    if AudioObjectAddPropertyListenerBlock(deviceID, &address, monitorQueue, block) == noErr {
                        newListeners.append(
                            ListenerRegistration(objectID: deviceID, address: address, block: block)
                        )
                    }
                }
            }

            if inputChannels > 0 {
                var runningAddr = AudioObjectPropertyAddress(
                    mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                    mScope: kAudioObjectPropertyScopeInput,
                    mElement: kAudioObjectPropertyElementMain
                )
                if !AudioObjectHasProperty(deviceID, &runningAddr) {
                    runningAddr.mScope = kAudioObjectPropertyScopeGlobal
                }
                if AudioObjectHasProperty(deviceID, &runningAddr) {
                    let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                        self?.notifyChange()
                    }
                    if AudioObjectAddPropertyListenerBlock(deviceID, &runningAddr, monitorQueue, block) == noErr {
                        newListeners.append(
                            ListenerRegistration(objectID: deviceID, address: runningAddr, block: block)
                        )
                    }
                }
            }
        }

        let listenersToRollback: [ListenerRegistration] = stateLock.withLockUnchecked { state in
            if state.isMonitoring {
                state.deviceListeners = newListeners
                return []
            } else {
                return newListeners
            }
        }

        for registration in listenersToRollback {
            var address = registration.address
            AudioObjectRemovePropertyListenerBlock(
                registration.objectID,
                &address,
                monitorQueue,
                registration.block
            )
        }
    }

    // MARK: - CoreAudio Metadata Helpers

    private static func makeOutputDevice(
        deviceID: AudioDeviceID,
        defaultID: AudioDeviceID?
    ) -> AudioOutputDevice? {
        let name = stringProperty(deviceID: deviceID, selector: kAudioObjectPropertyName)
            ?? "Audio Output"
        let uid = stringProperty(deviceID: deviceID, selector: kAudioDevicePropertyDeviceUID)
            ?? String(deviceID)
        let transportCode = uint32Property(deviceID: deviceID, selector: kAudioDevicePropertyTransportType) ?? 0
        let dataSource = uint32Property(
            deviceID: deviceID,
            selector: kAudioDevicePropertyDataSource,
            scope: kAudioObjectPropertyScopeOutput
        )
        let jackConnected = uint32Property(
            deviceID: deviceID,
            selector: kAudioDevicePropertyJackIsConnected,
            scope: kAudioObjectPropertyScopeOutput
        )

        let (transportLabel, isHeadphonesOrExternal) = classifyTransport(
            transportCode: transportCode,
            deviceName: name,
            dataSource: dataSource,
            jackConnected: jackConnected
        )

        return AudioOutputDevice(
            id: deviceID,
            uid: uid,
            name: name,
            transportType: transportLabel,
            isHeadphonesOrExternal: isHeadphonesOrExternal,
            isDefault: deviceID == defaultID
        )
    }

    private static func classifyTransport(
        transportCode: UInt32,
        deviceName: String,
        dataSource: UInt32?,
        jackConnected: UInt32?
    ) -> (label: String, isHeadphonesOrExternal: Bool) {
        let headphonesCode: UInt32 = 0x6864706E // 'hdpn'
        let lineOutCode: UInt32 = 0x6C696E65 // 'line'
        let spdifCode: UInt32 = 0x73706466 // 'spdf'
        let internalSpeakersCode: UInt32 = 0x6973706B // 'ispk'

        let lowerName = deviceName.lowercased()
        let nameLooksLikeHeadphones = lowerName.contains("headphone")
            || lowerName.contains("earphone")
            || lowerName.contains("headset")
            || lowerName.contains("airpods")
            || lowerName.contains("earpods")
        let nameLooksLikeSpeakers = lowerName.contains("speaker")

        switch transportCode {
        case kAudioDeviceTransportTypeBuiltIn:
            if dataSource == headphonesCode {
                return ("3.5mm Headphones", true)
            }
            if dataSource == lineOutCode {
                return ("Line Out", true)
            }
            if dataSource == spdifCode {
                return ("Optical Out", true)
            }
            if nameLooksLikeHeadphones {
                return ("3.5mm Headphones", true)
            }
            if dataSource == internalSpeakersCode || nameLooksLikeSpeakers {
                return ("Built-in", false)
            }
            if let jackConnected, jackConnected != 0 {
                return ("3.5mm Headphones", true)
            }
            return ("Built-in", false)

        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE:
            return ("Bluetooth", true)

        case kAudioDeviceTransportTypeUSB:
            return ("USB", true)

        case kAudioDeviceTransportTypeThunderbolt:
            return ("Thunderbolt", true)

        case kAudioDeviceTransportTypeHDMI:
            return ("HDMI", true)

        case kAudioDeviceTransportTypeDisplayPort:
            return ("DisplayPort", true)

        case kAudioDeviceTransportTypeAirPlay:
            return ("AirPlay", true)

        case kAudioDeviceTransportTypeFireWire:
            return ("FireWire", true)

        case kAudioDeviceTransportTypeAVB:
            return ("AVB", true)

        case kAudioDeviceTransportTypePCI:
            return ("PCI", true)

        case kAudioDeviceTransportTypeAggregate:
            return ("Aggregate", !nameLooksLikeSpeakers)

        case kAudioDeviceTransportTypeVirtual:
            return ("Virtual", nameLooksLikeHeadphones)

        default:
            return (fourCCString(transportCode), !nameLooksLikeSpeakers)
        }
    }

    private static func fourCCString(_ code: UInt32) -> String {
        guard code != 0 else { return "Unknown" }
        let bytes: [UInt8] = [
            UInt8((code >> 24) & 0xFF),
            UInt8((code >> 16) & 0xFF),
            UInt8((code >> 8) & 0xFF),
            UInt8(code & 0xFF)
        ]
        if bytes.allSatisfy({ $0 >= 32 && $0 <= 126 }),
           let str = String(bytes: bytes, encoding: .ascii) {
            return str
        }
        return "Other"
    }

    private static func allDeviceIDs() -> [AudioDeviceID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        let sizeStatus = AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize
        )
        guard sizeStatus == noErr, dataSize >= UInt32(MemoryLayout<AudioDeviceID>.size) else {
            return []
        }

        let count = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var deviceIDs = [AudioDeviceID](repeating: kAudioObjectUnknown, count: count)
        let dataStatus = deviceIDs.withUnsafeMutableBytes { rawBuffer in
            AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject),
                &address,
                0,
                nil,
                &dataSize,
                rawBuffer.baseAddress!
            )
        }
        guard dataStatus == noErr else { return [] }
        let actualCount = min(count, Int(dataSize) / MemoryLayout<AudioDeviceID>.size)
        return Array(deviceIDs.prefix(actualCount)).filter { $0 != kAudioObjectUnknown }
    }

    private static func defaultOutputDeviceID() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID: AudioDeviceID = kAudioObjectUnknown
        var dataSize = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize,
            &deviceID
        )
        guard status == noErr, deviceID != kAudioObjectUnknown else { return nil }
        return deviceID
    }

    private static func channelCount(for deviceID: AudioDeviceID, scope: AudioObjectPropertyScope) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &dataSize) == noErr,
              dataSize >= UInt32(MemoryLayout<AudioBufferList>.size) else {
            return 0
        }

        let rawBuffer = UnsafeMutableRawPointer.allocate(
            byteCount: Int(dataSize),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { rawBuffer.deallocate() }

        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, rawBuffer) == noErr else {
            return 0
        }

        let bufferListPtr = rawBuffer.assumingMemoryBound(to: AudioBufferList.self)
        let buffers = UnsafeMutableAudioBufferListPointer(bufferListPtr)
        var totalChannels = 0
        for buffer in buffers {
            totalChannels += Int(buffer.mNumberChannels)
        }
        return totalChannels
    }

    private static func stringProperty(
        deviceID: AudioDeviceID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &address) else { return nil }

        var cfString: Unmanaged<CFString>?
        var dataSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &cfString) { ptr in
            AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, ptr)
        }
        guard status == noErr, let value = cfString?.takeRetainedValue() else {
            return nil
        }
        return value as String
    }

    private static func uint32Property(
        deviceID: AudioDeviceID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> UInt32? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &address) else { return nil }

        var value: UInt32 = 0
        var dataSize = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, &value)
        guard status == noErr else { return nil }
        return value
    }

    /// Resolves a CoreAudio output `AudioDeviceID` for the given persistent UID string.
    public static func deviceID(forOutputUID uid: String) -> AudioDeviceID? {
        for deviceID in allDeviceIDs() {
            guard channelCount(for: deviceID, scope: kAudioObjectPropertyScopeOutput) > 0 else {
                continue
            }
            if stringProperty(deviceID: deviceID, selector: kAudioDevicePropertyDeviceUID) == uid {
                return deviceID
            }
        }
        return nil
    }
}
