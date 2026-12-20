import Foundation
import DeepwellModel
import DeepwellLibrary
import DeepwellIndex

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

    /// True when an item type supports local Fish Audio generation (articles, magazine articles, and books).
    public static func isNarratable(_ type: ItemType) -> Bool {
        type == .article || type == .magazineArticle || type == .book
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
        annotatedText = try c.decode(String.self, forKey: .annotatedText)
        annotatorModel = try c.decode(String.self, forKey: .annotatorModel)
        promptVersion = try c.decode(String.self, forKey: .promptVersion)
        fishSettings = try c.decodeIfPresent([String: JSONValue].self, forKey: .fishSettings) ?? [:]
        fallbackParagraphs = try c.decodeIfPresent([Int].self, forKey: .fallbackParagraphs) ?? []
    }

    /// Validates that required golden-set fields are non-empty.
    public func validate() throws {
        if annotatedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw LocalWorkerError.badResponse("missing annotated_text in worker response")
        }
        if annotatorModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw LocalWorkerError.badResponse("missing annotator_model in worker response")
        }
        if promptVersion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw LocalWorkerError.badResponse("missing prompt_version in worker response")
        }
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
    /// Validates and stages all outputs before committing them into `folder`.
    /// If `annotated.editable.txt` (or its iCloud placeholder) already exists and cannot be verified to equal the
    /// previous `annotated.gemini.txt`, it is preserved untouched while `annotated.gemini.txt` is updated.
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
        guard let chunk = script.chunks.first else {
            throw LocalWorkerError.badResponse("empty narration script")
        }
        guard !audioData.isEmpty, duration > 0 else {
            throw LocalWorkerError.badResponse("audio is empty or has invalid duration")
        }
        try annotation.validate()

        let cleanExt = fileExtension.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
        let ext = (cleanExt == "mp3" || cleanExt == "m4a") ? cleanExt : "m4a"
        let audioFileName = "\(chunk.key.prefix(20)).\(ext)"

        // Inspect existing editable file before mutating anything in `folder`.
        let geminiURL = folder.appendingPathComponent(LocalNarrationArtefacts.geminiAnnotatedText)
        let editableURL = folder.appendingPathComponent(LocalNarrationArtefacts.editableAnnotatedText)
        let editablePlaceholderURL = ICloudPlaceholder.placeholderURL(forReal: editableURL)
        let editableExistsOnDisk = fm.fileExists(atPath: editableURL.path) || fm.fileExists(atPath: editablePlaceholderURL.path)

        let hasHumanEdits: Bool
        if editableExistsOnDisk {
            // Preserve the editable file whenever its contents cannot be verified identical to previous Gemini output.
            if let existingEditable = try? String(contentsOf: editableURL, encoding: .utf8),
               let previousGemini = try? String(contentsOf: geminiURL, encoding: .utf8),
               existingEditable == previousGemini {
                hasHumanEdits = false
            } else {
                hasHumanEdits = true
            }
        } else {
            hasHumanEdits = false
        }

        let sourceText = annotation.sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? script.plainText
            : annotation.sourceText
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

        let words = Array(script.words[chunk.words])
        let starts = WordAligner.proportional(words, duration: duration)
        let chunkRec = NarrationManifest.Chunk(
            file: audioFileName,
            duration: duration,
            starts: starts,
            aligned: false,
            estimated: estimatedDuration ? true : nil
        )
        let newManifest = NarrationManifest(
            model: model,
            voice: voice,
            chunks: [chunk.key: chunkRec],
            position: nil,
            updatedAt: createdAt
        )
        // Validate manifest encoding before mutating the folder.
        _ = try JSONEncoder.narration.encode(newManifest)

        try fm.createDirectory(at: folder, withIntermediateDirectories: true)

        // Stage the new audio file first so a write failure never leaves new audio paired with old metadata/manifest.
        let stagingAudioURL = folder.appendingPathComponent(".staging-\(UUID().uuidString).\(ext)")
        defer { try? fm.removeItem(at: stagingAudioURL) }
        try audioData.write(to: stagingAudioURL, options: .atomic)

        try Data(sourceText.utf8).write(to: folder.appendingPathComponent(LocalNarrationArtefacts.sourceText), options: .atomic)
        try Data(annotation.annotatedText.utf8).write(to: geminiURL, options: .atomic)
        if !hasHumanEdits {
            try Data(annotation.annotatedText.utf8).write(to: editableURL, options: .atomic)
        }
        try metaData.write(to: folder.appendingPathComponent(LocalNarrationArtefacts.metadataJSON), options: .atomic)

        // Atomically replace the final audio file and commit manifest.json last.
        let audioURL = folder.appendingPathComponent(audioFileName)
        if fm.fileExists(atPath: audioURL.path) {
            _ = try fm.replaceItemAt(audioURL, withItemAt: stagingAudioURL)
        } else {
            try fm.moveItem(at: stagingAudioURL, to: audioURL)
        }

        let manifestURL = folder.appendingPathComponent(NarrationSession.manifestName)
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
