import Foundation

private enum SectionCodingKeys: String, CodingKey {
    case heading, bullets, bulletEvidence
}

private enum ItemCodingKeys: String, CodingKey {
    case text, owner, deadline, evidence
}

/// Consumes any JSON value. Unkeyed containers advance only on a successful
/// decode, so skipping a malformed element needs a decode that cannot fail.
private struct SkippedJSONValue: Decodable {
    private struct AnyKey: CodingKey {
        let stringValue: String
        let intValue: Int?
        init(stringValue: String) { self.stringValue = stringValue; intValue = nil }
        init(intValue: Int) { stringValue = String(intValue); self.intValue = intValue }
    }

    init(from decoder: Decoder) throws {
        if var array = try? decoder.unkeyedContainer() {
            while !array.isAtEnd { _ = try array.decode(SkippedJSONValue.self) }
        } else if let object = try? decoder.container(keyedBy: AnyKey.self) {
            for key in object.allKeys { _ = try object.decode(SkippedJSONValue.self, forKey: key) }
        }
        // Scalars and null need no consumption beyond the element decode itself.
    }
}

/// Object-shaped bullet (`{"text": …, "evidence": […], "owner": null}`);
/// every field is optional so extra keys or nulls never fail the bullet.
private struct ObjectBullet: Decodable {
    private enum CodingKeys: String, CodingKey { case text, bullet, description }
    let text: String?

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        text = [CodingKeys.text, .bullet, .description].lazy
            .compactMap { try? container.decodeIfPresent(String.self, forKey: $0) }
            .first
    }
}

/// Decodes each element independently, skipping only the malformed ones.
private func decodeEachElement<T>(
    of container: inout any UnkeyedDecodingContainer,
    _ element: (inout any UnkeyedDecodingContainer) throws -> T?
) -> [T] {
    var result: [T] = []
    while !container.isAtEnd {
        let index = container.currentIndex
        if let value = try? element(&container) {
            result.append(value)
        }
        if container.currentIndex == index {
            guard (try? container.decode(SkippedJSONValue.self)) != nil,
                  container.currentIndex > index
            else { break }
        }
    }
    return result
}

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
        return decodeEachElement(of: &array) { array in
            if let value = try? array.decode(String.self) { return value }
            return try array.decode(ObjectBullet.self).text
        }
    }

    /// Decodes action items one by one so a single malformed entry (missing or
    /// null `text`) drops only itself, never every commitment.
    static func decodeActionItems<K: CodingKey>(
        from container: KeyedDecodingContainer<K>,
        forKey key: K
    ) -> [Item] {
        guard var array = try? container.nestedUnkeyedContainer(forKey: key) else {
            return []
        }
        return decodeEachElement(of: &array) { try $0.decode(Item.self) }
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
        return decodeEachElement(of: &outer) { outer in
            if (try? outer.decodeNil()) == true { return [] }
            if let list = try? outer.decode([String].self) { return list }
            if let single = try? outer.decode(String.self) { return [single] }
            _ = try outer.decode(SkippedJSONValue.self)
            return []
        }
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
