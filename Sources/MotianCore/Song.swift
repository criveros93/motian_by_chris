import AVFoundation

/// Un archivo de audio, con su forma de onda.
public struct Song: @unchecked Sendable {
    public static let peaksPerSecond = 25
    public let url: URL
    public let duration: Ticks
    public let peaks: [Float]       // 0...1
    let track: AVAssetTrack
    let asset: AVURLAsset
    let offset: CMTime

    public init(url: URL) async throws {
        self.url = url
        asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let t = try await asset.loadTracks(withMediaType: .audio).first
        else { throw MotianError.message("\(url.lastPathComponent): contains no audio") }
        track = t
        let range = try await t.load(.timeRange)
        offset = range.start
        duration = range.duration.ticks
        guard duration > 0 else { throw MotianError.message("\(url.lastPathComponent): is empty") }
        peaks = try await Task.detached { [asset] in try Self.readPeaks(asset, t) }.value
    }

    public func reference() -> MediaRef {
        MediaRef(path: url.path, bookmark: try? url.bookmarkData(), duration: duration)
    }

    private static func readPeaks(_ asset: AVAsset, _ track: AVAssetTrack) throws -> [Float] {
        let rate = 8000, window = rate / peaksPerSecond
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false])
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? MotianError.message("Couldn't read the audio") }
        var peaks: [Float] = [], top: Int32 = 0, count = 0
        while let sample = output.copyNextSampleBuffer() {
            guard let data = try sample.dataBuffer?.dataBytes() else { continue }
            data.withUnsafeBytes { raw in
                for v in raw.bindMemory(to: Int16.self) {
                    top = max(top, abs(Int32(v)))
                    count += 1
                    if count == window { peaks.append(Float(top) / 32768); top = 0; count = 0 }
                }
            }
        }
        if reader.status == .failed { throw reader.error ?? MotianError.message("The audio is damaged") }
        return peaks
    }
}
