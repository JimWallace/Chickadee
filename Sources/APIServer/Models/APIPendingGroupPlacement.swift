// APIServer/Models/APIPendingGroupPlacement.swift
//
// The LEARN group of a student who has not signed in yet (docs/lab-groups.md,
// "Pending students"). A pending student is a pre-enrolment
// (`APIPreEnrollment`), not a user, so they cannot be a member: this row
// records only where LEARN puts them, so the Groups and Students tabs can show
// it and the first sign-in can place them there. The LEARN group sync writes
// these rows for a synced set; nothing else does. The unique key (set,
// pre-enrolment) keeps one lab per pending student per set. A row follows its
// pre-enrolment, its set and its group on delete, so a sign-in, a removed
// pre-enrolment or a deleted set leaves nothing behind.

import Fluent
import Vapor

final class APIPendingGroupPlacement: Model, Content, @unchecked Sendable {
    // @unchecked Sendable: mutated only within Vapor's request context.
    static let schema = "pending_group_placements"

    @ID(key: .id)
    var id: UUID?

    @Field(key: "pre_enrollment_id")
    var preEnrollmentID: UUID

    @Field(key: "set_id")
    var setID: UUID

    @Field(key: "group_id")
    var groupID: UUID

    @Timestamp(key: "created_at", on: .create)
    var createdAt: Date?

    init() {}

    init(id: UUID? = nil, preEnrollmentID: UUID, setID: UUID, groupID: UUID) {
        self.id = id
        self.preEnrollmentID = preEnrollmentID
        self.setID = setID
        self.groupID = groupID
    }
}
