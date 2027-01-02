import Foundation

/// Finds a way from one set of numbers to another along which the picture changes as little as it can. A straight line often
/// runs through places where a small step gives a wholly different shape. This feels its way from both ends at once, by tiny
/// pictures of many small steps, and then bends the path it found wherever a bend changes the picture less.
///
/// The website's walker (`WebExport/out/experiments/stability-map.html?walk`) is the same search, with the same numbers.
/// It knows nothing of scenes: `look` makes the pictures.
struct PathWalker: Sendable {
    /// A value from 0 to 1 for each number that may move.
    typealias Place = [Float]
    /// How near the shape is in each direction, from 0 for nothing to 1.
    typealias Picture = [Float]

    struct Path: Equatable, Sendable {
        /// Evenly spaced in time: more of them where the picture changes faster.
        var places: [Place]
        /// How many times over the whole picture changes along it, and the largest jump between two looks, as a share of a whole picture.
        var changes: Float, jump: Float
        /// The share of the way on which the view is nearly all wall, or nearly empty.
        var blank: Float
    }
    struct Result: Equatable, Sendable {
        var walked: Path, straight: Path
        /// Whether the search found nothing better than the straight line.
        var isStraight: Bool { walked == straight }
    }
    enum Progress: Equatable, Sendable { case feeling(steps: Int), bending(tried: Int, kept: Int) }

    /// For each number, how much further its 0 to 1 reaches than its control does.
    var extent: [Float]
    /// How far apart the pictures of two unrelated places are.
    var unlike: Float
    var look: @Sendable ([Place]) async throws -> [Picture]
    var report: @Sendable (Progress) async -> Void = { _ in }
    var random = SplitMix(state: 0x7468_7265_7368)
    /// The search stops bending after this long, or this many rounds.
    var time: Duration = .seconds(15), rounds = 260

    private static let stops = 65, looks = 193
    private var count: Int { extent.count }
    /// What the two ends show. A view that is emptier, or more full of wall, than both is dull to pass through.
    private var ends: (hit: Float, wall: Float) = (0, 1)

    init(extent: [Float], unlike: Float, look: @escaping @Sendable ([Place]) async throws -> [Picture]) {
        self.extent = extent; self.unlike = unlike; self.look = look
    }

    mutating func walk(from start: Place, to goal: Place) async throws -> Result {
        let line = (0..<Self.stops).map { Self.mix(start, goal, Float($0) / Float(Self.stops - 1)) }
        guard distance(start, goal) > 1e-4 else {
            let still = Path(places: line, changes: 0, jump: 0, blank: 0); return Result(walked: still, straight: still)
        }
        let tips = try await look([start, goal]).map(Self.seen)
        ends = (min(tips[0].hit, tips[1].hit), max(tips[0].wall, tips[1].wall))
        let straight = try await score(line)
        let felt = try await feel(from: start, to: goal, straight: straight)
        let bent = try await bend(worth(felt) < worth(straight) ? felt : straight)
        // A detour has to be worth it.
        return Result(walked: worth(bent) < 0.95 * worth(straight) ? bent : straight, straight: straight)
    }

    // MARK: Feeling the way

    /// Both ends step toward each other, each time taking the step that changes the picture least.
    private mutating func feel(from start: Place, to goal: Place, straight: Path) async throws -> Path {
        let all = distance(start, goal), step = all / 16, rate = straight.changes / all
        var best: Path?, steps = 0
        // Up to four tries, each keener to go around places where the view is nearly blank.
        for go in 0..<4 {
            if let best, best.blank <= 0.04 { break }
            var sides = [[start], [goal]], seen = try await look([start, goal]), k = 0
            let stop = steps + 70
            while distance(sides[0].last!, sides[1].last!) > step * 1.3, steps < stop {
                try Task.checkCancellation()
                let from = sides[k].last!, to = sides[1 - k].last!, tries = self.steps(from: from, to: to, step: step, go: go)
                let pictures = try await look(tries.flatMap { [Self.mix(from, $0, 0.5), $0] })
                var least = Float.infinity, chosen = 0
                for (i, end) in tries.enumerated() {
                    let half = pictures[2 * i], whole = pictures[2 * i + 1]
                    var cost = strain(apart(seen[k], half)) + strain(apart(half, whole))
                    cost += (dull(half) + dull(whole)) * Float(1 + 3 * go)
                    cost += rate * distance(end, to)
                    if cost < least { least = cost; chosen = i }
                }
                sides[k].append(tries[chosen]); seen[k] = pictures[2 * chosen + 1]; k = 1 - k; steps += 1
                await report(.feeling(steps: steps))
            }
            let now = try await score(sides[0] + sides[1].reversed())
            if best.map({ worth(now) < worth($0) }) ?? true { best = now }
        }
        return best ?? straight
    }

    /// Steps worth trying from one side: toward the other, more or less scattered, and some that move only a few of the numbers.
    private mutating func steps(from: Place, to: Place, step: Float, go: Int) -> [Place] {
        let left = distance(from, to), toward = zip(to, from).map { $0 - $1 }
        var list: [Place] = []
        for c in 0..<48 {
            let isPartial = c >= 30, length = step * (0.5 + unit() * 0.9)
            let scatter: Float = c < 6 ? 0 : 0.25 + (1.3 + Float(go) * 0.5) * unit()
            var way = [Float](repeating: 0, count: count)
            for i in 0..<count {
                if isPartial { way[i] = unit() < 0.35 ? toward[i] * extent[i] : 0 }
                else { way[i] = toward[i] * extent[i] / left + scatter * bell() / Float(count).squareRoot() }
            }
            let size = Self.length(way)
            guard size > 1e-6 else { continue }
            let reach = isPartial ? min(length, size) : length
            let end = (0..<count).map { Self.clamp(from[$0] + way[$0] / size * reach / extent[$0]) }
            if left - distance(end, to) >= step * 0.12 { list.append(end) }
        }
        return list.isEmpty ? [Self.mix(from, to, min(1, step / left))] : list
    }

    // MARK: Bending

    private struct Bend { var from: Int, to: Int, part: [Place], looks: [Picture] = [], gain: Float = 0 }

    /// Shifts a stretch of the path at a time. A bend stays when the picture then changes less.
    private mutating func bend(_ path: Path) async throws -> Path {
        var places = path.places, looks = try await look(places), gaps = gaps(looks)
        var tried = 0, kept = 0, idle = 0, round = 0
        let clock = ContinuousClock(), began = clock.now
        while round < rounds, idle < 45 {
            let spent = Float((clock.now - began) / time)
            if spent >= 1 { break }
            try Task.checkCancellation()
            let heat = 0.22 * (1 - max(Float(round) / Float(rounds), spent)) + 0.02
            var bends = bends(of: places, gaps: gaps, heat: heat)
            let pictures = try await look(bends.flatMap(\.part))
            var next = 0
            for i in bends.indices {
                let b = bends[i], seen = Array(pictures[next..<next + b.part.count]); next += b.part.count
                let now = self.gaps([looks[b.from]] + seen + [looks[b.to]])
                let before = gaps[b.from..<b.to].reduce(0) { $0 + strain($1) } + looks[(b.from + 1)..<b.to].reduce(0) { $0 + dull($1) }
                let after = now.reduce(0) { $0 + strain($1) } + seen.reduce(0) { $0 + dull($1) }
                bends[i].looks = seen; bends[i].gain = before - after
            }
            var taken: [Bend] = []
            for b in bends.sorted(by: { $0.gain > $1.gain }) {
                guard b.gain >= 0.002, !taken.contains(where: { b.from < $0.to && $0.from < b.to }) else { continue }
                taken.append(b)
                places.replaceSubrange((b.from + 1)..<b.to, with: b.part); looks.replaceSubrange((b.from + 1)..<b.to, with: b.looks)
            }
            gaps = self.gaps(looks)
            kept += taken.count; tried += bends.count; idle = taken.isEmpty ? idle + 1 : 0; round += 1
            if round % 20 == 0 {
                places = Self.evenly(places, Self.stops, by: floored(gaps)); looks = try await look(places); gaps = self.gaps(looks)
            }
            await report(.bending(tried: tried, kept: kept))
        }
        return try await score(places)
    }

    private mutating func bends(of places: [Place], gaps: [Float], heat: Float) -> [Bend] {
        let last = Self.stops - 1
        var bends: [Bend] = []
        for c in 0..<14 {
            // Half of them where the picture changes most.
            var middle = 1 + Int(unit() * Float(last - 1))
            if c < 7 {
                var left = unit() * gaps.reduce(0) { $0 + $1 * $1 }; middle = 1
                for gap in gaps { left -= gap * gap; if left <= 0 { break }; middle += 1 }
            }
            middle = min(max(middle, 1), last - 1)
            let width = 2 + Int(unit() * 18), from = max(0, middle - width), to = min(last, middle + width)
            let isSingle = unit() < 0.5, only = min(Int(unit() * Float(count)), count - 1)
            var shift = [Float](repeating: 0, count: count)
            for i in 0..<count where !isSingle || i == only { shift[i] = bell() * (isSingle ? 1.6 : 1) * heat / extent[i] }
            let part = ((from + 1)..<to).map { q -> Place in
                let f = q <= middle ? Float(q - from) / Float(middle - from) : Float(to - q) / Float(to - middle), eased = f * f * (3 - 2 * f)
                return (0..<count).map { Self.clamp(places[q][$0] + shift[$0] * eased) }
            }
            if !part.isEmpty { bends.append(Bend(from: from, to: to, part: part)) }
        }
        // A stretch pulled straight, which undoes detours that are no use.
        for _ in 0..<3 {
            let from = Int(unit() * 56), to = min(last, from + 3 + Int(unit() * 20))
            bends.append(Bend(from: from, to: to, part: ((from + 1)..<to).map { Self.mix(places[from], places[to], Float($0 - from) / Float(to - from)) }))
        }
        return bends
    }

    // MARK: Measures

    private func score(_ path: [Place]) async throws -> Path {
        let steps = zip(path, path.dropFirst()).map { distance($0, $1) + 1e-6 }
        let first = Self.evenly(path, Self.looks, by: steps), paced = Self.evenly(first, Self.looks, by: floored(gaps(try await look(first))))
        let pictures = try await look(paced), gaps = gaps(pictures)
        let blank = Float(pictures.count { self.blank($0) > 0.5 }) / Float(pictures.count)
        return Path(places: Self.evenly(paced, Self.stops, by: floored(gaps)), changes: gaps.reduce(0, +), jump: gaps.max() ?? 0, blank: blank)
    }
    private func worth(_ path: Path) -> Float { path.changes + 3 * max(0, path.jump - 0.2) + 20 * path.blank }
    /// A large jump counts for more than the same change in small ones.
    private func strain(_ gap: Float) -> Float { gap + 3 * max(0, gap - 0.2) }
    /// What a place costs in time: its change, and a little for standing nearly still.
    private func floored(_ gaps: [Float]) -> [Float] {
        let sum = gaps.reduce(0, +), least = 0.15 * (sum > 0 ? sum : 1) / Float(gaps.count); return gaps.map { $0 + least }
    }
    private func gaps(_ pictures: [Picture]) -> [Float] { zip(pictures, pictures.dropFirst()).map { apart($0, $1) } }
    private func apart(_ a: Picture, _ b: Picture) -> Float { Self.apart(a, b) / unlike }
    private func distance(_ a: Place, _ b: Place) -> Float {
        var sum: Float = 0
        for i in 0..<count { let d = (a[i] - b[i]) * extent[i]; sum += d * d }
        return sum.squareRoot()
    }
    private func blank(_ picture: Picture) -> Float {
        let (hit, wall) = Self.seen(picture), most = min(0.94, max(0.6, ends.wall + 0.05))
        let full = (wall - most) / (0.97 - most), empty = 1 - hit / (0.6 * ends.hit + 1e-6)
        return Self.clamp(max(full, empty))
    }
    private func dull(_ picture: Picture) -> Float { 0.4 * blank(picture) }

    /// The share of a picture that shows anything, and the share that is right in front of the viewer.
    static func seen(_ picture: Picture) -> (hit: Float, wall: Float) {
        var hit = 0, wall = 0
        for v in picture { if v > 0 { hit += 1 }; if v > 0.999 { wall += 1 } }
        return (Float(hit) / Float(picture.count), Float(wall) / Float(picture.count))
    }
    static func apart(_ a: Picture, _ b: Picture) -> Float {
        a.withUnsafeBufferPointer { a in b.withUnsafeBufferPointer { b in
            var sum: Float = 0
            for i in 0..<min(a.count, b.count) { sum += abs(a[i] - b[i]) }
            return sum / Float(max(a.count, 1))
        } }
    }
    static func mix(_ a: Place, _ b: Place, _ t: Float) -> Place {
        // Exactly the ends at the ends.
        t <= 0 ? a : t >= 1 ? b : zip(a, b).map { $0 + ($1 - $0) * t }
    }
    static func clamp(_ v: Float) -> Float { min(max(v, 0), 1) }
    private static func length(_ v: [Float]) -> Float { v.reduce(0) { $0 + $1 * $1 }.squareRoot() }

    /// `count` places along the same path, as far from each other as `costs` says, one for each stretch between two of its places.
    static func evenly(_ path: [Place], _ count: Int, by costs: [Float]) -> [Place] {
        var ends: [Float] = [0]
        for cost in costs { ends.append(ends.last! + cost) }
        let all = ends.last! > 0 ? ends.last! : 1
        var j = 1
        return (0..<count).map { k in
            if k == 0 { return path.first! }; if k == count - 1 { return path.last! }
            let t = all * Float(k) / Float(count - 1)
            while j < path.count - 1, ends[j] < t { j += 1 }
            let span = ends[j] - ends[j - 1]
            return mix(path[j - 1], path[j], clamp((t - ends[j - 1]) / (span > 0 ? span : 1)))
        }
    }

    // MARK: Chance

    private mutating func unit() -> Float { Float.random(in: 0..<1, using: &random) }
    /// About as likely to be on either side of 0, and rarely beyond 1.
    private mutating func bell() -> Float { unit() + unit() + unit() - 1.5 }

    /// The same search finds the same path.
    struct SplitMix: RandomNumberGenerator, Sendable {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }
}
