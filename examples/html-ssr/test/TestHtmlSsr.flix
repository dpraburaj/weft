mod TestHtmlSsr {
    use Assert.{assertEq, assertTrue}
    use HtmlSsrApp.TaskStore
    use weft::Weft.HtmlDoc
    use weft::Weft.Spec
    use weft::Weft.SpecUi
    use weft::Weft.TestAssert
    use weft::Weft.TestEffects
    use weft::Weft.TestSession

    @Test
    def testRenderAddAndToggleTasksE2eAsLivingSpec(): Unit \ Assert = {
        let app = HtmlSsrApp.buildApp();
        let seed = { id = 1, title = "Write Flix", done = false } :: Nil;

        let jFlow = run {
            Spec.journeyUnder(
                "Server-Rendered Task List",
                "Users can view, add (with automatic XSS escaping), and toggle tasks via PRG forms",
                "Adding a task escapes HTML characters and toggling marks it complete",
                () -> {
                    Spec.tag("smoke");
                    region rc {
                        let browser = TestSession.make(rc);
                        Spec.whenStep("Visitor opens GET / and sees seeded task", browser, () -> {
                            let rHome = TestSession.get("/", app, browser);
                            TestAssert.ok(rHome);
                            TestAssert.contentTypeContains("text/html", rHome);
                            TestAssert.bodyContains("Write Flix", rHome)
                        });
                        Spec.whenStep("Visitor submits form with HTML tags and follows PRG redirect", browser, () -> {
                            let rAdd = TestSession.postForm("/tasks", ("title", "Ship <Weft>") :: Nil, app, browser);
                            TestAssert.redirectsTo("/?flash=Added", rAdd);
                            let rAfterAdd = TestSession.follow(rAdd, app, browser);
                            TestAssert.ok(rAfterAdd);
                            TestAssert.bodyContains("Ship &lt;Weft&gt;", rAfterAdd);
                            TestAssert.bodyContains("<div class=\"alert\">Added</div>", rAfterAdd)
                        });
                        Spec.whenStep("Visitor toggles task #1 and sees completed state", browser, () -> {
                            let rToggle = TestSession.postText("/tasks/1/toggle", "", app, browser);
                            TestAssert.redirectsTo("/", rToggle);
                            let rAfterToggle = TestSession.follow(rToggle, app, browser);
                            TestAssert.ok(rAfterToggle);
                            TestAssert.bodyContains("<span class=\"done\">Write Flix</span>", rAfterToggle);
                            assertEq(expected = Some("/"), TestSession.lastUrl(browser))
                        });
                        Spec.check("TaskStore holds both tasks with task #1 marked done", () -> {
                            let tasks = TaskStore.listTasks();
                            assertEq(expected = 2, List.length(tasks));
                            assertTrue(List.exists(t -> t#id == 1 and t#done, tasks));
                            assertTrue(List.exists(t -> t#title == "Ship <Weft>" and not t#done, tasks))
                        })
                    }
                }
            )
        } with HtmlSsrApp.runStorePure(seed)
          with TestEffects.runSilentLogger
          with TestEffects.runFixedClock(1000i64);

        let jBlank = run {
            Spec.journeyUnder(
                "Server-Rendered Task List",
                "Blank task titles are rejected without mutating TaskStore",
                "Submitting a whitespace-only task returns 400 Bad Request",
                () -> {
                    region rc {
                        let browser = TestSession.make(rc);
                        Spec.whenStep("POST /tasks with whitespace title fails with 400", browser, () -> {
                            TestAssert.badRequest(TestSession.postForm("/tasks", ("title", "   ") :: Nil, app, browser))
                        });
                        Spec.check("TaskStore remains unchanged", () -> {
                            assertEq(expected = 1, List.length(TaskStore.listTasks()))
                        })
                    }
                }
            )
        } with HtmlSsrApp.runStorePure(seed)
          with TestEffects.runSilentLogger
          with TestEffects.runFixedClock(1000i64);

        let rep = Spec.report("HTML SSR Tasks", "1.0.0", jFlow :: jBlank :: Nil)
            |> Spec.withRouteCoverage(HtmlSsrApp.endpointSpecs());
        Spec.assertAll(rep);
        Spec.assertFullCoverage(rep);
        assertEq(expected = 100, Spec.coveragePercent(rep));

        let html = HtmlDoc.toHtmlString(
            SpecUi.make("HTML SSR Tasks", "1.0.0")
                |> SpecUi.withEndpoints(HtmlSsrApp.endpointSpecs())
                |> SpecUi.withReport(rep)
                |> SpecUi.renderHtml
        );
        assertTrue(String.contains({substr = "HTML SSR Tasks"}, html));
        assertTrue(String.contains({substr = "2/2 journeys passing"}, html));
        assertTrue(String.contains({substr = "100% route coverage"}, html))
    }

}
