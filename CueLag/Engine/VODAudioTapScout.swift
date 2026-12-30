import AVFoundation
import CoreMedia
import Foundation
import MediaToolbox

/// Silent, ahead-of-playback AVPlayer + MTAudioProcessingTap used for regular progressive MP4/M4A VODs.
/// Extracts real-time hardware-decoded PCM straight from remote HTTP media (zero full-file download),
/// silences its own speaker output inside the tap, resamples to 16kHz Int16 mono PCM, and emits 100ms chunks.
final class VODAudioTapScout {
    private final class TapContext {
        var sampleRate: Double = 44100.0
        var channels: Int = 2
        var isNonInterleaved: Bool = true
        let processingQueue = DispatchQueue(label: "com.cuelag.vodtap.resample", qos: .userInitiated)
        let generationLock = NSLock()
        var seekGeneration: UInt64 = 0
        var pcmAccumulator = Data()
        var fractionalPosition: Double = 0.0
        var lastSample: Float = 0.0
        var currentSecondsProvider: (() -> Double)?
        var onPCMChunk: ((Data, Double) -> Void)?

        func currentGeneration() -> UInt64 {
            generationLock.lock()
            defer { generationLock.unlock() }
            return seekGeneration
        }

        func resetForSeek() {
            generationLock.lock()
            seekGeneration &+= 1
            generationLock.unlock()

            processingQueue.async { [weak self] in
                guard let self else { return }
                self.pcmAccumulator.removeAll(keepingCapacity: true)
                self.fractionalPosition = 0.0
                self.lastSample = 0.0
            }
        }

        func handleAudioBuffer(monoFloatSamples: [Float]) {
            guard !monoFloatSamples.isEmpty else { return }
            let srcRate = sampleRate
            let capturedGen = currentGeneration()
            processingQueue.async { [weak self] in
                guard let self, self.currentGeneration() == capturedGen else { return }
                let targetRate = 16000.0
                let ratio = srcRate / targetRate
                guard ratio > 0 else { return }

                var pos = max(0.0, self.fractionalPosition)
                let count = monoFloatSamples.count
                var outInt16: [Int16] = []
                outInt16.reserveCapacity(Int(Double(count) / ratio) + 4)

                while pos < Double(count) {
                    let idx0 = Int(pos)
                    let frac = Float(pos - Double(idx0))
                    let s0 = (idx0 >= 0 && idx0 < count) ? monoFloatSamples[idx0] : self.lastSample
                    let s1 = (idx0 + 1) < count ? monoFloatSamples[idx0 + 1] : s0
                    let interpolated = s0 + (s1 - s0) * frac
                    let clamped = max(-1.0, min(1.0, interpolated))
                    outInt16.append(Int16(clamped * 32767.0))
                    pos += ratio
                }

                self.fractionalPosition = pos - Double(count)
                if let last = monoFloatSamples.last {
                    self.lastSample = last
                }

                if !outInt16.isEmpty {
                    outInt16.withUnsafeBufferPointer { buf in
                        if let base = buf.baseAddress {
                            self.pcmAccumulator.append(UnsafeBufferPointer(start: base, count: buf.count))
                        }
                    }
                }

                let chunkSize = 3200 // 100ms at 16kHz 16-bit mono
                while self.pcmAccumulator.count >= chunkSize {
                    guard self.currentGeneration() == capturedGen else {
                        self.pcmAccumulator.removeAll(keepingCapacity: true)
                        return
                    }
                    let chunk = self.pcmAccumulator.prefix(chunkSize)
                    self.pcmAccumulator.removeFirst(chunkSize)
                    let sec = self.currentSecondsProvider?() ?? 0
                    self.onPCMChunk?(Data(chunk), sec)
                }
            }
        }
    }

    private var scoutPlayer: AVPlayer?
    private var scoutItem: AVPlayerItem?
    private var tapContext: TapContext?
    private let timeLock = NSLock()
    private var cachedCurrentSeconds: Double = 0
    private var timeObserver: Any?

    func start(
        url: URL,
        headers: [String: String],
        startAtSeconds: Double,
        onPCMChunk: @escaping (Data, Double) -> Void
    ) async throws {
        stop()

        let asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard let audioTrack = audioTracks.first else {
            throw AudioExtractorError.noAudioTrack
        }

        let context = TapContext()
        context.onPCMChunk = onPCMChunk
        context.currentSecondsProvider = { [weak self] in
            self?.currentPlaybackSeconds() ?? 0
        }
        self.tapContext = context

        let retainedContext = Unmanaged.passRetained(context).toOpaque()

        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: retainedContext,
            init: { _, clientInfo, tapStorageOut in
                tapStorageOut.pointee = clientInfo
            },
            finalize: { tap in
                let storage = MTAudioProcessingTapGetStorage(tap)
                Unmanaged<TapContext>.fromOpaque(storage).release()
            },
            prepare: { tap, _, processingFormat in
                let storage = MTAudioProcessingTapGetStorage(tap)
                let ctx = Unmanaged<TapContext>.fromOpaque(storage).takeUnretainedValue()
                let asbd = processingFormat.pointee
                ctx.sampleRate = asbd.mSampleRate > 0 ? asbd.mSampleRate : 44100.0
                ctx.channels = max(1, Int(asbd.mChannelsPerFrame))
                ctx.isNonInterleaved = (asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0
            },
            unprepare: { _ in },
            process: { tap, numberFrames, _, bufferListInOut, numberFramesOut, flagsOut in
                let status = MTAudioProcessingTapGetSourceAudio(
                    tap,
                    numberFrames,
                    bufferListInOut,
                    flagsOut,
                    nil,
                    numberFramesOut
                )
                guard status == noErr else { return }

                let frameCount = Int(numberFramesOut.pointee)
                guard frameCount > 0 else { return }

                let storage = MTAudioProcessingTapGetStorage(tap)
                let ctx = Unmanaged<TapContext>.fromOpaque(storage).takeUnretainedValue()

                let abl = UnsafeMutableAudioBufferListPointer(bufferListInOut)
                var mono = [Float](repeating: 0, count: frameCount)

                if ctx.isNonInterleaved {
                    let bufCount = abl.count
                    if bufCount > 0 {
                        let scale = 1.0 / Float(bufCount)
                        for buf in abl {
                            guard let raw = buf.mData else { continue }
                            let floatPtr = raw.assumingMemoryBound(to: Float.self)
                            let available = min(frameCount, Int(buf.mDataByteSize) / MemoryLayout<Float>.size)
                            for i in 0..<available {
                                mono[i] += floatPtr[i] * scale
                            }
                            // Silence speaker output while keeping hardware audio graph running!
                            memset(raw, 0, Int(buf.mDataByteSize))
                        }
                    }
                } else if let firstBuf = abl.first, let raw = firstBuf.mData {
                    let ch = max(1, Int(firstBuf.mNumberChannels))
                    let floatPtr = raw.assumingMemoryBound(to: Float.self)
                    let totalFloats = Int(firstBuf.mDataByteSize) / MemoryLayout<Float>.size
                    let availableFrames = min(frameCount, totalFloats / ch)
                    let scale = 1.0 / Float(ch)
                    for f in 0..<availableFrames {
                        var sum: Float = 0
                        for c in 0..<ch {
                            sum += floatPtr[f * ch + c]
                        }
                        mono[f] = sum * scale
                    }
                    memset(raw, 0, Int(firstBuf.mDataByteSize))
                }

                ctx.handleAudioBuffer(monoFloatSamples: mono)
            }
        )

        var tapRef: MTAudioProcessingTap?
        let createStatus = MTAudioProcessingTapCreate(
            kCFAllocatorDefault,
            &callbacks,
            kMTAudioProcessingTapCreationFlag_PreEffects,
            &tapRef
        )

        guard createStatus == noErr, let createdTap = tapRef else {
            Unmanaged<TapContext>.fromOpaque(retainedContext).release()
            throw AudioExtractorError.readerFailed("MTAudioProcessingTapCreate 失敗 (\(createStatus))")
        }

        let inputParams = AVMutableAudioMixInputParameters(track: audioTrack)
        inputParams.audioTapProcessor = createdTap

        let audioMix = AVMutableAudioMix()
        audioMix.inputParameters = [inputParams]

        let item = AVPlayerItem(asset: asset)
        item.audioMix = audioMix
        self.scoutItem = item

        let player = AVPlayer(playerItem: item)
        player.automaticallyWaitsToMinimizeStalling = true
        player.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
        player.volume = 1.0 // Must stay non-zero so CoreAudio invokes the tap; audio is zeroed inside tap
        self.scoutPlayer = player

        if startAtSeconds > 0 {
            let target = CMTime(seconds: startAtSeconds, preferredTimescale: 600)
            await player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
            setCurrentPlaybackSeconds(startAtSeconds)
        } else {
            setCurrentPlaybackSeconds(0)
        }

        let interval = CMTime(seconds: 0.1, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] cmTime in
            let s = cmTime.seconds
            if s.isFinite && s >= 0 {
                self?.setCurrentPlaybackSeconds(s)
            }
        }

        player.play()
    }

    func pause() {
        scoutPlayer?.pause()
    }

    func resume() {
        scoutPlayer?.play()
    }

    func setRate(_ rate: Float) {
        guard let p = scoutPlayer else { return }
        if abs(p.rate - rate) > 0.02 {
            p.rate = rate
        }
    }

    func seek(toSeconds seconds: Double) {
        let clamped = max(0, seconds)
        tapContext?.resetForSeek()
        let target = CMTime(seconds: clamped, preferredTimescale: 600)
        setCurrentPlaybackSeconds(clamped)
        scoutPlayer?.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func currentPlaybackSeconds() -> Double {
        timeLock.lock()
        defer { timeLock.unlock() }
        return cachedCurrentSeconds
    }

    private func setCurrentPlaybackSeconds(_ seconds: Double) {
        timeLock.lock()
        cachedCurrentSeconds = seconds
        timeLock.unlock()
    }

    func stop() {
        if let obs = timeObserver {
            scoutPlayer?.removeTimeObserver(obs)
            timeObserver = nil
        }
        scoutPlayer?.pause()
        scoutPlayer?.replaceCurrentItem(with: nil)
        scoutPlayer = nil
        scoutItem = nil
        tapContext?.onPCMChunk = nil
        tapContext = nil
        setCurrentPlaybackSeconds(0)
    }
}
