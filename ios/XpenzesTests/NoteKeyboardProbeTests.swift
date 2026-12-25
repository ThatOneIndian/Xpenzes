import SwiftUI
import Testing
import UIKit
@testable import Xpenzes

/// TEMPORARY probe: why "Done" covers the note when the note opens the keyboard. Removed before merge.
@MainActor final class ProbeLog { static var lines: [String] = []; static var start = Date()
    static func add(_ s: String) { lines.append(String(format: "%.2f ", Date().timeIntervalSince(start)) + s) } }

enum ProbeVariant: String, CaseIterable, Sendable { case current, late, noAnimation, center, safeArea, noToolbar }

struct ProbeForm: View {
    let variant: ProbeVariant
    @State private var note = ""
    @State private var other = ""
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        ForEach(0..<8, id: \.self) { i in Text("Row \(i)").frame(maxWidth: .infinity, minHeight: 52).background(.gray) }
                        TextField("", text: $note, prompt: Text("Add a note (optional)"), axis: .vertical)
                            .lineLimit(2...6).focused($focused).padding(14).background(.yellow)
                            .padding(.bottom, 60).id("note").padding(.bottom, -60)
                        Button("Save") {}.frame(maxWidth: .infinity, minHeight: 52).background(.blue).padding(.top, 8)
                    }.padding(20)
                }
                .safeAreaPadding(.bottom, variant == .safeArea && focused ? 60 : 0)
                .scrollDismissesKeyboard(.interactively)
                .toolbar { ToolbarItemGroup(placement: .keyboard) { if variant != .noToolbar { Spacer(); Button("Done") {} } } }
                .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in
                    ProbeLog.add("didShow focused=\(focused)")
                    reveal(proxy)
                    if variant == .late { Task { for _ in 0..<3 { try? await Task.sleep(for: .milliseconds(500)); reveal(proxy) } } }
                }
                .onChange(of: focused) { ProbeLog.add("focus=\(focused)"); reveal(proxy) }
                .onChange(of: note) { reveal(proxy) }
            }
            .navigationTitle("Probe").navigationBarTitleDisplayMode(.inline)
        }
    }

    private func reveal(_ proxy: ScrollViewProxy) {
        guard focused else { return }
        Task { @MainActor in
            ProbeLog.add("scrollTo")
            if variant == .noAnimation { proxy.scrollTo("note", anchor: .bottom) }
            else { withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo("note", anchor: variant == .center ? .center : .bottom) } }
        }
    }
}

@Suite("Note keyboard probe", .serialized) @MainActor
struct NoteKeyboardProbeTests {
    private func all(_ v: UIView) -> [UIView] { [v] + v.subviews.flatMap(all) }

    @Test(arguments: ProbeVariant.allCases)
    func probe(_ variant: ProbeVariant) async throws {
        ProbeLog.lines = []; ProbeLog.start = Date()
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        var keyboard = CGRect.zero
        let token = NotificationCenter.default.addObserver(forName: UIResponder.keyboardWillChangeFrameNotification, object: nil, queue: .main) { n in
            let f = (n.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect) ?? .zero
            MainActor.assumeIsolated { keyboard = f; ProbeLog.add("kbd frame \(f)") }
        }
        defer { NotificationCenter.default.removeObserver(token) }
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: ProbeForm(variant: variant))
        window.makeKeyAndVisible()
        try await Task.sleep(for: .seconds(1))
        let text = try #require(all(window).first { $0 is UITextView || $0 is UITextField })
        let scroll = try #require(all(window).compactMap { $0 as? UIScrollView }.first { !($0 is UITextView) })
        func snap(_ tag: String) {
            let t = text.convert(text.bounds, to: nil)
            ProbeLog.add("\(tag) note \(Int(t.minY))-\(Int(t.maxY)) off \(Int(scroll.contentOffset.y)) inset \(Int(scroll.adjustedContentInset.bottom)) content \(Int(scroll.contentSize.height)) bounds \(Int(scroll.bounds.height))")
        }
        snap("before")
        text.becomeFirstResponder()
        for _ in 0..<12 { try await Task.sleep(for: .milliseconds(200)); snap("open") }
        for w in scene.windows { for v in all(w) {
            let n = String(describing: type(of: v)), f = v.convert(v.bounds, to: nil)
            if n.contains("Accessory") || n.contains("Toolbar") || (v as? UILabel)?.text == "Done" || n.contains("InputSetHost") {
                ProbeLog.add("view \(n) \(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))x\(Int(f.height))") }
        } }
        (text as? UITextView)?.insertText("a")
        for _ in 0..<4 { try await Task.sleep(for: .milliseconds(200)); snap("typed") }
        text.resignFirstResponder()
        try await Task.sleep(for: .milliseconds(600))
        window.isHidden = true
        Issue.record("PROBE \(variant.rawValue) iOS \(UIDevice.current.systemVersion) screen \(scene.screen.bounds.size) kbd \(keyboard)\n\(ProbeLog.lines.joined(separator: "\n"))")
    }
}
