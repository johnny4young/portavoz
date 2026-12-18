import Foundation

// Pinned sha256 data for the opt-in Cohere Transcribe 2.0 FP16 quality engine.
public extension ModelCatalog {
    /// Opt-in high-accuracy batch transcription engine for Refine and Import.
    /// Whisper large-v3-turbo remains `recommended(for: .finalTranscription)`
    /// because Cohere 2.0 FP16 requires 4.3 GB on disk and 16 GB+ RAM.
    ///
    /// Pins only the 17 runtime artifacts loaded by FluidAudio 0.18.7's `f16`
    /// default path (`cohere_encoder_v3` + `cohere_decoder_cache_external_v4`
    /// with the `x * x` fix, alignment head, and tokenizers) instead of the
    /// full ~25 GB repository containing `.mlpackage` sources and legacy exports.
    static let cohereTranscribe2 = ModelDescriptor(
        id: "cohere-transcribe-2.0-coreml",
        tasks: [.finalTranscription],
        displayName: "Cohere Transcribe 2.0 FP16 (CoreML)",
        folderName: "cohere-transcribe-2.0-f16",
        resolveBase: URL(
            string:
                "https://huggingface.co/FluidInference/cohere-transcribe-2.0-coreml/resolve/3f6bb6d6f043ce1b3f642a1e879f3aea01ece01c/f16"
        )!,
        revision: "3f6bb6d6f043ce1b3f642a1e879f3aea01ece01c",
        artifacts: [
            ModelArtifact(
                path: "alignment_tokenizer.json",
                sha256: "f8cc0473d6eddf38289a2084c3a12bbf211911ff95819fe5f3ee43c113bb1587",
                sizeBytes: 1_639_617),
            ModelArtifact(
                path: "cohere_alignment_head.mlmodelc/analytics/coremldata.bin",
                sha256: "3dca19976f6a69fa514335ab7f7d331e4764de30a667963d1951167eca972fab",
                sizeBytes: 243),
            ModelArtifact(
                path: "cohere_alignment_head.mlmodelc/coremldata.bin",
                sha256: "318109c67e3d342972041797efc749e355e759c0638537a92fdd82f5d8572e9d",
                sizeBytes: 738),
            ModelArtifact(
                path: "cohere_alignment_head.mlmodelc/metadata.json",
                sha256: "2329a33037e1c8becdfae15239b66eccc614d0e842d8d6cb77e2f7cab386acbe",
                sizeBytes: 3_489),
            ModelArtifact(
                path: "cohere_alignment_head.mlmodelc/model.mil",
                sha256: "8e8d58c43a7e0bbab28ab546fe5cf4f53386091d395e6c496b44c0595844f839",
                sizeBytes: 55_317),
            ModelArtifact(
                path: "cohere_alignment_head.mlmodelc/weights/weight.bin",
                sha256: "c2b334e9ea35e62542153ff8e3408cf215150f1257641a3cc64979ec2b91617f",
                sizeBytes: 84_969_024),
            ModelArtifact(
                path: "cohere_decoder_cache_external_v4.mlmodelc/analytics/coremldata.bin",
                sha256: "7814dded2fa1a5524e30dd2e87934ec579a8c0b5fb3341d291a5f90503e48330",
                sizeBytes: 243),
            ModelArtifact(
                path: "cohere_decoder_cache_external_v4.mlmodelc/coremldata.bin",
                sha256: "2461fb31228666b2549d11e941bee7ce44c573ea67d35d9edf1d27d129b615ba",
                sizeBytes: 1_623),
            ModelArtifact(
                path: "cohere_decoder_cache_external_v4.mlmodelc/metadata.json",
                sha256: "a198213d7a1073798dc459314c8e88659749b090f3caff2efee2b46baefefc1e",
                sizeBytes: 13_796),
            ModelArtifact(
                path: "cohere_decoder_cache_external_v4.mlmodelc/model.mil",
                sha256: "bd8c92dc04b7ec56b48af6f34590939ac11b424853c1db406d408357d7703394",
                sizeBytes: 375_594),
            ModelArtifact(
                path: "cohere_decoder_cache_external_v4.mlmodelc/weights/weight.bin",
                sha256: "d71006f19f7e9cd97f866df295583a691e7613a2de032f30d108628291e433b0",
                sizeBytes: 302_232_128),
            ModelArtifact(
                path: "cohere_encoder_v3.mlmodelc/analytics/coremldata.bin",
                sha256: "699b1f2afbe09908a18ef8687ef5a1eeb1cee9904fe6cb2a8a703e8e82168c0c",
                sizeBytes: 243),
            ModelArtifact(
                path: "cohere_encoder_v3.mlmodelc/coremldata.bin",
                sha256: "cf06615b0fd4142d70ad106540b98c46118774275a802baa4276d3ee1e16df14",
                sizeBytes: 758),
            ModelArtifact(
                path: "cohere_encoder_v3.mlmodelc/metadata.json",
                sha256: "14acc0ede98484a08d9a41ebae8251a156cf6ed187ab6ce73167db42152c5a53",
                sizeBytes: 3_548),
            ModelArtifact(
                path: "cohere_encoder_v3.mlmodelc/model.mil",
                sha256: "fa911ab22e2bd70f261a1ed79114acce9f7dea8184dcde4b22316ecec6dcd6c1",
                sizeBytes: 2_272_105),
            ModelArtifact(
                path: "cohere_encoder_v3.mlmodelc/weights/weight.bin",
                sha256: "60d281eac35b82692881902d0bdb6cb2eeadd0ccd9d56268f69a350f764fac25",
                sizeBytes: 3_949_896_320),
            ModelArtifact(
                path: "vocab.json",
                sha256: "43439bf10b6818ed8df748a119abd0c8bd8d4d783baf5fa470d3a16903311076",
                sizeBytes: 322_131)
        ],
        minimumRAMGB: 16,
        license: "Apache-2.0")
}
