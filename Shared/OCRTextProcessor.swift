import CoreGraphics
import Foundation

struct RecognizedLineBox {
    let text: String
    /// Top-left normalized bounding box (x, y, width, height in 0...1)
    let rect: CGRect

    init(text: String, visionBoundingBox: CGRect) {
        self.text = text
        let topY = 1.0 - visionBoundingBox.origin.y - visionBoundingBox.height
        self.rect = CGRect(
            x: visionBoundingBox.origin.x,
            y: topY,
            width: visionBoundingBox.width,
            height: visionBoundingBox.height
        )
    }

    var minX: CGFloat { rect.minX }
    var maxX: CGFloat { rect.maxX }
    var minY: CGFloat { rect.minY }
    var maxY: CGFloat { rect.maxY }
    var midX: CGFloat { rect.midX }
    var midY: CGFloat { rect.midY }
    var width: CGFloat { rect.width }
    var height: CGFloat { rect.height }
}

enum OCRTextProcessor {
    private static let trailingNoiseScalars = CharacterSet(
        charactersIn: "▼▽▶▷►◀◁◄◆◇●○■□•·・"
    )
    private static let terminalPunctuation = CharacterSet(
        charactersIn: "。！？.!?」』】)）:："
    )

    private struct VisualLine {
        let text: String
        let rect: CGRect
    }

    static func processObservations(
        _ rawBoxes: [RecognizedLineBox],
        direction: TextReadingDirection,
        smartMerge: Bool
    ) -> String {
        let cleanedBoxes: [RecognizedLineBox] = rawBoxes.compactMap { box in
            let cleaned = normalizeAndCleanText(box.text)
            guard !cleaned.isEmpty, !isOnlyPunctuationOrNoise(cleaned) else {
                return nil
            }
            return RecognizedLineBox(
                text: cleaned,
                visionBoundingBox: CGRect(
                    x: box.rect.origin.x,
                    y: 1.0 - box.rect.origin.y - box.rect.height,
                    width: box.rect.width,
                    height: box.rect.height
                )
            )
        }

        guard !cleanedBoxes.isEmpty else { return "" }

        let isVertical: Bool
        switch direction {
        case .horizontal:
            isVertical = false
        case .vertical:
            isVertical = true
        case .auto:
            isVertical = guessVerticalLayout(cleanedBoxes)
        }

        let lines = groupAndSortVisualLines(cleanedBoxes, vertical: isVertical)
        let joined = joinLines(lines, vertical: isVertical, smartMerge: smartMerge)
        let final = normalizeAndCleanText(joined)

        return isOnlyPunctuationOrNoise(final) ? "" : final
    }

    static func normalizeAndCleanText(_ text: String) -> String {
        let nfkc = text.precomposedStringWithCompatibilityMapping
        let lines = nfkc.components(separatedBy: .newlines).map { line -> String in
            var s = line.trimmingCharacters(in: .whitespacesAndNewlines)
            while let last = s.unicodeScalars.last, trailingNoiseScalars.contains(last) {
                s.unicodeScalars.removeLast()
                s = s.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return s
        }.filter { !$0.isEmpty }

        return lines.joined(separator: "\n")
    }

    static func isOnlyPunctuationOrNoise(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }

        let meaningfulScalars = trimmed.unicodeScalars.filter { scalar in
            CharacterSet.alphanumerics.contains(scalar) || isCJKUnifiedScalar(scalar)
        }
        return meaningfulScalars.isEmpty
    }

    /// Fuzzy duplicate detection inspired by LunaTranslator (NativeUtils.distance < ocr_text_diff)
    /// to prevent blinking UI cursors or 1-2 character OCR jitter from spamming translations.
    static func isFuzzyDuplicate(_ lhs: String, _ rhs: String) -> Bool {
        if lhs == rhs { return true }
        guard !lhs.isEmpty, !rhs.isEmpty else { return false }

        let minCount = min(lhs.count, rhs.count)
        if minCount < 10 {
            let stripSet = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters).union(.symbols)
            let leftCore = lhs.unicodeScalars.filter { !stripSet.contains($0) }
            let rightCore = rhs.unicodeScalars.filter { !stripSet.contains($0) }
            return !leftCore.isEmpty && Array(leftCore) == Array(rightCore)
        }

        let maxAllowedDiff = minCount >= 24 ? 3 : 2
        if abs(lhs.count - rhs.count) > maxAllowedDiff {
            return false
        }

        return boundedLevenshtein(Array(lhs), Array(rhs), maxDistance: maxAllowedDiff) <= maxAllowedDiff
    }

    private static func guessVerticalLayout(_ boxes: [RecognizedLineBox]) -> Bool {
        let combinedText = boxes.map(\.text).joined()
        let cjkCount = combinedText.unicodeScalars.filter { isCJKUnifiedScalar($0) }.count
        guard cjkCount >= 2 else { return false }

        var aspectProduct = 1.0
        for box in boxes where box.width > 0 && box.height > 0 {
            aspectProduct *= Double(box.width / box.height)
        }
        return aspectProduct < 0.72
    }

    private static func groupAndSortVisualLines(
        _ boxes: [RecognizedLineBox],
        vertical: Bool
    ) -> [VisualLine] {
        let n = boxes.count
        var visited = [Bool](repeating: false, count: n)
        var groups: [[Int]] = []

        for i in 0..<n where !visited[i] {
            var group = [i]
            visited[i] = true

            let primaryMidI = vertical ? boxes[i].midX : boxes[i].midY
            let primaryMinI = vertical ? boxes[i].minX : boxes[i].minY
            let primaryMaxI = vertical ? boxes[i].maxX : boxes[i].maxY

            for j in (i + 1)..<n where !visited[j] {
                let primaryMidJ = vertical ? boxes[j].midX : boxes[j].midY
                let primaryMinJ = vertical ? boxes[j].minX : boxes[j].minY
                let primaryMaxJ = vertical ? boxes[j].maxX : boxes[j].maxY

                if primaryMidI > primaryMinJ && primaryMidI < primaryMaxJ &&
                   primaryMidJ > primaryMinI && primaryMidJ < primaryMaxI {
                    visited[j] = true
                    group.append(j)
                }
            }
            groups.append(group)
        }

        for idx in groups.indices {
            groups[idx].sort { a, b in
                vertical ? (boxes[a].midY < boxes[b].midY) : (boxes[a].midX < boxes[b].midX)
            }
        }

        groups.sort { g1, g2 in
            let first1 = boxes[g1[0]]
            let first2 = boxes[g2[0]]
            return vertical ? (first1.midX > first2.midX) : (first1.midY < first2.midY)
        }

        return groups.map { group in
            var lineText = ""
            for idx in group {
                let part = boxes[idx].text
                if lineText.isEmpty {
                    lineText = part
                } else {
                    lineText += needsSpaceBetween(lineText, part) ? " \(part)" : part
                }
            }

            let unionRect = group.dropFirst().reduce(boxes[group[0]].rect) { acc, idx in
                acc.union(boxes[idx].rect)
            }
            return VisualLine(text: lineText, rect: unionRect)
        }
    }

    private static func joinLines(
        _ lines: [VisualLine],
        vertical: Bool,
        smartMerge: Bool
    ) -> String {
        guard !lines.isEmpty else { return "" }
        guard smartMerge else {
            return lines.map(\.text).joined(separator: "\n")
        }

        var result = ""
        var prev: VisualLine?

        for line in lines {
            if let prev {
                if vertical {
                    let colTolerance = min(prev.rect.width, line.rect.width) * 1.15
                    let hGap = prev.rect.minX - line.rect.maxX
                    let prevEnded = prev.text.unicodeScalars.last.map { terminalPunctuation.contains($0) } ?? false
                    let isShortCol = prev.rect.maxY < line.rect.maxY - colTolerance
                    if isShortCol || hGap > colTolerance * 1.5 || prevEnded {
                        result += "\n"
                    }
                } else {
                    let rowTolerance = min(prev.rect.height, line.rect.height) * 1.15
                    let vGap = line.rect.minY - prev.rect.maxY
                    let prevEnded = prev.text.unicodeScalars.last.map { terminalPunctuation.contains($0) } ?? false
                    let isShortLine = prev.rect.maxX < line.rect.maxX - rowTolerance
                    if isShortLine || vGap > rowTolerance * 0.85 || prevEnded {
                        result += "\n"
                    } else if needsSpaceBetween(prev.text, line.text) {
                        result += " "
                    }
                }
            }
            result += line.text
            prev = line
        }

        return result
    }

    private static func needsSpaceBetween(_ left: String, _ right: String) -> Bool {
        guard let lastScalar = left.unicodeScalars.last,
              let firstScalar = right.unicodeScalars.first else {
            return false
        }
        return !(isCJKUnifiedScalar(lastScalar) || isCJKUnifiedScalar(firstScalar))
    }

    private static func isCJKUnifiedScalar(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3040...0x309F, // Hiragana
             0x30A0...0x30FF, // Katakana
             0x31F0...0x31FF, // Katakana Extensions
             0x3400...0x4DBF, // CJK Extension A
             0x4E00...0x9FFF, // CJK Unified Ideographs
             0xF900...0xFAFF, // CJK Compatibility Ideographs
             0xFF66...0xFF9F: // Halfwidth Katakana
            return true
        default:
            return false
        }
    }

    private static func boundedLevenshtein(_ a: [Character], _ b: [Character], maxDistance: Int) -> Int {
        let m = a.count
        let n = b.count
        var prev = Array(0...n)
        var curr = [Int](repeating: 0, count: n + 1)

        for i in 1...m {
            curr[0] = i
            var rowMin = curr[0]
            for j in 1...n {
                let cost = (a[i - 1] == b[j - 1]) ? 0 : 1
                curr[j] = min(
                    prev[j] + 1,
                    curr[j - 1] + 1,
                    prev[j - 1] + cost
                )
                rowMin = min(rowMin, curr[j])
            }
            if rowMin > maxDistance {
                return maxDistance + 1
            }
            swap(&prev, &curr)
        }
        return prev[n]
    }
}
