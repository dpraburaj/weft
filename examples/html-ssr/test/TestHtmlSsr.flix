mod TestHtmlSsr {
    use HtmlSsrApp.TaskStore
    use weft::Weft.Behavior
    use weft::Weft.TestAssert
    use weft::Weft.TestEffects
    use weft::Weft.TestSession

    @Test
    def testVisitorViewsAndAddsTaskWithAutomaticXssEscaping(): Unit \ {IO, Assert} = {
        let baseApp = HtmlSsrApp.buildApp();
        let seed = { id = 1, title = "Write Flix", done = false } :: Nil;
        run {
            Behavior.recordPure("Server-Rendered Task List", "Visitor", "Visitors view existing tasks and add a new task with automatic XSS escaping", baseApp, app -> region rc {
                let browser = TestSession.make(rc);

                Behavior.action("Open the server-rendered task list page", () -> {
                    let rHome = TestSession.get("/", app, browser);
                    TestAssert.ok(rHome);
                    TestAssert.contentTypeContains("text/html", rHome);
                    TestAssert.bodyContainsText("Write Flix", rHome)
                });

                Behavior.action("Submit a new task containing HTML angle brackets", () -> {
                    let rAdd = TestSession.postForm("/tasks", ("title", "Ship <Weft>") :: Nil, app, browser);
                    TestAssert.redirectsTo("/?flash=Added", rAdd);
                    let rAfterAdd = TestSession.follow(rAdd, app, browser);
                    TestAssert.ok(rAfterAdd);
                    TestAssert.bodyContains("Ship &lt;Weft&gt;", rAfterAdd);
                    TestAssert.bodyContains("<div class=\"alert\">Added</div>", rAfterAdd);
                    let tasks = TaskStore.listTasks();
                    TestAssert.eq("Total persisted tasks", 2, List.length(tasks));
                    Behavior.verify("New task stored unescaped in TaskStore", List.exists(t -> t#title == "Ship <Weft>" and not t#done, tasks))
                })
            })
        } with HtmlSsrApp.runStorePure(seed)
          with TestEffects.runSilentLogger
          with TestEffects.runFixedClock(1000i64)
    }

    @Test
    def testVisitorTogglesTaskCompletionViaPrgForm(): Unit \ {IO, Assert} = {
        let baseApp = HtmlSsrApp.buildApp();
        let seed = { id = 1, title = "Write Flix", done = false } :: Nil;
        run {
            Behavior.recordPure("Server-Rendered Task List", "Visitor", "Visitors toggle task completion via Post-Redirect-Get form", baseApp, app -> region rc {
                let browser = TestSession.make(rc);

                Behavior.action("Submit toggle form for task #1 and follow redirect", () -> {
                    let rToggle = TestSession.postText("/tasks/1/toggle", "", app, browser);
                    TestAssert.redirectsTo("/", rToggle);
                    let rAfterToggle = TestSession.follow(rToggle, app, browser);
                    TestAssert.ok(rAfterToggle);
                    TestAssert.bodyContains("<span class=\"done\">Write Flix</span>", rAfterToggle);
                    TestAssert.eq("Browser URL after redirect", Some("/"), TestSession.lastUrl(browser));
                    Behavior.verify("Task #1 marked done in TaskStore", List.exists(t -> t#id == 1 and t#done, TaskStore.listTasks()))
                })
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
            Behavior.recordPure("Form Validation", "Visitor", "Blank task titles are rejected with 400 Bad Request without mutating TaskStore", baseApp, app -> region rc {
                let browser = TestSession.make(rc);
                Behavior.action("Submit whitespace-only task title to POST /tasks", () -> {
                    let res = TestSession.postForm("/tasks", ("title", "   ") :: Nil, app, browser);
                    TestAssert.badRequest(res);
                    TestAssert.bodyContains("cannot be empty", res);
                    TestAssert.eq("TaskStore size remains unchanged", 1, List.length(TaskStore.listTasks()))
                })
            })
        } with HtmlSsrApp.runStorePure(seed)
          with TestEffects.runSilentLogger
          with TestEffects.runFixedClock(1000i64)
    }

    @Test
    def testTogglingNonExistentTaskReturnsNotFound(): Unit \ {IO, Assert} = {
        let baseApp = HtmlSsrApp.buildApp();
        run {
            Behavior.recordPure("Form Validation", "Visitor", "Toggling a non-existent task returns 404 Not Found", baseApp, app -> region rc {
                let browser = TestSession.make(rc);
                Behavior.action("POST /tasks/999/toggle for an unknown task ID", () -> {
                    let res = TestSession.postText("/tasks/999/toggle", "", app, browser);
                    TestAssert.notFound(res)
                })
            })
        } with HtmlSsrApp.runStorePure(Nil)
          with TestEffects.runSilentLogger
          with TestEffects.runFixedClock(1000i64)
    }
}
