import Foundation

func printError(_ message: String) {
    // Ignore errors: the Terminal window may be gone.
    try? FileHandle.standardError.write(contentsOf: Data((message + "\n").utf8))
}

/// Copies program output to standard output. On a terminal it removes control
/// codes, because an untrusted program could use them to fake or hide text.
func echo(_ data: Data) {
    guard isatty(STDOUT_FILENO) != 0 else {
        try? FileHandle.standardOutput.write(contentsOf: data)
        return
    }
    let clean = data.filter { $0 >= 0x20 && $0 != 0x7f || $0 == 0x0a || $0 == 0x09 }
    try? FileHandle.standardOutput.write(contentsOf: clean)
}

/// Prints rows with their columns lined up.
func printTable(_ rows: [[String]]) {
    let columns = rows.map(\.count).max() ?? 0
    let widths = (0..<columns).map { column in rows.map { column < $0.count ? $0[column].count : 0 }.max() ?? 0 }
    for row in rows {
        let cells = row.enumerated().map { index, cell in
            index == row.count - 1 ? cell : cell.padding(toLength: widths[index], withPad: " ", startingAt: 0)
        }
        print(cells.joined(separator: "  "))
    }
}
