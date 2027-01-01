import AVFoundation
import CommonCrypto
import CoreMedia
import Foundation

/// RFC 8216 AES-128-CBC HLS segment decryptor (used by Weverse Live `live-aes` streams).
enum HLSAES128Decryptor {
    static func decrypt(data: Data, key: Data, ivHex: String?, sequence: Int) throws -> Data {
        guard key.count == kCCKeySizeAES128 else {
            throw AudioExtractorError.readerFailed("AES-128 金鑰長度異常（\(key.count) bytes）")
        }
        let iv = buildIV(ivHex: ivHex, sequence: sequence)
        var outLength = 0
        var outData = Data(count: data.count + kCCBlockSizeAES128)
        let outCapacity = outData.count

        let status: CCCryptorStatus = outData.withUnsafeMutableBytes { outBytes in
            data.withUnsafeBytes { inBytes in
                key.withUnsafeBytes { keyBytes in
                    iv.withUnsafeBytes { ivBytes in
                        CCCrypt(
                            CCOperation(kCCDecrypt),
                            CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionPKCS7Padding),
                            keyBytes.baseAddress, kCCKeySizeAES128,
                            ivBytes.baseAddress,
                            inBytes.baseAddress, data.count,
                            outBytes.baseAddress, outCapacity,
                            &outLength
                        )
                    }
                }
            }
        }

        guard status == kCCSuccess, outLength > 0 else {
            throw AudioExtractorError.readerFailed("AES-128 解密失敗（CCCrypt status=\(status)）")
        }
        outData.count = outLength
        return outData
    }

    private static func buildIV(ivHex: String?, sequence: Int) -> Data {
        if let hex = ivHex, !hex.isEmpty {
            let padded = hex.count < 32 ? String(repeating: "0", count: 32 - hex.count) + hex : String(hex.suffix(32))
            var bytes = [UInt8]()
            bytes.reserveCapacity(16)
            var idx = padded.startIndex
            for _ in 0..<16 {
                let next = padded.index(idx, offsetBy: 2)
                let byte = UInt8(padded[idx..<next], radix: 16) ?? 0
                bytes.append(byte)
                idx = next
            }
            return Data(bytes)
        }
        // RFC 8216 Section 5.2: default IV is 16-byte big-endian media sequence number
        var iv = Data(count: 16)
        var bigEndianSeq = UInt64(max(0, sequence)).bigEndian
        withUnsafeBytes(of: &bigEndianSeq) { seqBytes in
            iv.replaceSubrange(8..<16, with: seqBytes)
        }
        return iv
    }
}

struct DecodedAudioSegment {
    let pcm16kMonoData: Data
    let startPTS90k: UInt64?
    let durationSeconds: Double
}

enum AudioExtractorError: LocalizedError {
    case noAudioTrack
    case readerFailed(String)
    case emptyAudio

    var errorDescription: String? {
        switch self {
        case .noAudioTrack: return "找不到音訊軌"
        case .readerFailed(let msg): return "音訊解碼失敗：\(msg)"
        case .emptyAudio: return "切片內無有效音訊資料"
        }
    }
}

/// Decodes either MPEG-TS (.ts) or Fragmented MP4 (.m4s/.mp4 + init.mp4) HLS segments
/// into 16kHz 16-bit Little-Endian Mono PCM while preserving exact 90kHz PTS timing.
enum AudioExtractor {
    static func extractPCM16kMono(
        segmentData: Data,
        initSegmentData: Data?,
        fallbackDuration: Double
    ) async throws -> DecodedAudioSegment {
        if MPEGTSDemuxer.isMPEGTS(segmentData) {
            let demuxed = MPEGTSDemuxer.extractAudio(from: segmentData)
            guard !demuxed.adtsData.isEmpty else {
                throw AudioExtractorError.emptyAudio
            }
            let pcm = try await decodeFileToPCM16kMono(data: demuxed.adtsData, fileExtension: "aac")
            let dur = pcm.isEmpty ? fallbackDuration : Double(pcm.count) / 32000.0
            return DecodedAudioSegment(
                pcm16kMonoData: pcm,
                startPTS90k: demuxed.firstPTS90k,
                durationSeconds: dur
            )
        } else {
            // Fragmented MP4 (CMAF) or standalone MP4/M4A/AAC
            var combined = Data()
            if let initSegmentData {
                combined.reserveCapacity(initSegmentData.count + segmentData.count)
                combined.append(initSegmentData)
                combined.append(segmentData)
            } else {
                combined = segmentData
            }

            let pts90k = parseFMP4StartPTS90k(initData: initSegmentData, mediaData: segmentData)
            let ext = looksLikeADTS(combined) ? "aac" : "mp4"
            let pcm = try await decodeFileToPCM16kMono(data: combined, fileExtension: ext)
            let dur = pcm.isEmpty ? fallbackDuration : Double(pcm.count) / 32000.0
            return DecodedAudioSegment(
                pcm16kMonoData: pcm,
                startPTS90k: pts90k,
                durationSeconds: dur
            )
        }
    }

    private static func looksLikeADTS(_ data: Data) -> Bool {
        guard data.count >= 2 else { return false }
        let b0 = data[data.startIndex]
        let b1 = data[data.startIndex + 1]
        return b0 == 0xFF && (b1 & 0xF0) == 0xF0
    }

    private static func decodeFileToPCM16kMono(data: Data, fileExtension: String) async throws -> Data {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("cuelag_\(UUID().uuidString).\(fileExtension)")

        try data.write(to: tempURL, options: .atomic)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        do {
            return try await decodeWithAVAssetReader(fileURL: tempURL)
        } catch {
            // Fallback to AVAudioFile + AVAudioConverter (handles raw ADTS .aac reliably if AVAssetReader rejects -11828)
            return try decodeWithAVAudioFile(fileURL: tempURL)
        }
    }

    private static func decodeWithAVAudioFile(fileURL: URL) throws -> Data {
        let audioFile = try AVAudioFile(forReading: fileURL)
        let inputFormat = audioFile.processingFormat
        guard let outputFormat = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: 16000,
            channels: 1,
            interleaved: true
        ) else {
            throw AudioExtractorError.readerFailed("Cannot build 16kHz output format")
        }
        guard let converter = AVAudioConverter(from: inputFormat, to: outputFormat) else {
            throw AudioExtractorError.readerFailed("Cannot create AVAudioConverter")
        }

        let inputFrameCap: AVAudioFrameCount = 8192
        var result = Data()
        var reachedEOF = false

        while !reachedEOF {
            let ratio = outputFormat.sampleRate / max(1.0, inputFormat.sampleRate)
            let outCap = AVAudioFrameCount(Double(inputFrameCap) * ratio) + 64
            guard let outBuf = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: outCap) else { break }

            var convertError: NSError?
            let inputBlock: AVAudioConverterInputBlock = { _, outStatus in
                if reachedEOF {
                    outStatus.pointee = .endOfStream
                    return nil
                }
                guard let inBuf = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: inputFrameCap) else {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                do {
                    try audioFile.read(into: inBuf)
                    if inBuf.frameLength == 0 {
                        reachedEOF = true
                        outStatus.pointee = .endOfStream
                        return nil
                    }
                    outStatus.pointee = .haveData
                    return inBuf
                } catch {
                    reachedEOF = true
                    outStatus.pointee = .endOfStream
                    return nil
                }
            }

            let status = converter.convert(to: outBuf, error: &convertError, withInputFrom: inputBlock)
            if status == .error {
                throw convertError ?? AudioExtractorError.readerFailed("AVAudioConverter error")
            }
            if outBuf.frameLength > 0, let int16Ptr = outBuf.int16ChannelData?[0] {
                let byteCount = Int(outBuf.frameLength) * MemoryLayout<Int16>.size
                result.append(Data(bytes: int16Ptr, count: byteCount))
            }
            if status == .endOfStream {
                break
            }
        }
        return result
    }

    private static func decodeWithAVAssetReader(fileURL: URL) async throws -> Data {
        let asset = AVURLAsset(url: fileURL)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard let audioTrack = audioTracks.first else {
            throw AudioExtractorError.noAudioTrack
        }

        let reader = try AVAssetReader(asset: asset)
        let outputSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 16000,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]

        let trackOutput = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: outputSettings)
        trackOutput.alwaysCopiesSampleData = false

        guard reader.canAdd(trackOutput) else {
            throw AudioExtractorError.readerFailed("Cannot add AVAssetReaderTrackOutput")
        }
        reader.add(trackOutput)

        guard reader.startReading() else {
            throw AudioExtractorError.readerFailed(reader.error?.localizedDescription ?? "startReading failed")
        }

        var pcmData = Data()
        while reader.status == .reading {
            guard let sampleBuffer = trackOutput.copyNextSampleBuffer() else { break }
            guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { continue }

            var lengthAtOffset = 0
            var totalLength = 0
            var dataPointer: UnsafeMutablePointer<Int8>?
            let status = CMBlockBufferGetDataPointer(
                blockBuffer,
                atOffset: 0,
                lengthAtOffsetOut: &lengthAtOffset,
                totalLengthOut: &totalLength,
                dataPointerOut: &dataPointer
            )
            if status == kCMBlockBufferNoErr, let ptr = dataPointer, totalLength > 0 {
                if lengthAtOffset == totalLength {
                    pcmData.append(Data(bytes: ptr, count: totalLength))
                } else {
                    var contiguous = Data(count: totalLength)
                    contiguous.withUnsafeMutableBytes { rawBuf in
                        if let base = rawBuf.baseAddress {
                            _ = CMBlockBufferCopyDataBytes(blockBuffer, atOffset: 0, dataLength: totalLength, destination: base)
                        }
                    }
                    pcmData.append(contiguous)
                }
            }
        }

        if reader.status == .failed {
            throw AudioExtractorError.readerFailed(reader.error?.localizedDescription ?? "unknown")
        }

        return pcmData
    }

    // MARK: - Minimal ISO-BMFF (fMP4) tkhd/mdhd + tfhd/tfdt Parser for Exact 90kHz PTS

    private static func parseFMP4StartPTS90k(initData: Data?, mediaData: Data) -> UInt64? {
        let trackTimescales = initData.map(parseTrackTimescales) ?? [:]
        guard let (trackID, baseDecodeTime) = findFirstTrafTiming(in: mediaData) else {
            return nil
        }
        let timescale = trackTimescales[trackID] ?? trackTimescales.values.first ?? 48000
        guard timescale > 0 else { return nil }
        let seconds = Double(baseDecodeTime) / Double(timescale)
        return UInt64((seconds * 90000.0).rounded())
    }

    private static func parseTrackTimescales(in data: Data) -> [UInt32: UInt32] {
        let bytes = [UInt8](data)
        var map: [UInt32: UInt32] = [:]
        scanMoovForTracks(bytes: bytes, start: 0, end: bytes.count, map: &map)
        return map
    }

    private static func scanMoovForTracks(bytes: [UInt8], start: Int, end: Int, map: inout [UInt32: UInt32]) {
        var offset = start
        while offset + 8 <= end {
            guard let box = readBoxHeader(bytes: bytes, offset: offset, limit: end) else { break }
            if box.type == "moov" {
                scanMoovForTracks(bytes: bytes, start: box.payloadStart, end: box.end, map: &map)
            } else if box.type == "trak" {
                if let (tid, scale) = parseSingleTrak(bytes: bytes, start: box.payloadStart, end: box.end) {
                    map[tid] = scale
                }
            }
            offset = box.end
        }
    }

    private static func parseSingleTrak(bytes: [UInt8], start: Int, end: Int) -> (UInt32, UInt32)? {
        var trackID: UInt32?
        var timescale: UInt32?
        var offset = start
        while offset + 8 <= end {
            guard let box = readBoxHeader(bytes: bytes, offset: offset, limit: end) else { break }
            if box.type == "tkhd" {
                let p = box.payloadStart
                if p + 24 <= box.end {
                    let version = bytes[p]
                    if version == 0, p + 16 <= box.end {
                        trackID = readUInt32BE(bytes, p + 12)
                    } else if version == 1, p + 24 <= box.end {
                        trackID = readUInt32BE(bytes, p + 20)
                    }
                }
            } else if box.type == "mdia" {
                timescale = scanForMDHD(bytes: bytes, start: box.payloadStart, end: box.end)
            }
            offset = box.end
        }
        if let tid = trackID, let scale = timescale {
            return (tid, scale)
        }
        return nil
    }

    private static func scanForMDHD(bytes: [UInt8], start: Int, end: Int) -> UInt32? {
        var offset = start
        while offset + 8 <= end {
            guard let box = readBoxHeader(bytes: bytes, offset: offset, limit: end) else { break }
            if box.type == "mdhd" {
                let p = box.payloadStart
                guard p + 20 <= box.end else { break }
                let version = bytes[p]
                if version == 0, p + 16 <= box.end {
                    return readUInt32BE(bytes, p + 12)
                } else if version == 1, p + 24 <= box.end {
                    return readUInt32BE(bytes, p + 20)
                }
            }
            offset = box.end
        }
        return nil
    }

    private static func findFirstTrafTiming(in data: Data) -> (UInt32, UInt64)? {
        let bytes = [UInt8](data)
        var offset = 0
        while offset + 8 <= bytes.count {
            guard let box = readBoxHeader(bytes: bytes, offset: offset, limit: bytes.count) else { break }
            if box.type == "moof" {
                if let timing = scanMoofForTraf(bytes: bytes, start: box.payloadStart, end: box.end) {
                    return timing
                }
            }
            offset = box.end
        }
        return nil
    }

    private static func scanMoofForTraf(bytes: [UInt8], start: Int, end: Int) -> (UInt32, UInt64)? {
        var offset = start
        while offset + 8 <= end {
            guard let box = readBoxHeader(bytes: bytes, offset: offset, limit: end) else { break }
            if box.type == "traf" {
                var trackID: UInt32 = 1
                var decodeTime: UInt64?
                var inner = box.payloadStart
                while inner + 8 <= box.end {
                    guard let sub = readBoxHeader(bytes: bytes, offset: inner, limit: box.end) else { break }
                    if sub.type == "tfhd", sub.payloadStart + 8 <= sub.end {
                        trackID = readUInt32BE(bytes, sub.payloadStart + 4)
                    } else if sub.type == "tfdt", sub.payloadStart + 8 <= sub.end {
                        let version = bytes[sub.payloadStart]
                        if version == 1, sub.payloadStart + 12 <= sub.end {
                            decodeTime = readUInt64BE(bytes, sub.payloadStart + 4)
                        } else if version == 0 {
                            decodeTime = UInt64(readUInt32BE(bytes, sub.payloadStart + 4))
                        }
                    }
                    inner = sub.end
                }
                if let decodeTime {
                    return (trackID, decodeTime)
                }
            }
            offset = box.end
        }
        return nil
    }

    private struct MP4BoxHeader {
        let type: String
        let payloadStart: Int
        let end: Int
    }

    private static func readBoxHeader(bytes: [UInt8], offset: Int, limit: Int) -> MP4BoxHeader? {
        guard offset + 8 <= limit else { return nil }
        var size = Int(readUInt32BE(bytes, offset))
        let boxType = readFourCC(bytes, offset + 4)
        var headerSize = 8
        if size == 1 {
            guard offset + 16 <= limit else { return nil }
            let raw64 = readUInt64BE(bytes, offset + 8)
            guard raw64 <= UInt64(Int.max) else { return nil }
            size = Int(raw64)
            headerSize = 16
        } else if size == 0 {
            size = limit - offset
        }
        guard size >= headerSize, offset + size <= limit else { return nil }
        return MP4BoxHeader(type: boxType, payloadStart: offset + headerSize, end: offset + size)
    }

    private static func readFourCC(_ bytes: [UInt8], _ offset: Int) -> String {
        String(bytes: bytes[offset..<(offset + 4)], encoding: .ascii) ?? ""
    }

    private static func readUInt32BE(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        (UInt32(bytes[offset]) << 24) |
        (UInt32(bytes[offset + 1]) << 16) |
        (UInt32(bytes[offset + 2]) << 8) |
        UInt32(bytes[offset + 3])
    }

    private static func readUInt64BE(_ bytes: [UInt8], _ offset: Int) -> UInt64 {
        (UInt64(readUInt32BE(bytes, offset)) << 32) |
        UInt64(readUInt32BE(bytes, offset + 4))
    }
}
