// Tests/APITests/Gamification/AvatarStoreTests.swift
//
// First-use materialization for the avatar spec and the per-course handle.
// The property that matters is that both are drawn ONCE and then stable: a
// student's bird and pseudonym changing between page loads would be worse than
// not having them (docs/student-avatars.md).

import Core
import Fluent
import Foundation
import Testing
import VaporTesting

@testable import APIServer

@Suite(.serialized) final class AvatarStoreTests {

    let app: Application

    init() async throws {
        self.app = try await makeTestApp(prefix: "chickadee-avatar")
    }

    // MARK: - Spec

    @Test func specIsDrawnOnFirstUseAndThenStable() async throws {
        try await withApp(app) { _ in
            let user = try await makeTestStudent(on: app, username: "av_spec")
            #expect(user.avatarSpecJSON == nil)

            let first = try await AvatarStore.ensureSpec(for: user, on: app.db)
            let stored = try #require(
                try await APIUser.find(user.id, on: app.db)?.avatarSpecJSON)
            #expect(AvatarStore.decode(stored) == first)

            // A second call must not redraw — a bird that changes on reload is
            // not an identity.
            let reloaded = try #require(try await APIUser.find(user.id, on: app.db))
            #expect(try await AvatarStore.ensureSpec(for: reloaded, on: app.db) == first)
        }
    }

    /// A stored spec that no longer decodes (a hand-edited row, a slot renamed)
    /// is redrawn rather than crashing the page it appears on.
    @Test func unreadableSpecIsRedrawnRatherThanThrown() async throws {
        try await withApp(app) { _ in
            let user = try await makeTestStudent(on: app, username: "av_spec_bad")
            user.avatarSpecJSON = "{\"cap\":\"chartreuse\"}"
            try await user.save(on: app.db)

            let spec = try await AvatarStore.ensureSpec(for: user, on: app.db)
            #expect(AvatarCap.allCases.contains(spec.cap))
            let stored = try #require(
                try await APIUser.find(user.id, on: app.db)?.avatarSpecJSON)
            #expect(AvatarStore.decode(stored) == spec)
        }
    }

    // MARK: - Handle

    @Test func handleIsGeneratedOnFirstUseAndThenStable() async throws {
        try await withApp(app) { _ in
            let course = try await makeTestCourse(on: app, code: "AVH1")
            let user = try await makeTestStudent(on: app, username: "av_handle")
            _ = try await makeTestEnrollment(
                on: app, userID: try user.requireID(), courseID: try course.requireID())

            let handle = try #require(
                try await AvatarStore.ensureHandle(for: user, on: app.db))
            #expect(AvatarHandle.isWellFormed(handle))

            let reloaded = try #require(try await APIUser.find(user.id, on: app.db))
            #expect(reloaded.avatarHandle == handle)
            #expect(try await AvatarStore.ensureHandle(for: reloaded, on: app.db) == handle)
        }
    }

    /// The handle names the bird, so no two birds share one, in a course or
    /// anywhere else.
    @Test func handlesAreDistinctAcrossBirds() async throws {
        try await withApp(app) { _ in
            var handles: Set<String> = []
            for index in 0..<12 {
                let user = try await makeTestStudent(on: app, username: "av_many_\(index)")
                let handle = try #require(try await AvatarStore.ensureHandle(for: user, on: app.db))
                #expect(!handles.contains(handle), "\(handle) issued twice")
                handles.insert(handle)
            }
            #expect(handles.count == 12)
        }
    }

    /// One bird, one handle: a student's two enrollments show the same name.
    @Test func aStudentHasOneHandleInEveryCourse() async throws {
        try await withApp(app) { _ in
            let first = try await makeTestCourse(on: app, code: "AVH3")
            let second = try await makeTestCourse(on: app, code: "AVH4")
            let user = try await makeTestStudent(on: app, username: "av_two_courses")
            let userID = try user.requireID()

            let a = try await makeTestEnrollment(on: app, userID: userID, courseID: try first.requireID())
            let b = try await makeTestEnrollment(on: app, userID: userID, courseID: try second.requireID())
            // Each enrollment reads its user fresh, as a course page does.
            let userA = try #require(try await APIUser.find(a.userID, on: app.db))
            let handleA = try #require(try await AvatarStore.ensureHandle(for: userA, on: app.db))
            let userB = try #require(try await APIUser.find(b.userID, on: app.db))
            let handleB = try #require(try await AvatarStore.ensureHandle(for: userB, on: app.db))
            #expect(handleA == handleB)
            #expect(try await APIUser.find(userID, on: app.db)?.avatarHandle == handleA)
        }
    }

    /// A handle from an earlier word list is kept: a list change must never
    /// rename a student (docs/student-avatars.md §3).
    @Test func handleFromAnEarlierListIsKept() async throws {
        try await withApp(app) { _ in
            let user = try await makeTestStudent(on: app, username: "av_stale")
            user.avatarHandle = "Sneaky Cedar"
            try await user.save(on: app.db)

            let handle = try await AvatarStore.ensureHandle(for: user, on: app.db)
            #expect(handle == "Sneaky Cedar")
            #expect(try await APIUser.find(user.id, on: app.db)?.avatarHandle == "Sneaky Cedar")
        }
    }

    /// A stored value of the wrong form (a hand-edited row) is redrawn.
    @Test(arguments: ["sneaky cedar", "Sneaky Cedar Grove Path", "Sneaky C3dar", ""])
    func malformedHandleIsRedrawn(stored: String) async throws {
        try await withApp(app) { _ in
            let user = try await makeTestStudent(on: app, username: "av_malformed")
            user.avatarHandle = stored
            try await user.save(on: app.db)

            let handle = try #require(try await AvatarStore.ensureHandle(for: user, on: app.db))
            #expect(handle != stored)
            #expect(AvatarHandle.isWellFormed(handle))
        }
    }

    /// The staff "Give new handle" action: a fresh draw from the current lists,
    /// never the old handle and never one another bird holds.
    @Test func redrawGivesANewCurrentHandle() async throws {
        try await withApp(app) { _ in
            let other = try await makeTestStudent(on: app, username: "av_redraw_other")
            let otherHandle = try #require(try await AvatarStore.ensureHandle(for: other, on: app.db))

            let user = try await makeTestStudent(on: app, username: "av_redraw")
            user.avatarHandle = "Quiet Cedar"
            try await user.save(on: app.db)

            let handle = try #require(try await AvatarStore.redrawHandle(for: user, on: app.db))
            #expect(handle != "Quiet Cedar")
            #expect(handle != otherHandle)
            #expect(AvatarHandle.isWellFormed(handle))
            #expect(try await APIUser.find(user.id, on: app.db)?.avatarHandle == handle)
        }
    }

    // MARK: - Lost races and reads (mutation batch 109)

    /// A spec save that fails returns the bird already stored, not the fresh
    /// draw: two requests show one bird. The stale copy has no spec, and
    /// another user's URL token makes a unique index refuse its write. A
    /// mutant that skipped the re-read returned the fresh draw.
    @Test func aSpecSaveThatFailsReturnsTheBirdAlreadyStored() async throws {
        try await withApp(app) { _ in
            let other = try await makeTestStudent(on: app, username: "av_spec_token_owner")
            let user = try await makeTestStudent(on: app, username: "av_spec_race")
            let stale = try #require(try await APIUser.find(user.id, on: app.db))
            let stored = try await AvatarStore.ensureSpec(for: user, on: app.db)

            stale.urlToken = other.urlToken
            #expect(try await AvatarStore.ensureSpec(for: stale, on: app.db) == stored)
        }
    }

    /// A handle save that fails returns the handle already stored, and puts it
    /// on the user. A mutant that returned nil there left the bird unnamed.
    @Test func aHandleSaveThatFailsReturnsTheHandleAlreadyStored() async throws {
        try await withApp(app) { _ in
            let other = try await makeTestStudent(on: app, username: "av_handle_token_owner")
            let user = try await makeTestStudent(on: app, username: "av_handle_race")
            let stale = try #require(try await APIUser.find(user.id, on: app.db))
            let stored = try #require(try await AvatarStore.ensureHandle(for: user, on: app.db))

            stale.urlToken = other.urlToken
            #expect(try await AvatarStore.ensureHandle(for: stale, taken: [], on: app.db) == stored)
            #expect(stale.avatarHandle == stored)
        }
    }

    /// `handles(for:)` reads the asked users only, and a user with no handle
    /// has no entry. A mutant without the ID filter returned every handle.
    @Test func storedHandlesAreReadForTheAskedUsersOnly() async throws {
        try await withApp(app) { _ in
            let named = try await makeTestStudent(on: app, username: "av_read_named")
            let unasked = try await makeTestStudent(on: app, username: "av_read_unasked")
            let unnamed = try await makeTestStudent(on: app, username: "av_read_unnamed")
            let handle = try #require(try await AvatarStore.ensureHandle(for: named, on: app.db))
            _ = try #require(try await AvatarStore.ensureHandle(for: unasked, on: app.db))

            let read = try await AvatarStore.handles(
                for: [try named.requireID(), try unnamed.requireID()], on: app.db)
            #expect(read == [try named.requireID(): handle])
            #expect(try await AvatarStore.handles(for: [], on: app.db).isEmpty)
        }
    }

    /// A redraw that loses one race tries again with that handle excluded.
    /// Each round leaves two handles free: one that another bird holds and one
    /// that is really free. The draw is random, so a round without the retry,
    /// or a retry that can draw the held handle again, fails only some of the
    /// time; 40 rounds make a miss unlikely (below 1 in 100 for the weaker
    /// mutant). The correct code passes every round.
    @Test func aRedrawRetriesAfterALostRace() async throws {
        try await withApp(app) { _ in
            let all = AvatarHandle.allHandles
            let held = try #require(all.min())
            let holder = try await makeTestStudent(on: app, username: "av_retry_holder")
            holder.avatarHandle = held
            try await holder.save(on: app.db)
            let user = try await makeTestStudent(on: app, username: "av_retry")

            for free in all.sorted().dropFirst().prefix(40) {
                var taken = all
                taken.remove(held)
                taken.remove(free)
                #expect(try await AvatarStore.redrawHandle(for: user, taken: taken, on: app.db) == free)
            }
        }
    }

    /// A handle is free for a bird unless another bird holds it: the bird's
    /// own handle is free for it, and a bird without a handle holds nothing.
    @Test func aHandleIsFreeUnlessAnotherBirdHoldsIt() async throws {
        try await withApp(app) { _ in
            let owner = try await makeTestStudent(on: app, username: "av_free_owner")
            let other = try await makeTestStudent(on: app, username: "av_free_other")
            _ = try await makeTestStudent(on: app, username: "av_free_bare")
            let handle = try #require(try await AvatarStore.ensureHandle(for: owner, on: app.db))
            let unused = try #require(AvatarHandle.allHandles.sorted().first { $0 != handle })

            #expect(try await AvatarStore.isHandleFree(handle, for: try owner.requireID(), on: app.db))
            #expect(try await !AvatarStore.isHandleFree(handle, for: try other.requireID(), on: app.db))
            #expect(try await AvatarStore.isHandleFree(unused, for: try other.requireID(), on: app.db))
        }
    }

    /// `courseStaff(among:)` names only the asked users that are staff.
    @Test func courseStaffNamesOnlyTheAskedUsers() async throws {
        try await withApp(app) { _ in
            let course = try await makeTestCourse(on: app, code: "AVSTAFF")
            let first = try await makeTestStudent(on: app, username: "av_staff_first")
            let second = try await makeTestStudent(on: app, username: "av_staff_second")
            for user in [first, second] {
                _ = try await makeTestEnrollment(
                    on: app, userID: try user.requireID(), courseID: try course.requireID(), role: .ta)
            }

            let firstID = try first.requireID()
            #expect(try await AvatarStore.courseStaff(among: [firstID], on: app.db) == [firstID])
            #expect(try await AvatarStore.courseStaff(among: [], on: app.db).isEmpty)
        }
    }

    /// The roster cell is the stored bird at roster size, decorative, with the
    /// staff ring that the caller asks for.
    @Test(arguments: [true, false])
    func theRosterAvatarIsTheStoredBirdAtRosterSize(isStaff: Bool) async throws {
        try await withApp(app) { _ in
            let user = try await makeTestStudent(on: app, username: "av_roster")
            let spec = try await AvatarStore.ensureSpec(for: user, on: app.db)

            let avatar = try await AvatarStore.rosterAvatar(for: user, isStaff: isStaff, on: app.db)
            #expect(
                avatar == AvatarPresentation(for: spec, size: .roster, accessibility: .decorative, isStaff: isStaff))
        }
    }

}
