// APIServer/Migrations/CreatePendingGroupPlacements.swift
//
// Where LEARN puts each student who has not signed in yet
// (`APIPendingGroupPlacement`, docs/lab-groups.md "Pending students"). One row
// per (set, pre-enrolment), held by the unique key. The queries: every row of
// a set (the Groups and Students tabs, and the sync's replace), the rows of
// one pre-enrolment (the first sign-in), and the rows of one group (a removed
// group drops its rows). The unique key leads with the set, and each of the
// other two has its own index, so every foreign key has a leading index.
//
// Every key cascades. The table holds at most one row per pending student per
// set, and a row goes when its pre-enrolment does, so it needs no reaper.

import Fluent
import SQLKit

struct CreatePendingGroupPlacements: ChickadeeMigration {
    func prepare(on database: any Database) async throws {
        try await database.schema(APIPendingGroupPlacement.schema)
            .id()
            .field(
                "pre_enrollment_id", .uuid, .required,
                .references(APIPreEnrollment.schema, "id", onDelete: .cascade)
            )
            .field(
                "set_id", .uuid, .required,
                .references(APICourseGroupSet.schema, "id", onDelete: .cascade)
            )
            .field(
                "group_id", .uuid, .required,
                .references(APICourseGroup.schema, "id", onDelete: .cascade)
            )
            .field("created_at", .datetime)
            .unique(on: "set_id", "pre_enrollment_id")
            .create()

        guard let sql = database as? (any SQLDatabase) else { return }
        try await sql.raw(
            """
            CREATE INDEX IF NOT EXISTS idx_pending_group_placements_pre_enrollment \
            ON pending_group_placements(pre_enrollment_id)
            """
        ).run()
        try await sql.raw(
            "CREATE INDEX IF NOT EXISTS idx_pending_group_placements_group ON pending_group_placements(group_id)"
        ).run()
    }

    func revert(on database: any Database) async throws {
        try await database.schema(APIPendingGroupPlacement.schema).delete()
    }
}
