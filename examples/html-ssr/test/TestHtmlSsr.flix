mod TestHtmlSsr {
    use Assert.assertEq
    use weft::Weft.Spec
    use weft::Weft.TestAssert
    use weft::Weft.TestClient
    use weft::Weft.TestEffects
    use weft::Weft.TestSession

    @Test
    def testRenderAddAndToggleTasksPurely(): Unit \ Assert = {
        let app = HtmlSsrApp.buildApp();
        let seed = { id = 1, title = "Write Flix", done = false } :: Nil;

        region rc {
            let browser = TestSession.make(rc);
            let (rHome, rAdd, rAfterAdd, rToggle, rAfterToggle) = run {
                let h1 = TestSession.get("/", app, browser);
                let a = TestSession.postForm("/tasks", ("title", "Ship <Weft>") :: Nil, app, browser);
                let h2 = TestSession.follow(a, app, browser);
                let t = TestSession.postText("/tasks/1/toggle", "", app, browser);
                let h3 = TestSession.follow(t, app, browser);
                (h1, a, h2, t, h3)
            } with HtmlSsrApp.runStorePure(seed)
              with TestEffects.runSilentLogger
              with TestEffects.runFixedClock(1000i64);

            TestAssert.ok(rHome);
            TestAssert.contentTypeContains("text/html", rHome);
            TestAssert.bodyContains("Write Flix", rHome);

            TestAssert.redirectsTo("/?flash=Added", rAdd);

            // Escaped title + flash alert banner rendered safely after PRG redirect
            TestAssert.ok(rAfterAdd);
            TestAssert.bodyContains("Ship &lt;Weft&gt;", rAfterAdd);
            TestAssert.bodyContains("<div class=\"alert\">Added</div>", rAfterAdd);

            TestAssert.redirectsTo("/", rToggle);
            TestAssert.ok(rAfterToggle);
            TestAssert.bodyContains("<span class=\"done\">Write Flix</span>", rAfterToggle);
            assertEq(expected = Some("/"), TestSession.lastUrl(browser))
        }
    }

    @Test
    def testExecutableSpecAndSpecUi(): Unit \ Assert = {
        let report = HtmlSsrApp.runLiveSpecsPure();
        Spec.assertAll(report);
        Spec.assertFullCoverage(report);
        assertEq(expected = 100, Spec.coveragePercent(report));

        let app = HtmlSsrApp.buildApp();
        let page = run {
            TestClient.get("/_specs", app)
        } with HtmlSsrApp.runStorePure(Nil)
          with TestEffects.runSilentLogger
          with TestEffects.runFixedClock(0i64);
        TestAssert.ok(page);
        TestAssert.bodyContains("HTML SSR Tasks", page);
        TestAssert.bodyContains("TaskStore.addTask", page);
        TestAssert.bodyContains("100% route coverage", page)
    }

}
