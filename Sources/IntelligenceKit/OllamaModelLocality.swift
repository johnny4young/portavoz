import Foundation

/// Tells an Ollama model that runs on this Mac from one that Ollama runs on its
/// own servers. Both answer on the same loopback address, so the host alone
/// cannot prove that meeting text stays here.
public enum OllamaModelLocality {
    /// Ollama tags its cloud models `cloud` or `<size>-cloud`, and runs them
    /// without a download. A registry port (`localhost:5000/model`) is not a tag.
    public static func isCloudName(_ name: String) -> Bool {
        let model = lastComponent(of: withoutDigest(normalized(name)))
        guard let colon = model.lastIndex(of: ":") else { return false }
        let tag = model[model.index(after: colon)...]
        return tag == "cloud" || tag.hasSuffix("-cloud")
    }

    /// Whether two Ollama model references name the same model after normalizing
    /// default registry prefixes, case, and an implicit `:latest` tag.
    public static func namesMatch(_ lhs: String, _ rhs: String) -> Bool {
        guard !withoutDigest(normalized(lhs)).isEmpty,
              !withoutDigest(normalized(rhs)).isEmpty else { return false }
        return canonical(lhs) == canonical(rhs)
    }

    /// The metadata also covers a cloud model that was copied under another name.
    static func isRemote(name: String, remoteHost: String?, remoteModel: String?) -> Bool {
        [remoteHost, remoteModel].contains { $0?.isEmpty == false } || isCloudName(name)
    }

    /// Whether an `/api/tags` answer lists `model` as remote. `nil` means that
    /// the answer is not an Ollama model list. A model the list lacks is not
    /// remote: Ollama answers with its own "not found".
    public static func isListedAsRemote(_ model: String, inTags data: Data) -> Bool? {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let tags = try? decoder.decode(Tags.self, from: data) else { return nil }
        let wanted = canonical(model)
        return tags.models.contains { entry in
            [entry.name, entry.model].contains { $0.map(canonical) == wanted }
                && isEntryRemote(entry)
        }
    }

    /// Filters out cloud-named models and renamed cloud aliases reported in an
    /// Ollama `/api/tags` payload. Returns `nil` when `data` is not an Ollama list.
    public static func filterLocalModels(_ models: [String], inTags data: Data) -> [String]? {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let tags = try? decoder.decode(Tags.self, from: data) else { return nil }
        var remoteCanonicals: Set<String> = []
        for entry in tags.models where isEntryRemote(entry) {
            for candidate in [entry.name, entry.model].compactMap({ $0 })
            where !withoutDigest(normalized(candidate)).isEmpty {
                remoteCanonicals.insert(canonical(candidate))
            }
        }
        return models.filter { model in
            !isCloudName(model) && !remoteCanonicals.contains(canonical(model))
        }
    }

    private static func isEntryRemote(_ entry: Entry) -> Bool {
        isRemote(
            name: entry.name ?? entry.model ?? "",
            remoteHost: entry.remoteHost,
            remoteModel: entry.remoteModel)
            || (entry.model.map(isCloudName) ?? false)
    }

    // Only the identity and location fields, so another server's list with
    // different size or detail types still decodes.
    private struct Tags: Decodable {
        let models: [Entry]
    }
    private struct Entry: Decodable {
        let name: String?
        let model: String?
        let remoteHost: String?
        let remoteModel: String?
    }

    private static func normalized(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func withoutDigest(_ name: String) -> String {
        let afterLastSlash = name.lastIndex(of: "/").map { name.index(after: $0) } ?? name.startIndex
        guard let digestStart = name[afterLastSlash...].firstIndex(of: "@") else { return name }
        return String(name[..<digestStart]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func lastComponent(of name: String) -> Substring {
        name.split(separator: "/").last ?? ""
    }

    /// `llama3.2`, `library/llama3.2`, `llama3.2:`, and `llama3.2:latest@sha256:...` are one model.
    private static func canonical(_ name: String) -> String {
        var name = withoutDigest(normalized(name))
        for prefix in ["registry.ollama.ai/", "ollama.com/", "library/"] where name.hasPrefix(prefix) {
            name.removeFirst(prefix.count)
        }
        let component = lastComponent(of: name)
        if let colon = component.lastIndex(of: ":") {
            let tag = component[component.index(after: colon)...]
            return tag.isEmpty ? "\(name)latest" : name
        }
        return "\(name):latest"
    }
}
