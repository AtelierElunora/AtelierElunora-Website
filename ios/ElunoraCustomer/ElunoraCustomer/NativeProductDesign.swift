import SwiftUI
import UIKit
import ImageIO
import CoreText
import PDFKit
import CryptoKit

struct NativeShopVariant: Codable, Equatable, Identifiable {
    let id: String
    let title: String
    let cents: Int
    let available: Bool
    var count: Int? { Int(title.split(separator: " ").first ?? "") }
    var price: String { (Double(cents) / 100).formatted(.currency(code: "USD")) }
}
struct NativeShopProduct: Codable, Equatable, Identifiable {
    let id: String
    let title: String
    let imageURL: String?
    let variants: [NativeShopVariant]
    let currency: String
    var tiers: [NativeQuantityTier]? = nil
    var uploadLater: Bool? = nil
    var freeShippingMinimumCents: Int? = nil
    var firstAvailable: NativeShopVariant? { variants.first(where: \.available) }
    func packageLabel(_ variant: NativeShopVariant) -> String {
        if !business, let count = variant.count { return "\(count) magnets + \(count) matching cards" }
        return variant.title
    }
    var shippingNote: String {
        freeShippingMinimumCents != nil ? "Free standard shipping within the contiguous U.S. on card sets of $50+ after discounts. Tax and other shipping options are shown at checkout." : "Shipping and tax are shown at checkout."
    }
    var business: Bool { id == "business-card-magnets" }
    var dated: Bool { id == "save-the-date-photo-magnets" }
    var defaultHeading: String {
        switch id {
        case "christmas-photo-magnets": "Merry Christmas"
        case "holiday-photo-magnets": "Season’s greetings"
        case "save-the-date-photo-magnets": "Save the date"
        default: "Made with love"
        }
    }
}
struct NativeQuantityTier: Codable, Equatable { let minimum: Int; let unitCents: Int }
struct NativeShopCatalog: Codable {
    let products: [NativeShopProduct]
    let verified: Bool
    static var bundled: Self {
        guard let data = NSDataAsset(name: "NativeShopProducts")?.data,
              let value = try? JSONDecoder().decode(Self.self, from: data) else { return Self(products: [], verified: false) }
        return value
    }
}
struct NativeCardStyle: Codable, Equatable, Identifiable {
    let id: String
    let label: String
    let occasion: String
    let background: String
    let ink: String
    let headingTop: Double
    let asset: String?
    var heading: String? = nil
    static var all: [Self] {
        guard let data = NSDataAsset(name: "NativeCardStyles")?.data else { return [] }
        return (try? JSONDecoder().decode([Self].self, from: data)) ?? []
    }
    func matches(_ product: NativeShopProduct) -> Bool {
        occasion == "all" || product.id == "personalized-photo-magnets" ||
        product.id == "christmas-photo-magnets" && occasion == "christmas" ||
        product.id == "holiday-photo-magnets" && occasion == "holiday" ||
        product.dated && occasion == "save-the-date"
    }
}
enum NativeCardMode: String, Codable, CaseIterable, Identifiable {
    case template, upload, atelier
    var id: String { rawValue }
    var label: String { switch self { case .template: "Atelier designs"; case .upload: "My artwork"; case .atelier: "Design for me" } }
}
enum NativeLettering: String, Codable, CaseIterable, Identifiable {
    case script, modern
    var id: String { rawValue }
    var label: String { self == .script ? "Atelier Script" : "Atelier Modern" }
    func font(_ size: CGFloat) -> UIFont {
        let fragment = self == .script ? "edwardian" : "browncarolina"
        let names = UIFont.familyNames.flatMap(UIFont.fontNames(forFamilyName:))
        if let name = names.first(where: { $0.lowercased().filter(\.isLetter).contains(fragment) }), let font = UIFont(name: name, size: size) { return font }
        return self == .script ? UIFont(name: "SnellRoundhand", size: size) ?? .systemFont(ofSize: size) : .systemFont(ofSize: size)
    }
}

enum NativeBuildStep: String, Codable, CaseIterable, Identifiable {
    case photo, magnet, card, review
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}

struct CheckoutCompletion: Codable, Equatable {
    let reference: String
    var date = Date()
}

struct NativeProductDraft: Codable, Equatable, Identifiable {
    var id = UUID()
    var product: String
    var variant: String
    var quantity = 25
    var topEnabled = false
    var bottomEnabled = false
    var top = ""
    var bottom = ""
    var topFont: NativeLettering = .script
    var bottomFont: NativeLettering = .modern
    var topPoints = 18.0
    var bottomPoints = 14.0
    var ink = "#FFFFFF"
    var crop = PhotoDraft(id: "native-design")
    var cardMode: NativeCardMode = .template
    var cardStyle = "classic"
    var cardHeading = ""
    var names = ""
    var message = ""
    var cardInk = "#4A4B36"
    var cardFont: NativeLettering = .modern
    var logoLayout = false
    var businessName = ""
    var website = ""
    var contact = ""
    var businessBackground = "#FFFDF8"
    var notes = ""
    var consent = false
    var updatedAt = Date()
    // Optional so drafts saved by earlier builds continue to decode.
    var lastStep: NativeBuildStep?
    var checkoutCompletion: CheckoutCompletion?
    init(product: NativeShopProduct) {
        self.product = product.id; variant = product.variants.first?.id ?? ""
        if product.business { ink = "#4A4B36" }
        top = product.defaultHeading; cardHeading = product.defaultHeading
        topEnabled = product.dated; bottomEnabled = product.dated
        cardStyle = product.id == "christmas-photo-magnets" ? "ae-evergreen-classic" : product.dated ? "ae-olive-botanical" : "classic"
    }
    func issues(product: NativeShopProduct, hasImage: Bool, hasCardArtwork: Bool) -> [String] {
        var issues: [String] = []
        if !hasImage && !(product.business && logoLayout && !businessName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) { issues.append(product.business ? "Add your artwork or create a layout with your business name." : "Choose a photo for your magnet.") }
        if !product.variants.contains(where: { $0.id == variant && $0.available }) { issues.append("Choose an available package.") }
        if product.business && !(25...10000).contains(quantity) { issues.append("Choose a whole-number quantity from 25 to 10,000.") }
        if product.dated && bottom.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { issues.append("Add your wedding date.") }
        if topEnabled && top.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { issues.append("Add top wording or turn it off.") }
        if !product.business && cardMode == .upload && !hasCardArtwork { issues.append("Upload your matching card artwork.") }
        if !product.business && cardMode == .atelier && notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { issues.append("Tell us what you would like on your custom card.") }
        if top.count > 60 || bottom.count > 60 || cardHeading.count > 80 || names.count > 200 || message.count > 1000 || notes.count > 2000 || businessName.count > 120 || website.count > 180 || contact.count > 300 { issues.append("Shorten the wording so it can be saved and printed clearly.") }
        if !(8...24).contains(topPoints) || !(8...24).contains(bottomPoints) || !(crop.border ?? .plain).isComplete { issues.append("Finish your lettering and border settings.") }
        return issues
    }
}

enum NativeDesignStorage {
    static func folder(profile: String, id: UUID) -> URL {
        let hash = SHA256.hash(data: Data(profile.utf8)).map { String(format: "%02x", $0) }.joined()
        return FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("native-product-drafts", isDirectory: true).appendingPathComponent(hash, isDirectory: true).appendingPathComponent(id.uuidString, isDirectory: true)
    }
    static func save(_ draft: NativeProductDraft, folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(draft).write(to: folder.appendingPathComponent("draft.json"), options: [.atomic, .completeFileProtection])
    }
    static func drafts(profile: String) -> [NativeProductDraft] {
        let parent = folder(profile: profile, id: UUID()).deletingLastPathComponent()
        return readDrafts(in: parent).filter { $0.checkoutCompletion == nil }
    }
    static func transferGuestDraft(_ draft: NativeProductDraft, from source: String, to destination: String) throws {
        guard source.hasPrefix("guest:"), UUID(uuidString: String(source.dropFirst(6))) != nil,
              destination.hasPrefix("account:"), UUID(uuidString: String(destination.dropFirst(8))) != nil else {
            throw CustomerError(message: "This design cannot be transferred between these profiles.")
        }
        // Move only the design explicitly carried through sign-in. Existing account
        // artwork is never overwritten, and other guests/accounts are untouched.
        try moveDraft(from: folder(profile: source, id: draft.id), to: folder(profile: destination, id: draft.id))
    }
    static func removedDrafts(profile: String) -> [NativeProductDraft] {
        readDrafts(in: removedFolder(profile: profile, id: UUID()).deletingLastPathComponent())
    }
    static func remove(_ draft: NativeProductDraft, profile: String) throws {
        try moveDraft(from: folder(profile: profile, id: draft.id), to: removedFolder(profile: profile, id: draft.id))
    }
    static func restore(_ draft: NativeProductDraft, profile: String) throws {
        try moveDraft(from: removedFolder(profile: profile, id: draft.id), to: folder(profile: profile, id: draft.id))
    }
    private static func removedFolder(profile: String, id: UUID) -> URL {
        folder(profile: profile, id: id).deletingLastPathComponent()
            .appendingPathComponent(".removed", isDirectory: true)
            .appendingPathComponent(id.uuidString, isDirectory: true)
    }
    private static func moveDraft(from source: URL, to destination: URL) throws {
        let files = FileManager.default
        guard files.fileExists(atPath: source.path) else {
            if files.fileExists(atPath: destination.path) { return }
            throw CocoaError(.fileNoSuchFile)
        }
        try files.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.moveItem(at: source, to: destination)
    }
    private static func readDrafts(in parent: URL) -> [NativeProductDraft] {
        return ((try? FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil)) ?? [])
            .compactMap { try? Data(contentsOf: $0.appendingPathComponent("draft.json")) }
            .compactMap { try? JSONDecoder().decode(NativeProductDraft.self, from: $0) }
            .sorted { $0.updatedAt > $1.updatedAt }
    }
}

enum NativeDesignImport {
    static func image(_ data: Data, card: Bool = false) throws -> UIImage {
        guard !data.isEmpty, data.count <= 10 * 1024 * 1024 else { throw CustomerError(message: "Choose an image or PDF up to 10 MB.") }
        if data.starts(with: Data("%PDF-".utf8)) {
            guard let document = PDFDocument(data: data), let page = document.page(at: 0) else { throw CustomerError(message: "This PDF could not be opened.") }
            let bounds = page.bounds(for: .mediaBox)
            guard bounds.width > 0, bounds.height > 0 else { throw CustomerError(message: "This PDF has no printable page.") }
            let size = CGSize(width: card ? 1500 : 1800, height: card ? 2100 : 1800)
            let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = true
            return UIGraphicsImageRenderer(size: size, format: format).image { context in
                UIColor.white.setFill(); context.fill(CGRect(origin: .zero, size: size))
                let scale = min(size.width / bounds.width, size.height / bounds.height)
                context.cgContext.translateBy(x: (size.width - bounds.width * scale) / 2, y: size.height - (size.height - bounds.height * scale) / 2)
                context.cgContext.scaleBy(x: scale, y: -scale)
                context.cgContext.translateBy(x: -bounds.minX, y: -bounds.minY)
                page.draw(with: .mediaBox, to: context.cgContext)
            }
        }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 2400, kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else { throw CustomerError(message: "Choose a readable JPG, PNG, HEIC or PDF.") }
        return UIImage(cgImage: image)
    }
    static func jpeg(_ image: UIImage, quality: CGFloat) -> Data? {
        let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = true
        return UIGraphicsImageRenderer(size: image.size, format: format).image { context in
            UIColor.white.setFill(); context.fill(CGRect(origin: .zero, size: image.size))
            image.draw(in: CGRect(origin: .zero, size: image.size))
        }.jpegData(compressionQuality: quality)
    }
}

@MainActor enum NativeProductRenderer {
    static func color(_ hex: String, fallback: UIColor = .black) -> UIColor {
        let text = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard text.count == 6, let value = UInt(text, radix: 16) else { return fallback }
        return UIColor(red: CGFloat((value >> 16) & 255) / 255, green: CGFloat((value >> 8) & 255) / 255, blue: CGFloat(value & 255) / 255, alpha: 1)
    }
    private static func format() -> UIGraphicsImageRendererFormat { let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = true; return format }
    static func fitted(_ image: UIImage, in rect: CGRect) -> CGRect {
        let scale = min(rect.width / image.size.width, rect.height / image.size.height)
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        return CGRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height)
    }
    static func text(_ value: String, in rect: CGRect, font: UIFont, ink: UIColor, minimum: CGFloat = 10) -> Bool {
        guard !value.isEmpty else { return true }
        let paragraph = NSMutableParagraphStyle(); paragraph.alignment = .center; paragraph.lineBreakMode = .byWordWrapping
        var size = font.pointSize
        func attributes() -> [NSAttributedString.Key: Any] { [.font: font.withSize(size), .foregroundColor: ink, .paragraphStyle: paragraph] }
        var bounds = (value as NSString).boundingRect(with: CGSize(width: rect.width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attributes(), context: nil)
        while (bounds.height > rect.height || bounds.width > rect.width) && size > minimum {
            size -= 0.5; bounds = (value as NSString).boundingRect(with: CGSize(width: rect.width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attributes(), context: nil)
        }
        (value as NSString).draw(with: CGRect(x: rect.minX, y: rect.midY - min(bounds.height, rect.height) / 2, width: rect.width, height: rect.height), options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attributes(), context: nil)
        return bounds.height <= rect.height + 1 && bounds.width <= rect.width + 1
    }
    static func magnet(_ draft: NativeProductDraft, image: UIImage?, business: Bool, side: CGFloat = 750, placeholder: Bool = false) -> (UIImage, Bool) {
        var fits = true
        let output = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format()).image { context in
            let rect = CGRect(x: 0, y: 0, width: side, height: side)
            color(business ? draft.businessBackground : "#EBE5D9").setFill(); context.fill(rect)
            if let image {
                if business {
                    let artworkRect = draft.logoLayout ? CGRect(x: side * 0.1, y: side * 0.08, width: side * 0.8, height: side * 0.50) : rect.insetBy(dx: side * 0.04, dy: side * 0.04)
                    image.draw(in: fitted(image, in: artworkRect))
                }
                else {
                    let cropSide = min(image.size.width, image.size.height) / draft.crop.zoom
                    let x = (image.size.width - cropSide) * draft.crop.x / 100, y = (image.size.height - cropSide) * draft.crop.y / 100
                    context.cgContext.saveGState(); context.cgContext.clip(to: rect)
                    image.draw(in: CGRect(x: -x * side / cropSide, y: -y * side / cropSide, width: image.size.width * side / cropSide, height: image.size.height * side / cropSide))
                    context.cgContext.restoreGState()
                }
            }
            if placeholder {
                let tint = color("#4A4B36").withAlphaComponent(0.5)
                UIImage(systemName: "photo")?.withTintColor(tint, renderingMode: .alwaysOriginal).draw(in: CGRect(x: side * 0.38, y: side * 0.33, width: side * 0.24, height: side * 0.2))
                _ = text(business ? "Your artwork" : "Your photo", in: CGRect(x: side * 0.1, y: side * 0.58, width: side * 0.8, height: side * 0.12), font: .systemFont(ofSize: side * 0.05), ink: tint)
            }
            let ink = color(draft.ink, fallback: .white)
            if business && draft.logoLayout {
                fits = text(draft.businessName, in: CGRect(x: side * 0.08, y: side * 0.58, width: side * 0.84, height: side * 0.15), font: draft.topFont.font(side * 0.07), ink: ink) && fits
                fits = text([draft.website, draft.contact].filter { !$0.isEmpty }.joined(separator: "\n"), in: CGRect(x: side * 0.08, y: side * 0.75, width: side * 0.84, height: side * 0.17), font: draft.bottomFont.font(side * 0.035), ink: ink) && fits
            } else if !business {
                if draft.topEnabled { fits = text(draft.top, in: CGRect(x: side * 0.08, y: side * 0.045, width: side * 0.84, height: side * 0.18), font: draft.topFont.font(draft.topPoints * side / 180), ink: ink, minimum: 8 * side / 180) && fits }
                if draft.bottomEnabled { fits = text(draft.bottom, in: CGRect(x: side * 0.08, y: side * 0.78, width: side * 0.84, height: side * 0.17), font: draft.bottomFont.font(draft.bottomPoints * side / 180), ink: ink, minimum: 8 * side / 180) && fits }
            }
            if let border = draft.crop.border, border.enabled { MagnetBorderRenderer.overlay(border, side: side).draw(in: rect) }
        }
        return (output, fits)
    }
    static func card(_ draft: NativeProductDraft, style: NativeCardStyle?, artwork: UIImage?, magnet: UIImage?, includeMagnet: Bool, width: CGFloat = 1500) -> (UIImage, Bool) {
        let scale = width / 500, height = width * 7 / 5
        var fits = true
        let image = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format()).image { context in
            context.cgContext.scaleBy(x: scale, y: scale)
            let page = CGRect(x: 0, y: 0, width: 500, height: 700)
            color(style?.background ?? "#FFFDF8", fallback: .white).setFill(); context.cgContext.fill(page)
            if draft.cardMode == .upload, let artwork { artwork.draw(in: fitted(artwork, in: page)) }
            else {
                if let asset = style?.asset, let art = UIImage(named: asset) { art.draw(in: page) }
                else {
                    color("#B19A73").setStroke(); context.cgContext.setLineWidth(1)
                    context.cgContext.stroke(page.insetBy(dx: 22, dy: 22))
                }
                let ink = color(draft.cardInk, fallback: color(style?.ink ?? "#4A4B36"))
                fits = text(draft.cardHeading, in: CGRect(x: 70, y: 700 * (style?.headingTop ?? 14) / 100, width: 360, height: 92), font: NativeLettering.script.font(45), ink: ink, minimum: 20) && fits
                let words = [draft.names, draft.product == "save-the-date-photo-magnets" ? draft.bottom : "", draft.message].filter { !$0.isEmpty }.joined(separator: "\n")
                fits = text(words, in: CGRect(x: 85, y: 263, width: 330, height: 110), font: draft.cardFont.font(21), ink: ink, minimum: 9) && fits
                _ = text("ATELIER ELUNORA", in: CGRect(x: 150, y: 662, width: 200, height: 16), font: .systemFont(ofSize: 8), ink: ink.withAlphaComponent(0.8))
            }
            if includeMagnet, let magnet {
                let frame = CGRect(x: 125, y: 390, width: 250, height: 250)
                context.cgContext.saveGState(); context.cgContext.setShadow(offset: CGSize(width: 3, height: 5), blur: 8, color: UIColor.black.withAlphaComponent(0.24).cgColor)
                magnet.draw(in: frame); context.cgContext.restoreGState()
            }
        }
        return (image, fits)
    }
}
