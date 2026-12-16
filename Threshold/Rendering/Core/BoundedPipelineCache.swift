/// Actor-owned LRU for specialized pipelines. Generic fallback pipelines live
/// separately, so evicting a specialization never removes the rendering fallback.
/// Finds an already-built stand-in for a pipeline key that differs only in its
/// FC_WARP_TYPE_MASK token (`_WM<hex>`).
///
/// A pipeline compiled with a superset mask (or with no mask at all, which
/// compiles every warp kernel in) executes any stack the requested mask covers
/// and bakes every other constant identically, so it can draw the frame while
/// the exact variant compiles instead of the much slower generic shader.
enum WarpMaskPipelineFallback {
    /// Splits `key` around its `_WM<hex>` token.
    static func split(_ key: String) -> (prefix: Substring, mask: Int32, suffix: Substring)? {
        guard let token = key.range(of: "_WM", options: .backwards) else { return nil }
        let tail = key[token.upperBound...]
        let end = tail.firstIndex(of: "_") ?? tail.endIndex
        guard let mask = Int32(tail[..<end], radix: 16) else { return nil }
        return (key[..<token.lowerBound], mask, tail[end...])
    }

    /// The key in `keys` that can stand in for `key`, preferring the fewest
    /// extra kernels; nil when there is none.
    static func supersetKey(of key: String, in keys: some Sequence<String>) -> String? {
        guard let wanted = split(key) else { return nil }
        let unmasked = String(wanted.prefix) + String(wanted.suffix)
        var best: (key: String, extra: Int)?
        for candidate in keys where candidate != key {
            let extra: Int
            if candidate == unmasked {
                extra = Int.max
            } else if let other = split(candidate), other.prefix == wanted.prefix,
                      other.suffix == wanted.suffix, other.mask & wanted.mask == wanted.mask {
                extra = (other.mask & ~wanted.mask).nonzeroBitCount
            } else {
                continue
            }
            if best == nil || extra < best!.extra { best = (candidate, extra) }
        }
        return best?.key
    }
}

struct BoundedPipelineCache<Value> {
    private var values: [String: Value] = [:]
    private var recency: [String] = []
    let capacity: Int

    init(capacity: Int = 128) { self.capacity = max(1, capacity) }

    subscript(key: String) -> Value? {
        mutating get {
            guard let value = values[key] else { return nil }
            recency.removeAll { $0 == key }
            recency.append(key)
            return value
        }
        set {
            if let newValue {
                values[key] = newValue
                recency.removeAll { $0 == key }
                recency.append(key)
                while recency.count > capacity {
                    values.removeValue(forKey: recency.removeFirst())
                }
            } else {
                removeValue(forKey: key)
            }
        }
    }

    /// Probe without changing recency until a compatible pipeline wins.
    mutating func mostRecent(where matches: (Value) -> Bool) -> Value? {
        for key in recency.reversed() {
            if let value = values[key], matches(value) { return self[key] }
        }
        return nil
    }

    var keys: Dictionary<String, Value>.Keys { values.keys }
    var count: Int { values.count }

    @discardableResult
    mutating func removeValue(forKey key: String) -> Value? {
        recency.removeAll { $0 == key }
        return values.removeValue(forKey: key)
    }

    mutating func removeAll() {
        values.removeAll()
        recency.removeAll()
    }
}
