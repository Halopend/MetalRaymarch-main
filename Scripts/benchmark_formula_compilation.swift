#!/usr/bin/env swift
// Sources are exported by ShaderCompilationBenchmarkTests using the production
// synthesizer. Run in an isolated process after the app/test host has exited.
// Usage: swift Scripts/benchmark_formula_compilation.swift <source-directory> [rounds]
import Foundation
import Metal
import CryptoKit

guard CommandLine.arguments.count >= 2, let device = MTLCreateSystemDefaultDevice() else {
    fatalError("Expected source directory and an available Metal device")
}
let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let rounds = CommandLine.arguments.count > 2 ? Int(CommandLine.arguments[2])! : 3
let defaultOptions = MTLCompileOptions()
let variants = ["full-legacy", "full-explicit", "fragment-explicit"]
let fixtureDirectories = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
    .filter { FileManager.default.fileExists(atPath: $0.appendingPathComponent("full-legacy.metal").path) }
    .sorted { $0.lastPathComponent < $1.lastPathComponent }
let fixtures = fixtureDirectories.isEmpty ? [directory] : fixtureDirectories
var results: [[String: Any]] = []
var hashes: [String: String] = [:]
for fixture in fixtures {
    let sources = try Dictionary(uniqueKeysWithValues: variants.map {
        ($0, try String(contentsOf: fixture.appendingPathComponent($0 + ".metal"), encoding: .utf8))
    })
    for (variant, source) in sources {
        hashes[fixture.lastPathComponent + "/" + variant] = SHA256.hash(data: Data(source.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    for round in 0..<rounds {
        // A different numerical literal per round avoids reusing the same source
        // or IR. Every variant receives exactly the same equation within a round.
        let salt = String(format: "%.9ff", Double.random(in: 0.00001...0.0009))
        let order = Array(variants.dropFirst(round % variants.count)) + Array(variants.prefix(round % variants.count))
        for variant in order {
            let source = sources[variant]!.replacingOccurrences(of: "THRESHOLD_BENCHMARK_SALT", with: salt)
            let start = ProcessInfo.processInfo.systemUptime
            let library = try device.makeLibrary(source: source, options: nil)
            let seconds = ProcessInfo.processInfo.systemUptime - start
            let functionStart = ProcessInfo.processInfo.systemUptime
            _ = try library.makeFunction(name: "fragmentShaderMono", constantValues: MTLFunctionConstantValues())
            let functionSeconds = ProcessInfo.processInfo.systemUptime - functionStart
            let cacheLookupStartedAt = ProcessInfo.processInfo.systemUptime
            _ = try device.makeLibrary(source: source, options: nil)
            let warmSeconds = ProcessInfo.processInfo.systemUptime - cacheLookupStartedAt
            results.append(["formula": fixture.lastPathComponent, "salt": salt, "round": round, "variant": variant, "librarySeconds": seconds,
                            "functionSeconds": functionSeconds, "warmLibrarySeconds": warmSeconds,
                            "sourceBytes": source.utf8.count, "entryPoints": library.functionNames.count])
            FileHandle.standardError.write(Data("\(fixture.lastPathComponent) \(variant) round \(round): \(seconds)s (warm \(warmSeconds)s)\n".utf8))
        }
    }
}
let report: [String: Any] = ["device": device.name, "os": ProcessInfo.processInfo.operatingSystemVersionString,
    "rounds": rounds, "samples": results, "sourceHashes": hashes,
    "defaultMathModeRawValue": defaultOptions.mathMode.rawValue,
    "defaultLanguageVersionRawValue": defaultOptions.languageVersion.rawValue,
    "method": "Rotating order, identical equation per round, unique numerical salt; system driver caches are not purged. Library compilation and function specialization timed separately; no end-to-end activation or FPS claim."]
print(String(data: try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]), encoding: .utf8)!)
