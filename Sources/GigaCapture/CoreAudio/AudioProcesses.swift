import CoreAudio
import Foundation

public enum AudioProcesses {
    public static func ownProcessObjectID() -> AudioObjectID? {
        objectID(for: ProcessInfo.processInfo.processIdentifier)
    }

    public static func objectID(for pid: pid_t) -> AudioObjectID? {
        var addr = audioPropertyAddress(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var qualifier = pid
        var objectID = AudioObjectID.unknown
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(
            .system,
            &addr,
            UInt32(MemoryLayout<pid_t>.size),
            &qualifier,
            &size,
            &objectID
        )
        guard status == noErr, objectID.isValid else { return nil }
        return objectID
    }
}
