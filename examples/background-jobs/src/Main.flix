mod OrderJobsApp {
    use Time.Clock
    use weft::Weft.App
    use weft::Weft.Codec
    use weft::Weft.Endpoint
    use weft::Weft.Endpoint.EndpointMeta
    use weft::Weft.HttpError
    use weft::Weft.Job
    use weft::Weft.JobError
    use weft::Weft.JobQueue
    use weft::Weft.JobRegistry
    use weft::Weft.JobSpec
    use weft::Weft.JobStatus
    use weft::Weft.JobStore
    use weft::Weft.Json
    use weft::Weft.Middleware
    use weft::Weft.OpenApi
    use weft::Weft.Req
    use weft::Weft.Request
    use weft::Weft.Router
    use weft::Weft.Spec
    use weft::Weft.Spec.SpecReport
    use weft::Weft.SpecTrace
    use weft::Weft.SpecUi
    use weft::Weft.Status
    use weft::Weft.TestEffects
    use weft::Weft.WithStatus

    ///
    /// Domain effect representing outbound email delivery (handled via logging in dev,
    /// or collected purely in tests).
    ///
    pub eff Mailer {
        def sendEmail(to: String, subject: String): Unit
    }

    ///
    /// POST /orders  {"orderId": "ORD-42", "email": "ada@example.com"}
    ///
    /// Enqueues:
    /// 1. An immediate `"order.confirm"` job.
    /// 2. A delayed (5s) `"order.followup"` job.
    ///
    def createOrder(): WithStatus[Json] \ {Req, HttpError, JobQueue} = {
        let body = Req.jsonBody();
        let orderId = Json.requireNonEmptyString("orderId", body);
        let email = Json.requireNonEmptyString("email", body);
        let payload = Json.obj(
            ("orderId", Json.str(orderId)) ::
            ("email", Json.str(email)) ::
            Nil
        );
        let confirmJob = JobQueue.dispatch("order.confirm", payload);
        let followupJob = JobQueue.dispatchIn(5000i64, "order.followup", payload);
        WithStatus.WithStatus(
            Status.accepted(),
            Json.obj(
                ("orderId", Json.str(orderId)) ::
                ("confirmJobId", Json.int64(Job.id(confirmJob))) ::
                ("followupJobId", Json.int64(Job.id(followupJob))) ::
                Nil
            )
        )
    }

    ///
    /// POST /orders/:id/webhook — enqueues a flaky webhook job (max 3 attempts) to
    /// demonstrate exponential backoff retries.
    ///
    def triggerWebhook(): WithStatus[Json] \ {Req, HttpError, JobQueue} = {
        let orderId = Req.requireParam("id");
        let failFirst = Req.queryParam("failFirst") != Some("false");
        let payload = Json.obj(
            ("orderId", Json.str(orderId)) ::
            ("failFirst", Json.bool(failFirst)) ::
            Nil
        );
        let job = JobQueue.enqueue(
            JobSpec.make("order.webhook", payload) |> JobSpec.withMaxAttempts(3)
        );
        WithStatus.WithStatus(Status.accepted(), Job.toJson(job))
    }

    ///
    /// GET /jobs?status=pending|running|completed|dead
    ///
    def listJobs(): Json \ {Req, HttpError, JobStore} = {
        let statusOpt = match Req.queryParam("status") {
            case None              => None
            case Some("pending")   => Some(JobStatus.Pending)
            case Some("running")   => Some(JobStatus.Running)
            case Some("completed") => Some(JobStatus.Completed)
            case Some("dead")      => Some(JobStatus.Dead)
            case Some(other)       => HttpError.badRequest("Unknown status '${other}'")
        };
        let jobs = JobStore.listJobs(None, statusOpt);
        Json.obj(
            ("count", Json.int(List.length(jobs))) ::
            ("jobs", Json.arr(List.map(Job.toJson, jobs))) ::
            Nil
        )
    }

    pub def endpointSpecs(): List[EndpointMeta] = {
        let createOrderCodec = Codec.obj("CreateOrderJob", orderId -> email -> (orderId, email))
            |> Codec.reqFieldDoc("orderId", "Order identifier", p -> fst(p), Codec.nonEmptyString())
            |> Codec.reqFieldDoc("email", "Customer email address", p -> snd(p), Codec.email())
            |> Codec.finish;
        let healthEp = Endpoint.get("/health")
            |> Endpoint.summary("Health check")
            |> Endpoint.tag("System")
            |> Endpoint.jsonResponse(Status.ok(), Codec.json() |> Codec.withName("HealthStatus"));
        let createOrderEp = Endpoint.post("/orders")
            |> Endpoint.summary("Accept an order and schedule confirmation + followup jobs")
            |> Endpoint.tag("Orders")
            |> Endpoint.jsonBody(createOrderCodec)
            |> Endpoint.jsonResponse(Status.accepted(), Codec.json() |> Codec.withName("EnqueuedOrderJobs"))
            |> Endpoint.invariant("Enqueues an immediate 'order.confirm' job and a 5-second delayed 'order.followup' job");
        let webhookEp = Endpoint.post("/orders/:id/webhook")
            |> Endpoint.summary("Enqueue a retryable order webhook job")
            |> Endpoint.tag("Orders")
            |> Endpoint.pathParam("id", OpenApi.stringSchema(), "Order ID")
            |> Endpoint.queryParam("failFirst", OpenApi.booleanSchema(), false, "Simulate timeout on first attempt")
            |> Endpoint.jsonResponse(Status.accepted(), Codec.json() |> Codec.withName("Job"))
            |> Endpoint.invariant("Configures maxAttempts = 3 with exponential backoff retry");
        let listJobsEp = Endpoint.get("/jobs")
            |> Endpoint.summary("List queued and processed background jobs")
            |> Endpoint.tag("Jobs")
            |> Endpoint.queryParam("status", OpenApi.enumSchema("pending" :: "running" :: "completed" :: "dead" :: Nil), false, "Filter by job status")
            |> Endpoint.jsonResponse(Status.ok(), Codec.json() |> Codec.withName("JobList"));
        Endpoint.meta(healthEp) :: Endpoint.meta(createOrderEp) :: Endpoint.meta(webhookEp) :: Endpoint.meta(listJobsEp) :: Nil
    }

    pub def buildSpec(): Spec =
        Spec.suite("Background Jobs API",
            Spec.featureDesc(
                "Async Order & Webhook Jobs",
                "HTTP endpoints enqueueing immediate, delayed, and retryable jobs through JobQueue",
                Spec.rule("Submitting an order enqueues both confirmation and delayed followup jobs",
                    Spec.scenario("POST /orders returns 202 and enqueues confirm + followup jobs", () -> {
                        let _ = Spec.whenGet("/health");
                        Spec.thenStatus(200);
                        let _ = Spec.whenPostJson("/orders", Json.obj(
                            ("orderId", Json.str("ORD-42")) ::
                            ("email",   Json.str("ada@example.com")) ::
                            Nil
                        ));
                        Spec.thenStatus(202);
                        Spec.thenJsonField("orderId", Json.str("ORD-42"));
                        Spec.thenEffectContaining("JobQueue", "enqueue", "kind=order.confirm");
                        Spec.thenEffectContaining("JobQueue", "enqueue", "kind=order.followup");
                        Spec.thenEffectCount("JobQueue", "enqueue", 2);
                        let _ = Spec.whenGet("/jobs?status=pending");
                        Spec.thenStatus(200);
                        Spec.thenJsonField("count", Json.int(2))
                    }) ::
                    Nil
                ) ::
                Spec.rule("Webhook triggers enqueue a retryable job",
                    Spec.scenario("POST /orders/:id/webhook enqueues order.webhook", () -> {
                        let _ = Spec.whenRequest("Trigger retryable webhook", Request.post("/orders/ORD-42/webhook"));
                        Spec.thenStatus(202);
                        Spec.thenEffectContaining("JobQueue", "enqueue", "kind=order.webhook")
                    }) ::
                    Nil
                ) ::
                Nil
            ) :: Nil
        )
            |> Spec.withVersion("1.0.0")
            |> Spec.withDescription("Living specification verifying JobQueue dispatch traces and endpoint contracts.")
            |> Spec.withEndpoints(endpointSpecs())

    def coreApp(): App[{JobQueue, JobStore, Logger, Clock}] =
        Router.empty()
            |> Router.get("/health", () -> Json.obj(("status", Json.str("ok")) :: Nil))
            |> Router.post("/orders", createOrder)
            |> Router.post("/orders/:id/webhook", triggerWebhook)
            |> Router.get("/jobs", listJobs)
            |> Router.toApp
            |> Middleware.errorJson
            |> Middleware.timingHeader
            |> Middleware.requestLogger

    pub def runLiveSpecsPure(): SpecReport = {
        let base = coreApp();
        let traced = req ->
            run { base(req) }
                with SpecTrace.watchJobQueue;

        Spec.executeIsolated(
            execOne ->
                run { execOne() }
                    with JobQueue.runWithStore
                    with JobStore.runPure
                    with TestEffects.runSilentLogger
                    with TestEffects.runFixedClock(1000i64),
            traced,
            buildSpec()
        )
    }

    ///
    /// Builds the HTTP app — requires `{JobQueue, JobStore, Logger, Clock}` (no `IO`!),
    /// including the live editorial Spec UI at `/_specs`.
    ///
    pub def buildApp(): App[{JobQueue, JobStore, Logger, Clock}] = {
        let portal = SpecUi.make("Background Jobs API", "1.0.0")
            |> SpecUi.withDescription("Async JobQueue dispatch, delayed jobs, retries, and live effect traces")
            |> SpecUi.withEndpoints(endpointSpecs())
            |> SpecUi.withLiveRunner(runLiveSpecsPure);

        Router.empty()
            |> Router.get("/health", () -> Json.obj(("status", Json.str("ok")) :: Nil))
            |> Router.post("/orders", createOrder)
            |> Router.post("/orders/:id/webhook", triggerWebhook)
            |> Router.get("/jobs", listJobs)
            |> Router.merge(SpecUi.mountAt("/_specs", portal))
            |> Router.toApp
            |> Middleware.errorJson
            |> Middleware.timingHeader
            |> Middleware.requestLogger
    }

    ///
    /// Builds the effect-polymorphic job registry (`JobRegistry[{Mailer, JobError, Logger}]`).
    ///
    pub def buildRegistry(): JobRegistry[{Mailer, JobError, Logger}] =
        JobRegistry.empty()
            |> JobRegistry.register("order.confirm", job -> {
                let p = Job.payload(job);
                let orderId = Option.getWithDefault("?", Option.flatMap(Json.asString, Json.getField("orderId", p)));
                let email = Option.getWithDefault("?", Option.flatMap(Json.asString, Json.getField("email", p)));
                Mailer.sendEmail(email, "Order ${orderId} confirmed")
            })
            |> JobRegistry.register("order.followup", job -> {
                let p = Job.payload(job);
                let orderId = Option.getWithDefault("?", Option.flatMap(Json.asString, Json.getField("orderId", p)));
                let email = Option.getWithDefault("?", Option.flatMap(Json.asString, Json.getField("email", p)));
                Mailer.sendEmail(email, "How was order ${orderId}?")
            })
            |> JobRegistry.register("order.webhook", job -> {
                let p = Job.payload(job);
                let orderId = Option.getWithDefault("?", Option.flatMap(Json.asString, Json.getField("orderId", p)));
                let failFirst = Option.getWithDefault(true, Option.flatMap(Json.asBool, Json.getField("failFirst", p)));
                if (failFirst and Job.attempts(job) == 1)
                    JobError.fail("Webhook endpoint timed out for ${orderId}")
                else
                    Logger.info("Delivered webhook for ${orderId} on attempt ${Job.attempts(job)}")
            })

}

def main(): Unit \ IO = {
    use OrderJobsApp.Mailer;
    use Time.Clock;
    use weft::Weft.App;
    use weft::Weft.DbError;
    use weft::Weft.HttpError;
    use weft::Weft.JobBackend;
    use weft::Weft.JobWorker;
    use weft::Weft.Server;
    use weft::Weft.ServerConfig;
    use weft::Weft.WorkerConfig;
    use weft::Weft.WorkerHandle;

    // Swap `JobBackend.inMemory()` for `JobBackend.sqlite(db)` for persistent jobs!
    let backend = JobBackend.inMemory();
    let app = OrderJobsApp.buildApp();
    let registry = OrderJobsApp.buildRegistry();

    let workerCfg = WorkerConfig.default()
        |> WorkerConfig.withConcurrency(2)
        |> WorkerConfig.withPollIntervalMs(250i64)
        |> WorkerConfig.withRetryBackoffMs(1000i64);

    // Start 2 background Java 21 virtual-thread workers
    let workerHandle = JobWorker.startBackground(workerCfg, () -> {
        let stepRes = run {
            JobWorker.runNext(workerCfg, registry)
        } with handler Mailer {
              def sendEmail(to, subject, k) = {
                  Logger.info("[mail] To=${to} | Subject=${subject}");
                  k()
              }
          }
          with JobBackend.runStore(backend)
          with DbError.runToResult
          with Logger.runWithIO
          with Clock.runWithIO;
        match stepRes {
            case Ok(didWork) => didWork
            case Err(_)      => false
        }
    });

    let ioApp: App[IO] = req ->
        run {
            app(req)
        } with JobBackend.runQueue(backend)
          with DbError.runToHttpError
          with HttpError.runAsJson
          with Logger.runWithIO
          with Clock.runWithIO;

    println("Starting Weft Background Jobs server on http://127.0.0.1:8080");
    println("  Living Specs UI: http://127.0.0.1:8080/_specs");
    println("  Swagger UI:      http://127.0.0.1:8080/_specs/swagger");
    println("Try:");
    println("  curl -X POST http://127.0.0.1:8080/orders \\");
    println("       -H 'Content-Type: application/json' \\");
    println("       -d '{\"orderId\":\"ORD-42\",\"email\":\"ada@example.com\"}'");
    println("  curl -X POST http://127.0.0.1:8080/orders/ORD-42/webhook");
    println("  curl http://127.0.0.1:8080/jobs");

    match Server.serve(ServerConfig.local(8080), ioApp) {
        case Ok(())   => ()
        case Err(msg) => println("Server error: ${msg}")
    };
    WorkerHandle.stop(workerHandle)
}
