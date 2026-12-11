import CoreAudio
import Foundation

public struct AudioInputDevice: Identifiable, Hashable, Sendable {
    public enum Transport: String, Sendable {
        case builtIn, usb, bluetooth, virtual, aggregate, other
    }

    public let id: AudioDeviceID
    public let uid: String
    public let name: String
    public let isDefault: Bool
    public let transport: Transport

    public init(id: AudioDeviceID, uid: String, name: String, isDefault: Bool, transport: Transport) {
        self.id = id
        self.uid = uid
        self.name = name
        self.isDefault = isDefault
        self.transport = transport
    }
}

public enum AudioDevices {
    public static func inputs() -> [AudioInputDevice] {
        devices(scope: kAudioObjectPropertyScopeInput, defaultID: defaultInputID)
    }

    public static var defaultInputID: AudioDeviceID {
        (try? AudioObjectID.system.read(kAudioHardwarePropertyDefaultInputDevice, default: AudioDeviceID(0))) ?? 0
    }

    public static var defaultOutputID: AudioDeviceID {
        (try? AudioObjectID.system.read(kAudioHardwarePropertyDefaultOutputDevice, default: AudioDeviceID(0))) ?? 0
    }

    public static func input(uid: String) -> AudioInputDevice? {
        inputs().first { $0.uid == uid }
    }

    private static func devices(scope: AudioObjectPropertyScope, defaultID: AudioDeviceID) -> [AudioInputDevice] {
        let ids = (try? AudioObjectID.system.readArray(kAudioHardwarePropertyDevices, element: AudioDeviceID(0))) ?? []
        return ids.compactMap { id in
            guard hasStreams(id, scope: scope),
                  let uid = id.readString(kAudioDevicePropertyDeviceUID),
                  let name = id.readString(kAudioObjectPropertyName) else {
                return nil
            }
            let kind = transport(of: id)
            guard kind != .virtual, kind != .aggregate else { return nil }
            return AudioInputDevice(id: id, uid: uid, name: name, isDefault: id == defaultID, transport: kind)
        }
    }

    private static func hasStreams(_ id: AudioDeviceID, scope: AudioObjectPropertyScope) -> Bool {
        var addr = audioPropertyAddress(kAudioDevicePropertyStreams, scope: scope)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr && size > 0
    }

    private static func transport(of id: AudioDeviceID) -> AudioInputDevice.Transport {
        let raw = (try? id.read(kAudioDevicePropertyTransportType, default: UInt32(0))) ?? 0
        switch raw {
        case kAudioDeviceTransportTypeBuiltIn: return .builtIn
        case kAudioDeviceTransportTypeUSB: return .usb
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: return .bluetooth
        case kAudioDeviceTransportTypeVirtual: return .virtual
        case kAudioDeviceTransportTypeAggregate: return .aggregate
        default: return .other
        }
    }
}
