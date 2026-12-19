import AppKit

struct ProofDraft {
    struct Change: Decodable, Equatable {
        let row: Int
        let column: Int
        let from: String
        let to: String
    }
    private struct Result: Decodable { let changes: [Change] }

    let rows: [[String]]
    let start: TableCell?
    let boxes: [CGRect]

    init(text: String, boxes: [CGRect]) {
        rows = text.components(separatedBy: "\n").map { [$0] }
        start = nil
        self.boxes = boxes
    }

    init(table: TextTable, range: CellRange) {
        rows = table.values(range)
        start = range.first
        boxes = [table.rect(range)]
    }

    var preview: String { TableOutput.tsv.render(rows) }

    func prompt() throws -> String {
        guard !preview.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ProofReply.Failure.invalid }
        let bytes = try JSONEncoder().encode(["rows": rows])
        guard bytes.count <= 48_000 else { throw ProofReply.Failure.incomplete }
        return String(decoding:bytes,as:UTF8.self)
    }

    // Treat every reply as a proposed patch against the exact snapshot. Never
    // let a model supply dimensions, delete a cell or rewrite other selections.
    func validate(_ response: String) throws -> [Change] {
        guard response.utf8.count <= 128_000,
              let result = try? JSONDecoder().decode(Result.self,from:Data(response.utf8)),
              result.changes.count <= 200 else { throw ProofReply.Failure.invalid }
        var seen = Set<Int>()
        for change in result.changes {
            let r = change.row, c = change.column
            guard rows.indices.contains(r), rows[r].indices.contains(c),
                  seen.insert(r * rows[0].count + c).inserted,
                  rows[r][c].utf8.elementsEqual(change.from.utf8),
                  !change.from.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
                  !change.to.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
                  change.to.rangeOfCharacter(from:.newlines.union(.controlCharacters)) == nil,
                  change.to.utf8.count <= change.from.utf8.count * 2 + 32
            else { throw ProofReply.Failure.invalid }
        }
        return result.changes.filter { $0.from != $0.to }.sorted { ($0.row,$0.column) < ($1.row,$1.column) }
    }

    func location(_ change: Change) -> TableCell {
        TableCell(row:(start?.row ?? 0)+change.row, column:(start?.column ?? 0)+change.column)
    }

    func replacing(_ changes: [Change]) -> String {
        var lines = rows.map { $0[0] }
        for change in changes { lines[change.row] = change.to }
        return lines.joined(separator:"\n")
    }

    // Render a new image without metadata or pixels between selected lines.
    // Never fall back to the full image if a small or invalid crop fails.
    func crop(_ bitmap: CGImage, size: CGSize) -> CGImage? {
        guard size.width > 0, size.height > 0, !boxes.isEmpty else { return nil }
        let scale = CGAffineTransform(scaleX: CGFloat(bitmap.width)/size.width, y: CGFloat(bitmap.height)/size.height)
        let imageRect = CGRect(x:0,y:0,width:bitmap.width,height:bitmap.height)
        let regions = boxes.map { $0.applying(scale).integral.intersection(imageRect) }.filter { !$0.isEmpty }
        let rect = regions.reduce(CGRect.null) { $0.union($1) }
        guard !rect.isEmpty, rect.width <= 4096, rect.height <= 4096, rect.width * rect.height <= 6_000_000,
              let g = rgbaContext(Int(rect.width),Int(rect.height)) else { return nil }
        g.setFillColor(gray:1,alpha:1)
        g.fill(CGRect(origin:.zero,size:rect.size))
        g.translateBy(x:-rect.minX,y:-rect.minY)
        g.clip(to: regions)
        g.draw(bitmap,in:imageRect)
        return g.makeImage()
    }
}

extension ProofMessage.Service {
    static var supportsClaude: Bool {
        if #available(macOS 27, *) { return true }
        return false
    }

    func helper(supportsClaude: Bool = Self.supportsClaude) -> String? {
        switch self {
        case .openAI, .bedrock: "CropTackProof"
        case .anthropic: supportsClaude ? "CropTackClaude" : nil
        }
    }
}

// Launch only on explicit Send. Credentials, pixels, and text never appear
// in arguments, environment variables, logs or a temporary file.
enum ProofTransport {
    static func send(_ request: ProofMessage) async throws -> String {
        guard let helper = request.service.helper() else { throw ProofReply.Failure.unavailable }
        let process = Process()
        let bundle = Bundle.main
        let directory = bundle.bundleIdentifier == nil
            ? bundle.executableURL?.deletingLastPathComponent() : bundle.bundleURL.appendingPathComponent("Contents/Helpers")
        process.executableURL = directory?.appendingPathComponent(helper)
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try Task.checkCancellation()
        try process.run()
        return try await withTaskCancellationHandler {
            defer { if process.isRunning { process.terminate() } }
            try Task.checkCancellation()
            let payload = try JSONEncoder().encode(request)
            let writer = input.fileHandleForWriting
            _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
            try writer.write(contentsOf:payload)
            try writer.close()
            let data = try output.fileHandleForReading.readToEnd() ?? Data()
            try Task.checkCancellation()
            guard let reply = try? JSONDecoder().decode(ProofReply.self,from:data) else {
                throw ProofReply.Failure.unavailable
            }
            switch reply {
            case .result(let value): return value
            case .failure(let error): throw error
            }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
    }
}
