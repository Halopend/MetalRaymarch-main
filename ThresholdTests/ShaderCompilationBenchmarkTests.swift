import Foundation
import Testing
@testable import Threshold

@Suite("Shader compilation benchmark sources")
struct ShaderCompilationBenchmarkTests {
    @Test("Export production sources for isolated compilation timing",
          .enabled(if: ProcessInfo.processInfo.environment["THRESHOLD_SHADER_BENCHMARK_SOURCE_DIR"] != nil))
    func exportSources() throws {
        let path = try #require(ProcessInfo.processInfo.environment["THRESHOLD_SHADER_BENCHMARK_SOURCE_DIR"])
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var formula = FractalPrimitiveKind.sphere.formula
        formula.id = "benchmark.sphere"
        formula.functionStem = "BenchmarkSphere"
        formula.metalSource = """
        FORCE_INLINE float DE_BenchmarkSphere_Dist(float3 p, FormulaParams fp, float3x3 rot, int iterations) {
            return length(p) - fp.params[0] + THRESHOLD_BENCHMARK_SALT;
        }
        FORCE_INLINE float DE_BenchmarkSphere(float3 p, FormulaParams fp, float3x3 rot,
            int iterations, int colorIterations, thread OrbitData& orbit) {
            orbit.trap = dot(p,p); orbit.trapPosition = p; orbit.finalP = p;
            orbit.trapIteration = 0; orbit.iterationsUsed = 1;
            return DE_BenchmarkSphere_Dist(p, fp, rot, iterations);
        }
        """
        var fixtures: [(String, EmbeddedFormula)] = [("sphere", formula)]
        for (name, type) in [("quaternion-julia", FractalModelType.quaternionJulia),
                             ("theli-pseudo-kleinian", .theliPseudoKleinian),
                             ("box-fold-mandelbulb", .boxFoldMandelbulb)] {
            var complex = try #require(EmbeddedFormula.studioDraft(for: type,
                parameterValues: type.defaultFormulaParams(), mandelboxScale: 2.8))
            complex.id = "benchmark." + name
            let expression = try NSRegularExpression(pattern: "(FORCE_INLINE float DE_" + complex.functionStem + "(?:_Dist)?\\([^{}]+\\)\\s*\\{)")
            let range = NSRange(complex.metalSource.startIndex..., in: complex.metalSource)
            #expect(expression.numberOfMatches(in: complex.metalSource, range: range) == 2)
            complex.metalSource = expression.stringByReplacingMatches(in: complex.metalSource, range: range,
                withTemplate: "$1\n    pos.x += THRESHOLD_BENCHMARK_SALT;")
            // Legacy modules expose their built-in names globally. Keep the
            // benchmark copy in its own namespace in EVERY variant so the same
            // equation can be measured without duplicate definitions.
            let stem = complex.functionStem
            complex.functionStem = "Benchmark" + stem
            complex.metalSource = "namespace BenchmarkEquation {\n" + complex.metalSource + "\n}\n" + """
            FORCE_INLINE float DE_Benchmark\(stem)_Dist(float3 pos, FormulaParams fp, float3x3 rot, int iterations) {
                return BenchmarkEquation::DE_\(stem)_Dist(pos, fp, rot, iterations);
            }
            FORCE_INLINE float DE_Benchmark\(stem)(float3 pos, FormulaParams fp, float3x3 rot,
                int iterations, int colorIterations, thread OrbitData& orbit) {
                return BenchmarkEquation::DE_\(stem)(pos, fp, rot, iterations, colorIterations, orbit);
            }
            """
            fixtures.append((name, complex))
        }
        let cases: [(String, CustomShaderCompiler.Profile, Bool)] = [
            ("full-legacy", .full, false), ("full-explicit", .full, true),
            ("fragment-explicit", .fragment, true)
        ]
        var synthesisTimes: [String: Double] = [:]
        for (fixtureName, original) in fixtures {
            let fixtureDirectory = directory.appendingPathComponent(fixtureName, isDirectory: true)
            try FileManager.default.createDirectory(at: fixtureDirectory, withIntermediateDirectories: true)
            for (name, profile, explicit) in cases {
                var variant = original
                variant.schemaVersion = explicit ? 2 : 1
                variant.shaderContract = explicit ? (original.shaderContract ?? FormulaShaderContract()) : nil
                let start = ProcessInfo.processInfo.systemUptime
                let source = try CustomShaderCompiler.synthesizeSource(fractal: variant, spaceWarp: nil, profile: profile)
                synthesisTimes[fixtureName + "/" + name] = ProcessInfo.processInfo.systemUptime - start
                try source.write(to: fixtureDirectory.appendingPathComponent(name + ".metal"), atomically: true, encoding: .utf8)
            }
        }
        try JSONSerialization.data(withJSONObject: synthesisTimes, options: [.prettyPrinted, .sortedKeys])
            .write(to: directory.appendingPathComponent("synthesis-times.json"), options: .atomic)
    }
}
