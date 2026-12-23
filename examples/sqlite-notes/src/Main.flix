mod NotesApp {
    use Time.Clock
    use Util.Json
    use Util.Json.FromJson
    use Util.Json.Json.{JArray, JBool, JObject, JString}
    use Util.Json.ToJson
    use weft::Weft.App
    use weft::Weft.Auth
    use weft::Weft.Auth.Principal
    use weft::Weft.Codec
    use weft::Weft.Cors
    use weft::Weft.Db
    use weft::Weft.DbError
    use weft::Weft.Endpoint
    use weft::Weft.Endpoint.EndpointMeta
    use weft::Weft.HttpError
    use weft::Weft.IntoResponse
    use weft::Weft.IntoResponse.WithStatus
    use weft::Weft.Middleware
    use weft::Weft.Migration
    use weft::Weft.OpenApi
    use weft::Weft.Req
    use weft::Weft.Response
    use weft::Weft.Router
    use weft::Weft.Row
    use weft::Weft.Sql.Col
    use weft::Weft.Sql.Insert
    use weft::Weft.Sql.Query
    use weft::Weft.Sql.Table
    use weft::Weft.Sql.Update
    use weft::Weft.Status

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
        case "admin-token"  => Some(Auth.makePrincipal("u-1", "alice", "admin" :: "writer" :: Nil))
        case "writer-token" => Some(Auth.makePrincipal("u-2", "bob", "writer" :: Nil))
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
        JObject(Map#{
            "id"       => ToJson.toJson(Col.read(colId(), row)),
            "slug"     => JString(Col.read(colSlug(), row)),
            "title"    => JString(Col.read(colTitle(), row)),
            "body"     => JString(Col.read(colBody(), row)),
            "author"   => JString(Col.read(colAuthor(), row)),
            "archived" => JBool(Col.read(colArchived(), row))
        })

    def requireNonEmptyField(key: String, body: Json): String \ HttpError = {
        let v = HttpError.fromResult(Status.badRequest(), FromJson.decodeAtKey(key, body)) |> String.trim;
        HttpError.ensure(not String.isEmpty(v), Status.badRequest(), "Field '${key}' must not be empty");
        v
    }

    def listNotes(): Json \ {Req, Db, DbError} = {
        let includeArchived = Req.queryParam("archived") == Some("true");
        let tbl = notesTable();
        let rows = Table.read(tbl)
            |> Query.when(not includeArchived, Query.filter(Col.eq(colArchived(), false)))
            |> Col.orderAsc(colId())
            |> Table.fetchAll(tbl);
        JObject(Map#{
            "count" => ToJson.toJson(List.length(rows)),
            "notes" => JArray(List.toVector(rows))
        })
    }

    def getNote(): Json \ {Req, HttpError, Db, DbError} = {
        let id = Req.requireInt64Param("id");
        Table.findBy(notesTable(), colId(), id)
            |> HttpError.orNotFound("Note #${id} not found")
    }

    def createNote(): WithStatus[Json] \ {Req, HttpError, Auth, Db, DbError} = {
        Auth.requireRole("writer");
        let body = Req.jsonBody();
        let slug = requireNonEmptyField("slug", body);
        let title = requireNonEmptyField("title", body);
        let content = requireNonEmptyField("body", body);
        let tbl = notesTable();
        let id = Table.insert(tbl)
            |> Col.setInsert(colSlug(), slug)
            |> Col.setInsert(colTitle(), title)
            |> Col.setInsert(colBody(), content)
            |> Col.setInsert(colAuthor(), Auth.userName())
            |> Insert.insertAndGetId;
        let created = Table.findBy(tbl, colId(), id)
            |> HttpError.orNotFound("Created note missing");
        IntoResponse.withStatus(Status.created(), created)
    }

    ///
    /// POST /api/notes/batch — inserts multiple notes inside `Db.transactionHttp`.
    /// If ANY item fails JSON validation (`HttpError`) or hits a `UNIQUE` slug conflict
    /// (`DbError`), the ENTIRE batch rolls back atomically!
    ///
    def batchCreateNotes(): WithStatus[Json] \ {Req, HttpError, Auth, Db, DbError} = {
        Auth.requireRole("writer");
        let body = Req.jsonBody();
        let items: List[Json] = match FromJson.decodeAtKey("notes", body) {
            case Ok(xs) => xs
            case Err(_) => HttpError.badRequest("Field 'notes' must be a JSON array")
        };
        HttpError.ensure(not List.isEmpty(items), Status.badRequest(), "Field 'notes' must not be empty");

        let tbl = notesTable();
        let insertedIds = Db.transactionHttp(() ->
            List.map(item -> {
                let slug = requireNonEmptyField("slug", item);
                let title = requireNonEmptyField("title", item);
                let content = requireNonEmptyField("body", item);
                let id = Table.insert(tbl)
                    |> Col.setInsert(colSlug(), slug)
                    |> Col.setInsert(colTitle(), title)
                    |> Col.setInsert(colBody(), content)
                    |> Col.setInsert(colAuthor(), Auth.userName())
                    |> Insert.insertAndGetId;
                ToJson.toJson(id)
            }, items)
        );
        IntoResponse.withStatus(
            Status.created(),
            JObject(Map#{"insertedIds" => JArray(List.toVector(insertedIds))})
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

    ///
    /// Notice: `Middleware.dbErrorToHttp` translates SQLite `ConstraintViolation`
    /// (e.g., duplicate `slug`) directly into a `409 Conflict` JSON error!
    ///
    pub def buildApp(): App[{Db, Logger, Clock}] = {
        let protectedApi = Router.empty()
            |> Router.post("/notes", createNote)
            |> Router.post("/notes/batch", batchCreateNotes)
            |> Router.patch("/notes/:id/archive", archiveNote)
            |> Router.delete("/notes/:id", deleteNote)
            |> Router.withMiddleware(Auth.bearer(verifyToken));

        let publicApi = Router.empty()
            |> Router.get("/notes", listNotes)
            |> Router.get("/notes/:id", getNote)
            |> Router.merge(protectedApi);

        Router.empty()
            |> Router.get("/health", () -> JObject(Map#{"status" => JString("ok")}))
            |> Router.scope("/api", publicApi)
            |> Router.toApp
            |> Middleware.dbErrorToHttp
            |> Middleware.errorJson
            |> Cors.middleware(Cors.permissive())
            |> Middleware.securityHeaders
            |> Middleware.timingHeader
            |> Middleware.requestLogger
    }

}

def main(): Unit \ IO = {
    use Time.Clock;
    use weft::Weft.App;
    use weft::Weft.BehaviorUi;
    use weft::Weft.Db.Sqlite;
    use weft::Weft.DbError;
    use weft::Weft.Migration;
    use weft::Weft.Server;
    use weft::Weft.ServerConfig;

    match Sqlite.open(Sqlite.fileConfig("notes.db")) {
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
                    let app = NotesApp.buildApp();
                    let baseIoApp: App[IO] = req ->
                        run {
                            app(req)
                        } with Sqlite.runWith(db)
                          with Logger.runWithIO
                          with Clock.runWithIO;
                    let portal = BehaviorUi.make("SQLite Notes API", "1.0.0")
                        |> BehaviorUi.withEndpoints(NotesApp.endpointSpecs());
                    let ioApp = BehaviorUi.serve(portal, baseIoApp);

                    println("Starting Weft SQLite Notes server on http://127.0.0.1:8080 (db: notes.db)");
                    println("  Behaviors: http://127.0.0.1:8080/_behaviors  ·  API Docs: http://127.0.0.1:8080/_docs/swagger");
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
