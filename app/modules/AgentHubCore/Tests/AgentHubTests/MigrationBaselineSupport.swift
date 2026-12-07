import Foundation
import GRDB

@testable import AgentHubCore

/// Seeds `grdb_migrations` with every migration that ran *before* `identifier`,
/// so opening the store applies `identifier` and everything after it.
///
/// Migration-preservation tests must anchor on the identifier they are testing,
/// never on a positional `dropLast(n)`: the moment a new `vN_` migration is
/// appended, a positional drop silently starts marking the migration under test
/// as already-applied, and the test then exercises a schema it never created.
func seedMigrationBaseline(before identifier: String, in db: Database) throws {
  try db.execute(sql: "CREATE TABLE grdb_migrations (identifier TEXT NOT NULL PRIMARY KEY)")

  let identifiers = SessionMetadataStore.migrationIdentifiers
  guard let index = identifiers.firstIndex(of: identifier) else {
    fatalError("Unknown migration identifier: \(identifier)")
  }

  for applied in identifiers[..<index] {
    try db.execute(sql: "INSERT INTO grdb_migrations (identifier) VALUES (?)", arguments: [applied])
  }

  // Later fork migrations alter this upstream table, so their baseline must include it.
  if identifiers[..<index].contains(SessionMetadataStore.MigrationID.addOwnedWorktreePaths) {
    try db.create(table: "session_workspace_state") { t in
      t.column("provider", .text).primaryKey()
      t.column("selectedRepositoryPathsData", .blob).notNull()
      t.column("monitoredSessionIdsData", .blob).notNull()
      t.column("expansionStateData", .blob).notNull()
      t.column("updatedAt", .datetime).notNull()
      t.column("ownedWorktreePathsData", .blob)
    }
  }

  if identifiers[..<index].contains(SessionMetadataStore.MigrationID.createGitHubReviewSessions) {
    try db.create(table: "github_review_sessions") { t in
      t.column("pullRequestID", .text).notNull()
      t.column("pullRequestURL", .text).notNull()
      t.column("provider", .text).notNull()
      t.column("pendingID", .text)
      t.column("sessionID", .text)
      t.column("projectPath", .text).notNull()
      t.column("createdAt", .datetime).notNull()
      t.column("updatedAt", .datetime).notNull()
      t.primaryKey(["pullRequestID", "provider"], onConflict: .replace)
    }
    try db.create(
      index: "idx_github_review_sessions_session",
      on: "github_review_sessions",
      columns: ["provider", "sessionID"]
    )
  }
}
