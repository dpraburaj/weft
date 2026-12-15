mod TestNotes {
    use Assert.assertEq
    use Assert.assertTrue
    use weft::Weft.Db.Sqlite
    use weft::Weft.DbError
    use weft::Weft.HttpError
    use weft::Weft.Json
    use weft::Weft.Migration
    use weft::Weft.Request
    use weft::Weft.Response
    use weft::Weft.Spec
    use weft::Weft.TestAssert
    use weft::Weft.TestClient
    use weft::Weft.TestEffects
    use weft::Weft.TestSession

    def withTestDb(f: (Request -> Response \ IO) -> Unit \ {Assert, IO}): Unit \ {Assert, IO} =
        match Sqlite.withInMemory(db -> {
            let migRes = run {
                Migration.runAll(NotesApp.migrations())
            } with Sqlite.runWith(db)
              with DbError.runToResult;
            assertTrue(Result.isOk(migRes));

            let app = NotesApp.buildApp();
            let runApp = req ->
                run {
                    app(req)
                } with Sqlite.runWith(db)
                  with DbError.runToHttpError
                  with HttpError.runAsJson
                  with TestEffects.runSilentLogger
                  with TestEffects.runFixedClock(1000i64);

            f(runApp)
        }) {
            case Ok(()) => ()
            case Err(e) => Assert.fail("Failed to open in-memory SQLite: ${e}")
        }

    @Test
    def testCrudConflictAndRbac(): Unit \ {Assert, IO} =
        withTestDb(app -> region rc {
            let writer = TestSession.make(rc) |> TestSession.withBearer("writer-token");
            let admin = TestSession.make(rc) |> TestSession.withBearer("admin-token");
            let notePayload = Json.obj(
                ("slug", Json.str("first-note")) ::
                ("title", Json.str("First Note")) ::
                ("body", Json.str("Stored in SQLite!")) ::
                Nil
            );

            // 1. Create note as writer -> 201 Created
            let rCreate = TestSession.postJson("/api/notes", notePayload, app, writer);
            TestAssert.created(rCreate);
            TestAssert.jsonField("author", Json.str("bob"), rCreate);

            // 2. Duplicate slug -> ConstraintViolation -> 409 Conflict JSON
            TestAssert.conflict(TestSession.postJson("/api/notes", notePayload, app, writer));

            // 3. Writer cannot delete (requires admin) -> 403 Forbidden
            TestAssert.forbidden(TestSession.deleteJson("/api/notes/1", app, writer));

            // 4. Admin can delete -> 204 No Content
            TestAssert.noContent(TestSession.deleteJson("/api/notes/1", app, admin))
        })

    @Test
    def testBatchTransactionRollsBackOnMidBatchError(): Unit \ {Assert, IO} =
        withTestDb(app -> region rc {
            let writer = TestSession.make(rc) |> TestSession.withBearer("writer-token");
            // Second item has empty title -> triggers HttpError mid-transaction -> rolls back first item!
            let badBatch = Json.obj(
                ("notes", Json.arr(
                    Json.obj(("slug", Json.str("ok-one")) :: ("title", Json.str("Valid")) :: ("body", Json.str("Body")) :: Nil) ::
                    Json.obj(("slug", Json.str("bad-two")) :: ("title", Json.str("   ")) :: ("body", Json.str("Body")) :: Nil) ::
                    Nil
                )) :: Nil
            );

            TestAssert.badRequest(TestSession.postJson("/api/notes/batch", badBatch, app, writer));

            // Verify zero rows were persisted because the transaction rolled back!
            let rList = TestSession.getJson("/api/notes", app, writer);
            TestAssert.ok(rList);
            TestAssert.jsonField("count", Json.int(0), rList)
        })

    @Test
    def testExecutableSpecFullCoverageAndSpecUi(): Unit \ {Assert, IO} = {
        let report = NotesApp.runSpecsInMemory();
        Spec.assertAll(report);
        Spec.assertFullCoverage(report);
        assertEq(expected = 100, Spec.coveragePercent(report));

        let app = NotesApp.buildAppWithSpec(Some(report));
        match Sqlite.withInMemory(db -> {
            let page = run {
                TestClient.get("/_specs", app)
            } with Sqlite.runWith(db)
              with DbError.runToHttpError
              with HttpError.runAsJson
              with TestEffects.runSilentLogger
              with TestEffects.runFixedClock(0i64);
            TestAssert.ok(page);
            TestAssert.bodyContains("SQLite Notes API", page);
            TestAssert.bodyContains("3/3 scenarios passing", page);
            TestAssert.bodyContains("100% route coverage", page)
        }) {
            case Ok(()) => ()
            case Err(e) => Assert.fail("In-memory SQLite failed: ${e}")
        }
    }

}
