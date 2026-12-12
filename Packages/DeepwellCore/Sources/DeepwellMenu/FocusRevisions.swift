import CryptoKit
import DeepwellIndex
import Foundation
import DeepwellLibrary

/// Each save owns a file, so iCloud can deliver concurrent saves without either device overwriting the other.
struct FocusRevision: Codable, Equatable, Sendable {
    let id: UUID
    /// The device that saved the queue contents. A resolution keeps that origin.
    let device: UUID
    let queue: WeekQueue
    /// The version whose history this save continues. A resolution also consumes the other displayed versions.
    let parent: UUID?
    var rejected: [UUID] = []

    /// Devices making the same choice independently produce the same revision.
    static func resolution(keeping chosen: FocusRevision, rejecting rejected: Set<UUID>) -> Self {
        let rejected = rejected.sorted { $0.uuidString < $1.uuidString }
        let inputs = [chosen.id.uuidString] + rejected.map(\.uuidString)
        let bytes = Array(SHA256.hash(data: Data(inputs.joined().utf8)).prefix(16))
        let id = UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                             bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
        return Self(id: id, device: chosen.device, queue: chosen.queue, parent: chosen.id, rejected: rejected)
    }
}

struct FocusRevisions {
    let shared: URL
    let local: URL?
    let device: UUID
    private static let prefix = "focus-revision-"
    private static let pendingMarker = ".revisions-pending"

    private struct Listing {
        var revisions: [UUID: FocusRevision] = [:]
        var present = Set<UUID>()
    }

    func read(synchronize: Bool) -> (revisions: [UUID: FocusRevision], waiting: Bool) {
        let cached = local.map { readDirectory($0, cloud: false).revisions } ?? [:]
        guard synchronize || local == nil else {
            let pending = local.map { FileManager.default.fileExists(atPath: $0.appendingPathComponent(Self.pendingMarker).path) } ?? false
            return (cached, pending)
        }
        let synced = readDirectory(shared, cloud: local != nil, known: cached)
        if let local {
            for revision in synced.revisions.values where cached[revision.id] == nil { try? write(revision, to: local) }
            // An evicted shared file still exists. Do not write a second copy while it is downloading.
            for revision in cached.values where !synced.present.contains(revision.id) { try? write(revision, to: shared) }
        }
        let available = synced.revisions.merging(cached) { shared, _ in shared }
        let waiting = !synced.present.isSubset(of: Set(available.keys))
        if let local {
            let marker = local.appendingPathComponent(Self.pendingMarker)
            if waiting {
                try? FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
                try? Data().write(to: marker, options: .atomic)
            } else {
                try? FileManager.default.removeItem(at: marker)
            }
        }
        return (available, waiting)
    }

    func append(_ revision: FocusRevision) throws {
        try write(revision, to: local ?? shared)
    }

    private func readDirectory(_ directory: URL, cloud: Bool, known: [UUID: FocusRevision] = [:]) -> Listing {
        let urls = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        var listing = Listing()
        for file in urls {
            let placeholder = ICloudPlaceholder.realURL(forPlaceholder: file)
            let url = placeholder ?? file
            let name = url.deletingPathExtension().lastPathComponent
            guard url.pathExtension == "json", name.hasPrefix(Self.prefix),
                  let id = UUID(uuidString: String(name.dropFirst(Self.prefix.count))) else { continue }
            listing.present.insert(id)
            if let cached = known[id] {
                listing.revisions[id] = cached
                continue
            }
            if placeholder != nil || (cloud && !ICloudPlaceholder.isDownloaded(url)) {
                if cloud { try? FileManager.default.startDownloadingUbiquitousItem(at: url) }
                continue
            }
            let data = try? (cloud ? CoordinatedFile.read(url) : Data(contentsOf: url))
            guard let data, let revision = try? JSONDecoder().decode(FocusRevision.self, from: data),
                  revision.id == id else { continue }
            listing.revisions[id] = revision
        }
        return listing
    }

    private func write(_ revision: FocusRevision, to directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(filename(revision.id))
        try CoordinatedFile.updateData(url) { existing in
            if let existing {
                guard try JSONDecoder().decode(FocusRevision.self, from: existing) == revision else {
                    throw CocoaError(.fileWriteFileExists)
                }
                return nil
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            return try encoder.encode(revision)
        }
    }

    private func filename(_ id: UUID) -> String { Self.prefix + id.uuidString + ".json" }

    func heads(_ revisions: [UUID: FocusRevision]) -> (heads: [FocusRevision], hasMissingParents: Bool) {
        // A child or a resolution may arrive before its parents. Keep the current heads until the
        // dependencies arrive, including the rejected parents of a resolution.
        var connected = Set<UUID>()
        var consumed = Set<UUID>()
        var remaining = Array(revisions.values)
        while !remaining.isEmpty {
            let count = remaining.count
            remaining.removeAll { revision in
                var parents = Set(revision.rejected)
                if let parent = revision.parent { parents.insert(parent) }
                guard parents.isSubset(of: connected) else { return false }
                connected.insert(revision.id)
                consumed.formUnion(parents)
                return true
            }
            if remaining.count == count { break }
        }
        let heads = connected.subtracting(consumed).compactMap { revisions[$0] }.sorted {
            if ($0.device == device) != ($1.device == device) { return $0.device == device }
            return $0.id.uuidString < $1.id.uuidString
        }
        return (heads, connected.count != revisions.count)
    }

    static func history(from head: FocusRevision?, revisions: [UUID: FocusRevision], legacy: [PickRecord]) -> [PickRecord] {
        var lineage: [WeekQueue] = []
        var revision = head
        while let current = revision {
            if current.rejected.isEmpty { lineage.append(current.queue) }
            revision = current.parent.flatMap { revisions[$0] }
        }
        var records = legacy
        for queue in lineage.reversed() {
            let record = PickRecord(weekStart: queue.weekStart, topic: queue.topic, manualID: queue.manualID)
            if let id = queue.manualID {
                if let index = records.firstIndex(where: { $0.manualID == id }) {
                    records[index] = record
                } else {
                    records.append(record)
                }
            } else {
                records.removeAll { $0.manualID == nil && $0.weekStart == queue.weekStart }
                records.append(record)
            }
        }
        return records
    }
}
