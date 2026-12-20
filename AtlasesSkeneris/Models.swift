import Foundation
import UIKit
import Vision

struct RowItem: Identifiable, Codable, Equatable {
    var id = UUID()
    var bin: String
    var article: String
    var quantity: String
    var sheet: String
    var done: Bool = false
}

struct SheetRecord: Identifiable, Codable, Equatable {
    var id = UUID()
    var code: String
    var fingerprint: String
    var rowCount: Int
    var date: Date = Date()
}

final class Store: ObservableObject {
    @Published var rows: [RowItem] = [] { didSet { save() } }
    @Published var sheets: [SheetRecord] = [] { didSet { save() } }

    private let rowsKey = "atlases.rows.v1"
    private let sheetsKey = "atlases.sheets.v1"
    private var loading = false

    init() {
        loading = true
        if let data = UserDefaults.standard.data(forKey: rowsKey),
           let decoded = try? JSONDecoder().decode([RowItem].self, from: data) {
            rows = decoded
        }
        if let data = UserDefaults.standard.data(forKey: sheetsKey),
           let decoded = try? JSONDecoder().decode([SheetRecord].self, from: data) {
            sheets = decoded
        }
        loading = false
    }

    private func save() {
        guard !loading else { return }
        if let data = try? JSONEncoder().encode(rows) {
            UserDefaults.standard.set(data, forKey: rowsKey)
        }
        if let data = try? JSONEncoder().encode(sheets) {
            UserDefaults.standard.set(data, forKey: sheetsKey)
        }
    }

    var sortedRows: [RowItem] {
        rows.sorted {
            let a = $0.bin.uppercased()
            let b = $1.bin.uppercased()
            if a != b { return a.localizedStandardCompare(b) == .orderedAscending }
            return $0.article.localizedStandardCompare($1.article) == .orderedAscending
        }
    }

    var nextRow: RowItem? { sortedRows.first { !$0.done } }
    var doneCount: Int { rows.filter { $0.done }.count }

    /// Returns number of rows added, or -1 if this sheet was already scanned.
    func addSheet(code: String, newRows: [RowItem]) -> Int {
        let fingerprint = Self.fingerprint(code: code, rows: newRows)
        if sheets.contains(where: { $0.fingerprint == fingerprint }) {
            return -1
        }
        sheets.append(SheetRecord(code: code, fingerprint: fingerprint, rowCount: newRows.count))
        rows.append(contentsOf: newRows)
        return newRows.count
    }

    static func fingerprint(code: String, rows: [RowItem]) -> String {
        let parts = rows.map { "\($0.bin.uppercased())|\($0.article.uppercased())|\($0.quantity)" }.sorted()
        return code.uppercased() + "#" + parts.joined(separator: ";")
    }

    func markDone(_ id: UUID) {
        if let i = rows.firstIndex(where: { $0.id == id }) { rows[i].done = true }
    }

    func toggleDone(_ id: UUID) {
        if let i = rows.firstIndex(where: { $0.id == id }) { rows[i].done.toggle() }
    }

    func delete(_ id: UUID) {
        rows.removeAll { $0.id == id }
    }

    func update(_ row: RowItem) {
        if let i = rows.firstIndex(where: { $0.id == row.id }) { rows[i] = row }
    }

    func addManual(bin: String, article: String, quantity: String) {
        rows.append(RowItem(bin: bin.uppercased(), article: article, quantity: quantity, sheet: "Manuāli"))
    }

    func clearAll() {
        rows = []
        sheets = []
    }
}

// MARK: - OCR

enum OCR {
    /// Recognizes text lines in one image, top to bottom.
    static func lines(in image: UIImage, completion: @escaping ([String]) -> Void) {
        guard let cg = image.cgImage else { completion([]); return }
        let request = VNRecognizeTextRequest { req, _ in
            let observations = (req.results as? [VNRecognizedTextObservation]) ?? []
            let sorted = observations.sorted {
                if abs($0.boundingBox.midY - $1.boundingBox.midY) > 0.012 {
                    return $0.boundingBox.midY > $1.boundingBox.midY
                }
                return $0.boundingBox.minX < $1.boundingBox.minX
            }
            let texts = sorted.compactMap { $0.topCandidates(1).first?.string }
            DispatchQueue.main.async { completion(texts) }
        }
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.recognitionLanguages = ["en-US"]
        let handler = VNImageRequestHandler(cgImage: cg, orientation: cgOrientation(image.imageOrientation), options: [:])
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try handler.perform([request])
            } catch {
                DispatchQueue.main.async { completion([]) }
            }
        }
    }

    private static func cgOrientation(_ o: UIImage.Orientation) -> CGImagePropertyOrientation {
        switch o {
        case .up: return .up
        case .down: return .down
        case .left: return .left
        case .right: return .right
        case .upMirrored: return .upMirrored
        case .downMirrored: return .downMirrored
        case .leftMirrored: return .leftMirrored
        case .rightMirrored: return .rightMirrored
        @unknown default: return .up
        }
    }

    // Bin examples: A01H4, A02L1B, B11F3C, C05D6
    private static let binRegex = try! NSRegularExpression(
        pattern: "\\b[A-Za-z]\\d{1,2}[A-Za-z]\\d[A-Za-z]?\\b"
    )
    private static let sheetRegex = try! NSRegularExpression(
        pattern: "\\b\\d{5,6}[A-Za-z]?\\b"
    )

    static func sheetCode(from lines: [String]) -> String {
        for line in lines {
            let ns = line as NSString
            if let m = sheetRegex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) {
                return ns.substring(with: m.range).uppercased()
            }
        }
        return "Lapa"
    }

    static func parse(lines: [String], sheet: String) -> [RowItem] {
        var result: [RowItem] = []
        for (index, rawLine) in lines.enumerated() {
            let line = rawLine.replacingOccurrences(of: "  ", with: " ")
            let ns = line as NSString
            guard let match = binRegex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else {
                continue
            }
            let bin = ns.substring(with: match.range).uppercased()
            var rest = ns.replacingCharacters(in: match.range, with: " ")
            rest = rest.trimmingCharacters(in: .whitespaces)
            var tokens = rest.split(separator: " ").map(String.init)
            var quantity = "1"
            // Quantity: last purely numeric token (1...9999) that is not a long article code.
            if let qi = tokens.lastIndex(where: { tok in
                tok.allSatisfy { $0.isNumber } && tok.count <= 4
            }) {
                quantity = tokens[qi]
                tokens.remove(at: qi)
            }
            var article = tokens.joined(separator: " ")
            if article.isEmpty, index + 1 < lines.count {
                let next = lines[index + 1]
                let nns = next as NSString
                if binRegex.firstMatch(in: next, range: NSRange(location: 0, length: nns.length)) == nil {
                    article = next
                }
            }
            result.append(RowItem(bin: bin, article: article, quantity: quantity, sheet: sheet))
        }
        return result
    }
}
