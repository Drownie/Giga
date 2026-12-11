import AVFoundation
import Foundation

public enum AudioLevel {
    // RMS of the first channel mapped from -50...0 dBFS onto 0...1.
    public static func normalized(_ buffer: AVAudioPCMBuffer) -> Float {
        let frames = Int(buffer.frameLength)
        guard frames > 0 else { return 0 }
        let rms = computeRMS(buffer, frames: frames)
        guard rms > 0 else { return 0 }
        let decibels = 20 * log10(rms)
        return max(0, min(1, (decibels + 50) / 50))
    }

    private static func computeRMS(_ buffer: AVAudioPCMBuffer, frames: Int) -> Float {
        var sum: Float = 0
        if let data = buffer.floatChannelData {
            let samples = data[0]
            let stride = buffer.format.isInterleaved ? Int(buffer.format.channelCount) : 1
            for index in 0..<frames {
                let sample = samples[index * stride]
                sum += sample * sample
            }
            return (sum / Float(frames)).squareRoot()
        }
        if let data = buffer.int16ChannelData {
            let samples = data[0]
            let stride = buffer.format.isInterleaved ? Int(buffer.format.channelCount) : 1
            for index in 0..<frames {
                let sample = Float(samples[index * stride]) / Float(Int16.max)
                sum += sample * sample
            }
            return (sum / Float(frames)).squareRoot()
        }
        return 0
    }
}
