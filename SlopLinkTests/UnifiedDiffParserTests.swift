import Testing

@testable import SlopLink

struct UnifiedDiffParserTests {
    @Test func parsesMultipleFilesAndLineNumbers() throws {
        let source = """
            diff --git a/One.swift b/One.swift
            --- a/One.swift
            +++ b/One.swift
            @@ -1,2 +1,2 @@
            -old
            +new
             same
            diff --git a/Two.swift b/Two.swift
            --- a/Two.swift
            +++ b/Two.swift
            @@ -0,0 +1 @@
            +created
            """

        let files = UnifiedDiffParser.parse(source)

        #expect(files.count == 2)
        #expect(files[0].path == "One.swift")
        #expect(files[0].additions == 1)
        #expect(files[0].deletions == 1)
        #expect(files[1].path == "Two.swift")
    }

    @Test func mergesConcatenatedDiffsForTheSamePathInFirstSeenOrder() throws {
        let source = """
            diff --git a/Sources/Shared.swift b/Sources/Shared.swift
            --- a/Sources/Shared.swift
            +++ b/Sources/Shared.swift
            @@ -1 +1 @@
            -old branch value
            +new branch value
            diff --git a/Sources/Other.swift b/Sources/Other.swift
            --- a/Sources/Other.swift
            +++ b/Sources/Other.swift
            @@ -1 +1 @@
            -old other value
            +new other value
            diff --git a/Sources/Shared.swift b/Sources/Shared.swift
            --- a/Sources/Shared.swift
            +++ b/Sources/Shared.swift
            @@ -8,2 +8,2 @@
             shared context
            -old worktree value
            +new worktree value
            """

        let files = UnifiedDiffParser.parse(source)

        #expect(files.map(\.path) == ["Sources/Shared.swift", "Sources/Other.swift"])
        let shared = try #require(files.first)
        #expect(shared.id == "Sources/Shared.swift")
        #expect(shared.additions == 2)
        #expect(shared.deletions == 2)
        #expect(
            shared.lines.filter { $0.kind == .addition }.map(\.text) == [
                "new branch value",
                "new worktree value",
            ])
        #expect(
            shared.lines.filter { $0.kind == .deletion }.map(\.text) == [
                "old branch value",
                "old worktree value",
            ])
        #expect(shared.lines.filter { $0.text.hasPrefix("diff --git ") }.count == 2)
    }

    @Test func duplicatePathMergeKeepsRenameMetadataAndBinaryState() throws {
        let source = """
            diff --git a/Old.dat b/New.dat
            similarity index 100%
            rename from Old.dat
            rename to New.dat
            --- a/Old.dat
            +++ b/New.dat
            @@ -1 +1 @@
            -old
            +new
            diff --git a/New.dat b/New.dat
            Binary files a/New.dat and b/New.dat differ
            """

        let files = UnifiedDiffParser.parse(source)

        let file = try #require(files.first)
        #expect(files.count == 1)
        #expect(file.id == "New.dat")
        #expect(file.oldPath == "Old.dat")
        #expect(file.additions == 1)
        #expect(file.deletions == 1)
        #expect(file.isBinary)
        #expect(file.lines.contains { $0.text == "Binary files a/New.dat and b/New.dat differ" })
    }
}
