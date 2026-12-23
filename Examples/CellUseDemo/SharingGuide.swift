import SwiftUI
import ImageIO

struct SharingGuide: View {
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.dismiss) private var dismiss
    @State private var replay = UUID()
    let proceed: (() -> Void)?
    var body: some View {
        GeometryReader { geo in
            ScrollView {
                VStack(spacing: 18) {
                    Spacer(minLength: 0)
                    if !reduced, !voiceOver, let url = Bundle.main.url(forResource:"SharingGuide",withExtension:"gif") {
                        PickerMovie(url:url).id(replay)
                            .aspectRatio(360.0/404,contentMode:.fit)
                            .frame(maxWidth:360).accessibilityHidden(true)
                        Button("Replay guide",systemImage:"arrow.clockwise") { replay = UUID() }
                    } else {
                        Text("Tap Share Entire Screen once. After the countdown, tap outside the panel if it stays open.")
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    VStack(spacing: 10) {
                        if let proceed {
                            Button { proceed(); dismiss() } label: {
                                Text("Continue to screen sharing").font(.headline).frame(maxWidth: .infinity, minHeight: 26)
                            }
                            .buttonStyle(.borderedProminent).controlSize(.large)
                        }
                        Button(proceed == nil ? "Done" : "Cancel") { dismiss() }.frame(minHeight: 44)
                    }
                }.padding(.horizontal, 20).padding(.vertical, 16)
                 .frame(minHeight: geo.size.height)
            }
        }
    }
}

private struct PickerMovie: UIViewRepresentable {
    let url: URL
    func makeUIView(context: Context) -> UIImageView {
        let view = UIImageView()
        view.contentMode = .scaleAspectFit
        view.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        view.setContentCompressionResistancePriority(.defaultLow,for:.vertical)
        if let source = CGImageSourceCreateWithURL(url as CFURL,nil) {
            // The GIF optimizer coalesces identical frames during the countdown.
            // UIImageView expects equal time per item, so reuse each decoded
            // image for the declared number of 100 ms ticks in this asset.
            var frames = [UIImage]()
            for index in 0..<CGImageSourceGetCount(source) {
                guard let cg = CGImageSourceCreateImageAtIndex(source,index,nil) else { continue }
                let properties = CGImageSourceCopyPropertiesAtIndex(source,index,nil) as? [CFString:Any]
                let gif = properties?[kCGImagePropertyGIFDictionary] as? [CFString:Any]
                let delay = (gif?[kCGImagePropertyGIFUnclampedDelayTime] as? NSNumber)
                    ?? (gif?[kCGImagePropertyGIFDelayTime] as? NSNumber)
                let ticks = max(1,Int(((delay?.doubleValue ?? 0.1)*10).rounded()))
                frames.append(contentsOf:repeatElement(UIImage(cgImage:cg),count:ticks))
            }
            view.image = frames.last
            view.animationImages = frames
            view.animationDuration = Double(frames.count)/10
            view.animationRepeatCount = 1
            view.startAnimating()
        }
        return view
    }
    func updateUIView(_ view: UIImageView, context: Context) {}
}
