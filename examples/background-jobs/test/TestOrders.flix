mod TestOrders {
    use Assert.{assertEq, assertTrue}
    use OrderJobsApp.Mailer
    use Time.Clock
    use weft::Weft.HtmlDoc
    use weft::Weft.JobQueue
    use weft::Weft.JobStatus
    use weft::Weft.JobStore
    use weft::Weft.JobWorker
    use weft::Weft.Json
    use weft::Weft.Request
    use weft::Weft.Response
    use weft::Weft.Spec
    use weft::Weft.Spec.JourneyReport
    use weft::Weft.SpecUi
    use weft::Weft.TestAssert
    use weft::Weft.TestEffects
    use weft::Weft.TestSession
    use weft::Weft.WorkerConfig

    def runPureEnv(
        now: Ref[Int64, r],
        sentEmails: Ref[List[(String, String)], r],
        f: (Request -> Response \ {JobQueue, JobStore, Clock}) -> a \ {r, Mailer, JobQueue, JobStore, Clock, Logger, Assert}
    ): a \ {r, Assert} = {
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

    ///
    /// 100% PURE E2E journey (zero IO, zero threads, zero sleeps!) testing HTTP ->
    /// JobQueue -> delayed execution -> exponential backoff retry -> real Mailer outcomes,
    /// while producing a living `SpecReport` with 100% route coverage.
    ///
    @Test
    def testOrderJobsDelayedAndRetryE2eAsLivingSpec(): Unit \ Assert = {
        let jOrders: JourneyReport = region rc {
            let now = Ref.fresh(rc, 1000i64);
            let sentEmails = Ref.fresh(rc, Nil);
            let reg = OrderJobsApp.buildRegistry();
            let cfg = WorkerConfig.default() |> WorkerConfig.withRetryBackoffMs(1000i64);

            runPureEnv(now, sentEmails, app -> {
                let client = TestSession.make(rc);
                Spec.captureJourneyUnder(
                    "Async Order & Webhook Jobs",
                    "Orders enqueue immediate + delayed emails and flaky webhooks retry with backoff",
                    "Order confirmation, exponential backoff webhook retry, and 5s delayed follow-up",
                    () -> {
                        Spec.tag("smoke");
                        Spec.tag("jobs");

                        Spec.whenStep("Client checks health, submits POST /orders, and triggers retryable webhook", client, () -> {
                            TestAssert.ok(TestSession.get("/health", app, client));
                            let rOrder = TestSession.postJson(
                                "/orders",
                                Json.obj(("orderId", Json.str("ORD-42")) :: ("email", Json.str("ada@example.com")) :: Nil),
                                app,
                                client
                            );
                            TestAssert.status(202, rOrder);
                            TestAssert.status(202, TestSession.postText("/orders/ORD-42/webhook", "", app, client))
                        });
                        Spec.check("Workers deliver confirmation email, retry flaky webhook after +1s, and send follow-up after +5s", () -> {
                            assertEq(expected = 2, JobWorker.drain(cfg, reg));
                            assertEq(expected = ("ada@example.com", "Order ORD-42 confirmed") :: Nil, Ref.get(sentEmails));

                            TestEffects.advanceSeconds(1i64, now);
                            assertEq(expected = 1, JobWorker.drain(cfg, reg));

                            TestEffects.advanceSeconds(4i64, now);
                            assertEq(expected = 1, JobWorker.drain(cfg, reg));
                            assertEq(
                                expected =
                                    ("ada@example.com", "How was order ORD-42?") ::
                                    ("ada@example.com", "Order ORD-42 confirmed") ::
                                    Nil,
                                Ref.get(sentEmails)
                            )
                        });
                        Spec.thenStep("GET /jobs?status=completed reports all 3 jobs completed", client, () -> {
                            let rJobs = TestSession.get("/jobs?status=completed", app, client);
                            TestAssert.ok(rJobs);
                            TestAssert.jsonField("count", Json.int(3), rJobs);
                            assertEq(expected = 3, List.length(JobStore.listJobs(None, Some(JobStatus.Completed))))
                        })
                    }
                )
            })
        };

        let rep = Spec.report("Background Jobs API", "1.0.0", jOrders :: Nil)
            |> Spec.withRouteCoverage(OrderJobsApp.endpointSpecs());
        Spec.assertAll(rep);
        Spec.assertFullCoverage(rep);
        assertEq(expected = 100, Spec.coveragePercent(rep));

        let html = HtmlDoc.toHtmlString(
            SpecUi.make("Background Jobs API", "1.0.0")
                |> SpecUi.withEndpoints(OrderJobsApp.endpointSpecs())
                |> SpecUi.withReport(rep)
                |> SpecUi.renderHtml
        );
        assertTrue(String.contains({substr = "Background Jobs API"}, html));
        assertTrue(String.contains({substr = "100% route coverage"}, html));
        assertTrue(String.contains({substr = "seq-svg"}, html))
    }

}
