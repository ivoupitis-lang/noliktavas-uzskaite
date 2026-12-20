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
    /// Recognizes text lines in one image, top to bottom.
    static func lines(in image: UIImage, completion: @escaping ([String]) -> Void) {
        // Small gallery photos make the lone Pas. digit ("1") too tiny for
        // Vision; upscale anything under ~2500 px on the long side.
        let image = upscaled(image)
        guard let cg = image.cgImage else { completion([]); return }
        let request = VNRecognizeTextRequest { req, _ in
            let observations = (req.results as? [VNRecognizedTextObservation]) ?? []
            // Vision returns table cells as separate observations. Cluster
            // them into visual rows by vertical centre, then order each row
            // left to right, so the quantity columns stay in table order
            // (Pas. before Pārv.) instead of interleaving between rows.
            let byY = observations.sorted { $0.boundingBox.midY > $1.boundingBox.midY }
            var clusters: [[VNRecognizedTextObservation]] = []
            for obs in byY {
                if let last = clusters.last, let first = last.first {
                    let centre = last.reduce(CGFloat(0)) { $0 + $1.boundingBox.midY } / CGFloat(last.count)
                    let tolerance = max(CGFloat(0.009),
                                        min(obs.boundingBox.height, first.boundingBox.height) * 0.7)
                    if abs(obs.boundingBox.midY - centre) < tolerance {
                        clusters[clusters.count - 1].append(obs)
                        continue
                    }
                }
                clusters.append([obs])
            }
            let texts = clusters.map { cluster in
                cluster.sorted { $0.boundingBox.minX < $1.boundingBox.minX }
                    .compactMap { $0.topCandidates(1).first?.string }
                    .joined(separator: " ")
            }.filter { !$0.isEmpty }
            DispatchQueue.main.async { completion(texts) }
        }
        request.recognitionLevel = .accurate
        // Language correction can delete a lone quantity digit ("1").
        request.usesLanguageCorrection = false
        // Table text on a full sheet is small and the Pas. column is often a
        // single digit; the default minimum height (and even 0.008) misses it.
        request.minimumTextHeight = 0.004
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
                pas = quantityValue(tokens[tailStart])
                zoneStart = tailStart
                if tailStart + 1 < tokens.count, let last = tokens.last {
                    parv = quantityValue(last) ?? ""
                }
            } else if let last = tokens.last,
                      let glued = splitGluedQuantity(last) {
                // "KNIEDE1" with no dashes read: quantity glued to name.
                pas = glued.quantity
                tokens[tokens.count - 1] = glued.name
                zoneStart = tokens.count
            }
        }

        // Article code + full name: everything before the quantity zone,
        // minus dashes, header words and duplicates. The article code is
        // often printed twice on the sheet, so dedupe code tokens anywhere
        // in the name, not just consecutively:
        // "11-20002.10 TAPSKRŪVE 11-20002.10" -> "11-20002.10 TAPSKRŪVE".
        var parts: [String] = []
        for token in tokens[..<zoneStart] where !isDash(token) {
            let cleaned = token.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:()[]"))
            guard cleaned.contains(where: { $0.isLetter || $0.isNumber }) else { continue }
            if isHeaderWord(cleaned) { continue }
            // A stray I/l/| here is the misread Pas. "1", not part of a name.
            if ["I", "l", "|"].contains(cleaned) { continue }
            // A long pure number after the article code is a merged
            // quantity/sheet number (e.g. 8100), not part of the name.
            if cleaned.count >= 4, cleaned.allSatisfy({ $0.isNumber }),
               parts.contains(where: { isCodeToken($0) }) { continue }
            if parts.last?.uppercased() == cleaned.uppercased() { continue }
            if isCodeToken(cleaned),
               parts.contains(where: { $0.uppercased() == cleaned.uppercased() }) { continue }
            parts.append(cleaned)
        }
        let article = parts.joined(separator: " ")
        let codeOnly = !parts.isEmpty && parts.allSatisfy { isCodeToken($0) }
        let needsMore = article.count < 4 || codeOnly || pas == nil
        return Parsed(article: article, quantity: pas ?? "?", parv: parv,
                      quantityFound: pas != nil, fromDashPattern: fromDashPattern,
                      needsMore: needsMore)
    }

    private static func isFooterLine(_ tokens: [String]) -> Bool {
        guard let first = tokens.first?.uppercased() else { return true }
        return first.hasPrefix("PIEZ") || first.hasPrefix("PAGE")
            || first.hasPrefix("ATLASES") || first.hasPrefix("POZ")
            || first.hasPrefix("PIEG")
    }

    static func parse(lines: [String], sheet: String) -> [RowItem] {
        var result: [RowItem] = []
        for (index, line) in lines.enumerated() {
            let tokens = line.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            let hits = binHits(in: tokens)
            for (hitIndex, hit) in hits.enumerated() {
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
                        if !binHits(in: nextTokens).isEmpty || isFooterLine(nextTokens) { break }
                        if let first = nextTokens.first, first.count == 6,
                           first.hasPrefix("0"), first.allSatisfy({ $0.isNumber }) { break }
                        extra.append(contentsOf: nextTokens)
                    }
                    if !extra.isEmpty {
                        let extraParsed = parseSegment(extra)
                        if parsed.article.count < 4, extraParsed.article.count >= 4 {
                            // e.g. main row only read "F"; the real article
                            // code + name are on the following line.
                            parsed.article = extraParsed.article
                        } else if !extraParsed.article.isEmpty {
                            // Wrapped name / code second line: append only the
                            // tokens not already present, so a repeated
                            // article code does not duplicate in the name.
                            let mainCodeOnly = parsed.article
                                .split(separator: " ").allSatisfy { isCodeToken(String($0)) }
                            if mainCodeOnly || parsed.article.isEmpty {
                                let existing = Set(parsed.article.uppercased()
                                    .split(separator: " ").map(String.init))
                                let newTokens = extraParsed.article
                                    .split(separator: " ").map(String.init)
                                    .filter { !existing.contains($0.uppercased()) }
                                parsed.article = ([parsed.article] + newTokens)
                                    .filter { !$0.isEmpty }.joined(separator: " ")
                            }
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
}
