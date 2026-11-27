import SwiftUI
import UIKit
import ImageIO
import UniformTypeIdentifiers
import CoreImage.CIFilterBuiltins

struct BoothShareReceipt: Codable, Equatable {
    let url: URL
    let expiresAt: Date
    let hasGIF: Bool
    static func verifiedURL(_ value: String) -> URL? {
        guard let p = URLComponents(string: value), p.scheme == "https",
              p.host == "api-elunora-production-nvo32m3ban2cc.azurewebsites.net", p.path == "/api/booth-share",
              p.user == nil, p.password == nil, p.port == nil, p.query == nil,
              let fragment = p.fragment, let items = URLComponents(string: "https://local/?" + fragment)?.queryItems,
              items.count == 1, items[0].name == "token", let token = items[0].value,
              token.range(of: "^[A-Za-z0-9_-]{43}$", options: .regularExpression) != nil else { return nil }
        return p.url
    }
    static func parse(_ value: [String: Any], now: Date = Date()) -> Self? {
        guard let text = value["url"] as? String, let url = verifiedURL(text),
              let expiry = value["expiresAt"] as? String, let date = CustomerDates.parse(expiry),
              date > now, date.timeIntervalSince(now) <= 14 * 86400 + 60,
              let gif = value["hasGIF"] as? Bool else { return nil }
        return Self(url: url, expiresAt: date, hasGIF: gif)
    }
    var usable: Bool { expiresAt > Date() && Self.verifiedURL(url.absoluteString) != nil }
}
struct BoothDelivery: Codable {
    let photo: Data
    let gif: Data?
    let receipt: BoothShareReceipt?
    let eventKey: String
    let savedAt: Date
}

@MainActor enum BoothGIFRenderer {
    static func make(photos: [BoothSessionPhoto], design: BoothPhotoDesign) throws -> Data {
        guard photos.count == 3 else { throw StationFailure(message: "Capture all three photos to create an animated keepsake.") }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.gif.identifier as CFString, 3, nil) else { throw StationFailure(message: "Could not create the animated keepsake.") }
        CGImageDestinationSetProperties(destination, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        for photo in photos {
            guard let image = UIImage(data: photo.jpeg), let rendered = BoothPhotoRenderer.render(image, design: design, side: 480).cgImage else { throw StationFailure(message: "A session photo could not be read.") }
            CGImageDestinationAddImage(destination, rendered, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.8, kCGImagePropertyGIFUnclampedDelayTime: 0.8]] as CFDictionary)
        }
        guard CGImageDestinationFinalize(destination), output.length <= 2 * 1024 * 1024 else { throw StationFailure(message: "The animation could not be saved. Try again without the animation.") }
        return output as Data
    }
    static func frames(_ data: Data) -> [UIImage] {
        guard data.count <= 2 * 1024 * 1024, let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) == 3 else { return [] }
        return (0..<3).compactMap { CGImageSourceCreateImageAtIndex(source, $0, nil).map { UIImage(cgImage: $0) } }
    }
}
@MainActor struct BoothGIFPreview: UIViewRepresentable {
    let data: Data
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeUIView(context: Context) -> UIImageView { let view = UIImageView(); view.contentMode = .scaleAspectFit; view.clipsToBounds = true; view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal); return view }
    func updateUIView(_ view: UIImageView, context: Context) {
        let images = BoothGIFRenderer.frames(data)
        view.stopAnimating(); view.image = images.first
        view.animationImages = reduceMotion ? nil : images; view.animationDuration = 2.4; view.animationRepeatCount = 0
        if !reduceMotion { view.startAnimating() }
    }
    static func dismantleUIView(_ view: UIImageView, coordinator: ()) { view.stopAnimating(); view.animationImages = nil }
}
@MainActor enum BoothQRCode {
    static func make(_ receipt: BoothShareReceipt) -> UIImage? {
        guard receipt.usable else { return nil }
        let filter = CIFilter.qrCodeGenerator(); filter.message = Data(receipt.url.absoluteString.utf8); filter.correctionLevel = "M"
        guard let code = filter.outputImage else { return nil }
        // Keep the four-module white quiet zone inside the image, in every appearance.
        let bounds = code.extent.insetBy(dx: -4, dy: -4)
        let padded = code.composited(over: CIImage(color: .white).cropped(to: bounds))
        let scale = CGAffineTransform(scaleX: 6, y: 6)
        guard let image = CIContext().createCGImage(padded.transformed(by: scale), from: bounds.applying(scale)) else { return nil }
        return UIImage(cgImage: image)
    }
}

struct WeddingBoothPreset: Codable, Identifiable, Equatable {
    let id: UUID
    var title: String
    let style: BoothOverlayStyle
    let heading: String
    let countdown: Int
    let frontCamera: Bool
    let threePhotos: Bool
    let animation: Bool
    let welcome: Bool
    static let classic = Self(id: UUID(uuidString: "ad000000-0000-4000-8000-000000000001")!, title: "Classic wedding", style: .classic, heading: "A moment to keep.", countdown: 5, frontCamera: true, threePhotos: true, animation: true, welcome: true)
    static let simple = Self(id: UUID(uuidString: "ad000000-0000-4000-8000-000000000002")!, title: "Simple keepsake", style: .none, heading: "A little memory, just for you.", countdown: 3, frontCamera: true, threePhotos: false, animation: false, welcome: true)
    var valid: Bool { !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && title.count <= 60 && heading.count <= 100 && [0, 3, 5, 10].contains(countdown) }
}
struct WeddingBoothPresetStore {
    let url: URL
    func load() throws -> [WeddingBoothPreset] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let list = try JSONDecoder().decode([WeddingBoothPreset].self, from: Data(contentsOf: url))
        guard list.count <= 20, list.allSatisfy(\.valid), Set(list.map(\.id)).count == list.count else { throw StationFailure(message: "Saved presets could not be read. They have been kept on this device.") }
        return list
    }
    func save(_ list: [WeddingBoothPreset]) throws {
        guard list.count <= 20, list.allSatisfy(\.valid), Set(list.map(\.id)).count == list.count else { throw StationFailure(message: "Use a name of 60 characters or fewer, and keep at most 20 presets.") }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(list).write(to: url, options: [.atomic, .completeFileProtection])
    }
}

enum BoothFilter:String,Codable,CaseIterable,Identifiable {
    case original, monochrome, warm
    var id:String{rawValue}
    var title:String{switch self{case .original:"Original";case .monochrome:"Black & white";case .warm:"Warm"}}
}
@MainActor enum BoothFilterRenderer {
    static let context=CIContext()
    static func apply(_ image:UIImage,filter:BoothFilter)->UIImage {
        guard filter != .original,let source=CIImage(image:image) else{return image}
        let output:CIImage?
        switch filter {
        case .original:return image
        case .monochrome:let f=CIFilter.colorControls();f.inputImage=source;f.saturation=0;output=f.outputImage
        case .warm:let f=CIFilter.temperatureAndTint();f.inputImage=source;f.neutral=CIVector(x:6500,y:0);f.targetNeutral=CIVector(x:5800,y:0);output=f.outputImage
        }
        guard let output,let cg=context.createCGImage(output,from:source.extent) else{return image}
        return UIImage(cgImage:cg,scale:image.scale,orientation:image.imageOrientation)
    }
}
struct BoothArtworkStore {
    let directory:URL;let eventKey:String
    private var url:URL{directory.appendingPathComponent("artwork-"+eventKey+".png")}
    func load()throws->Data?{guard !eventKey.isEmpty,FileManager.default.fileExists(atPath:url.path) else{return nil};return try Data(contentsOf:url)}
    func save(_ data:Data)throws{guard !eventKey.isEmpty,data.count<=2*1024*1024 else{throw StationFailure(message:"Connect an event and use smaller artwork.")};try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true);var folder=directory;var flags=URLResourceValues();flags.isExcludedFromBackup=true;try folder.setResourceValues(flags);try data.write(to:url,options:[.atomic,.completeFileProtection])}
    func remove()throws{if FileManager.default.fileExists(atPath:url.path){try FileManager.default.removeItem(at:url)}}
    static func prepare(_ data:Data)throws->Data {
        guard data.count<=10*1024*1024,let source=CGImageSourceCreateWithData(data as CFData,nil),CGImageSourceGetType(source) as String? == UTType.png.identifier,
              let props=CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],let w=props[kCGImagePropertyPixelWidth] as? Int,let h=props[kCGImagePropertyPixelHeight] as? Int,w==h,w>=100,w<=8000,
              let cg=CGImageSourceCreateThumbnailAtIndex(source,0,[kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceThumbnailMaxPixelSize:1600,kCGImageSourceCreateThumbnailWithTransform:true] as CFDictionary),[CGImageAlphaInfo.premultipliedLast,.premultipliedFirst,.first,.last].contains(cg.alphaInfo),let png=UIImage(cgImage:cg).pngData(),png.count<=2*1024*1024 else{throw StationFailure(message:"Choose a square transparent PNG, 100–8000 pixels, up to 10 MB. Keep the centre clear for the photo.")}
        return png
    }
}


/// A session-scoped download card shared by the capture and review stations.
@MainActor struct BoothDownloadCard: View {
    let receipt: BoothShareReceipt
    let photo: UIImage?
    private let code: UIImage?
    init(receipt: BoothShareReceipt, photo: UIImage?) {
        self.receipt = receipt; self.photo = photo; self.code = BoothQRCode.make(receipt)
    }
    var body: some View {
        VStack(spacing: 22) {
            Label("YOUR PRIVATE PHOTO", systemImage: "lock.fill")
                .font(.caption.weight(.semibold)).tracking(2)
            Text("Scan to download.").brandFont(.heading, size: 38, relativeTo: .largeTitle)
                .multilineTextAlignment(.center).accessibilityAddTraits(.isHeader)
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 32) {
                    photoPreview.frame(width: 260)
                    downloadCode.frame(width: 280)
                }
                VStack(spacing: 22) { photoPreview.frame(maxWidth: 260); downloadCode }
            }
            Text("Open your phone’s camera, scan the code, then tap the link to download.")
                .font(.body).multilineTextAlignment(.center)
            Text(receipt.hasGIF ? "Your approved photo and animated keepsake. No app or sign-in needed." : "Your approved photo. No app or sign-in needed.")
                .font(.subheadline).multilineTextAlignment(.center)
            Label("Available until \(receipt.expiresAt.formatted(date: .abbreviated, time: .omitted))", systemImage: "clock")
                .font(.footnote).multilineTextAlignment(.center)
            Text("Only these keepsakes open from this code. Internet is required.")
                .font(.footnote).multilineTextAlignment(.center).foregroundStyle(olive.opacity(0.85))
        }
        .padding(24).frame(maxWidth: 720)
        .background(ivory, in: RoundedRectangle(cornerRadius: 24))
        .overlay(RoundedRectangle(cornerRadius: 24).stroke(olive.opacity(0.18)))
        .foregroundStyle(olive)
    }
    @ViewBuilder private var photoPreview: some View {
        if let photo {
            Image(uiImage: photo).resizable().scaledToFit()
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .accessibilityLabel("Your approved photo for this download code")
        }
    }
    private var downloadCode: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            if receipt.expiresAt > context.date, let code {
                Image(uiImage: code).interpolation(.none).resizable().scaledToFit()
                    .frame(maxWidth: 280, maxHeight: 280).padding(12)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 16))
                    .accessibilityLabel("Scan with your phone camera to download this session’s photo")
                    .accessibilityIdentifier("booth.sessionDownloadQR")
            } else {
                Label("This download code is unavailable. Please ask the attendant.", systemImage: "exclamationmark.circle")
                    .font(.headline).multilineTextAlignment(.center).padding(20)
            }
        }
    }
}
