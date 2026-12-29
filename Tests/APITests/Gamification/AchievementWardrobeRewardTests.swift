// Tests/APITests/Gamification/AchievementWardrobeRewardTests.swift
//
// A wardrobe item as an assignment achievement's reward
// (docs/achievement-rewards.md, decision 4, slice S2): the editor's validator
// accepts it on an individual row only and only for a grantable item, the
// result page grants it once with the achievement's name, the account page
// says how it was earned, and a student who already holds the item earns
// nothing new.

import Core
import Fluent
import Foundation
import Testing
import VaporTesting

@testable import APIServer

@Suite(.serialized) struct AchievementWardrobeRewardTests {

    private static let paintedID = "painted_tile"
    private static let paintedName = "Painted a tile"

    /// A manifest whose one curated achievement grants the cross-fade ring
    /// for any graded submission.
    private static let manifest = """
        {"schemaVersion":1,"requiredFiles":[],"testSuites":[{"tier":"public","script":"test.sh"}],\
        "timeLimitSeconds":10,"builtInAchievementsSeeded":true,"achievements":[{"id":"\(paintedID)",\
        "name":"\(paintedName)","scope":"individual","conditions":[],"match":"all",\
        "reward":{"type":"wardrobe","label":"\(paintedName)","item":"border.crossfade"}}]}
        """

    private func gradeSubmission(id: String, setupID: String, on app: Application) async throws {
        let student = try await wrStudentUser(on: app)
        try await wrEnrollUser(student, on: app)
        if try await APITestSetup.find(setupID, on: app.db) == nil {
            try await wrInsertSetup(id: setupID, manifest: Self.manifest, on: app)
            try await wrInsertAssignment(testSetupID: setupID, title: "Paint", isOpen: true, on: app)
        }
        try await wrInsertSubmission(id: id, testSetupID: setupID, userID: student.requireID(), on: app)
        try await wrInsertResult(
            submissionID: id, outcomes: [wrMakeOutcome(name: "test.sh", tier: .pub, status: .pass)], on: app)
    }

    private func row(_ fields: (inout AchievementRow) -> Void) -> AchievementRow {
        var row = AchievementRow(name: Self.paintedName, scope: "individual", conditions: [])
        fields(&row)
        return row
    }

    // MARK: - The validator

    @Test func anIndividualRowGrantsAGrantableItem() throws {
        let achievement = try AchievementsEditing.achievement(
            from: row {
                $0.rewardType = "wardrobe"
                $0.rewardItem = WardrobeItem.crossFadeRing.rawValue
            })
        #expect(achievement.reward.type == .wardrobe)
        #expect(achievement.reward.wardrobeItem == .crossFadeRing)
        // Hidden until earned: it is never a badge.
        #expect(!achievement.isAuthorableIndividualBadge)
        #expect(!achievement.isPerSubmissionBadge)
        // The row reads back as it was written.
        let back = AchievementsEditing.row(from: achievement)
        #expect(back.rewardType == "wardrobe")
        #expect(back.rewardItem == "border.crossfade")
    }

    @Test(arguments: [nil, "", "border.twotone", "border.quantumcats", "border.nothing"])
    func anItemThatIsNotGrantableIsRefused(item: String?) {
        #expect(throws: AppError.self) {
            try AchievementsEditing.achievement(
                from: row {
                    $0.rewardType = "wardrobe"
                    $0.rewardItem = item
                })
        }
    }

    @Test func aRecordAndAClassGoalCannotGrantAnItem() {
        #expect(throws: AppError.self) {
            try AchievementsEditing.achievement(
                from: row {
                    $0.scope = "record"
                    $0.recordDimension = "firstToSolve"
                    $0.rewardType = "wardrobe"
                    $0.rewardItem = "border.crossfade"
                })
        }
        #expect(throws: AppError.self) {
            try AchievementsEditing.achievement(
                from: row {
                    $0.scope = "classWide"
                    $0.classPercent = 80
                    $0.rewardType = "wardrobe"
                    $0.rewardItem = "border.crossfade"
                })
        }
    }

    @Test func aCourseAchievementCannotGrantAnItem() {
        #expect(throws: AppError.self) {
            try AchievementsEditing.achievement(
                from: row {
                    $0.conditions = [ConditionRow(signal: "assignmentsGraded", comparator: "atLeast", value: 1)]
                    $0.rewardType = "wardrobe"
                    $0.rewardItem = "border.crossfade"
                }, at: .course)
        }
    }

    @Test func anUnknownRewardTypeIsRefusedAndTheScopesOwnIsIgnored() throws {
        #expect(throws: AppError.self) {
            try AchievementsEditing.achievement(from: row { $0.rewardType = "trophy" })
        }
        let badge = try AchievementsEditing.achievement(from: row { $0.rewardType = "badge" })
        #expect(badge.reward.type == .badge)
        let record = try AchievementsEditing.achievement(
            from: row {
                $0.scope = "record"
                $0.recordDimension = "fastest"
                $0.rewardType = "title"
            })
        #expect(record.reward.type == .title)
    }

    /// A hand-authored manifest naming an item no achievement may grant is
    /// refused on save, so it cannot sit there granting nothing.
    @Test func aManifestNamingARuleItemIsRefusedOnSave() {
        let achievement = Achievement(
            id: "x", name: "X", scope: .individual,
            reward: AchievementReward(type: .wardrobe, label: "X", item: WardrobeItem.twoToneRing.rawValue))
        #expect(throws: AppError.self) {
            try AchievementsEditing.validate([achievement], againstManifest: Self.manifest)
        }
    }

    // MARK: - The grant

    @Test func theResultPageGrantsTheItemOnceWithTheAchievementsName() async throws {
        try await withTestApp { app in
            let cookie = try await wrLoginAsStudent(on: app)
            try await gradeSubmission(id: "awr_s1", setupID: "awr_a", on: app)

            let html = try await getHTML("/submissions/awr_s1", cookie: cookie, on: app)
            #expect(html.contains(#"id="earned-toast""#))
            #expect(html.contains("Cross-fade"))
            #expect(html.contains("Earned for “\(Self.paintedName)”."))

            let student = try await wrStudentUser(on: app)
            let userID = try student.requireID()
            let unlock = try #require(
                try await APIWardrobeUnlock.query(on: app.db)
                    .filter(\.$userID == userID)
                    .filter(\.$item == WardrobeItem.crossFadeRing.rawValue)
                    .first())
            #expect(unlock.label == Self.paintedName)
            #expect(unlock.source == "achievement:assignment:awr_a:\(Self.paintedID)")
            let awards = try await AchievementAwardStore.awards(for: userID, on: app.db)
            #expect(awards.map(\.achievementID).contains(Self.paintedID))

            // A grant happens once, so a reload grants nothing new.
            let again = try await getHTML("/submissions/awr_s1", cookie: cookie, on: app)
            #expect(!again.contains("Earned for “\(Self.paintedName)”."))
            let count = try await APIWardrobeUnlock.query(on: app.db)
                .filter(\.$userID == userID)
                .filter(\.$item == WardrobeItem.crossFadeRing.rawValue)
                .count()
            #expect(count == 1)

            // The account page offers the ring and says how it was earned.
            let account = try await getHTML("/account", cookie: cookie, on: app)
            #expect(account.contains(#"name="border" value="crossfade""#))
            #expect(account.contains("Cross-fade: earned for “\(Self.paintedName)”."))
        }
    }

    @Test func aStudentWhoHoldsTheItemEarnsNothingNew() async throws {
        try await withTestApp { app in
            let cookie = try await wrLoginAsStudent(on: app)
            let student = try await wrStudentUser(on: app)
            try await APIWardrobeUnlock(
                userID: student.requireID(), item: .crossFadeRing, source: "achievement:assignment:other:x",
                label: "Elsewhere"
            ).save(on: app.db)
            try await gradeSubmission(id: "awr_s2", setupID: "awr_b", on: app)

            let html = try await getHTML("/submissions/awr_s2", cookie: cookie, on: app)
            #expect(!html.contains("Earned for “\(Self.paintedName)”."))
            let unlocks = try await APIWardrobeUnlock.query(on: app.db)
                .filter(\.$userID == student.requireID())
                .filter(\.$item == WardrobeItem.crossFadeRing.rawValue)
                .all()
            #expect(unlocks.map(\.label) == ["Elsewhere"])
        }
    }

    /// The store: two grants of one achievement write one award and one item.
    @Test func twoGrantsWriteOneRow() async throws {
        try await withTestApp { app in
            _ = try await wrLoginAsStudent(on: app)
            let student = try await wrStudentUser(on: app)
            let userID = try student.requireID()
            let achievement = Achievement(
                id: Self.paintedID, name: Self.paintedName, scope: .individual,
                reward: AchievementReward(
                    type: .wardrobe, label: Self.paintedName, item: WardrobeItem.spectrumRing.rawValue))
            let first = try await AchievementAwardStore.grantWardrobeRewards(
                [achievement], testSetupID: "awr_c", submissionID: "s1", earnedBy: userID, on: app.db)
            let second = try await AchievementAwardStore.grantWardrobeRewards(
                [achievement], testSetupID: "awr_c", submissionID: "s2", earnedBy: userID, on: app.db)
            #expect(first == [AchievementAwardStore.GrantedItem(item: .spectrumRing, label: Self.paintedName)])
            #expect(second.isEmpty)
            #expect(try await AchievementAwardStore.awards(for: userID, on: app.db).count == 1)
            #expect(
                try await WardrobeUnlockStore.grantLabels(for: userID, on: app.db) == [.spectrumRing: Self.paintedName])
        }
    }

    // MARK: - Which achievements one submission earns

    private static func wardrobe(
        _ id: String, scope: AchievementScope = .individual, item: WardrobeItem? = .crossFadeRing,
        _ conditions: [AchievementCondition] = []
    ) -> Achievement {
        Achievement(
            id: id, name: id, scope: scope, conditions: conditions,
            reward: item.map { AchievementReward(type: .wardrobe, label: id, item: $0.rawValue) }
                ?? AchievementReward(type: .badge, label: id))
    }

    /// Only an individual achievement whose reward is an item and whose
    /// conditions the submission meets is earned. The standings and the
    /// grade of the attempt before reach the conditions too.
    @Test func earnedRewardsAreTheIndividualItemAchievementsThatTheSubmissionMeets() {
        let props = TestProperties(
            testSuites: [], language: nil,
            achievements: [
                Self.wardrobe("met", [AchievementCondition(signal: .grade, comparator: .atLeast, value: 50)]),
                Self.wardrobe("badge", item: nil),
                Self.wardrobe("class", scope: .classWide),
                Self.wardrobe("unmet", [AchievementCondition(signal: .grade, comparator: .atLeast, value: 90)]),
                Self.wardrobe("first", [AchievementCondition(signal: .standing, comparator: .atMost, value: 1)]),
                Self.wardrobe(
                    "jump", [AchievementCondition(signal: .gradeJumpPercent, comparator: .atLeast, value: 20)]),
            ])
        let context = BadgeContext(attemptNumber: 2, gradePercent: 80, executionTimeMs: 100, priorGradePercent: 50)

        let earned = earnedWardrobeRewards(context, props: props, standings: (standing: 1, matchesWon: 3))
        #expect(earned.map(\.id) == ["met", "first", "jump"])
        #expect(earnedWardrobeRewards(context, props: props).map(\.id) == ["met", "jump"], "no standings, no place")
        #expect(earnedWardrobeRewards(context, props: nil).isEmpty)
    }

    /// The award is stored for this student and this test setup, with the
    /// submission, the name and the detail. An award of the same achievement
    /// on another setup, or to another student, does not count as this one.
    @Test func aGrantStoresTheAwardOfThisStudentAndSetup() async throws {
        try await withTestApp { app in
            let userID = try await makeTestStudent(on: app, username: "awr_ada").requireID()
            let otherID = try await makeTestStudent(on: app, username: "awr_alan").requireID()
            for (user, owner) in [(userID, "awr_other"), (otherID, "awr_d")] {
                try await APIAchievementAward(
                    userID: user, level: .assignment, ownerID: owner, achievementID: Self.paintedID,
                    submissionID: "old", label: Self.paintedName, detail: nil
                ).create(on: app.db)
            }
            let achievement = Achievement(
                id: Self.paintedID, name: Self.paintedName, detail: "Any graded submission", scope: .individual,
                reward: AchievementReward(
                    type: .wardrobe, label: Self.paintedName, item: WardrobeItem.crossFadeRing.rawValue))

            try await AchievementAwardStore.grantWardrobeRewards(
                [achievement], testSetupID: "awr_d", submissionID: "awr_s4", earnedBy: userID, on: app.db)

            let award = try #require(
                try await APIAchievementAward.query(on: app.db)
                    .filter(\.$userID == userID)
                    .filter(\.$ownerID == "awr_d")
                    .first())
            #expect(award.achievementID == Self.paintedID)
            #expect(award.level == AchievementLevel.assignment.rawValue)
            #expect(award.submissionID == "awr_s4")
            #expect(award.label == Self.paintedName)
            #expect(award.detail == "Any graded submission")
        }
    }

    /// A student who holds the item earns the award all the same, and each
    /// achievement of one grant gives its own item.
    @Test func aHeldItemStillEarnsTheAwardAndEachAchievementGivesItsItem() async throws {
        try await withTestApp { app in
            let userID = try await makeTestStudent(on: app, username: "awr_grace").requireID()
            try await APIWardrobeUnlock(
                userID: userID, item: .crossFadeRing, source: "achievement:assignment:other:x", label: "Elsewhere"
            ).create(on: app.db)
            let held = Self.wardrobe("held", item: .crossFadeRing)
            let new = Self.wardrobe("new", item: .spectrumRing)

            let granted = try await AchievementAwardStore.grantWardrobeRewards(
                [held, new], testSetupID: "awr_e", submissionID: "awr_s5", earnedBy: userID, on: app.db)

            #expect(granted == [AchievementAwardStore.GrantedItem(item: .spectrumRing, label: "new")])
            let awards = try await AchievementAwardStore.awards(for: userID, on: app.db)
            #expect(Set(awards.map(\.achievementID)) == ["held", "new"])
            #expect(
                try await WardrobeUnlockStore.grantLabels(for: userID, on: app.db)
                    == [.crossFadeRing: "Elsewhere", .spectrumRing: "new"])
        }
    }
}
