// Tests/APITests/Gamification/ActivityStandingsTests.swift
//
// The round robin (docs/class-activities.md, "Round robin"): who a challenger
// plays, how a matrix result completes the rows the claim opened, how the
// standings are recomputed from the challenger's latest submission alone,
// and who the standings-leader record goes to. Pinned here are the rules
// `recordMatrixMatches` documents — a replayed report is a no-op, a row the
// worker never reported stays open and counts nothing, a resubmission
// replaces the standings row, a bot-only job completes from the collection.

import Core
import Fluent
import Foundation
import Testing
import VaporTesting

@testable import APIServer

@Suite struct ActivityStandingsTests {

    private func outcome(
        _ name: String, metric: Double?, status: TestStatus = .pass, score: Double = 1
    ) -> TestOutcome {
        .stub(name, status: status, score: score, metric: metric)
    }

    private func robinManifest(opponentFile: String? = nil) throws -> String {
        let props = TestProperties(
            testSuites: [TestSuiteEntry(tier: .pub, script: "match.sh")],
            language: nil,
            activity: ClassActivity(kind: .roundRobin, opponentFile: opponentFile),
            achievements: [ActivityAuthoring.seededWinnerRecord])
        return try #require(String(data: JSONEncoder().encode(props), encoding: .utf8))
    }

    /// A round-robin setup plus three enrolled students.
    private struct RobinFixture {
        let setup: APITestSetup
        let activity: ClassActivity
        let a: APIUser
        let b: APIUser
        let c: APIUser
        var setupID: String { setup.id ?? "" }
    }

    private func fixture(_ app: Application, prefix: String, manifest: String) async throws -> RobinFixture {
        let courseID = try await app.testCourseID(enrollmentMode: .auto)
        let setupID = "\(prefix)_setup"
        let setup = APITestSetup(
            id: setupID, manifest: manifest,
            zipPath: app.testSetupsDirectory + "\(setupID).zip", courseID: courseID)
        try await setup.save(on: app.db)
        _ = try await arInsertAssignment(testSetupID: setupID, title: "Robin \(prefix)", isOpen: true, on: app)
        var users: [APIUser] = []
        for name in ["a", "b", "c"] {
            let user = try await arInsertStudent(username: "\(prefix)_\(name)", on: app)
            try await arEnrollStudentInTestCourse(user, on: app)
            users.append(user)
        }
        return RobinFixture(
            setup: setup, activity: try #require(setup.decodedManifest()?.activity),
            a: users[0], b: users[1], c: users[2])
    }

    private func report(_ opponent: ChosenOpponent, submissionID: String, won: Bool, score: Double) -> MatchReport {
        MatchReport(
            opponentIdentity: opponent.identity, opponentSubmissionID: opponent.champion?.id,
            seed: JobOpponent.matchSeed(submissionID: submissionID, opponentIdentity: opponent.identity),
            score: score, metric: won ? 1 : 0, won: won)
    }

    /// Runs one challenger's claim the way `jobOpponents` does: choose the
    /// classmates and open a row per opponent.
    private func claim(
        _ app: Application, fx: RobinFixture, user: APIUser, submissionID: String
    ) async throws -> [ChosenOpponent] {
        let submission: APISubmission
        if let existing = try await APISubmission.find(submissionID, on: app.db) {
            submission = existing
        } else {
            submission = try await arInsertSubmission(
                id: submissionID, testSetupID: fx.setupID, userID: try user.requireID(), on: app)
        }
        let chosen = try await chooseClassmates(for: submission, activity: fx.activity, on: app.db)
        for opponent in chosen {
            try await openMatch(
                testSetupID: fx.setupID, submissionID: submissionID, opponent: opponent,
                seed: JobOpponent.matchSeed(submissionID: submissionID, opponentIdentity: opponent.identity),
                on: app.db)
        }
        return chosen
    }

    private func standing(_ app: Application, fx: RobinFixture, user: APIUser) async throws -> APIActivityStanding? {
        try await APIActivityStanding.query(on: app.db)
            .filter(\.$testSetupID == fx.setupID)
            .filter(\.$userID == (try user.requireID()))
            .first()
    }

    private func winnerRecord(_ app: Application, fx: RobinFixture) async throws -> APIClassAchievement? {
        try await APIClassAchievement.query(on: app.db)
            .filter(\.$testSetupID == fx.setupID)
            .filter(\.$achievementID == ActivityAuthoring.seededWinnerRecordID)
            .first()
    }

    // MARK: - Who a challenger plays

    /// Every OTHER enrolled student's latest complete submission, one each,
    /// in submission-id order; a pending upload and the challenger's own
    /// earlier entry are never opponents.
    @Test func aChallengerPlaysEachClassmatesLatestCompleteSubmission() async throws {
        try await withTestApp { app in
            let fx = try await fixture(app, prefix: "pick", manifest: try robinManifest())
            _ = try await arInsertSubmission(
                id: "pick_b1", testSetupID: fx.setupID, userID: try fx.b.requireID(), on: app)
            _ = try await arInsertSubmission(
                id: "pick_b2", testSetupID: fx.setupID, userID: try fx.b.requireID(), attemptNumber: 2, on: app)
            _ = try await arInsertSubmission(
                id: "pick_c1", testSetupID: fx.setupID, userID: try fx.c.requireID(), status: "pending", on: app)
            _ = try await arInsertSubmission(
                id: "pick_a0", testSetupID: fx.setupID, userID: try fx.a.requireID(), on: app)
            let challenger = try await arInsertSubmission(
                id: "pick_a1", testSetupID: fx.setupID, userID: try fx.a.requireID(), attemptNumber: 2, on: app)

            let chosen = try await chooseClassmates(for: challenger, activity: fx.activity, on: app.db)
            #expect(chosen.map { $0.champion?.id } == ["pick_b2"])
            #expect(chosen.map(\.identity) == [JobOpponent.submissionIdentity("pick_b2")])

            // A kind with no classmates source never chooses any.
            let hill = ClassActivity(kind: .kingOfTheHill)
            #expect(try await chooseClassmates(for: challenger, activity: hill, on: app.db).isEmpty)
        }
    }

    /// The first submitter has no classmate to play.
    @Test func theFirstSubmitterHasNoClassmates() async throws {
        try await withTestApp { app in
            let fx = try await fixture(app, prefix: "first", manifest: try robinManifest())
            let chosen = try await claim(app, fx: fx, user: fx.a, submissionID: "first_a1")
            #expect(chosen.isEmpty)
        }
    }

    /// A report with no per-match rows completes only a lone bot or empty
    /// row. With two classmate rows open, one outcome says nothing about
    /// either, so both stay open and no standings row is written (#1749).
    @Test func oneOutcomeNeverCompletesSeveralClassmateRows() async throws {
        try await withTestApp { app in
            let fx = try await fixture(app, prefix: "many", manifest: try robinManifest())
            _ = try await arInsertSubmission(
                id: "many_b1", testSetupID: fx.setupID, userID: try fx.b.requireID(), on: app)
            _ = try await arInsertSubmission(
                id: "many_c1", testSetupID: fx.setupID, userID: try fx.c.requireID(), on: app)
            let chosen = try await claim(app, fx: fx, user: fx.a, submissionID: "many_a1")
            #expect(chosen.count == 2)

            try await recordActivityMatch(
                setup: try await requireTestSetup(fx.setupID, on: app.db), userID: try fx.a.requireID(),
                submissionID: "many_a1",
                outcomes: [outcome("match", metric: 1)], matches: nil, on: app.db)

            let rows = try await APIMatchResult.query(on: app.db).filter(\.$submissionID == "many_a1").all()
            #expect(rows.count == 2)
            #expect(rows.allSatisfy { $0.completedAt == nil })
            #expect(try await standing(app, fx: fx, user: fx.a) == nil)
        }
    }

    /// With no classmate and no bot, the claim opens a row against nobody
    /// and the job runs alone. The row completes, but it counts nothing: the
    /// first submitter has no standings row rather than a loss (#1748).
    @Test func aMatchAgainstNobodyCountsNothingInTheStandings() async throws {
        try await withTestApp { app in
            let fx = try await fixture(app, prefix: "alone", manifest: try robinManifest())
            let chosen = try await claim(app, fx: fx, user: fx.a, submissionID: "alone_a1")
            #expect(chosen.isEmpty)
            let nobody = ChosenOpponent(champion: nil, identity: JobOpponent.noOpponentIdentity)
            try await openMatch(
                testSetupID: fx.setupID, submissionID: "alone_a1", opponent: nobody,
                seed: JobOpponent.matchSeed(submissionID: "alone_a1", opponentIdentity: nobody.identity),
                on: app.db)

            try await recordActivityMatch(
                setup: try await requireTestSetup(fx.setupID, on: app.db), userID: try fx.a.requireID(),
                submissionID: "alone_a1",
                outcomes: [outcome("match", metric: 0, status: .error, score: 0)],
                matches: nil, on: app.db)

            let row = try #require(
                try await APIMatchResult.query(on: app.db).filter(\.$submissionID == "alone_a1").first())
            #expect(row.completedAt != nil)
            #expect(try await standing(app, fx: fx, user: fx.a) == nil)
            #expect(try await winnerRecord(app, fx: fx) == nil)
        }
    }

    /// The lone row against nobody completes from the collection only when
    /// the report has no per-match rows. A report with per-match rows that
    /// do not name it leaves it open.
    @Test func aReportWithMatchRowsLeavesAnUnnamedRowAgainstNobodyOpen() async throws {
        try await withTestApp { app in
            let fx = try await fixture(app, prefix: "unnamed", manifest: try robinManifest())
            let chosen = try await claim(app, fx: fx, user: fx.a, submissionID: "unnamed_a1")
            #expect(chosen.isEmpty)
            let nobody = ChosenOpponent(champion: nil, identity: JobOpponent.noOpponentIdentity)
            try await openMatch(
                testSetupID: fx.setupID, submissionID: "unnamed_a1", opponent: nobody,
                seed: JobOpponent.matchSeed(submissionID: "unnamed_a1", opponentIdentity: nobody.identity),
                on: app.db)

            try await recordActivityMatch(
                setup: try await requireTestSetup(fx.setupID, on: app.db), userID: try fx.a.requireID(),
                submissionID: "unnamed_a1",
                outcomes: [outcome("match", metric: 1)],
                matches: [], on: app.db)

            let row = try #require(
                try await APIMatchResult.query(on: app.db).filter(\.$submissionID == "unnamed_a1").first())
            #expect(row.completedAt == nil)
            #expect(row.won == nil)
        }
    }

    /// A retest after a classmate resubmitted plays the classmate's newer
    /// entry; the old row against their earlier entry must not stay in the
    /// count (#1744). The claim voids the completed rows before it opens
    /// the current set, so `played` is the number of classmates, not the
    /// number of entries they have had.
    @Test func aRetestAfterAResubmissionCountsEachClassmateOnce() async throws {
        try await withTestApp { app in
            let fx = try await fixture(app, prefix: "retest", manifest: try robinManifest())
            _ = try await arInsertSubmission(
                id: "retest_b1", testSetupID: fx.setupID, userID: try fx.b.requireID(), on: app)
            let first = try await claim(app, fx: fx, user: fx.a, submissionID: "retest_a1")
            let vsB1 = try #require(first.first)
            try await recordActivityMatch(
                setup: try await requireTestSetup(fx.setupID, on: app.db), userID: try fx.a.requireID(),
                submissionID: "retest_a1",
                outcomes: [outcome("match", metric: 1)],
                matches: [report(vsB1, submissionID: "retest_a1", won: true, score: 1)], on: app.db)

            // b resubmits, and a is retested against b's newer entry.
            _ = try await arInsertSubmission(
                id: "retest_b2", testSetupID: fx.setupID, userID: try fx.b.requireID(), on: app)
            try await voidCompletedMatrixRows(submissionID: "retest_a1", on: app.db)
            let second = try await claim(app, fx: fx, user: fx.a, submissionID: "retest_a1")
            let vsB2 = try #require(second.first)
            #expect(vsB2.identity != vsB1.identity)
            try await recordActivityMatch(
                setup: try await requireTestSetup(fx.setupID, on: app.db), userID: try fx.a.requireID(),
                submissionID: "retest_a1",
                outcomes: [outcome("match", metric: 1)],
                matches: [report(vsB2, submissionID: "retest_a1", won: false, score: 0)], on: app.db)

            let rows = try await APIMatchResult.query(on: app.db).filter(\.$submissionID == "retest_a1").all()
            #expect(rows.map(\.opponentIdentity) == [vsB2.identity])
            let a = try #require(try await standing(app, fx: fx, user: fx.a))
            #expect(a.played == 1)
            #expect(a.wins == 0)
            #expect(a.losses == 1)
        }
    }

    /// The claim itself voids the earlier rows for a standings kind: a
    /// retest through `jobOpponentSet` leaves no completed row against the
    /// classmate's earlier entry (#1744, #2187).
    @Test func theClaimVoidsTheEarlierRowsForAStandingsKind() async throws {
        try await withTestApp { app in
            let fx = try await fixture(app, prefix: "revoid", manifest: try robinManifest())
            _ = try await arInsertSubmission(
                id: "revoid_b1", testSetupID: fx.setupID, userID: try fx.b.requireID(), on: app)
            let first = try await claim(app, fx: fx, user: fx.a, submissionID: "revoid_a1")
            let vsB1 = try #require(first.first)
            try await recordActivityMatch(
                setup: try await requireTestSetup(fx.setupID, on: app.db), userID: try fx.a.requireID(),
                submissionID: "revoid_a1",
                outcomes: [outcome("match", metric: 1)],
                matches: [report(vsB1, submissionID: "revoid_a1", won: true, score: 1)], on: app.db)

            _ = try await arInsertSubmission(
                id: "revoid_b2", testSetupID: fx.setupID, userID: try fx.b.requireID(), on: app)
            let a1 = try #require(try await APISubmission.find("revoid_a1", on: app.db))
            let manifest = try #require(fx.setup.decodedManifest())
            _ = try await WorkerJobRoutes.jobOpponentSet(
                manifest: manifest, submission: a1, base: "http://localhost", on: app.db)

            let rows = try await APIMatchResult.query(on: app.db).filter(\.$submissionID == "revoid_a1").all()
            #expect(rows.map(\.opponentSubmissionID) == ["revoid_b2"])
            #expect(rows.allSatisfy { $0.completedAt == nil })
        }
    }

    // MARK: - Landing a matrix result

    /// The worker's reports complete the rows by identity; the challenger's
    /// standings row is computed from them; the leader holds the record.
    @Test func aMatrixResultCompletesTheRowsAndComputesTheStandings() async throws {
        try await withTestApp { app in
            let fx = try await fixture(app, prefix: "land", manifest: try robinManifest())
            _ = try await arInsertSubmission(
                id: "land_b1", testSetupID: fx.setupID, userID: try fx.b.requireID(), on: app)
            _ = try await arInsertSubmission(
                id: "land_c1", testSetupID: fx.setupID, userID: try fx.c.requireID(), on: app)
            let chosen = try await claim(app, fx: fx, user: fx.a, submissionID: "land_a1")
            #expect(chosen.count == 2)
            let (vsB, vsC) = (try #require(chosen.first), try #require(chosen.last))

            // Beat b, draw c.
            try await recordActivityMatch(
                setup: try await requireTestSetup(fx.setupID, on: app.db), userID: try fx.a.requireID(),
                submissionID: "land_a1",
                outcomes: [outcome("match", metric: 1)],
                matches: [
                    report(vsB, submissionID: "land_a1", won: true, score: 1),
                    report(vsC, submissionID: "land_a1", won: false, score: 0.5),
                ],
                on: app.db)

            let rows = try await APIMatchResult.query(on: app.db)
                .filter(\.$submissionID == "land_a1").sort(\.$opponentIdentity).all()
            #expect(rows.count == 2)
            #expect(rows.allSatisfy { $0.completedAt != nil })
            #expect(rows.map(\.won) == [true, false])
            #expect(rows.map(\.score) == [1, 0.5])

            let a = try #require(try await standing(app, fx: fx, user: fx.a))
            #expect(a.submissionID == "land_a1")
            #expect(a.played == 2)
            #expect(a.wins == 1)
            #expect(a.draws == 1)
            #expect(a.losses == 0)
            #expect(a.averageScore == 0.75)
            // Only the challenger's row is written: b and c have played nothing.
            #expect(try await standing(app, fx: fx, user: fx.b) == nil)
            #expect(try await winnerRecord(app, fx: fx)?.userID == (try fx.a.requireID()))
            let signals = try #require(
                try await standingSignals(testSetupID: fx.setupID, userID: try fx.a.requireID(), on: app.db))
            #expect(signals.standing == 1)
            #expect(signals.matchesWon == 1)
            #expect(try await standingSignals(testSetupID: fx.setupID, userID: try fx.b.requireID(), on: app.db) == nil)

            // A replayed report finds no open row and changes nothing.
            try await recordActivityMatch(
                setup: try await requireTestSetup(fx.setupID, on: app.db), userID: try fx.a.requireID(),
                submissionID: "land_a1",
                outcomes: [outcome("match", metric: 0, status: .fail, score: 0)],
                matches: [report(vsB, submissionID: "land_a1", won: false, score: 0)],
                on: app.db)
            #expect(try await standing(app, fx: fx, user: fx.a)?.wins == 1)
        }
    }

    /// The standings order and the leader record follow the average score,
    /// then wins; a resubmission REPLACES the student's row rather than
    /// keeping their best, and the record moves with the lead.
    @Test func theStandingsRankOnAverageScoreAndAResubmissionReplacesTheRow() async throws {
        try await withTestApp { app in
            let fx = try await fixture(app, prefix: "rank", manifest: try robinManifest())
            _ = try await arInsertSubmission(
                id: "rank_c1", testSetupID: fx.setupID, userID: try fx.c.requireID(), on: app)
            // a loses to c.
            let aPlays = try await claim(app, fx: fx, user: fx.a, submissionID: "rank_a1")
            try await recordActivityMatch(
                setup: try await requireTestSetup(fx.setupID, on: app.db), userID: try fx.a.requireID(),
                submissionID: "rank_a1",
                outcomes: [outcome("match", metric: 0, status: .fail, score: 0)],
                matches: aPlays.map { report($0, submissionID: "rank_a1", won: false, score: 0) }, on: app.db)
            // b beats both a and c.
            let bPlays = try await claim(app, fx: fx, user: fx.b, submissionID: "rank_b1")
            #expect(bPlays.count == 2)
            try await recordActivityMatch(
                setup: try await requireTestSetup(fx.setupID, on: app.db), userID: try fx.b.requireID(),
                submissionID: "rank_b1",
                outcomes: [outcome("match", metric: 2)],
                matches: bPlays.map { report($0, submissionID: "rank_b1", won: true, score: 1) }, on: app.db)

            let standings = try await activityStandings(testSetupID: fx.setupID, on: app.db)
            #expect(standings.map(\.userID) == [try fx.b.requireID(), try fx.a.requireID()])
            #expect(try await winnerRecord(app, fx: fx)?.userID == (try fx.b.requireID()))

            // a resubmits and beats b and c: a's row is a1's no longer.
            let aAgain = try await claim(app, fx: fx, user: fx.a, submissionID: "rank_a2")
            #expect(aAgain.count == 2)
            try await recordActivityMatch(
                setup: try await requireTestSetup(fx.setupID, on: app.db), userID: try fx.a.requireID(),
                submissionID: "rank_a2",
                outcomes: [outcome("match", metric: 2)],
                matches: aAgain.map { report($0, submissionID: "rank_a2", won: true, score: 1) }, on: app.db)
            let a = try #require(try await standing(app, fx: fx, user: fx.a))
            #expect(a.submissionID == "rank_a2")
            #expect(a.played == 2)
            #expect(a.wins == 2)
            #expect(a.losses == 0)
            // Both now average 1 with 2 wins and 2 played: the earlier row leads.
            let after = try await activityStandings(testSetupID: fx.setupID, on: app.db)
            #expect(after.first?.userID == (try fx.b.requireID()))
            #expect(try await winnerRecord(app, fx: fx)?.userID == (try fx.b.requireID()))
            #expect(try await APIActivityStanding.query(on: app.db).filter(\.$testSetupID == fx.setupID).count() == 2)
        }
    }

    /// Tied rows share a place, for the badge signal as on the page, and a
    /// student who left the course has no place and cannot hold the leader
    /// record (#2191).
    @Test func tiedRowsShareAPlaceAndALeaverHasNone() async throws {
        try await withTestApp { app in
            let fx = try await fixture(app, prefix: "tie", manifest: try robinManifest())
            _ = try await arInsertSubmission(
                id: "tie_b1", testSetupID: fx.setupID, userID: try fx.b.requireID(), on: app)
            _ = try await arInsertSubmission(
                id: "tie_c1", testSetupID: fx.setupID, userID: try fx.c.requireID(), on: app)
            // a and b each beat c, and play each other to a draw.
            for (user, id) in [(fx.a, "tie_a1"), (fx.b, "tie_b1")] {
                let plays = try await claim(app, fx: fx, user: user, submissionID: id)
                try await recordActivityMatch(
                    setup: try await requireTestSetup(fx.setupID, on: app.db), userID: try user.requireID(),
                    submissionID: id,
                    outcomes: [outcome("match", metric: 1)],
                    matches: plays.map { opponent in
                        let againstC = opponent.champion?.id == "tie_c1"
                        return report(opponent, submissionID: id, won: againstC, score: againstC ? 1 : 0.5)
                    }, on: app.db)
            }
            let ranked = try await rankedStandings(testSetupID: fx.setupID, courseID: fx.setup.courseID, on: app.db)
            let aID = try fx.a.requireID()
            let bID = try fx.b.requireID()
            let aRow = try #require(ranked.first { $0.standing.userID == aID })
            let bRow = try #require(ranked.first { $0.standing.userID == bID })
            #expect(aRow.standing.averageScore == bRow.standing.averageScore)
            #expect(aRow.rank == 1 && bRow.rank == 1)
            #expect(aRow.isTied && bRow.isTied)
            #expect(try await standingSignals(testSetupID: fx.setupID, userID: aID, on: app.db)?.standing == 1)
            #expect(try await standingSignals(testSetupID: fx.setupID, userID: bID, on: app.db)?.standing == 1)

            // The current leader leaves the course; the next result moves the
            // record to a student who is still enrolled.
            let leader = try #require(ranked.first).standing.userID
            let other = leader == aID ? bID : aID
            try await APICourseEnrollment.query(on: app.db)
                .filter(\.$course.$id == fx.setup.courseID)
                .filter(\.$userID == leader)
                .delete()
            #expect(try await standingSignals(testSetupID: fx.setupID, userID: leader, on: app.db) == nil)
            #expect(try await standingSignals(testSetupID: fx.setupID, userID: other, on: app.db)?.standing == 1)
            let replay = try await claim(app, fx: fx, user: fx.c, submissionID: "tie_c2")
            try await recordActivityMatch(
                setup: try await requireTestSetup(fx.setupID, on: app.db), userID: try fx.c.requireID(),
                submissionID: "tie_c2",
                outcomes: [outcome("match", metric: 0, status: .fail, score: 0)],
                matches: replay.map { report($0, submissionID: "tie_c2", won: false, score: 0) }, on: app.db)
            #expect(try await winnerRecord(app, fx: fx)?.userID == other)
        }
    }

    /// Two results that land together leave the leader record on the student
    /// the standings show first, whichever ingest finishes last (#2192).
    /// Each ingest runs the way `ResultIngestEffects.bestEffort` runs it.
    @Test func twoResultsLandingTogetherLeaveTheRecordOnTheLeader() async throws {
        try await withTestApp { app in
            let fx = try await fixture(app, prefix: "race", manifest: try robinManifest())
            for (user, id) in [(fx.a, "race_a1"), (fx.b, "race_b1"), (fx.c, "race_c1")] {
                _ = try await arInsertSubmission(id: id, testSetupID: fx.setupID, userID: try user.requireID(), on: app)
            }
            let aPlays = try await claim(app, fx: fx, user: fx.a, submissionID: "race_a1")
            let bPlays = try await claim(app, fx: fx, user: fx.b, submissionID: "race_b1")
            let db = app.db
            let aID = try fx.a.requireID()
            let bID = try fx.b.requireID()
            let setupID = fx.setupID
            let aReports = aPlays.map { report($0, submissionID: "race_a1", won: false, score: 0) }
            let bReports = bPlays.map { report($0, submissionID: "race_b1", won: true, score: 1) }
            let aOutcomes = [outcome("match", metric: 0, status: .fail, score: 0)]
            let bOutcomes = [outcome("match", metric: 2)]
            async let landA: Void = recordActivityMatch(
                setup: try await requireTestSetup(setupID, on: db), userID: aID, submissionID: "race_a1",
                outcomes: aOutcomes, matches: aReports, on: db)
            async let landB: Void = recordActivityMatch(
                setup: try await requireTestSetup(setupID, on: db), userID: bID, submissionID: "race_b1",
                outcomes: bOutcomes, matches: bReports, on: db)
            _ = try await (landA, landB)

            let leader = try #require(
                try await rankedStandings(testSetupID: setupID, courseID: fx.setup.courseID, on: db).first)
            #expect(leader.standing.userID == bID)
            #expect(try await winnerRecord(app, fx: fx)?.userID == bID)
        }
    }

    /// A row the worker never reported stays open and counts nothing; a
    /// bot-only job (no reports at all) completes its one row from the
    /// collection's match entry, as a hill match does.
    @Test func anUnreportedRowStaysOpenAndABotOnlyJobCompletesFromTheCollection() async throws {
        try await withTestApp { app in
            let fx = try await fixture(app, prefix: "open", manifest: try robinManifest(opponentFile: "bot.py"))
            _ = try await arInsertSubmission(
                id: "open_b1", testSetupID: fx.setupID, userID: try fx.b.requireID(), on: app)
            _ = try await arInsertSubmission(
                id: "open_c1", testSetupID: fx.setupID, userID: try fx.c.requireID(), on: app)
            let chosen = try await claim(app, fx: fx, user: fx.a, submissionID: "open_a1")
            let vsB = try #require(chosen.first)
            try await recordActivityMatch(
                setup: try await requireTestSetup(fx.setupID, on: app.db), userID: try fx.a.requireID(),
                submissionID: "open_a1",
                outcomes: [outcome("match", metric: 1)],
                matches: [report(vsB, submissionID: "open_a1", won: true, score: 1)], on: app.db)
            let rows = try await APIMatchResult.query(on: app.db)
                .filter(\.$submissionID == "open_a1").sort(\.$opponentIdentity).all()
            #expect(rows.map { $0.completedAt != nil } == [true, false])
            let a = try #require(try await standing(app, fx: fx, user: fx.a))
            #expect(a.played == 1)
            #expect(a.wins == 1)

            // The bot-only path: one row, opened under the bot, no reports.
            let bot = ChosenOpponent(champion: nil, identity: JobOpponent.supportFileIdentity("bot.py"))
            let botSub = try await arInsertSubmission(
                id: "open_d1", testSetupID: fx.setupID, userID: try fx.b.requireID(), attemptNumber: 2, on: app)
            try await openMatch(
                testSetupID: fx.setupID, submissionID: try botSub.requireID(), opponent: bot,
                seed: JobOpponent.matchSeed(submissionID: "open_d1", opponentIdentity: bot.identity), on: app.db)
            try await recordActivityMatch(
                setup: try await requireTestSetup(fx.setupID, on: app.db), userID: try fx.b.requireID(),
                submissionID: "open_d1",
                outcomes: [outcome("match", metric: 3, score: 0.9)], on: app.db)
            let botRow = try #require(
                try await APIMatchResult.query(on: app.db).filter(\.$submissionID == "open_d1").first())
            #expect(botRow.won == true)
            #expect(botRow.score == 0.9)
            #expect(botRow.metric == 3)
            #expect(try await standing(app, fx: fx, user: fx.b)?.wins == 1)
        }
    }

    /// The ingest effects (`ResultIngestEffects.apply`) give the worker's
    /// match reports to `recordActivityMatch`, and only for a build that
    /// passed. A failed build leaves the claimed row open and writes no
    /// standings row. The next result, with a build that passed, completes
    /// the row from the same report.
    @Test func theIngestEffectsLandTheMatchReportsOnlyForABuildThatPassed() async throws {
        try await withTestApp { app in
            let fx = try await fixture(app, prefix: "ingest", manifest: try robinManifest())
            _ = try await arInsertSubmission(
                id: "ingest_b1", testSetupID: fx.setupID, userID: try fx.b.requireID(), on: app)
            let vsB = try #require(try await claim(app, fx: fx, user: fx.a, submissionID: "ingest_a1").first)
            let submission = try #require(try await APISubmission.find("ingest_a1", on: app.db))
            let matches = [report(vsB, submissionID: "ingest_a1", won: true, score: 1)]
            let effects = ResultIngestEffects(application: app, db: app.db, logger: app.logger)

            func collection(_ build: BuildStatus) -> TestOutcomeCollection {
                let outcomes = build == .passed ? [outcome("match", metric: 1)] : []
                return TestOutcomeCollection(
                    submissionID: "ingest_a1", testSetupID: fx.setupID, attemptNumber: 1, buildStatus: build,
                    compilerOutput: nil, outcomes: outcomes, totalTests: outcomes.count,
                    passCount: outcomes.count, failCount: 0, errorCount: 0, timeoutCount: 0,
                    executionTimeMs: 10, runnerVersion: "test", timestamp: Date())
            }

            await effects.apply(submission: submission, collection: collection(.failed), matches: matches)
            let open = try #require(
                try await APIMatchResult.query(on: app.db).filter(\.$submissionID == "ingest_a1").first())
            #expect(open.completedAt == nil)
            #expect(try await standing(app, fx: fx, user: fx.a) == nil)

            await effects.apply(submission: submission, collection: collection(.passed), matches: matches)
            let done = try #require(
                try await APIMatchResult.query(on: app.db).filter(\.$submissionID == "ingest_a1").first())
            #expect(done.completedAt != nil)
            #expect(done.won == true)
            #expect(try await standing(app, fx: fx, user: fx.a)?.wins == 1)
        }
    }

    /// A re-claim through the batch path (`openMatches`) reopens the
    /// submission's own row in place, with the new seed. Another
    /// submission's row against the same opponent stays as it was.
    @Test func aBatchReclaimReopensOnlyTheSubmissionsOwnRow() async throws {
        try await withTestApp { app in
            let fx = try await fixture(app, prefix: "rebatch", manifest: try robinManifest())
            _ = try await arInsertSubmission(
                id: "rebatch_a1", testSetupID: fx.setupID, userID: try fx.a.requireID(), on: app)
            _ = try await arInsertSubmission(
                id: "rebatch_b1", testSetupID: fx.setupID, userID: try fx.b.requireID(), on: app)
            let target = try await arInsertSubmission(
                id: "rebatch_c1", testSetupID: fx.setupID, userID: try fx.c.requireID(), on: app)
            let opponent = ChosenOpponent(
                champion: target, identity: JobOpponent.submissionIdentity(try target.requireID()))
            for submissionID in ["rebatch_a1", "rebatch_b1"] {
                try await openMatches(
                    testSetupID: fx.setupID, submissionID: submissionID,
                    opponents: [(opponent, "first-\(submissionID)")], on: app.db)
            }
            for row in try await APIMatchResult.query(on: app.db).filter(\.$testSetupID == fx.setupID).all() {
                row.won = true
                row.completedAt = Date()
                try await row.update(on: app.db)
            }

            try await openMatches(
                testSetupID: fx.setupID, submissionID: "rebatch_a1",
                opponents: [(opponent, "second-rebatch_a1")], on: app.db)

            let own = try await APIMatchResult.query(on: app.db).filter(\.$submissionID == "rebatch_a1").all()
            #expect(own.count == 1)
            #expect(own.first?.seed == "second-rebatch_a1")
            #expect(own.first?.completedAt == nil)
            #expect(own.first?.won == nil)
            let other = try await APIMatchResult.query(on: app.db).filter(\.$submissionID == "rebatch_b1").all()
            #expect(other.count == 1)
            #expect(other.first?.seed == "first-rebatch_b1")
            #expect(other.first?.completedAt != nil)
        }
    }

    // MARK: - The standings badges

    /// An authored `standing` / `matchesWon` badge is awarded from the
    /// standings the submission page loads, and never without them.
    @Test func aStandingBadgeIsAwardedFromTheLoadedStandings() {
        let podium = Achievement(
            id: "podium", name: "Podium", scope: .individual,
            conditions: [AchievementCondition(signal: .standing, comparator: .atMost, value: 3)],
            reward: AchievementReward(type: .badge, label: "Podium"))
        let streak = Achievement(
            id: "streak", name: "Streak", scope: .individual,
            conditions: [AchievementCondition(signal: .matchesWon, comparator: .atLeast, value: 2)],
            reward: AchievementReward(type: .badge, label: "Streak"))
        let props = TestProperties(
            language: nil, activity: ClassActivity(kind: .roundRobin), achievements: [podium, streak])
        let outcomes = [outcome("match", metric: 1)]
        #expect(earnedIndividualBadges(props: props, gradePercent: 100, outcomes: outcomes).isEmpty)
        let third = earnedIndividualBadges(
            props: props, gradePercent: 100, outcomes: outcomes, standings: (standing: 3, matchesWon: 1))
        #expect(third.map(\.id) == ["podium"])
        let leader = earnedIndividualBadges(
            props: props, gradePercent: 0, outcomes: outcomes, standings: (standing: 1, matchesWon: 5))
        #expect(leader.map(\.id) == ["podium", "streak"])
    }

    /// On an equal average score, more wins go first, and on equal wins too,
    /// more matches played. The rows are written directly, because a played
    /// round robin of three students cannot give two rows the same average
    /// and the same wins with a different number of matches. A batch 11
    /// hand application of the run-10 phantoms found that `a.wins > b.wins`
    /// to `<` and `a.played > b.played` to `<` survived.
    @Test func anEqualAverageRanksOnWinsThenOnMatchesPlayed() async throws {
        try await withTestApp { app in
            let fx = try await fixture(app, prefix: "keys", manifest: try robinManifest())
            let start = Date(timeIntervalSince1970: 1_700_000_000)
            func row(_ user: APIUser, _ index: Int, played: Int, wins: Int, draws: Int) async throws {
                try await APIActivityStanding(
                    testSetupID: fx.setupID, userID: try user.requireID(),
                    submissionID: "keys_\(index)", played: played, wins: wins, draws: draws,
                    losses: played - wins - draws, scoreSum: Double(wins) + Double(draws) / 2,
                    updatedAt: start.addingTimeInterval(Double(index)), groupID: nil
                ).save(on: app.db)
            }
            // All three average 0.5. B: 1 win of 4. A: 1 win of 2. C: no win.
            try await row(fx.a, 0, played: 2, wins: 1, draws: 0)
            try await row(fx.b, 1, played: 4, wins: 1, draws: 2)
            try await row(fx.c, 2, played: 2, wins: 0, draws: 2)
            let order = try await activityStandings(testSetupID: fx.setupID, on: app.db).map(\.userID)
            #expect(order == [try fx.b.requireID(), try fx.a.requireID(), try fx.c.requireID()])
        }
    }

    /// The history page loads a place only for a standings activity that
    /// authors an individual badge. The student has a standings row in each
    /// case below, so only the two-part `where` decides the result. A batch
    /// 11 mutation run left `== .standings` to `!=` (the badged activity
    /// loses its place) and the `&&` to `||` (a place loads with no badge to
    /// read it, or for a setup that is not a standings activity) alive.
    @Test func aPlaceLoadsOnlyForAStandingsActivityWithAnIndividualBadge() async throws {
        try await withTestApp { app in
            let fx = try await fixture(app, prefix: "place", manifest: try robinManifest())
            _ = try await arInsertSubmission(
                id: "place_b1", testSetupID: fx.setupID, userID: try fx.b.requireID(), on: app)
            let chosen = try await claim(app, fx: fx, user: fx.a, submissionID: "place_a1")
            try await recordActivityMatch(
                setup: try await requireTestSetup(fx.setupID, on: app.db), userID: try fx.a.requireID(),
                submissionID: "place_a1",
                outcomes: [outcome("match", metric: 1)],
                matches: chosen.map { report($0, submissionID: "place_a1", won: true, score: 1) },
                on: app.db)
            let aID = try fx.a.requireID()
            #expect(try await standing(app, fx: fx, user: fx.a) != nil)

            let podium = Achievement(
                id: "podium", name: "Podium", scope: .individual,
                conditions: [AchievementCondition(signal: .standing, comparator: .atMost, value: 3)],
                reward: AchievementReward(type: .badge, label: "Podium"))
            let unbadged = try #require(fx.setup.decodedManifest())
            var badged = unbadged
            badged.achievements.append(podium)
            let notAnActivity = TestProperties(language: nil, achievements: [podium])

            let loaded = try await standingsBySetupID(
                propsBySetupID: [fx.setupID: badged], userID: aID, on: app.db)
            #expect(loaded[fx.setupID]?.standing == 1)
            #expect(loaded[fx.setupID]?.matchesWon == 1)
            #expect(
                try await standingsBySetupID(
                    propsBySetupID: [fx.setupID: unbadged], userID: aID, on: app.db
                ).isEmpty)
            #expect(
                try await standingsBySetupID(
                    propsBySetupID: [fx.setupID: notAnActivity], userID: aID, on: app.db
                ).isEmpty)
        }
    }

    /// Only a `.student` in the setup's course gets a standings row: a staff
    /// validation run completes its rows and stands nowhere.
    @Test func staffNeverStandInTheStandings() async throws {
        try await withTestApp { app in
            let fx = try await fixture(app, prefix: "staff", manifest: try robinManifest())
            _ = try await arInsertSubmission(
                id: "staff_b1", testSetupID: fx.setupID, userID: try fx.b.requireID(), on: app)
            let ta = try await arInsertStudent(username: "staff_ta", on: app)
            let courseID = try await app.testCourseID(enrollmentMode: .auto)
            try await APICourseEnrollment(userID: try ta.requireID(), courseID: courseID, role: .ta).save(on: app.db)
            let run = try await arInsertSubmission(
                id: "staff_run", testSetupID: fx.setupID, userID: try ta.requireID(), on: app)
            let chosen = try await chooseClassmates(for: run, activity: fx.activity, on: app.db)
            for opponent in chosen {
                try await openMatch(
                    testSetupID: fx.setupID, submissionID: "staff_run", opponent: opponent,
                    seed: JobOpponent.matchSeed(submissionID: "staff_run", opponentIdentity: opponent.identity),
                    on: app.db)
            }
            try await recordActivityMatch(
                setup: try await requireTestSetup(fx.setupID, on: app.db), userID: try ta.requireID(),
                submissionID: "staff_run",
                outcomes: [outcome("match", metric: 1)],
                matches: chosen.map { report($0, submissionID: "staff_run", won: true, score: 1) }, on: app.db)
            #expect(try await standing(app, fx: fx, user: ta) == nil)
            #expect(try await winnerRecord(app, fx: fx) == nil)
        }
    }
}
