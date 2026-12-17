mod TestNotes {
    use weft::Weft.App
    use weft::Weft.Behavior
    use weft::Weft.Db.Sqlite
    use weft::Weft.DbError
    use weft::Weft.HttpError
    use weft::Weft.Json
    use weft::Weft.Migration
    use weft::Weft.TestAssert
    use weft::Weft.TestEffects
    use weft::Weft.TestSession

    def withTestDb(f: App[IO] -> Unit \ {IO, Assert}): Unit \ {IO, Assert} =
        match Sqlite.withInMemory(db -> {
            let _ = run {
                Migration.runAll(NotesApp.migrations())
            } with Sqlite.runWith(db)
              with DbError.runToResult;

            let app = NotesApp.buildApp();
            let runApp: App[IO] = req ->
                run {
                    app(req)
                } with Sqlite.runWith(db)
                  with DbError.runToHttpError
                  with HttpError.runAsJson
                  with TestEffects.runSilentLogger
                  with TestEffects.runFixedClock(1000i64);

            f(runApp)
        }) {
            case Ok(())   => ()
            case Err(msg) => Assert.fail("SQLite setup failed: ${msg}")
        }

    @Test
    def testWriterCreatesReadsArchivesAndHits409OnDuplicateSlug(): Unit \ {IO, Assert} =
        withTestDb(baseApp ->
            Behavior.record(
                "Persistent Notes & RBAC",
                "Writer",
                "Writers create, read, archive, and receive 409 Conflict on duplicate slugs",
                baseApp,
                app -> region rc {
                    let writer = TestSession.make(rc) |> TestSession.withBearer("writer-token");
                    let notePayload = Json.obj(
                        ("slug", Json.str("first-note")) ::
                        ("title", Json.str("First Note")) ::
                        ("body", Json.str("Stored in SQLite!")) ::
                        Nil
                    );

                    let rCreate = TestSession.postJson("/api/notes", notePayload, app, writer);
                    TestAssert.created(rCreate);
                    TestAssert.jsonField("author", Json.str("bob"), rCreate);
                    TestAssert.conflict(TestSession.postJson("/api/notes", notePayload, app, writer));

                    let rGet = TestSession.getJson("/api/notes/1", app, writer);
                    TestAssert.ok(rGet);
                    TestAssert.jsonField("slug", Json.str("first-note"), rGet);

                    let rArchive = TestSession.patchJson("/api/notes/1/archive", Json.obj(Nil), app, writer);
                    TestAssert.ok(rArchive);
                    TestAssert.jsonField("archived", Json.bool(true), rArchive)
                }
            )
        )

    @Test
    def testOnlyAdminsCanPermanentlyDeleteNotes(): Unit \ {IO, Assert} =
        withTestDb(baseApp ->
            Behavior.record(
                "Persistent Notes & RBAC",
                "Admin",
                "Writers receive 403 Forbidden while admins permanently delete notes",
                baseApp,
                app -> region rc {
                    let writer = TestSession.make(rc) |> TestSession.withBearer("writer-token");
                    let admin = TestSession.make(rc) |> TestSession.withBearer("admin-token");
                    let notePayload = Json.obj(
                        ("slug", Json.str("temp-note")) ::
                        ("title", Json.str("Temp")) ::
                        ("body", Json.str("Body")) ::
                        Nil
                    );

                    TestAssert.created(TestSession.postJson("/api/notes", notePayload, app, writer));
                    TestAssert.forbidden(TestSession.deleteJson("/api/notes/1", app, writer));
                    TestAssert.noContent(TestSession.deleteJson("/api/notes/1", app, admin))
                }
            )
        )

    @Test
    def testBatchCreationRollsBackAtomicallyOnMidBatchValidationError(): Unit \ {IO, Assert} =
        withTestDb(baseApp ->
            Behavior.record(
                "Atomic Transactions",
                "Writer",
                "Batch note creation rolls back atomically on mid-batch validation error",
                baseApp,
                app -> region rc {
                    let writer = TestSession.make(rc) |> TestSession.withBearer("writer-token");
                    let badBatch = Json.obj(
                        ("notes", Json.arr(
                            Json.obj(("slug", Json.str("ok-one")) :: ("title", Json.str("Valid")) :: ("body", Json.str("Body")) :: Nil) ::
                            Json.obj(("slug", Json.str("bad-two")) :: ("title", Json.str("   ")) :: ("body", Json.str("Body")) :: Nil) ::
                            Nil
                        )) :: Nil
                    );

                    TestAssert.badRequest(TestSession.postJson("/api/notes/batch", badBatch, app, writer));
                    let rList = TestSession.getJson("/api/notes", app, writer);
                    TestAssert.ok(rList);
                    TestAssert.jsonField("count", Json.int(0), rList)
                }
            )
        )
}
