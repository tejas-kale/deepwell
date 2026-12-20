import Foundation
import DeepwellLibrary

/// Identifiers and defaults for Mac-generated local Fish Audio narrations.
public enum LocalFishNarration {
    public static let modelPrefix = "local/fish-audio"
    public static let defaultModel = "local/fish-audio-drama-3"
    public static let defaultVoice = "narrator"
    public static let defaultWorkerURL = "http://127.0.0.1:8765"

    /// True when `model` identifies a pre-generated local Fish Audio narration in a manifest.
    public static func isLocalModel(_ model: String) -> Bool {
        model.lowercased().hasPrefix(modelPrefix)
    }

    /// Normalises a worker-reported model identifier into a `local/fish-audio...` manifest tag.
    public static func normalizedModelID(from workerModel: String?) -> String {
        guard let raw = workerModel?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return defaultModel
        }
        if isLocalModel(raw) { return raw }
        return defaultModel
    }
}

/// Filenames of the four golden-set artefacts stored inside `<item>.narration/`.
public enum LocalNarrationArtefacts {
    /// Exact plain source text sent to the local worker for annotation.
    public static let sourceText = "source.txt"
    /// Immutable Gemini-annotated text returned by the worker.
    public static let geminiAnnotatedText = "annotated.gemini.txt"
    /// Editable copy of the annotated text for manual review and golden-set curation.
    public static let editableAnnotatedText = "annotated.editable.txt"
    /// JSON metadata capturing annotator model, prompt version, Fish settings snapshot and timestamp.
    public static let metadataJSON = "annotation.metadata.json"

    public static let fileNames: Set<String> = [
        sourceText,
        geminiAnnotatedText,
        editableAnnotatedText,
        metadataJSON,
    ]
}

/// A lossless, Sendable JSON value used to persist arbitrary Fish worker settings snapshots.
public enum JSONValue: Codable, Equatable, Sendable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case object([String: JSONValue])
    case array([JSONValue])
    case null

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let b = try? container.decode(Bool.self) {
            self = .bool(b)
        } else if let n = try? container.decode(Double.self) {
            self = .number(n)
        } else if let s = try? container.decode(String.self) {
            self = .string(s)
        } else if let a = try? container.decode([JSONValue].self) {
            self = .array(a)
        } else if let o = try? container.decode([String: JSONValue].self) {
            self = .object(o)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let s): try container.encode(s)
        case .number(let n): try container.encode(n)
        case .bool(let b): try container.encode(b)
        case .object(let o): try container.encode(o)
        case .array(let a): try container.encode(a)
        case .null: try container.encodeNil()
        }
    }
}

/// Annotation bundle returned by the local Fish worker when a job completes.
public struct LocalWorkerAnnotationPayload: Codable, Equatable, Sendable {
    public var sourceText: String
    public var annotatedText: String
    public var annotatorModel: String
    public var promptVersion: String
    public var fishSettings: [String: JSONValue]
    public var fallbackParagraphs: [Int]

    enum CodingKeys: String, CodingKey {
        case sourceText = "source_text"
        case annotatedText = "annotated_text"
        case annotatorModel = "annotator_model"
        case promptVersion = "prompt_version"
        case fishSettings = "fish_settings"
        case fallbackParagraphs = "fallback_paragraphs"
    }

    public init(
        sourceText: String,
        annotatedText: String,
        annotatorModel: String,
        promptVersion: String,
        fishSettings: [String: JSONValue] = [:],
        fallbackParagraphs: [Int] = []
    ) {
        self.sourceText = sourceText
        self.annotatedText = annotatedText
        self.annotatorModel = annotatorModel
        self.promptVersion = promptVersion
        self.fishSettings = fishSettings
        self.fallbackParagraphs = fallbackParagraphs
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sourceText = try c.decodeIfPresent(String.self, forKey: .sourceText) ?? ""
        annotatedText = try c.decodeIfPresent(String.self, forKey: .annotatedText) ?? ""
        annotatorModel = try c.decodeIfPresent(String.self, forKey: .annotatorModel) ?? ""
        promptVersion = try c.decodeIfPresent(String.self, forKey: .promptVersion) ?? ""
        fishSettings = try c.decodeIfPresent([String: JSONValue].self, forKey: .fishSettings) ?? [:]
        fallbackParagraphs = try c.decodeIfPresent([Int].self, forKey: .fallbackParagraphs) ?? []
    }
}

/// Metadata written to `annotation.metadata.json` alongside the audio and annotation text files.
public struct LocalNarrationMetadata: Codable, Equatable, Sendable {
    public var annotatorModel: String
    public var promptVersion: String
    public var fishModel: String
    public var fishSettings: [String: JSONValue]
    public var createdAt: Date
    public var fallbackParagraphs: [Int]
    public var preservedEditedAnnotations: Bool

    enum CodingKeys: String, CodingKey {
        case annotatorModel = "annotator_model"
        case promptVersion = "prompt_version"
        case fishModel = "fish_model"
        case fishSettings = "fish_settings"
        case createdAt = "created_at"
        case fallbackParagraphs = "fallback_paragraphs"
        case preservedEditedAnnotations = "preserved_edited_annotations"
    }

    public init(
        annotatorModel: String,
        promptVersion: String,
        fishModel: String,
        fishSettings: [String: JSONValue],
        createdAt: Date,
        fallbackParagraphs: [Int] = [],
        preservedEditedAnnotations: Bool = false
    ) {
        self.annotatorModel = annotatorModel
        self.promptVersion = promptVersion
        self.fishModel = fishModel
        self.fishSettings = fishSettings
        self.createdAt = createdAt
        self.fallbackParagraphs = fallbackParagraphs
        self.preservedEditedAnnotations = preservedEditedAnnotations
    }
}

/// Persists completed local Fish Audio outputs and golden-set artefacts atomically into `<item>.narration/`.
public enum LocalNarrationStore {
    /// Writes compressed audio, `manifest.json`, and all four golden-set files into `folder`.
    /// If `annotated.editable.txt` already contains human edits (differs from the previous `annotated.gemini.txt`),
    /// those edits are preserved untouched while `annotated.gemini.txt` is updated with the fresh Gemini output.
    public static func writeCompleted(
        script: NarrationScript,
        audioData: Data,
        fileExtension: String,
        duration: TimeInterval,
        estimatedDuration: Bool,
        model: String = LocalFishNarration.defaultModel,
        voice: String = LocalFishNarration.defaultVoice,
        annotation: LocalWorkerAnnotationPayload,
        to folder: URL,
        createdAt: Date = Date(),
        fileManager fm: FileManager = .default
    ) throws {
        guard let chunk = script.chunks.first else { return }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)

        let cleanExt = fileExtension.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
        let ext = cleanExt.isEmpty ? "m4a" : cleanExt
        let audioFileName = "\(chunk.key.prefix(20)).\(ext)"
        let audioURL = folder.appendingPathComponent(audioFileName)
        try audioData.write(to: audioURL, options: .atomic)

        // Preserve manually edited annotations if the user already modified annotated.editable.txt.
        let geminiURL = folder.appendingPathComponent(LocalNarrationArtefacts.geminiAnnotatedText)
        let editableURL = folder.appendingPathComponent(LocalNarrationArtefacts.editableAnnotatedText)
        let previousGemini = try? String(contentsOf: geminiURL, encoding: .utf8)
        let existingEditable = try? String(contentsOf: editableURL, encoding: .utf8)
        let hasHumanEdits: Bool = {
            guard let existingEditable else { return false }
            guard let previousGemini else { return !existingEditable.isEmpty }
            return existingEditable != previousGemini
        }()

        let sourceText = annotation.sourceText.isEmpty ? script.plainText : annotation.sourceText
        try Data(sourceText.utf8).write(to: folder.appendingPathComponent(LocalNarrationArtefacts.sourceText), options: .atomic)
        try Data(annotation.annotatedText.utf8).write(to: geminiURL, options: .atomic)
        if !hasHumanEdits {
            try Data(annotation.annotatedText.utf8).write(to: editableURL, options: .atomic)
        }

        let metadata = LocalNarrationMetadata(
            annotatorModel: annotation.annotatorModel,
            promptVersion: annotation.promptVersion,
            fishModel: model,
            fishSettings: annotation.fishSettings,
            createdAt: createdAt,
            fallbackParagraphs: annotation.fallbackParagraphs,
            preservedEditedAnnotations: hasHumanEdits
        )
        let metaData = try JSONEncoder.narration.encode(metadata)
        try metaData.write(to: folder.appendingPathComponent(LocalNarrationArtefacts.metadataJSON), options: .atomic)

        // Write manifest via CoordinatedFile so iCloud sync stays consistent with other devices.
        let words = Array(script.words[chunk.words])
        let starts = WordAligner.proportional(words, duration: duration)
        let chunkRec = NarrationManifest.Chunk(
            file: audioFileName,
            duration: duration,
            starts: starts,
            aligned: false,
            estimated: estimatedDuration ? true : nil
        )
        let manifestURL = folder.appendingPathComponent(NarrationSession.manifestName)
        let newManifest = NarrationManifest(
            model: model,
            voice: voice,
            chunks: [chunk.key: chunkRec],
            position: nil,
            updatedAt: createdAt
        )
        try CoordinatedFile.updateData(manifestURL) { data in
            var merged = newManifest
            if let data,
               let disk = try? JSONDecoder.narration.decode(NarrationManifest.self, from: data),
               let pos = disk.position, pos.word < script.words.count {
                merged.position = pos
            }
            return try JSONEncoder.narration.encode(merged)
        }
    }
}
