import Foundation

enum UnifiedDiffParser {
    static func parse(_ source: String) -> [FileDiff] {
        var results: [FileDiff] = []
        var resultIndexByPath: [String: Int] = [:]
        var currentPath: String?
        var oldPath: String?
        var lines: [DiffLine] = []
        var additions = 0
        var deletions = 0
        var oldLine: Int?
        var newLine: Int?
        var isBinary = false

        func cleanedPath(_ value: Substring) -> String {
            let path = value.split(separator: "\t", maxSplits: 1).first.map(String.init) ?? String(value)
            if path == "/dev/null" { return path }
            if path.hasPrefix("a/") || path.hasPrefix("b/") { return String(path.dropFirst(2)) }
            return path
        }

        func flush() {
            guard let path = currentPath, !path.isEmpty, path != "/dev/null" else { return }
            let parsed = FileDiff(
                path: path,
                oldPath: oldPath == path ? nil : oldPath,
                additions: additions,
                deletions: deletions,
                lines: lines,
                isBinary: isBinary
            )
            if let existingIndex = resultIndexByPath[path] {
                var existing = results[existingIndex]
                if existing.oldPath == nil {
                    existing.oldPath = parsed.oldPath
                }
                existing.additions += parsed.additions
                existing.deletions += parsed.deletions
                existing.lines.append(contentsOf: parsed.lines)
                existing.isBinary = existing.isBinary || parsed.isBinary
                results[existingIndex] = existing
            } else {
                resultIndexByPath[path] = results.count
                results.append(parsed)
            }
        }

        func reset(path: String?, previous: String?) {
            currentPath = path
            oldPath = previous
            lines = []
            additions = 0
            deletions = 0
            oldLine = nil
            newLine = nil
            isBinary = false
        }

        for rawLine in source.split(separator: "\n", omittingEmptySubsequences: false) {
            if rawLine.hasPrefix("diff --git ") {
                flush()
                let parts = rawLine.split(separator: " ")
                let previous = parts.count > 2 ? cleanedPath(parts[2]) : nil
                let path = parts.count > 3 ? cleanedPath(parts[3]) : previous
                reset(path: path, previous: previous)
                lines.append(DiffLine(kind: .header, text: String(rawLine)))
                continue
            }
            if rawLine.hasPrefix("--- ") {
                if currentPath == nil { reset(path: nil, previous: nil) }
                oldPath = cleanedPath(rawLine.dropFirst(4))
                lines.append(DiffLine(kind: .header, text: String(rawLine)))
                continue
            }
            if rawLine.hasPrefix("+++ ") {
                let path = cleanedPath(rawLine.dropFirst(4))
                if currentPath == nil || currentPath == "/dev/null" { currentPath = path }
                lines.append(DiffLine(kind: .header, text: String(rawLine)))
                continue
            }
            if rawLine.hasPrefix("@@ ") {
                let parts = rawLine.split(separator: " ")
                oldLine = parts.count > 1 ? hunkStart(parts[1]) : nil
                newLine = parts.count > 2 ? hunkStart(parts[2]) : nil
                lines.append(DiffLine(kind: .header, text: String(rawLine)))
                continue
            }
            if rawLine.hasPrefix("Binary files ") || rawLine.hasPrefix("GIT binary patch") {
                isBinary = true
                lines.append(DiffLine(kind: .header, text: String(rawLine)))
                continue
            }
            guard currentPath != nil else { continue }
            if rawLine.hasPrefix("+") {
                lines.append(
                    DiffLine(oldLine: nil, newLine: newLine, kind: .addition, text: String(rawLine.dropFirst())))
                additions += 1
                newLine = newLine.map { $0 + 1 }
            } else if rawLine.hasPrefix("-") {
                lines.append(
                    DiffLine(oldLine: oldLine, newLine: nil, kind: .deletion, text: String(rawLine.dropFirst())))
                deletions += 1
                oldLine = oldLine.map { $0 + 1 }
            } else if rawLine.hasPrefix(" ") {
                lines.append(
                    DiffLine(oldLine: oldLine, newLine: newLine, kind: .context, text: String(rawLine.dropFirst())))
                oldLine = oldLine.map { $0 + 1 }
                newLine = newLine.map { $0 + 1 }
            } else if !rawLine.isEmpty {
                lines.append(DiffLine(kind: .header, text: String(rawLine)))
            }
        }
        flush()
        return results
    }

    private static func hunkStart(_ token: Substring) -> Int? {
        let value = token.dropFirst().split(separator: ",", maxSplits: 1).first
        return value.flatMap { Int($0) }
    }
}
