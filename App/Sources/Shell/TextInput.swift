import DeskCore
import UIKit

/// Single-line text field that works without being first responder.
final class DeskField: UIView, PointerTarget, KeyTarget {
    var text = "" { didSet { if text != oldValue { clampCaret(); setNeedsDisplay() } } }
    var placeholder: String { didSet { setNeedsDisplay() } }
    var isSecure = false
    var onChange: ((String) -> Void)?, onSubmit: ((String) -> Void)?, onKey: ((KeyPress) -> Bool)?
    private var caret = 0, anchor = 0, hasFocus = false, blinkOn = true, offset: CGFloat = 0
    private var blink: Timer?
    private let font = UIFont.systemFont(ofSize: 14)
    private let inset: CGFloat = 9

    init(_ placeholder: String = "", text: String = "", secure: Bool = false, submit: ((String) -> Void)? = nil) {
        self.placeholder = placeholder; isSecure = secure; onSubmit = submit
        super.init(frame: .zero)
        self.text = text; caret = text.count; anchor = caret
        backgroundColor = Theme.field; layer.cornerRadius = 7; layer.borderWidth = 1; clipsToBounds = true
        contentMode = .redraw; isAccessibilityElement = true; accessibilityLabel = placeholder
        heightAnchor.constraint(equalToConstant: 32).isActive = true
        setContentHuggingPriority(.defaultLow, for: .horizontal)
        focusChanged(false)
    }
    required init?(coder: NSCoder) { fatalError() }

    private var shown: String { isSecure ? String(repeating: "•", count: text.count) : text }
    private func x(_ i: Int) -> CGFloat { (String(shown.prefix(i)) as NSString).size(withAttributes: [.font: font]).width }
    private var range: Range<Int> { min(caret, anchor)..<max(caret, anchor) }
    private func clampCaret() { caret = min(caret, text.count); anchor = min(anchor, text.count) }

    override func draw(_ rect: CGRect) {
        let h = font.lineHeight, y = (bounds.height - h) / 2, w = bounds.width - inset * 2
        let cx = x(caret)
        if cx - offset > w { offset = cx - w }
        if cx < offset { offset = cx }
        let left = inset - offset
        if text.isEmpty { (placeholder as NSString).draw(at: CGPoint(x: inset, y: y), withAttributes: [.font: font, .foregroundColor: Theme.faint]) }
        if hasFocus, !range.isEmpty {
            Theme.accent.withAlphaComponent(0.4).setFill()
            UIRectFill(CGRect(x: left + x(range.lowerBound), y: y, width: x(range.upperBound) - x(range.lowerBound), height: h))
        }
        (shown as NSString).draw(at: CGPoint(x: left, y: y), withAttributes: [.font: font, .foregroundColor: Theme.text])
        if hasFocus, blinkOn { Theme.text.setFill(); UIRectFill(CGRect(x: left + cx, y: y, width: 1.5, height: h)) }
    }

    func focusChanged(_ f: Bool) {
        hasFocus = f; blinkOn = true
        layer.borderColor = (f ? Theme.accent : Theme.line).cgColor
        blink?.invalidate(); blink = nil
        if f { blink = Timer.scheduledTimer(withTimeInterval: 0.55, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.blinkOn.toggle(); self?.setNeedsDisplay() } } }
        setNeedsDisplay()
    }
    func selectAll() { anchor = 0; caret = text.count; setNeedsDisplay() }

    func cursor(at p: CGPoint) -> CursorStyle? { .text }
    func pointer(_ e: PointerEvent) -> Bool {
        guard e.phase == .down || e.phase == .drag, e.button == .left, let root = Desktop.shared.view else { return e.phase == .down }
        let px = root.convert(e.location, to: self).x - inset + offset
        var best = 0
        while best < text.count, (x(best) + x(best + 1)) / 2 < px { best += 1 }
        caret = best
        if e.phase == .down {
            if e.clicks >= 2 { selectAll() } else if !e.modifiers.contains(.shift) { anchor = best }
        }
        blinkOn = true; setNeedsDisplay()
        return true
    }

    func insert(_ s: String) {
        let clean = s.filter { !$0.isNewline }
        var a = Array(text); let r = range
        a.replaceSubrange(r, with: Array(clean))
        caret = r.lowerBound + clean.count; anchor = caret
        text = String(a); blinkOn = true; setNeedsDisplay(); onChange?(text)
    }

    func key(_ k: KeyPress) -> Bool {
        if onKey?(k) == true { return true }
        let cmd = !k.modifiers.isDisjoint(with: [.command, .control]), shift = k.modifiers.contains(.shift)
        func go(_ i: Int) { caret = min(max(i, 0), text.count); if !shift { anchor = caret }; blinkOn = true; setNeedsDisplay() }
        switch k.code {
        case .enter: onSubmit?(text); return true
        case .left: go(cmd ? 0 : (!shift && !range.isEmpty ? range.lowerBound : k.modifiers.contains(.option) ? word(-1) : caret - 1)); return true
        case .right: go(cmd ? text.count : (!shift && !range.isEmpty ? range.upperBound : k.modifiers.contains(.option) ? word(1) : caret + 1)); return true
        case .home, .up: go(0); return true
        case .end, .down: go(text.count); return true
        case .backspace:
            if range.isEmpty { anchor = cmd ? 0 : k.modifiers.contains(.option) ? word(-1) : max(0, caret - 1) }
            insert(""); return true
        case .delete: if range.isEmpty { anchor = min(text.count, caret + 1) }; insert(""); return true
        default: break
        }
        guard cmd else { return false }
        switch k.code {
        case .letter("a"): selectAll()
        case .letter("c"), .letter("x"):
            if !isSecure, !range.isEmpty { UIPasteboard.general.string = String(Array(text)[range]); if k.code == .letter("x") { insert("") } }
        case .letter("v"): if let s = UIPasteboard.general.string { insert(s) }
        default: return false
        }
        return true
    }
    private func word(_ d: Int) -> Int {
        let a = Array(text); var i = caret
        if d < 0 { while i > 0, a[i - 1] == " " { i -= 1 }; while i > 0, a[i - 1] != " " { i -= 1 } } else {
            while i < a.count, a[i] == " " { i += 1 }; while i < a.count, a[i] != " " { i += 1 }
        }
        return i
    }
}

/// Lets a UITextView on the external screen be edited without first-responder status.
final class TextViewDriver: NSObject, KeyTarget {
    private static let drivers = NSMapTable<UITextView, TextViewDriver>.weakToStrongObjects()
    static func driver(for tv: UITextView) -> TextViewDriver {
        if let d = drivers.object(forKey: tv) { return d }
        let d = TextViewDriver(tv); drivers.setObject(d, forKey: tv); return d
    }
    private weak var view: UITextView?
    private let caretView = UIView()
    private var highlights: [UIView] = [], anchor = 0, head = 0, undo: [(String, Int)] = [], redo: [(String, Int)] = []
    private var hasFocus = false

    private init(_ tv: UITextView) { view = tv; super.init(); caretView.backgroundColor = Theme.accent; caretView.isUserInteractionEnabled = false }

    func focusChanged(_ f: Bool) { hasFocus = f; refresh() }

    func pointer(_ e: PointerEvent, at p: CGPoint) {
        guard let v = view, e.phase == .down || e.phase == .drag, e.button == .left, let pos = v.closestPosition(to: p) else { return }
        let i = v.offset(from: v.beginningOfDocument, to: pos)
        head = i
        if e.phase == .down {
            if e.clicks >= 2 {
                let s = v.text as NSString
                let r = e.clicks == 2 ? wordRange(s, i) : s.lineRange(for: NSRange(location: min(i, s.length), length: 0))
                anchor = r.location; head = NSMaxRange(r)
            } else if !e.modifiers.contains(.shift) { anchor = i }
        }
        refresh()
    }
    private func wordRange(_ s: NSString, _ i: Int) -> NSRange {
        let set = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_"))
        func ok(_ n: Int) -> Bool { UnicodeScalar(s.character(at: n)).map(set.contains) ?? true }
        var a = i, b = i
        while a > 0, ok(a - 1) { a -= 1 }
        while b < s.length, ok(b) { b += 1 }
        return NSRange(location: a, length: b - a)
    }

    private var range: NSRange { NSRange(location: min(anchor, head), length: abs(anchor - head)) }

    private func replace(_ r: NSRange, _ s: String) {
        guard let v = view, v.isEditable else { return }
        undo.append((v.text, head)); if undo.count > 200 { undo.removeFirst() }
        redo = []
        apply((v.text as NSString).replacingCharacters(in: r, with: s), caret: r.location + (s as NSString).length)
    }
    private func apply(_ s: String, caret: Int) {
        guard let v = view else { return }
        let keep = v.contentOffset
        v.text = s; anchor = min(caret, (s as NSString).length); head = anchor
        v.layoutIfNeeded(); v.contentOffset = keep
        v.delegate?.textViewDidChange?(v)
        refresh(reveal: true)
    }
    func insert(_ text: String) { replace(range, text) }

    func key(_ k: KeyPress) -> Bool {
        guard let v = view else { return false }
        let s = v.text as NSString, shift = k.modifiers.contains(.shift), cmd = !k.modifiers.isDisjoint(with: [.command, .control])
        anchor = min(anchor, s.length); head = min(head, s.length)
        func go(_ i: Int) { head = min(max(i, 0), s.length); if !shift { anchor = head }; refresh(reveal: true) }
        func vertical(_ d: CGFloat) {
            guard let p = v.position(from: v.beginningOfDocument, offset: head) else { return }
            let r = v.caretRect(for: p)
            if let q = v.closestPosition(to: CGPoint(x: r.midX, y: d < 0 ? r.minY + d : r.maxY + d)) { go(v.offset(from: v.beginningOfDocument, to: q)) }
        }
        switch k.code {
        case .enter: insert("\n")
        case .tab: insert("\t")
        case .left: go(cmd ? s.lineRange(for: NSRange(location: head, length: 0)).location : !shift && range.length > 0 ? range.location : head > 0 ? s.rangeOfComposedCharacterSequence(at: head - 1).location : 0)
        case .right: go(cmd ? lineEnd(s) : !shift && range.length > 0 ? NSMaxRange(range) : head < s.length ? NSMaxRange(s.rangeOfComposedCharacterSequence(at: head)) : head)
        case .up: cmd ? go(0) : vertical(-4)
        case .down: cmd ? go(s.length) : vertical(4)
        case .pageUp: vertical(-v.bounds.height * 0.8)
        case .pageDown: vertical(v.bounds.height * 0.8)
        case .home: go(s.lineRange(for: NSRange(location: head, length: 0)).location)
        case .end: go(lineEnd(s))
        case .backspace: if range.length > 0 { insert("") } else if head > 0 { replace(s.rangeOfComposedCharacterSequence(at: head - 1), "") }
        case .delete: if range.length > 0 { insert("") } else if head < s.length { replace(s.rangeOfComposedCharacterSequence(at: head), "") }
        case .letter("a") where cmd: anchor = 0; head = s.length; refresh()
        case .letter("c") where cmd, .letter("x") where cmd:
            if range.length > 0 { UIPasteboard.general.string = s.substring(with: range); if k.code == .letter("x") { insert("") } }
        case .letter("v") where cmd: if let t = UIPasteboard.general.string { insert(t) }
        case .letter("z") where cmd:
            if shift { if let r = redo.popLast() { undo.append((v.text, head)); apply(r.0, caret: r.1) } } else if let u = undo.popLast() { redo.append((v.text, head)); apply(u.0, caret: u.1) }
        default: return false
        }
        return true
    }
    private func lineEnd(_ s: NSString) -> Int {
        var end = 0; s.getLineStart(nil, end: nil, contentsEnd: &end, for: NSRange(location: head, length: 0)); return end
    }

    private func refresh(reveal: Bool = false) {
        highlights.forEach { $0.removeFromSuperview() }; highlights = []
        guard let v = view else { return }
        let n = (v.text as NSString).length
        anchor = min(anchor, n); head = min(head, n)
        guard hasFocus, let p = v.position(from: v.beginningOfDocument, offset: head) else { caretView.removeFromSuperview(); return }
        let r = v.caretRect(for: p)
        caretView.frame = CGRect(x: r.minX, y: r.minY, width: 2, height: max(r.height, 14))
        caretView.isHidden = !v.isEditable
        v.addSubview(caretView)
        if range.length > 0, let a = v.position(from: v.beginningOfDocument, offset: range.location), let b = v.position(from: a, offset: range.length), let tr = v.textRange(from: a, to: b) {
            for sr in v.selectionRects(for: tr) where sr.rect.width > 0 {
                let h = UIView(frame: sr.rect); h.backgroundColor = Theme.accent.withAlphaComponent(0.35); h.isUserInteractionEnabled = false
                v.addSubview(h); highlights.append(h)
            }
        }
        if reveal { v.scrollRectToVisible(caretView.frame.insetBy(dx: 0, dy: -8), animated: false) }
    }
}
