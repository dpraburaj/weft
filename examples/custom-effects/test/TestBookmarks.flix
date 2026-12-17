mod TestBookmarks {
    use Assert.assertEq
    use weft::Weft.Behavior
    use weft::Weft.Json
    use weft::Weft.TestAssert
    use weft::Weft.TestEffects
    use weft::Weft.TestSession

    @Test
    def testEditorCreatesInspectsAndDeletesBookmarksWithNotifications(): Unit \ {IO, Assert} = {
        let baseApp = BookmarkApp.buildApp();
        let seed = { id = 1, title = "Flix", url = "https://flix.dev", createdBy = "seed" } :: Nil;

        let (_, crudEvents) = run {
            Behavior.recordPure("Bookmark Management & RBAC", "Editor", "Editors create, inspect, and delete bookmarks with audit notifications", baseApp, app -> region rc {
                let editor = TestSession.make(rc) |> TestSession.withBearer("editor-token");
                let rList = TestSession.getJson("/bookmarks", app, editor);
                TestAssert.ok(rList);
                TestAssert.jsonField("count", Json.int(1), rList);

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
                TestAssert.jsonField("createdBy", Json.str("ada"), rCreate);

                let rGet = TestSession.getJson("/bookmarks/2", app, editor);
                TestAssert.ok(rGet);
                TestAssert.jsonField("title", Json.str("Weft Docs"), rGet);
                TestAssert.noContent(TestSession.deleteJson("/bookmarks/2", app, editor))
            })
        } with BookmarkDomain.runStorePure(seed)
          with BookmarkDomain.runNotifierCollecting
          with TestEffects.runSilentLogger
          with TestEffects.runFixedClock(1000i64);

        assertEq(
            expected =
                ("bookmark.created", "ada added 'Weft Docs'") ::
                ("bookmark.deleted", "ada deleted #2") ::
                Nil,
            crudEvents
        )
    }

    @Test
    def testUnauthorizedAndViewerCallersCannotMutateBookmarks(): Unit \ {IO, Assert} = {
        let baseApp = BookmarkApp.buildApp();
        let payload = Json.obj(("title", Json.str("Test")) :: ("url", Json.str("https://example.com")) :: Nil);
        let (_, rbacEvents) = run {
            Behavior.recordPure("Bookmark Management & RBAC", "Viewer", "Unauthorized and viewer callers cannot mutate bookmarks", baseApp, app -> region rc {
                let anon = TestSession.make(rc);
                let viewer = TestSession.make(rc) |> TestSession.withBearer("viewer-token");
                TestAssert.unauthorized(TestSession.postJson("/bookmarks", payload, app, anon));
                TestAssert.forbidden(TestSession.postJson("/bookmarks", payload, app, viewer))
            })
        } with BookmarkDomain.runStorePure(Nil)
          with BookmarkDomain.runNotifierCollecting
          with TestEffects.runSilentLogger
          with TestEffects.runFixedClock(0i64);

        assertEq(expected = Nil, rbacEvents)
    }
}
