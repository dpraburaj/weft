mod TestOrders {
    use Assert.assertEq
    use OrderJobsApp.Mailer
    use weft::Weft.JobQueue
    use weft::Weft.JobStatus
    use weft::Weft.JobStore
    use weft::Weft.JobWorker
    use weft::Weft.Json
    use weft::Weft.Spec
    use weft::Weft.TestAssert
    use weft::Weft.TestClient
    use weft::Weft.TestEffects
    use weft::Weft.WorkerConfig

    ///
    /// 100% PURE end-to-end test of HTTP request -> JobQueue -> delayed execution ->
    /// exponential backoff retry! Zero IO, zero threads, zero sleeps!
    ///
    @Test
    def testOrderJobsDelayedAndRetryPurely(): Unit \ Assert = {
        region rc {
            let now = Ref.fresh(rc, 1000i64);
            let sentEmails = Ref.fresh(rc, Nil);
            let app = OrderJobsApp.buildApp();
            let reg = OrderJobsApp.buildRegistry();
            let cfg = WorkerConfig.default() |> WorkerConfig.withRetryBackoffMs(1000i64);

            run {
                // 1. POST /orders at t = 1000ms -> enqueues immediate confirm + 5000ms delayed followup
                let rOrder = TestClient.postJson(
                    "/orders",
                    Json.obj(("orderId", Json.str("ORD-42")) :: ("email", Json.str("ada@example.com")) :: Nil),
                    app
                );
                TestAssert.status(202, rOrder);

                // 2. POST /orders/ORD-42/webhook -> fails attempt 1, succeeds on attempt 2 after 1000ms backoff
                TestAssert.status(202, TestClient.postText("/orders/ORD-42/webhook", "", app));

                // 3. Drain at t = 1000ms: confirm completes, webhook fails attempt 1 (rescheduled to t = 2000ms)
                assertEq(expected = 2, JobWorker.drain(cfg, reg));
                assertEq(expected = ("ada@example.com", "Order ORD-42 confirmed") :: Nil, Ref.get(sentEmails));

                // 4. Advance clock by 1s (t = 2000ms) -> webhook retries and completes!
                TestEffects.advanceSeconds(1i64, now);
                assertEq(expected = 1, JobWorker.drain(cfg, reg));

                // 5. Advance clock by 4s (t = 6000ms) -> delayed followup runs!
                TestEffects.advanceSeconds(4i64, now);
                assertEq(expected = 1, JobWorker.drain(cfg, reg));
                assertEq(
                    expected =
                        ("ada@example.com", "How was order ORD-42?") ::
                        ("ada@example.com", "Order ORD-42 confirmed") ::
                        Nil,
                    Ref.get(sentEmails)
                );

                // 6. Inspect GET /jobs?status=completed via HTTP
                let rJobs = TestClient.get("/jobs?status=completed", app);
                TestAssert.ok(rJobs);
                TestAssert.jsonField("count", Json.int(3), rJobs);

                assertEq(expected = 3, List.length(JobStore.listJobs(None, Some(JobStatus.Completed))))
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
    }

    @Test
    def testExecutableSpecJobQueueTracesAndSpecUi(): Unit \ Assert = {
        let report = OrderJobsApp.runLiveSpecsPure();
        Spec.assertAll(report);
        Spec.assertFullCoverage(report);
        assertEq(expected = 100, Spec.coveragePercent(report));

        let app = OrderJobsApp.buildApp();
        let page = run {
            TestClient.get("/_specs", app)
        } with JobQueue.runWithStore
          with JobStore.runPure
          with TestEffects.runFixedClock(1000i64)
          with TestEffects.runSilentLogger;
        TestAssert.ok(page);
        TestAssert.bodyContains("Background Jobs API", page);
        TestAssert.bodyContains("JobQueue.enqueue", page);
        TestAssert.bodyContains("seq-svg", page)
    }

}
