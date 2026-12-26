import SwiftUI
import UIKit

/// The four modifier keys. Tap one to use it with the next key or click, double-tap to lock it,
/// or hold it down while pressing other keys.
enum Mod: CaseIterable { case shift, control, option, command }

@MainActor
@Observable
final class RemoteKeys {
    enum Hold { case off, once, locked }
    struct State {
        var hold = Hold.off, touching = false, used = false, spent = false, before = Hold.off, tapped = Date.distantPast
        var down: Bool { hold != .off || touching }
    }
    private(set) var mods: [Mod: State] = [:]
    @ObservationIgnored let mac: Bool
    @ObservationIgnored var send: (Int, Bool) -> Void = { _, _ in }

    init(mac: Bool) { self.mac = mac }

    /// Names that macOS Screen Sharing and Linux each understand.
    private func symbol(_ m: Mod) -> Int {
        switch m {
        case .shift: 0xffe1
        case .control: 0xffe3
        case .option: mac ? 0xffe7 : 0xffe9
        case .command: 0xffeb
        }
    }

    func isDown(_ m: Mod) -> Bool { mods[m]?.down ?? false }

    private func change(_ m: Mod, _ edit: (inout State) -> Void) {
        var s = mods[m] ?? State()
        let was = s.down
        edit(&s)
        mods[m] = s
        if s.down != was { send(symbol(m), s.down) }
    }

    func modDown(_ m: Mod) {
        change(m) { $0.before = $0.hold; $0.touching = true; $0.used = false }
    }

    /// iOS took the finger away: that wasn't a tap.
    func modCancel(_ m: Mod) {
        guard mods[m]?.touching == true else { return }
        change(m) { $0.touching = false; $0.hold = $0.before }
    }

    func modUp(_ m: Mod) {
        guard mods[m]?.touching == true else { return }     // everything was released meanwhile
        change(m) { s in
            s.touching = false
            s.spent = false
            if s.used { s.hold = .off; return }         // it was held for another key
            let quick = Date.now.timeIntervalSince(s.tapped) < 0.4
            s.tapped = .now
            s.hold = switch s.before {
            case .off: .once
            case .once: quick ? .locked : .off
            case .locked: .off
            }
        }
    }

    func toggleShiftLock() { change(.shift) { $0.hold = $0.hold == .locked ? .off : .locked } }

    func key(_ sym: Int) {
        for m in Mod.allCases where mods[m]?.touching == true { mods[m]?.used = true }
        send(sym, true)
        send(sym, false)
    }

    /// A new key press. A modifier tapped once belongs to one key only, even if that key is still down.
    func press(_ sym: Int) {
        letGo()
        key(sym)
        for m in Mod.allCases where mods[m]?.hold == .once { mods[m]?.spent = true }
    }

    /// Release the modifiers that a key has used up, but not one tapped since.
    func letGo() {
        for m in Mod.allCases where mods[m]?.hold == .once && mods[m]?.spent == true { change(m) { $0.hold = .off; $0.spent = false } }
    }

    /// After a click or a shortcut, a modifier that was tapped once lets go.
    func finish() {
        for m in Mod.allCases {
            if mods[m]?.touching == true { mods[m]?.used = true }
            else if mods[m]?.hold == .once { change(m) { $0.hold = .off } }
        }
    }

    func shortcut(_ with: [Mod], _ sym: Int) {
        let extra = with.filter { !isDown($0) }
        extra.forEach { send(symbol($0), true) }
        key(sym)
        extra.reversed().forEach { send(symbol($0), false) }
        finish()
    }

    /// Never leave a modifier pressed on the other computer.
    func releaseAll() {
        for m in Mod.allCases { change(m) { $0 = State() } }
    }

    /// The connection was replaced, and the other computer has already let go of everything.
    func forget() { mods = [:] }
}

struct KeyCap {
    enum Kind { case char(Int, Int), special(Int), mod(Mod), shiftLock, page }
    let label: String, shifted: String?, name: String, kind: Kind, width: CGFloat

    static func char(_ a: Character, _ b: Character, _ w: CGFloat = 1) -> KeyCap {
        KeyCap(label: a.isLetter ? String(b) : String(a), shifted: a.isLetter ? nil : String(b), name: String(a),
               kind: .char(Int(a.unicodeScalars.first!.value), Int(b.unicodeScalars.first!.value)), width: w)
    }
    static func special(_ label: String, _ name: String, _ sym: Int, _ w: CGFloat = 1) -> KeyCap {
        KeyCap(label: label, shifted: nil, name: name, kind: .special(sym), width: w)
    }
    static func mod(_ m: Mod, mac: Bool, _ w: CGFloat = 1) -> KeyCap {
        let (l, n) = switch m {
        case .shift: ("⇧", "Shift")
        case .control: (mac ? "⌃" : "Ctrl", "Control")
        case .option: (mac ? "⌥" : "Alt", mac ? "Option" : "Alt")
        case .command: (mac ? "⌘" : "Super", mac ? "Command" : "Super")
        }
        return KeyCap(label: l, shifted: nil, name: n, kind: .mod(m), width: w)
    }

    private static func chars(_ plain: String, _ shifted: String) -> [KeyCap] { zip(plain, shifted).map { char($0, $1) } }
    private static let arrows: [KeyCap] = [special("←", "Left", 0xff51, 0.8), special("↑", "Up", 0xff52, 0.8),
                                           special("↓", "Down", 0xff54, 0.8), special("→", "Right", 0xff53, 0.8)]
    private static func space(_ w: CGFloat) -> KeyCap { special("space", "Space", 0x20, w) }

    /// A whole Mac keyboard, for iPad.
    static func full(mac: Bool) -> [[KeyCap]] {
        [[special("esc", "Escape", 0xff1b, 1.5)] + (1...12).map { special("F\($0)", "F\($0)", 0xffbd + $0) } + [special("⌦", "Forward delete", 0xffff, 1.5)],
         chars("`1234567890-=", "~!@#$%^&*()_+") + [special("⌫", "Delete", 0xff08, 2)],
         [special("⇥", "Tab", 0xff09, 1.5)] + chars("qwertyuiop[]", "QWERTYUIOP{}") + [char("\\", "|", 1.5)],
         [KeyCap(label: "⇪", shifted: nil, name: "Shift lock", kind: .shiftLock, width: 1.75)] + chars("asdfghjkl;'", "ASDFGHJKL:\"") + [special("⏎", "Return", 0xff0d, 2.25)],
         [mod(.shift, mac: mac, 2.25)] + chars("zxcvbnm,./", "ZXCVBNM<>?") + [mod(.shift, mac: mac, 2.75)],
         [mod(.control, mac: mac, 1.2), mod(.option, mac: mac, 1.2), mod(.command, mac: mac, 1.5), space(5.2),
          mod(.command, mac: mac, 1.5), mod(.option, mac: mac, 1.2)] + arrows]
    }

    /// Two pages of bigger keys, for iPhone and narrow windows.
    static func compact(mac: Bool, symbols: Bool) -> [[KeyCap]] {
        let page = KeyCap(label: symbols ? "ABC" : "123", shifted: nil, name: symbols ? "Letters" : "Numbers and symbols", kind: .page, width: 1.4)
        let top = [special("esc", "Escape", 0xff1b, 1.2), special("⇥", "Tab", 0xff09, 1.2), mod(.control, mac: mac, 1.2), mod(.option, mac: mac, 1.2),
                   mod(.command, mac: mac, 1.4)] + arrows
        let bottom = [page, char(",", "<"), space(4.2), char(".", ">"), special("⏎", "Return", 0xff0d, 2)]
        let back = special("⌫", "Delete", 0xff08, 1.5)
        if symbols {
            return [top, chars("1234567890", "!@#$%^&*()"), chars("`-=[]\\;'/", "~_+{}|:\"?"),
                    [mod(.shift, mac: mac, 1.5), special("⇱", "Home", 0xff50), special("⇲", "End", 0xff57), special("⇞", "Page up", 0xff55),
                     special("⇟", "Page down", 0xff56), special("⌦", "Forward delete", 0xffff), back], bottom]
        }
        return [top, chars("qwertyuiop", "QWERTYUIOP"), chars("asdfghjkl", "ASDFGHJKL"),
                [mod(.shift, mac: mac, 1.5)] + chars("zxcvbnm", "ZXCVBNM") + [back], bottom]
    }
}

/// Draws the keys and follows each finger itself, so chords and fast typing work.
final class KeyboardUIView: UIView {
    final class Cap: UILabel {
        var activate: () -> Void = {}
        override func accessibilityActivate() -> Bool { activate(); return true }
    }
    private let keys: RemoteKeys
    private var rows: [[KeyCap]] = [], caps: [[Cap]] = []
    private let short: Bool
    private var compact = false, symbols = false
    private var fingers: [UITouch: (Int, Int)] = [:]
    private var repeating: Timer?, repeatingTouch: UITouch?

    init(keys: RemoteKeys, short: Bool) {
        self.keys = keys
        self.short = short
        compact = short
        super.init(frame: .zero)
        isMultipleTouchEnabled = true
        build()
    }
    required init?(coder: NSCoder) { fatalError() }

    static let compactBelow: CGFloat = 640
    /// `short`: an iPhone on its side.
    static func height(width: CGFloat, short: Bool) -> CGFloat {
        if short { return 5 * 32 + 6 }
        if width < compactBelow { return 5 * 46 + 8 }
        return 5 * rowHeight(width) + 36 + 8
    }
    private static func rowHeight(_ w: CGFloat) -> CGFloat { min(56, max(42, w / 15 * 0.8)) }

    private func build() {
        lift()
        caps.flatMap { $0 }.forEach { $0.removeFromSuperview() }
        rows = compact ? KeyCap.compact(mac: keys.mac, symbols: symbols) : KeyCap.full(mac: keys.mac)
        caps = rows.enumerated().map { r, row in
            row.enumerated().map { c, k in
                let l = Cap()
                l.textAlignment = .center
                l.numberOfLines = 2
                l.adjustsFontSizeToFitWidth = true
                l.minimumScaleFactor = 0.6
                l.layer.cornerRadius = 7
                l.layer.cornerCurve = .continuous
                l.clipsToBounds = true
                l.isAccessibilityElement = true
                l.accessibilityLabel = k.name
                l.accessibilityTraits = .keyboardKey
                l.activate = { [weak self] in self?.down(k); self?.up(k) }
                addSubview(l)
                return l
            }
        }
        refresh()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let small = short || bounds.width < Self.compactBelow
        if small != compact { compact = small; build() }
        let gap: CGFloat = compact ? 5 : 6
        var y: CGFloat = 4
        for (r, row) in rows.enumerated() {
            let h = short ? 32 : compact ? 46 : r == 0 ? 36 : Self.rowHeight(bounds.width)
            let units = row.reduce(0) { $0 + $1.width }
            // a short row of letters is centered instead of stretched
            let unit = (bounds.width - gap) / max(units, compact ? 10 : 15)
            var x = (bounds.width - unit * units) / 2
            for (c, k) in row.enumerated() {
                caps[r][c].frame = CGRect(x: x + gap / 2, y: y + gap / 2, width: unit * k.width - gap, height: h - gap)
                x += unit * k.width
            }
            y += h
        }
    }

    /// Show which modifiers are on, and capitals while Shift is down.
    func refresh() {
        let shift = keys.isDown(.shift), pressed = Array(fingers.values)
        for (r, row) in rows.enumerated() {
            for (c, k) in row.enumerated() {
                let l = caps[r][c], touched = pressed.contains { $0 == (r, c) }
                var back = UIColor(white: 1, alpha: 0.17), fore = UIColor.white
                var size: CGFloat = short ? 16 : compact ? 19 : 18
                l.text = k.label
                switch k.kind {
                case .char(let a, let b):
                    if (97...122).contains(a) { l.text = String(UnicodeScalar(UInt8(shift ? b : a))) }
                    else if let s = k.shifted {
                        if compact { l.text = shift ? s : k.label } else { l.text = "\(s)\n\(k.label)"; size = 14 }
                    }
                case .special:
                    back = UIColor(white: 1, alpha: k.name == "Space" ? 0.17 : 0.09)
                    if k.label.count > 1 { size = 13 }
                case .mod(let m):
                    let hold = keys.mods[m]?.hold ?? .off
                    back = hold == .locked ? .systemBlue : keys.isDown(m) ? .white : UIColor(white: 1, alpha: 0.09)
                    fore = keys.isDown(m) && hold != .locked ? .black : .white
                    if k.label.count > 1 { size = 13 }
                    l.accessibilityValue = hold == .locked ? "Locked" : keys.isDown(m) ? "On" : nil
                case .shiftLock:
                    back = keys.mods[.shift]?.hold == .locked ? .systemBlue : UIColor(white: 1, alpha: 0.09)
                case .page:
                    back = UIColor(white: 1, alpha: 0.09); size = 15
                }
                if touched, fore == .white, back != .systemBlue { back = UIColor(white: 1, alpha: 0.42) }
                l.font = .systemFont(ofSize: size)
                l.textColor = fore
                l.backgroundColor = back
            }
        }
    }

    private func hit(_ p: CGPoint) -> (Int, Int)? {
        for (r, row) in caps.enumerated() {
            for (c, l) in row.enumerated() where l.frame.insetBy(dx: -3.5, dy: -3.5).contains(p) { return (r, c) }
        }
        return nil
    }

    private func down(_ k: KeyCap, again: Bool = false) {
        switch k.kind {
        case .char(let a, let b):
            if !again { keys.letGo() }
            let sym = keys.isDown(.shift) ? b : a
            if again { keys.key(sym) } else { keys.press(sym) }
        case .special(let s): if again { keys.key(s) } else { keys.press(s) }
        case .mod(let m): keys.modDown(m)
        case .shiftLock: keys.toggleShiftLock()
        case .page: break
        }
    }
    private func up(_ k: KeyCap, cancelled: Bool = false) {
        switch k.kind {
        case .char, .special: keys.letGo()
        case .mod(let m): if cancelled { keys.modCancel(m) } else { keys.modUp(m) }
        case .shiftLock: break
        case .page: if !cancelled { symbols.toggle(); build() }
        }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for t in touches {
            guard let at = hit(t.location(in: self)) else { continue }
            let k = rows[at.0][at.1]
            fingers[t] = at
            down(k)
            switch k.kind {
            case .char, .special: startRepeat(k, t)
            default: break
            }
        }
        refresh()
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { ended(touches) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { ended(touches, cancelled: true) }

    private func ended(_ touches: Set<UITouch>, cancelled: Bool = false) {
        for t in touches {
            if t === repeatingTouch { stopRepeat() }
            guard let at = fingers.removeValue(forKey: t) else { continue }
            up(rows[at.0][at.1], cancelled: cancelled)
        }
        refresh()
    }

    /// Let go of every key, for when the keys are about to change or go away.
    private func lift() {
        stopRepeat()
        let held = fingers.values.map { rows[$0.0][$0.1] }
        fingers = [:]
        for k in held { if case .page = k.kind { continue }; up(k, cancelled: true) }
    }

    private func startRepeat(_ k: KeyCap, _ t: UITouch) {
        stopRepeat()
        repeatingTouch = t
        repeating = Timer.scheduledTimer(withTimeInterval: 0.45, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.repeating = Timer.scheduledTimer(withTimeInterval: 0.045, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.down(k, again: true) }
                }
            }
        }
    }
    private func stopRepeat() { repeating?.invalidate(); repeating = nil; repeatingTouch = nil }

    override func willMove(toWindow w: UIWindow?) {
        super.willMove(toWindow: w)
        if w == nil { lift(); keys.releaseAll() }
    }
}

private struct KeyboardKeys: UIViewRepresentable {
    let keys: RemoteKeys
    let short: Bool
    let mods: [Mod: RemoteKeys.State]       // so a change redraws the keys
    func makeUIView(context: Context) -> KeyboardUIView { KeyboardUIView(keys: keys, short: short) }
    func updateUIView(_ v: KeyboardUIView, context: Context) { v.refresh() }
}

extension RemoteKeys.State: Equatable {}

/// Shortcut buttons above the keys.
struct RemoteKeyboard: View {
    let keys: RemoteKeys
    let type: (String) -> Void
    @State private var width: CGFloat = 0
    @Environment(\.verticalSizeClass) private var tall
    private var short: Bool { tall == .compact }

    private struct Shortcut: Identifiable {
        let id: String, icon: String, mods: [Mod], sym: Int
    }
    private var shortcuts: [Shortcut] {
        let main: Mod = keys.mac ? .command : .control
        func s(_ id: String, _ icon: String, _ c: Character, _ m: [Mod]? = nil) -> Shortcut {
            Shortcut(id: id, icon: icon, mods: m ?? [main], sym: Int(c.unicodeScalars.first!.value))
        }
        let edit = [s("Copy", "doc.on.doc", "c"), s(keys.mac ? "Paste on Mac" : "Paste There", "doc.on.clipboard", "v"), s("Cut", "scissors", "x"),
                    s("Undo", "arrow.uturn.backward", "z"), s("Select All", "selection.pin.in.out", "a"),
                    s("Save", "square.and.arrow.down", "s"), s("Find", "text.magnifyingglass", "f"),
                    s("New Tab", "plus.square", "t"), s("Close", "xmark.square", "w")]
        guard keys.mac else { return edit }
        return [s("Spotlight", "magnifyingglass", " "),
                Shortcut(id: "Last App", icon: "arrow.left.arrow.right.square", mods: [.command], sym: 0xff09),
                Shortcut(id: "Mission Control", icon: "rectangle.3.group", mods: [.control], sym: 0xff52)] + edit
    }

    var body: some View {
        VStack(spacing: 0) {
            if !short { ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(shortcuts) { s in
                        Button { keys.shortcut(s.mods, s.sym) } label: {
                            Label(s.id, systemImage: s.icon).font(.footnote.weight(.medium)).fixedSize()
                                .padding(.horizontal, 12).frame(height: 34)
                                .background(.white.opacity(0.12), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    // types what is on the iPad's clipboard, since the two clipboards are separate
                    Text("From this device:").font(.footnote).foregroundStyle(.secondary).fixedSize().padding(.leading, 8)
                    PasteButton(payloadType: String.self) { if let t = $0.first { keys.releaseAll(); type(t) } }
                        .labelStyle(.titleAndIcon).buttonBorderShape(.capsule).controlSize(.small)
                        .accessibilityLabel("Type this device's clipboard")
                }
                .padding(.horizontal, 10)
            }
            .scrollIndicators(.hidden)
            .padding(.vertical, 6) }
            KeyboardKeys(keys: keys, short: short, mods: keys.mods)
                .id(short)
                .frame(height: KeyboardUIView.height(width: width, short: short))
                .padding(.horizontal, 4)
        }
        .foregroundStyle(.white)
        .onGeometryChange(for: CGFloat.self) { $0.size.width - 8 } action: { width = $0 }
        .background(Color(white: 0.11).ignoresSafeArea(edges: .bottom))
    }
}

/// What the fingers do on a remote screen.
struct GestureGuide: View {
    @Environment(\.dismiss) private var dismiss
    let mac: Bool
    let trackpad: Bool

    private var rows: [(String, String, String)] {
        var r = trackpad
            ? [("hand.point.up.left", "Move the pointer", "Slide one finger anywhere on the picture"),
               ("hand.tap", "Click", "Tap. Tap twice to double-click"),
               ("hand.draw", "Drag or select", "Press and hold until the pointer glows, then slide")]
            : [("hand.tap", "Click", "Tap the spot. Tap twice to double-click"),
               ("hand.draw", "Drag or select", "Slide one finger"),
               ("contextualmenu.and.cursorarrow", "Right click", "Press and hold")]
        r += [("contextualmenu.and.cursorarrow", trackpad ? "Right click" : "Right click, too", "Tap with two fingers"),
              ("arrow.up.and.down", "Scroll", "Slide two fingers"),
              ("plus.magnifyingglass", "Zoom in", "Pinch. While zoomed, the picture follows the pointer")]
        if mac {
            r += [("rectangle.3.group", "Mission Control", "Swipe up with three fingers"),
                  ("macwindow.on.rectangle", "App windows", "Swipe down with three fingers"),
                  ("arrow.left.and.right.square", "Switch spaces", "Swipe left or right with three fingers")]
        }
        return r + [("command", "Shortcuts", "On the keyboard, tap \(mac ? "⌘" : "Ctrl") and then a key. Double-tap it to lock it")]
    }

    var body: some View {
        NavigationStack {
            List(rows, id: \.1) { r in
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(r.1).font(.body.weight(.medium))
                        Text(r.2).font(.subheadline).foregroundStyle(.secondary)
                    }
                } icon: { Image(systemName: r.0) }
            }
            .navigationTitle("Gestures")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } } }
        }
    }
}
