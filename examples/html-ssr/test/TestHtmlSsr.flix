mod TestHtmlSsr {
    use Assert.{assertEq, assertTrue}
    use HtmlSsrApp.TaskStore
    use weft::Weft.Behavior
    use weft::Weft.TestAssert
    use weft::Weft.TestEffects
    use weft::Weft.TestSession

    @Test
    def testVisitorViewsAddsWithXssEscapingAndTogglesTasks(): Unit \ {IO, Assert} = {
        let baseApp = HtmlSsrApp.buildApp();
        let seed = { id = 1, title = "Write Flix", done = false } :: Nil;
        run {
            Behavior.recordPure("Server-Rendered Task List", "Visitor", "Users view, add (with automatic XSS escaping), and toggle tasks via PRG forms", baseApp, app -> region rc {
                let browser = TestSession.make(rc);
                let rHome = TestSession.get("/", app, browser);
                TestAssert.ok(rHome);
                TestAssert.contentTypeContains("text/html", rHome);
                TestAssert.bodyContains("Write Flix", rHome);

                let rAdd = TestSession.postForm("/tasks", ("title", "Ship <Weft>") :: Nil, app, browser);
                TestAssert.redirectsTo("/?flash=Added", rAdd);
                let rAfterAdd = TestSession.follow(rAdd, app, browser);
                TestAssert.ok(rAfterAdd);
                TestAssert.bodyContains("Ship &lt;Weft&gt;", rAfterAdd);
                TestAssert.bodyContains("<div class=\"alert\">Added</div>", rAfterAdd);

                let rToggle = TestSession.postText("/tasks/1/toggle", "", app, browser);
                TestAssert.redirectsTo("/", rToggle);
                let rAfterToggle = TestSession.follow(rToggle, app, browser);
                TestAssert.ok(rAfterToggle);
                TestAssert.bodyContains("<span class=\"done\">Write Flix</span>", rAfterToggle);
                assertEq(expected = Some("/"), TestSession.lastUrl(browser));

                let tasks = TaskStore.listTasks();
                assertEq(expected = 2, List.length(tasks));
                assertTrue(List.exists(t -> t#id == 1 and t#done, tasks));
                assertTrue(List.exists(t -> t#title == "Ship <Weft>" and not t#done, tasks))
            })
        } with HtmlSsrApp.runStorePure(seed)
          with TestEffects.runSilentLogger
          with TestEffects.runFixedClock(1000i64)
    }

    @Test
    def testBlankTaskTitleIsRejectedWithoutMutatingStore(): Unit \ {IO, Assert} = {
        let baseApp = HtmlSsrApp.buildApp();
        let seed = { id = 1, title = "Write Flix", done = false } :: Nil;
        run {
            Behavior.recordPure("Server-Rendered Task List", "Visitor", "Blank task titles are rejected with 400 without mutating TaskStore", baseApp, app -> region rc {
                let browser = TestSession.make(rc);
                TestAssert.badRequest(TestSession.postForm("/tasks", ("title", "   ") :: Nil, app, browser));
                assertEq(expected = 1, List.length(TaskStore.listTasks()))
            })
        } with HtmlSsrApp.runStorePure(seed)
          with TestEffects.runSilentLogger
          with TestEffects.runFixedClock(1000i64)
    }
}
