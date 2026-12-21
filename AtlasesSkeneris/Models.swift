import Foundation
import UIKit
import Vision

struct RowItem: Identifiable, Codable, Equatable {
    var id = UUID()
    var bin: String
    var article: String
    /// "Pas." column — how many to take. "?" if OCR could not read it.
    var quantity: String
    /// "Pārv." column — shown smaller, only as extra information.
    var parvQuantity: String = ""
    var sheet: String
    var done: Bool = false

    enum CodingKeys: String, CodingKey {
        case id, bin, article, quantity, parvQuantity, sheet, done
    }

    init(id: UUID = UUID(), bin: String, article: String, quantity: String,
         parvQuantity: String = "", sheet: String, done: Bool = false) {
        self.id = id
        self.bin = bin
        self.article = article
        self.quantity = quantity
        self.parvQuantity = parvQuantity
        self.sheet = sheet
        self.done = done
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        bin = try c.decode(String.self, forKey: .bin)
        article = try c.decode(String.self, forKey: .article)
        quantity = try c.decode(String.self, forKey: .quantity)
        // Rows saved by the previous version have no Pārv. value.
        parvQuantity = try c.decodeIfPresent(String.self, forKey: .parvQuantity) ?? ""
        sheet = try c.decode(String.self, forKey: .sheet)
        done = try c.decodeIfPresent(Bool.self, forKey: .done) ?? false
    }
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
        let parts = rows.map {
            "\($0.bin.uppercased())|\($0.article.uppercased())|\($0.quantity)|\($0.parvQuantity)"
        }.sorted()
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

    func addManual(bin: String, article: String, quantity: String, parvQuantity: String = "") {
        rows.append(RowItem(bin: bin.uppercased(), article: article, quantity: quantity,
                            parvQuantity: parvQuantity, sheet: "Manuāli"))
    }

    func clearAll() {
        rows = []
        sheets = []
    }
}

// MARK: - OCR

enum OCR {
    struct Cell {
        let text: String
        let box: CGRect  // Vision normalized coordinates, origin bottom-left
    }

    /// Recognizes text cells with positions. Tries the photo as-is first;
    /// if almost no Bin codes are found (sheet photographed sideways),
    /// retries rotated 90 degrees both ways and keeps the best result.
    static func cells(in image: UIImage, completion: @escaping ([Cell]) -> Void) {
        let image = upscaled(image)
        recognize(image, orientation: cgOrientation(image.imageOrientation)) { first in
            if binScore(first) >= 2 {
                completion(first)
                return
            }
            recognize(image, orientation: .right) { right in
                recognize(image, orientation: .left) { left in
                    let best = [first, right, left].max { binScore($0) < binScore($1) } ?? first
                    completion(best)
                }
            }
        }
    }

    private static func binScore(_ cells: [Cell]) -> Int {
        var score = 0
        for cell in cells {
            let tokens = cell.text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            score += binHits(in: tokens).count * 10
            if tokens.contains(where: { isCodeToken($0) }) { score += 2 }
            if isHeaderLine(tokens) { score += 5 }
        }
        return score
    }

    private static func recognize(_ image: UIImage,
                                  orientation: CGImagePropertyOrientation,
                                  completion: @escaping ([Cell]) -> Void) {
        guard let cg = image.cgImage else { completion([]); return }
        let request = VNRecognizeTextRequest { req, _ in
            let observations = (req.results as? [VNRecognizedTextObservation]) ?? []
            // Pick among the top candidates instead of blindly taking the
            // first: a candidate that contains a Bin, an article code or a
            // table header is far more likely to be the real reading.
            let cells = observations.compactMap { obs -> Cell? in
                let candidates = obs.topCandidates(3)
                guard !candidates.isEmpty else { return nil }
                let best = candidates.max { candidateScore($0) < candidateScore($1) }!
                let text = best.string.trimmingCharacters(in: .whitespaces)
                return text.isEmpty ? nil : Cell(text: text, box: obs.boundingBox)
            }
            DispatchQueue.main.async { completion(cells) }
        }
        request.recognitionLevel = .accurate
        // Language correction can delete a lone quantity digit ("1") and
        // rewrite product names; the sheet must be shown as printed.
        request.usesLanguageCorrection = false
        request.minimumTextHeight = 0.0035
        request.customWords = ["Atlases", "Saraksts", "Artikuls", "Nosaukums",
                               "Bins", "Pas", "Pārv", "Piegāde", "Poz"]
        let supported = (try? VNRecognizeTextRequest.supportedRecognitionLanguages(
            for: .accurate, revision: VNRecognizeTextRequest.currentRevision)) ?? []
        let preferred = ["lv-LV", "en-US"].filter { supported.contains($0) }
        request.recognitionLanguages = preferred.isEmpty ? ["en-US"] : preferred
        let handler = VNImageRequestHandler(cgImage: cg, orientation: orientation, options: [:])
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try handler.perform([request])
            } catch {
                DispatchQueue.main.async { completion([]) }
            }
        }
    }

    private static func candidateScore(_ candidate: VNRecognizedText) -> Float {
        var score = candidate.confidence
        let tokens = candidate.string.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        if !binHits(in: tokens).isEmpty { score += 0.6 }
        if tokens.contains(where: { isCodeToken($0) }) { score += 0.35 }
        if isHeaderLine(tokens) { score += 0.3 }
        if tokens.contains(where: { quantityValue($0) != nil }) { score += 0.08 }
        return score
    }

    /// Clusters cells into visual rows, top to bottom, each row left to right.
    static func rowClusters(_ cells: [Cell]) -> [[Cell]] {
        let byY = cells.sorted { $0.box.midY > $1.box.midY }
        var clusters: [[Cell]] = []
        for cell in byY {
            if let last = clusters.last, let first = last.first {
                let centre = last.reduce(CGFloat(0)) { $0 + $1.box.midY } / CGFloat(last.count)
                let tolerance = max(CGFloat(0.007),
                                    min(cell.box.height, first.box.height) * 0.65)
                if abs(cell.box.midY - centre) < tolerance {
                    clusters[clusters.count - 1].append(cell)
                    continue
                }
            }
            clusters.append([cell])
        }
        return clusters.map { $0.sorted { $0.box.minX < $1.box.minX } }
    }

    static func lines(from cells: [Cell]) -> [String] {
        rowClusters(cells)
            .map { $0.map(\.text).joined(separator: " ") }
            .filter { !$0.isEmpty }
    }

    /// Recognizes text lines in one image, top to bottom.
    static func lines(in image: UIImage, completion: @escaping ([String]) -> Void) {
        cells(in: image) { completion(lines(from: $0)) }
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

    private static func upscaled(_ image: UIImage) -> UIImage {
        let longSide = max(image.size.width, image.size.height) * image.scale
        guard longSide > 0, longSide < 2500 else { return image }
        let factor = 3000 / longSide
        let newSize = CGSize(width: image.size.width * factor,
                             height: image.size.height * factor)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: newSize, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: newSize))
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


    /// Position code in the Poz. column: 000250, 000010. OCR look-alikes
    /// (O=0, I/l=1) are normalized; at least 4 real digits must be present
    /// so article codes are not mistaken for a position.
    private static func pozValue(_ rawToken: String) -> String? {
        let token = rawToken.uppercased()
            .trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        let chars = Array(token)
        guard chars.count == 6 else { return nil }
        var digits = ""
        var realDigits = 0
        for ch in chars {
            if ch.isNumber {
                digits.append(ch)
                realDigits += 1
            } else if let mapped = digitForLetter[ch] {
                digits.append(mapped)
            } else {
                return nil
            }
        }
        guard realDigits >= 4, digits.hasPrefix("0") else { return nil }
        return digits
    }

    private struct AnchoredHit {
        let hit: BinHit
        let poz: String?
    }

    /// A new row must be anchored: a Poz. code immediately before the Bin,
    /// or (when Poz. was not read) the Bin sitting in the Bins column band
    /// with a quantity in the Pas. column on the same visual row.
    /// Second-line article/name codes (C137/606, WL7133, AP25332, P30067,
    /// SJ6702, TRC3606), the header code (C109) and route codes
    /// (KLC2 RS05) have neither anchor, so they can never create a row;
    /// they attach to the previous row as continuation instead.
    private static func anchoredHits(in tokens: [String],
                                     boxes: [TokenBox]? = nil,
                                     binBand: ClosedRange<CGFloat>? = nil,
                                     pasX: CGFloat? = nil) -> [AnchoredHit] {
        var out: [AnchoredHit] = []
        for hit in binHits(in: tokens) {
            if hit.start >= 1, let poz = pozValue(tokens[hit.start - 1]) {
                out.append(AnchoredHit(hit: hit, poz: poz))
                continue
            }
            guard let boxes = boxes, let binBand = binBand, let pasX = pasX,
                  hit.start < boxes.count,
                  binBand.contains(boxes[hit.start].midX) else { continue }
            var hasPasQuantity = false
            for box in boxes.dropFirst(hit.end) {
                if abs(box.midX - pasX) >= 0.035 { continue }
                for token in splitDashes([box.text]) {
                    if !isDash(token) && quantityValue(token) != nil {
                        hasPasQuantity = true
                    }
                }
            }
            if hasPasQuantity {
                out.append(AnchoredHit(hit: hit, poz: nil))
            }
        }
        return out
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
        !token.isEmpty && token.allSatisfy { "—–-".contains($0) }
    }

    /// A plausible "Pas."/"Pārv." value: 1...999 (decimals allowed), with
    /// OCR digit look-alikes normalized (I/l/| = 1, 1O = 10, 1I = 11).
    /// Long numbers are article/position/sheet codes, never a quantity,
    /// so e.g. 8100 merged from neighbouring columns is rejected instead
    /// of being shown as "take 8100".
    private static func quantityValue(_ rawToken: String) -> String? {
        let token = rawToken.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:()[]"))
        if ["I", "l", "|", "!", "i", "¦", "ı"].contains(token) { return "1" }
        guard !token.isEmpty, token.count <= 6 else { return nil }
        // Decimal quantity, e.g. 2.5 — but not an article code like 20002.10.
        if token.contains(".") || token.contains(",") {
            let parts = token.replacingOccurrences(of: ",", with: ".")
                .split(separator: ".", omittingEmptySubsequences: false)
            guard parts.count == 2, parts[0].count <= 3, parts[1].count <= 2,
                  parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isNumber } }),
                  let value = Double(parts.joined(separator: ".")), value > 0, value <= 999
            else { return nil }
            return parts.joined(separator: ".")
        }
        guard token.contains(where: { $0.isNumber }) else { return nil }
        var digits = ""
        for ch in token {
            if ch.isNumber {
                digits.append(ch)
            } else if let mapped = digitForLetter[Character(ch.uppercased())] {
                digits.append(mapped)
            } else {
                return nil
            }
        }
        guard digits.count <= 3, let value = Int(digits), value > 0 else { return nil }
        return String(value)
    }

    /// Article code token: 11-20002.10, 112781, MT112781, ADN12249, LX1031.
    private static func isCodeToken(_ token: String) -> Bool {
        let ns = token as NSString
        if articleRegex.firstMatch(in: token, range: NSRange(location: 0, length: ns.length)) != nil {
            return true
        }
        let hasDigit = token.contains(where: { $0.isNumber })
        let hasLetter = token.contains(where: { $0.isLetter })
        if hasDigit && hasLetter { return token.count >= 4 }
        if hasDigit && !hasLetter {
            // Pure number: a code only when long; short ones are quantities.
            return token.filter { $0.isNumber }.count >= 4
        }
        return false
    }

    /// Splits dashes glued to neighbours by OCR: "1—" -> ["1", "—"].
    /// Also splits a "|" glued to a word/dash ("TAPSKRŪVE|", "|—"): that bar
    /// is usually the Pas. digit "1" misread, so it must survive as a token.
    private static func splitDashes(_ tokens: [String]) -> [String] {
        var out: [String] = []
        for token in tokens {
            var current = ""
            for ch in token {
                if ch == "—" || ch == "–" {
                    if !current.isEmpty { out.append(current); current = "" }
                    out.append("—")
                } else if ch == "|" {
                    if !current.isEmpty { out.append(current); current = "" }
                    out.append("|")
                } else {
                    current.append(ch)
                }
            }
            if !current.isEmpty { out.append(current) }
        }
        return out
    }

    // Table header words must never become part of an article/name.
    private static let headerWords: Set<String> = [
        "PAS", "NOL01", "NOL", "PIEZ", "PARV", "ARTIKULS", "NOSAUKUMS",
        "BINS", "POZ", "PIEGADE", "DAUDZUMS"
    ]

    private static func normalizedWord(_ token: String) -> String {
        token.uppercased()
            .folding(options: .diacriticInsensitive, locale: nil)
            .filter { $0.isLetter || $0.isNumber }
    }

    private static func isHeaderWord(_ token: String) -> Bool {
        headerWords.contains(normalizedWord(token))
    }

    private static func isHeaderLine(_ tokens: [String]) -> Bool {
        tokens.filter { isHeaderWord($0) }.count >= 3
    }

    /// Quantity glued to the name by OCR: "TAPSKRŪVE1" -> ("TAPSKRŪVE", "1"),
    /// "KNIEDE19" -> ("KNIEDE", "19"), "TAPSKRŪVEI" -> ("TAPSKRŪVE", "1").
    /// Only used in the Pas. position (right before the dashes / row end),
    /// where a trailing number is the quantity, not part of the name.
    private static func splitGluedQuantity(_ token: String) -> (name: String, quantity: String)? {
        // A real article code (11-20002.10) is never split; a name with a
        // glued quantity (TAPSKRŪVE1) looks like a code token, so only the
        // article-code pattern and the all-letters prefix guard apply.
        let ns = token as NSString
        guard articleRegex.firstMatch(in: token,
                                      range: NSRange(location: 0, length: ns.length)) == nil
        else { return nil }
        let chars = Array(token)
        // Trailing 1-2 digits after a letter prefix of 3+ letters.
        for suffixLength in [2, 1] where chars.count > suffixLength + 2 {
            let suffix = Array(chars.suffix(suffixLength))
            let prefix = Array(chars.dropLast(suffixLength))
            guard suffix.allSatisfy({ $0.isNumber }),
                  prefix.allSatisfy({ $0.isLetter }),
                  let value = Int(String(suffix)), value > 0 else { continue }
            return (String(prefix), String(value))
        }
        // Trailing I/l/| after a letter prefix is a misread "1".
        if let last = chars.last, ["I", "l", "|"].contains(last), chars.count > 3 {
            let prefix = Array(chars.dropLast())
            if prefix.allSatisfy({ $0.isLetter }) {
                return (String(prefix), "1")
            }
        }
        return nil
    }

    private struct Parsed {
        var article: String
        var quantity: String        // Pas. — "?" when unreadable
        var parv: String            // Pārv. — "" when absent
        var quantityFound: Bool
        var fromDashPattern: Bool
        var needsMore: Bool         // article/name/quantity may be on next line
    }

    /// Extracts article, name and quantities from the tokens after a Bin.
    /// Table columns: Artikuls | Nosaukums | Pas. | Nol.01 | Piez. | Nol. | Pārv.
    /// Examples:
    ///   "11-20002.10 TAPSKRŪVE 1 — — 3"  -> article full, Pas. 1, Pārv. 3
    ///   "10-20020.10 KNIEDE — — 11"      -> Pas. unreadable "?", Pārv. 11
    ///     (the number after the dashes is Pārv., never shown as "take")
    ///   "112781 MT112781 8100"            -> Pas. "?" (8100 is not a quantity)
    private static func parseSegment(_ rawTokens: [String]) -> Parsed {
        // NB: "|" is not trimmed away — it is often the Pas. "1" misread.
        var tokens = splitDashes(rawTokens)
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ";:()[]")) }
            .filter { !$0.isEmpty && !isHeaderWord($0) }
        // Drop a leading position number like 000010 if it ended up here.
        if let first = tokens.first, first.count == 6, first.hasPrefix("0"),
           first.allSatisfy({ $0.isNumber }) {
            tokens.removeFirst()
        }
        guard !tokens.isEmpty else {
            return Parsed(article: "", quantity: "?", parv: "",
                          quantityFound: false, fromDashPattern: false, needsMore: true)
        }

        var pas: String?
        var parv = ""
        var zoneStart = tokens.count
        var fromDashPattern = false
        let dashIndices = tokens.indices.filter { isDash(tokens[$0]) }

        if let firstDash = dashIndices.first, let lastDash = dashIndices.last {
            fromDashPattern = true
            // Pas. sits immediately before the empty Nol.01/Piez. dashes.
            // It may be the very first token when OCR put the quantity cells
            // on their own line ("1 — — 3").
            if firstDash >= 1, let value = quantityValue(tokens[firstDash - 1]) {
                pas = value
                zoneStart = firstDash - 1
            } else if firstDash >= 1,
                      let glued = splitGluedQuantity(tokens[firstDash - 1]) {
                // "TAPSKRŪVE1 — — 3": quantity glued to the name.
                pas = glued.quantity
                tokens[firstDash - 1] = glued.name
                zoneStart = firstDash
            } else {
                // No readable Pas. before the dashes: anything after them
                // is Pārv., so "take" stays unknown instead of guessing.
                zoneStart = firstDash
            }
            if lastDash + 1 < tokens.count {
                for token in tokens[(lastDash + 1)...] {
                    if let value = quantityValue(token) { parv = value }
                }
            }
        } else {
            // No dashes: quantities are the trailing numeric tail. A number
            // inside the name (SKRŪVE 8 MM 2) is not the tail, so only the
            // final run counts: first = Pas., last = Pārv.
            var tailStart = tokens.count
            while tailStart > 0, quantityValue(tokens[tailStart - 1]) != nil {
                tailStart -= 1
            }
            if tailStart < tokens.count {
                // Only the last two numbers can be Pas./Pārv.; numbers
                // before them belong to the exact product name
                // (e.g. "SKRŪVE 8 40 2 5" -> name keeps 8 40, Pas. 2).
                let qtyStart = max(tailStart, tokens.count - 2)
                pas = quantityValue(tokens[qtyStart])
                zoneStart = qtyStart
                if qtyStart + 1 < tokens.count, let last = tokens.last {
                    parv = quantityValue(last) ?? ""
                }
            }
            // No dash pattern and no separate quantity: do not split a
            // number off the name ("VENTILIS2" may be the exact name).
            // Quantity stays "?" rather than corrupting the name.
        }

        // Article code + full name: everything before the quantity zone,
        // minus dashes, header words and duplicates. The article code is
        // often printed twice on the sheet, so dedupe code tokens anywhere
        // in the name, not just consecutively:
        // "11-20002.10 TAPSKRŪVE 11-20002.10" -> "11-20002.10 TAPSKRŪVE".
        var parts: [String] = []
        for (tokenIndex, token) in tokens[..<zoneStart].enumerated() where !isDash(token) {
            // Keep the name exactly as printed: dimensions and codes carry
            // punctuation (1/2", DN15, 8x40, 11-20002.10) that must survive.
            let cleaned = token.trimmingCharacters(in: CharacterSet(charactersIn: ";:[]"))
            guard cleaned.contains(where: { $0.isLetter || $0.isNumber }) else { continue }
            if isHeaderWord(cleaned) { continue }
            // A stray I/l/| here is the misread Pas. "1", not part of a name.
            if ["I", "l", "|"].contains(cleaned) { continue }
            // A 4-digit pure number after a code is a merged quantity
            // (e.g. 8100). A 5-7 digit pure number is a second article
            // code (e.g. 112781 next to MT112781) and must be kept.
            if cleaned.count == 4, cleaned.allSatisfy({ $0.isNumber }),
               tokenIndex == zoneStart - 1,
               parts.contains(where: { isCodeToken($0) }) { continue }
            if parts.last?.uppercased() == cleaned.uppercased() { continue }
            // Drop only an exact repeat of the same code; a different
            // second article code is kept.
            if isCodeToken(cleaned),
               parts.contains(where: { $0.uppercased() == cleaned.uppercased() }) { continue }
            parts.append(cleaned)
        }
        let article = parts.joined(separator: " ")
        let codeOnly = !parts.isEmpty && parts.allSatisfy { isCodeToken($0) }
        let needsMore = article.count < 4 || codeOnly || pas == nil || parts.count <= 2
        return Parsed(article: article, quantity: pas ?? "?", parv: parv,
                      quantityFound: pas != nil, fromDashPattern: fromDashPattern,
                      needsMore: needsMore)
    }

    private static func isFooterLine(_ tokens: [String]) -> Bool {
        guard let first = tokens.first?.uppercased() else { return true }
        if first.hasPrefix("PIEZ") || first.hasPrefix("PAGE")
            || first.hasPrefix("ATLASES") || first.hasPrefix("POZ")
            || first.hasPrefix("PIEG") { return true }
        // Footer date/time, the large sheet number, or a lone handwritten
        // number must not attach to the last row as continuation.
        if tokens.count <= 2 {
            let joined = tokens.joined(separator: " ")
            if joined.range(of: "^[0-9]{2}\\.[0-9]{2}\\.[0-9]{4}",
                            options: .regularExpression) != nil { return true }
            if joined.range(of: "^[0-9]{1,2}:[0-9]{2}",
                            options: .regularExpression) != nil { return true }
            if tokens.allSatisfy({ $0.allSatisfy { $0.isNumber } }) { return true }
        }
        return false
    }

    static func parse(lines: [String], sheet: String) -> [RowItem] {
        // Only when no Poz. code was read anywhere do we fall back to
        // unanchored Bin hits; otherwise second-line codes would create
        // false rows (sheet 12520: 20 rows read instead of 16).
        let anyPoz = lines.contains { line in
            line.split(whereSeparator: { $0.isWhitespace })
                .contains { pozValue(String($0)) != nil }
        }
        var result: [RowItem] = []
        var seenPoz: Set<String> = []
        for (index, line) in lines.enumerated() {
            let tokens = line.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            let anchored = anchoredHits(in: tokens)
            let hits: [BinHit] = !anchored.isEmpty
                ? anchored.map { $0.hit }
                : (anyPoz ? [] : binHits(in: tokens))
            var pozByStart: [Int: String] = [:]
            for entry in anchored {
                if let poz = entry.poz { pozByStart[entry.hit.start] = poz }
            }
            for (hitIndex, hit) in hits.enumerated() {
                if let poz = pozByStart[hit.start] {
                    if seenPoz.contains(poz) { continue }
                    seenPoz.insert(poz)
                }
                let segmentEnd = hitIndex + 1 < hits.count ? hits[hitIndex + 1].start : tokens.count
                var parsed = parseSegment(Array(tokens[hit.end..<segmentEnd]))
                if parsed.needsMore {
                    // OCR may return table cells / wrapped names as separate
                    // lines: article code, name or quantities can continue
                    // on the next lines (until the next Bin row or footer).
                    var extra: [String] = []
                    for j in (index + 1)..<min(index + 4, lines.count) {
                        let nextTokens = lines[j]
                            .split(whereSeparator: { $0.isWhitespace }).map(String.init)
                        if isHeaderLine(nextTokens) { continue }
                        // Stop at the next anchored row; a second-line code
                        // that merely looks like a Bin is continuation.
                        if !anchoredHits(in: nextTokens).isEmpty
                            || isFooterLine(nextTokens) { break }
                        if nextTokens.contains(where: { pozValue($0) != nil }) { break }
                        extra.append(contentsOf: nextTokens)
                    }
                    if !extra.isEmpty {
                        let extraParsed = parseSegment(extra)
                        if parsed.article.count < 4, extraParsed.article.count >= 4 {
                            // e.g. main row only read "F"; the real article
                            // code + name are on the following line.
                            parsed.article = extraParsed.article
                        } else if !extraParsed.article.isEmpty {
                            // Wrapped name / second article code on the next
                            // line: always append tokens not already present
                            // (exact repeats only are dropped), so the full
                            // printed name and both codes survive.
                            let existing = Set(parsed.article.uppercased()
                                .split(separator: " ").map(String.init))
                            let newTokens = extraParsed.article
                                .split(separator: " ").map(String.init)
                                .filter { !existing.contains($0.uppercased()) }
                            parsed.article = ([parsed.article] + newTokens)
                                .filter { !$0.isEmpty }.joined(separator: " ")
                        }
                        if !parsed.quantityFound {
                            // Only take Pas. from the extra line when it has
                            // the table dash pattern, or the main row gave no
                            // Pārv. either — otherwise a stray number from a
                            // wrapped name could become a wrong "take".
                            if extraParsed.fromDashPattern || parsed.parv.isEmpty {
                                parsed.quantity = extraParsed.quantity
                                parsed.quantityFound = extraParsed.quantityFound
                            }
                        }
                        if parsed.parv.isEmpty { parsed.parv = extraParsed.parv }
                    }
                }
                result.append(RowItem(bin: hit.bin, article: parsed.article,
                                      quantity: parsed.quantity,
                                      parvQuantity: parsed.parv, sheet: sheet))
            }
        }
        return result
    }
    // MARK: - Column-aware parsing

    private struct TokenBox {
        let text: String
        let midX: CGFloat
        let midY: CGFloat
    }

    private static func tokenBoxes(in cluster: [Cell]) -> [TokenBox] {
        var out: [TokenBox] = []
        for cell in cluster {
            let tokens = cell.text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            guard !tokens.isEmpty else { continue }
            // Estimate each token's x inside its cell by character share.
            let totalChars = max(cell.text.count, 1)
            var offset = 0
            for token in tokens {
                let startShare = CGFloat(offset) / CGFloat(totalChars)
                let widthShare = CGFloat(token.count) / CGFloat(totalChars)
                let midX = cell.box.minX + cell.box.width * (startShare + widthShare / 2)
                out.append(TokenBox(text: token, midX: midX, midY: cell.box.midY))
                offset += token.count + 1
            }
        }
        return out.sorted { $0.midX < $1.midX }
    }

    /// Parses using table column positions from the header row
    /// (Pas. / Pārv. x positions), so quantity is read from its own
    /// column, the full name and both article codes are kept, and
    /// numbers inside the name are never taken as quantity.
    /// Falls back to the line parser when no header is found.
    static func parse(cells: [Cell], sheet: String) -> [RowItem] {
        let clusters = rowClusters(cells)
        var pasX: CGFloat?
        var parvX: CGFloat?
        var binsX: CGFloat?
        var artikulsX: CGFloat?
        for cluster in clusters {
            for box in tokenBoxes(in: cluster) {
                let word = normalizedWord(box.text)
                if word == "PAS" { pasX = box.midX }
                if word == "PARV" { parvX = box.midX }
                if word == "BINS" { binsX = box.midX }
                if word == "ARTIKULS" { artikulsX = box.midX }
            }
            if pasX != nil && parvX != nil && binsX != nil && artikulsX != nil { break }
        }
        // Bins column band: a Bin token must sit here (or follow a Poz.
        // code) to start a row. Name/article second-line codes sit in
        // later columns, outside this band.
        var binBand: ClosedRange<CGFloat>?
        if let binsX = binsX, let artikulsX = artikulsX, artikulsX > binsX {
            binBand = (binsX - 0.045)...(artikulsX - 0.01)
        }
        guard let pasColumnX = pasX else {
            return parse(lines: lines(from: cells), sheet: sheet)
        }
        let parvColumnX = parvX ?? (pasColumnX + 0.18)

        var result: [RowItem] = []
        var seenPoz: Set<String> = []
        for (index, cluster) in clusters.enumerated() {
            let boxes = tokenBoxes(in: cluster)
            let tokens = boxes.map(\.text)
            if isHeaderLine(tokens) { continue }
            let anchored = anchoredHits(in: tokens, boxes: boxes,
                                        binBand: binBand, pasX: pasColumnX)
            for anchoredHit in anchored {
                let hit = anchoredHit.hit
                if let poz = anchoredHit.poz {
                    if seenPoz.contains(poz) { continue }
                    seenPoz.insert(poz)
                }
                let afterBin = Array(boxes.dropFirst(hit.end))
                // Continuation clusters directly below without their own
                // Poz.+Bin anchor: wrapped name / second article code
                // lines. They attach to this row, never create a new one.
                var continuation: [TokenBox] = []
                var nextIndex = index + 1
                while nextIndex < clusters.count, nextIndex <= index + 2 {
                    let nextBoxes = tokenBoxes(in: clusters[nextIndex])
                    let nextTokens = nextBoxes.map(\.text)
                    if isHeaderLine(nextTokens) || isFooterLine(nextTokens)
                        || nextTokens.contains(where: { pozValue($0) != nil })
                        || !anchoredHits(in: nextTokens, boxes: nextBoxes,
                                         binBand: binBand,
                                         pasX: pasColumnX).isEmpty {
                        break
                    }
                    continuation.append(contentsOf: nextBoxes)
                    nextIndex += 1
                }
                let all = afterBin + continuation

                // Article + exact name: everything left of Pas. column.
                var parts: [String] = []
                let continuationStart = afterBin.count
                for (boxIndex, box) in all.enumerated() where box.midX < pasColumnX - 0.012 {
                    for token in splitDashes([box.text]) where !isDash(token) {
                        let cleaned = token.trimmingCharacters(
                            in: CharacterSet(charactersIn: ";:[]"))
                        guard cleaned.contains(where: { $0.isLetter || $0.isNumber }),
                              !isHeaderWord(cleaned),
                              !["I", "l", "|"].contains(cleaned) else { continue }
                        if cleaned.count == 6, cleaned.hasPrefix("0"),
                           cleaned.allSatisfy({ $0.isNumber }) { continue }
                        // Second line often repeats the article code
                        // (also spaced: F 026 402 125); drop exact repeats
                        // from the continuation, keep new second codes.
                        if boxIndex >= continuationStart,
                           parts.contains(where: { $0.uppercased() == cleaned.uppercased() }) {
                            continue
                        }
                        if parts.last?.uppercased() == cleaned.uppercased() { continue }
                        if isCodeToken(cleaned),
                           parts.contains(where: { $0.uppercased() == cleaned.uppercased() }) {
                            continue
                        }
                        parts.append(cleaned)
                    }
                }

                // Quantity: token nearest the Pas. column centre.
                func columnValue(_ columnX: CGFloat, tolerance: CGFloat) -> String? {
                    let candidates = all.compactMap { box -> (String, CGFloat)? in
                        for token in splitDashes([box.text]) where !isDash(token) {
                            if let value = quantityValue(token) {
                                return (value, abs(box.midX - columnX))
                            }
                            if let glued = splitGluedQuantity(token),
                               abs(box.midX - columnX) < tolerance {
                                return (glued.quantity, abs(box.midX - columnX))
                            }
                        }
                        return nil
                    }.filter { $0.1 < tolerance }
                    return candidates.min { $0.1 < $1.1 }?.0
                }
                var quantity = columnValue(pasColumnX, tolerance: 0.035)
                let parv = columnValue(parvColumnX, tolerance: 0.035) ?? ""

                // Fallback to token-order parsing for anything missing.
                if quantity == nil || parts.isEmpty {
                    let fallback = parseSegment(tokens.dropFirst(hit.end).map { $0 }
                        + continuation.map(\.text))
                    if quantity == nil, fallback.quantityFound,
                       fallback.fromDashPattern {
                        quantity = fallback.quantity
                    }
                    if parts.isEmpty, !fallback.article.isEmpty {
                        parts = fallback.article.split(separator: " ").map(String.init)
                    }
                }

                result.append(RowItem(
                    bin: hit.bin,
                    article: parts.joined(separator: " "),
                    quantity: quantity ?? "?",
                    parvQuantity: parv,
                    sheet: sheet))
            }
        }
        // If column parsing found nothing, the line parser may still work.
        return result.isEmpty ? parse(lines: lines(from: cells), sheet: sheet) : result
    }

}
