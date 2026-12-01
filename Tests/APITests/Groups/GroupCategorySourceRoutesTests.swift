// Tests/APITests/Groups/GroupCategorySourceRoutesTests.swift
//
// The Groups tab's LEARN source picker (docs/lab-groups.md, "The source
// picker"): "Read from LEARN" lists the course's Sections and its LEARN group
// categories; choosing a category reads its groups at once, keeps the set's
// name, and re-reads it on "Sync now"; a category LEARN no longer lists is
// refused; a failed first read puts the set back as it was; and a TA may not
// open the picker. LEARN is a stubbed `app.client` that answers org unit 900:
// one group category (UW's QUEST lab category) holding one lab, and the
// classlist.

import Core
import Fluent
import Foundation
import NIOCore
import Testing
import Vapor
import VaporTesting

@testable import APIServer

/// A `Client` stub that answers each request with the body of the first route
/// its path contains, and 404 for any other path.
private final class CategoryLearnStub: Client, Sendable {
    let eventLoop: any EventLoop
    let routes: [(path: String, body: String)]

    init(eventLoop: any EventLoop, routes: [(path: String, body: String)]) {
        self.eventLoop = eventLoop
        self.routes = routes
    }

    func delegating(to eventLoop: any EventLoop) -> any Client {
        CategoryLearnStub(eventLoop: eventLoop, routes: routes)
    }

    func send(_ request: ClientRequest) -> EventLoopFuture<ClientResponse> {
        guard let route = routes.first(where: { request.url.string.contains($0.path) }) else {
            return eventLoop.makeSucceededFuture(ClientResponse(status: .notFound, headers: [:], body: nil))
        }
        let headers = HTTPHeaders([("Content-Type", "application/json")])
        return eventLoop.makeSucceededFuture(
            ClientResponse(status: .ok, headers: headers, body: ByteBuffer(string: route.body)))
    }
}

@Suite struct GroupCategorySourceRoutesTests {

    private static let credentials = BrightSpaceAppCredentials(
        baseURL: "https://learn.test", appID: "a", appKey: "k", debounceSecs: 90)

    private static let categoryName = "HLTH230_jrwallac_1271_LAB"

    /// LEARN for org unit 900: category 44 holds lab group 9101, whose one
    /// member is D2L user 501, the classlist's `gcat_ada`. The groups route
    /// comes before the category list, whose path it contains.
    private static let routes: [(path: String, body: String)] = [
        (
            "/900/groupcategories/44/groups/",
            #"[{"GroupId": 9101, "Name": "1271-HLTH.230.101.1.LAB", "Code": "", "Description": {"Text": "", "Html": ""}, "Enrollments": [501]}]"#
        ),
        (
            "/900/groupcategories/",
            #"[{"GroupCategoryId": 44, "Name": "HLTH230_jrwallac_1271_LAB", "Description": {"Text": "", "Html": ""}}]"#
        ),
        (
            "/900/classlist/paged/",
            #"{"Objects": [{"Identifier": "501", "Username": "gcat_ada", "OrgDefinedId": null}], "Next": null}"#
        ),
    ]

    /// Connects the deployment to the stubbed LEARN and links the shared
    /// course to `orgUnit`. Returns the course.
    private func connect(_ app: Application, orgUnit: String = "900") async throws -> APICourse {
        app.brightSpaceAppCredentials = Self.credentials
        app.brightSpaceSyncConfig = BrightSpaceSyncConfig(app: Self.credentials, userID: "svc", userKey: "svc-key")
        let routes = Self.routes
        app.clients.use { app in CategoryLearnStub(eventLoop: app.eventLoopGroup.next(), routes: routes) }
        let courseID = try await app.testCourseID(enrollmentMode: .auto)
        let course = try #require(try await APICourse.find(courseID, on: app.db))
        course.brightspaceOrgUnitID = orgUnit
        try await course.save(on: app.db)
        let ada = try await arInsertStudent(username: "gcat_ada", on: app)
        try await arEnrollStudentInTestCourse(ada, on: app)
        return course
    }

    private func post(
        _ path: String, fields: [String: String], cookie: String, on app: Application
    ) async throws -> (status: HTTPStatus, location: String?, body: String) {
        let (token, boundCookie) = try await csrfFields(for: "/instructor/groups", cookie: cookie, on: app)
        var result: (HTTPStatus, String?, String) = (.ok, nil, "")
        try await app.asyncTest(
            .POST, path,
            beforeRequest: { req in
                req.headers.add(name: .cookie, value: boundCookie)
                try req.content.encode(fields.merging(["_csrf": token]) { first, _ in first }, as: .urlEncodedForm)
            },
            afterResponse: { res in
                result = (res.status, res.headers.first(name: .location), res.body.string)
            })
        return result
    }

    private func labSet(_ course: APICourse, on app: Application) async throws -> APICourseGroupSet? {
        try await CourseGroupStore.sets(courseID: try course.requireID(), on: app.db).first
    }

    @Test func thePickerListsTheSectionsAndEachGroupCategory() async throws {
        try await withTestApp { app in
            let course = try await connect(app)
            let cookie = try await arLoginAsInstructor(on: app)

            let html = try await getHTML("/instructor/groups/learn-source", cookie: cookie, on: app)
            #expect(html.contains("LEARN Sections"))
            #expect(html.contains("Group category: \(Self.categoryName)"))
            #expect(html.contains(#"value="learnGroups:44""#))
            #expect(try await labSet(course, on: app) == nil, "opening the picker changes nothing")
        }
    }

    @Test func choosingACategoryReadsItsGroupsAndKeepsTheSetName() async throws {
        try await withTestApp { app in
            let course = try await connect(app)
            let cookie = try await arLoginAsInstructor(on: app)
            _ = try await CourseGroupStore.createSet(courseID: try course.requireID(), name: "Labs", on: app.db)

            let response = try await post(
                "/instructor/groups/source", fields: ["source": "learnGroups:44"], cookie: cookie, on: app)
            #expect(response.status == .seeOther)
            #expect(response.location == "/instructor/groups?notice=learn")

            let set = try #require(try await labSet(course, on: app))
            #expect(set.source == .learnGroups)
            #expect(set.externalID == "44")
            #expect(set.name == "Labs")
            let groups = try await CourseGroupStore.groups(inSet: try set.requireID(), on: app.db)
            #expect(groups.map(\.name) == ["1271-HLTH.230.101.1.LAB"])
            let ada = try #require(try await APIUser.query(on: app.db).filter(\.$username == "gcat_ada").first())
            let members = try await CourseGroupStore.groupIDsByUser(inSet: try set.requireID(), on: app.db)
            #expect(members[try ada.requireID()] == groups.first?.id)

            let html = try await getHTML("/instructor/groups", cookie: cookie, on: app)
            #expect(html.contains("Read from a LEARN group category"))
            #expect(html.contains("Change source"))

            let picker = try await getHTML("/instructor/groups/learn-source", cookie: cookie, on: app)
            let radio = try #require(picker.range(of: #"value="learnGroups:44""#), "the category's radio")
            let radioTag = picker[radio.upperBound...].prefix { $0 != ">" }
            #expect(radioTag.contains("checked"), "the current source is checked")
        }
    }

    @Test func syncNowReadsTheCategoryAgain() async throws {
        try await withTestApp { app in
            let course = try await connect(app)
            let cookie = try await arLoginAsInstructor(on: app)
            try await CourseGroupStore.setSource(
                .learnGroups, externalID: "44", courseID: try course.requireID(), on: app.db)

            let response = try await post("/instructor/groups/sync", fields: [:], cookie: cookie, on: app)
            #expect(response.location == "/instructor/groups?notice=learn")
            let set = try #require(try await labSet(course, on: app))
            #expect(
                try await CourseGroupStore.groups(inSet: try set.requireID(), on: app.db).map(\.name)
                    == ["1271-HLTH.230.101.1.LAB"])
        }
    }

    @Test func aCategoryLearnDoesNotListIsRefused() async throws {
        try await withTestApp { app in
            let course = try await connect(app)
            let cookie = try await arLoginAsInstructor(on: app)

            let response = try await post(
                "/instructor/groups/source", fields: ["source": "learnGroups:999"], cookie: cookie, on: app)
            #expect(response.status == .ok)
            #expect(response.body.contains("LEARN no longer lists that group category."))
            #expect(try await labSet(course, on: app) == nil)
        }
    }

    @Test func aFailedFirstReadPutsTheManualSetBack() async throws {
        try await withTestApp { app in
            // LEARN answers nothing for org unit 901, so the categories cannot be read.
            let course = try await connect(app, orgUnit: "901")
            let cookie = try await arLoginAsInstructor(on: app)
            let made = try await CourseGroupStore.createSet(courseID: try course.requireID(), name: "Labs", on: app.db)

            let response = try await post(
                "/instructor/groups/source", fields: ["source": "learnGroups:44"], cookie: cookie, on: app)
            #expect(response.body.contains("could not be read from LEARN"))
            let kept = try #require(try await APICourseGroupSet.find(made.id, on: app.db))
            #expect(kept.source == .manual)
            #expect(kept.name == "Labs")
            #expect(kept.externalID == nil)
        }
    }

    @Test func aTAMayNotOpenThePicker() async throws {
        try await withTestApp { app in
            _ = try await connect(app)
            let cookie = try await loginAsCourseTA("gcat_ta", on: app)

            var status: HTTPStatus = .ok
            try await app.asyncTest(
                .GET, "/instructor/groups/learn-source",
                beforeRequest: { req in req.headers.add(name: .cookie, value: cookie) },
                afterResponse: { res in status = res.status })
            #expect(status == .forbidden)
        }
    }
}
