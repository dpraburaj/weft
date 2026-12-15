mod TestBookmarks {
    use Assert.{assertEq, assertTrue}
    use weft::Weft.HtmlDoc
    use weft::Weft.Json
    use weft::Weft.Spec
    use weft::Weft.SpecUi
    use weft::Weft.TestAssert
    use weft::Weft.TestEffects
    use weft::Weft.TestSession

    ///
    /// Notice the effect signature: `Unit \ Assert` — ZERO `IO`!
    /// Real E2E journeys exercise routing, Bearer RBAC, `BookmarkStore`, and `Notifier`,
    /// asserting directly on the collected `events` list from `runNotifierCollecting`
    /// while producing a living `SpecReport` with 100% route coverage.
    ///
    @Test
    def testBookmarkE2eJourneysAsLivingSpec(): Unit \ Assert = {
        let app = BookmarkApp.buildApp();
        let seed = { id = 1, title = "Flix", url = "https://flix.dev", createdBy = "seed" } :: Nil;

        let (jCrud, crudEvents) = run {
            Spec.journeyUnder(
                "Bookmark Management & RBAC",
                "Editors can create, inspect, and delete bookmarks with audit notifications",
                "Editor creates, fetches, and deletes a bookmark",
                () -> {
                    Spec.tag("smoke");
                    region rc {
                        let editor = TestSession.make(rc) |> TestSession.withBearer("editor-token");
                        Spec.whenStep("Editor lists seeded bookmarks", editor, () -> {
                            let rList = TestSession.getJson("/bookmarks", app, editor);
                            TestAssert.ok(rList);
                            TestAssert.jsonField("count", Json.int(1), rList)
                        });
                        Spec.whenStep("Editor creates a new bookmark", editor, () -> {
                            let rCreate = TestSession.postJson(
                                "/bookmarks",
                                Json.obj(
                                    ("title", Json.str("Weft Docs")) ::
                                    ("url", Json.str("https://github.com/dpraburaj/weft")) ::
                                    Nil
                                ),
                                app,
                                editor
                            );
                            TestAssert.created(rCreate);
                            TestAssert.jsonField("createdBy", Json.str("ada"), rCreate)
                        });
                        Spec.whenStep("Editor fetches bookmark #2 and deletes it", editor, () -> {
                            let rGet = TestSession.getJson("/bookmarks/2", app, editor);
                            TestAssert.ok(rGet);
                            TestAssert.jsonField("title", Json.str("Weft Docs"), rGet);
                            TestAssert.noContent(TestSession.deleteJson("/bookmarks/2", app, editor))
                        })
                    }
                }
            )
        } with BookmarkDomain.runStorePure(seed)
          with BookmarkDomain.runNotifierCollecting
          with TestEffects.runSilentLogger
          with TestEffects.runFixedClock(1000i64);

        // Assert directly on real collected Notifier outcomes (no effect spies!)
        assertEq(
            expected =
                ("bookmark.created", "ada added 'Weft Docs'") ::
                ("bookmark.deleted", "ada deleted #2") ::
                Nil,
            crudEvents
        );

        let payload = Json.obj(("title", Json.str("Test")) :: ("url", Json.str("https://example.com")) :: Nil);
        let (jRbac, rbacEvents) = run {
            Spec.journeyUnder(
                "Bookmark Management & RBAC",
                "Unauthorized and viewer callers cannot mutate bookmarks",
                "Anonymous caller gets 401 and viewer role gets 403 without emitting notifications",
                () -> {
                    Spec.tag("security");
                    region rc {
                        let anon = TestSession.make(rc);
                        let viewer = TestSession.make(rc) |> TestSession.withBearer("viewer-token");
                        Spec.whenStep("Anonymous caller tries to create a bookmark", anon, () -> {
                            TestAssert.unauthorized(TestSession.postJson("/bookmarks", payload, app, anon))
                        });
                        Spec.whenStep("Viewer caller tries to create a bookmark", viewer, () -> {
                            TestAssert.forbidden(TestSession.postJson("/bookmarks", payload, app, viewer))
                        })
                    }
                }
            )
        } with BookmarkDomain.runStorePure(Nil)
          with BookmarkDomain.runNotifierCollecting
          with TestEffects.runSilentLogger
          with TestEffects.runFixedClock(0i64);

        assertEq(expected = Nil, rbacEvents);

        let rep = Spec.report("Bookmarks API", "1.0.0", jCrud :: jRbac :: Nil)
            |> Spec.withRouteCoverage(BookmarkApp.endpointSpecs());
        Spec.assertAll(rep);
        Spec.assertFullCoverage(rep);
        assertEq(expected = 100, Spec.coveragePercent(rep));

        let html = HtmlDoc.toHtmlString(
            SpecUi.make("Bookmarks API", "1.0.0")
                |> SpecUi.withEndpoints(BookmarkApp.endpointSpecs())
                |> SpecUi.withReport(rep)
                |> SpecUi.renderHtml
        );
        assertTrue(String.contains({substr = "Bookmarks API"}, html));
        assertTrue(String.contains({substr = "2/2 journeys passing"}, html));
        assertTrue(String.contains({substr = "seq-svg"}, html))
    }

}
