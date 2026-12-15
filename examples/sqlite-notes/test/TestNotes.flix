mod TestNotes {
    use Assert.{assertEq, assertTrue}
    use weft::Weft.Db.Sqlite
    use weft::Weft.DbError
    use weft::Weft.HtmlDoc
    use weft::Weft.HttpError
    use weft::Weft.Json
    use weft::Weft.Migration
    use weft::Weft.Request
    use weft::Weft.Response
    use weft::Weft.Spec
    use weft::Weft.Spec.JourneyReport
    use weft::Weft.Spec.SpecReport
    use weft::Weft.SpecUi
    use weft::Weft.TestAssert
    use weft::Weft.TestEffects
    use weft::Weft.TestSession

    def withTestDb(f: (Request -> Response \ IO) -> a \ IO): Result[String, a] \ IO =
        Sqlite.withInMemory(db -> {
            let _ = run {
                Migration.runAll(NotesApp.migrations())
            } with Sqlite.runWith(db)
              with DbError.runToResult;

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
        })

    def crudAndArchiveJourney(): Result[String, JourneyReport] \ IO =
        withTestDb(app ->
            Spec.captureJourneyUnder(
                "Persistent Notes & RBAC",
                "Writers can create, read, archive, and hit 409 Conflict on duplicate slugs",
                "Create, duplicate slug 409 conflict, read, and archive a note in SQLite",
                () -> {
                    Spec.tag("smoke");
                    region rc {
                        let writer = TestSession.make(rc) |> TestSession.withBearer("writer-token");
                        let notePayload = Json.obj(
                            ("slug", Json.str("first-note")) ::
                            ("title", Json.str("First Note")) ::
                            ("body", Json.str("Stored in SQLite!")) ::
                            Nil
                        );

                        Spec.whenStep("Writer creates a note (201) and duplicate slug hits 409 Conflict", writer, () -> {
                            let rCreate = TestSession.postJson("/api/notes", notePayload, app, writer);
                            TestAssert.created(rCreate);
                            TestAssert.jsonField("author", Json.str("bob"), rCreate);
                            TestAssert.conflict(TestSession.postJson("/api/notes", notePayload, app, writer))
                        });
                        Spec.whenStep("Writer reads and archives note #1", writer, () -> {
                            let rGet = TestSession.getJson("/api/notes/1", app, writer);
                            TestAssert.ok(rGet);
                            TestAssert.jsonField("slug", Json.str("first-note"), rGet);

                            let rArchive = TestSession.patchJson("/api/notes/1/archive", Json.obj(Nil), app, writer);
                            TestAssert.ok(rArchive);
                            TestAssert.jsonField("archived", Json.bool(true), rArchive)
                        })
                    }
                }
            )
        )

    def rbacDeleteJourney(): Result[String, JourneyReport] \ IO =
        withTestDb(app ->
            Spec.captureJourneyUnder(
                "Persistent Notes & RBAC",
                "Only admins can permanently delete notes",
                "Writer receives 403 Forbidden while admin deletes with 204 No Content",
                () -> {
                    Spec.tag("security");
                    region rc {
                        let writer = TestSession.make(rc) |> TestSession.withBearer("writer-token");
                        let admin = TestSession.make(rc) |> TestSession.withBearer("admin-token");
                        let notePayload = Json.obj(
                            ("slug", Json.str("temp-note")) ::
                            ("title", Json.str("Temp")) ::
                            ("body", Json.str("Body")) ::
                            Nil
                        );

                        Spec.givenStep("Writer creates a note to test deletion RBAC", writer, () -> {
                            TestAssert.created(TestSession.postJson("/api/notes", notePayload, app, writer))
                        });
                        Spec.whenStep("Writer gets 403 Forbidden and admin deletes with 204", writer, () -> {
                            TestAssert.forbidden(TestSession.deleteJson("/api/notes/1", app, writer))
                        });
                        Spec.thenStep("Admin permanently deletes note #1", admin, () -> {
                            TestAssert.noContent(TestSession.deleteJson("/api/notes/1", app, admin))
                        })
                    }
                }
            )
        )

    def batchRollbackJourney(): Result[String, JourneyReport] \ IO =
        withTestDb(app ->
            Spec.captureJourneyUnder(
                "Atomic Transactions",
                "Batch note creation rolls back atomically on mid-batch validation error",
                "Mid-batch blank title rolls back earlier SQLite inserts",
                () -> {
                    Spec.tag("transactions");
                    region rc {
                        let writer = TestSession.make(rc) |> TestSession.withBearer("writer-token");
                        let badBatch = Json.obj(
                            ("notes", Json.arr(
                                Json.obj(("slug", Json.str("ok-one")) :: ("title", Json.str("Valid")) :: ("body", Json.str("Body")) :: Nil) ::
                                Json.obj(("slug", Json.str("bad-two")) :: ("title", Json.str("   ")) :: ("body", Json.str("Body")) :: Nil) ::
                                Nil
                            )) :: Nil
                        );

                        Spec.whenStep("POST /api/notes/batch fails on second item with 400 Bad Request", writer, () -> {
                            TestAssert.badRequest(TestSession.postJson("/api/notes/batch", badBatch, app, writer))
                        });
                        Spec.thenStep("GET /api/notes confirms zero rows were committed", writer, () -> {
                            let rList = TestSession.getJson("/api/notes", app, writer);
                            TestAssert.ok(rList);
                            TestAssert.jsonField("count", Json.int(0), rList)
                        })
                    }
                }
            )
        )

    def renderSpecHtml(rep: SpecReport): String =
        HtmlDoc.toHtmlString(
            SpecUi.make("SQLite Notes API", "1.0.0")
                |> SpecUi.withEndpoints(NotesApp.endpointSpecs())
                |> SpecUi.withReport(rep)
                |> SpecUi.renderHtml
        )

    @Test
    def testSqliteNotesE2eJourneysAsLivingSpec(): Unit \ {Assert, IO} = {
        match (crudAndArchiveJourney(), rbacDeleteJourney(), batchRollbackJourney()) {
            case (Ok(jCrud), Ok(jRbac), Ok(jBatch)) =>
                let rep = Spec.report("SQLite Notes API", "1.0.0", jCrud :: jRbac :: jBatch :: Nil)
                    |> Spec.withRouteCoverage(NotesApp.endpointSpecs());
                Spec.assertAll(rep);
                Spec.assertFullCoverage(rep);
                assertEq(expected = 100, Spec.coveragePercent(rep));

                let html = renderSpecHtml(rep);
                assertTrue(String.contains({substr = "SQLite Notes API"}, html));
                assertTrue(String.contains({substr = "3/3 journeys passing"}, html));
                assertTrue(String.contains({substr = "100% route coverage"}, html))
            case (Err(e), _, _) => Assert.fail("CRUD journey SQLite setup failed: ${e}")
            case (_, Err(e), _) => Assert.fail("RBAC journey SQLite setup failed: ${e}")
            case (_, _, Err(e)) => Assert.fail("Batch journey SQLite setup failed: ${e}")
        }
    }

}
