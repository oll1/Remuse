import CoreImage
import CoreVideo
import CryptoKit
import Foundation

/// One frame of a video. macOS converts the colors, because ffmpeg from Homebrew can't show HDR as it should look.
public struct Still: @unchecked Sendable {
    public let image: CGImage
    /// Of the picture data, to see whether two frames are the same
    public let checksum: Data

    public static func read(_ file: FileReport, at seconds: Double) async throws -> Still {
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("Remuse-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: output) }
        // DVDs have pixels that are not square
        let size = "scale=w='trunc(iw*sar/2)*2':h='trunc(ih/2)*2':out_range=tv,setsar=1"
        _ = try await ProcessRunner.output(
            Tools.locate("ffmpeg"),
            ["-nostdin", "-hide_banner", "-loglevel", "error", "-y", "-ss", String(format: "%.3f", max(0, seconds)), "-i", file.url.path, "-map", "0:v:0", "-frames:v", "1", "-vf", size, "-pix_fmt", "p010le", "-f", "rawvideo", output.path])
        let data = (try? Data(contentsOf: output)) ?? Data(), height = file.height / 2 * 2
        guard height > 0, !data.isEmpty, data.count % (height * 3) == 0 else { throw RemuxError("There is no picture at this time.") }
        return try make(data, width: data.count / (height * 3), height: height, picture: file.picture)
    }

    /// Two bytes for each value: the brightness, then the colors in half the size
    static func make(_ data: Data, width: Int, height: Int, picture: FileReport.Picture) throws -> Still {
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &made)
        guard let buffer = made else { throw RemuxError("The picture could not be shown.") }
        CVPixelBufferLockBaseAddress(buffer, [])
        data.withUnsafeBytes { source in
            var at = 0
            for plane in 0..<2 {
                guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, plane) else { continue }
                let row = CVPixelBufferGetBytesPerRowOfPlane(buffer, plane)
                for y in 0..<(plane == 0 ? height : height / 2) {
                    memcpy(base + y * row, source.baseAddress! + at, width * 2)
                    at += width * 2
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        let isWide = picture.primaries == "bt2020", isPQ = picture.transfer == "smpte2084", isHLG = picture.transfer == "arib-std-b67", isSD = height < 700 && !isWide
        for (key, value) in [
            (kCVImageBufferColorPrimariesKey, isWide ? kCVImageBufferColorPrimaries_ITU_R_2020 : kCVImageBufferColorPrimaries_ITU_R_709_2),
            (kCVImageBufferYCbCrMatrixKey, isWide ? kCVImageBufferYCbCrMatrix_ITU_R_2020 : isSD ? kCVImageBufferYCbCrMatrix_ITU_R_601_4 : kCVImageBufferYCbCrMatrix_ITU_R_709_2),
            (kCVImageBufferTransferFunctionKey, isPQ ? kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ : isHLG ? kCVImageBufferTransferFunction_ITU_R_2100_HLG : kCVImageBufferTransferFunction_ITU_R_709_2),
        ] { CVBufferSetAttachment(buffer, key, value, .shouldPropagate) }
        // The space that QuickTime uses for such a video. Core Graphics has another curve for BT.709, which would change the values.
        let attachments = CVBufferCopyAttachments(buffer, .shouldPropagate)
        let space = isPQ ? CGColorSpace(name: CGColorSpace.itur_2100_PQ) : isHLG ? CGColorSpace(name: CGColorSpace.itur_2100_HLG) : attachments.flatMap { CVImageBufferCreateColorSpaceFromAttachments($0)?.takeRetainedValue() }
        let picture = CIImage(cvPixelBuffer: buffer)
        guard let space, let image = CIContext().createCGImage(picture, from: picture.extent, format: .RGBA16, colorSpace: space) else { throw RemuxError("The picture could not be shown.") }
        return Still(image: image, checksum: Data(SHA256.hash(data: data)))
    }
}
