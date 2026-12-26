mod TestOrders {
    use OrderJobsApp.Mailer
    use Time.Clock
    use weft::Weft.Behavior
    use weft::Weft.ContractFuzz
    use weft::Weft.Job.{Status => JobStatus}
    use weft::Weft.JobQueue
    use weft::Weft.JobStore
    use Util.Json.Json.{JObject, JString}
    use Util.Json.ToJson
    use weft::Weft.JobWorker
    use weft::Weft.Request
    use weft::Weft.Response
    use weft::Weft.TestAssert
    use weft::Weft.TestEffects
    use weft::Weft.TestSession

    def runPureEnv(
        now: Ref[Int64, r],
        sentEmails: Ref[List[(String, String)], r],
        f: (Request -> Response \ {JobQueue, JobStore, Clock}) -> a \ {Read[r], Write[r], Mailer, JobQueue, JobStore, Clock, Logger, IO, Assert}
    ): a \ {Read[r], Write[r], IO, Assert} = {
        let baseApp = OrderJobsApp.buildApp();
        let app: Request -> Response \ {JobQueue, JobStore, Clock} = req ->
            run { baseApp(req) } with TestEffects.runSilentLogger;
        run {
            f(app)
        } with handler Mailer {
              def sendEmail(to, subject, k) = {
                  Ref.transform(xs -> (to, subject) :: xs, sentEmails);
                  k()
              }
          }
          with JobQueue.runWithStore
          with JobStore.runPure
          with TestEffects.runManualClock(now)
          with TestEffects.runSilentLogger
    }

    @Test
    def testOrderEnqueuesImmediateConfirmationAndDelayedFollowupEmails(): Unit \ {IO, Assert} = region rc {
        let now = Ref.fresh(rc, 1000i64);
        let sentEmails = Ref.fresh(rc, Nil);
        let reg = OrderJobsApp.buildRegistry();
        let cfg = JobWorker.defaultConfig() |> JobWorker.withRetryBackoffMs(1000i64);

        runPureEnv(now, sentEmails, baseApp ->
            Behavior.recordPure(
                "Order Email Jobs",
                "API Client",
                "Creating an order enqueues an immediate confirmation email and a 5-second delayed follow-up email",
                baseApp,
                app -> {
                    let client = TestSession.make(rc);

                    Behavior.action("Submit POST /orders to enqueue confirmation and follow-up jobs", () -> {
                        let rOrder = TestSession.postJson(
                            "/orders",
                            JObject(Map#{"orderId" => JString("ORD-42"), "email" => JString("ada@example.com")}),
                            app,
                            client
                        );
                        TestAssert.status(202, rOrder);
                        TestAssert.jsonPathEq("orderId", JString("ORD-42"), rOrder)
                    });

                    Behavior.action("Drain worker immediately and verify confirmation email is sent while follow-up stays pending", () -> {
                        TestAssert.eq("Jobs executed immediately", 1, JobWorker.drain(cfg, reg));
                        TestAssert.eq(
                            "Sent emails after immediate drain",
                            ("ada@example.com", "Order ORD-42 confirmed") :: Nil,
                            Ref.get(sentEmails)
                        );
                        let rPending = TestSession.get("/jobs?status=pending", app, client);
                        TestAssert.ok(rPending);
                        TestAssert.jsonPathEq("count", ToJson.toJson(1), rPending)
                    });

                    Behavior.action("Advance clock by 5 seconds, drain worker, and verify follow-up email completes", () -> {
                        TestEffects.advanceSeconds(5i64, now);
                        TestAssert.eq("Delayed jobs executed after 5s", 1, JobWorker.drain(cfg, reg));
                        TestAssert.eq(
                            "Sent emails after follow-up",
                            ("ada@example.com", "How was order ORD-42?") ::
                            ("ada@example.com", "Order ORD-42 confirmed") ::
                            Nil,
                            Ref.get(sentEmails)
                        );
                        let rDone = TestSession.get("/jobs?status=completed", app, client);
                        TestAssert.ok(rDone);
                        TestAssert.jsonPathEq("count", ToJson.toJson(2), rDone);
                        TestAssert.eq("Completed jobs in JobStore", 2, List.length(JobStore.listJobs(None, Some(JobStatus.Completed))))
                    })
                }
            )
        )
    }

    @Test
    def testFlakyOrderWebhookRetriesWithBackoffAndSucceeds(): Unit \ {IO, Assert} = region rc {
        let now = Ref.fresh(rc, 1000i64);
        let sentEmails = Ref.fresh(rc, Nil);
        let reg = OrderJobsApp.buildRegistry();
        let cfg = JobWorker.defaultConfig() |> JobWorker.withRetryBackoffMs(1000i64);

        runPureEnv(now, sentEmails, baseApp ->
            Behavior.recordPure(
                "Webhook Retries",
                "API Client",
                "Flaky order webhooks fail on first attempt and succeed after exponential backoff retry",
                baseApp,
                app -> {
                    let client = TestSession.make(rc);

                    Behavior.action("Enqueue retryable webhook job for order ORD-42", () -> {
                        let res = TestSession.post("/orders/ORD-42/webhook", app, client);
                        TestAssert.status(202, res)
                    });

                    Behavior.action("First worker drain hits timeout and schedules retry", () -> {
                        TestAssert.eq("Initial attempt processed", 1, JobWorker.drain(cfg, reg));
                        let rPending = TestSession.get("/jobs?status=pending", app, client);
                        TestAssert.ok(rPending);
                        TestAssert.jsonPathEq("count", ToJson.toJson(1), rPending)
                    });

                    Behavior.action("Advance clock past 1s backoff window and confirm retry succeeds", () -> {
                        TestEffects.advanceSeconds(1i64, now);
                        TestAssert.eq("Retry attempt processed", 1, JobWorker.drain(cfg, reg));
                        let rDone = TestSession.get("/jobs?status=completed", app, client);
                        TestAssert.ok(rDone);
                        TestAssert.jsonPathEq("count", ToJson.toJson(1), rDone)
                    })
                }
            )
        )
    }

    @Test
    def testHealthEndpointReportsOkStatus(): Unit \ {IO, Assert} = region rc {
        let now = Ref.fresh(rc, 1000i64);
        let sentEmails = Ref.fresh(rc, Nil);
        runPureEnv(now, sentEmails, baseApp ->
            Behavior.recordPure(
                "System",
                "API Client",
                "Health endpoint reports OK status",
                baseApp,
                app -> {
                    let client = TestSession.make(rc);
                    Behavior.action("Request GET /health", () -> {
                        let res = TestSession.get("/health", app, client);
                        TestAssert.ok(res);
                        TestAssert.jsonPathEq("status", JString("ok"), res)
                    })
                }
            )
        )
    }

    @Test
    def testJobsEndpointRejectsUnknownStatusFilter(): Unit \ {IO, Assert} = region rc {
        let now = Ref.fresh(rc, 1000i64);
        let sentEmails = Ref.fresh(rc, Nil);
        runPureEnv(now, sentEmails, baseApp ->
            Behavior.recordPure(
                "Job Inspection",
                "API Client",
                "Jobs listing endpoint rejects unknown status filters with 400 Bad Request",
                baseApp,
                app -> {
                    let client = TestSession.make(rc);
                    Behavior.action("Request GET /jobs?status=bogus", () -> {
                        let res = TestSession.get("/jobs?status=bogus", app, client);
                        TestAssert.badRequest(res);
                        TestAssert.bodyContains("Unknown status", res)
                    })
                }
            )
        )
    }

    @Test
    def testJobContractsCoverageAndFuzzing(): Unit \ Assert = {
        let reg = OrderJobsApp.buildRegistry();
        JobWorker.assertCoverage(OrderJobsApp.allJobContracts(), reg);
        ContractFuzz.assertJobRegistryContracts(42i64, 8, reg);
        ContractFuzz.assertJobContract(43i64, 8, OrderJobsApp.orderWebhookJob())
    }
}
