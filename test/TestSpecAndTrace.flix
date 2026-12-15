mod TestSpecAndTrace {
    use Assert.assertEq
    use Assert.assertFalse
    use Assert.assertTrue
    use Weft.App
    use Weft.Auth
    use Weft.Codec
    use Weft.ContractRouter
    use Weft.Email
    use Weft.Endpoint
    use Weft.JobQueue
    use Weft.JobStore
    use Weft.Json
    use Weft.Mailer
    use Weft.Middleware
    use Weft.Principal
    use Weft.Req
    use Weft.Spec
    use Weft.SpecTrace
    use Weft.Status
    use Weft.TestEffects

    eff TaskStore {
        def create(title: String, owner: String): Int64
        def listAll(): List[(Int64, String, String)]
    }

    def runPureTaskStore(f: Unit -> a \ ef): a \ (ef - TaskStore) =
        region rc {
            let nextId = Ref.fresh(rc, 1i64);
            let items = Ref.fresh(rc, Nil);
            run {
                f()
            } with handler TaskStore {
                def create(title, owner, k) = {
                    let id = Ref.get(nextId);
                    Ref.put(id + 1i64, nextId);
                    Ref.transform(xs -> (id, title, owner) :: xs, items);
                    k(id)
                }
                def listAll(k) = k(List.reverse(Ref.get(items)))
            }
        }

    enum NewTask {
        case NewTask({ title = String })
    }

    enum TaskView {
        case TaskView({ id = Int64, title = String, owner = String })
    }

    def newTaskCodec(): Codec[NewTask] =
        Codec.obj("NewTask", title -> NewTask.NewTask({ title = title }))
            |> Codec.reqField("title", t -> { let NewTask.NewTask(r) = t; r#title }, Codec.nonEmptyString() |> Codec.maxLength(80))
            |> Codec.finish

    def taskViewCodec(): Codec[TaskView] =
        Codec.obj("TaskView", id -> title -> owner -> TaskView.TaskView({ id = id, title = title, owner = owner }))
            |> Codec.reqField("id",    t -> { let TaskView.TaskView(r) = t; r#id },    Codec.int64() |> Codec.positiveInt64)
            |> Codec.reqField("title", t -> { let TaskView.TaskView(r) = t; r#title }, Codec.nonEmptyString())
            |> Codec.reqField("owner", t -> { let TaskView.TaskView(r) = t; r#owner }, Codec.nonEmptyString())
            |> Codec.finish

    def createTaskEp(): Endpoint[NewTask, TaskView] =
        Endpoint.post("/api/tasks")
            |> Endpoint.summary("Create a task")
            |> Endpoint.tag("Tasks")
            |> Endpoint.bearerAuth
            |> Endpoint.jsonBody(newTaskCodec())
            |> Endpoint.jsonResponse(Status.created(), taskViewCodec())
            |> Endpoint.invariant("Enqueues a task.indexed job without sending immediate email")

    def listTasksEp(): Endpoint[Unit, List[TaskView]] =
        Endpoint.get("/api/tasks")
            |> Endpoint.summary("List tasks")
            |> Endpoint.tag("Tasks")
            |> Endpoint.bearerAuth
            |> Endpoint.jsonResponse(Status.ok(), Codec.list(taskViewCodec()) |> Codec.withName("TaskList"))

    def buildTaskContractRouter(): ContractRouter[{TaskStore, JobQueue, Mailer, SpecTrace, Weft.HttpError, Weft.ValidationError, Weft.Req}] = {
        let verify = tok ->
            if (tok == "tok-ada") Some(Principal.make("u1", "Ada", "member" :: Nil))
            else None;
        ContractRouter.empty()
            |> ContractRouter.implement(createTaskEp(), inp -> {
                let NewTask.NewTask(r) = inp;
                let owner = Auth.userName();
                let id = TaskStore.create(r#title, owner);
                SpecTrace.record("TaskStore", "create", "id=${id} title=${r#title}");
                let _ = JobQueue.dispatch("task.indexed", Json.obj(("taskId", Json.int64(id)) :: Nil));
                TaskView.TaskView({ id = id, title = r#title, owner = owner })
            })
            |> ContractRouter.implement(listTasksEp(), _ -> {
                let _ = Auth.userName();
                let rows = TaskStore.listAll();
                List.map(match (id, title, owner) -> TaskView.TaskView({ id = id, title = title, owner = owner }), rows)
            })
            |> ContractRouter.withMiddleware(Middleware.bearerAuth(verify))
    }

    @Test
    def testExecutableSpecWithEffectTracesIsolationAndCoverage(): Unit \ Assert = {
        let cr = buildTaskContractRouter();
        let baseApp = ContractRouter.toApp(cr)
            |> Middleware.validationErrorJson
            |> Middleware.errorJson;

        // Wrap standard Weft effects with non-invasive SpecTrace watchers
        let tracedApp = req ->
            run { baseApp(req) }
                with SpecTrace.watchJobQueue
                with SpecTrace.watchMailer;

        let suite = Spec.suite("Tasks API Spec",
            Spec.featureDesc("Task Management", "Creating and listing tasks with background indexing",
                Spec.rule("Authenticated users can create tasks",
                    Spec.scenario("Creating a valid task persists it and queues indexing", () -> {
                        Spec.givenBearer("tok-ada");
                        let _ = Spec.whenCall(createTaskEp(), NewTask.NewTask({ title = "Write specs in code" }));
                        Spec.thenStatus(201);
                        Spec.thenResponseMatches(createTaskEp());
                        Spec.thenJsonField("owner", Json.str("Ada"));
                        Spec.thenEffect("TaskStore", "create");
                        Spec.thenEffectContaining("JobQueue", "enqueue", "kind=task.indexed");
                        Spec.thenNoEffect("Mailer", "send")
                    }) ::
                    Spec.scenario("Invalid payloads are automatically rejected", () -> {
                        Spec.givenBearer("tok-ada");
                        Spec.thenInvalidPayloadsRejected(createTaskEp(), Nil);
                        Spec.thenNoEffect("JobQueue", "enqueue")
                    }) ::
                    Nil
                ) ::
                Spec.rule("Scenario state is isolated between runs",
                    Spec.scenario("Listing tasks in a fresh scenario starts empty", () -> {
                        Spec.givenBearer("tok-ada");
                        let _ = Spec.whenCall(listTasksEp(), ());
                        Spec.thenStatus(200);
                        Spec.thenBodyContains("[]")
                    }) ::
                    Nil
                ) ::
                Nil
            ) :: Nil
        )
            |> Spec.withVersion("1.2.0")
            |> Spec.withContractRouter(cr);

        let report = Spec.executeIsolated(
            runOne ->
                run { runOne() }
                    with runPureTaskStore
                    with JobQueue.runWithStore
                    with JobStore.runPure
                    with Mailer.runPure
                    with TestEffects.runStandard(1000i64, 7i64),
            tracedApp,
            suite
        );

        Spec.assertAll(report);
        Spec.assertFullCoverage(report);
        assertEq(expected = 3, Spec.reportTotalScenarios(report));
        assertEq(expected = 3, Spec.reportPassedScenarios(report));
        assertEq(expected = 0, Spec.reportFailedScenarios(report));
        assertEq(expected = 100, Spec.coveragePercent(report));

        // Verify living Markdown & causally ordered Mermaid sequence diagram output
        let md = Spec.toMarkdown(report);
        assertTrue(String.contains({substr = "# Tasks API Spec (v1.2.0)"}, md));
        assertTrue(String.contains({substr = "```mermaid"}, md));
        assertTrue(String.contains({substr = "sequenceDiagram"}, md));
        assertTrue(String.contains({substr = "App->>JobQueue: enqueue"}, md));
        assertTrue(String.contains({substr = "| `POST` | `/api/tasks` |"}, md));
        // Causal order: Client->>App happens before App->>JobQueue, which happens before App-->>Client
        match (
            String.indexOfLeft({substr = "Client->>App: POST /api/tasks"}, md),
            String.indexOfLeft({substr = "App->>JobQueue: enqueue"}, md),
            String.indexOfLeft({substr = "App-->>Client: HTTP 201"}, md)
        ) {
            case (Some(reqIdx), Some(effIdx), Some(resIdx)) =>
                assertTrue(reqIdx < effIdx and effIdx < resIdx)
            case _ => Assert.fail("Expected causal sequence diagram entries in Markdown")
        };

        // Verify JSON report snapshot
        let reportJsonStr = Json.encode(Spec.toJson(report));
        assertTrue(String.contains({substr = "\"coveragePercent\":100"}, reportJsonStr));
        assertTrue(String.contains({substr = "\"passed\":true"}, reportJsonStr))
    }

    @Test
    def testFailingSpecAndPartialCoverageReporting(): Unit \ Assert = {
        let cr = buildTaskContractRouter();
        let baseApp = ContractRouter.toApp(cr)
            |> Middleware.validationErrorJson
            |> Middleware.errorJson;
        let tracedApp = req ->
            run { baseApp(req) }
                with SpecTrace.watchJobQueue
                with SpecTrace.watchMailer;

        let partialSuite = Spec.suite("Partial Suite",
            Spec.featureScenarios("Auth Check",
                Spec.scenario("Unauthenticated request fails expected 201", () -> {
                    let _ = Spec.whenCall(createTaskEp(), NewTask.NewTask({ title = "Blocked" }));
                    Spec.thenStatus(201)
                }) :: Nil
            ) :: Nil
        ) |> Spec.withContractRouter(cr);

        let report = Spec.executeIsolated(
            runOne ->
                run { runOne() }
                    with runPureTaskStore
                    with JobQueue.runWithStore
                    with JobStore.runPure
                    with Mailer.runPure
                    with TestEffects.runStandard(1000i64, 7i64),
            tracedApp,
            partialSuite
        );

        assertFalse(Spec.isPassing(report));
        assertEq(expected = 1, Spec.reportFailedScenarios(report));
        // Only POST /api/tasks was exercised, GET /api/tasks was not -> 50%
        assertEq(expected = 50, Spec.coveragePercent(report))
    }

}
