import Foundation

/// Tells an Ollama model that runs on this Mac from one that Ollama runs on its
/// own servers. Both answer on the same loopback address, so the host alone
/// cannot prove that meeting text stays here.
public enum OllamaModelLocality {
    /// Ollama tags its cloud models `cloud` or `<size>-cloud`, and runs them
    /// without a download. A registry port (`localhost:5000/model`) is not a tag.
    public static func isCloudName(_ name: String) -> Bool {
        let model = lastComponent(of: normalized(name))
        guard let colon = model.lastIndex(of: ":") else { return false }
        let tag = model[model.index(after: colon)...]
        return tag == "cloud" || tag.hasSuffix("-cloud")
    }

    /// Whether Ollama would resolve this reference without the name that its list
    /// shows: a manifest digest of 12 or more digits, or a name with a URL scheme.
    public static func bypassesModelList(_ name: String) -> Bool {
        let name = normalized(name)
        return name.contains("://")
            || name.wholeMatch(of: #/((mlx(runner)?|ggml|llama[._-]?cpp):)?(sha256[:-])?[0-9a-f]{12,64}/#) != nil
    }

    /// The metadata also covers a cloud model that was copied under another name.
    static func isRemote(name: String, remoteHost: String?, remoteModel: String?) -> Bool {
        [remoteHost, remoteModel].contains { $0?.isEmpty == false } || isCloudName(name)
    }

    /// Whether an `/api/tags` answer lists `model` as remote. `nil` means that
    /// the answer is not an Ollama model list. A model the list lacks is not
    /// remote: Ollama answers with its own "not found".
    public static func isListedAsRemote(_ model: String, inTags data: Data) -> Bool? {
        localModels(among: [model], inTags: data).map(\.isEmpty)
    }

    /// `models` without the ones that an `/api/tags` answer lists as remote, or
    /// `nil` when the answer is not an Ollama model list.
    public static func localModels(among models: [String], inTags data: Data) -> [String]? {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let tags = try? decoder.decode(Tags.self, from: data) else { return nil }
        let remote = tags.models.filter { entry in
            isRemote(
                name: entry.name ?? entry.model ?? "",
                remoteHost: entry.remoteHost,
                remoteModel: entry.remoteModel)
        }
        let remoteNames = Set(remote.flatMap { [$0.name, $0.model].compactMap { $0 }.map(canonical) })
        return models.filter { !remoteNames.contains(canonical($0)) }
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

    private static func lastComponent(of name: String) -> Substring {
        name.split(separator: "/").last ?? ""
    }

    /// `llama3.2`, `library/llama3.2` and `llama3.2:latest` are one model.
    private static func canonical(_ name: String) -> String {
        var name = normalized(name)
        for prefix in ["registry.ollama.ai/", "ollama.com/", "library/"] where name.hasPrefix(prefix) {
            name.removeFirst(prefix.count)
        }
        return lastComponent(of: name).contains(":") ? name : "\(name):latest"
    }
}
