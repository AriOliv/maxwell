import CoreAudio
import Foundation

/// Thin helpers over the Core Audio HAL property API.
enum CA {
    static func address(_ selector: AudioObjectPropertySelector,
                        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func value<T: BitwiseCopyable>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                         scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, default def: T) -> T {
        var addr = address(selector, scope)
        var v = def
        var size = UInt32(MemoryLayout<T>.size)
        let err = AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &v)
        return err == noErr ? v : def
    }

    static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var addr = address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let err = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(object, &addr, 0, nil, &size, $0)
        }
        guard err == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    static func objectList(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> [AudioObjectID] {
        var addr = address(selector)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    static var defaultOutputDevice: AudioObjectID {
        value(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice, default: AudioObjectID(kAudioObjectUnknown))
    }

    static func name(of device: AudioObjectID) -> String? { string(device, kAudioObjectPropertyName) }
    static func uid(of device: AudioObjectID) -> String? { string(device, kAudioDevicePropertyDeviceUID) }

    static func nominalSampleRate(of device: AudioObjectID) -> Double {
        value(device, kAudioDevicePropertyNominalSampleRate, default: Float64(0))
    }

    static func transportType(of device: AudioObjectID) -> UInt32 {
        value(device, kAudioDevicePropertyTransportType, default: UInt32(0))
    }

    static func ownProcessObject() -> AudioObjectID {
        var addr = address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var pid = getpid()
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr,
                                   UInt32(MemoryLayout<pid_t>.size), &pid, &size, &object)
        return object
    }

    /// True when some process other than us is currently sending audio out.
    static func othersArePlaying(except own: AudioObjectID) -> Bool {
        objectList(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList).contains { proc in
            proc != own && value(proc, kAudioProcessPropertyIsRunningOutput, default: UInt32(0)) != 0
        }
    }

    static func describe(_ status: OSStatus) -> String {
        let n = UInt32(bitPattern: status)
        let chars = [24, 16, 8, 0].map { UInt8((n >> $0) & 0xFF) }
        if chars.allSatisfy({ $0 >= 32 && $0 < 127 }) {
            return "'\(String(decoding: chars, as: UTF8.self))' (\(status))"
        }
        return "\(status)"
    }
}

struct CoreAudioError: LocalizedError {
    let step: String
    let status: OSStatus
    var errorDescription: String? { "\(step) failed: \(CA.describe(status))" }
}

@discardableResult
func caCheck(_ status: OSStatus, _ step: String) throws -> OSStatus {
    guard status == noErr else { throw CoreAudioError(step: step, status: status) }
    return status
}
