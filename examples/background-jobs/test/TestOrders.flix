mod TestOrders {
    use Assert.assertEq
    use OrderJobsApp.Mailer
    use Time.Clock
    use weft::Weft.Behavior
    use weft::Weft.JobQueue
    use weft::Weft.JobStatus
    use weft::Weft.JobStore
    use weft::Weft.JobWorker
    use weft::Weft.Json
    use weft::Weft.Request
    use weft::Weft.Response
    use weft::Weft.TestAssert
    use weft::Weft.TestEffects
    use weft::Weft.TestSession
    use weft::Weft.WorkerConfig

    def runPureEnv(
        now: Ref[Int64, r],
        sentEmails: Ref[List[(String, String)], r],
        f: (Request -> Response \ {JobQueue, JobStore, Clock}) -> a \ {r, Mailer, JobQueue, JobStore, Clock, Logger, IO, Assert}
    ): a \ {r, IO, Assert} = {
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
    def testOrdersEnqueueImmediateAndDelayedEmailsAndRetryWebhooksWithBackoff(): Unit \ {IO, Assert} = region rc {
        let now = Ref.fresh(rc, 1000i64);
        let sentEmails = Ref.fresh(rc, Nil);
        let reg = OrderJobsApp.buildRegistry();
        let cfg = WorkerConfig.default() |> WorkerConfig.withRetryBackoffMs(1000i64);

        runPureEnv(now, sentEmails, baseApp ->
            Behavior.recordPure(
                "Async Order & Webhook Jobs",
                "API Client",
                "Orders enqueue immediate + delayed emails and flaky webhooks retry with backoff",
                baseApp,
                app -> {
                    let client = TestSession.make(rc);
                    TestAssert.ok(TestSession.get("/health", app, client));
                    let rOrder = TestSession.postJson(
                        "/orders",
                        Json.obj(("orderId", Json.str("ORD-42")) :: ("email", Json.str("ada@example.com")) :: Nil),
                        app,
                        client
                    );
                    TestAssert.status(202, rOrder);
                    TestAssert.status(202, TestSession.postText("/orders/ORD-42/webhook", "", app, client));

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
                    );

                    let rJobs = TestSession.get("/jobs?status=completed", app, client);
                    TestAssert.ok(rJobs);
                    TestAssert.jsonField("count", Json.int(3), rJobs);
                    assertEq(expected = 3, List.length(JobStore.listJobs(None, Some(JobStatus.Completed))))
                }
            )
        )
    }
}
