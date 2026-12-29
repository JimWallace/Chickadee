// Tests/APITests/Pages/ClassGoalViewsTests.swift
//
// `classGoalViews` builds the rows of the "Achievements" section on the
// student submission page from the class goals and their snapshots. A goal
// with no snapshot shows no progress. A union goal and a class corpus goal
// each show their own coverage number, and a grade goal shows none. The
// reward label counts points, with the singular for one point.

import Core
import Foundation
import Testing

@testable import APIServer

@Suite struct ClassGoalViewsTests {

    private func goal(
        _ id: String, points: Int?, label: String = "Class bonus", union: Bool = false
    ) -> Achievement {
        Achievement(
            id: id, name: "Goal \(id)", detail: "how to earn \(id)", scope: .classWide,
            conditions: union ? [AchievementCondition(signal: .itemsCovered, comparator: .atLeast, value: 1)] : [],
            reward: AchievementReward(type: .points, label: label, points: points), classFraction: 0.8)
    }

    private func snapshot(
        _ id: String, progress: Double, meeting: Int = 3, denominator: Int = 10, locked: Bool = false,
        itemsCovered: Int? = nil, itemsRequired: Int? = nil,
        coveragePercent: Double? = nil, coverageRequired: Double? = nil
    ) -> APIAchievementResult {
        APIAchievementResult(
            testSetupID: "setup", achievementID: id, studentsMeeting: meeting, denominator: denominator,
            progress: progress, locked: locked, evaluatedAt: Date(timeIntervalSince1970: 0),
            itemsCovered: itemsCovered, itemsRequired: itemsRequired,
            coveragePercent: coveragePercent, coverageRequired: coverageRequired)
    }

    @Test func aGoalWithNoSnapshotShowsNoProgress() throws {
        let views = classGoalViews(goals: [goal("a", points: 2)], snapshots: [:])
        let view = try #require(views.first)
        #expect(view.name == "Goal a")
        #expect(view.detail == "how to earn a")
        #expect(view.rewardLabel == "+2 pts")
        #expect(view.progressPercent == 0)
        #expect(view.studentsMeeting == 0)
        #expect(view.denominator == 0)
        #expect(view.studentsLabel == "students")
        #expect(view.coverageSummary == nil)
        #expect(!view.met)
        #expect(!view.locked)
    }

    @Test func theRewardLabelCountsPointsOrFallsBackToTheLabel() {
        let views = classGoalViews(
            goals: [goal("one", points: 1), goal("three", points: 3), goal("none", points: nil, label: "Bragging")],
            snapshots: [:])
        #expect(views.map(\.rewardLabel) == ["+1 pt", "+3 pts", "Bragging"])
    }

    @Test func progressRoundsToAPercentAndMeetsTheGoalAtOne() {
        let goals = [goal("half", points: 1), goal("most", points: 1), goal("done", points: 1)]
        let views = classGoalViews(
            goals: goals,
            snapshots: [
                "half": snapshot("half", progress: 0.506),
                "most": snapshot("most", progress: 0.999, locked: true),
                "done": snapshot("done", progress: 1, meeting: 8, denominator: 10),
            ])
        #expect(views.map(\.progressPercent) == [51, 100, 100])
        #expect(views.map(\.met) == [false, false, true], "a rounded 100% is not met until progress reaches 1")
        #expect(views.map(\.locked) == [false, true, false])
        #expect(views[2].studentsMeeting == 8)
        #expect(views[2].denominator == 10)
    }

    @Test func aUnionGoalCountsItemsFoundAndStudentsContributing() throws {
        let views = classGoalViews(
            goals: [goal("hunt", points: 2, union: true)],
            snapshots: ["hunt": snapshot("hunt", progress: 0.6, itemsCovered: 9, itemsRequired: 15)])
        let view = try #require(views.first)
        #expect(view.coverageSummary == "9 / 15 items found")
        #expect(view.studentsLabel == "students contributing")
    }

    @Test func aCorpusGoalShowsItsCoveragePercentages() throws {
        let views = classGoalViews(
            goals: [goal("corpus", points: 2)],
            snapshots: ["corpus": snapshot("corpus", progress: 0.4, coveragePercent: 61.6, coverageRequired: 80)])
        #expect(try #require(views.first).coverageSummary == "62% / 80% covered")
    }

    /// Half a pair of numbers is no number: the summary needs both halves.
    @Test func aSnapshotWithHalfACoveragePairShowsNoSummary() {
        let views = classGoalViews(
            goals: [goal("a", points: 1), goal("b", points: 1)],
            snapshots: [
                "a": snapshot("a", progress: 0.2, itemsCovered: 4),
                "b": snapshot("b", progress: 0.2, coveragePercent: 50),
            ])
        #expect(views.map(\.coverageSummary) == [nil, nil])
    }
}
