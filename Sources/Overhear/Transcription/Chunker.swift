import Foundation

/// Splits one channel into the pieces the model transcribes.
///
/// The model takes at most 30 s per call, and it invents words on long silence,
/// so we only send stretches that contain sound, cut at pauses, never longer
/// than `maxChunk`. Pure logic over per-frame RMS energies, so it is unit-tested
/// without audio.
struct Chunker {
    struct Config {
        /// Length of one energy frame, in seconds (20 ms = 320 samples at 16 kHz).
        var frameSeconds: Double = 0.02
        /// Hard cap per chunk. The model's encoder window is 30 s; 28 s leaves margin.
        var maxChunk: Double = 28
        /// When a stretch is longer than `maxChunk`, cut it no earlier than this,
        /// at the quietest 300 ms between `minCutAt` and `maxChunk`.
        var minCutAt: Double = 15
        /// A frame counts as sound when its RMS exceeds both this floor and
        /// `noiseMultiplier` x the noise floor. The floor is low (about -70 dBFS) because
        /// mic gain varies a lot: a Bluetooth headset at 10% input volume puts quiet
        /// speech near -65 dBFS. The noise-relative threshold does the real work.
        var absoluteFloor: Float = 0.0003
        var noiseMultiplier: Float = 3
        /// The noise-based threshold never exceeds this (about -40 dBFS, below normal
        /// speech). Without the cap, a channel that is speech almost all the time would
        /// measure its own speech as the "noise floor" and be skipped entirely.
        var thresholdCap: Float = 0.01
        /// Pauses shorter than this stay inside one stretch (natural gaps between words).
        var bridgeGap: Double = 0.8
        /// Sound kept around each stretch so word onsets and endings are not clipped.
        var padding: Double = 0.25
        /// Neighbouring stretches are merged when the gap is at most this and the
        /// result still fits `maxChunk`: short phrases transcribe better with context.
        var mergeGap: Double = 3
        /// Stretches with less sound than this are dropped as clicks or breaths.
        var minSound: Double = 0.3
    }

    var config = Config()

    /// Returns chunk boundaries in seconds, sorted, non-overlapping.
    func chunks(energies: [Float]) -> [ClosedRange<Double>] {
        guard !energies.isEmpty else { return [] }
        let fs = config.frameSeconds
        let threshold = max(config.absoluteFloor, min(config.thresholdCap, noiseFloor(energies) * config.noiseMultiplier))
        let totalSeconds = Double(energies.count) * fs

        // 1. Raw runs of frames above threshold, as frame index ranges.
        var runs: [(start: Int, end: Int, sound: Int)] = []
        var i = 0
        while i < energies.count {
            if energies[i] > threshold {
                var j = i
                while j < energies.count && energies[j] > threshold { j += 1 }
                runs.append((i, j, j - i))
                i = j
            } else {
                i += 1
            }
        }

        // 2. Bridge short pauses.
        let bridgeFrames = Int((config.bridgeGap / fs).rounded())
        var bridged: [(start: Int, end: Int, sound: Int)] = []
        for run in runs {
            if let last = bridged.last, run.start - last.end <= bridgeFrames {
                bridged[bridged.count - 1] = (last.start, run.end, last.sound + run.sound)
            } else {
                bridged.append(run)
            }
        }

        // 3. Drop stretches with too little sound, then pad.
        let minSoundFrames = Int((config.minSound / fs).rounded())
        var stretches: [ClosedRange<Double>] = bridged
            .filter { $0.sound >= minSoundFrames }
            .map {
                max(0, Double($0.start) * fs - config.padding)...min(totalSeconds, Double($0.end) * fs + config.padding)
            }

        // 4. Split stretches longer than maxChunk at the quietest point.
        stretches = stretches.flatMap { split($0, energies: energies) }

        // 5. Merge close neighbours while they fit.
        var merged: [ClosedRange<Double>] = []
        for s in stretches {
            if let last = merged.last,
               s.lowerBound - last.upperBound <= config.mergeGap,
               s.upperBound - last.lowerBound <= config.maxChunk {
                merged[merged.count - 1] = last.lowerBound...s.upperBound
            } else if let last = merged.last, s.lowerBound < last.upperBound {
                // Padding made them overlap but they do not fit together: share the gap.
                let mid = (s.lowerBound + last.upperBound) / 2
                merged[merged.count - 1] = last.lowerBound...mid
                merged.append(mid...s.upperBound)
            } else {
                merged.append(s)
            }
        }
        return merged
    }

    /// 10th percentile of frame energies: the level of the room when nobody talks.
    func noiseFloor(_ energies: [Float]) -> Float {
        let sorted = energies.sorted()
        return sorted[min(sorted.count - 1, sorted.count / 10)]
    }

    private func split(_ range: ClosedRange<Double>, energies: [Float]) -> [ClosedRange<Double>] {
        var pieces: [ClosedRange<Double>] = []
        var start = range.lowerBound
        let fs = config.frameSeconds
        let window = max(1, Int((0.3 / fs).rounded()))
        while range.upperBound - start > config.maxChunk {
            let lo = Int(((start + config.minCutAt) / fs).rounded())
            let hi = min(energies.count - window, Int(((start + config.maxChunk) / fs).rounded()) - window)
            var bestFrame = Int(((start + config.maxChunk) / fs).rounded())
            if lo <= hi {
                var best = Float.greatestFiniteMagnitude
                var sum: Float = energies[lo..<(lo + window)].reduce(0, +)
                for f in lo...hi {
                    if f > lo { sum += energies[f + window - 1] - energies[f - 1] }
                    if sum < best {
                        best = sum
                        bestFrame = f + window / 2
                    }
                }
            }
            let cut = min(Double(bestFrame) * fs, start + config.maxChunk)
            pieces.append(start...cut)
            start = cut
        }
        pieces.append(start...range.upperBound)
        return pieces
    }
}
