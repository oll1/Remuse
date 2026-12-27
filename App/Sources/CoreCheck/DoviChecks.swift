import Foundation
@testable import RemuxCore

/// Which dovi_tool is used, tried with small scripts
func checkDoviTool(in folder: URL) async throws {
    let fm = FileManager.default
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    func script(_ name: String, _ version: String, _ answer: String) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try Data("#!/bin/sh\nif [ \"$1\" = --version ]; then echo \"\(version)\"; exit; fi\n\(answer)\n".utf8).write(to: url)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }
    let own = try script("own", "dovi_tool 2.3.5", "echo own"), none = folder.appendingPathComponent("none")
    func used(_ installed: URL) async throws -> String {
        try await DoviTool(included: own, installed: [none, installed]).run({ try await ProcessRunner.output($0, ["info"]) }, isRight: { !$0.contains("strange") }).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    check("dovi: newer one from Homebrew", try await used(script("a", "dovi_tool 2.10.0", "echo new")) == "new")
    for (name, tool) in [("same", try script("b", "dovi_tool 2.3.5", "echo no")), ("older", try script("c", "dovi_tool 2.2.9", "echo no")), ("missing", none)] {
        check("dovi: \(name) one is not used", try await used(tool) == "own")
    }
    check("dovi: one that does not start", try await used(script("d", "dyld: Library not loaded", "exit 1")) == "own")
    let failing = try script("e", "dovi_tool 3.0.0", "exit 2")
    check("dovi: newer one fails", try await used(failing) == "own")
    check("dovi: newer one answers differently", try await used(script("f", "dovi_tool 3.0.0", "echo strange")) == "own")
    // Not tried again, until it was updated
    let tool = DoviTool(included: own, installed: [failing]), first = try await tool.choice()
    _ = try await tool.run { try await ProcessRunner.output($0, ["info"]) }
    let second = try await tool.choice()
    _ = try script("e", "dovi_tool 3.0.1", "echo fixed")
    try fm.setAttributes([.modificationDate: Date.now.addingTimeInterval(5)], ofItemAtPath: failing.path)
    let third = try await tool.choice()
    check("dovi: broken one is left out until it changes", !first.isIncluded && second.isIncluded && third.version == "3.0.1", "\(first) \(second) \(third)")
    // A link, as Homebrew makes it
    let link = folder.appendingPathComponent("link")
    try fm.createSymbolicLink(at: link, withDestinationURL: folder.appendingPathComponent("a"))
    check("dovi: link of Homebrew", try await used(link) == "new")
}
