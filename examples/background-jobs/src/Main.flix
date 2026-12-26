mod OrderJobsApp {
    use Time.Clock
    use Util.Json
    use Util.Json.FromJson
    use Util.Json.Json.{JArray, JObject, JString}
    use Util.Json.ToJson
    use weft::Weft.App
    use weft::Weft.Codec
    use weft::Weft.Endpoint
    use weft::Weft.Endpoint.EndpointMeta
    use weft::Weft.HttpError
    use weft::Weft.IntoResponse
    use weft::Weft.IntoResponse.WithStatus
    use weft::Weft.Job
    use weft::Weft.Job.{Status => JobStatus}
    use weft::Weft.JobContract
    use weft::Weft.JobContract.JobContractMeta
    use weft::Weft.JobError
    use weft::Weft.JobQueue
    use weft::Weft.JobStore
    use weft::Weft.JobWorker
    use weft::Weft.JobWorker.Registry
    use weft::Weft.Middleware
    use weft::Weft.OpenApi
    use weft::Weft.Req
    use weft::Weft.Router
    use weft::Weft.Status
    use weft::Weft.ValidationError

    ///
    /// Domain effect representing outbound email delivery (handled via logging in dev,
    /// or collected purely in tests).
    ///
    pub eff Mailer {
        def sendEmail(to: String, subject: String): Unit
    }

    ///
    /// Typed payloads & `JobContract`s shared by both HTTP producers and background workers.
    ///
    pub type alias OrderEmailPayload   = { orderId = String, email = String }
    pub type alias OrderWebhookPayload = { orderId = String, failFirst = Bool }

    pub def orderEmailCodec(): Codec[OrderEmailPayload] =
        Codec.obj("OrderEmailPayload", orderId -> email -> { orderId = orderId, email = email })
            |> Codec.reqFieldDoc("orderId", "Order identifier", p -> p#orderId, Codec.nonEmptyString())
            |> Codec.reqFieldDoc("email", "Customer email address", p -> p#email, Codec.email())
            |> Codec.finish

    pub def orderWebhookCodec(): Codec[OrderWebhookPayload] =
        Codec.obj("OrderWebhookPayload", orderId -> failFirst -> { orderId = orderId, failFirst = failFirst })
            |> Codec.reqField("orderId", p -> p#orderId, Codec.nonEmptyString())
            |> Codec.reqField("failFirst", p -> p#failFirst, Codec.bool())
            |> Codec.finish

    pub def orderConfirmJob(): JobContract[OrderEmailPayload] =
        JobContract.make("order.confirm", orderEmailCodec())
            |> JobContract.withSummary("Send immediate order confirmation email")

    pub def orderFollowupJob(): JobContract[OrderEmailPayload] =
        JobContract.make("order.followup", orderEmailCodec())
            |> JobContract.withDelayMs(5000i64)
            |> JobContract.withSummary("Send delayed follow-up email after checkout")

    pub def orderWebhookJob(): JobContract[OrderWebhookPayload] =
        JobContract.make("order.webhook", orderWebhookCodec())
            |> JobContract.withMaxAttempts(3)
            |> JobContract.withSummary("Deliver retryable order webhook")

    pub def allJobContracts(): List[JobContractMeta] =
        JobContract.meta(orderConfirmJob()) ::
        JobContract.meta(orderFollowupJob()) ::
        JobContract.meta(orderWebhookJob()) ::
        Nil

    ///
    /// POST /orders  {"orderId": "ORD-42", "email": "ada@example.com"}
    ///
    /// Enqueues:
    /// 1. An immediate `"order.confirm"` typed job.
    /// 2. A delayed (5s) `"order.followup"` typed job.
    ///
    def requireNonEmptyField(key: String, body: Json): String \ HttpError = {
        let v = HttpError.fromResult(Status.badRequest(), FromJson.decodeAtKey(key, body)) |> String.trim;
        HttpError.ensure(not String.isEmpty(v), Status.badRequest(), "Field '${key}' must not be empty");
        v
    }

    def createOrder(): WithStatus[Json] \ {Req, HttpError, JobQueue} = {
        let body = Req.jsonBody();
        let orderId = requireNonEmptyField("orderId", body);
        let email = requireNonEmptyField("email", body);
        let payload: OrderEmailPayload = { orderId = orderId, email = email };
        let confirmJob = JobQueue.dispatchTyped(orderConfirmJob(), payload);
        let followupJob = JobQueue.dispatchTyped(orderFollowupJob(), payload);
        IntoResponse.withStatus(
            Status.accepted(),
            JObject(Map#{
                "orderId"       => JString(orderId),
                "confirmJobId"  => ToJson.toJson(Job.id(confirmJob)),
                "followupJobId" => ToJson.toJson(Job.id(followupJob))
            })
        )
    }

    ///
    /// POST /orders/:id/webhook — enqueues a flaky webhook job (max 3 attempts) to
    /// demonstrate exponential backoff retries.
    ///
    def triggerWebhook(): WithStatus[Json] \ {Req, HttpError, JobQueue} = {
        let orderId = Req.requireParam("id");
        let failFirst = Req.queryParam("failFirst") != Some("false");
        let job = JobQueue.dispatchTyped(orderWebhookJob(), { orderId = orderId, failFirst = failFirst });
        IntoResponse.withStatus(Status.accepted(), Job.toJson(job))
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
        JObject(Map#{
            "count" => ToJson.toJson(List.length(jobs)),
            "jobs"  => JArray(List.toVector(List.map(Job.toJson, jobs)))
        })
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

    ///
    /// Builds the HTTP app — requires `{JobQueue, JobStore, Logger, Clock}` (no `IO`!).
    ///
    pub def buildApp(): App[{JobQueue, JobStore, Logger, Clock}] =
        Router.empty()
            |> Router.get("/health", () -> JObject(Map#{"status" => JString("ok")}))
            |> Router.post("/orders", createOrder)
            |> Router.post("/orders/:id/webhook", triggerWebhook)
            |> Router.get("/jobs", listJobs)
            |> Router.toApp
            |> Middleware.errorJson
            |> Middleware.timingHeader
            |> Middleware.requestLogger

    ///
    /// Builds the effect-polymorphic job registry (`JobWorker.Registry[{Mailer, JobError, Logger}]`).
    ///
    pub def buildRegistry(): Registry[{Mailer, JobError, Logger}] =
        JobWorker.emptyRegistry()
            |> JobWorker.implement(orderConfirmJob(), p ->
                Mailer.sendEmail(p#email, "Order ${p#orderId} confirmed")
            )
            |> JobWorker.implement(orderFollowupJob(), p ->
                Mailer.sendEmail(p#email, "How was order ${p#orderId}?")
            )
            |> JobWorker.register("order.webhook", job -> {
                match JobContract.decodeJob(orderWebhookJob(), job) {
                    case Err(errs) => JobError.fail("Invalid webhook payload: ${ValidationError.summary(errs)}")
                    case Ok(p) =>
                        if (p#failFirst and Job.attempts(job) == 1)
                            JobError.fail("Webhook endpoint timed out for ${p#orderId}")
                        else
                            Logger.info("Delivered webhook for ${p#orderId} on attempt ${Job.attempts(job)}")
                }
            })

}

def main(): Unit \ IO = {
    use OrderJobsApp.Mailer;
    use Time.Clock;
    use weft::Weft.App;
    use weft::Weft.BehaviorUi;
    use weft::Weft.JobQueue;
    use weft::Weft.JobStore;
    use weft::Weft.JobWorker;
    use weft::Weft.Server;
    use weft::Weft.ServerConfig;
    use weft::Weft.WorkerHandle;

    let jobStore = JobStore.makeInMemory();
    let app = OrderJobsApp.buildApp();
    let registry = OrderJobsApp.buildRegistry();

    let workerCfg = JobWorker.defaultConfig()
        |> JobWorker.withConcurrency(2)
        |> JobWorker.withPollIntervalMs(250i64)
        |> JobWorker.withRetryBackoffMs(1000i64);

    let workerHandle = JobWorker.startBackground(workerCfg, () ->
        run {
            JobWorker.runNext(workerCfg, registry)
        } with handler Mailer {
              def sendEmail(to, subject, k) = {
                  Logger.info("[mail] To=${to} | Subject=${subject}");
                  k()
              }
          }
          with JobStore.runInMemory(jobStore)
          with Logger.runWithIO
          with Clock.runWithIO
    );

    let baseIoApp: App[IO] = req ->
        run {
            app(req)
        } with JobQueue.runWithStore
          with JobStore.runInMemory(jobStore)
          with Logger.runWithIO
          with Clock.runWithIO;
    let portal = BehaviorUi.make("Order Jobs API", "1.0.0")
        |> BehaviorUi.withEndpoints(OrderJobsApp.endpointSpecs());
    let ioApp = BehaviorUi.serve(portal, baseIoApp);

    println("Starting Weft Background Jobs server on http://127.0.0.1:8080");
    println("  Behaviors: http://127.0.0.1:8080/_behaviors  ·  API Docs: http://127.0.0.1:8080/_docs/swagger");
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
