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
    def testWriterCreatesReadsAndArchivesNote(): Unit \ {IO, Assert} =
        withTestDb(baseApp ->
            Behavior.record(
                "Persistent Notes",
                "Writer",
                "Writers create, read, and archive notes stored in SQLite",
                baseApp,
                app -> region rc {
                    let writer = TestSession.make(rc) |> TestSession.withBearer("writer-token");
                    let notePayload = Json.obj(
                        ("slug", Json.str("first-note")) ::
                        ("title", Json.str("First Note")) ::
                        ("body", Json.str("Stored in SQLite!")) ::
                        Nil
                    );

                    Behavior.action("Create a new note as writer", () -> {
                        let rCreate = TestSession.postJson("/api/notes", notePayload, app, writer);
                        TestAssert.created(rCreate);
                        TestAssert.jsonPathEq("author", Json.str("bob"), rCreate);
                        TestAssert.jsonPathEq("archived", Json.bool(false), rCreate)
                    });

                    Behavior.action("Read back the persisted note by ID", () -> {
                        let rGet = TestSession.getJson("/api/notes/1", app, writer);
                        TestAssert.ok(rGet);
                        TestAssert.jsonPathEq("slug", Json.str("first-note"), rGet)
                    });

                    Behavior.action("Archive the note", () -> {
                        let rArchive = TestSession.patchJson("/api/notes/1/archive", Json.obj(Nil), app, writer);
                        TestAssert.ok(rArchive);
                        TestAssert.jsonPathEq("archived", Json.bool(true), rArchive)
                    });

                    Behavior.action("Verify default list hides archived notes", () -> {
                        let rActive = TestSession.getJson("/api/notes", app, writer);
                        TestAssert.ok(rActive);
                        TestAssert.jsonPathEq("count", Json.int(0), rActive)
                    });

                    Behavior.action("Verify ?archived=true includes archived notes", () -> {
                        let rAll = TestSession.getJson("/api/notes?archived=true", app, writer);
                        TestAssert.ok(rAll);
                        TestAssert.jsonPathEq("count", Json.int(1), rAll)
                    })
                }
            )
        )

    @Test
    def testDuplicateNoteSlugReturnsConflict(): Unit \ {IO, Assert} =
        withTestDb(baseApp ->
            Behavior.record(
                "Persistent Notes",
                "Writer",
                "Creating a note with a duplicate slug returns 409 Conflict",
                baseApp,
                app -> region rc {
                    let writer = TestSession.make(rc) |> TestSession.withBearer("writer-token");
                    let notePayload = Json.obj(
                        ("slug", Json.str("unique-slug")) ::
                        ("title", Json.str("Original Note")) ::
                        ("body", Json.str("First copy")) ::
                        Nil
                    );

                    Behavior.action("Create initial note with slug 'unique-slug'", () -> {
                        let rFirst = TestSession.postJson("/api/notes", notePayload, app, writer);
                        TestAssert.created(rFirst)
                    });

                    Behavior.action("Attempt to create a second note with the same slug", () -> {
                        let rDup = TestSession.postJson("/api/notes", notePayload, app, writer);
                        TestAssert.conflict(rDup)
                    })
                }
            )
        )

    @Test
    def testOnlyAdminsCanPermanentlyDeleteNotes(): Unit \ {IO, Assert} =
        withTestDb(baseApp ->
            Behavior.record(
                "Access Control",
                "Admin",
                "Only admins can permanently delete notes while writers receive 403 Forbidden",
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

                    Behavior.action("Writer creates a note", () -> {
                        TestAssert.created(TestSession.postJson("/api/notes", notePayload, app, writer))
                    });

                    Behavior.action("Writer attempt to delete note is rejected with 403 Forbidden", () -> {
                        TestAssert.forbidden(TestSession.deleteJson("/api/notes/1", app, writer))
                    });

                    Behavior.action("Admin permanently deletes the note", () -> {
                        TestAssert.noContent(TestSession.deleteJson("/api/notes/1", app, admin))
                    });

                    Behavior.action("Confirm deleted note returns 404 Not Found", () -> {
                        TestAssert.notFound(TestSession.getJson("/api/notes/1", app, admin))
                    })
                }
            )
        )

    @Test
    def testBatchCreationPersistsAllNotesAtomically(): Unit \ {IO, Assert} =
        withTestDb(baseApp ->
            Behavior.record(
                "Atomic Transactions",
                "Writer",
                "Batch note creation persists every valid note in one transaction",
                baseApp,
                app -> region rc {
                    let writer = TestSession.make(rc) |> TestSession.withBearer("writer-token");
                    let validBatch = Json.obj(
                        ("notes", Json.arr(
                            Json.obj(("slug", Json.str("batch-1")) :: ("title", Json.str("First")) :: ("body", Json.str("One")) :: Nil) ::
                            Json.obj(("slug", Json.str("batch-2")) :: ("title", Json.str("Second")) :: ("body", Json.str("Two")) :: Nil) ::
                            Nil
                        )) :: Nil
                    );

                    Behavior.action("Submit valid 2-note batch to POST /api/notes/batch", () -> {
                        let res = TestSession.postJson("/api/notes/batch", validBatch, app, writer);
                        TestAssert.created(res)
                    });

                    Behavior.action("Verify both notes are persisted in SQLite", () -> {
                        let rList = TestSession.getJson("/api/notes", app, writer);
                        TestAssert.ok(rList);
                        TestAssert.jsonPathEq("count", Json.int(2), rList)
                    })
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

                    Behavior.action("Submit batch with an invalid second item", () -> {
                        TestAssert.badRequest(TestSession.postJson("/api/notes/batch", badBatch, app, writer))
                    });

                    Behavior.action("Confirm zero notes were persisted after rollback", () -> {
                        let rList = TestSession.getJson("/api/notes", app, writer);
                        TestAssert.ok(rList);
                        TestAssert.jsonPathEq("count", Json.int(0), rList)
                    })
                }
            )
        )
}
