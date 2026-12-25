pub mod Weft.Admin.Audit {
    use Time.Clock
    use Util.Json
    use Util.Json.FromJson
    use Util.Json.Json.{JArray, JObject, JString}
    use Weft.Admin.Audit.AuditEntry
    use Weft.Admin.Types
    use Weft.Auth
    use Weft.Auth.Principal
    use Weft.Db
    use Weft.DbError
    use Weft.Migration
    use Weft.Row
    use Weft.Sql.Dialect
    use Weft.SqlValue
    use Weft.ToSql
    use Weft.Url
    use Weft.View

    ///
    /// Immutable audit log entry capturing who performed an admin mutation, on which resource
    /// and record, when, and a field-level before/after JSON diff (with sensitive keys redacted).
    ///
    pub enum AuditEntry {
        case AuditEntry({
            id           = Int64,
            occurredAtMs = Int64,
            actorId      = String,
            actorName    = String,
            resourceSlug = String,
            recordId     = String,
            action       = String,
            summary      = String,
            diffJson     = String
        })
    }

    pub def entryId(e: AuditEntry): Int64           = let AuditEntry.AuditEntry(r) = e; r#id
    pub def entryOccurredAtMs(e: AuditEntry): Int64 = let AuditEntry.AuditEntry(r) = e; r#occurredAtMs
    pub def entryActorId(e: AuditEntry): String     = let AuditEntry.AuditEntry(r) = e; r#actorId
    pub def entryActorName(e: AuditEntry): String   = let AuditEntry.AuditEntry(r) = e; r#actorName
    pub def entryResource(e: AuditEntry): String    = let AuditEntry.AuditEntry(r) = e; r#resourceSlug
    pub def entryRecordId(e: AuditEntry): String    = let AuditEntry.AuditEntry(r) = e; r#recordId
    pub def entryAction(e: AuditEntry): String      = let AuditEntry.AuditEntry(r) = e; r#action
    pub def entrySummary(e: AuditEntry): String     = let AuditEntry.AuditEntry(r) = e; r#summary
    pub def entryDiffJson(e: AuditEntry): String    = let AuditEntry.AuditEntry(r) = e; r#diffJson

    // =========================================================================
    // Schema Migrations (SQLite + PostgreSQL, Version 1006)
    // =========================================================================

    pub def migrationsFor(dialect: Dialect): List[Migration] = {
        let idColSql = match dialect {
            case Dialect.Postgres => "BIGSERIAL PRIMARY KEY"
            case _                => "INTEGER PRIMARY KEY AUTOINCREMENT"
        };
        let ddl =
            "CREATE TABLE IF NOT EXISTS _weft_admin_audit (" +
            "id ${idColSql}, " +
            "occurred_at_ms BIGINT NOT NULL, " +
            "actor_id TEXT NOT NULL, " +
            "actor_name TEXT NOT NULL, " +
            "resource_slug TEXT NOT NULL, " +
            "record_id TEXT NOT NULL, " +
            "action TEXT NOT NULL, " +
            "summary TEXT NOT NULL, " +
            "diff_json TEXT NOT NULL DEFAULT '[]'); " +
            "CREATE INDEX IF NOT EXISTS idx_weft_admin_audit_rec ON _weft_admin_audit (resource_slug, record_id, id DESC); " +
            "CREATE INDEX IF NOT EXISTS idx_weft_admin_audit_time ON _weft_admin_audit (occurred_at_ms DESC)";
        Migration.make(1008, "create_weft_admin_audit_table", ddl) :: Nil
    }

    pub def migrations(): List[Migration] \ Db =
        migrationsFor(Db.dialect())

    ///
    /// Idempotently creates `_weft_admin_audit` and its indexes using the active `Db.dialect()`.
    ///
    pub def initSchema(): Unit \ {Db, DbError} = {
        let _ = Migration.runAll(migrationsFor(Db.dialect()));
        ()
    }

    // =========================================================================
    // Field-Level Before/After Diff Engine (Auto-Redacting Sensitive Keys)
    // =========================================================================

    def isSensitiveField(name: String): Bool = {
        let low = String.toLowerCase(name);
        String.contains({substr = "password"}, low) or
        String.contains({substr = "secret"}, low) or
        String.contains({substr = "token"}, low) or
        String.contains({substr = "hash"}, low) or
        String.contains({substr = "apikey"}, low) or
        String.contains({substr = "api_key"}, low) or
        String.contains({substr = "private_key"}, low)
    }

    def safeDisplayVal(fieldName: String, v: String): String =
        if (isSensitiveField(fieldName)) {
            if (String.isEmpty(v)) "" else "••••••"
        } else {
            v
        }

    ///
    /// Computes a deterministic JSON array of field changes `[{"field","before","after"}, ...]`
    /// between `beforeMap` and `afterMap`, skipping `_csrf` / internal fields and redacting
    /// sensitive keys (passwords, secrets, tokens, hashes).
    ///
    pub def computeDiffJson(
        beforeMap: Map[String, String],
        afterMap: Map[String, String]
    ): String = {
        let keys = Set.union(Map.keysOf(beforeMap), Map.keysOf(afterMap))
            |> Set.toList
            |> List.filter(k -> not String.startsWith({prefix = "_"}, k))
            |> List.sort;
        let changes = List.filterMap(k -> {
            let b = Map.getWithDefault(k, "", beforeMap);
            let a = Map.getWithDefault(k, "", afterMap);
            if (b == a) None
            else Some(JObject(Map#{
                "field"  => JString(k),
                "before" => JString(safeDisplayVal(k, b)),
                "after"  => JString(safeDisplayVal(k, a))
            }))
        }, keys);
        Json.toCompactString(JArray(List.toVector(changes)))
    }

    // =========================================================================
    // Persistence (`Db` + `Clock`)
    // =========================================================================

    def decodeAuditRow(row: Row): AuditEntry \ DbError =
        AuditEntry.AuditEntry({
            id           = Row.requireInt64("id", row),
            occurredAtMs = Row.requireInt64("occurred_at_ms", row),
            actorId      = Row.requireString("actor_id", row),
            actorName    = Row.requireString("actor_name", row),
            resourceSlug = Row.requireString("resource_slug", row),
            recordId     = Row.requireString("record_id", row),
            action       = Row.requireString("action", row),
            summary      = Row.requireString("summary", row),
            diffJson     = Row.requireString("diff_json", row)
        })

    ///
    /// Records an audit entry stamped with `Clock.now()`.
    ///
    pub def record(
        actor: Principal,
        resourceSlug: String,
        recordId: String,
        action: String,
        summary: String,
        diffJson: String
    ): Unit \ {Db, DbError, Clock} = {
        let nowMs = Clock.now();
        let _ = Db.execute(
            "INSERT INTO _weft_admin_audit " +
            "(occurred_at_ms, actor_id, actor_name, resource_slug, record_id, action, summary, diff_json) " +
            "VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
            ToSql.toSql(nowMs) ::
            ToSql.toSql(Auth.principalId(actor)) ::
            ToSql.toSql(Auth.principalName(actor)) ::
            ToSql.toSql(resourceSlug) ::
            ToSql.toSql(recordId) ::
            ToSql.toSql(action) ::
            ToSql.toSql(summary) ::
            ToSql.toSql(diffJson) ::
            Nil
        );
        ()
    }

    ///
    /// Returns the most recent audit entries for a specific `(resourceSlug, recordId)`.
    ///
    pub def listForRecord(
        resourceSlug: String,
        recordId: String,
        limit: Int32
    ): List[AuditEntry] \ {Db, DbError} = {
        let lim = Int32.max(1, Int32.min(200, limit));
        let rows = Db.queryRows(
            "SELECT id, occurred_at_ms, actor_id, actor_name, resource_slug, record_id, action, summary, diff_json " +
            "FROM _weft_admin_audit " +
            "WHERE resource_slug = ? AND record_id = ? " +
            "ORDER BY id DESC LIMIT ?",
            ToSql.toSql(resourceSlug) :: ToSql.toSql(recordId) :: ToSql.toSql(lim) :: Nil
        );
        List.map(decodeAuditRow, rows)
    }

    ///
    /// Returns recent audit entries across all resources, optionally filtered by `resourceSlug`
    /// and/or `actorName` substring.
    ///
    pub def listRecent(
        resourceFilter: Option[String],
        actionFilter: Option[String],
        limit: Int32
    ): List[AuditEntry] \ {Db, DbError} = {
        let lim = Int32.max(1, Int32.min(500, limit));
        let (whereClauses, paramsRev) = match resourceFilter {
            case Some(rs) if not String.isEmpty(String.trim(rs)) =>
                ("resource_slug = ?" :: Nil, ToSql.toSql(String.trim(rs)) :: Nil)
            case _ => (Nil, Nil)
        };
        let (whereClauses2, paramsRev2) = match actionFilter {
            case Some(act) if not String.isEmpty(String.trim(act)) =>
                ("action = ?" :: whereClauses, ToSql.toSql(String.trim(act)) :: paramsRev)
            case _ => (whereClauses, paramsRev)
        };
        let whereSql = if (List.isEmpty(whereClauses2)) ""
                       else "WHERE " + String.intercalate(" AND ", List.reverse(whereClauses2)) + " ";
        let finalParams = List.append(List.reverse(paramsRev2), ToSql.toSql(lim) :: Nil);
        let rows = Db.queryRows(
            "SELECT id, occurred_at_ms, actor_id, actor_name, resource_slug, record_id, action, summary, diff_json " +
            "FROM _weft_admin_audit " +
            "${whereSql}ORDER BY id DESC LIMIT ?",
            finalParams
        );
        List.map(decodeAuditRow, rows)
    }

    // =========================================================================
    // Diff View Renderer
    // =========================================================================

    def parseDiffItems(diffJson: String): List[(String, String, String)] =
        match Json.parse(diffJson) {
            case Ok(JArray(items)) =>
                List.filterMap(item -> match item {
                    case JObject(_) =>
                        let f = Result.getWithDefault("", FromJson.decodeAtKey("field", item));
                        let b = Result.getWithDefault("", FromJson.decodeAtKey("before", item));
                        let a = Result.getWithDefault("", FromJson.decodeAtKey("after", item));
                        if (String.isEmpty(f)) None else Some((f, b, a))
                    case _ => None
                }, Vector.toList(items))
            case _ => Nil
        }

    ///
    /// Renders a structured before → after diff table for an audit entry's `diffJson`.
    ///
    pub def renderDiff(diffJson: String): View = {
        let changes = parseDiffItems(diffJson);
        if (List.isEmpty(changes)) {
            View.empty()
        } else {
            View.table(Vector#{
                View.cls("wa-diff-table"),
                View.thead(Vector#{
                    View.tr(Vector#{
                        View.thText("Field"),
                        View.thText("Before"),
                        View.thText("After")
                    })
                }),
                View.tbody(Vector#{
                    View.each(changes, match (f, b, a) ->
                        View.tr(Vector#{
                            View.td(Vector#{ View.code(Vector#{ View.cls("wa-code"), View.text(f) }) }),
                            View.td(Vector#{ View.cls("wa-diff-before"), View.text(if (String.isEmpty(b)) "—" else b) }),
                            View.td(Vector#{ View.cls("wa-diff-after"), View.text(if (String.isEmpty(a)) "—" else a) })
                        })
                    )
                })
            })
        }
    }

    ///
    /// Renders a compact Django-inspired Recent Actions list (used on the Dashboard right rail).
    ///
    pub def renderRecentActions(basePath: String, entries: List[AuditEntry]): View =
        if (List.isEmpty(entries)) {
            View.p(Vector#{ View.cls("wa-muted wa-recent-empty"), View.text("None available.") })
        } else {
            View.ul(Vector#{
                View.cls("wa-recent-list"),
                View.each(entries, e -> {
                    let AuditEntry.AuditEntry(r) = e;
                    let (iconCls, glyph) =
                        if (r#action == "delete" or String.contains({substr = "delete"}, r#action)) ("wa-act-del", "×")
                        else if (r#action == "create" or String.contains({substr = "create"}, r#action)) ("wa-act-add", "+")
                        else if (String.startsWith({prefix = "action:"}, r#action) or String.startsWith({prefix = "bulk:"}, r#action)) ("wa-act-run", "⚡")
                        else ("wa-act-chg", "✎");
                    let canLink = not String.isEmpty(r#resourceSlug) and not String.isEmpty(r#recordId) and r#recordId != "*" and r#action != "delete" and not String.contains({substr = "/"}, r#resourceSlug);
                    let titleNode = if (canLink)
                        View.a(Vector#{
                            View.cls("wa-recent-link"),
                            View.href("${basePath}/${r#resourceSlug}/${Url.encodePathSegment(r#recordId)}"),
                            View.text(r#summary)
                        })
                    else
                        View.span(Vector#{ View.cls("wa-recent-title"), View.text(r#summary) });
                    View.li(Vector#{
                        View.cls("wa-recent-item"),
                        View.span(Vector#{ View.cls("wa-recent-icon ${iconCls}"), View.aria("hidden", "true"), View.text(glyph) }),
                        View.div(Vector#{
                            View.cls("wa-recent-body"),
                            titleNode,
                            View.div(Vector#{
                                View.cls("wa-recent-meta"),
                                View.spanText(r#resourceSlug),
                                View.spanText(" · "),
                                View.spanText(r#actorName)
                            })
                        })
                    })
                })
            })
        }

    ///
    /// Renders a timeline list of `AuditEntry` records (used in record History tabs and Audit Log).
    ///
    pub def renderHistoryList(basePath: String, entries: List[AuditEntry]): View =
        if (List.isEmpty(entries)) {
            View.p(Vector#{ View.cls("wa-muted"), View.text("No recorded activity yet.") })
        } else {
            View.div(Vector#{
                View.cls("wa-audit-list"),
                View.each(entries, e -> {
                    let AuditEntry.AuditEntry(r) = e;
                    let diffView = renderDiff(r#diffJson);
                    let toneCls =
                        if (r#action == "delete") "wa-tone-danger"
                        else if (r#action == "create") "wa-tone-success"
                        else if (String.startsWith({prefix = "action:"}, r#action) or String.startsWith({prefix = "bulk:"}, r#action)) "wa-tone-info"
                        else "wa-tone-primary";
                    View.article(Vector#{
                        View.cls("wa-audit-item"),
                        View.div(Vector#{
                            View.cls("wa-audit-head"),
                            View.span(Vector#{ View.cls("wa-badge ${toneCls}"), View.text(r#action) }),
                            View.strongText(r#summary),
                            View.span(Vector#{ View.cls("wa-muted"), View.text("by ${r#actorName}") }),
                            View.span(Vector#{ View.cls("wa-muted wa-num wa-audit-time"), View.text(Types.formatUtcTimestampMs(r#occurredAtMs)) })
                        }),
                        View.div(Vector#{
                            View.cls("wa-audit-meta"),
                            View.code(Vector#{ View.cls("wa-code"), View.text("${r#resourceSlug} #${r#recordId}") }),
                            View.when(not String.isEmpty(r#resourceSlug) and not String.contains({substr = "/"}, r#resourceSlug) and not String.isEmpty(r#recordId) and r#recordId != "*" and r#action != "delete",
                                View.a(Vector#{
                                    View.cls("wa-link-subtle"),
                                    View.href("${basePath}/${r#resourceSlug}/${Url.encodePathSegment(r#recordId)}"),
                                    View.text("Open record →")
                                })
                            )
                        }),
                        diffView
                    })
                })
            })
        }

}
