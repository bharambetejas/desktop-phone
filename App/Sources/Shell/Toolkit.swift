import DeskCore
import UIKit

/// Colors resolve per trait, so light and dark both work on the external screen.
enum Theme {
    private static func pair(_ light: UInt32, _ dark: UInt32) -> UIColor { UIColor { $0.userInterfaceStyle == .dark ? hex(dark) : hex(light) } }
    static func hex(_ v: UInt32) -> UIColor { UIColor(red: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1) }
    /// App colours for bare icons: dark ones are lightened in dark mode so they stay visible.
    static func icon(_ v: UInt32) -> UIColor {
        UIColor { t in
            let c = hex(v); var w: CGFloat = 0; c.getWhite(&w, alpha: nil)
            guard t.userInterfaceStyle == .dark, w < 0.5 else { return c }
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0; c.getRed(&r, green: &g, blue: &b, alpha: nil)
            let k = 0.3 + (0.5 - w); return UIColor(red: r + (1 - r) * k, green: g + (1 - g) * k, blue: b + (1 - b) * k, alpha: 1)
        }
    }
    static let window = pair(0xFBFBFC, 0x1F2126), panel = pair(0xF0F1F4, 0x282B31), field = pair(0xFFFFFF, 0x17191D)
    static let text = pair(0x1B1D22, 0xECEDEF), dim = pair(0x5C616B, 0xA3A8B2), faint = pair(0x858B96, 0x7C828D)
    static let line = pair(0xD7DAE0, 0x3A3E46), hover = pair(0xE4E7EC, 0x353941), danger = pair(0xC9362B, 0xFF7066)
    static let accents: [(String, UInt32)] = [("Blue", 0x2F6FED), ("Teal", 0x0E8A83), ("Green", 0x2E8B45), ("Orange", 0xC9600C), ("Red", 0xCB3A45), ("Graphite", 0x5D6675)]
    static var accent: UIColor { hex(accents[min(max(Settings.shared.accent, 0), accents.count - 1)].1) }
    static let mono = UIFont.monospacedSystemFont(ofSize: 13, weight: .regular)
}

func label(_ s: String, size: CGFloat = 14, weight: UIFont.Weight = .regular, color: UIColor = Theme.text, lines: Int = 1) -> UILabel {
    let l = UILabel(); l.text = s; l.font = .systemFont(ofSize: size, weight: weight); l.textColor = color; l.numberOfLines = lines
    l.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    return l
}

final class DeskButton: UIButton, PointerTarget {
    enum Kind { case plain, filled, danger }
    private var hovering = false { didSet { setNeedsUpdateConfiguration() } }
    var isActive = false { didSet { setNeedsUpdateConfiguration() } }

    init(_ title: String? = nil, symbol: String? = nil, kind: Kind = .plain, help: String? = nil, action: @escaping () -> Void) {
        super.init(frame: .zero)
        var c = UIButton.Configuration.plain()
        c.title = title
        c.image = symbol.flatMap { UIImage(systemName: $0) }
        c.preferredSymbolConfigurationForImage = .init(pointSize: 13, weight: .medium)
        c.imagePadding = 6; c.contentInsets = .init(top: 6, leading: title == nil ? 7 : 11, bottom: 6, trailing: title == nil ? 7 : 11)
        c.background.cornerRadius = 7; c.titleLineBreakMode = .byTruncatingTail
        c.titleTextAttributesTransformer = .init { var a = $0; a.font = .systemFont(ofSize: 13, weight: .medium); return a }
        configuration = c
        accessibilityLabel = help ?? title
        configurationUpdateHandler = { [weak self] b in
            guard let self else { return }
            var c = b.configuration
            let strong = kind != .plain
            c?.baseForegroundColor = strong ? .white : self.isActive ? Theme.accent : Theme.text
            let base: UIColor = kind == .filled ? Theme.accent : kind == .danger ? Theme.hex(0xC9362B) : self.hovering || self.isActive ? Theme.hover : .clear
            c?.background.backgroundColor = b.isHighlighted ? base.withAlphaComponent(0.6) : base
            b.alpha = b.isEnabled ? 1 : 0.4
            b.configuration = c
        }
        addAction(UIAction { _ in action() }, for: .touchUpInside)
        setContentHuggingPriority(.required, for: .horizontal)
    }
    required init?(coder: NSCoder) { fatalError() }

    func pointer(_ e: PointerEvent) -> Bool {
        switch e.phase {
        case .enter: hovering = true; if let t = accessibilityLabel, configuration?.title == nil { Desktop.shared.view.showTooltip(t, for: self) }
        case .exit: hovering = false; Desktop.shared.view.hideTooltip()
        case .down:
            guard e.button == .left, isEnabled else { return false }
            isHighlighted = true; return true
        case .drag: isHighlighted = bounds.contains(Desktop.shared.view.convert(e.location, to: self))
        case .up:
            let fire = isHighlighted; isHighlighted = false
            if fire { sendActions(for: .touchUpInside) }
        default: break
        }
        return false
    }
    func cursor(at p: CGPoint) -> CursorStyle? { isEnabled ? .hand : .arrow }
}

func stack(_ axis: NSLayoutConstraint.Axis, _ views: [UIView], spacing: CGFloat = 8, align: UIStackView.Alignment = .fill, insets: UIEdgeInsets = .zero) -> UIStackView {
    let s = UIStackView(arrangedSubviews: views); s.axis = axis; s.spacing = spacing; s.alignment = align
    s.isLayoutMarginsRelativeArrangement = true; s.insetsLayoutMarginsFromSafeArea = false
    s.directionalLayoutMargins = .init(top: insets.top, leading: insets.left, bottom: insets.bottom, trailing: insets.right)
    return s
}
func spacer() -> UIView { let v = UIView(); v.setContentHuggingPriority(.init(1), for: .horizontal); v.setContentHuggingPriority(.init(1), for: .vertical); v.setContentCompressionResistancePriority(.init(1), for: .horizontal); return v }
func toolbar(_ views: [UIView]) -> UIView {
    let s = stack(.horizontal, views, spacing: 4, align: .center, insets: .init(top: 5, left: 8, bottom: 5, right: 8))
    s.backgroundColor = Theme.panel
    s.heightAnchor.constraint(equalToConstant: 42).isActive = true
    return s
}
func labeled(_ title: String, _ v: UIView) -> UIView {
    let l = label(title, size: 13, color: Theme.dim); l.widthAnchor.constraint(equalToConstant: 130).isActive = true
    return stack(.horizontal, [l, v], spacing: 10, align: .center)
}
func textArea(mono: Bool = true, editable: Bool = true) -> UITextView {
    let t = UITextView(usingTextLayoutManager: false)
    t.font = mono ? Theme.mono : .systemFont(ofSize: 15); t.textColor = Theme.text; t.backgroundColor = Theme.field
    t.isEditable = editable; t.textContainerInset = .init(top: 10, left: 8, bottom: 10, right: 8); t.autocorrectionType = .no
    return t
}

extension UIView {
    func pin(_ v: UIView, _ i: UIEdgeInsets = .zero) {
        v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v)
        NSLayoutConstraint.activate([v.leadingAnchor.constraint(equalTo: leadingAnchor, constant: i.left), v.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -i.right),
                                     v.topAnchor.constraint(equalTo: topAnchor, constant: i.top), v.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -i.bottom)])
    }
    @discardableResult func width(_ w: CGFloat) -> Self { widthAnchor.constraint(equalToConstant: w).isActive = true; return self }
    @discardableResult func height(_ h: CGFloat) -> Self { heightAnchor.constraint(equalToConstant: h).isActive = true; return self }
}

struct MenuItem {
    var title: String, symbol: String?, enabled = true, checked = false, destructive = false, separator = false
    var action: () -> Void
    init(_ title: String, _ symbol: String? = nil, enabled: Bool = true, checked: Bool = false, destructive: Bool = false, action: @escaping () -> Void) {
        self.title = title; self.symbol = symbol; self.enabled = enabled; self.checked = checked; self.destructive = destructive; self.action = action
    }
    static var divider: MenuItem { var m = MenuItem("") {}; m.separator = true; return m }
}

struct ListRow: Equatable {
    var id: String, title: String, symbol: String = "doc", detail: String = "", trailing: String = "", tint: UIColor = Theme.dim, indent = 0
}

/// Table with hover, multi-select, keyboard movement, double-click and context menus.
final class ListView: UIView, PointerTarget, KeyTarget, UITableViewDataSource, ScrollTarget {
    var rows: [ListRow] = [] { didSet { guard rows != oldValue else { return }; selection.formIntersection(rows.map(\.id)); table.reloadData(); empty.isHidden = !rows.isEmpty } }
    private(set) var selection: Set<String> = []
    var onOpen: ((ListRow) -> Void)?, onSelect: ((ListRow) -> Void)?, onMenu: ((ListRow?) -> [MenuItem])?, onKey: ((KeyPress) -> Bool)?
    var singleClickOpens = false
    let empty = label("", size: 14, color: Theme.faint, lines: 0)
    private let table = UITableView(), rowHeight: CGFloat
    private var hover: Int?, lead: Int?, hasFocus = false

    init(empty text: String = "Nothing here yet", rowHeight: CGFloat = 32) {
        self.rowHeight = rowHeight
        super.init(frame: .zero)
        table.backgroundColor = .clear; table.separatorStyle = .none; table.rowHeight = rowHeight; table.dataSource = self
        table.register(UITableViewCell.self, forCellReuseIdentifier: "c"); table.contentInsetAdjustmentBehavior = .never
        pin(table)
        empty.text = text; empty.textAlignment = .center; empty.translatesAutoresizingMaskIntoConstraints = false; addSubview(empty)
        NSLayoutConstraint.activate([empty.centerXAnchor.constraint(equalTo: centerXAnchor), empty.centerYAnchor.constraint(equalTo: centerYAnchor), empty.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -40)])
    }
    required init?(coder: NSCoder) { fatalError() }

    var selected: [ListRow] { rows.filter { selection.contains($0.id) } }
    func setSelection(_ ids: Set<String>) { selection = ids; lead = rows.firstIndex { ids.contains($0.id) }; table.reloadData() }

    func tableView(_ t: UITableView, numberOfRowsInSection s: Int) -> Int { rows.count }
    func tableView(_ t: UITableView, cellForRowAt i: IndexPath) -> UITableViewCell {
        let c = t.dequeueReusableCell(withIdentifier: "c", for: i), r = rows[i.row], on = selection.contains(r.id)
        c.contentView.subviews.forEach { $0.removeFromSuperview() }
        c.backgroundColor = .clear; c.selectionStyle = .none
        let icon = UIImageView(image: UIImage(systemName: r.symbol)); icon.tintColor = on && hasFocus ? .white : r.tint; icon.contentMode = .scaleAspectFit; icon.width(18)
        let fg = on && hasFocus ? UIColor.white : Theme.text, sub = on && hasFocus ? UIColor.white : Theme.dim
        let t1 = label(r.title, color: fg); t1.lineBreakMode = .byTruncatingMiddle
        var mid: [UIView] = [t1]
        if !r.detail.isEmpty, rowHeight > 40 { mid = [stack(.vertical, [t1, label(r.detail, size: 12, color: sub)], spacing: 1)] } else if !r.detail.isEmpty { mid.append(label(r.detail, size: 12, color: sub)) }
        let tr = label(r.trailing, size: 12, color: sub); tr.setContentCompressionResistancePriority(.required, for: .horizontal)
        let s = stack(.horizontal, [icon] + mid + [spacer(), tr], spacing: 9, align: .center, insets: .init(top: 0, left: 10 + CGFloat(r.indent) * 16, bottom: 0, right: 10))
        s.layer.cornerRadius = 6
        s.backgroundColor = on ? (hasFocus ? Theme.accent : Theme.hover) : hover == i.row ? Theme.hover.withAlphaComponent(0.6) : .clear
        c.contentView.pin(s, .init(top: 1, left: 6, bottom: 1, right: 6))
        c.isAccessibilityElement = true; c.accessibilityLabel = [r.title, r.detail, r.trailing].filter { !$0.isEmpty }.joined(separator: ", ")
        return c
    }
    private func index(_ e: PointerEvent) -> Int? {
        let y = Desktop.shared.view.convert(e.location, to: table).y
        let i = Int(floor(y / rowHeight)); return rows.indices.contains(i) && y >= 0 ? i : nil
    }
    private func setHover(_ n: Int?) {
        guard n != hover else { return }
        let old = hover; hover = n
        let changed = [old, n].compactMap { $0 }.filter { rows.indices.contains($0) }.map { IndexPath(row: $0, section: 0) }
        table.reconfigureRows(at: changed)
    }
    func scroll(dx: CGFloat, dy: CGFloat) -> Bool {
        let maxY = max(0, table.contentSize.height - table.bounds.height); guard maxY > 0 else { return false }
        table.contentOffset.y = min(max(table.contentOffset.y + dy, 0), maxY); table.flashScrollIndicators(); return true
    }
    func pointer(_ e: PointerEvent) -> Bool {
        switch e.phase {
        case .move, .enter: setHover(index(e))
        case .exit: setHover(nil)
        case .down:
            let i = index(e)
            if let i {
                let id = rows[i].id
                if e.button == .right { if !selection.contains(id) { selection = [id] } } else if !e.modifiers.isDisjoint(with: [.command, .control]) { selection.formSymmetricDifference([id]) } else if e.modifiers.contains(.shift), let l = lead {
                    selection = Set(rows[min(l, i)...max(l, i)].map(\.id))
                } else { selection = [id] }
                if !e.modifiers.contains(.shift) { lead = i }
            } else { selection = [] }
            table.reloadData()
            if e.button == .right { if let m = onMenu?(i.map { rows[$0] }), !m.isEmpty { Desktop.shared.view.showMenu(m, at: e.location) } } else if let i {
                onSelect?(rows[i])
                if rows.indices.contains(i), e.clicks == 2 || singleClickOpens { onOpen?(rows[i]) }
            }
            return true
        default: break
        }
        return false
    }
    func focusChanged(_ f: Bool) { hasFocus = f; table.reloadData() }
    func insert(_ text: String) {
        // Type-to-select.
        if let i = rows.firstIndex(where: { $0.title.lowercased().hasPrefix(text.lowercased()) }) { move(to: i) }
    }
    private func move(to i: Int) {
        guard rows.indices.contains(i) else { return }
        lead = i; selection = [rows[i].id]; table.reloadData()
        table.scrollToRow(at: IndexPath(row: i, section: 0), at: .none, animated: false); onSelect?(rows[i])
    }
    func key(_ k: KeyPress) -> Bool {
        if onKey?(k) == true { return true }
        guard k.modifiers.isDisjoint(with: [.command, .control, .option]) else { return false }
        switch k.code {
        case .up: move(to: max((lead ?? 1) - 1, 0))
        case .down: move(to: min((lead ?? -1) + 1, rows.count - 1))
        case .enter: if let r = selected.first { onOpen?(r) }
        default: return false
        }
        return true
    }
}

/// Runs async work, showing any error as a dialog.
func attempt(_ title: String, _ work: @escaping () async throws -> Void) {
    Task { do { try await work() } catch is CancellationError {} catch { Desktop.shared.alert(title, error.localizedDescription) } }
}
