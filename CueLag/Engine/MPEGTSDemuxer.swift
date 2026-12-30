import Foundation

struct MPEGTSAudioResult {
    let adtsData: Data
    let firstPTS90k: UInt64?
    let audioPID: UInt16?
}

/// Lightweight, pure-Swift 188-byte MPEG-TS demuxer focused on extracting
/// ADTS AAC elementary streams and accurate 90kHz PES Presentation Timestamps.
enum MPEGTSDemuxer {
    private static let packetSize = 188
    private static let syncByte: UInt8 = 0x47

    static func isMPEGTS(_ data: Data) -> Bool {
        guard data.count >= packetSize * 2 else {
            return data.first == syncByte
        }
        return data[data.startIndex] == syncByte &&
               data[data.startIndex + packetSize] == syncByte
    }

    static func extractAudio(from data: Data) -> MPEGTSAudioResult {
        var pmtPID: UInt16?
        var audioPID: UInt16?
        var firstPTS: UInt64?
        var rawAudioStream = Data()
        rawAudioStream.reserveCapacity(data.count / 4)

        let bytes = [UInt8](data)
        let count = bytes.count

        // Find first valid sync offset
        var offset = 0
        while offset + packetSize <= count {
            if bytes[offset] == syncByte {
                if offset + packetSize == count || bytes[offset + packetSize] == syncByte {
                    break
                }
            }
            offset += 1
        }

        // Two-pass if PMT appears mid-segment, usually PMT is in the first 3 packets
        var pesPayloads: [Data] = []
        var currentPES = Data()
        var collectingPES = false

        func flushPES() {
            guard collectingPES, !currentPES.isEmpty else {
                currentPES.removeAll(keepingCapacity: true)
                collectingPES = false
                return
            }
            if let (pts, payload) = parsePESPacket(currentPES) {
                if firstPTS == nil, let pts {
                    firstPTS = pts
                }
                if !payload.isEmpty {
                    pesPayloads.append(payload)
                }
            }
            currentPES.removeAll(keepingCapacity: true)
            collectingPES = false
        }

        while offset + packetSize <= count {
            if bytes[offset] != syncByte {
                offset += 1
                continue
            }

            let b1 = bytes[offset + 1]
            let b2 = bytes[offset + 2]
            let b3 = bytes[offset + 3]

            let payloadUnitStart = (b1 & 0x40) != 0
            let pid = (UInt16(b1 & 0x1F) << 8) | UInt16(b2)
            let adaptationFieldControl = (b3 & 0x30) >> 4
            let hasPayload = (adaptationFieldControl & 0x01) != 0
            let hasAdaptation = (adaptationFieldControl & 0x02) != 0

            var payloadStart = offset + 4
            if hasAdaptation {
                guard payloadStart < offset + packetSize else {
                    offset += packetSize
                    continue
                }
                let adaptLen = Int(bytes[payloadStart])
                payloadStart += 1 + adaptLen
            }

            let packetEnd = offset + packetSize
            guard hasPayload, payloadStart < packetEnd else {
                offset += packetSize
                continue
            }

            if pid == 0x0000 {
                // PAT
                if let foundPMTPID = parsePAT(bytes: bytes, start: payloadStart, end: packetEnd, pusi: payloadUnitStart) {
                    pmtPID = foundPMTPID
                }
            } else if let targetPMT = pmtPID, pid == targetPMT {
                // PMT
                if let foundAudioPID = parsePMTForAudioPID(bytes: bytes, start: payloadStart, end: packetEnd, pusi: payloadUnitStart) {
                    audioPID = foundAudioPID
                }
            } else if let targetAudio = audioPID, pid == targetAudio {
                if payloadUnitStart {
                    flushPES()
                    collectingPES = true
                }
                if collectingPES {
                    currentPES.append(contentsOf: bytes[payloadStart..<packetEnd])
                }
            }

            offset += packetSize
        }

        flushPES()

        for payload in pesPayloads {
            rawAudioStream.append(payload)
        }

        let validatedADTS = extractValidADTSFrames(from: rawAudioStream)
        return MPEGTSAudioResult(
            adtsData: validatedADTS.isEmpty ? rawAudioStream : validatedADTS,
            firstPTS90k: firstPTS,
            audioPID: audioPID
        )
    }

    private static func parsePAT(bytes: [UInt8], start: Int, end: Int, pusi: Bool) -> UInt16? {
        var idx = start
        if pusi {
            guard idx < end else { return nil }
            let pointerField = Int(bytes[idx])
            idx += 1 + pointerField
        }
        guard idx + 8 <= end else { return nil }
        guard bytes[idx] == 0x00 else { return nil } // PAT table_id
        let sectionLength = (Int(bytes[idx + 1] & 0x0F) << 8) | Int(bytes[idx + 2])
        let sectionEnd = min(end, idx + 3 + sectionLength - 4) // exclude CRC32
        idx += 8

        while idx + 4 <= sectionEnd {
            let programNumber = (UInt16(bytes[idx]) << 8) | UInt16(bytes[idx + 1])
            let pid = (UInt16(bytes[idx + 2] & 0x1F) << 8) | UInt16(bytes[idx + 3])
            if programNumber != 0 {
                return pid
            }
            idx += 4
        }
        return nil
    }

    private static func parsePMTForAudioPID(bytes: [UInt8], start: Int, end: Int, pusi: Bool) -> UInt16? {
        var idx = start
        if pusi {
            guard idx < end else { return nil }
            let pointerField = Int(bytes[idx])
            idx += 1 + pointerField
        }
        guard idx + 12 <= end else { return nil }
        guard bytes[idx] == 0x02 else { return nil } // PMT table_id

        let sectionLength = (Int(bytes[idx + 1] & 0x0F) << 8) | Int(bytes[idx + 2])
        let sectionEnd = min(end, idx + 3 + sectionLength - 4) // exclude CRC32
        let programInfoLength = (Int(bytes[idx + 10] & 0x0F) << 8) | Int(bytes[idx + 11])
        idx += 12 + programInfoLength

        while idx + 5 <= sectionEnd {
            let streamType = bytes[idx]
            let elementaryPID = (UInt16(bytes[idx + 1] & 0x1F) << 8) | UInt16(bytes[idx + 2])
            let esInfoLength = (Int(bytes[idx + 3] & 0x0F) << 8) | Int(bytes[idx + 4])
            // 0x0F = ADTS AAC, 0x11 = LATM AAC, 0x03/0x04 = MPEG Audio
            if streamType == 0x0F || streamType == 0x11 || streamType == 0x03 || streamType == 0x04 {
                return elementaryPID
            }
            idx += 5 + esInfoLength
        }
        return nil
    }

    private static func parsePESPacket(_ data: Data) -> (UInt64?, Data)? {
        let b = [UInt8](data)
        guard b.count >= 9 else { return nil }
        guard b[0] == 0x00 && b[1] == 0x00 && b[2] == 0x01 else { return nil }

        let ptsDtsFlags = (b[7] & 0xC0) >> 6
        let headerDataLength = Int(b[8])
        let payloadOffset = 9 + headerDataLength
        guard payloadOffset <= b.count else { return nil }

        var pts: UInt64?
        if (ptsDtsFlags & 0x02) != 0, b.count >= 14 {
            let p0 = UInt64((b[9] >> 1) & 0x07) << 30
            let p1 = UInt64(b[10]) << 22
            let p2 = UInt64((b[11] >> 1) & 0x7F) << 15
            let p3 = UInt64(b[12]) << 7
            let p4 = UInt64((b[13] >> 1) & 0x7F)
            pts = p0 | p1 | p2 | p3 | p4
        }

        return (pts, Data(b[payloadOffset..<b.count]))
    }

    /// Walks ADTS headers to discard partial leading/trailing bytes so AVAssetReader parses cleanly.
    private static func extractValidADTSFrames(from data: Data) -> Data {
        let bytes = [UInt8](data)
        let total = bytes.count
        var clean = Data()
        clean.reserveCapacity(total)

        var i = 0
        while i + 7 <= total {
            if bytes[i] == 0xFF && (bytes[i + 1] & 0xF0) == 0xF0 {
                let frameLength =
                    (Int(bytes[i + 3] & 0x03) << 11) |
                    (Int(bytes[i + 4]) << 3) |
                    (Int(bytes[i + 5] & 0xE0) >> 5)
                if frameLength >= 7 && i + frameLength <= total {
                    clean.append(contentsOf: bytes[i..<(i + frameLength)])
                    i += frameLength
                    continue
                }
            }
            i += 1
        }
        return clean
    }
}
