//
//  CloudUploadHistoryStore.swift
//  Rockshot
//
//  SQLite persistence for cloud upload history records via GRDB
//

import Combine
import Foundation
import GRDB
import os.log

private let logger = Logger(subsystem: "Rockshot", category: "CloudUploadHistoryStore")

/// Manages persistent storage of cloud upload records using SQLite via GRDB
@MainActor
final class CloudUploadHistoryStore: ObservableObject {

  static let shared = CloudUploadHistoryStore()

  @Published private(set) var records: [CloudUploadRecord] = []

  private var dbPool: DatabasePool?
  private var cancellable: AnyDatabaseCancellable?

  private init() {
    do {
      dbPool = try DatabaseManager.shared().dbPool
    } catch {
      dbPool = nil
      logger.error("Cloud upload history disabled; database unavailable: \(error.localizedDescription)")
    }
    startObservation()
  }

  // MARK: - Reactive Observation

  /// Observe all records ordered by uploadedAt desc.
  /// Updates `records` automatically whenever the database changes.
  private func startObservation() {
    guard cancellable == nil else { return }
    guard let dbPool = resolveDatabasePool(for: "start observation") else { return }

    let observation = ValueObservation.tracking { db in
      try CloudUploadRecord
        .order(Column("uploadedAt").desc)
        .fetchAll(db)
    }
    cancellable = observation.start(
      in: dbPool,
      scheduling: .immediate,
      onError: { error in
        logger.error("Database observation error: \(error.localizedDescription)")
      },
      onChange: { [weak self] newRecords in
        Task { @MainActor in
          self?.records = newRecords
        }
      }
    )
  }

  // MARK: - Public API

  /// Return obsolete thumbnail IDs only after the new record has been committed.
  @discardableResult
  func add(_ record: CloudUploadRecord) -> [UUID] {
    guard let dbPool = requireDatabase(for: "add upload record") else { return [] }

    do {
      let replaced = try dbPool.write { db in
        try Self.insert(record, in: db)
      }
      logger.info("Upload record added: \(record.fileName)")
      return replaced
    } catch {
      logger.error("Failed to add upload record: \(error.localizedDescription)")
      return []
    }
  }

  static func insert(_ record: CloudUploadRecord, in db: Database) throws -> [UUID] {
    // A managed object has one history row, whether its key came from a template or an
    // explicit overwrite. Keep independent delete links for imgbb and custom uploaders.
    var replaced: [UUID] = []
    if record.providerType.supportsRemoteDelete {
      replaced = try removeMatching(key: record.key, providerType: record.providerType, publicURL: record.publicURL, in: db)
    }
    try record.insert(db)
    return replaced
  }

  /// Remove a record by ID
  func remove(id: UUID) {
    guard let dbPool = requireDatabase(for: "remove upload record") else { return }

    do {
      try dbPool.write { db in
        _ = try CloudUploadRecord.deleteOne(db, id: id)
      }
    } catch {
      logger.error("Failed to remove upload record: \(error.localizedDescription)")
    }
  }

  /// A relative key alone can refer to different objects on different hosts.
  static func removeMatching(key: String, providerType: CloudProviderType, publicURL: URL, in db: Database) throws -> [UUID] {
    let matches = try CloudUploadRecord.filter(Column("key") == key).fetchAll(db)
    var removed: [UUID] = []
    for old in matches where old.providerType == providerType && old.publicURL == publicURL {
      _ = try CloudUploadRecord.deleteOne(db, id: old.id)
      removed.append(old.id)
    }
    return removed
  }

  func removeMatching(key: String, providerType: CloudProviderType, publicURL: URL) -> [UUID] {
    guard let dbPool = requireDatabase(for: "remove replaced upload") else { return [] }

    do {
      return try dbPool.write { db in
        try Self.removeMatching(key: key, providerType: providerType, publicURL: publicURL, in: db)
      }
    } catch {
      logger.error("Failed to remove replaced upload: \(error.localizedDescription)")
      return []
    }
  }

  /// Remove all records
  func removeAll() {
    guard let dbPool = requireDatabase(for: "remove all upload records") else { return }

    do {
      try dbPool.write { db in
        _ = try CloudUploadRecord.deleteAll(db)
      }
    } catch {
      logger.error("Failed to remove all records: \(error.localizedDescription)")
    }
  }

  /// Most recent N records
  func recentRecords(limit: Int = 5) -> [CloudUploadRecord] {
    Array(records.prefix(limit))
  }

  private func requireDatabase(for operation: String) -> DatabasePool? {
    guard let dbPool = resolveDatabasePool(for: operation) else { return nil }
    startObservation()
    return dbPool
  }

  private func resolveDatabasePool(for operation: String) -> DatabasePool? {
    if let dbPool {
      return dbPool
    }

    do {
      let manager = try DatabaseManager.shared()
      dbPool = manager.dbPool
      return manager.dbPool
    } catch {
      logger.error("Skipped \(operation); database unavailable: \(error.localizedDescription)")
      return nil
    }
  }
}
