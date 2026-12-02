import Foundation

private enum SectionCodingKeys: String, CodingKey {
    case heading, bullets, bulletEvidence
}

private enum ItemCodingKeys: String, CodingKey {
    case text, owner, deadline, evidence
}

private struct IgnoredJSONValue: Decodable {}

extension StructuredSummary.Section {
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: SectionCodingKeys.self)
        heading = try container.decode(String.self, forKey: .heading)
        bullets = StructuredSummary.decodeBullets(from: container, forKey: .bullets)
        bulletEvidence = StructuredSummary.decodeBulletEvidence(
            from: container,
            forKey: .bulletEvidence,
            bulletCount: bullets.count)
    }
}

extension StructuredSummary.Item {
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: ItemCodingKeys.self)
        text = try container.decode(String.self, forKey: .text)
        owner = (try? container.decodeIfPresent(String.self, forKey: .owner)) ?? ""
        deadline = try? container.decodeIfPresent(String.self, forKey: .deadline)
        evidence = StructuredSummary.decodeFlatStringList(from: container, forKey: .evidence)
    }
}

extension StructuredSummary {
    /// Decodes a bullet array tolerating either plain strings or `{text/bullet}` objects.
    static func decodeBullets<K: CodingKey>(
        from container: KeyedDecodingContainer<K>,
        forKey key: K
    ) -> [String] {
        if let strings = try? container.decode([String].self, forKey: key) {
            return strings
        }
        guard var array = try? container.nestedUnkeyedContainer(forKey: key) else {
            return []
        }
        var result: [String] = []
        while !array.isAtEnd {
            if let value = try? array.decode(String.self) {
                result.append(value)
            } else if let obj = try? array.decode([String: String].self),
                      let text = obj["text"] ?? obj["bullet"] ?? obj["description"] {
                result.append(text)
            } else {
                _ = try? array.decode(IgnoredJSONValue.self)
            }
        }
        return result
    }

    /// Decodes `bulletEvidence` without failing the whole summary when a local
    /// model flattens `[["E1"]]` to `["E1"]` or emits `null` entries.
    static func decodeBulletEvidence<K: CodingKey>(
        from container: KeyedDecodingContainer<K>,
        forKey key: K,
        bulletCount: Int
    ) -> [[String]]? {
        guard container.contains(key),
              (try? container.decodeNil(forKey: key)) != true
        else { return nil }
        if let nested = try? container.decode([[String]].self, forKey: key) {
            return nested
        }
        if let flat = try? container.decode([String].self, forKey: key) {
            if flat.isEmpty { return [] }
            // Flat tags map unambiguously only onto a single bullet; multi-bullet
            // sections drop misaligned evidence instead of discarding the summary.
            return bulletCount == 1 ? [flat] : nil
        }
        guard var outer = try? container.nestedUnkeyedContainer(forKey: key) else {
            return nil
        }
        var rows: [[String]] = []
        while !outer.isAtEnd {
            if (try? outer.decodeNil()) == true {
                rows.append([])
            } else if let list = try? outer.decode([String].self) {
                rows.append(list)
            } else if let single = try? outer.decode(String.self) {
                rows.append([single])
            } else {
                _ = try? outer.decode(IgnoredJSONValue.self)
                rows.append([])
            }
        }
        return rows
    }

    /// Decodes an optional evidence tag list tolerating either `[String]` or
    /// accidentally double-nested `[[String]]`.
    static func decodeFlatStringList<K: CodingKey>(
        from container: KeyedDecodingContainer<K>,
        forKey key: K
    ) -> [String]? {
        guard container.contains(key),
              (try? container.decodeNil(forKey: key)) != true
        else { return nil }
        if let flat = try? container.decode([String].self, forKey: key) {
            return flat
        }
        if let nested = try? container.decode([[String]].self, forKey: key) {
            return nested.flatMap { $0 }
        }
        if let single = try? container.decode(String.self, forKey: key) {
            return [single]
        }
        return nil
    }
}
