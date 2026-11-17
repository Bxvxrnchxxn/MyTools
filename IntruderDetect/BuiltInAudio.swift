import CoreAudio
import Foundation

/// หาและอ่านค่าลำโพง/ไมค์ "ในตัวเครื่อง" ผ่าน Core Audio (transport type = BuiltIn)
/// Sonar ต้องใช้ของในตัวเสมอ ไม่ว่าเสียงระบบจะออกทาง AirPods หรือหูฟัง
enum BuiltInAudio {
    struct Device {
        let id: AudioDeviceID
        let name: String
        let sampleRate: Double
    }

    static var output: Device? { find(scope: kAudioObjectPropertyScopeOutput) }
    static var input: Device? { find(scope: kAudioObjectPropertyScopeInput) }

    /// ลำโพงในตัวถูกปิดเสียงอยู่ไหม (nil = อ่านไม่ได้)
    static func isMuted(_ id: AudioDeviceID) -> Bool? {
        var value: UInt32 = 0
        guard get(id, kAudioDevicePropertyMute, scope: kAudioObjectPropertyScopeOutput, &value) else { return nil }
        return value != 0
    }

    /// ระดับเสียง 0–1 (nil = อ่านไม่ได้) — บางเครื่องไม่มีค่ารวม ใช้ช่อง 1 แทน
    static func volume(_ id: AudioDeviceID) -> Float? {
        var value: Float32 = 0
        if get(id, kAudioDevicePropertyVolumeScalar, scope: kAudioObjectPropertyScopeOutput, &value) { return value }
        if get(id, kAudioDevicePropertyVolumeScalar, scope: kAudioObjectPropertyScopeOutput, element: 1, &value) { return value }
        return nil
    }

    /// ระดับเสียงเป็น dB (0 = ดังสุด) — ใช้คุม "ความดังจริง" ของ Sonar ให้คงที่ไม่ว่าผู้ใช้ตั้งระดับเสียงไว้เท่าไร
    static func volumeDB(_ id: AudioDeviceID) -> Float? {
        var value: Float32 = 0
        for element in volumeElements(id) where get(id, kAudioDevicePropertyVolumeDecibels, scope: kAudioObjectPropertyScopeOutput, element: element, &value) {
            return value
        }
        return nil
    }

    static func volumeRangeDB(_ id: AudioDeviceID) -> ClosedRange<Float>? {
        var range = AudioValueRange()
        for element in volumeElements(id) where get(id, kAudioDevicePropertyVolumeRangeDecibels, scope: kAudioObjectPropertyScopeOutput, element: element, &range) {
            return Float(range.mMinimum)...Float(range.mMaximum)
        }
        return nil
    }

    @discardableResult
    static func setVolumeDB(_ id: AudioDeviceID, _ db: Float) -> Bool {
        var value = Float32(db)
        return volumeElements(id).reduce(false) { ok, element in
            set(id, kAudioDevicePropertyVolumeDecibels, scope: kAudioObjectPropertyScopeOutput, element: element, &value) || ok
        }
    }

    @discardableResult
    static func setMuted(_ id: AudioDeviceID, _ muted: Bool) -> Bool {
        var value: UInt32 = muted ? 1 : 0
        return set(id, kAudioDevicePropertyMute, scope: kAudioObjectPropertyScopeOutput, element: kAudioObjectPropertyElementMain, &value)
    }

    /// บางเครื่องคุมเสียงที่ค่ารวม (element 0) บางเครื่องคุมแยกช่องซ้าย/ขวา (1, 2)
    private static func volumeElements(_ id: AudioDeviceID) -> [AudioObjectPropertyElement] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeDecibels, mScope: kAudioObjectPropertyScopeOutput,
                                                 mElement: kAudioObjectPropertyElementMain)
        return AudioObjectHasProperty(id, &address) ? [kAudioObjectPropertyElementMain] : [1, 2]
    }

    // MARK: - ภายใน

    private static func find(scope: AudioObjectPropertyScope) -> Device? {
        for id in allDevices() where transportType(id) == kAudioDeviceTransportTypeBuiltIn && hasStreams(id, scope: scope) {
            return Device(id: id, name: name(id) ?? "ในตัวเครื่อง", sampleRate: sampleRate(id) ?? 48_000)
        }
        return nil
    }

    private static func allDevices() -> [AudioDeviceID] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    private static func transportType(_ id: AudioDeviceID) -> UInt32 {
        var value: UInt32 = 0
        _ = get(id, kAudioDevicePropertyTransportType, scope: kAudioObjectPropertyScopeGlobal, &value)
        return value
    }

    private static func hasStreams(_ id: AudioDeviceID, scope: AudioObjectPropertyScope) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: scope,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr && size > 0
    }

    private static func name(_ id: AudioDeviceID) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &name) == noErr, let name else { return nil }
        return name.takeRetainedValue() as String
    }

    private static func sampleRate(_ id: AudioDeviceID) -> Double? {
        var value: Float64 = 0
        return get(id, kAudioDevicePropertyNominalSampleRate, scope: kAudioObjectPropertyScopeGlobal, &value) ? value : nil
    }

    private static func get<T: BitwiseCopyable>(_ id: AudioDeviceID, _ selector: AudioObjectPropertySelector,
                               scope: AudioObjectPropertyScope, element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain,
                               _ value: inout T) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
        guard AudioObjectHasProperty(id, &address) else { return false }
        var size = UInt32(MemoryLayout<T>.size)
        return withUnsafeMutableBytes(of: &value) { raw in
            AudioObjectGetPropertyData(id, &address, 0, nil, &size, raw.baseAddress!) == noErr
        }
    }
}

extension BuiltInAudio {
    fileprivate static func set<T: BitwiseCopyable>(_ id: AudioDeviceID, _ selector: AudioObjectPropertySelector,
                                                    scope: AudioObjectPropertyScope, element: AudioObjectPropertyElement,
                                                    _ value: inout T) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
        var settable: DarwinBoolean = false
        guard AudioObjectHasProperty(id, &address),
              AudioObjectIsPropertySettable(id, &address, &settable) == noErr, settable.boolValue else { return false }
        let size = UInt32(MemoryLayout<T>.size)
        return withUnsafeBytes(of: &value) { raw in
            AudioObjectSetPropertyData(id, &address, 0, nil, size, raw.baseAddress!) == noErr
        }
    }
}
