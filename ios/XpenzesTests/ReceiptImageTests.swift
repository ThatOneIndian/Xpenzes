import Testing
import UIKit
@testable import Xpenzes

/// Receipt photos must come out at real pixel sizes, not multiplied by the screen scale
/// (the receipts bucket rejects files over 5 MB).
@Suite("Receipt image sizing")
struct ReceiptImageTests {
    /// A solid image with the given *pixel* size and point scale.
    private func image(width: Int, height: Int, scale: CGFloat = 1, orientation: UIImage.Orientation = .up) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let base = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        return UIImage(cgImage: base.cgImage!, scale: scale, orientation: orientation)
    }

    private func pixelSize(_ jpeg: Data?) throws -> CGSize {
        let decoded = try #require(jpeg.flatMap(UIImage.init(data:)))
        let cg = try #require(decoded.cgImage)
        return CGSize(width: cg.width, height: cg.height)
    }

    @Test func largePhotoIsCappedAt2000PixelsOnTheLongSide() throws {
        #expect(try pixelSize(image(width: 4032, height: 3024).receiptJPEG()) == CGSize(width: 2000, height: 1500))
    }

    @Test func portraitPhotoCapsItsHeight() throws {
        #expect(try pixelSize(image(width: 3024, height: 4032).receiptJPEG()) == CGSize(width: 1500, height: 2000))
    }

    @Test func smallPhotoIsNotUpscaled() throws {
        #expect(try pixelSize(image(width: 800, height: 600).receiptJPEG()) == CGSize(width: 800, height: 600))
    }

    @Test func pointScaleDoesNotMultiplyPixels() throws {
        // 1000x750 pixels at @2x = 500x375 points: still 1000x750 pixels out.
        #expect(try pixelSize(image(width: 1000, height: 750, scale: 2).receiptJPEG()) == CGSize(width: 1000, height: 750))
    }

    @Test func normalizingKeepsThePixelCount() throws {
        let rotated = image(width: 400, height: 300, orientation: .right)  // displays as 300x400
        let cg = try #require(rotated.normalizedUp().cgImage)
        #expect(CGSize(width: cg.width, height: cg.height) == CGSize(width: 300, height: 400))
    }

    @Test func jpegFitsTheBucketLimit() throws {
        let jpeg = try #require(image(width: 4032, height: 3024).receiptJPEG())
        #expect(jpeg.count < 5 * 1024 * 1024)
    }
}
