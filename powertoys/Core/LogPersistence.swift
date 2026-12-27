//
//  LogPersistence.swift
//  powertoys
//

import CoreData
import Foundation
import SwiftData

actor LogPersistence {
    private let modelContainer: ModelContainer
    private lazy var modelContext = ModelContext(modelContainer)

    init(modelContainer: ModelContainer) {
        self.modelContainer = modelContainer
    }

    nonisolated static func open(_ container: ModelContainer) async -> LogPersistence {
        LogPersistence(modelContainer: container)
    }

    func persist(_ entries: [LogEntryData]) throws {
        for entry in entries {
            modelContext.insert(LogEntry(
                id: entry.id,
                timestamp: entry.timestamp,
                level: entry.level.rawValue,
                source: entry.source,
                message: entry.message
            ))
        }
        do { try modelContext.save() }
        catch { modelContext.rollback(); throw error }
    }

    func prune(before date: Date) throws {
        try modelContext.delete(model: LogEntry.self, where: #Predicate { $0.timestamp < date })
        try modelContext.save()
        // Every insert and prune adds persistent-history rows that nothing reads; without this the store grows forever.
        do {
            if #available(macOS 15, *) {
                try modelContext.deleteHistory(HistoryDescriptor<DefaultHistoryTransaction>(predicate: #Predicate { $0.timestamp < date }))
            } else {
                try Self.purgeHistory(of: modelContainer, before: date)
            }
        } catch {
            NSLog("Log store history purge failed: %@", error.localizedDescription)
        }
    }

    /// SwiftData on macOS 14 cannot delete history, so this opens the same store with Core Data.
    nonisolated static func purgeHistory(of container: ModelContainer, before date: Date) throws {
        guard let model = NSManagedObjectModel.makeManagedObjectModel(for: [LogEntry.self, TransferRecord.self]) else { return }
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        for store in container.configurations where !store.isStoredInMemoryOnly && store.allowsSave {
            try coordinator.addPersistentStore(type: .sqlite, at: store.url, options: [NSPersistentHistoryTrackingKey: true])
        }
        guard !coordinator.persistentStores.isEmpty else { return }
        let context = NSManagedObjectContext(.privateQueue)
        context.persistentStoreCoordinator = coordinator
        try context.performAndWait { _ = try context.execute(NSPersistentHistoryChangeRequest.deleteHistory(before: date)) }
        try coordinator.persistentStores.forEach(coordinator.remove)
    }

    func load(since date: Date, limit: Int) throws -> [LogEntryData] {
        var descriptor = FetchDescriptor<LogEntry>(
            predicate: #Predicate { $0.timestamp >= date },
            sortBy: [SortDescriptor(\.timestamp, order: .reverse)]
        )
        descriptor.fetchLimit = limit
        let rows = try modelContext.fetch(descriptor)
        return rows.reversed().compactMap { row in
            guard let level = LogLevel(rawValue: row.level) else { return nil }
            return LogEntryData(id: row.id, timestamp: row.timestamp, level: level, source: row.source, message: row.message)
        }
    }
}
