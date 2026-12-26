import Foundation
import DeepwellModel
import DeepwellLibrary

struct QuotePassage: Codable, Equatable, Sendable {
    let text: String
    let quote_id: Int?
    let section: Int

    static func article(_ body: String, title: String) -> [QuotePassage] {
        var section = 0
        var run = 0
        var quoting = false
        return ArticleBlocks.blocks(for: body, title: title).compactMap { block in
            if case .heading = block { section += 1 }
            if case .quote = block {
                if !quoting { run += 1 }
                quoting = true
            } else {
                quoting = false
            }
            guard let text = block.inlineMarkdown else { return nil }
            return QuotePassage(text: text, quote_id: quoting ? run : nil, section: section)
        }
    }

    static func fingerprint(_ passages: [QuotePassage]) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return NarrationScript.digest(String(decoding: try encoder.encode(passages), as: UTF8.self))
    }
}

struct QuoteSpeakers: Codable, Sendable {
    struct Speaker: Codable, Sendable {
        enum Gender: String, Codable { case female, male, unknown }
        let name: String
        let gender: Gender

        var voice: String? {
            guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  name.lowercased() != "unknown" else { return nil }
            switch gender {
            case .female: return "helen_taylor"
            case .male: return "phil_benson"
            case .unknown: return nil
            }
        }
    }

    let fingerprint: String
    let speakers: [String: Speaker]

    static func url(_ folder: URL) -> URL { folder.appendingPathComponent("quote-speakers.json") }

    static func load(_ folder: URL, fingerprint: String) -> Self? {
        guard let data = try? CoordinatedFile.read(url(folder)),
              let saved = try? JSONDecoder().decode(Self.self, from: data),
              saved.fingerprint == fingerprint else { return nil }
        return saved
    }

    func save(_ folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(self)
        try CoordinatedFile.updateData(Self.url(folder)) { _ in data }
    }

    var summary: String {
        let quotes = speakers.keys.compactMap(Int.init).sorted().compactMap { number -> String? in
            guard let speaker = speakers[String(number)] else { return nil }
            return "Quote \(number): \(speaker.name) (\(speaker.voice ?? "narrator"))"
        }
        return quotes.isEmpty ? "No speakers identified." : quotes.joined(separator: ", ")
    }

    func applying(to script: NarrationScript, model: String) -> NarrationScript {
        var result = script
        for (index, chunk) in script.chunks.enumerated() where chunk.isQuote {
            guard let run = script.words[chunk.words.lowerBound].runID,
                  let voice = speakers[String(run)]?.voice else { continue }
            result.chunks[index].voiceOverride = voice
            result.chunks[index].key = NarrationScript.digest(model, voice, chunk.text)
        }
        return result
    }
}
