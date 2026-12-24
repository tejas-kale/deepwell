import Foundation

/// Subtle audio boundary cues for blockquotes, shared by Mac narration and synced sidecar playback on iPhone/iPad.
public enum QuoteCueAudio {
    /// Subtle tempo dip applied during blockquote playback.
    public static let quoteTempoMultiplier: Float = 0.94
    /// Pause outside the quote boundary (350 ms).
    public static let outerPauseSeconds: TimeInterval = 0.35
    /// Brief breathing room between the soft chime and speech (120 ms).
    public static let innerPauseSeconds: TimeInterval = 0.12
    /// Default Fish Audio Drama 3 delivery cue applied to un-cued blockquote chunks.
    public static let fishQuoteCue = "[softly, reflective]"

    /// Soft 520 Hz Hann-windowed entry chime (80 ms, -24 dB, 44.1 kHz 16-bit mono PCM WAV).
    public static let entryChimeWAV: Data = chimeWAV(frequency: 520.0, durationMs: 80, decibels: -24.0)

    /// Soft 415 Hz Hann-windowed exit chime (80 ms, -24 dB, 44.1 kHz 16-bit mono PCM WAV).
    public static let exitChimeWAV: Data = chimeWAV(frequency: 415.0, durationMs: 80, decibels: -24.0)

    /// Generates a soft Hann-windowed sine tone wrapped in a standard 44-byte RIFF/WAVE header.
    public static func chimeWAV(
        frequency: Double,
        durationMs: Int = 80,
        decibels: Double = -24.0,
        sampleRate: UInt32 = 44_100
    ) -> Data {
        let count = max(1, Int(Double(sampleRate) * Double(max(1, durationMs)) / 1000.0))
        let amplitude = 32_767.0 * pow(10.0, decibels / 20.0)
        var pcm = Data(capacity: count * 2)
        let denom = Double(max(1, count - 1))
        for i in 0..<count {
            let window = 0.5 * (1.0 - cos(2.0 * .pi * Double(i) / denom))
            let sample = amplitude * window * sin(2.0 * .pi * frequency * Double(i) / Double(sampleRate))
            let clamped = Int16(max(-32_767.0, min(32_767.0, sample.rounded())))
            var le = clamped.littleEndian
            withUnsafeBytes(of: &le) { pcm.append(contentsOf: $0) }
        }
        return SpeechClient.wrapPCMAsWAV(pcm, sampleRate: sampleRate)
    }

    /// Ensures a Fish Audio Drama 3 blockquote chunk starts with a subtle delivery cue when none is already present.
    public static func fishSynthesisText(for text: String, isQuote: Bool) -> String {
        guard isQuote else { return text }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("[") else { return text }
        return "\(fishQuoteCue) \(trimmed)"
    }
}
