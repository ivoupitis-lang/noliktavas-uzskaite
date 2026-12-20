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
        // Table text on a full sheet is small; the default minimum height misses rows.
        request.minimumTextHeight = 0.008
        let supported = (try? VNRecognizeTextRequest.supportedRecognitionLanguages(
            for: .accurate, revision: VNRecognizeTextRequest.currentRevision)) ?? []
        let preferred = ["lv-LV", "en-US"].filter { supported.contains($0) }
        request.recognitionLanguages = preferred.isEmpty ? ["en-US"] : preferred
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

    // Bin examples: A01H4, A02L1B, B11F3C, C05D6, B11K42, B16E35
    // Format: letter + 1-2 digits + letter + 1-2 digits + optional letter.
    private static let sheetRegex = try! NSRegularExpression(
        pattern: "(?<![0-9-])[0-9]{5}[A-Za-z]?(?![0-9.])"
    )
    private static let articleRegex = try! NSRegularExpression(
        pattern: "\\b[0-9]{1,3}-[0-9]{3,7}[.,][0-9]{1,3}\\b"
    )

    // OCR often confuses these in Bin codes: 0/O, 1/I/l, 5/S, 8/B.
    private static let letterForDigit: [Character: Character] = [
        "0": "O", "1": "I", "5": "S", "8": "B"
    ]
    private static let digitForLetter: [Character: Character] = [
        "O": "0", "Q": "0", "D": "0", "I": "1", "L": "1",
        "S": "5", "B": "8", "Z": "2", "G": "6"
    ]

    /// Normalizes one token into a Bin code, or returns nil if it is not a Bin.
    /// Position-aware: letter positions accept 0/1/5/8 as O/I/S/B, digit
    /// positions accept O/Q/D/I/L/S/B/Z/G as digits. At most 2 substitutions,
    /// and the first or middle letter must be a real letter, so pure numbers
    /// (position codes like 000010, sheet numbers, route codes like RS06 or
    /// C098) are not mistaken for Bins.
    static func normalizeBin(_ rawToken: String) -> String? {
        let token = rawToken.uppercased()
            .trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        let chars = Array(token)
        guard (4...7).contains(chars.count),
              chars.allSatisfy({ $0.isLetter || $0.isNumber }) else { return nil }
        // (digits before middle letter, digits after it, trailing letter)
        let configs: [(Int, Int, Bool)] = [
            (2, 2, false), (2, 1, true), (2, 1, false), (2, 2, true),
            (1, 2, false), (1, 1, true), (1, 2, true), (1, 1, false)
        ]
        var best: (value: String, substitutions: Int, preference: Int)?
        for (preference, config) in configs.enumerated() {
            let (firstDigits, trailingDigits, trailingLetter) = config
            guard 1 + firstDigits + 1 + trailingDigits + (trailingLetter ? 1 : 0) == chars.count
            else { continue }
            // One-digit first group only with exact letter/digit types,
            // otherwise route codes (RS06) would slip through.
            let strict = firstDigits == 1
            var out: [Character] = []
            var substitutions = 0
            var valid = true
            var realKeyLetter = false
            for (i, ch) in chars.enumerated() {
                let isTrailingLetter = trailingLetter && i == chars.count - 1
                let isLetterPosition = i == 0 || i == 1 + firstDigits || isTrailingLetter
                if isLetterPosition {
                    if ch.isLetter {
                        out.append(ch)
                        if i == 0 || i == 1 + firstDigits { realKeyLetter = true }
                    } else if !strict, !isTrailingLetter, let mapped = letterForDigit[ch] {
                        out.append(mapped)
                        substitutions += 1
                    } else {
                        valid = false
                        break
                    }
                } else {
                    if ch.isNumber {
                        out.append(ch)
                    } else if !strict, let mapped = digitForLetter[ch] {
                        out.append(mapped)
                        substitutions += 1
                    } else {
                        valid = false
                        break
                    }
                }
            }
            guard valid, realKeyLetter, substitutions <= 2 else { continue }
            // A trailing S/Z/O/I/G is more likely an OCR-misread digit (5/2/0/1/6)
            // than a shelf letter; known trailing letters are A/B/C. Penalize
            // that reading so B16E3S becomes B16E35, while A02L1B stays as is.
            var score = substitutions
            if trailingLetter, let last = chars.last,
               digitForLetter[last] != nil, last > "H" {
                score += 2
            }
            let value = String(out)
            if let current = best {
                if score < current.substitutions
                    || (score == current.substitutions && preference < current.preference) {
                    best = (value, score, preference)
                }
            } else {
                best = (value, score, preference)
            }
        }
        return best?.value
    }

    private struct BinHit {
        let bin: String
        let start: Int  // token index
        let end: Int    // token index, exclusive
    }

    /// Finds Bin codes in one OCR line. Also joins a Bin split by OCR into
    /// two tokens, e.g. "B11 K42" or "B11K 42".
    private static func binHits(in tokens: [String]) -> [BinHit] {
        var hits: [BinHit] = []
        var i = 0
        while i < tokens.count {
            if let bin = normalizeBin(tokens[i]) {
                hits.append(BinHit(bin: bin, start: i, end: i + 1))
                i += 1
                continue
            }
            if i + 1 < tokens.count {
                let joined = (tokens[i] + tokens[i + 1])
                    .filter { $0.isLetter || $0.isNumber }
                if joined.count >= 5, let bin = normalizeBin(joined) {
                    hits.append(BinHit(bin: bin, start: i, end: i + 2))
                    i += 2
                    continue
                }
            }
            i += 1
        }
        return hits
    }

    static func sheetCode(from lines: [String]) -> String {
        var counts: [String: Int] = [:]
        var order: [String] = []
        for line in lines {
            let ns = line as NSString
            for match in sheetRegex.matches(in: line, range: NSRange(location: 0, length: ns.length)) {
                let code = ns.substring(with: match.range).uppercased()
                if counts[code] == nil { order.append(code) }
                counts[code, default: 0] += 1
            }
        }
        // The sheet number is printed in the header and large at the bottom,
        // so the most frequent candidate wins; ties keep the first seen.
        var best: String?
        for code in order {
            if let current = best, counts[code, default: 0] <= counts[current, default: 0] {
                continue
            }
            best = code
        }
        return best ?? "Lapa"
    }

    private static func isDash(_ token: String) -> Bool {
        ["—", "–", "-", "--"].contains(token)
    }

    private static func quantityValue(_ token: String) -> String? {
        guard token.count <= 4, token.allSatisfy({ $0.isNumber }),
              let value = Int(token), value > 0 else { return nil }
        return String(value)
    }

    /// Extracts article and quantity from the tokens after a Bin.
    /// Article codes look like 11-20002.10, followed by the name and then
    /// the ordered quantity column, e.g. "11-20002.10 TAPSKRŪVE 1 — — 3"
    /// gives article "11-20002.10 TAPSKRŪVE", quantity "1".
    private static func parseSegment(_ tokens: [String])
        -> (article: String, quantity: String, quantityFound: Bool) {
        let joined = tokens.joined(separator: " ")
        let ns = joined as NSString
        if let match = articleRegex.firstMatch(in: joined, range: NSRange(location: 0, length: ns.length)) {
            let codeRaw = ns.substring(with: match.range)
            let code = codeRaw.replacingOccurrences(of: ",", with: ".")
            let codeIndex = tokens.firstIndex(where: { $0.contains(codeRaw) }) ?? 0
            var nameWords: [String] = []
            var nameDone = false
            var quantity = "1"
            var quantityFound = false
            for token in tokens.dropFirst(codeIndex + 1) {
                if let value = quantityValue(token) {
                    quantity = value
                    quantityFound = true
                    break
                }
                if isDash(token) {
                    nameDone = true
                    continue
                }
                if !nameDone, token.contains(where: { $0.isLetter }) {
                    nameWords.append(token.trimmingCharacters(
                        in: CharacterSet(charactersIn: ".,;:()[]|")))
                }
            }
            let article = ([code] + nameWords.filter { !$0.isEmpty }).joined(separator: " ")
            return (article, quantity, quantityFound)
        }

        var toks = tokens.filter { !isDash($0) }
        // Drop a leading position number like 000010.
        if let first = toks.first, first.count == 6, first.hasPrefix("0"),
           first.allSatisfy({ $0.isNumber }) {
            toks.removeFirst()
        }
        if let qi = toks.firstIndex(where: { quantityValue($0) != nil }) {
            let quantity = quantityValue(toks[qi]) ?? "1"
            let articleTokens = qi == 0 ? Array(toks.dropFirst()) : Array(toks[..<qi])
            let article = articleTokens
                .filter { $0.contains(where: { $0.isLetter || $0.isNumber }) }
                .joined(separator: " ")
            return (article, quantity, true)
        }
        let article = toks
            .filter { $0.contains(where: { $0.isLetter || $0.isNumber }) }
            .joined(separator: " ")
        return (article, "1", false)
    }

    private static func isArticleCodeOnly(_ article: String) -> Bool {
        let ns = article as NSString
        guard let match = articleRegex.firstMatch(
            in: article, range: NSRange(location: 0, length: ns.length)) else { return false }
        return match.range.location == 0 && match.range.length == ns.length
    }

    static func parse(lines: [String], sheet: String) -> [RowItem] {
        var result: [RowItem] = []
        for (index, line) in lines.enumerated() {
            let tokens = line.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            let hits = binHits(in: tokens)
            for (hitIndex, hit) in hits.enumerated() {
                let segmentEnd = hitIndex + 1 < hits.count ? hits[hitIndex + 1].start : tokens.count
                var parsed = parseSegment(Array(tokens[hit.end..<segmentEnd]))
                if parsed.article.isEmpty || isArticleCodeOnly(parsed.article) {
                    // OCR may return table cells as separate lines: the article
                    // code, name and quantity can be on the next lines.
                    var extra: [String] = []
                    for j in (index + 1)..<min(index + 4, lines.count) {
                        let nextTokens = lines[j]
                            .split(whereSeparator: { $0.isWhitespace }).map(String.init)
                        if !binHits(in: nextTokens).isEmpty { break }
                        extra.append(contentsOf: nextTokens)
                    }
                    if !extra.isEmpty {
                        let extraParsed = parseSegment(extra)
                        if parsed.article.isEmpty, !extraParsed.article.isEmpty {
                            let quantity = parsed.quantityFound
                                ? parsed.quantity : extraParsed.quantity
                            let found = parsed.quantityFound || extraParsed.quantityFound
                            parsed = (extraParsed.article, quantity, found)
                        } else if isArticleCodeOnly(parsed.article),
                                  !extraParsed.article.isEmpty,
                                  !isArticleCodeOnly(extraParsed.article) {
                            parsed = (parsed.article + " " + extraParsed.article,
                                      parsed.quantity, parsed.quantityFound)
                        }
                    }
                }
                result.append(RowItem(bin: hit.bin, article: parsed.article,
                                      quantity: parsed.quantity, sheet: sheet))
            }
        }
        return result
    }
}
