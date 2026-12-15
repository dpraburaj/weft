mod TestBookmarks {
    use Assert.assertEq
    use weft::Weft.Json
    use weft::Weft.Spec
    use weft::Weft.TestAssert
    use weft::Weft.TestClient
    use weft::Weft.TestEffects
    use weft::Weft.TestSession

    ///
    /// Notice the effect signature: `Unit \ Assert` — ZERO `IO`!
    /// The entire HTTP app (routing, JSON parsing, Bearer auth, RBAC, custom
    /// `BookmarkStore` + `Notifier` domain effects, logging, timing) runs purely.
    ///
    @Test
    def testFullBookmarkWorkflowPurely(): Unit \ Assert = {
        let app = BookmarkApp.buildApp();
        let seed = { id = 1, title = "Flix", url = "https://flix.dev", createdBy = "seed" } :: Nil;

        let ((rList, rCreate, rGet, rDelete), events) = run {
            region rc {
                let editor = TestSession.make(rc) |> TestSession.withBearer("editor-token");
                let l = TestSession.getJson("/bookmarks", app, editor);
                let c = TestSession.postJson(
                    "/bookmarks",
                    Json.obj(
                        ("title", Json.str("Weft Docs")) ::
                        ("url", Json.str("https://github.com/dpraburaj/weft")) ::
                        Nil
                    ),
                    app,
                    editor
                );
                let g = TestSession.getJson("/bookmarks/2", app, editor);
                let d = TestSession.deleteJson("/bookmarks/2", app, editor);
                (l, c, g, d)
            }
        } with BookmarkDomain.runStorePure(seed)
          with BookmarkDomain.runNotifierCollecting
          with TestEffects.runSilentLogger
          with TestEffects.runFixedClock(1000i64);

        TestAssert.ok(rList);
        TestAssert.jsonField("count", Json.int(1), rList);

        TestAssert.created(rCreate);
        TestAssert.jsonField("createdBy", Json.str("ada"), rCreate);

        TestAssert.ok(rGet);
        TestAssert.jsonField("title", Json.str("Weft Docs"), rGet);

        TestAssert.noContent(rDelete);
        assertEq(
            expected =
                ("bookmark.created", "ada added 'Weft Docs'") ::
                ("bookmark.deleted", "ada deleted #2") ::
                Nil,
            events
        )
    }

    @Test
    def testAuthAndRoleEnforcement(): Unit \ Assert = {
        let app = BookmarkApp.buildApp();
        let payload = Json.obj(("title", Json.str("Test")) :: ("url", Json.str("https://example.com")) :: Nil);

        let ((rNoAuth, rViewer), events) = run {
            region rc {
                let anon = TestSession.make(rc);
                let viewer = TestSession.make(rc) |> TestSession.withBearer("viewer-token");
                let noAuth = TestSession.postJson("/bookmarks", payload, app, anon);
                let viewerRes = TestSession.postJson("/bookmarks", payload, app, viewer);
                (noAuth, viewerRes)
            }
        } with BookmarkDomain.runStorePure(Nil)
          with BookmarkDomain.runNotifierCollecting
          with TestEffects.runSilentLogger
          with TestEffects.runFixedClock(0i64);

        TestAssert.unauthorized(rNoAuth);
        TestAssert.forbidden(rViewer);
        assertEq(expected = Nil, events)
    }

    @Test
    def testExecutableSpecWithNotifierTraceAndSpecUi(): Unit \ Assert = {
        let report = BookmarkApp.runLiveSpecsPure();
        Spec.assertAll(report);
        Spec.assertFullCoverage(report);
        assertEq(expected = 100, Spec.coveragePercent(report));

        let app = BookmarkApp.buildApp();
        let (specsPage, _) = run {
            TestClient.get("/_specs", app)
        } with BookmarkDomain.runStorePure(Nil)
          with BookmarkDomain.runNotifierCollecting
          with TestEffects.runSilentLogger
          with TestEffects.runFixedClock(0i64);
        TestAssert.ok(specsPage);
        TestAssert.bodyContains("Bookmarks API", specsPage);
        TestAssert.bodyContains("Notifier.bookmark.created", specsPage);
        TestAssert.bodyContains("seq-svg", specsPage)
    }

}
