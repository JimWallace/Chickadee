// APIServer/Migrations/AddLabSchedules.swift
//
// Lab times from UW's Schedule of Classes (docs/lab-groups.md, "Lab times").
// `course_group_meetings` holds one row per time a group meets
// (`APICourseGroupMeeting`); it follows its group on delete. Its one query is
// every meeting of a set's groups, by `group_id`, which the index leads with.
// `course_groups.class_number` records the section a group matched.
// `course_group_sets` gains when the times were last read, when a read was
// last tried, and why the last one failed. Every new column is nullable, so
// no existing row needs a value.
//
// There is no room or building column, by design: UW removed rooms from
// public data for campus safety, and Chickadee neither reads nor stores one.

import Fluent
import SQLKit

struct AddLabSchedules: ChickadeeMigration {
    func prepare(on database: any Database) async throws {
        try await database.schema(APICourseGroupMeeting.schema)
            .id()
            .field(
                "group_id", .uuid, .required,
                .references(APICourseGroup.schema, "id", onDelete: .cascade)
            )
            .field("sort_order", .int, .required)
            .field("days", .string, .required)
            .field("start_minute", .int, .required)
            .field("end_minute", .int, .required)
            .field("first_date", .string)
            .field("last_date", .string)
            .create()

        try await database.schema(APICourseGroup.schema)
            .field("class_number", .int)
            .update()

        try await database.schema(APICourseGroupSet.schema)
            .field("schedule_fetched_at", .datetime)
            .field("schedule_checked_at", .datetime)
            .field("schedule_error", .string)
            .update()

        guard let sql = database as? (any SQLDatabase) else { return }
        try await sql.raw(
            """
            CREATE INDEX IF NOT EXISTS idx_course_group_meetings_group \
            ON course_group_meetings(group_id, sort_order)
            """
        ).run()
    }

    func revert(on database: any Database) async throws {
        try await database.schema(APICourseGroupSet.schema)
            .deleteField("schedule_fetched_at")
            .deleteField("schedule_checked_at")
            .deleteField("schedule_error")
            .update()
        try await database.schema(APICourseGroup.schema).deleteField("class_number").update()
        try await database.schema(APICourseGroupMeeting.schema).delete()
    }
}
