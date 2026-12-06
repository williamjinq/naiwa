import EventKit
import Foundation
import HealthKit

/// On-device data the cloud agent can't reach by itself: iPhone Calendar (every account synced to the
/// phone), Reminders and Apple Health daily totals. The app reads them locally and uploads a snapshot,
/// so cloud routines can use them while the app is closed (as fresh as the last sync).
@MainActor
final class DeviceDataSync {
    static let shared = DeviceDataSync()

    enum Source: String, CaseIterable {
        case calendar, reminders, health
    }

    private let eventStore = EKEventStore()
    private let healthStore = HKHealthStore()
    private var lastUpload: Date?

    func isEnabled(_ source: Source) -> Bool {
        UserDefaults.standard.bool(forKey: "naiwa.device.\(source.rawValue)")
    }

    var anyEnabled: Bool { Source.allCases.contains(where: isEnabled) }

    /// Turning a source on asks for permission first; returns whether it ended up on.
    func setEnabled(_ source: Source, _ on: Bool) async -> Bool {
        var granted = on
        if on {
            switch source {
            case .calendar:
                granted = (try? await eventStore.requestFullAccessToEvents()) ?? false
            case .reminders:
                granted = (try? await eventStore.requestFullAccessToReminders()) ?? false
            case .health:
                if HKHealthStore.isHealthDataAvailable() {
                    // HealthKit never reveals whether read access was granted; empty data means "no".
                    try? await healthStore.requestAuthorization(toShare: [], read: Self.healthReadTypes)
                    granted = true
                } else {
                    granted = false
                }
            }
        }
        UserDefaults.standard.set(granted, forKey: "naiwa.device.\(source.rawValue)")
        return granted
    }

    /// Uploads a fresh snapshot; without `force`, at most every 10 minutes.
    func syncIfNeeded(client: CloudAgentClient, force: Bool = false) async {
        guard force || anyEnabled else { return }
        if !force, let lastUpload, Date().timeIntervalSince(lastUpload) < 600 { return }
        do {
            let snapshot = await buildSnapshot()
            try await client.uploadDeviceSnapshot(try JSONEncoder().encode(snapshot))
            lastUpload = Date()
        } catch {
            // Best effort: the next foreground retries.
        }
    }

    // MARK: Snapshot

    private struct Snapshot: Encodable {
        struct Event: Encodable {
            let title: String
            let start: String
            let end: String?
            let allDay: Bool
            let location: String?
            let calendar: String?
        }
        struct Calendar: Encodable { let events: [Event] }
        struct Reminder: Encodable {
            let title: String
            let due: String?
            let list: String?
            let priority: Int
            let notes: String?
        }
        struct Day: Encodable {
            let date: String
            var steps: Int?
            var activeEnergyKcal: Int?
            var exerciseMinutes: Int?
            var sleepHours: Double?
            var restingHeartRate: Int?
        }
        struct Health: Encodable { let days: [Day] }

        var calendar: Calendar?
        var reminders: [Reminder]?
        var health: Health?
    }

    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    private func buildSnapshot() async -> Snapshot {
        var snapshot = Snapshot()
        let authorizedEvents = EKEventStore.authorizationStatus(for: .event) == .fullAccess
        let authorizedReminders = EKEventStore.authorizationStatus(for: .reminder) == .fullAccess
        if isEnabled(.calendar), authorizedEvents { snapshot.calendar = calendarEvents() }
        if isEnabled(.reminders), authorizedReminders { snapshot.reminders = await openReminders() }
        if isEnabled(.health), HKHealthStore.isHealthDataAvailable() { snapshot.health = await healthDays() }
        return snapshot
    }

    private func calendarEvents() -> Snapshot.Calendar {
        let now = Date()
        let start = Calendar.current.date(byAdding: .day, value: -1, to: Calendar.current.startOfDay(for: now)) ?? now
        let end = Calendar.current.date(byAdding: .day, value: 30, to: now) ?? now
        let predicate = eventStore.predicateForEvents(withStart: start, end: end, calendars: nil)
        let events = eventStore.events(matching: predicate)
            .sorted { $0.startDate < $1.startDate }
            .prefix(300)
            .map { e in
                Snapshot.Event(
                    title: e.title ?? "(no title)",
                    start: Self.iso.string(from: e.startDate),
                    end: e.endDate.map { Self.iso.string(from: $0) },
                    allDay: e.isAllDay,
                    location: e.location,
                    calendar: e.calendar?.title
                )
            }
        return Snapshot.Calendar(events: Array(events))
    }

    private func openReminders() async -> [Snapshot.Reminder] {
        let predicate = eventStore.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: nil)
        return await withCheckedContinuation { continuation in
            eventStore.fetchReminders(matching: predicate) { reminders in
                let mapped = (reminders ?? []).prefix(300).map { r in
                    Snapshot.Reminder(
                        title: r.title ?? "",
                        due: r.dueDateComponents?.date.map { Self.iso.string(from: $0) },
                        list: r.calendar?.title,
                        priority: r.priority,
                        notes: r.notes.map { String($0.prefix(200)) }
                    )
                }
                continuation.resume(returning: Array(mapped))
            }
        }
    }

    // MARK: Health

    private static let healthReadTypes: Set<HKObjectType> = [
        HKQuantityType(.stepCount),
        HKQuantityType(.activeEnergyBurned),
        HKQuantityType(.appleExerciseTime),
        HKQuantityType(.restingHeartRate),
        HKCategoryType(.sleepAnalysis),
    ]

    private func healthDays(count: Int = 14) async -> Snapshot.Health {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let start = cal.date(byAdding: .day, value: -(count - 1), to: today) ?? today
        let dayFormatter = DateFormatter()
        dayFormatter.calendar = cal
        dayFormatter.dateFormat = "yyyy-MM-dd"

        var days: [String: Snapshot.Day] = [:]
        for i in 0..<count {
            if let d = cal.date(byAdding: .day, value: i, to: start) {
                let key = dayFormatter.string(from: d)
                days[key] = Snapshot.Day(date: key)
            }
        }

        func collect(_ id: HKQuantityTypeIdentifier, unit: HKUnit, options: HKStatisticsOptions, apply: (inout Snapshot.Day, Double) -> Void) async {
            let predicate = HKQuery.predicateForSamples(withStart: start, end: nil)
            let descriptor = HKStatisticsCollectionQueryDescriptor(
                predicate: .quantitySample(type: HKQuantityType(id), predicate: predicate),
                options: options,
                anchorDate: start,
                intervalComponents: DateComponents(day: 1)
            )
            guard let collection = try? await descriptor.result(for: healthStore) else { return }
            for stats in collection.statistics() {
                let key = dayFormatter.string(from: stats.startDate)
                let quantity = options.contains(.cumulativeSum) ? stats.sumQuantity() : stats.averageQuantity()
                guard let value = quantity?.doubleValue(for: unit), days[key] != nil else { continue }
                apply(&days[key]!, value)
            }
        }

        await collect(.stepCount, unit: .count(), options: .cumulativeSum) { $0.steps = Int($1) }
        await collect(.activeEnergyBurned, unit: .kilocalorie(), options: .cumulativeSum) { $0.activeEnergyKcal = Int($1) }
        await collect(.appleExerciseTime, unit: .minute(), options: .cumulativeSum) { $0.exerciseMinutes = Int($1) }
        await collect(.restingHeartRate, unit: HKUnit.count().unitDivided(by: .minute()), options: .discreteAverage) { $0.restingHeartRate = Int($1) }

        // Sleep: asleep stages, counted toward the day the sleep ended (last night → today).
        let sleepDescriptor = HKSampleQueryDescriptor(
            predicates: [.categorySample(type: HKCategoryType(.sleepAnalysis), predicate: HKQuery.predicateForSamples(withStart: cal.date(byAdding: .hour, value: -12, to: start), end: nil))],
            sortDescriptors: []
        )
        let asleep: Set<Int> = [
            HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue,
            HKCategoryValueSleepAnalysis.asleepCore.rawValue,
            HKCategoryValueSleepAnalysis.asleepDeep.rawValue,
            HKCategoryValueSleepAnalysis.asleepREM.rawValue,
        ]
        if let samples = try? await sleepDescriptor.result(for: healthStore) {
            var seconds: [String: TimeInterval] = [:]
            for s in samples where asleep.contains(s.value) {
                seconds[dayFormatter.string(from: s.endDate), default: 0] += s.endDate.timeIntervalSince(s.startDate)
            }
            for (key, value) in seconds where days[key] != nil {
                days[key]!.sleepHours = (value / 360).rounded() / 10
            }
        }

        return Snapshot.Health(days: days.values.sorted { $0.date > $1.date })
    }
}
