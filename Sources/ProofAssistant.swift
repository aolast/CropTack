import AppKit

extension ProofMessage.Service {
    var title: String {
        switch self {
        case .openAI: L10n.aiOpenAI
        case .anthropic: L10n.aiClaude
        case .bedrock: L10n.aiBedrock
        }
    }
}

extension ProofReply.Failure {
    var explanation: String {
        switch self {
        case .credentials: L10n.aiCredentials
        case .model: L10n.aiInvalidConfig
        case .unavailable: L10n.aiFailure
        case .incomplete: L10n.aiTooLong
        case .network: L10n.aiNetwork
        case .invalid: L10n.aiInvalidReply
        }
    }
}

// The original editor remains intact under this temporary child panel. Only
// accepting validated suggestions can mutate its draft or the grid history.
final class ProofAssistant: ReadingStrip {
    private struct Account {
        var model = ""
        var key = ""
        var region = ""
    }
    private static var accounts = [ProofMessage.Service:Account]()
    private static var last = ProofMessage.Service.openAI
    private weak var owner: ReadingStrip?
    private let draft: ProofDraft
    private let apply: ([ProofDraft.Change]) -> Void
    private let provider = NSPopUpButton()
    let model = NSTextField()
    let key = NSSecureTextField()
    private let region = NSTextField()
    let attach = NSButton(checkboxWithTitle:L10n.aiAttach,target:nil,action:nil)
    private let status = NSTextField(wrappingLabelWithString:"")
    private var image: CGImage?
    private var job: Task<Void,Never>?
    private var choices = [NSButton]()
    private(set) var changes = [ProofDraft.Change]()
    private var service: ProofMessage.Service { ProofMessage.Service.allCases[provider.indexOfSelectedItem] }
    var generate: @Sendable (ProofMessage) async throws -> String = ProofTransport.send
    override var canBecomeKey: Bool { true }

    init(owner: ReadingStrip, draft: ProofDraft, apply: @escaping ([ProofDraft.Change]) -> Void) {
        self.owner = owner
        self.draft = draft
        self.apply = apply
        super.init()
        targetRect = owner.targetRect
        Self.configure(provider, last: Self.last, supportsClaude: ProofMessage.Service.supportsClaude)
        provider.setAccessibilityLabel(L10n.aiProvider)
        provider.target = self
        provider.action = #selector(loadAccount)
        for (field,name,width) in [(model,L10n.aiModel,228),(region,L10n.aiRegion,198),(key,L10n.aiKey,260)] {
            field.setAccessibilityLabel(name)
            field.placeholderString = name
            field.usesSingleLineMode = true
            field.cell?.isScrollable = true
            field.frame = CGRect(x:0,y:0,width:width,height:24)
        }
        attach.target = self
        attach.action = #selector(toggleImage)
        attach.sizeToFit()
        status.font = DesignTokens.Font.caption
        status.alignment = .center
    }

    static func configure(_ provider: NSPopUpButton, last: ProofMessage.Service, supportsClaude: Bool) {
        provider.autoenablesItems = false
        for service in ProofMessage.Service.allCases {
            let enabled = service.helper(supportsClaude: supportsClaude) != nil
            provider.addItem(withTitle: enabled ? service.title : L10n.aiClaudeRequires27)
            provider.lastItem?.isEnabled = enabled
            if enabled && service == last { provider.selectItem(at: provider.numberOfItems - 1) }
        }
        provider.sizeToFit()
    }

    func present(on pin: Pin) {
        owner?.ignoresMouseEvents = true
        owner?.alphaValue = 0
        level = pin.level
        pin.addChildWindow(self,ordered:.above)
        loadAccount()
        makeKey()
        makeFirstResponder(model.stringValue.isEmpty ? model : key)
    }

    @objc private func loadAccount() {
        makeFirstResponder(nil)
        let account = Self.accounts[service] ?? Account()
        model.stringValue = account.model
        key.stringValue = account.key
        region.stringValue = account.region
        configureForm()
    }

    @objc private func forget() {
        key.abortEditing()
        key.stringValue = ""
        Self.accounts[service]?.key = ""
        makeFirstResponder(key)
    }

    private func message(_ value: String) -> NSTextField {
        let text = NSTextField(wrappingLabelWithString:value)
        text.font = DesignTokens.Font.caption
        text.alignment = .center
        text.frame = CGRect(x:0,y:0,width:454,height:ceil(text.sizeThatFits(CGSize(width:454,height:200)).height))
        return text
    }

    private func configureForm(error: String = "") {
        guard let pin = parent as? Pin else { return }
        clear()
        addRow([provider,label(L10n.aiModel),model], height:42)
        if service == .bedrock { addRow([label(L10n.aiRegion),region]) }
        addRow([label(L10n.aiKey),key,button(L10n.aiClear,#selector(forget))])
        let note = message(L10n.aiKeyNote)
        note.textColor = .secondaryLabelColor
        addRow([note],height:note.frame.height+8)
        let scope = message(draft.start == nil ? L10n.aiTextScope(service.title) :
            L10n.aiGridScope(String(draft.rows.count),String(draft.rows[0].count),service.title))
        addRow([scope],height:scope.frame.height+8)
        let scroll = NSScrollView(frame:CGRect(x:0,y:0,width:452,height:70))
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let text = NSTextView(frame:scroll.contentView.bounds)
        text.font = .monospacedSystemFont(ofSize:12,weight:.regular)
        text.isEditable = false
        text.string = draft.preview
        text.setAccessibilityLabel(L10n.aiSource)
        text.textContainer?.widthTracksTextView = true
        text.autoresizingMask = .width
        scroll.documentView = text
        addRow([scroll],height:78)
        addRow([attach])
        if let image {
            let preview = NSImageView(frame:CGRect(x:0,y:0,width:452,height:88))
            preview.image = NSImage(cgImage:image,size:.zero)
            preview.imageScaling = .scaleProportionallyUpOrDown
            preview.setAccessibilityLabel(L10n.aiCrop)
            addRow([preview],height:92)
        }
        status.textColor = error == L10n.aiNoChanges ? .secondaryLabelColor : DesignTokens.Color.error
        status.stringValue = error
        status.frame = CGRect(x:0,y:0,width:454,height:32)
        addRow([status],height:34)
        addRow([button(L10n.cancel,#selector(cancelOperation(_:))),button(L10n.aiSend,#selector(send),primary:true)],height:40)
        show(on:pin)
    }

    @objc func toggleImage() {
        guard let pin = parent as? Pin else { return }
        makeFirstResponder(nil)
        image = nil
        if attach.state == .on {
            image = draft.crop(pin.bitmap,size:pin.picture.imageSize)
            if image == nil {
                attach.state = .off
                configureForm(error:L10n.aiCropError)
                return
            }
        }
        configureForm()
    }

    @objc func send() {
        guard job == nil, service.helper() != nil, let pin = parent as? Pin, makeFirstResponder(nil) else { return }
        status.textColor = DesignTokens.Color.error
        let account = Account(model:model.stringValue.trimmingCharacters(in:.whitespacesAndNewlines),
                              key:key.stringValue.trimmingCharacters(in:.whitespacesAndNewlines),
                              region:region.stringValue.trimmingCharacters(in:.whitespacesAndNewlines))
        guard !account.key.isEmpty, !account.model.isEmpty, service != .bedrock || !account.region.isEmpty else {
            status.stringValue = L10n.aiRequired
            return
        }
        let prompt: String
        do { prompt = try draft.prompt() }
        catch { status.stringValue = L10n.aiTooLong; return }
        let service = service
        Self.last = service
        Self.accounts[service] = account
        clear()
        addRow([label(L10n.aiWait(service.title)),button(L10n.aiStop,#selector(cancelOperation(_:)))])
        show(on:pin)
        job = Task { [weak self,generate,image,draft] in
            do {
                let bytes = try await Self.encode(image)
                try Task.checkCancellation()
                let reply = try await generate(ProofMessage(service:service, model:account.model,
                    region:account.region,key:account.key,prompt:prompt,png:bytes))
                try Task.checkCancellation()
                let suggestions = try draft.validate(reply)
                guard let self, parent != nil else { return }
                job = nil
                if suggestions.isEmpty { configureForm(error:L10n.aiNoChanges) }
                else { review(suggestions) }
            } catch {
                guard let self, !Task.isCancelled, parent != nil else { return }
                job = nil
                configureForm(error:((error as? ProofReply.Failure) ?? .unavailable).explanation)
            }
        }
    }

    private nonisolated static func encode(_ image: CGImage?) async throws -> Data? {
        try image.map(PNG.data)
    }

    private final class SuggestionList: NSView {
        override var isFlipped: Bool { true }
    }

    // Mark the changed span on both sides without splitting graphemes.
    private func comparison(_ value: String, against other: String, proposed: Bool) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString:value)
        field.isSelectable = true
        field.setAccessibilityLabel(proposed ? L10n.aiProposed : L10n.aiOriginal)
        let prefix = zip(value,other).prefix { $0 == $1 }.count
        let rest = value.dropFirst(prefix)
        let suffix = zip(rest.reversed(),other.dropFirst(prefix).reversed()).prefix { $0 == $1 }.count
        let span = rest.startIndex..<rest.index(rest.endIndex,offsetBy:-suffix)
        let text = NSMutableAttributedString(string:value,attributes:[
            .font:NSFont.monospacedSystemFont(ofSize:13,weight:.regular), .foregroundColor:NSColor.labelColor
        ])
        text.addAttributes([.backgroundColor:NSColor.controlAccentColor.withAlphaComponent(0.24),
                            .underlineStyle:NSUnderlineStyle.single.rawValue],range:NSRange(span,in:value))
        field.attributedStringValue = text
        let size = field.sizeThatFits(CGSize(width:168,height:CGFloat.greatestFiniteMagnitude))
        field.frame = CGRect(x:proposed ? 262 : 88,y:0,width:168,height:ceil(size.height))
        return field
    }

    private func review(_ suggestions: [ProofDraft.Change]) {
        guard let pin = parent as? Pin else { return }
        clear()
        changes = suggestions
        let title = message(L10n.aiCheck)
        addRow([title],height:42)
        let header = NSView(frame:CGRect(x:0,y:0,width:452,height:26))
        for (i,name) in [L10n.aiOriginal,L10n.aiProposed].enumerated() {
            let title = label(name)
            title.setFrameOrigin(CGPoint(x:88+i*174,y:4))
            header.addSubview(title)
        }
        addRow([header])
        let list = SuggestionList()
        var height: CGFloat = 0
        for change in changes {
            let address = draft.start == nil ? L10n.aiLine(String(change.row+1)) : draft.location(change).address
            let choice = NSButton(checkboxWithTitle:address,target:nil,action:nil)
            choice.state = .on
            choices.append(choice)
            let before = comparison(change.from,against:change.to,proposed:false)
            let after = comparison(change.to,against:change.from,proposed:true)
            choice.frame = CGRect(x:0,y:height+4,width:86,height:26)
            list.addSubview(choice)
            for field in [before,after] {
                field.frame.origin.y = height+7
                list.addSubview(field)
            }
            height += max(34,before.frame.height+14,after.frame.height+14)
        }
        list.frame = CGRect(x:0,y:0,width:430,height:height)
        let scroll = NSScrollView(frame:CGRect(x:0,y:0,width:452,height:min(238,height)))
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = list
        addRow([scroll],height:scroll.frame.height)
        addRow([button(L10n.cancel,#selector(cancelOperation(_:))),button(L10n.aiUse,#selector(accept),primary:true)],height:42)
        show(on:pin)
    }

    @objc func accept() {
        let accepted = zip(choices,changes).compactMap { $0.state == .on ? $1 : nil }
        dismiss()
        if !accepted.isEmpty { apply(accepted) }
    }

    override func cancelOperation(_ sender: Any?) { dismiss() }
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.keyCode == 53, (firstResponder as? NSTextView)?.hasMarkedText() != true {
            dismiss()
            return
        }
        super.sendEvent(event)
    }

    func dismiss(restoreFocus: Bool = true) {
        job?.cancel()
        job = nil
        guard let owner else { detach(); return }
        owner.assistant = nil
        owner.alphaValue = 1
        owner.ignoresMouseEvents = false
        detach()
        if restoreFocus {
            if owner.canBecomeKey { owner.makeKey() } else { owner.parent?.makeKey() }
        }
    }
}
