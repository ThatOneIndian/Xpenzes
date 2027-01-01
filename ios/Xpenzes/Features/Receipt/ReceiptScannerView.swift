import PhotosUI
import SwiftUI
import UIKit
import Vision

/// What the scanner hands to Add Expense (spec rule 8).
struct ReceiptScanResult: Equatable {
    var merchant: String
    var currency: Currency
    var total: Decimal
    /// Member id (uuid string) -> share.
    var shares: [String: Decimal]
    var photoJPEG: Data?
}

/// On-device OCR (spec rule 2): Apple Vision; Latin and Japanese, `ReceiptLogic.pickText` chooses.
enum ReceiptOCR {
    static func lines(from image: CGImage, languages: [String]) async throws -> [OcrLine] {
        try await withCheckedThrowingContinuation { continuation in
            let request = VNRecognizeTextRequest { request, error in
                if let error { continuation.resume(throwing: error); return }
                let observations = request.results as? [VNRecognizedTextObservation] ?? []
                let width = Double(image.width), height = Double(image.height)
                continuation.resume(returning: observations.compactMap { obs in
                    guard let text = obs.topCandidates(1).first?.string else { return nil }
                    // Vision boxes are normalized with a bottom-left origin; convert to top-left pixels.
                    let b = obs.boundingBox
                    return OcrLine(text: text, frame: (left: b.minX * width, top: (1 - b.maxY) * height,
                                                       width: b.width * width, height: b.height * height))
                })
            }
            request.recognitionLevel = .accurate
            request.recognitionLanguages = languages
            request.usesLanguageCorrection = true
            do { try VNImageRequestHandler(cgImage: image, orientation: .up).perform([request]) }
            catch { continuation.resume(throwing: error) }
        }
    }

    static func text(from image: UIImage) async throws -> String {
        guard let cg = image.normalizedUp().cgImage else { return "" }
        let latin = ReceiptLogic.rows(from: try await lines(from: cg, languages: ["en-US"]))
        let japanese = ReceiptLogic.rows(from: try await lines(from: cg, languages: ["ja-JP", "en-US"]))
        return ReceiptLogic.pickText(latin: latin, japanese: japanese)
    }
}

// UIGraphicsImageRenderer(size:) renders at the *screen* scale (3x on recent iPhones), so every
// renderer here passes an explicit format: sizes below are pixels, not points.
extension UIImage {
    /// Bakes in the orientation so Vision boxes line up with what the user sees. Keeps the
    /// photo's own pixel count instead of multiplying it by the screen scale.
    func normalizedUp() -> UIImage {
        guard imageOrientation != .up else { return self }
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in draw(in: CGRect(origin: .zero, size: size)) }
    }

    /// At most 2000 px on the long side, JPEG ~0.7 (legacy receiptImage.ts kept uploads small,
    /// and the receipts bucket rejects files over 5 MB).
    func receiptJPEG() -> Data? {
        let pixels = CGSize(width: size.width * scale, height: size.height * scale)
        let longSide = max(pixels.width, pixels.height)
        guard longSide > 0 else { return nil }
        let factor = min(1, 2000 / longSide)
        let target = CGSize(width: max(1, (pixels.width * factor).rounded()), height: max(1, (pixels.height * factor).rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let resized = UIGraphicsImageRenderer(size: target, format: format).image { _ in
            draw(in: CGRect(origin: .zero, size: target))
        }
        return resized.jpegData(compressionQuality: 0.7)
    }
}

struct ReceiptScannerView: View {
    let members: [AddExpenseAPI.Member]
    let me: UUID?
    let extraUnits: ExtraUnits
    let onDone: (ReceiptScanResult) -> Void
    @Environment(\.dismiss) private var dismiss

    enum Step { case choose, reading, review }
    @State private var step: Step = .choose
    @State private var pastedText = ""
    @State private var showPaste = false
    @State private var showCamera = false
    @State private var photoItem: PhotosPickerItem?
    @State private var photo: UIImage?
    @State private var receipt = ScannedReceipt(merchant: "", items: [], tax: 0, tip: 0, total: 0, currency: .usd)
    @State private var priceTexts: [UUID: String] = [:]
    @State private var taxText = ""
    @State private var tipText = ""
    @State private var equalExtras = false
    @State private var alert: (title: String, message: String)?

    var body: some View {
        NavigationStack {
            Group {
                switch step {
                case .choose: chooser
                case .reading: VStack(spacing: 12) { ProgressView(); Text("Reading the receipt…").foregroundStyle(Theme.Colors.textMuted) }
                case .review: review
                }
            }
            .font(Theme.body())
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .screenBackground()
            .navigationTitle("Scan receipt")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarLeading) { Button("Cancel") { dismiss() } } }
            .keyboardDoneButton()
            .alert(alert?.title ?? "", isPresented: .constant(alert != nil)) { Button("OK") { alert = nil } } message: { Text(alert?.message ?? "") }
            .sheet(isPresented: $showCamera) {
                CameraPicker { image in Task { await read(image) } }.ignoresSafeArea()
            }
            .onChange(of: photoItem) { _, item in
                guard let item else { return }
                Task {
                    if let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) {
                        await read(image)
                    } else {
                        alert = (String(localized: "Couldn't Open Photo", bundle: .ui), String(localized: "That photo couldn't be loaded. Try another one.", bundle: .ui))
                    }
                }
            }
        }
    }

    // MARK: (b) capture

    private var chooser: some View {
        // The content scrolls (and drops the keyboard); "Read text" is pinned in a bottom inset so it
        // stays right above the keyboard while the paste editor grows (it used to sit under the editor
        // in the scroll content and ended up behind the keyboard).
        ScrollView { VStack(spacing: 14) {
            Image(systemName: "doc.text.viewfinder").font(.system(size: 48)).foregroundStyle(Theme.Colors.accent)
            Text("Read a receipt on this device, then assign items to people.")
                .multilineTextAlignment(.center).foregroundStyle(Theme.Colors.textMuted)
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                PrimaryButton(title: "Take photo", id: "receipt_take_photo_button") {
                    // Rule 1: a denied camera gets a clear message.
                    switch AVCaptureDeviceAuthorization.status {
                    case .denied: alert = (String(localized: "Camera Access Needed", bundle: .ui), String(localized: "Allow camera access in Settings to photograph receipts.", bundle: .ui))
                    default: showCamera = true
                    }
                }
            }
            PhotosPicker(selection: $photoItem, matching: .images) {
                Text("Choose photo").frame(maxWidth: .infinity).frame(height: 52)
                    .background(Theme.Colors.fill, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
                    .foregroundStyle(Theme.Colors.text)
            }
            .accessibilityIdentifier("receipt_choose_photo_button")
            Button("Type or paste receipt text") { showPaste.toggle() }
                .accessibilityIdentifier("receipt_enter_text_button")
            if showPaste {
                TextEditor(text: $pastedText)
                    .frame(minHeight: 160).padding(8)
                    .scrollContentBackground(.hidden)
                    .background(Theme.Colors.fill, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
                    .accessibilityIdentifier("receipt_text_field")
            }
        }
        .padding(20) }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if showPaste {
                PrimaryButton(title: "Read text", id: "receipt_read_text_button") { load(text: pastedText, photo: nil) }
                    .padding(.horizontal, 20).padding(.vertical, 10)
                    .frame(maxWidth: .infinity)
                    .background(Theme.Colors.background)
            }
        }
    }

    private func read(_ image: UIImage) async {
        step = .reading
        do {
            let text = try await ReceiptOCR.text(from: image)
            load(text: text, photo: image)
        } catch {
            step = .choose
            alert = (String(localized: "Couldn't Read Receipt", bundle: .ui), String(localized: "Could not detect any readable text on the receipt. Try a clearer photo with good lighting.", bundle: .ui))
        }
    }

    // MARK: (c) OCR -> rows -> parsed receipt

    private func load(text: String, photo: UIImage?) {
        let parsed = ReceiptLogic.parse(text)
        guard !parsed.items.isEmpty || parsed.total > 0 else {
            step = .choose
            let noText = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            alert = (String(localized: "Nothing Found", bundle: .ui), noText
                ? String(localized: "Could not detect any readable text on the receipt. Try a clearer photo with good lighting.", bundle: .ui)
                : String(localized: "The text was read, but no prices were found. Take a straight, close photo, or type the receipt text.", bundle: .ui))
            return
        }
        receipt = parsed
        // Default: every item assigned to me, so a solo receipt needs no taps.
        if let me { for i in receipt.items.indices { receipt.items[i].assigned = [me.uuidString] } }
        priceTexts = Dictionary(uniqueKeysWithValues: parsed.items.map { ($0.id, ExpenseMath.text($0.price, parsed.currency)) })
        taxText = ExpenseMath.text(parsed.tax, parsed.currency)
        tipText = ExpenseMath.text(parsed.tip, parsed.currency)
        self.photo = photo
        step = .review
    }

    // MARK: (d) review/edit items, (e) assign members

    private func nonNegative(_ text: String?) -> Decimal {
        guard let value = Money.parseInput(text), value > 0 else { return 0 }
        return value
    }

    private var currentItems: [ReceiptItem] {
        receipt.items.map { item in
            var copy = item
            copy.price = nonNegative(priceTexts[item.id])
            return copy
        }
    }

    private var preview: ReceiptLogic.Split {
        ReceiptLogic.split(items: currentItems, tax: nonNegative(taxText), tip: nonNegative(tipText),
                           distribution: equalExtras ? .equal : .proportional, currency: receipt.currency,
                           turnOrder: extraUnits.turnOrder(members.map(\.id.uuidString), currency: receipt.currency))
    }

    private var review: some View {
        let split = preview
        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                XTextField(placeholder: "Merchant", text: $receipt.merchant, id: "receipt_merchant_field")
                Text("Items").font(Theme.body(Theme.FontSize.title, .semibold)).foregroundStyle(Theme.Colors.text)
                ForEach(Array(receipt.items.enumerated()), id: \.element.id) { index, item in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            // Bound by id, not index: deleting an earlier row while SwiftUI diffs would
                            // read a stale index (Index out of range).
                            TextField("Item", text: Binding(
                                get: { receipt.items.first { $0.id == item.id }?.name ?? "" },
                                set: { name in
                                    if let i = receipt.items.firstIndex(where: { $0.id == item.id }) { receipt.items[i].name = name }
                                }))
                                .accessibilityIdentifier("receipt_item_name_\(index)")
                            TextField("0.00", text: Binding(get: { priceTexts[item.id] ?? "" }, set: { priceTexts[item.id] = $0 }))
                                .keyboardType(receipt.currency.decimals == 0 ? .numberPad : .decimalPad)
                                .multilineTextAlignment(.trailing).frame(width: 90)
                                .accessibilityIdentifier("receipt_item_price_\(index)")
                            Button { receipt.items.removeAll { $0.id == item.id } } label: { Image(systemName: "minus.circle").foregroundStyle(Theme.Colors.danger) }
                                .accessibilityLabel("Remove item")
                        }
                        .foregroundStyle(Theme.Colors.text)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(members) { m in
                                    let id = m.id.uuidString
                                    let on = item.assigned.contains(id)
                                    Button {
                                        guard let i = receipt.items.firstIndex(where: { $0.id == item.id }) else { return }
                                        if on { receipt.items[i].assigned.removeAll { $0 == id } }
                                        else { receipt.items[i].assigned.append(id) }
                                    } label: {
                                        Text(m.id == me ? String(localized: "You", bundle: .ui) : MemberName.first(m.fullName) ?? "")
                                            .font(Theme.body(Theme.FontSize.small, .medium))
                                            .foregroundStyle(on ? Theme.Colors.background : Theme.Colors.text)
                                            .padding(.horizontal, 10).padding(.vertical, 6)
                                            .background(on ? Theme.Colors.accent : Theme.Colors.fill, in: Capsule())
                                    }
                                    .accessibilityIdentifier("receipt_item_assign_\(index)_\(m.id.uuidString.lowercased())")
                                }
                            }
                        }
                    }
                    .padding(12)
                    .background(Theme.Colors.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
                    // A container, so the name, price and assign controls keep their own IDs.
                    .screenIdentifier("receipt_item_row_\(index)")
                }
                Button {
                    let item = ReceiptItem(name: "", price: 0, assigned: me.map { [$0.uuidString] } ?? [])
                    receipt.items.append(item)
                    priceTexts[item.id] = ""
                } label: { Label("Add item", systemImage: "plus") }
                    .accessibilityIdentifier("receipt_add_item_button")

                HStack {
                    VStack(alignment: .leading) {
                        Text("Tax").font(Theme.body(Theme.FontSize.small)).foregroundStyle(Theme.Colors.textMuted)
                        XTextField(placeholder: "0", text: $taxText, id: "receipt_tax_field", keyboard: .decimalPad)
                    }
                    VStack(alignment: .leading) {
                        Text("Tip").font(Theme.body(Theme.FontSize.small)).foregroundStyle(Theme.Colors.textMuted)
                        XTextField(placeholder: "0", text: $tipText, id: "receipt_tip_field", keyboard: .decimalPad)
                    }
                }
                Toggle("Split tax and tip equally", isOn: $equalExtras).tint(Theme.Colors.accent).foregroundStyle(Theme.Colors.text)
                    .accessibilityIdentifier("receipt_tax_mode_toggle")

                if !split.shares.isEmpty {
                    VStack(spacing: 6) {
                        ForEach(split.shares, id: \.id) { share in
                            HStack {
                                Text(share.id == me?.uuidString ? String(localized: "You", bundle: .ui) : members.first { $0.id.uuidString == share.id }?.displayName ?? String(localized: "Someone", bundle: .ui))
                                Spacer()
                                Text(Money.format(share.amount, receipt.currency))
                            }
                            .foregroundStyle(Theme.Colors.text)
                        }
                        Divider().overlay(Theme.Colors.border)
                        HStack { Text("Total").bold(); Spacer(); Text(Money.format(split.totalCalculated, receipt.currency)).bold() }
                            .foregroundStyle(Theme.Colors.text)
                    }
                    .padding(12).background(Theme.Colors.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
                }

                PrimaryButton(title: "Use these amounts", id: "receipt_confirm_button") { confirm(split) }
            }
            .padding(20)
        }
    }

    // MARK: (f) hand the result to Add Expense

    /// Rule 6: at least one item and one assignee.
    private func confirm(_ split: ReceiptLogic.Split) {
        guard !currentItems.isEmpty else { alert = (String(localized: "No Items", bundle: .ui), String(localized: "Add at least one item.", bundle: .ui)); return }
        guard !split.shares.isEmpty else { alert = (String(localized: "Nobody Assigned", bundle: .ui), String(localized: "Assign at least one item to someone.", bundle: .ui)); return }
        onDone(ReceiptScanResult(merchant: receipt.merchant, currency: receipt.currency, total: split.totalCalculated,
                                 shares: split.byID, photoJPEG: photo?.receiptJPEG()))
        dismiss()
    }
}

import AVFoundation
enum AVCaptureDeviceAuthorization {
    static var status: AVAuthorizationStatus { AVCaptureDevice.authorizationStatus(for: .video) }
}

/// Camera capture through UIImagePickerController.
struct CameraPicker: UIViewControllerRepresentable {
    let onImage: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraPicker
        init(_ parent: CameraPicker) { self.parent = parent }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage { parent.onImage(image) }
            parent.dismiss()
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { parent.dismiss() }
    }
}
