// APIServer/Services/LabScheduleService.swift
//
// Lab times from UW's public Schedule of Classes (docs/lab-groups.md, "Lab
// times"). The course's subject and catalog number come from its code
// (HLTH230), the term code from its term (Winter 2027 is 1271). The
// undergraduate listing is read first and the graduate one when the first
// lists no such course. Each group of the course's set is matched to a class
// section by its name ("Lab 103" is LAB 103), and its meetings and class
// number are stored. A group whose name matches no section is stored with no
// time.
//
// A fetch or a parse that fails stores nothing but the failure: the stored
// times stay, and the Groups tab shows why the last read failed. A page that
// UW redesigns is logged as an error. The "Fetch lab times" button on the
// Groups tab reads it at once; the refresh below reads each set that LEARN
// syncs once a day. No room is read or stored.

import Fluent
import Foundation
import SQLKit
import Vapor

enum LabScheduleService {
    /// Fetches one Schedule of Classes page by address. Tests replace it
    /// (`Application.uwSchedulePageFetch`).
    typealias PageFetch = @Sendable (String) async throws -> String

    /// What a fetch that succeeded found.
    struct Outcome: Sendable, Equatable {
        /// Groups whose name matched a section of the course.
        let matched: Int
        /// Active groups in the set.
        let groups: Int
        /// "HLTH 230".
        let courseText: String
    }

    /// Reads the course's sections and stores each group's meetings. On a
    /// `UWScheduleError`, records it on the set, keeps the stored times, logs
    /// it and rethrows it.
    @discardableResult
    static func refresh(
        set: APICourseGroupSet, course: APICourse, fetch: PageFetch, logger: Logger, now: Date = Date(),
        on db: any Database
    ) async throws -> Outcome {
        let setID = try set.requireID()
        do {
            let (query, sections) = try await read(course: course, fetch: fetch)
            return try await store(sections, query: query, inSet: setID, now: now, on: db)
        } catch let error as UWScheduleError {
            if error.isPageChange {
                logger.error("Lab times for \(course.code): the Schedule of Classes page changed: \(error)")
            } else {
                logger.warning("Lab times for \(course.code) could not be read: \(error)")
            }
            try await APICourseGroupSet.query(on: db)
                .filter(\.$id == setID)
                .set(\.$scheduleCheckedAt, to: now)
                .set(\.$scheduleError, to: error.summary)
                .update()
            throw error
        }
    }

    /// The query and the course's sections, from the undergraduate listing,
    /// else the graduate one.
    static func read(
        course: APICourse, fetch: PageFetch
    ) async throws(UWScheduleError) -> (UWScheduleQuery, [UWClassSection]) {
        guard let term = course.term else { throw .noTerm }
        guard let query = UWScheduleQuery(courseCode: course.code, term: term) else {
            throw .unreadableCourseCode(course.code)
        }
        for level in UWScheduleQuery.Level.allCases {
            let html: String
            do {
                html = try await fetch(query.url(level: level))
            } catch let error as UWScheduleError {
                throw error
            } catch {
                throw .fetchFailed(String(describing: error))
            }
            if let sections = try UWScheduleParser.sections(
                in: html, subject: query.subject, catalog: query.catalog, year: query.year)
            {
                return (query, sections)
            }
        }
        throw .notListed(course: query.courseText, termCode: query.termCode)
    }

    /// Replaces the meetings and class number of each active group of the
    /// set, in one transaction that holds the set's row, so two fetches do
    /// not interleave.
    static func store(
        _ sections: [UWClassSection], query: UWScheduleQuery, inSet setID: UUID, now: Date, on db: any Database
    ) async throws -> Outcome {
        let bySection = Dictionary(sections.map { (UWSectionKey($0), $0) }) { first, _ in first }
        return try await db.transaction { tx in
            if let sql = tx as? (any SQLDatabase) {
                try await sql.raw(
                    "SELECT id FROM \(unsafeRaw: APICourseGroupSet.schema) WHERE id = \(bind: setID) FOR UPDATE"
                ).run()
            }
            let groups = try await CourseGroupStore.groups(inSet: setID, on: tx)
            let groupIDs = groups.compactMap(\.id)
            if !groupIDs.isEmpty {
                try await APICourseGroupMeeting.query(on: tx).filter(\.$groupID ~~ groupIDs).delete()
            }
            var matched = 0
            var rows: [APICourseGroupMeeting] = []
            for group in groups {
                guard let groupID = group.id else { continue }
                let section = UWSectionKey(groupName: group.name, subject: query.subject, catalog: query.catalog)
                    .flatMap { bySection[$0] }
                if group.classNumber != section?.classNumber {
                    group.classNumber = section?.classNumber
                    try await group.save(on: tx)
                }
                guard let section else { continue }
                matched += 1
                for (index, meeting) in section.meetings.enumerated() {
                    rows.append(APICourseGroupMeeting(groupID: groupID, sortOrder: index, meeting: meeting))
                }
            }
            if !rows.isEmpty { try await rows.create(on: tx) }
            try await APICourseGroupSet.query(on: tx)
                .filter(\.$id == setID)
                .set(\.$scheduleFetchedAt, to: now)
                .set(\.$scheduleCheckedAt, to: now)
                .set(\.$scheduleError, to: nil)
                .update()
            return Outcome(matched: matched, groups: groups.count, courseText: query.courseText)
        }
    }

    /// The stored meetings of each group, in the page's order.
    static func meetings(ofGroups groupIDs: [UUID], on db: any Database) async throws -> [UUID: [UWClassMeeting]] {
        guard !groupIDs.isEmpty else { return [:] }
        let rows = try await APICourseGroupMeeting.query(on: db)
            .filter(\.$groupID ~~ groupIDs)
            .sort(\.$groupID)
            .sort(\.$sortOrder)
            .all()
        var meetings: [UUID: [UWClassMeeting]] = [:]
        for row in rows {
            guard let meeting = row.meeting else { continue }
            meetings[row.groupID, default: []].append(meeting)
        }
        return meetings
    }
}

// MARK: - Daily refresh

/// The refresh ticks every hour and reads a set again once a day after its
/// last try, so a restart does not read every set again.
private let labScheduleRefreshInterval: TimeInterval = 60 * 60
let labScheduleRefreshAge: TimeInterval = 23 * 60 * 60

/// Reads the lab times of every set that LEARN syncs, in a course that is
/// not archived and records a term, when its last try is a day old or there
/// was none. A failure is recorded on its set and logged; the sweep goes on.
/// Returns the number of sets read.
@discardableResult
func sweepLabSchedules(
    on db: any Database, fetch: LabScheduleService.PageFetch, logger: Logger, now: Date = Date()
) async throws -> Int {
    let sets = try await APICourseGroupSet.query(on: db)
        .filter(\.$sourceRaw != CourseGroupSource.manual.rawValue)
        .all()
    var read = 0
    for set in sets {
        try Task.checkCancellation()
        if let checked = set.scheduleCheckedAt, now.timeIntervalSince(checked) < labScheduleRefreshAge { continue }
        guard let course = try await APICourse.find(set.courseID, on: db), !course.isArchived, course.term != nil
        else { continue }
        do {
            try await LabScheduleService.refresh(
                set: set, course: course, fetch: fetch, logger: logger, now: now, on: db)
            read += 1
        } catch is UWScheduleError {
            // Recorded on the set and logged by `refresh`.
        }
    }
    return read
}

struct UWSchedulePageFetchKey: StorageKey {
    typealias Value = LabScheduleService.PageFetch
}

struct LabScheduleRefreshMonitorKey: StorageKey {
    typealias Value = PeriodicSweepMonitor
}

extension Application {
    /// How the server fetches a Schedule of Classes page: the live fetcher,
    /// unless a test set another.
    var uwSchedulePageFetch: LabScheduleService.PageFetch {
        get {
            storage[UWSchedulePageFetchKey.self] ?? { [proxy = appConfig.outboundProxy] url in
                try await UWScheduleFetcher.fetch(url: url, proxy: proxy)
            }
        }
        set { storage[UWSchedulePageFetchKey.self] = newValue }
    }

    var labScheduleRefreshMonitor: PeriodicSweepMonitor {
        lazyStored(LabScheduleRefreshMonitorKey.self) {
            PeriodicSweepMonitor(name: "Lab schedule refresh", interval: labScheduleRefreshInterval) { application in
                _ = try await sweepLabSchedules(
                    on: application.db, fetch: application.uwSchedulePageFetch, logger: application.logger)
            }
        }
    }
}
