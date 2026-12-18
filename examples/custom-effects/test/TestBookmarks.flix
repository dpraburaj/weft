mod TestBookmarks {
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
            Behavior.recordPure("Bookmark Management", "Editor", "Editors list, create, inspect, and delete bookmarks with audit notifications", baseApp, app -> region rc {
                let editor = TestSession.make(rc) |> TestSession.withBearer("editor-token");

                Behavior.action("List seeded bookmarks", () -> {
                    let rList = TestSession.getJson("/bookmarks", app, editor);
                    TestAssert.ok(rList);
                    TestAssert.jsonPathEq("count", Json.int(1), rList)
                });

                Behavior.action("Create a new bookmark as editor", () -> {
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
                    TestAssert.jsonPathEq("createdBy", Json.str("ada"), rCreate);
                    TestAssert.jsonPathEq("title", Json.str("Weft Docs"), rCreate)
                });

                Behavior.action("Fetch newly created bookmark by ID", () -> {
                    let rGet = TestSession.getJson("/bookmarks/2", app, editor);
                    TestAssert.ok(rGet);
                    TestAssert.jsonPathEq("title", Json.str("Weft Docs"), rGet)
                });

                Behavior.action("Delete bookmark #2", () -> {
                    let rDel = TestSession.deleteJson("/bookmarks/2", app, editor);
                    TestAssert.noContent(rDel)
                });

                Behavior.action("Confirm deleted bookmark returns 404 Not Found", () -> {
                    let rMissing = TestSession.getJson("/bookmarks/2", app, editor);
                    TestAssert.notFound(rMissing)
                })
            })
        } with BookmarkDomain.runStorePure(seed)
          with BookmarkDomain.runNotifierCollecting
          with TestEffects.runSilentLogger
          with TestEffects.runFixedClock(1000i64);

        TestAssert.eq(
            "Notifier audit events",
            ("bookmark.created", "ada added 'Weft Docs'") ::
            ("bookmark.deleted", "ada deleted #2") ::
            Nil,
            crudEvents
        )
    }

    @Test
    def testUnauthenticatedCallerCannotCreateBookmark(): Unit \ {IO, Assert} = {
        let baseApp = BookmarkApp.buildApp();
        let payload = Json.obj(("title", Json.str("Test")) :: ("url", Json.str("https://example.com")) :: Nil);
        let (_, events) = run {
            Behavior.recordPure("Access Control", "Anonymous", "Unauthenticated callers receive 401 Unauthorized on bookmark creation", baseApp, app -> region rc {
                let anon = TestSession.make(rc);
                Behavior.action("Submit POST /bookmarks without a Bearer token", () -> {
                    let res = TestSession.postJson("/bookmarks", payload, app, anon);
                    TestAssert.unauthorized(res)
                })
            })
        } with BookmarkDomain.runStorePure(Nil)
          with BookmarkDomain.runNotifierCollecting
          with TestEffects.runSilentLogger
          with TestEffects.runFixedClock(0i64);

        TestAssert.eq("Audit notifications emitted", Nil, events)
    }

    @Test
    def testViewerRoleCannotCreateBookmark(): Unit \ {IO, Assert} = {
        let baseApp = BookmarkApp.buildApp();
        let payload = Json.obj(("title", Json.str("Test")) :: ("url", Json.str("https://example.com")) :: Nil);
        let (_, events) = run {
            Behavior.recordPure("Access Control", "Viewer", "Viewer role receives 403 Forbidden when attempting to create bookmarks", baseApp, app -> region rc {
                let viewer = TestSession.make(rc) |> TestSession.withBearer("viewer-token");
                Behavior.action("Submit POST /bookmarks with viewer-only Bearer token", () -> {
                    let res = TestSession.postJson("/bookmarks", payload, app, viewer);
                    TestAssert.forbidden(res)
                })
            })
        } with BookmarkDomain.runStorePure(Nil)
          with BookmarkDomain.runNotifierCollecting
          with TestEffects.runSilentLogger
          with TestEffects.runFixedClock(0i64);

        TestAssert.eq("Audit notifications emitted", Nil, events)
    }

    @Test
    def testInvalidBookmarkUrlIsRejectedWithBadRequest(): Unit \ {IO, Assert} = {
        let baseApp = BookmarkApp.buildApp();
        let badPayload = Json.obj(("title", Json.str("Local File")) :: ("url", Json.str("ftp://files.local")) :: Nil);
        let (_, events) = run {
            Behavior.recordPure("Bookmark Management", "Editor", "Non-HTTP bookmark URLs are rejected with 400 Bad Request", baseApp, app -> region rc {
                let editor = TestSession.make(rc) |> TestSession.withBearer("editor-token");
                Behavior.action("Submit bookmark with non-HTTP URL scheme", () -> {
                    let res = TestSession.postJson("/bookmarks", badPayload, app, editor);
                    TestAssert.badRequest(res);
                    TestAssert.bodyContains("http:// or https://", res)
                })
            })
        } with BookmarkDomain.runStorePure(Nil)
          with BookmarkDomain.runNotifierCollecting
          with TestEffects.runSilentLogger
          with TestEffects.runFixedClock(0i64);

        TestAssert.eq("Audit notifications emitted", Nil, events)
    }
}
