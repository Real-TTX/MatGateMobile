import Accelerate
import CoreMedia
import Foundation
import MatRemoteCore
import VideoToolbox

/// The picture of a session on Matgate as H.264 ("screen.video", what Matgate's own page in the browser gets): Annex B, one access unit a picture,
/// no picture waits for a later one. Decoded by VideoToolbox into the Framebuffer at once, on the thread that reads the socket: the answer to
/// Matgate ("screen.ack") goes when the picture is there, which paces Matgate. Not thread safe - one reader uses it.
final class VideoPicture {
    static let format = "h264"

    enum Outcome: Equatable {
        /// Drawn into the framebuffer.
        case shown
        /// Not to be decoded without a key picture (the first one is missing, or the decoder was lost: iOS takes it from an app in the background).
        case needsKey
    }

    private var session: VTDecompressionSession?
    private var description: CMVideoFormatDescription?
    private var parameterSets: [[UInt8]] = []

    deinit { reset() }

    /// Forgets the decoder: the next picture has to be a key picture.
    func reset() {
        if let session { VTDecompressionSessionInvalidate(session) }
        session = nil
        description = nil
        parameterSets = []
    }

    /// `width` x `height`: the size Matgate encoded; the framebuffer has the size of the remote desktop, the same but where Matgate made the
    /// picture smaller.
    func decode(_ payload: [UInt8], width: Int, height: Int, into framebuffer: Framebuffer) -> Outcome {
        var pictures: [UInt8] = []
        pictures.reserveCapacity(payload.count + 16)
        var sets: [[UInt8]] = []
        for unit in Self.units(payload) {
            switch payload[unit.lowerBound] & 0x1F {
            case 7, 8:
                sets.append(Array(payload[unit]))
            case 1, 5:
                // AVCC: the length in front instead of a start code
                let count = UInt32(unit.count)
                pictures.append(contentsOf: [UInt8(count >> 24), UInt8(count >> 16 & 0xFF), UInt8(count >> 8 & 0xFF), UInt8(count & 0xFF)])
                pictures.append(contentsOf: payload[unit])
            default:
                break
            }
        }
        if !sets.isEmpty, sets != parameterSets || session == nil {
            reset()
            guard open(sets) else {
                reset()
                return .needsKey
            }
        }
        guard let session, let description, !pictures.isEmpty, let sample = Self.sample(pictures, description) else { return .needsKey }

        var image: CVImageBuffer?
        // without the asynchronous flag the handler runs before the call returns
        let status = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [], infoFlagsOut: nil) { status, _, buffer, _, _ in
            if status == noErr { image = buffer }
        }
        guard status == noErr, let image, Self.draw(image, width: width, height: height, into: framebuffer) else {
            reset()
            return .needsKey
        }
        return .shown
    }

    private func open(_ sets: [[UInt8]]) -> Bool {
        guard sets.contains(where: { $0[0] & 0x1F == 7 }), sets.contains(where: { $0[0] & 0x1F == 8 }) else { return false }
        // one block for all of them: the pointers have to live through the call
        let joined = sets.flatMap { $0 }
        var made: CMVideoFormatDescription?
        let status: OSStatus = joined.withUnsafeBufferPointer { bytes in
            var pointers: [UnsafePointer<UInt8>] = []
            var offset = 0
            for set in sets {
                pointers.append(bytes.baseAddress! + offset)
                offset += set.count
            }
            return CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: nil, parameterSetCount: sets.count, parameterSetPointers: pointers,
                                                                       parameterSetSizes: sets.map(\.count), nalUnitHeaderLength: 4,
                                                                       formatDescriptionOut: &made)
        }
        guard status == noErr, let made else { return false }
        let attributes = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA] as CFDictionary
        var session: VTDecompressionSession?
        guard VTDecompressionSessionCreate(allocator: nil, formatDescription: made, decoderSpecification: nil, imageBufferAttributes: attributes,
                                           outputCallback: nil, decompressionSessionOut: &session) == noErr, let session else { return false }
        VTSessionSetProperty(session, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        self.session = session
        description = made
        parameterSets = sets
        return true
    }

    private static func sample(_ bytes: [UInt8], _ description: CMVideoFormatDescription) -> CMSampleBuffer? {
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes.count, blockAllocator: nil,
                                                 customBlockSource: nil, offsetToData: 0, dataLength: bytes.count,
                                                 flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == noErr, let block,
              CMBlockBufferReplaceDataBytes(with: bytes, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes.count) == noErr
        else { return nil }
        var sample: CMSampleBuffer?
        var size = bytes.count
        guard CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: description, sampleCount: 1, sampleTimingEntryCount: 0,
                                        sampleTimingArray: nil, sampleSizeEntryCount: 1, sampleSizeArray: &size,
                                        sampleBufferOut: &sample) == noErr else { return nil }
        return sample
    }

    private static func draw(_ image: CVImageBuffer, width: Int, height: Int, into framebuffer: Framebuffer) -> Bool {
        guard CVPixelBufferLockBaseAddress(image, .readOnly) == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(image) else { return false }
        let stride = CVPixelBufferGetBytesPerRow(image)
        // a decoder may hand over whole blocks of 16: what is beyond the encoded size is no picture
        let shownWidth = width > 0 ? min(width, CVPixelBufferGetWidth(image)) : CVPixelBufferGetWidth(image)
        let shownHeight = height > 0 ? min(height, CVPixelBufferGetHeight(image)) : CVPixelBufferGetHeight(image)
        let size = framebuffer.size
        if size.isEmpty { return false }
        if size.width == shownWidth && size.height == shownHeight {
            framebuffer.blit(UnsafeRawBufferPointer(start: base, count: stride * shownHeight), sourceStride: stride,
                             to: PixelRect(x: 0, y: 0, width: shownWidth, height: shownHeight))
            return true
        }
        return framebuffer.withLockedPixels { pixels, targetStride, size -> Bool in
            guard let pixels else { return false }
            var source = vImage_Buffer(data: base, height: vImagePixelCount(shownHeight), width: vImagePixelCount(shownWidth), rowBytes: stride)
            var target = vImage_Buffer(data: pixels, height: vImagePixelCount(size.height), width: vImagePixelCount(size.width), rowBytes: targetStride)
            guard vImageScale_ARGB8888(&source, &target, nil, vImage_Flags(kvImageNoFlags)) == kvImageNoError else { return false }
            framebuffer.markDirtyLocked(PixelRect(x: 0, y: 0, width: size.width, height: size.height))
            return true
        }
    }

    /// The NAL units of an Annex B stream (after 00 00 01 or 00 00 00 01), without the zeros behind them; never an empty one.
    static func units(_ bytes: [UInt8]) -> [Range<Int>] {
        var units: [Range<Int>] = []
        bytes.withUnsafeBufferPointer { bytes in
            var start = -1
            func close(_ end: Int) {
                guard start >= 0 else { return }
                var end = end
                while end > start, bytes[end - 1] == 0 { end -= 1 }
                if end > start { units.append(start..<end) }
            }
            var index = 0
            while index + 2 < bytes.count {
                if bytes[index + 2] > 1 {
                    index += 3
                } else if bytes[index] == 0, bytes[index + 1] == 0, bytes[index + 2] == 1 {
                    close(index)
                    start = index + 3
                    index += 3
                } else {
                    index += 1
                }
            }
            close(bytes.count)
        }
        return units
    }
}
