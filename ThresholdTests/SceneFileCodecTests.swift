import Compression
import CryptoKit
import Foundation
import Testing
@testable import Threshold

struct SceneFileCodecTests {
    private struct Document: Codable, Equatable {
        var name: String
        var values: [Double]
        var createdAt: Date
    }

    @Test func compressedAndLegacyJSONDecodeIdentically() throws {
        let scene = Document(name: "Tweaked scene 🌌", values: Array(repeating: 2.75, count: 4000), createdAt: Date(timeIntervalSince1970: 1234567890))
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let json = try encoder.encode(scene)
        let compressed = try SceneFileCodec.encode(scene, encoder: encoder)
        #expect(SceneFileCodec.isGzip(compressed))
        #expect(compressed.count < json.count / 2)
        #expect(try SceneFileCodec.jsonData(from: compressed).count < json.count)
        // The raw-data API is still byte-preserving, including whitespace.
        #expect(try SceneFileCodec.jsonData(from: SceneFileCodec.compressJSON(json)) == json)
        #expect(encoder.outputFormatting == [.prettyPrinted, .sortedKeys])
        #expect(try SceneFileCodec.decode(Document.self, from: compressed, decoder: decoder) == scene)
        #expect(try SceneFileCodec.decode(Document.self, from: json, decoder: decoder) == scene)
    }

    @Test func smallDocumentsRemainJSON() throws {
        let json = Data("{\"name\":\"A\"}".utf8)
        #expect(try SceneFileCodec.compressJSON(json) == json)
        #expect(!SceneFileCodec.isCompressed(json))
        #expect(try SceneFileCodec.jsonData(from: json) == json)
    }

    @Test func encodingStrategiesAndStringWhitespaceArePreserved() throws {
        struct Payload: Encodable {
            var createdAt = Date(timeIntervalSince1970: 12345)
            var binaryData = Data([0, 1, 2, 255])
            var nonFinite = Double.infinity
            var shaderSource = "float3 shade() {\n    return float3(1);\n}\n"
            func encode(to encoder: Encoder) throws {
                #expect(encoder.userInfo[CodingUserInfoKey(rawValue: "test")!] as? String == "present")
                var c = encoder.container(keyedBy: Keys.self)
                try c.encode(createdAt, forKey: .createdAt)
                try c.encode(binaryData, forKey: .binaryData)
                try c.encode(nonFinite, forKey: .nonFinite)
                try c.encode(shaderSource, forKey: .shaderSource)
            }
            enum Keys: String, CodingKey { case createdAt, binaryData, nonFinite, shaderSource }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.dataEncodingStrategy = .custom { data, encoder in
            var c = encoder.singleValueContainer()
            try c.encode(Array(data))
        }
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        encoder.userInfo[CodingUserInfoKey(rawValue: "test")!] = "present"
        let payload = Payload()
        let before = try encoder.encode(payload)
        let compact = try SceneFileCodec.jsonData(from: SceneFileCodec.encode(payload, encoder: encoder))
        let beforeObject = try #require(JSONSerialization.jsonObject(with: before) as? NSDictionary)
        let afterObject = try #require(JSONSerialization.jsonObject(with: compact) as? NSDictionary)
        #expect(beforeObject == afterObject)
        #expect(afterObject["shader_source"] as? String == payload.shaderSource)
        #expect(try encoder.encode(payload) == before)
    }

    @Test func savedSceneIsSmallerWithoutDroppingFields() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let original = try Data(contentsOf: root.appendingPathComponent("Threshold/Examples/Scenes/Balanced_CC1AFEC0.thresh"))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let scene = try SceneFileCodec.decode(FractalPreset.self, from: original, decoder: decoder)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let prettyJSON = try encoder.encode(scene)
        let previous = try SceneFileCodec.compressJSON(prettyJSON)
        let compact = try SceneFileCodec.encode(scene, encoder: encoder)
        let compactJSON = try SceneFileCodec.jsonData(from: compact)
        #expect(compact.count < previous.count)
        #expect(try #require(JSONSerialization.jsonObject(with: prettyJSON) as? NSDictionary)
            == #require(JSONSerialization.jsonObject(with: compactJSON) as? NSDictionary))
        let restored = try SceneFileCodec.decode(FractalPreset.self, from: compact, decoder: decoder)
        #expect(restored.sceneState == scene.sceneState)
        #expect(restored.tags == scene.tags)
        #expect(restored.resolvedSurfaceEffect == scene.resolvedSurfaceEffect)
        print("Scene compression (Balanced): existing file \(original.count) bytes; previous encoder \(previous.count); compact encoder \(compact.count)")
    }

    @Test func damagedAndTruncatedFilesAreRejected() throws {
        let json = Data(String(repeating: "scene parameters ", count: 10000).utf8)
        let encoded = try SceneFileCodec.compressJSON(json)
        #expect(SceneFileCodec.isGzip(encoded))
        for length in [3, 10, 18, encoded.count / 2, encoded.count - 9, encoded.count - 1] {
            #expect(throws: (any Error).self) {
                try SceneFileCodec.jsonData(from: Data(encoded.prefix(length)))
            }
        }
        var badChecksum = encoded
        badChecksum[encoded.count - 8] ^= 0xff
        #expect(throws: SceneFileCodec.FileError.self) { try SceneFileCodec.jsonData(from: badChecksum) }
        var badLength = encoded
        badLength[encoded.count - 4] ^= 0x01
        #expect(throws: SceneFileCodec.FileError.self) { try SceneFileCodec.jsonData(from: badLength) }
        var badPayload = encoded
        badPayload[encoded.count / 2] ^= 0xff
        #expect(throws: SceneFileCodec.FileError.self) { try SceneFileCodec.jsonData(from: badPayload) }
        var reservedFlag = encoded
        reservedFlag[3] = 0x80
        #expect(throws: SceneFileCodec.FileError.self) { try SceneFileCodec.jsonData(from: reservedFlag) }
        // Non-zero bytes after the member are not a scene; gzip warns, Python refuses.
        for junk in [Data("\n".utf8), Data("garbage".utf8), Data([0x1f, 0x8b])] {
            #expect(throws: SceneFileCodec.FileError.invalidCompressedFile) {
                try SceneFileCodec.jsonData(from: encoded + junk)
            }
        }
        // The declared length is never trusted: a lie is reported as damage,
        // not as a 64 MB file, and nothing that large is allocated.
        var lyingLength = encoded
        lyingLength.replaceSubrange(encoded.count - 4 ..< encoded.count, with: [0, 0, 0, 4])
        #expect(throws: SceneFileCodec.FileError.invalidCompressedFile) { try SceneFileCodec.jsonData(from: lyingLength) }
    }

    /// RFC 1952 allows several members per file (`cat a.gz b.gz`, bgzip,
    /// parallel writers); gzip and Python read them as one concatenated stream.
    @Test func multiMemberGzipAndZeroPaddingDecode() throws {
        let first = Data(String(repeating: "{\"part\":1,", count: 300).utf8)
        let second = Data(String(repeating: "\"part\":2}", count: 300).utf8)
        let a = try SceneFileCodec.compressJSON(first)
        let b = try SceneFileCodec.compressJSON(second)
        // An empty member, as written by `gzip < /dev/null`.
        let empty = Data([0x1f, 0x8b, 0x08, 0, 0, 0, 0, 0, 0, 0xff, 3, 0, 0, 0, 0, 0, 0, 0, 0, 0])
        #expect(try SceneFileCodec.jsonData(from: a + b) == first + second)
        #expect(try SceneFileCodec.jsonData(from: a + empty) == first)
        #expect(try SceneFileCodec.jsonData(from: empty + a) == first)
        #expect(try SceneFileCodec.jsonData(from: a + a) == first + first)
        #expect(try SceneFileCodec.jsonData(from: a + Data(count: 512)) == first) // block padding
        #expect(throws: SceneFileCodec.FileError.invalidCompressedFile) { try SceneFileCodec.jsonData(from: empty) }
        #expect(throws: SceneFileCodec.FileError.invalidCompressedFile) { try SceneFileCodec.jsonData(from: a + b.prefix(b.count - 1)) }
        // The decoded cap applies to the whole file, not to each member.
        let half = try SceneFileCodec.compressJSON(Data(repeating: 0x20, count: SceneFileCodec.maximumJSONSize / 2 + 1))
        #expect(throws: SceneFileCodec.FileError.tooLarge) { try SceneFileCodec.jsonData(from: half + half) }
    }

    /// The compressed form must be plain gzip that tools outside the app read.
    @Test func compressedScenesAreStandardGzip() throws {
        let json = Data(String(repeating: "{\"scene\":[1.5,2.25,\"Mandelbulb 🌌\"]}", count: 500).utf8)
        let encoded = try SceneFileCodec.compressJSON(json)
        #expect(encoded.prefix(4) == Data([0x1f, 0x8b, 0x08, 0x00]))
        #expect(try SceneFileCodec.compressJSON(json) == encoded) // no timestamp
        // Known-answer check of the checksum gzip readers verify.
        #expect(SceneFileCodec.crc32(Data("123456789".utf8)) == 0xcbf4_3926)
        // A member written by another tool (Python's gzip module, with a file
        // name and timestamp in the header) decodes to the same JSON.
        let foreign = try #require(Data(base64Encoded: "H4sICADxU2UC/3NjZW5lLmpzb24Aq1bKS8xNVbJS8i8tKc5MSVUoyc/PUfgwv6dHSUepLDGnNLVYySraUM9Ux0jPyFRH1zi2FgAdcRlqMwAAAA=="))
        let expected = #"{"name":"Outside tool 🌌","values":[1.5,2.25,-3]}"#
        #expect(try String(decoding: SceneFileCodec.jsonData(from: foreign), as: UTF8.self) == expected)
    }

    @Test func gzipHeadersWithOptionalFieldsDecode() throws {
        let json = Data(String(repeating: "scene parameters ", count: 2000).utf8)
        let encoded = try SceneFileCodec.compressJSON(json)
        // FEXTRA + FNAME + FCOMMENT + FHCRC, as another writer might emit.
        var foreign = Data([0x1f, 0x8b, 0x08, 0x1e, 1, 2, 3, 4, 0x02, 0x03])
        foreign.append(contentsOf: [3, 0, 0xaa, 0xbb, 0xcc])
        foreign.append(Data("scene.thresh".utf8)); foreign.append(0)
        foreign.append(Data("a comment".utf8)); foreign.append(0)
        let headerCRC = UInt16(truncatingIfNeeded: SceneFileCodec.crc32(foreign))
        foreign.append(contentsOf: [UInt8(headerCRC & 0xff), UInt8(headerCRC >> 8)])
        let headerSize = foreign.count
        foreign.append(encoded.dropFirst(10))
        #expect(try SceneFileCodec.jsonData(from: foreign) == json)
        for length in [11, 14, 20, 30, headerSize] {
            #expect(throws: (any Error).self) { try SceneFileCodec.jsonData(from: Data(foreign.prefix(length))) }
        }
        var badHeaderCRC = foreign
        badHeaderCRC[headerSize - 1] ^= 0xff
        #expect(throws: SceneFileCodec.FileError.invalidCompressedFile) { try SceneFileCodec.jsonData(from: badHeaderCRC) }
    }

    /// The earlier private envelope, built here so the test does not depend on
    /// any bundled file still using it.
    private func legacyEnvelope(_ json: Data) throws -> Data {
        var compressed = Data(count: json.count + 1024)
        let count = compressed.withUnsafeMutableBytes { destination in
            json.withUnsafeBytes { source in
                compression_encode_buffer(destination.bindMemory(to: UInt8.self).baseAddress!, destination.count,
                    source.bindMemory(to: UInt8.self).baseAddress!, json.count, nil, COMPRESSION_LZFSE)
            }
        }
        try #require(count > 0)
        var result = Data("THRSCN01".utf8)
        for shift in stride(from: 56, through: 0, by: -8) { result.append(UInt8(truncatingIfNeeded: UInt64(json.count) >> shift)) }
        result.append(contentsOf: SHA256.hash(data: json))
        result.append(compressed.prefix(count))
        return result
    }

    /// Files saved in the earlier private `THRSCN01` envelope keep loading.
    @Test func legacyEnvelopeStillDecodesAndRejectsDamage() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let example = try Data(contentsOf: root.appendingPathComponent("Threshold/Examples/Scenes/Balanced_CC1AFEC0.thresh"))
        let original = try SceneFileCodec.jsonData(from: example)
        let legacy = try legacyEnvelope(original)
        #expect(SceneFileCodec.isCompressed(legacy))
        #expect(!SceneFileCodec.isGzip(legacy))
        let json = try SceneFileCodec.jsonData(from: legacy)
        #expect(json == original)
        // Re-saving moves the file to gzip without changing the document.
        let resaved = try SceneFileCodec.compressJSON(json)
        #expect(SceneFileCodec.isGzip(resaved))
        #expect(try SceneFileCodec.jsonData(from: resaved) == json)

        for length in [8, 47, legacy.count / 2, legacy.count - 1] {
            #expect(throws: (any Error).self) { try SceneFileCodec.jsonData(from: Data(legacy.prefix(length))) }
        }
        var badDigest = legacy
        badDigest[16] ^= 0xff
        #expect(throws: SceneFileCodec.FileError.self) { try SceneFileCodec.jsonData(from: badDigest) }
        var badPayload = legacy
        badPayload[48] ^= 0xff
        #expect(throws: SceneFileCodec.FileError.self) { try SceneFileCodec.jsonData(from: badPayload) }
        var unknownVersion = legacy
        unknownVersion[7] = Character("2").asciiValue!
        #expect(throws: SceneFileCodec.FileError.self) { try SceneFileCodec.jsonData(from: unknownVersion) }
        var hugeLength = legacy
        for index in 8..<16 { hugeLength[index] = 0xff }
        #expect(throws: SceneFileCodec.FileError.self) { try SceneFileCodec.jsonData(from: hugeLength) }
    }

    @MainActor
    @Test func sceneExportsPreserveSettingsAndAnimationKeyframes() throws {
        let settings = RenderSettings()
        settings.fractalScale = 3.25
        var preset = FractalPreset.fromSettings(settings, name: "Codec preset \(UUID())")
        preset.tags = ["Compression", "Test"]
        let presetURL = try PresetManager.exportPresetFile(preset, catalog: .shipped)
        #expect(presetURL.pathExtension == "threshx")
        defer { try? FileManager.default.removeItem(at: presetURL) }
        let presetData = try Data(contentsOf: presetURL)
        #expect(SceneFileCodec.isGzip(presetData))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decodedPreset = try SceneFileCodec.decode(FractalPreset.self, from: presetData, decoder: decoder)
        #expect(decodedPreset.id == preset.id)
        #expect(decodedPreset.fractalScale == preset.fractalScale)
        #expect(decodedPreset.tags == preset.tags)

        let keyframe = AnimationKeyframe(from: settings)
        var scene = AnimationScene(name: "Codec animation \(UUID())", initialKeyframe: keyframe)
        scene.keyframes.append(keyframe)
        let sceneURL = try #require(AnimationManager.exportSceneFile(scene))
        defer { try? FileManager.default.removeItem(at: sceneURL) }
        let sceneData = try Data(contentsOf: sceneURL)
        #expect(SceneFileCodec.isGzip(sceneData))
        let decodedScene = try SceneFileCodec.decode(AnimationScene.self, from: sceneData, decoder: decoder)
        #expect(decodedScene.id == scene.id)
        #expect(decodedScene.keyframes == scene.keyframes)
    }

}
