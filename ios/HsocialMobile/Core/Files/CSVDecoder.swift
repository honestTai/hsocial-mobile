struct CSVDecodeResult: Equatable, Sendable {
    let rows: [[String]]
    let maxColumnCount: Int
    let totalParsedRows: Int
    let truncated: Bool
}

enum CSVDecoder {
    static func decode(
        _ input: String,
        delimiter: UInt8 = UInt8(ascii: ","),
        maxRows: Int = 500,
        maxColumns: Int = 64,
        maxCellLength: Int = 4096
    ) -> CSVDecodeResult {
        let bytes = input.utf8
        let start = bytes.dropFirst(bytes.starts(with: [0xef, 0xbb, 0xbf]) ? 3 : 0)
        var rows: [[String]] = [], row: [String] = [], cell: [UInt8] = []
        var width = 0, length = 0
        var quoted = false, afterQuote = false, afterCR = false
        var started = false, truncated = false, skippingScalar = false

        func append(_ byte: UInt8) {
            guard row.count < maxColumns else { truncated = true; return }
            // Count Unicode scalars and keep complete UTF-8 sequences only.
            if byte & 0xc0 != 0x80 {
                skippingScalar = length >= maxCellLength
                if skippingScalar { truncated = true } else { length += 1 }
            }
            if !skippingScalar { cell.append(byte) }
        }
        func finishCell() {
            if row.count < maxColumns { row.append(String(decoding: cell, as: UTF8.self)) }
            else { truncated = true }
            cell.removeAll(keepingCapacity: true)
            length = 0
            started = false
            afterQuote = false
        }
        func finishRow() {
            finishCell()
            width = max(width, row.count)
            rows.append(row)
            row = []
        }
        for byte in start {
            if afterCR {
                afterCR = false
                if byte == 10 { continue }
            }
            guard rows.count < maxRows else { truncated = true; break }
            if quoted {
                if byte == 34 { quoted = false; afterQuote = true }
                else { append(byte) }
            } else if byte == 34 && (!started || afterQuote) {
                if afterQuote { append(byte) }
                started = true
                quoted = true
                afterQuote = false
            } else if byte == delimiter {
                finishCell()
            } else if byte == 10 || byte == 13 {
                finishRow()
                afterCR = byte == 13
            } else {
                started = true
                afterQuote = false
                append(byte)
            }
        }
        if started || !row.isEmpty { finishRow() }
        return CSVDecodeResult(rows: rows, maxColumnCount: width, totalParsedRows: rows.count, truncated: truncated)
    }
}
