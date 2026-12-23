import Foundation

/// How safely an embedded MLX profile fits a Mac's unified memory.
public enum MLXMemoryFit: Equatable, Sendable {
    /// Comfortable memory headroom (<= 45% of physical RAM).
    case normal
    /// High memory usage (45%..55% of physical RAM); selectable with warning, post-capture only.
    case selectableWithWarning
    /// Exceeds safe unified memory budget (> 55% of physical RAM); blocks new downloads.
    case blocked
}

/// One user-selectable embedded MLX summary profile, ordered from compact
/// (8 GB+) to large MoE (64 GB+). All profiles share the exact same
/// `MLXSummaryProvider` prompt, sampling, and JSON contract.
public struct MLXSummaryProfile: Identifiable, Equatable, Sendable {
    public let descriptor: ModelDescriptor
    public let accessibilitySuffix: String
    /// Short English title key localized via `L10n.text`.
    public let titleKey: String
    /// Exact model family & size tag shown beside the tier name.
    public let modelLabel: String

    public var id: String { descriptor.id }
    public var minimumRAMGB: Int { descriptor.minimumRAMGB }
    public var totalSizeBytes: Int { descriptor.totalSizeBytes }

    /// Weights above 45% of unified memory carry a high-RAM warning; weights
    /// above 55% block new downloads so macOS, Metal, and video calls retain headroom.
    public static let maximumNormalShareOfMemory = 0.45
    public static let maximumSelectableShareOfMemory = 0.55

    public func memoryFit(physicalMemoryBytes: UInt64) -> MLXMemoryFit {
        guard physicalMemoryBytes > 0 else { return .normal }
        let share = Double(totalSizeBytes) / Double(physicalMemoryBytes)
        if share <= Self.maximumNormalShareOfMemory { return .normal }
        if share <= Self.maximumSelectableShareOfMemory { return .selectableWithWarning }
        return .blocked
    }

    public func fitsMemory(physicalMemoryBytes: UInt64) -> Bool {
        memoryFit(physicalMemoryBytes: physicalMemoryBytes) != .blocked
    }

    public init(
        descriptor: ModelDescriptor,
        accessibilitySuffix: String,
        titleKey: String,
        modelLabel: String
    ) {
        self.descriptor = descriptor
        self.accessibilitySuffix = accessibilitySuffix
        self.titleKey = titleKey
        self.modelLabel = modelLabel
    }

    public static func == (lhs: MLXSummaryProfile, rhs: MLXSummaryProfile) -> Bool {
        lhs.id == rhs.id && lhs.accessibilitySuffix == rhs.accessibilitySuffix
    }
}

// swiftlint:disable line_length
extension ModelCatalog {
    // A new architecture's precompiled Metal kernels belong in REQUIRED_KERNELS
    // (scripts/build-mlx-metallib.sh), which fails a release that lacks them.
    /// Four user-selectable embedded MLX summary profiles covering 8 GB to 64+ GB Macs.
    public static let mlxSummaryProfiles: [MLXSummaryProfile] = [
        MLXSummaryProfile(
            descriptor: mlxQwen35,
            accessibilitySuffix: "compact",
            titleKey: "Compact (8 GB+)",
            modelLabel: "Qwen3.5 4B"),
        MLXSummaryProfile(
            descriptor: mlxQwen35NineB,
            accessibilitySuffix: "balanced",
            titleKey: "Balanced (16 GB+)",
            modelLabel: "Qwen3.5 9B"),
        MLXSummaryProfile(
            descriptor: mlxGemma4TwentySixB,
            accessibilitySuffix: "pro-24",
            titleKey: "Large (48 GB+)",
            modelLabel: "Gemma 4 26B MoE"),
        MLXSummaryProfile(
            descriptor: mlxQwen35ThirtyFiveB,
            accessibilitySuffix: "pro-max",
            titleKey: "Maximum (64 GB+)",
            modelLabel: "Qwen3.5 35B MoE")
    ]

    /// Retired embedded MLX checkpoints that may still occupy disk space from
    /// earlier releases and can be safely removed from Settings.
    public static let retiredMLXSummaryModels: [ModelDescriptor] = [
        mlxQwen3
    ]

    /// Resolves a stored profile ID; unknown or retired IDs resolve to nil so
    /// callers render their own effective fallback instead of a fixed tier.
    public static func mlxSummaryProfile(id: String?) -> MLXSummaryProfile? {
        guard let id, !id.isEmpty else { return nil }
        return mlxSummaryProfiles.first(where: { $0.id == id })
    }

    /// Best-fit embedded MLX profile for a Mac's unified memory capacity.
    public static func recommendedMLXSummaryProfile(physicalMemoryGB: Int) -> MLXSummaryProfile {
        mlxSummaryProfiles.last(where: { physicalMemoryGB >= $0.minimumRAMGB })
            ?? mlxSummaryProfiles[0]
    }

    /// mlx-community/Qwen3.5-9B-MLX-4bit — Apache-2.0. Balanced 16 GB+ profile.
    public static let mlxQwen35NineB = ModelDescriptor(
        id: "qwen3.5-9b-mlx-4bit",
        tasks: [.summarization],
        displayName: "Qwen3.5 9B integrado (MLX)",
        folderName: "qwen3.5-9b-mlx-4bit",
        resolveBase: URL(
            string:
                "https://huggingface.co/mlx-community/Qwen3.5-9B-MLX-4bit/resolve/938d8919941c6e7efd3c7150eff7fe9d12afa631"
        )!,
        revision: "938d8919941c6e7efd3c7150eff7fe9d12afa631",
        artifacts: [
            ModelArtifact(path: "chat_template.jinja", sha256: "a4aee8afcf2e0711942cf848899be66016f8d14a889ff9ede07bca099c28f715", sizeBytes: 7756),
            ModelArtifact(path: "config.json", sha256: "a96942cb6a8a1d3f1d17514d81a1925d04362a6a3233b389d13012211baaa9f8", sizeBytes: 3331),
            ModelArtifact(path: "model-00001-of-00002.safetensors", sha256: "a68b87558c6ef43f74c2bd63ce7e9092ceddc3101f3def0030774bae5f42aadd", sizeBytes: 5349771222),
            ModelArtifact(path: "model-00002-of-00002.safetensors", sha256: "b0a770bf8469c7f3f18756a0e0283f1c1174344a83e059a4e483f6af4907352d", sizeBytes: 600449850),
            ModelArtifact(path: "model.safetensors.index.json", sha256: "dd023913fb87cfdae27fb11dcf695117c925833796ccac3c64117d6652d8ff1e", sizeBytes: 123592),
            ModelArtifact(path: "preprocessor_config.json", sha256: "27225450ac9c6529872ee1924fcb0962ff5634834f817040f444118116f4e516", sizeBytes: 390),
            ModelArtifact(path: "processor_config.json", sha256: "14932921ca485d458a04dafd8069fbb0a4505622a48208d19ed247115801385b", sizeBytes: 1300),
            ModelArtifact(path: "tokenizer.json", sha256: "87a7830d63fcf43bf241c3c5242e96e62dd3fdc29224ca26fed8ea333db72de4", sizeBytes: 19989343),
            ModelArtifact(path: "tokenizer_config.json", sha256: "e98f1901ac6f0adff67b1d540bfa0c36ac1a0cf59eb72ed78146ef89aafa1182", sizeBytes: 1139),
            ModelArtifact(path: "video_preprocessor_config.json", sha256: "7768af27c1fafa9cc9011c1dc20067e03f8915e03b63504550e11d5066986d13", sizeBytes: 385),
            ModelArtifact(path: "vocab.json", sha256: "ce99b4cb2983d118806ce0a8b777a35b093e2000a503ebde25853284c9dfa003", sizeBytes: 6722759)
        ],
        minimumRAMGB: 16,
        license: "Apache-2.0")

    /// mlx-community/gemma-4-26b-a4b-it-4bit — Apache-2.0 (base google/gemma-4-26B-A4B-it).
    /// Sparse MoE (4B active) for 48 GB+ Macs.
    public static let mlxGemma4TwentySixB = ModelDescriptor(
        id: "gemma-4-26b-a4b-it-4bit",
        tasks: [.summarization],
        displayName: "Gemma 4 26B MoE integrado (MLX)",
        folderName: "gemma-4-26b-a4b-it-4bit",
        resolveBase: URL(
            string:
                "https://huggingface.co/mlx-community/gemma-4-26b-a4b-it-4bit/resolve/0d77464eeb233a2da68ebf9d7dc4edaac7db956d"
        )!,
        revision: "0d77464eeb233a2da68ebf9d7dc4edaac7db956d",
        artifacts: [
            ModelArtifact(path: "chat_template.jinja", sha256: "36e3a42e5cf14cd0020e72d92e1fdd9970f59b82170e421f0cbe1bb42bead3f0", sizeBytes: 17466),
            ModelArtifact(path: "config.json", sha256: "419e13a27ec359654c1ce7dd06d1a87149fd07d0c8af9f770494185e62e1b2ba", sizeBytes: 12180),
            ModelArtifact(path: "generation_config.json", sha256: "d4226bbe3117d2d253ba4609720ba82c6c4ce4627a9a6ae05387c78983ac03de", sizeBytes: 208),
            ModelArtifact(path: "model-00001-of-00003.safetensors", sha256: "683f420ee09550b8027bf0335c4202e196b37eb520b60a4bcbe8690b9e388c07", sizeBytes: 5320218487),
            ModelArtifact(path: "model-00002-of-00003.safetensors", sha256: "feab2873c2976fb7ed666f8462549564a29409364388e0c8f6b015729d165e15", sizeBytes: 5363328422),
            ModelArtifact(path: "model-00003-of-00003.safetensors", sha256: "bc607486deb1de5bc7e459932fda5c776a4f816b368feaa661bab8cfbb47e567", sizeBytes: 4657658867),
            ModelArtifact(path: "model.safetensors.index.json", sha256: "bf198c9f5ea6462addca1966e5dd669c407537a876e82cf06db9084c5c850b13", sizeBytes: 176940),
            ModelArtifact(path: "processor_config.json", sha256: "de3e580aebdc98272d4c4547daffe6525fcbae18a83a0e0bcf0d7444d4ee6f37", sizeBytes: 1316),
            ModelArtifact(path: "tokenizer.json", sha256: "cc8d3a0ce36466ccc1278bf987df5f71db1719b9ca6b4118264f45cb627bfe0f", sizeBytes: 32169626),
            ModelArtifact(path: "tokenizer_config.json", sha256: "080d9e1aff284e2f6043889cd05367966f7c7b80e025fbc0b06745e218158656", sizeBytes: 2740)
        ],
        minimumRAMGB: 48,
        license: "Apache-2.0")

    /// mlx-community/Qwen3.5-35B-A3B-4bit — Apache-2.0.
    /// Sparse MoE (3B active) with Gated DeltaNet for 64 GB+ Macs.
    public static let mlxQwen35ThirtyFiveB = ModelDescriptor(
        id: "qwen3.5-35b-a3b-4bit",
        tasks: [.summarization],
        displayName: "Qwen3.5 35B MoE integrado (MLX)",
        folderName: "qwen3.5-35b-a3b-4bit",
        resolveBase: URL(
            string:
                "https://huggingface.co/mlx-community/Qwen3.5-35B-A3B-4bit/resolve/1e20fd8d42056f870933bf98ca6211024744f7ec"
        )!,
        revision: "1e20fd8d42056f870933bf98ca6211024744f7ec",
        artifacts: [
            ModelArtifact(path: "chat_template.jinja", sha256: "a4aee8afcf2e0711942cf848899be66016f8d14a889ff9ede07bca099c28f715", sizeBytes: 7756),
            ModelArtifact(path: "config.json", sha256: "c0cf317cba802cfb1d2984d4b4afc98ceb3d86450ed757e028383bfb03643964", sizeBytes: 3809),
            ModelArtifact(path: "generation_config.json", sha256: "4f25002776b741773666203dcea8f54619f177ace3ae483d311102092a4658e0", sizeBytes: 244),
            ModelArtifact(path: "model-00001-of-00004.safetensors", sha256: "0952c2fd5ec5f6163a045003eb0e60465290ac0ebedbe2cecde35dd95abed345", sizeBytes: 5285828971),
            ModelArtifact(path: "model-00002-of-00004.safetensors", sha256: "ddf163fcbaa7fc1ff2e93ee2e3306b1c31c4fe3c7dd46990cd2737d0cc30197f", sizeBytes: 5366101807),
            ModelArtifact(path: "model-00003-of-00004.safetensors", sha256: "5e7d8deca9240eec828c9a451fbd8a95389a7cc18494f400c330d0717c41f6e1", sizeBytes: 5364643286),
            ModelArtifact(path: "model-00004-of-00004.safetensors", sha256: "b540bac1ef081d7011e32428e0c2da77f00699db2f4f1508da73ee3b8de40551", sizeBytes: 4375105375),
            ModelArtifact(path: "model.safetensors.index.json", sha256: "56f02123353b7fe444b287a46a779a836cb939860502908da4a79e3b43931cdb", sizeBytes: 215755),
            ModelArtifact(path: "preprocessor_config.json", sha256: "27225450ac9c6529872ee1924fcb0962ff5634834f817040f444118116f4e516", sizeBytes: 390),
            ModelArtifact(path: "processor_config.json", sha256: "14932921ca485d458a04dafd8069fbb0a4505622a48208d19ed247115801385b", sizeBytes: 1300),
            ModelArtifact(path: "tokenizer.json", sha256: "87a7830d63fcf43bf241c3c5242e96e62dd3fdc29224ca26fed8ea333db72de4", sizeBytes: 19989343),
            ModelArtifact(path: "tokenizer_config.json", sha256: "e98f1901ac6f0adff67b1d540bfa0c36ac1a0cf59eb72ed78146ef89aafa1182", sizeBytes: 1139),
            ModelArtifact(path: "video_preprocessor_config.json", sha256: "7768af27c1fafa9cc9011c1dc20067e03f8915e03b63504550e11d5066986d13", sizeBytes: 385),
            ModelArtifact(path: "vocab.json", sha256: "ce99b4cb2983d118806ce0a8b777a35b093e2000a503ebde25853284c9dfa003", sizeBytes: 6722759)
        ],
        minimumRAMGB: 64,
        license: "Apache-2.0")
}
// swiftlint:enable line_length
