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

    /// The metadata also covers a cloud model that was copied under another name.
    static func isRemote(name: String, remoteHost: String?, remoteModel: String?) -> Bool {
        [remoteHost, remoteModel].contains { $0?.isEmpty == false } || isCloudName(name)
    }

    /// Whether an `/api/tags` answer lists `model` as remote. `nil` means that
    /// the answer is not an Ollama model list. For a model the list lacks, see
    /// `isListed(_:inTags:)`.
    public static func isListedAsRemote(_ model: String, inTags data: Data) -> Bool? {
        localModels(among: [model], inTags: data).map(\.isEmpty)
    }

    /// `models` without the ones that an `/api/tags` answer lists as remote, or
    /// `nil` when the answer is not an Ollama model list.
    public static func localModels(among models: [String], inTags data: Data) -> [String]? {
        guard let entries = entries(inTags: data) else { return nil }
        let remote = entries.filter { entry in
            isRemote(
                name: entry.name ?? entry.model ?? "",
                remoteHost: entry.remoteHost,
                remoteModel: entry.remoteModel)
        }
        let remoteNames = Set(remote.flatMap(\.names))
        return models.filter { !remoteNames.contains(canonical($0)) }
    }

    /// Whether an `/api/tags` answer has `model`, under any name Ollama accepts for it.
    public static func isListed(_ model: String, inTags data: Data) -> Bool {
        entries(inTags: data)?.contains { $0.names.contains(canonical(model)) } == true
    }

    /// `qwen3:8b` for `qwen3:8b:local`, or `nil` without that suffix. Ollama reads it
    /// as "only on this Mac" and never lists it.
    public static func withoutLocalSuffix(_ name: String) -> String? {
        let name = normalized(name)
        return name.hasSuffix(":local") ? String(name.dropLast(":local".count)) : nil
    }

    private static func entries(inTags data: Data) -> [Entry]? {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try? decoder.decode(Tags.self, from: data).models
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

        var names: [String] { [name, model].compactMap { $0 }.map(canonical) }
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
