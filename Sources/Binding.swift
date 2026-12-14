import AppKit
import Carbon.HIToolbox

struct Binding: Hashable, Codable {
    static let letters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789").map(String.init)
    static let codes: [UInt32] = [0,11,8,2,14,3,5,4,34,38,40,37,46,45,31,35,12,15,1,17,32,9,13,7,16,6,29,18,19,20,21,23,22,26,28,25]
    static let flags = [controlKey, optionKey, shiftKey, cmdKey].map(UInt32.init)
    static let symbols = ["⌃", "⌥", "⇧", "⌘"]
    let code: UInt32
    let modifiers: UInt32
    var valid: Bool {
        Self.codes.contains(code) && modifiers & UInt32(controlKey | optionKey | cmdKey) != 0
            && modifiers & ~Self.flags.reduce(0, |) == 0
    }
    var display: String {
        let prefix = Self.flags.indices.filter { modifiers & Self.flags[$0] != 0 }.map { Self.symbols[$0] }.joined()
        return prefix + Self.letters[Self.codes.firstIndex(of: code) ?? 0]
    }
}

final class ShortcutEditor: NSView {
    private let apply: ([Binding]) -> Int?
    private var buttons = [[NSButton]](), menus = [NSPopUpButton](), notes = [NSTextField]()
    private let status = NSTextField(wrappingLabelWithString: "")
    var close: (() -> Void)?

    init(current: [Binding], conflict: Int?, apply: @escaping ([Binding]) -> Int?) {
        self.apply = apply
        super.init(frame: CGRect(x: 0, y: 0, width: 564, height: 328))
        let hint = NSTextField(wrappingLabelWithString: L10n.keyInstructions)
        hint.frame = CGRect(x: 12, y: 278, width: 540, height: 46)
        addSubview(hint)
        for (i, command) in CaptureShortcut.allCases.enumerated() {
            let y = 239 - i * 82
            let label = NSTextField(labelWithString: command.title)
            label.frame = CGRect(x: 12, y: y+4, width: 210, height: 20)
            addSubview(label)
            let binding = current.indices.contains(i) ? current[i] : Binding(code: command.code, modifiers: ShortcutPair.controlOption.modifiers)
            var row = [NSButton]()
            for (j, flag) in Binding.flags.enumerated() {
                let b = NSButton(checkboxWithTitle: Binding.symbols[j], target: self, action: #selector(reset))
                b.state = (binding.modifiers & flag) != 0 ? .on : .off
                b.frame = CGRect(x: 224 + j*58, y: y, width: 56, height: 30)
                addSubview(b)
                row.append(b)
            }
            buttons.append(row)
            let menu = NSPopUpButton(frame: CGRect(x: 466, y: y, width: 84, height: 30))
            menu.addItems(withTitles: Binding.letters)
            menu.selectItem(at: Binding.codes.firstIndex(of: binding.code) ?? 0)
            menu.target = self
            menu.action = #selector(reset)
            menu.setAccessibilityLabel(command.title)
            addSubview(menu)
            menus.append(menu)
            let note = NSTextField(wrappingLabelWithString: "")
            note.frame = CGRect(x: 12, y: y-44, width: 540, height: 40)
            note.textColor = .systemRed
            addSubview(note)
            notes.append(note)
        }
        status.frame = CGRect(x: 12, y: 50, width: 540, height: 54)
        status.textColor = .secondaryLabelColor
        addSubview(status)
        if let conflict { failed(conflict) }
        let back = NSButton(title: L10n.close, target: self, action: #selector(cancel))
        let save = NSButton(title: L10n.changeKeys, target: self, action: #selector(commit))
        back.frame = CGRect(x: 232, y: 6, width: 134, height: 32)
        save.frame = CGRect(x: 374, y: 6, width: 180, height: 32)
        save.bezelColor = .controlAccentColor
        addSubview(back)
        addSubview(save)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func cancel() { close?() }
    @objc private func reset() {
        notes.forEach { $0.stringValue = "" }
        status.stringValue = ""
    }
    private func failed(_ index: Int) {
        notes[index].stringValue = L10n.shortcutConflict
        status.stringValue = L10n.shortcutHelp
    }
    @objc func commit() {
        reset()
        let keys = menus.indices.map { index in
            var mods: UInt32 = 0
            for (i, button) in buttons[index].enumerated() where button.state == .on { mods |= Binding.flags[i] }
            return Binding(code: Binding.codes[menus[index].indexOfSelectedItem], modifiers: mods)
        }
        for i in keys.indices where !keys[i].valid || (i > 0 && keys[i] == keys[0]) {
            notes[i].stringValue = L10n.hotkeyInvalid
            return
        }
        if let index = apply(keys) { failed(index) }
        else { status.stringValue = L10n.keysApplied }
    }
}
