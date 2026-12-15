mod NotesApp {
    use Time.Clock
    use weft::Weft.App
    use weft::Weft.Auth
    use weft::Weft.Codec
    use weft::Weft.CorsConfig
    use weft::Weft.Db
    use weft::Weft.Db.Sqlite
    use weft::Weft.DbError
    use weft::Weft.Endpoint
    use weft::Weft.Endpoint.EndpointMeta
    use weft::Weft.HttpError
    use weft::Weft.Json
    use weft::Weft.Middleware
    use weft::Weft.Migration
    use weft::Weft.OpenApi
    use weft::Weft.Principal
    use weft::Weft.Req
    use weft::Weft.Response
    use weft::Weft.Router
    use weft::Weft.Row
    use weft::Weft.Spec
    use weft::Weft.Spec.SpecReport
    use weft::Weft.SpecUi
    use weft::Weft.Sql.Col
    use weft::Weft.Sql.Insert
    use weft::Weft.Sql.Query
    use weft::Weft.Sql.Table
    use weft::Weft.Sql.Update
    use weft::Weft.Status
    use weft::Weft.TestEffects
    use weft::Weft.WithStatus

    ///
    /// Versioned, idempotent SQLite schema migrations.
    ///
    pub def migrations(): List[Migration] =
        Migration.make(
            1,
            "create_notes",
            "CREATE TABLE notes (" +
            "  id INTEGER PRIMARY KEY AUTOINCREMENT," +
            "  slug TEXT NOT NULL UNIQUE," +
            "  title TEXT NOT NULL," +
            "  body TEXT NOT NULL," +
            "  author TEXT NOT NULL," +
            "  archived INTEGER NOT NULL DEFAULT 0" +
            ")"
        ) ::
        Migration.make(
            2,
            "add_notes_author_index",
            "CREATE INDEX idx_notes_author ON notes(author)"
        ) ::
        Nil

    pub def verifyToken(token: String): Option[Principal] = match token {
        case "admin-token"  => Some(Principal.make("u-1", "alice", "admin" :: "writer" :: Nil))
        case "writer-token" => Some(Principal.make("u-2", "bob", "writer" :: Nil))
        case _              => None
    }

    // --- Typed Table & Column Descriptors (`Weft.Sql.Col` / `Weft.Sql.Table`) ---

    def colId(): Col[Int64]        = Col.int64("id")
    def colSlug(): Col[String]     = Col.text("slug")
    def colTitle(): Col[String]    = Col.text("title")
    def colBody(): Col[String]     = Col.text("body")
    def colAuthor(): Col[String]   = Col.text("author")
    def colArchived(): Col[Bool]   = Col.bool("archived")

    def notesTable(): Table[Json] =
        Table.make(
            "notes",
            "id" :: "slug" :: "title" :: "body" :: "author" :: "archived" :: Nil,
            rowToNoteJson
        )

    def rowToNoteJson(row: Row): Json \ DbError =
        Json.obj(
            ("id",       Json.int64(Col.read(colId(), row))) ::
            ("slug",     Json.str(Col.read(colSlug(), row))) ::
            ("title",    Json.str(Col.read(colTitle(), row))) ::
            ("body",     Json.str(Col.read(colBody(), row))) ::
            ("author",   Json.str(Col.read(colAuthor(), row))) ::
            ("archived", Json.bool(Col.read(colArchived(), row))) ::
            Nil
        )

    def listNotes(): Json \ {Req, Db, DbError} = {
        let includeArchived = Req.queryParam("archived") == Some("true");
        let tbl = notesTable();
        let rows = Table.read(tbl)
            |> Query.when(not includeArchived, Query.filter(Col.eq(colArchived(), false)))
            |> Col.orderAsc(colId())
            |> Table.fetchAll(tbl);
        Json.obj(
            ("count", Json.int(List.length(rows))) ::
            ("notes", Json.arr(rows)) ::
            Nil
        )
    }

    def getNote(): Json \ {Req, HttpError, Db, DbError} = {
        let id = Req.requireInt64Param("id");
        Table.findBy(notesTable(), colId(), id)
            |> HttpError.orNotFound("Note #${id} not found")
    }

    def createNote(): WithStatus[Json] \ {Req, HttpError, Auth, Db, DbError} = {
        Auth.requireRole("writer");
        let body = Req.jsonBody();
        let slug = Json.requireNonEmptyString("slug", body);
        let title = Json.requireNonEmptyString("title", body);
        let content = Json.requireNonEmptyString("body", body);
        let tbl = notesTable();
        let id = Table.insert(tbl)
            |> Col.setInsert(colSlug(), slug)
            |> Col.setInsert(colTitle(), title)
            |> Col.setInsert(colBody(), content)
            |> Col.setInsert(colAuthor(), Auth.userName())
            |> Insert.insertAndGetId;
        let created = Table.findBy(tbl, colId(), id)
            |> HttpError.orNotFound("Created note missing");
        WithStatus.WithStatus(Status.created(), created)
    }

    ///
    /// POST /api/notes/batch — inserts multiple notes inside `Db.transactionHttp`.
    /// If ANY item fails JSON validation (`HttpError`) or hits a `UNIQUE` slug conflict
    /// (`DbError`), the ENTIRE batch rolls back atomically!
    ///
    def batchCreateNotes(): WithStatus[Json] \ {Req, HttpError, Auth, Db, DbError} = {
        Auth.requireRole("writer");
        let body = Req.jsonBody();
        let items = Json.getField("notes", body)
            |> Option.flatMap(Json.asArray)
            |> HttpError.orBadRequest("Field 'notes' must be a JSON array");
        HttpError.ensure(not List.isEmpty(items), Status.badRequest(), "Field 'notes' must not be empty");

        let tbl = notesTable();
        let insertedIds = Db.transactionHttp(() ->
            List.map(item -> {
                let slug = Json.requireNonEmptyString("slug", item);
                let title = Json.requireNonEmptyString("title", item);
                let content = Json.requireNonEmptyString("body", item);
                let id = Table.insert(tbl)
                    |> Col.setInsert(colSlug(), slug)
                    |> Col.setInsert(colTitle(), title)
                    |> Col.setInsert(colBody(), content)
                    |> Col.setInsert(colAuthor(), Auth.userName())
                    |> Insert.insertAndGetId;
                Json.int64(id)
            }, items)
        );
        WithStatus.WithStatus(
            Status.created(),
            Json.obj(("insertedIds", Json.arr(insertedIds)) :: Nil)
        )
    }

    def archiveNote(): Json \ {Req, HttpError, Auth, Db, DbError} = {
        Auth.requireRole("writer");
        let id = Req.requireInt64Param("id");
        let tbl = notesTable();
        let updated = Table.update(tbl)
            |> Col.setUpdate(colArchived(), true)
            |> Update.filter(Col.eq(colId(), id))
            |> Update.execute;
        HttpError.ensure(updated > 0, Status.notFound(), "Note #${id} not found");
        Table.findBy(tbl, colId(), id)
            |> HttpError.orNotFound("Note #${id} not found")
    }

    def deleteNote(): Response \ {Req, HttpError, Auth, Db, DbError} = {
        Auth.requireRole("admin");
        let id = Req.requireInt64Param("id");
        let deleted = Table.deleteBy(notesTable(), colId(), id);
        HttpError.ensure(deleted > 0, Status.notFound(), "Note #${id} not found");
        Response.noContent()
    }

    pub def endpointSpecs(): List[EndpointMeta] = {
        let createCodec = Codec.obj("CreateNote", slug -> title -> body -> (slug, title, body))
            |> Codec.reqFieldDoc("slug", "Unique URL slug", t -> { let (s, _, _) = t; s }, Codec.nonEmptyString())
            |> Codec.reqFieldDoc("title", "Note title", t -> { let (_, ti, _) = t; ti }, Codec.nonEmptyString())
            |> Codec.reqFieldDoc("body", "Note markdown/text body", t -> { let (_, _, b) = t; b }, Codec.nonEmptyString())
            |> Codec.finish;
        let listEp = Endpoint.get("/api/notes")
            |> Endpoint.summary("List notes")
            |> Endpoint.tag("Notes")
            |> Endpoint.queryParam("archived", OpenApi.booleanSchema(), false, "Include archived notes when true")
            |> Endpoint.jsonResponse(Status.ok(), Codec.json() |> Codec.withName("NoteList"));
        let getEp = Endpoint.get("/api/notes/:id")
            |> Endpoint.summary("Get a note by ID")
            |> Endpoint.tag("Notes")
            |> Endpoint.pathParam("id", OpenApi.int64Schema(), "Note ID")
            |> Endpoint.jsonResponse(Status.ok(), Codec.json() |> Codec.withName("Note"))
            |> Endpoint.errorResponse(Status.notFound(), "Note not found");
        let createEp = Endpoint.post("/api/notes")
            |> Endpoint.summary("Create a note")
            |> Endpoint.tag("Notes")
            |> Endpoint.requireRole("writer")
            |> Endpoint.jsonBody(createCodec)
            |> Endpoint.jsonResponse(Status.created(), Codec.json() |> Codec.withName("Note"))
            |> Endpoint.errorResponse(Status.conflict(), "Duplicate note slug")
            |> Endpoint.invariant("Duplicate slugs are translated from SQLite ConstraintViolation to 409 Conflict");
        let batchEp = Endpoint.post("/api/notes/batch")
            |> Endpoint.summary("Create multiple notes atomically")
            |> Endpoint.tag("Notes")
            |> Endpoint.requireRole("writer")
            |> Endpoint.jsonResponse(Status.created(), Codec.json() |> Codec.withName("BatchResult"))
            |> Endpoint.errorResponse(Status.badRequest(), "Invalid note in batch")
            |> Endpoint.errorResponse(Status.conflict(), "Duplicate slug in batch")
            |> Endpoint.invariant("Mid-batch validation or constraint failures roll back the entire SQLite transaction");
        let archiveEp = Endpoint.patch("/api/notes/:id/archive")
            |> Endpoint.summary("Archive a note")
            |> Endpoint.tag("Notes")
            |> Endpoint.requireRole("writer")
            |> Endpoint.pathParam("id", OpenApi.int64Schema(), "Note ID")
            |> Endpoint.jsonResponse(Status.ok(), Codec.json() |> Codec.withName("Note"))
            |> Endpoint.errorResponse(Status.notFound(), "Note not found");
        let deleteEp = Endpoint.delete("/api/notes/:id")
            |> Endpoint.summary("Delete a note")
            |> Endpoint.tag("Notes")
            |> Endpoint.requireRole("admin")
            |> Endpoint.pathParam("id", OpenApi.int64Schema(), "Note ID")
            |> Endpoint.noContentResponse
            |> Endpoint.errorResponse(Status.notFound(), "Note not found")
            |> Endpoint.invariant("Only callers with the 'admin' role can permanently delete notes");
        Endpoint.meta(listEp) :: Endpoint.meta(getEp) :: Endpoint.meta(createEp) ::
        Endpoint.meta(batchEp) :: Endpoint.meta(archiveEp) :: Endpoint.meta(deleteEp) :: Nil
    }

    pub def buildSpec(): Spec =
        Spec.suite("SQLite Notes API",
            Spec.featureDesc(
                "Persistent Notes, RBAC & Atomic Transactions",
                "SQLite-backed CRUD with typed Weft.Sql queries, conflict mapping, and atomic batch rollback",
                Spec.rule("Writers can create, view, and archive notes while duplicate slugs return 409 Conflict",
                    Spec.scenario("Writer creates, reads, archives, and hits 409 on duplicate slug", () -> {
                        Spec.givenBearer("writer-token");
                        let payload = Json.obj(
                            ("slug",  Json.str("first-note")) ::
                            ("title", Json.str("First Note")) ::
                            ("body",  Json.str("Stored in SQLite!")) ::
                            Nil
                        );
                        let _ = Spec.whenPostJson("/api/notes", payload);
                        Spec.thenStatus(201);
                        Spec.thenJsonField("author", Json.str("bob"));
                        let _ = Spec.whenPostJson("/api/notes", payload);
                        Spec.thenStatus(409);
                        let _ = Spec.whenGet("/api/notes/1");
                        Spec.thenStatus(200);
                        Spec.thenJsonField("slug", Json.str("first-note"));
                        let _ = Spec.whenPatchJson("/api/notes/1/archive", Json.obj(Nil));
                        Spec.thenStatus(200);
                        Spec.thenJsonField("archived", Json.bool(true))
                    }) ::
                    Nil
                ) ::
                Spec.rule("Only admins can permanently delete notes",
                    Spec.scenario("Writer is denied 403 while admin succeeds with 204", () -> {
                        Spec.givenBearer("writer-token");
                        let _ = Spec.whenPostJson("/api/notes", Json.obj(
                            ("slug",  Json.str("to-delete")) ::
                            ("title", Json.str("Temp")) ::
                            ("body",  Json.str("Body")) ::
                            Nil
                        ));
                        Spec.thenStatus(201);
                        let _ = Spec.whenDelete("/api/notes/1");
                        Spec.thenStatus(403);
                        Spec.givenBearer("admin-token");
                        let _ = Spec.whenDelete("/api/notes/1");
                        Spec.thenStatus(204)
                    }) ::
                    Nil
                ) ::
                Spec.rule("Batch note creation is strictly atomic",
                    Spec.scenario("Mid-batch validation error rolls back earlier inserts", () -> {
                        Spec.givenBearer("writer-token");
                        let badBatch = Json.obj(
                            ("notes", Json.arr(
                                Json.obj(("slug", Json.str("ok-one")) :: ("title", Json.str("Valid")) :: ("body", Json.str("Body")) :: Nil) ::
                                Json.obj(("slug", Json.str("bad-two")) :: ("title", Json.str("   ")) :: ("body", Json.str("Body")) :: Nil) ::
                                Nil
                            )) :: Nil
                        );
                        let _ = Spec.whenPostJson("/api/notes/batch", badBatch);
                        Spec.thenStatus(400);
                        let _ = Spec.whenGet("/api/notes");
                        Spec.thenStatus(200);
                        Spec.thenJsonField("count", Json.int(0))
                    }) ::
                    Nil
                ) ::
                Nil
            ) :: Nil
        )
            |> Spec.withVersion("1.0.0")
            |> Spec.withDescription("Living specification for the SQLite Notes API with transactional rollback guarantees.")
            |> Spec.withEndpoints(endpointSpecs())

    ///
    /// Executes every scenario against a fresh, migrated in-memory SQLite database.
    ///
    pub def runSpecsInMemory(): SpecReport \ IO = {
        let app = buildApp();
        let tracedApp = req -> checked_ecast(app(req));
        Spec.executeIsolated(
            execOne -> {
                match Sqlite.withInMemory(db -> {
                    let _ = run {
                        Migration.runAll(migrations())
                    } with Sqlite.runWith(db)
                      with DbError.runToResult;
                    run {
                        execOne()
                    } with Sqlite.runWith(db)
                      with TestEffects.runSilentLogger
                      with TestEffects.runFixedClock(1000i64)
                }) {
                    case Ok(rep)  => rep
                    case Err(msg) => bug!("In-memory SQLite failed: ${msg}")
                }
            },
            tracedApp,
            buildSpec()
        )
    }

    ///
    /// Notice: `Middleware.dbErrorToHttp` translates SQLite `ConstraintViolation`
    /// (e.g., duplicate `slug`) directly into a `409 Conflict` JSON error!
    ///
    pub def buildApp(): App[{Db, Logger, Clock}] =
        buildAppWithSpec(None)

    pub def buildAppWithSpec(reportOpt: Option[SpecReport]): App[{Db, Logger, Clock}] = {
        let portalBase = SpecUi.make("SQLite Notes API", "1.0.0")
            |> SpecUi.withDescription("Typed Weft.Sql queries, RBAC, 409 conflict mapping & atomic transactions")
            |> SpecUi.withEndpoints(endpointSpecs());
        let portal = match reportOpt {
            case Some(rep) => SpecUi.withReport(rep, portalBase)
            case None      => portalBase
        };

        let protectedApi = Router.empty()
            |> Router.post("/notes", createNote)
            |> Router.post("/notes/batch", batchCreateNotes)
            |> Router.patch("/notes/:id/archive", archiveNote)
            |> Router.delete("/notes/:id", deleteNote)
            |> Router.withMiddleware(Middleware.bearerAuth(verifyToken));

        let publicApi = Router.empty()
            |> Router.get("/notes", listNotes)
            |> Router.get("/notes/:id", getNote)
            |> Router.merge(protectedApi);

        Router.empty()
            |> Router.get("/health", () -> Json.obj(("status", Json.str("ok")) :: Nil))
            |> Router.scope("/api", publicApi)
            |> Router.merge(SpecUi.mountAt("/_specs", portal))
            |> Router.toApp
            |> Middleware.dbErrorToHttp
            |> Middleware.errorJson
            |> Middleware.cors(CorsConfig.permissive())
            |> Middleware.securityHeaders
            |> Middleware.timingHeader
            |> Middleware.requestLogger
    }

}

def main(): Unit \ IO = {
    use Time.Clock;
    use weft::Weft.App;
    use weft::Weft.Db.Sqlite;
    use weft::Weft.Db.SqliteConfig;
    use weft::Weft.DbError;
    use weft::Weft.HttpError;
    use weft::Weft.Migration;
    use weft::Weft.Server;
    use weft::Weft.ServerConfig;

    match Sqlite.open(SqliteConfig.file("notes.db")) {
        case Err(msg) =>
            println("Failed to open SQLite database: ${msg}")
        case Ok(db) =>
            let migRes = run {
                Migration.runAll(NotesApp.migrations())
            } with Sqlite.runWith(db)
              with DbError.runToResult;

            match migRes {
                case Err((kind, msg)) =>
                    println("Migration failed (${kind}): ${msg}");
                    Sqlite.close(db)
                case Ok(applied) =>
                    println("Applied migrations: ${applied}");
                    let startupSpecReport = NotesApp.runSpecsInMemory();
                    let app = NotesApp.buildAppWithSpec(Some(startupSpecReport));
                    let ioApp: App[IO] = req ->
                        run {
                            app(req)
                        } with Sqlite.runWith(db)
                          with DbError.runToHttpError
                          with HttpError.runAsJson
                          with Logger.runWithIO
                          with Clock.runWithIO;

                    println("Starting Weft SQLite Notes server on http://127.0.0.1:8080 (db: notes.db)");
                    println("  Living Specs UI: http://127.0.0.1:8080/_specs");
                    println("  Swagger UI:      http://127.0.0.1:8080/_specs/swagger");
                    println("Try:");
                    println("  curl -X POST http://127.0.0.1:8080/api/notes \\");
                    println("       -H 'Authorization: Bearer writer-token' \\");
                    println("       -H 'Content-Type: application/json' \\");
                    println("       -d '{\"slug\":\"welcome\",\"title\":\"Welcome\",\"body\":\"Hello SQLite!\"}'");
                    println("  curl http://127.0.0.1:8080/api/notes");

                    match Server.serve(ServerConfig.local(8080), ioApp) {
                        case Ok(())   => ()
                        case Err(msg) => println("Server error: ${msg}")
                    };
                    Sqlite.close(db)
            }
    }
}
