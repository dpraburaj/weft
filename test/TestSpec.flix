mod TestSpec {
    use Assert.{assertEq, assertFalse, assertTrue}
    use Weft.App
    use Weft.Codec
    use Weft.ContractRouter
    use Weft.Email
    use Weft.Endpoint
    use Weft.HttpError
    use Weft.JobSpec
    use Weft.JobStore
    use Weft.Json
    use Weft.Mailer
    use Weft.Middleware
    use Weft.Req
    use Weft.Response
    use Weft.Router
    use Weft.Spec
    use Weft.Status
    use Weft.TestAssert
    use Weft.TestSession
    use Weft.ValidationError

    enum CreateTask {
        case CreateTask({ title = String, priority = String })
    }

    enum TaskView {
        case TaskView({ id = Int64, title = String, priority = String })
    }

    def createTaskCodec(): Codec[CreateTask] =
        Codec.obj("CreateTask", t -> p -> CreateTask.CreateTask({ title = t, priority = p }))
            |> Codec.reqField("title",    x -> { let CreateTask.CreateTask(r) = x; r#title },    Codec.nonEmptyString() |> Codec.maxLength(80))
            |> Codec.reqField("priority", x -> { let CreateTask.CreateTask(r) = x; r#priority }, Codec.oneOf("low" :: "normal" :: "high" :: Nil))
            |> Codec.finish

    def taskViewCodec(): Codec[TaskView] =
        Codec.obj("TaskView", id -> t -> p -> TaskView.TaskView({ id = id, title = t, priority = p }))
            |> Codec.reqField("id",       x -> { let TaskView.TaskView(r) = x; r#id },       Codec.int64() |> Codec.positiveInt64)
            |> Codec.reqField("title",    x -> { let TaskView.TaskView(r) = x; r#title },    Codec.nonEmptyString())
            |> Codec.reqField("priority", x -> { let TaskView.TaskView(r) = x; r#priority }, Codec.nonEmptyString())
            |> Codec.finish

    def createTaskEp(): Endpoint[CreateTask, TaskView] =
        Endpoint.post("/api/tasks")
            |> Endpoint.summary("Create a support task")
            |> Endpoint.tag("Tasks")
            |> Endpoint.jsonBody(createTaskCodec())
            |> Endpoint.jsonResponse(Status.created(), taskViewCodec())
            |> Endpoint.invariant("Task title must be non-empty")

    def healthEp(): Endpoint[Unit, String] =
        Endpoint.get("/health")
            |> Endpoint.summary("Health check")
            |> Endpoint.tag("Ops")
            |> Endpoint.textResponse(Status.ok())

    def buildRouter(): ContractRouter[JobStore + Mailer + Req + HttpError + ValidationError] =
        ContractRouter.empty()
            |> ContractRouter.implement(healthEp(), _ -> "ok")
            |> ContractRouter.implement(createTaskEp(), inp -> {
                let CreateTask.CreateTask(r) = inp;
                let _ = JobStore.insertJob(JobSpec.make("task.triage", Json.str(r#title)), 1000i64);
                let _ = Mailer.rawSend(
                    Email.make("noreply@example.com", "ops@example.com", "New task: ${r#title}")
                        |> Email.withText("Priority: ${r#priority}")
                );
                TaskView.TaskView({ id = 1i64, title = r#title, priority = r#priority })
            })

    @Test
    def testTestSessionRecordingExchangesMermaidAndSvg(): Unit \ Assert = {
        let app: App[{}] = Router.empty()
            |> Router.get("/hello", _ -> Response.ok("world"))
            |> Router.post("/echo", _ -> Response.created("echo:${Req.body()}"))
            |> Router.toApp
            |> Middleware.errorJson;

        region rc {
            let sess = TestSession.make(rc) |> TestSession.withRecording(true);
            let r1 = TestSession.get("/hello", app, sess);
            TestAssert.ok(r1);
            let r2 = TestSession.postJson("/echo", Json.obj(("ok", Json.bool(true)) :: Nil), app, sess);
            TestAssert.created(r2);

            let recorded = TestSession.drainExchanges(sess);
            assertEq(expected = 2, List.length(recorded));

            let mermaid = TestSession.exchangesToMermaid(recorded);
            assertTrue(String.contains({substr = "sequenceDiagram"}, mermaid));
            assertTrue(String.contains({substr = "GET /hello"}, mermaid));
            assertTrue(String.contains({substr = "POST /echo"}, mermaid));
            assertTrue(String.contains({substr = "HTTP 201"}, mermaid));

            let svg = TestSession.exchangesToSvg(recorded);
            assertTrue(String.contains({substr = "<svg"}, svg));
            assertTrue(String.contains({substr = "seq-svg"}, svg));
            assertTrue(String.contains({substr = "GET /hello"}, svg));
            assertTrue(String.contains({substr = "201"}, svg));

            // After turning recording off, no new exchanges are recorded
            let _ = TestSession.withRecording(false, sess);
            let _ = TestSession.get("/hello", app, sess);
            assertEq(expected = 0, List.length(TestSession.exchanges(sess)))
        }
    }

    @Test
    def testE2eJourneyAssertsRealPureHandlerOutcomesAndCoverage(): Unit \ Assert = {
        let cr = buildRouter();
        let app: App[JobStore + Mailer] = ContractRouter.toApp(cr)
            |> Middleware.validationErrorJson
            |> Middleware.errorJson;

        let ((j1, j2), sentEmails) = Mailer.runRecording(() -> {
            let j1Out = JobStore.runPure(() -> {
                Spec.journeyUnder("Tasks", "Task intake triggers triage & alert", "Customer submits a high-priority task", () -> {
                    Spec.describe("Verifies real HTTP validation, JobStore persistence, and Mailer delivery.");
                    Spec.tag("smoke");
                    Spec.tag("tasks");

                    region rc {
                        let sess = TestSession.make(rc);
                        let res = Spec.whenStep("Customer POSTs a valid task", sess, () -> {
                            let body = Json.obj(("title", Json.str("Checkout broken")) :: ("priority", Json.str("high")) :: Nil);
                            let r = TestSession.postJson("/api/tasks", body, app, sess);
                            TestAssert.created(r);
                            TestAssert.bodyContains("Checkout broken", r);
                            r
                        });

                        Spec.thenStep("Response matches TaskView contract", sess, () -> {
                            TestAssert.status(201, res);
                            TestAssert.bodyContains("\"priority\":\"high\"", res)
                        });

                        Spec.check("Triage job was enqueued in JobStore", () -> {
                            let jobs = JobStore.listJobs(None, None);
                            assertEq(expected = 1, List.length(jobs))
                        })
                    }
                })
            });

            let j2Out = JobStore.runPure(() -> {
                Spec.journey("Operations", "Health endpoint responds 200 OK", () -> {
                    region rc {
                        let sess = TestSession.make(rc);
                        Spec.step("GET /health returns ok", sess, () -> {
                            let r = TestSession.get("/health", app, sess);
                            TestAssert.ok(r);
                            TestAssert.bodyContains("ok", r)
                        })
                    }
                })
            });

            (j1Out, j2Out)
        });

        // Assert on real observable outcome from Mailer.runRecording (no effect spy!)
        assertEq(expected = 1, List.length(sentEmails));
        match sentEmails {
            case e :: _ =>
                assertEq(expected = "ops@example.com" :: Nil, Email.to(e));
                assertTrue(String.contains({substr = "Checkout broken"}, Email.subject(e)))
            case Nil => Assert.fail("Expected 1 email to be recorded")
        };

        let rep = Spec.report("Support Desk API", "1.0.0", j1 :: j2 :: Nil)
            |> Spec.withReportDescription("Real E2E journeys verifying API contracts and pure effect outcomes.")
            |> Spec.withContractRouterCoverage(cr);

        assertTrue(Spec.isPassing(rep));
        assertEq(expected = 2, Spec.reportTotalJourneys(rep));
        assertEq(expected = 2, Spec.reportPassedJourneys(rep));
        assertEq(expected = 4, Spec.reportTotalSteps(rep));
        assertEq(expected = 100, Spec.coveragePercent(rep));
        Spec.assertAll(rep);
        Spec.assertFullCoverage(rep);

        let md = Spec.toMarkdown(rep);
        assertTrue(String.contains({substr = "# Support Desk API (v1.0.0)"}, md));
        assertTrue(String.contains({substr = "Customer submits a high-priority task"}, md));
        assertTrue(String.contains({substr = "Triage job was enqueued in JobStore"}, md));
        assertTrue(String.contains({substr = "POST /api/tasks"}, md));

        let js = Json.encode(Spec.toJson(rep));
        assertTrue(String.contains({substr = "\"coveragePercent\":100"}, js));
        assertTrue(String.contains({substr = "\"passed\":true"}, js))
    }

    @Test
    def testCaptureJourneyRecordsAssertFailuresWithoutAbortingReport(): Unit \ Assert = {
        let app: App[{}] = Router.empty()
            |> Router.get("/ping", _ -> Response.ok("pong"))
            |> Router.toApp
            |> Middleware.errorJson;

        let failingJourney = Spec.captureJourney("Diagnostics", "Detects status mismatch", () -> {
            region rc {
                let sess = TestSession.make(rc);
                Spec.step("GET /ping expects 500", sess, () -> {
                    let r = TestSession.get("/ping", app, sess);
                    TestAssert.status(500, r)
                })
            }
        });

        assertFalse(Spec.journeyPassed(failingJourney));
        let rep = Spec.report("Diag", "1.0.0", failingJourney :: Nil);
        assertFalse(Spec.isPassing(rep));
        assertEq(expected = 0, Spec.reportPassedJourneys(rep));
        assertEq(expected = 1, Spec.reportTotalJourneys(rep));

        let md = Spec.toMarkdown(rep);
        assertTrue(String.contains({substr = "Expected HTTP 500, got 200"}, md))
    }

}
