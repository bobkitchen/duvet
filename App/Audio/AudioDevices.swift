import CoreAudio
import Foundation

/// An audio input device as Core Audio reports it.
struct AudioInputDevice: Identifiable, Hashable, Sendable {
    let id: AudioDeviceID
    /// Persistent across reboots and replugging; what we save in settings.
    let uid: String
    let name: String
    let inputChannels: Int
}

/// An audio output device (speakers, headphones, an interface) as Core Audio reports it.
struct AudioOutputDevice: Identifiable, Hashable, Sendable {
    let id: AudioDeviceID
    /// Persistent across reboots and replugging; what we save in settings.
    let uid: String
    let name: String
}

/// Reads the lists of input and output devices from the Core Audio HAL.
///
/// AVAudioEngine on macOS follows the system default input unless its input
/// unit is pointed at a specific device, so the app lists devices here and
/// hands the chosen `AudioDeviceID` to `AudioRecorder`.
enum AudioDevices {
    static func inputDevices() -> [AudioInputDevice] {
        allDeviceIDs().compactMap { id in
            let channels = channelCount(of: id, scope: kAudioDevicePropertyScopeInput)
            guard channels > 0,
                  let uid = stringProperty(kAudioDevicePropertyDeviceUID, of: id),
                  let name = stringProperty(kAudioObjectPropertyName, of: id)
            else { return nil }
            return AudioInputDevice(id: id, uid: uid, name: name, inputChannels: channels)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Devices that can play sound, sorted by name.
    static func outputDevices() -> [AudioOutputDevice] {
        allDeviceIDs().compactMap { id in
            guard channelCount(of: id, scope: kAudioDevicePropertyScopeOutput) > 0,
                  let uid = stringProperty(kAudioDevicePropertyDeviceUID, of: id),
                  let name = stringProperty(kAudioObjectPropertyName, of: id)
            else { return nil }
            return AudioOutputDevice(id: id, uid: uid, name: name)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func defaultInputDeviceID() -> AudioDeviceID? {
        defaultDeviceID(kAudioHardwarePropertyDefaultInputDevice)
    }

    static func defaultOutputDeviceID() -> AudioDeviceID? {
        defaultDeviceID(kAudioHardwarePropertyDefaultOutputDevice)
    }

    private static func defaultDeviceID(_ selector: AudioObjectPropertySelector) -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var id = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id
        )
        return status == noErr && id != kAudioObjectUnknown ? id : nil
    }

    /// Calls `handler` on the main queue whenever devices are added or removed,
    /// or the default input or output changes. The listeners live as long as the app.
    static func observeChanges(_ handler: @escaping @Sendable () -> Void) {
        for selector in [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultInputDevice, kAudioHardwarePropertyDefaultOutputDevice] {
            var address = AudioObjectPropertyAddress(
                mSelector: selector,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectAddPropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject), &address, DispatchQueue.main
            ) { @Sendable _, _ in handler() }
        }
    }

    // MARK: Private

    // MARK: Input volume (the mic's gain, as in System Settings → Sound)

    /// The elements whose input volume can be set: the master if the device
    /// has one, otherwise each channel.
    private static func volumeElements(of id: AudioDeviceID) -> [AudioObjectPropertyElement] {
        func settable(_ element: AudioObjectPropertyElement) -> Bool {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar,
                mScope: kAudioDevicePropertyScopeInput,
                mElement: element
            )
            guard AudioObjectHasProperty(id, &address) else { return false }
            var isSettable: DarwinBoolean = false
            return AudioObjectIsPropertySettable(id, &address, &isSettable) == noErr && isSettable.boolValue
        }
        if settable(kAudioObjectPropertyElementMain) { return [kAudioObjectPropertyElementMain] }
        let channels = channelCount(of: id, scope: kAudioDevicePropertyScopeInput)
        guard channels > 0 else { return [] }
        return (1...UInt32(channels)).filter(settable)
    }

    /// The mic's input volume, 0...1, or nil if this device doesn't let apps set it.
    static func inputVolume(of id: AudioDeviceID) -> Float? {
        guard let element = volumeElements(of: id).first else { return nil }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: element
        )
        var value: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    /// Calls `handler` on the main queue whenever the mic's input volume
    /// changes, here or in System Settings. Returns a token for `stopObserving`.
    static func observeInputVolume(of id: AudioDeviceID, _ handler: @escaping @Sendable () -> Void) -> VolumeObservation {
        let block: AudioObjectPropertyListenerBlock = { _, _ in handler() }
        let elements = volumeElements(of: id)
        for element in elements {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar,
                mScope: kAudioDevicePropertyScopeInput,
                mElement: element
            )
            AudioObjectAddPropertyListenerBlock(id, &address, .main, block)
        }
        return VolumeObservation(device: id, elements: elements, block: block)
    }

    static func stopObserving(_ observation: VolumeObservation) {
        for element in observation.elements {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar,
                mScope: kAudioDevicePropertyScopeInput,
                mElement: element
            )
            AudioObjectRemovePropertyListenerBlock(observation.device, &address, .main, observation.block)
        }
    }

    /// Sets the mic's input volume, 0...1.
    static func setInputVolume(_ volume: Float, of id: AudioDeviceID) {
        var value = Float32(min(max(volume, 0), 1))
        for element in volumeElements(of: id) {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar,
                mScope: kAudioDevicePropertyScopeInput,
                mElement: element
            )
            AudioObjectSetPropertyData(id, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &value)
        }
    }

    private static func allDeviceIDs() -> [AudioDeviceID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else {
            return []
        }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else {
            return []
        }
        return ids
    }

    private static func channelCount(of id: AudioDeviceID, scope: AudioObjectPropertyScope) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 else {
            return 0
        }
        let raw = UnsafeMutableRawPointer.allocate(
            byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private static func stringProperty(_ selector: AudioObjectPropertySelector, of id: AudioObjectID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &value) { pointer in
            AudioObjectGetPropertyData(id, &address, 0, nil, &size, pointer)
        }
        guard status == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }
}

struct VolumeObservation {
    let device: AudioDeviceID
    let elements: [AudioObjectPropertyElement]
    let block: AudioObjectPropertyListenerBlock
}
