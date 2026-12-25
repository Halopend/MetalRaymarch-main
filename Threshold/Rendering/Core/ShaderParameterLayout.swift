import Metal

/// A function constant index corresponds to a 32-bit word in the shared
/// Uniforms ABI. Capture the final GPU representation, including integer
/// flags, packed colors, matrix columns and derived floating-point values.
enum ShaderParameterLayout {
    static let wordCount = EmbeddedMetalSources.uniformBakeWordCount
    static let functionConstantBase = EmbeddedMetalSources.uniformBakeConstantBase

    /// On/off flags, types and counts: the integer words nobody drags.
    static let switchWords = EmbeddedMetalSources.uniformBakeSwitches

    private static let candidates: [Bool] = {
        var flags = Array(repeating: false, count: wordCount)
        for range in EmbeddedMetalSources.uniformBakeCandidates {
            for index in range { flags[index] = true }
        }
        return flags
    }()

    /// Stereo specializations are shared by both eyes. A differing word has
    /// to remain a uniform, even when each eye's value happens to be stable.
    static func capture(_ first: UnsafePointer<Uniforms>, second: UnsafePointer<Uniforms>? = nil,
                        into words: inout [UInt32?]) {
        precondition(MemoryLayout<Uniforms>.stride == wordCount * MemoryLayout<UInt32>.stride)
        if words.count != wordCount {
            words = Array(repeating: nil, count: wordCount)
        }
        let firstBytes = UnsafeRawPointer(first)
        let secondBytes = second.map(UnsafeRawPointer.init)
        for index in words.indices {
            guard candidates[index] else {
                words[index] = nil
                continue
            }
            let offset = index * MemoryLayout<UInt32>.stride
            let bits = firstBytes.load(fromByteOffset: offset, as: UInt32.self)
            if let secondBytes, secondBytes.load(fromByteOffset: offset, as: UInt32.self) != bits {
                words[index] = nil
            } else {
                words[index] = bits
            }
        }
    }

    static func capture(_ first: Uniforms, second: Uniforms? = nil, into words: inout [UInt32?]) {
        withUnsafePointer(to: first) { firstPointer in
            if let second {
                withUnsafePointer(to: second) { capture(firstPointer, second: $0, into: &words) }
            } else {
                capture(firstPointer, into: &words)
            }
        }
    }

    static func capture(_ first: Uniforms, second: Uniforms? = nil) -> [UInt32?] {
        var words: [UInt32?] = []
        capture(first, second: second, into: &words)
        return words
    }

    /// Called when building a PSO. Undefined constants select ordinary
    /// uniform loads in the generic and partially specialized shader.
    static func apply(_ words: [UInt32?], to constants: MTLFunctionConstantValues) {
        guard words.count == wordCount else { return }
        for range in EmbeddedMetalSources.uniformBakeCandidates {
            for index in range {
                if var bits = words[index] {
                    constants.setConstantValue(&bits, type: .uint, index: functionConstantBase + index)
                }
            }
        }
    }
}
