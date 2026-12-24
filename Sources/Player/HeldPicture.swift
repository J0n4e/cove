import AVFoundation
import SwiftUI

/// The last picture of a stream that is being opened again elsewhere, as a still. It holds the decoded picture only:
/// the player it came from is released at once and downloads nothing more.
struct HeldPicture: Identifiable {
    let id = UUID()
    let buffer: CVPixelBuffer

    /// The picture as a sample a display layer shows at once. Its colour information goes along, so HDR stays HDR.
    static func sample(_ buffer: CVPixelBuffer) -> CMSampleBuffer? {
        var format: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: buffer,
                                                           formatDescriptionOut: &format) == noErr, let f = format else { return nil }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: buffer,
                                                       formatDescription: f, sampleTiming: &timing,
                                                       sampleBufferOut: &sample) == noErr, let s = sample else { return nil }
        if let list = CMSampleBufferGetSampleAttachmentsArray(s, createIfNecessary: true), CFArrayGetCount(list) > 0 {
            let first = unsafeBitCast(CFArrayGetValueAtIndex(list, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(first, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return s
    }
}

/// Shows a HeldPicture where the video was, at the same size. Clicks pass through, as for the video.
struct HeldPictureView: NSViewRepresentable {
    let picture: HeldPicture
    func makeNSView(context: Context) -> HeldPictureLayerView { HeldPictureLayerView(picture.buffer) }
    func updateNSView(_ nsView: HeldPictureLayerView, context: Context) {}
}

final class HeldPictureLayerView: NSView {
    private let still = AVSampleBufferDisplayLayer()
    init(_ buffer: CVPixelBuffer) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        still.videoGravity = .resizeAspect
        layer?.addSublayer(still)
        if let s = HeldPicture.sample(buffer) { still.sampleBufferRenderer.enqueue(s) }
    }
    required init?(coder: NSCoder) { nil }
    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        still.frame = bounds
        CATransaction.commit()
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
