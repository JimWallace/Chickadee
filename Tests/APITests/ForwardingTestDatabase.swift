// Tests/APITests/ForwardingTestDatabase.swift
//
// The one forwarding Fluent `Database` for the API tests. It sends every
// query to a base database, except the queries its refusal rule names, which
// fail with `Refused`. It does not conform to `SQLDatabase`, so code under
// test that branches on `db as? any SQLDatabase` takes its store-agnostic
// path. A transaction or connection opened through it hands the closure a
// wrapped connection with the same rule, so a refusal (and a shared counter)
// reaches nested transactions too. `racingInsert` runs a rival write just
// before the query it races, as a second server would.

import Fluent
import NIOCore
import Synchronization

struct ForwardingTestDatabase: Database {
    /// The error a refused query fails with.
    struct Refused: Error {}

    let base: any Database
    let refuse: @Sendable (DatabaseQuery) -> Bool
    /// Runs on the base database before a query is forwarded, when set.
    private let before: (@Sendable (DatabaseQuery, any Database) -> EventLoopFuture<Void>)?

    /// Forwards to `base`, failing each query for which `refuse` is true.
    /// With no rule, every query goes through.
    init(base: any Database, refuse: @escaping @Sendable (DatabaseQuery) -> Bool = { _ in false }) {
        self.init(base: base, refuse: refuse, before: nil)
    }

    private init(
        base: any Database, refuse: @escaping @Sendable (DatabaseQuery) -> Bool,
        before: (@Sendable (DatabaseQuery, any Database) -> EventLoopFuture<Void>)?
    ) {
        self.base = base
        self.refuse = refuse
        self.before = before
    }

    /// Fails every insert into `schema`.
    static func refusingInserts(into schema: String, base: any Database) -> ForwardingTestDatabase {
        ForwardingTestDatabase(base: base) { query in
            if query.schema == schema, case .create = query.action { return true }
            return false
        }
    }

    /// Fails the `number`th update (counting from 1) and only that one. The
    /// count is shared with every connection the wrapper hands out.
    static func failingUpdate(number: Int, base: any Database) -> ForwardingTestDatabase {
        let updates = QueryCounter()
        return ForwardingTestDatabase(base: base) { query in
            guard case .update = query.action else { return false }
            return updates.next() == number
        }
    }

    /// Runs `rival` on the base database once, just before the first insert
    /// into `schema` goes through: the insert then meets the rival's row, as
    /// it would when another server wins the race to the same key. Inside a
    /// transaction the rival runs on that transaction's connection, so use it
    /// only for code that inserts outside a transaction.
    static func racingInsert(
        into schema: String, base: any Database,
        rival: @escaping @Sendable (any Database) -> EventLoopFuture<Void>
    ) -> ForwardingTestDatabase {
        let inserts = QueryCounter()
        return ForwardingTestDatabase(
            base: base, refuse: { _ in false },
            before: { query, db in
                guard query.schema == schema, case .create = query.action, inserts.next() == 1 else {
                    return db.eventLoop.makeSucceededVoidFuture()
                }
                return rival(db)
            })
    }

    var context: DatabaseContext { base.context }
    var inTransaction: Bool { base.inTransaction }

    func execute(
        query: DatabaseQuery, onOutput: @escaping @Sendable (any DatabaseOutput) -> Void
    ) -> EventLoopFuture<Void> {
        if refuse(query) { return base.eventLoop.makeFailedFuture(Refused()) }
        guard let before else { return base.execute(query: query, onOutput: onOutput) }
        let base = self.base
        return before(query, base).flatMap { base.execute(query: query, onOutput: onOutput) }
    }

    func execute(schema: DatabaseSchema) -> EventLoopFuture<Void> { base.execute(schema: schema) }

    func execute(enum: DatabaseEnum) -> EventLoopFuture<Void> { base.execute(enum: `enum`) }

    func transaction<T>(_ closure: @escaping @Sendable (any Database) -> EventLoopFuture<T>) -> EventLoopFuture<T> {
        let refuse = self.refuse
        let before = self.before
        return base.transaction { inner in
            closure(ForwardingTestDatabase(base: inner, refuse: refuse, before: before))
        }
    }

    func withConnection<T>(_ closure: @escaping @Sendable (any Database) -> EventLoopFuture<T>) -> EventLoopFuture<T> {
        let refuse = self.refuse
        let before = self.before
        return base.withConnection { inner in
            closure(ForwardingTestDatabase(base: inner, refuse: refuse, before: before))
        }
    }
}

/// Counts the queries of one kind across every connection that one wrapper
/// hands out (`failingUpdate`, `racingInsert`).
private final class QueryCounter: Sendable {
    private let count = Mutex(0)

    /// Records one query and returns how many there have been.
    func next() -> Int {
        count.withLock { value in
            value += 1
            return value
        }
    }
}
