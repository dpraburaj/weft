mod Integration.TestWalHealthAndScheduler {
    use Assert.{assertEq, assertTrue}
    use Support.DbHarness
    use Time.Clock
    use weft::Weft.Cache
    use weft::Weft.Db.Sqlite
    use weft::Weft.DbError
    use weft::Weft.Email
    use weft::Weft.Health
    use weft::Weft.JobStore
    use weft::Weft.RateLimiter
    use weft::Weft.Response
    use weft::Weft.Scheduler
    use weft::Weft.ScheduleStore
    use weft::Weft.SessionStore
    use weft::Weft.TestAssert
    use weft::Weft.TestClient
    use weft::Weft.TestSession

    @Test
    pub def testPooledWalHealthzReadyzDrainSchedulerAndPasswordReset(): Unit \ {IO, Assert} =
        DbHarness.withPooledWalTestEnv((db, drainState, app) -> {
            // 1. /healthz, /health, /readyz -> 200; DrainState flips /readyz -> 503
            TestAssert.ok(TestClient.get("/healthz", app));
            let h = TestClient.get("/health", app);
            TestAssert.ok(h);
            TestAssert.bodyContains("sqlite-wal", h);
            TestAssert.ok(TestClient.get("/readyz", app));

            Health.markDraining(drainState);
            assertEq(expected = 503, Response.statusCode(TestClient.get("/readyz", app)));

            // 2. Maintenance scheduler runs all 4 periodic tasks cleanly on pooled SQLite WAL
            let sched = ShopApp.maintenanceScheduler();
            let tickRes = run {
                Scheduler.tick(sched)
            } with ScheduleStore.runWithDb
              with SessionStore.runWithDb
              with Cache.runWithDb
              with RateLimiter.runWithDb
              with JobStore.runWithDb
              with Sqlite.runWith(db)
              with DbError.runToResult
              with Clock.runWithIO
              with Logger.runWithIO;
            match tickRes {
                case Ok(ran) => assertEq(expected = 4, List.length(ran))
                case Err((_, msg)) => Assert.fail("Scheduler failed: ${msg}")
            };

            // 3. Full Password Reset flow: /forgot-password -> job email -> /reset-password/:token -> login with new password!
            region rc {
                let s = TestSession.make(rc);
                let _ = TestSession.get("/forgot-password", app, s);
                let rFp = TestSession.postFormWithCsrf("/forgot-password", ("email", "ada@example.com") :: Nil, app, s);
                TestAssert.status(303, rFp);

                let emails = DbHarness.drainJobs(db);
                assertEq(expected = 1, List.length(emails));
                let resetLink = match emails {
                    case e :: _ =>
                        let txt = Option.getWithDefault("", Email.textBody(e));
                        match List.last(String.splitOn({substr = "/reset-password/"}, txt)) {
                            case Some(tok) => "/reset-password/${String.trim(tok)}"
                            case None      => ""
                        }
                    case Nil => ""
                };
                assertTrue(String.startsWith({prefix = "/reset-password/"}, resetLink));

                let rForm = TestSession.get(resetLink, app, s);
                TestAssert.ok(rForm);
                let rReset = TestSession.postFormWithCsrf(resetLink, ("password", "newcoffee999") :: Nil, app, s);
                TestAssert.status(303, rReset);

                // Old password fails, new password succeeds!
                let rOld = DbHarness.loginAs("ada@example.com", "coffee123", app, s);
                TestAssert.status(422, rOld);
                let rNew = DbHarness.loginAs("ada@example.com", "newcoffee999", app, s);
                TestAssert.status(303, rNew)
            }
        })

}
