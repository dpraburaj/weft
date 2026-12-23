mod TestHighFindingsBatch5 {
    use Assert.assertEq
    use Assert.assertFalse
    use Assert.assertTrue
    use Time.Clock
    use Weft.App
    use Weft.Body
    use Weft.Cache
    use Weft.Db.Sqlite
    use Weft.DbError
    use Weft.Email
    use Weft.Headers
    use Weft.Health
    use Weft.HttpClient
    use Weft.Job
    use Weft.JobQueue
    use Weft.JobStore
    use Weft.JobWorker
    use Util.Json
    use Util.Json.Json.JObject
    use Weft.Mailer
    use Weft.Method
    use Weft.Metrics
    use Weft.Middleware
    use Weft.Random
    use Weft.Redis
    use Weft.Redis.RedisConfig
    use Weft.Request
    use Weft.Response
    use Weft.Router
    use Weft.S3Storage
    use Weft.Schedule
    use Weft.ScheduleStore
    use Weft.Server
    use Weft.ServerConfig
    use Weft.ServerHandle
    use Weft.Status
    use Weft.Storage
    use Weft.StorageError
    use Weft.TestEffects
    use Weft.Tracing
    use Weft.WorkerHandle

    import java.io.{File => JFile}
    import java.lang.AssertionError
    import java.lang.Exception
    import java.lang.InterruptedException
    import java.lang.Runnable
    import java.lang.RuntimeException
    import java.lang.System
    import java.lang.Thread
    import java.nio.file.Files
    import java.nio.file.Path
    import java.nio.file.Paths
    import java.util.concurrent.CountDownLatch
    import java.util.concurrent.TimeUnit
    import java.util.concurrent.atomic.AtomicInteger
    import java.util.logging.Level
    import java.util.logging.{Logger => JulLogger}

    @Test
    def testJobLeaseFencingLastErrorClearBackoffOverflowAndWorkerSurvival(): Unit \ {Assert, IO} = {
        // 1. Overflow-safe backoff & delay saturation
        assertEq(expected = Int64.maxValue(), JobWorker.computeBackoff(Int64.maxValue() / 4i64, 5));
        assertEq(expected = 4000i64, JobWorker.computeBackoff(1000i64, 3));

        // 2. Lease fencing + clearing last_error on completion (both pure and SQLite!)
        def runFencingCheck(): Unit \ {JobStore, Assert} = {
            let farSpec = Job.spec("delayed", JObject(Map.empty())) |> Job.withDelayMs(Int64.maxValue());
            let farJob = JobStore.insertJob(farSpec, 1000i64);
            assertEq(expected = Int64.maxValue(), Job.runAtMs(farJob));

            let job = JobStore.insertJob(Job.spec("work", JObject(Map.empty())) |> Job.withMaxAttempts(3), 1000i64);
            let jid = Job.id(job);
            // Attempt 1 claimed
            let c1 = JobStore.claimNext("default", 1000i64);
            assertEq(expected = Some(1), Option.map(Job.attempts, c1));
            // Lease expires -> reclaimed -> attempt 2 claimed
            let reclaimed = JobStore.reclaimStale(1500i64, 2000i64);
            assertEq(expected = 1, reclaimed);
            let c2 = JobStore.claimNext("default", 2000i64);
            assertEq(expected = Some(2), Option.map(Job.attempts, c2));

            // Stale worker from attempt 1 tries to complete / retry / dead-letter -> ALL rejected!
            assertFalse(JobStore.markCompletedAttempt(jid, 1, 2100i64));
            assertFalse(JobStore.markRetryAttempt(jid, 1, 9000i64, "stale err", 2100i64));
            assertFalse(JobStore.markDeadAttempt(jid, 1, "stale dead", 2100i64));
            assertEq(expected = Some(Job.Status.Running), Option.map(Job.status, JobStore.findJob(jid)));

            // Legitimate worker on attempt 2 completes -> succeeds AND clears previous reclaim lastError!
            assertTrue(JobStore.markCompletedAttempt(jid, 2, 2200i64));
            match JobStore.findJob(jid) {
                case None => Assert.fail("Expected completed job")
                case Some(done) =>
                    assertEq(expected = Job.Status.Completed, Job.status(done));
                    assertEq(expected = None, Job.lastError(done))
            }
        };

        JobStore.runPure(() -> runFencingCheck());

        match Sqlite.open(Sqlite.inMemoryConfig()) {
            case Err(e) => Assert.fail(e)
            case Ok(db) =>
                let dbRes = DbError.runToResult(() -> Sqlite.runWith(db, () -> {
                    JobStore.initSchema();
                    JobStore.runWithDb(() -> runFencingCheck())
                }));
                Sqlite.close(db);
                assertTrue(Result.isOk(dbRes))
        };

        // 3. WorkerHandle loop survives a non-Exception Throwable (AssertionError) and keeps running
        let testLog = JulLogger.getLogger("weft.test.silent");
        let prevParent = testLog.getUseParentHandlers();
        let prevLevel = testLog.getLevel();
        testLog.setUseParentHandlers(false);
        testLog.setLevel(Level.OFF);
        let calls = new AtomicInteger(0);
        let recovered = new CountDownLatch(1);
        let wh = WorkerHandle.spawnLoop("weft-test-throwable", 1, 10i64, 10i64, "weft.test.silent", () -> {
            let n = calls.incrementAndGet();
            if (n == 1) {
                throw new AssertionError("boom error")
            } else {
                recovered.countDown();
                false
            }
        });
        assertTrue(recovered.await(5i64, TimeUnit.SECONDS));
        assertTrue(WorkerHandle.isRunning(wh));
        WorkerHandle.stop(wh);
        testLog.setUseParentHandlers(prevParent);
        testLog.setLevel(prevLevel);
        assertFalse(WorkerHandle.isRunning(wh))
    }

    @Test
    def testSchedulerAtomicClaimCronOverflowAndDomDowOrSemantics(): Unit \ {Assert, IO} = {
        // 1. Cron step Int32.maxValue() must NOT infinite-loop
        match Schedule.cron("*/2147483647 * * * *") {
            case Err(e) => Assert.fail("Expected valid stepped cron, got: ${e}")
            case Ok(_)  => ()
        };

        // 2. Vixie/POSIX cron DOM + DOW OR semantics: "0 9 15 * 1"
        //    2026-01-05T09:00:00Z is Monday (dow=1, dom=5) -> 1767603600000ms -> matches via DOW!
        //    2026-01-15T09:00:00Z is Thursday (dow=4, dom=15) -> 1768467600000ms -> matches via DOM!
        //    2026-01-06T09:00:00Z is Tuesday (dow=2, dom=6) -> 1767690000000ms -> does NOT match!
        match Schedule.cron("0 9 15 * 1") {
            case Err(e) => Assert.fail(e)
            case Ok(s) =>
                assertTrue(Schedule.isDue(s, None, 1767603600000i64));
                assertTrue(Schedule.isDue(s, None, 1768467600000i64));
                assertFalse(Schedule.isDue(s, None, 1767690000000i64))
        };

        // 3. Atomic ScheduleStore.claimRun prevents duplicate execution across concurrent nodes (Memory & SQLite)
        let mem = ScheduleStore.makeInMemory();
        ScheduleStore.runInMemory(mem, () -> {
            assertTrue(ScheduleStore.claimRun("billing", None, 1000i64));
            assertFalse(ScheduleStore.claimRun("billing", None, 1000i64));
            assertTrue(ScheduleStore.claimRun("billing", Some(1000i64), 2000i64));
            assertFalse(ScheduleStore.claimRun("billing", Some(1000i64), 2000i64))
        });

        match Sqlite.open(Sqlite.inMemoryConfig()) {
            case Err(e) => Assert.fail(e)
            case Ok(db) =>
                let r = DbError.runToResult(() -> Sqlite.runWith(db, () -> {
                    ScheduleStore.initSchema();
                    ScheduleStore.runWithDb(() -> {
                        assertTrue(ScheduleStore.claimRun("billing", None, 1000i64));
                        assertFalse(ScheduleStore.claimRun("billing", None, 1000i64));
                        assertTrue(ScheduleStore.claimRun("billing", Some(1000i64), 2000i64));
                        assertFalse(ScheduleStore.claimRun("billing", Some(1000i64), 2000i64))
                    })
                }));
                Sqlite.close(db);
                assertTrue(Result.isOk(r))
        }
    }

    @Test
    def testCacheSaturatingTtlAtomicPullAndBoundedLocks(): Unit \ {Assert, IO} = {
        // 1. Saturating TTL addition (no Int64 wraparound to negative)
        let store = Cache.makeInMemoryWithCapacity(3);
        run {
            Cache.put("huge", "alive", Int64.maxValue());
            assertEq(expected = Some("alive"), Cache.get("huge"));

            // Bounded lock table: acquiring 10 distinct locks evicts oldest so capacity stays bounded
            List.forEach(i -> {
                assertTrue(Cache.tryLock("lock-${i}", "owner", Int32.toInt64(i + 1) * 1000i64))
            }, List.range(0, 10));
            // Oldest lock-0 was evicted so another owner can acquire it
            assertTrue(Cache.tryLock("lock-0", "other-owner", 5000i64))
        } with Cache.runInMemory(store)
          with TestEffects.runFixedClock(5000i64);

        // 2. Concurrent atomic Cache.pull: exactly ONE of 16 threads receives the one-time token!
        let mem = Cache.makeInMemory();
        run {
            Cache.put("otp:42", "secret-token", 60000i64)
        } with Cache.runInMemory(mem)
          with TestEffects.runFixedClock(1000i64);

        let winners = new AtomicInteger(0);
        let ready = new CountDownLatch(16);
        let go = new CountDownLatch(1);
        let done = new CountDownLatch(16);
        List.forEach(_ -> {
            let _ = Thread.ofVirtual().start(new Runnable {
                def $run(_r: Runnable): Unit \ IO = {
                    ready.countDown();
                    let _ = try { go.await(5i64, TimeUnit.SECONDS) } catch { case _: InterruptedException => false };
                    let got = run {
                        Cache.pull("otp:42")
                    } with Cache.runInMemory(mem)
                      with TestEffects.runFixedClock(2000i64);
                    match got {
                        case Some("secret-token") => let _ = winners.incrementAndGet(); ()
                        case _                    => ()
                    };
                    done.countDown()
                }
            });
            ()
        }, List.range(0, 16));
        assertTrue(ready.await(5i64, TimeUnit.SECONDS));
        go.countDown();
        assertTrue(done.await(5i64, TimeUnit.SECONDS));
        assertEq(expected = 1, winners.get());

        // 3. Atomic Cache.pull on SQLite
        match Sqlite.open(Sqlite.inMemoryConfig()) {
            case Err(e) => Assert.fail(e)
            case Ok(db) =>
                let r = DbError.runToResult(() -> Sqlite.runWith(db, () -> {
                    Cache.initSchema();
                    run {
                        Cache.put("once", "val", 60000i64);
                        assertEq(expected = Some("val"), Cache.pull("once"));
                        assertEq(expected = None, Cache.pull("once"))
                    } with Cache.runWithDb
                      with TestEffects.runFixedClock(1000i64)
                }));
                Sqlite.close(db);
                assertTrue(Result.isOk(r))
        }
    }

    @Test
    def testStorageLocalSymlinkCycleBrokenLinkAndDeleteSymlinkTargetSafety(): Unit \ {Assert, IO} = {
        let tmpRoot = new JFile(System.getProperty("java.io.tmpdir"), "weft-b5-storage-${System.nanoTime()}");
        let _ = tmpRoot.mkdirs();
        let rootStr = tmpRoot.getAbsolutePath();
        let rootPath = tmpRoot.toPath();

        let res = run {
            StorageError.runToResult(() -> {
                Storage.putText("keep.txt", "precious");
                Storage.putText("sub/nested.txt", "ok");
                ()
            })
        } with Storage.runWithDir(rootStr)
          with TestEffects.runFixedClock(1000i64);
        assertTrue(Result.isOk(res));

        // Create: (a) symlink alias -> keep.txt, (b) symlink dir cycle sub/loop -> .., (c) broken symlink
        let aliasPath = rootPath.resolve("alias.txt");
        let loopPath = rootPath.resolve("sub").resolve("loop");
        let brokenPath = rootPath.resolve("broken.txt");
        let emptyStrs: Array[String, Global] = unsafe Write[Global] as IO { Array#{} @ Global };
        let _ = Files.createSymbolicLink(aliasPath, rootPath.resolve("keep.txt"));
        let _ = Files.createSymbolicLink(loopPath, Paths.get("..", emptyStrs));
        let _ = Files.createSymbolicLink(brokenPath, Paths.get("/nonexistent-weft-target-xyz", emptyStrs));

        let check = run {
            StorageError.runToResult(() -> {
                // Storage.list must NOT StackOverflow on directory symlink cycle or fail on broken symlink
                let files = Storage.list("");
                let names = List.map(Storage.filePath, files);
                assertTrue(List.memberOf("keep.txt", names));
                assertTrue(List.memberOf("sub/nested.txt", names));
                assertFalse(List.memberOf("broken.txt", names));

                // Deleting the symlink deletes ONLY the symlink, preserving keep.txt intact!
                assertTrue(Storage.delete("alias.txt"));
                assertFalse(Storage.exists("alias.txt"));
                assertTrue(Storage.exists("keep.txt"));
                assertEq(expected = "precious", Storage.getText("keep.txt"))
            })
        } with Storage.runWithDir(rootStr)
          with TestEffects.runFixedClock(1000i64);

        // Cleanup
        let _ = Files.deleteIfExists(aliasPath);
        let _ = Files.deleteIfExists(loopPath);
        let _ = Files.deleteIfExists(brokenPath);
        let _ = Files.deleteIfExists(rootPath.resolve("sub").resolve("nested.txt"));
        let _ = Files.deleteIfExists(rootPath.resolve("sub"));
        let _ = Files.deleteIfExists(rootPath.resolve("keep.txt"));
        let _ = Files.deleteIfExists(rootPath);
        assertTrue(Result.isOk(check))
    }

    @Test
    def testS3SigV4FixesXmlUnescapeAndPagination(): Unit \ Assert = {
        // 1. Presigned URL rejects traversal keys instead of signing "../other-bucket/secret"
        let cfg = S3Storage.r2("acct123", "my-bucket", "AKIA", "SECRET");
        assertTrue(Result.isErr(S3Storage.presignUrlResult(cfg, Method.Get, "../other-bucket/secret", 300i64, 1700000000000i64)));
        assertEq(expected = "", S3Storage.presignUrl(cfg, Method.Get, "../other-bucket/secret", 300i64, 1700000000000i64));

        // 2. SigV4 canonical query sorts by (key, value) tuple ("a=1" BEFORE "a-b=2"),
        //    omits default :443 port, preserves proxy base path, and merges duplicate headers!
        let proxyCfg = S3Storage.make("https://s3.us-east-1.amazonaws.com:443/proxy", "us-east-1", "bkt", "AKIA", "SECRET");
        let signedReq = S3Storage.signRequest(
            proxyCfg,
            Method.Get,
            Some("dir/item.txt"),
            ("a-b", "2") :: ("a", "1") :: Nil,
            ("X-Amz-Meta-Tag", "first   val") :: ("x-amz-meta-tag", "second") :: Nil,
            Vector.empty(),
            1700000000000i64
        );
        let url = HttpClient.reqUrl(signedReq);
        assertTrue(String.startsWith({prefix = "https://s3.us-east-1.amazonaws.com/proxy/bkt/dir/item.txt?a=1&a-b=2"}, url));
        let auth = Option.getWithDefault("", HttpClient.reqHeader("Authorization", signedReq));
        // Duplicate x-amz-meta-tag must appear only ONCE in SignedHeaders
        assertTrue(String.contains({substr = "SignedHeaders=host;x-amz-content-sha256;x-amz-date;x-amz-meta-tag,"}, auth));

        // 3. XML unescaping: &amp;lt; must become &lt; (not <), plus numeric entities
        let xml = "<ListBucketResult><Contents><Key>a&amp;lt;b&#x26;c&#39;d.txt</Key><Size>10</Size></Contents></ListBucketResult>";
        let parsed = S3Storage.parseListObjectsV2Xml(xml);
        assertEq(expected = "a&lt;b&c'd.txt" :: Nil, List.map(Storage.filePath, parsed));

        // 4. Multi-page ListObjectsV2 pagination follows NextContinuationToken
        let page1 =
            "<ListBucketResult><IsTruncated>true</IsTruncated><NextContinuationToken>tok2</NextContinuationToken>" +
            "<Contents><Key>p/1.txt</Key><Size>1</Size></Contents></ListBucketResult>";
        let page2 =
            "<ListBucketResult><IsTruncated>false</IsTruncated>" +
            "<Contents><Key>p/2.txt</Key><Size>2</Size></Contents></ListBucketResult>";
        let (listRes, reqs) = run {
            StorageError.runToResult(() -> Storage.list("p"))
        } with S3Storage.runWithS3(cfg)
          with HttpClient.runRecording(req ->
              if (String.contains({substr = "continuation-token=tok2"}, HttpClient.reqUrl(req)))
                  Ok(HttpClient.makeResponse(200, Headers.empty(), Body.text(page2)))
              else
                  Ok(HttpClient.makeResponse(200, Headers.empty(), Body.text(page1)))
          )
          with TestEffects.runFixedClock(1700000000000i64);
        assertEq(expected = 2, List.length(reqs));
        match listRes {
            case Ok(items) => assertEq(expected = "p/1.txt" :: "p/2.txt" :: Nil, List.map(Storage.filePath, items))
            case Err((_, e)) => Assert.fail("Multi-page S3 list failed: ${e}")
        }
    }

    @Test
    def testRedisFromUrlValidation(): Unit \ Assert = {
        match Redis.fromUrl("redis://redis_cache:6380/3") {
            case Err(e) => Assert.fail("Underscore Redis host rejected: ${e}")
            case Ok(RedisConfig.RedisConfig(r)) =>
                assertEq(expected = "redis_cache", r#host);
                assertEq(expected = 6380, r#port);
                assertEq(expected = 3, r#database)
        };
        assertTrue(Result.isErr(Redis.fromUrl("redis://alice:@redis.local:6379")));
        assertTrue(Result.isErr(Redis.fromUrl("redis://redis.local:6379/notadb")));
        assertTrue(Result.isErr(Redis.fromUrl("redis://redis.local:6379/-1")));
        assertTrue(Result.isErr(Redis.fromUrl("redis://:6379")))
    }

    @Test
    def testEmailAndMailerFixes(): Unit \ Assert = {
        let badEmail = Email.make("noreply@weft.dev", "victim@example.com\r\nBcc: evil@attacker.com", "Hello");
        assertTrue(Result.isErr(Email.validate(badEmail)));
        assertTrue(Result.isErr(Email.fromJson(Email.toJson(badEmail))));

        let otpEmail = Email.make("noreply@weft.dev", "ada@example.com", "Your code")
            |> Email.withText("Super secret OTP-998877");
        let (logRes, logs) = TestEffects.runCollectingLogger(() ->
            Mailer.runLogging(() -> Mailer.sendResult(otpEmail))
        );
        assertTrue(Result.isOk(logRes));
        let allLogText = String.intercalate("\n", List.map(snd, logs));
        assertTrue(String.contains({substr = "Your code"}, allLogText));
        assertFalse(String.contains({substr = "OTP-998877"}, allLogText));

        let badSchemeRes = HttpClient.runMock(_ -> Ok(HttpClient.okResponse("ok")), () ->
            Mailer.runWithHttpApi("file:///etc/passwd", "key", Email.toJson, () -> Mailer.sendResult(otpEmail))
        );
        assertTrue(Result.isErr(badSchemeRes));

        let hugeErrBody = String.repeat(500, "Z");
        let truncRes = HttpClient.runMock(_ -> Ok(HttpClient.makeResponse(500, Headers.empty(), Body.text(hugeErrBody))), () ->
            Mailer.runWithHttpApi("https://mail.example.com/send", "key", Email.toJson, () -> Mailer.sendResult(otpEmail))
        );
        match truncRes {
            case Err(msg) => assertTrue(String.length(msg) <= 210)
            case Ok(_)    => Assert.fail("Expected HTTP 500 mail failure")
        }
    }

    @Test
    def testHttpClientNoRedirectAndMaxBodyCap(): Unit \ {Assert, IO} = {
        let pureApp: App[{}] = Router.empty()
            |> Router.get("/redir", () -> Response.redirect("/secret"))
            |> Router.get("/secret", () -> Response.text("leaked-secret"))
            |> Router.get("/big", () -> Response.text(String.repeat(200, "A")))
            |> Router.toApp
            |> Middleware.errorJson;
        let app: App[IO] = req -> checked_ecast(pureApp(req));
        match Server.start(ServerConfig.local(0) |> ServerConfig.withLogServerErrors(false), app) {
            case Err(e) => Assert.fail(e)
            case Ok(h) =>
                let baseUrl = ServerHandle.url(h);
                let tightClient = HttpClient.makeJdkWithConfig(
                    HttpClient.defaultJdkConfig() |> HttpClient.withMaxResponseBytes(64i64)
                );
                let (redirRes, bigRes) = HttpClient.runWithJdkClient(tightClient, () -> {
                    let r1 = HttpClient.get("${baseUrl}/redir");
                    let r2 = HttpClient.get("${baseUrl}/big");
                    (r1, r2)
                });
                HttpClient.closeJdk(tightClient);
                ServerHandle.stop(0, h);
                match redirRes {
                    case Ok(resp) => assertEq(expected = 302, HttpClient.resStatus(resp))
                    case Err(e)   => Assert.fail("Expected 302 without auto-follow, got: ${e}")
                };
                assertTrue(Result.isErr(bigRes))
        }
    }

    @Test
    def testMetricsAndTracingFixes(): Unit \ {Assert, IO} = {
        let mStore = Metrics.makeInMemoryWithCapacity(3);
        let prom = Metrics.runInMemory(mStore, () -> {
            Metrics.set("g_inf", ("a-b", "1") :: ("a_b", "2") :: Nil, Float64.positiveInfinity());
            Metrics.set("g_ninf", Nil, Float64.negativeInfinity());
            Metrics.observeWithBuckets("h_lat", ("le", "custom") :: Nil, 0.2, 0.5 :: Nil);
            // 4th distinct series exceeds capacity 3 -> dropped without OOM
            Metrics.inc("dropped_metric", Nil);
            Metrics.renderPrometheus()
        });
        assertTrue(String.contains({substr = "g_inf{a_b=\"2\"} +Inf"}, prom));
        assertTrue(String.contains({substr = "g_ninf -Inf"}, prom));
        assertTrue(String.contains({substr = "h_lat_bucket{label_le=\"custom\",le=\"0.5\"} 1"}, prom));
        assertFalse(String.contains({substr = "dropped_metric"}, prom));

        assertEq(expected = None, Tracing.parseTraceparent("00-0af7651916cd43dd8448eb211c80319c-b7ad6b7169203331-01-extra"));
        assertEq(expected = None, Tracing.parseTraceparent("01-0af7651916cd43dd8448eb211c80319c-b7ad6b7169203331-01-"));
        assertTrue(Option.nonEmpty(Tracing.parseTraceparent("01-0af7651916cd43dd8448eb211c80319c-b7ad6b7169203331-01-future")));

        let unsampledTp = "00-0af7651916cd43dd8448eb211c80319c-b7ad6b7169203331-00";
        let tracedApp = Router.empty()
            |> Router.get("/ping", () -> Tracing.inSpan("inner", "internal", Nil, () -> "pong"))
            |> Router.toApp
            |> Middleware.errorJson
            |> Tracing.middleware;
        let (trRes, recordedSpans) = run {
            tracedApp(Request.get("/ping") |> Request.withHeader("traceparent", unsampledTp))
        } with Tracing.runRecording
          with TestEffects.runFixedClock(1000i64)
          with Random.runDeterministic(7i64);
        assertEq(expected = 0, List.length(recordedSpans));
        let respTp = Option.getWithDefault("", Response.header("traceparent", trRes));
        assertTrue(String.endsWith({suffix = "-00"}, respTp))
    }

    @Test
    def testHealthConcurrencyRedactionAndErrorIsolation(): Unit \ {Assert, IO} = {
        let dupReport = Health.makeReport(false, false,
            Health.makeOutcome("db", false, 5i64, Some("secret pg password leak")) ::
            Health.makeOutcome("db", true, 1i64, None) :: Nil
        );
        let dupJson = Json.toCompactString(Health.reportToJson(dupReport));
        assertTrue(String.contains({substr = "\"status\":\"down\""}, dupJson));
        let pubJson = Json.toCompactString(Health.reportToPublicJson(dupReport));
        assertFalse(String.contains({substr = "secret pg password leak"}, pubJson));
        assertTrue(String.contains({substr = "\"status\":\"down\""}, pubJson));

        let throwingChecks: Health[IO] = Health.empty()
            |> Health.check("boom", () -> {
                if (System.currentTimeMillis() >= 0i64) throw new RuntimeException("db socket died") else Ok(())
            });
        let evalRep = TestEffects.runFixedClock(1000i64, () -> Health.evaluate(throwingChecks));
        assertFalse(Health.reportHealthy(evalRep));

        let slowChecks = Health.empty()
            |> Health.check("fast", () -> checked_ecast(Ok(())))
            |> Health.check("hung", () -> {
                try { Thread.sleep(5000i64) } catch { case _: InterruptedException => () };
                Ok(())
            });
        let timedRep = Health.evaluateWithTimeout(80i64, slowChecks);
        assertFalse(Health.reportHealthy(timedRep));
        let timedJson = Json.toCompactString(Health.reportToJson(timedRep));
        assertTrue(String.contains({substr = "timed out"}, timedJson))
    }

}
