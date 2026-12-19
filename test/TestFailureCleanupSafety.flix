mod TestFailureCleanupSafety {
    use Assert.assertEq
    use Assert.assertFalse
    use Assert.assertTrue
    use Time.Clock
    use Weft.App
    use Weft.Body
    use Weft.Cache
    use Weft.Db
    use Weft.Db.ConnectionPool
    use Weft.Db.PoolConfig
    use Weft.Db.PoolStats
    use Weft.Db.Sqlite
    use Weft.Db.SqliteConfig
    use Weft.DbError
    use Weft.DbErrorKind
    use Weft.HttpError
    use Weft.Job
    use Weft.JobQueue
    use Weft.JobRegistry
    use Weft.JobSpec
    use Weft.JobStatus
    use Weft.JobStore
    use Weft.JobWorker
    use Weft.Json
    use Weft.Metrics
    use Weft.Middleware
    use Weft.PubSub
    use Weft.Random
    use Weft.Request
    use Weft.RequestStream
    use Weft.Response
    use Weft.Schedule
    use Weft.Scheduler
    use Weft.ScheduleStore
    use Weft.Server
    use Weft.ServerConfig
    use Weft.ServerHandle
    use Weft.Span
    use Weft.SqlValue
    use Weft.Status
    use Weft.StorageError
    use Weft.TestEffects
    use Weft.Tracing
    use Weft.WebSocket
    use Weft.WorkerConfig

    import java.util.Objects
    import java.io.ByteArrayInputStream
    import java.io.{File => JFile}
    import java.io.IOException
    import java.io.InputStream
    import java.lang.CharSequence
    import java.lang.Exception
    import java.lang.IllegalStateException
    import java.lang.{Object => JObject}
    import java.lang.RuntimeException
    import java.lang.System
    import java.lang.Thread
    import java.net.URI
    import java.net.http.{HttpClient => JHttpClient}
    import java.net.http.{WebSocket => JWebSocket}
    import java.net.http.{WebSocket$Listener => JWsListener}
    import java.nio.file.Files
    import java.util.Properties
    import java.util.concurrent.CompletableFuture
    import java.util.concurrent.CompletionStage
    import java.util.concurrent.CountDownLatch
    import java.util.concurrent.TimeUnit
    import java.util.concurrent.atomic.AtomicInteger
    import org.sqlite.JDBC

    def makeTempDbPath(tag: String): String \ IO = {
        let dir = System.getProperty("java.io.tmpdir");
        let f = new JFile(dir, "weft-cleanup-${tag}-${System.nanoTime()}.db");
        f.getAbsolutePath()
    }

    def cleanupSqliteFiles(path: String): Unit \ IO = {
        let _ = (new JFile(path)).delete();
        let _ = (new JFile("${path}-wal")).delete();
        let _ = (new JFile("${path}-shm")).delete();
        ()
    }

    // =========================================================================
    // 1. ConnectionPool: Evict on ConnectionFailed, Idempotent Release/Evict,
    //    Permit Leak Safety, and Proactive Tail Eviction
    // =========================================================================

    @Test
    def testConnectionPoolEvictsOnConnectionFailedAndIdempotentRelease(): Unit \ {Assert, IO} = {
        let dbPath = makeTempDbPath("pool-evict");
        let jdbcUrl = "jdbc:sqlite:${dbPath}";
        let factory = () -> {
            let driver = new JDBC();
            let conn = driver.connect(jdbcUrl, new Properties());
            Ok(conn)
        };
        let cfg = PoolConfig.make(2)
            |> PoolConfig.withMinIdle(1)
            |> PoolConfig.withAcquireTimeoutMs(60i64)
            |> PoolConfig.withValidationTimeoutSec(0);

        match ConnectionPool.open(cfg, factory) {
            case Err(msg) =>
                cleanupSqliteFiles(dbPath);
                Assert.fail("Failed to open pool: ${msg}")
            case Ok(pool) =>
                assertEq(expected = 1i64, PoolStats.totalCreated(ConnectionPool.stats(pool)));

                // Returning Err(ConnectionFailed) from withConnection MUST evict (not return to idle)
                let failedRes: Result[(DbErrorKind, String), Int32] =
                    ConnectionPool.withConnection(pool, _conn -> checked_ecast(Err((DbErrorKind.ConnectionFailed, "socket reset"))));
                match failedRes {
                    case Err((DbErrorKind.ConnectionFailed, _)) => ()
                    case _ => Assert.fail("Expected ConnectionFailed result")
                };
                assertEq(expected = 0, PoolStats.activeConnections(ConnectionPool.stats(pool)));
                assertEq(expected = 0, PoolStats.idleConnections(ConnectionPool.stats(pool)));

                // Next borrow must open a brand-new connection (#2) instead of reusing the evicted one
                let c1 = match ConnectionPool.borrow(pool) {
                    case Ok(c)       => c
                    case Err((_, e)) => Assert.fail("Borrow c1 failed: ${e}"); unreachable!()
                };
                assertEq(expected = 2i64, PoolStats.totalCreated(ConnectionPool.stats(pool)));
                let c2 = match ConnectionPool.borrow(pool) {
                    case Ok(c)       => c
                    case Err((_, e)) => Assert.fail("Borrow c2 failed: ${e}"); unreachable!()
                };
                assertEq(expected = 2, PoolStats.activeConnections(ConnectionPool.stats(pool)));

                // Double release and double evict must be idempotent (no negative activeCount or inflated permits)
                ConnectionPool.release(pool, c1);
                ConnectionPool.release(pool, c1);
                ConnectionPool.evict(pool, c2);
                ConnectionPool.evict(pool, c2);
                assertEq(expected = 0, PoolStats.activeConnections(ConnectionPool.stats(pool)));

                // Verify maxConnections=2 permits were NOT inflated past 2
                let b1 = match ConnectionPool.borrow(pool) {
                    case Ok(c)       => c
                    case Err((_, e)) => Assert.fail("Re-borrow 1 failed: ${e}"); unreachable!()
                };
                let b2 = match ConnectionPool.borrow(pool) {
                    case Ok(c)       => c
                    case Err((_, e)) => Assert.fail("Re-borrow 2 failed: ${e}"); unreachable!()
                };
                match ConnectionPool.borrow(pool) {
                    case Err((DbErrorKind.ConnectionFailed, _)) => ()
                    case Err((_, _)) => Assert.fail("Expected ConnectionFailed timeout")
                    case Ok(extra) =>
                        ConnectionPool.evict(pool, extra);
                        Assert.fail("Permits were inflated past maxConnections=2")
                };
                ConnectionPool.release(pool, b1);
                ConnectionPool.release(pool, b2);
                ConnectionPool.close(pool);
                cleanupSqliteFiles(dbPath)
        }
    }

    @Test
    def testConnectionPoolPermitReleasedOnFactoryThrowAndTailEviction(): Unit \ {Assert, IO} = {
        let dbPath = makeTempDbPath("pool-throw");
        let jdbcUrl = "jdbc:sqlite:${dbPath}";
        let attempts = new AtomicInteger(0);
        let flakyFactory = () -> {
            let n = attempts.incrementAndGet();
            if (n == 1) {
                throw new IllegalStateException("factory boom")
            } else {
                let driver = new JDBC();
                Ok(driver.connect(jdbcUrl, new Properties()))
            }
        };
        let cfg1 = PoolConfig.make(1)
            |> PoolConfig.withMinIdle(0)
            |> PoolConfig.withAcquireTimeoutMs(80i64)
            |> PoolConfig.withValidationTimeoutSec(0);

        match ConnectionPool.open(cfg1, flakyFactory) {
            case Err(msg) =>
                cleanupSqliteFiles(dbPath);
                Assert.fail("Failed to open flaky pool: ${msg}")
            case Ok(pool) =>
                let threw = try {
                    let _ = ConnectionPool.borrow(pool);
                    false
                } catch {
                    case _: IllegalStateException => true
                };
                assertTrue(threw);
                // Permit must have been released so the 2nd borrow on maxConnections=1 succeeds!
                match ConnectionPool.borrow(pool) {
                    case Ok(c) =>
                        ConnectionPool.release(pool, c)
                    case Err((_, e)) =>
                        Assert.fail("Permit leaked after factory exception: ${e}")
                };
                ConnectionPool.close(pool)
        };

        // Proactive LIFO tail eviction: steady head reuse still evicts expired tail connections
        let cfg2 = PoolConfig.make(2)
            |> PoolConfig.withMinIdle(0)
            |> PoolConfig.withIdleTimeoutMs(40i64)
            |> PoolConfig.withAcquireTimeoutMs(80i64)
            |> PoolConfig.withValidationTimeoutSec(0);
        match ConnectionPool.open(cfg2, () -> Ok((new JDBC()).connect(jdbcUrl, new Properties()))) {
            case Err(msg) =>
                cleanupSqliteFiles(dbPath);
                Assert.fail("Failed to open tail pool: ${msg}")
            case Ok(pool) =>
                let c1 = match ConnectionPool.borrow(pool) {
                    case Ok(c)       => c
                    case Err((_, e)) => Assert.fail("Tail c1 failed: ${e}"); unreachable!()
                };
                let c2 = match ConnectionPool.borrow(pool) {
                    case Ok(c)       => c
                    case Err((_, e)) => Assert.fail("Tail c2 failed: ${e}"); unreachable!()
                };
                // Put c1 at tail, c2 at head
                ConnectionPool.release(pool, c1);
                ConnectionPool.release(pool, c2);
                assertEq(expected = 2, PoolStats.idleConnections(ConnectionPool.stats(pool)));

                // Wait past idleTimeoutMs while touching head midway so head stays fresh, tail expires
                Thread.sleep(25i64);
                let head = match ConnectionPool.borrow(pool) {
                    case Ok(c)       => c
                    case Err((_, e)) => Assert.fail("Head touch failed: ${e}"); unreachable!()
                };
                ConnectionPool.release(pool, head);
                Thread.sleep(30i64);
                // Now tail (c1) is >55ms idle (>40ms), head (c2) is ~30ms idle (<40ms)
                let head2 = match ConnectionPool.borrow(pool) {
                    case Ok(c)       => c
                    case Err((_, e)) => Assert.fail("Head touch 2 failed: ${e}"); unreachable!()
                };
                // Borrow evicted expired tail c1 -> 0 idle left while head2 is active
                assertEq(expected = 0, PoolStats.idleConnections(ConnectionPool.stats(pool)));
                ConnectionPool.release(pool, head2);
                assertEq(expected = 1, PoolStats.idleConnections(ConnectionPool.stats(pool)));
                ConnectionPool.close(pool);
                cleanupSqliteFiles(dbPath)
        }
    }

    // =========================================================================
    // 2. Nested Savepoint Commit Failure, RuntimeException & Abort Rollback
    // =========================================================================

    @Test
    def testNestedSavepointCommitFailurePreservesOuterTransaction(): Unit \ {Assert, IO} = {
        match Sqlite.open(SqliteConfig.inMemory()) {
            case Err(e) => Assert.fail("Failed to open SQLite: ${e}")
            case Ok(db) =>
                let res = run {
                    let _ = Db.executeSql("CREATE TABLE items (name TEXT NOT NULL)");

                    // Outer tx must survive even if nested savepoint RELEASE fails during commitTx()
                    Db.transaction(() -> {
                        let _ = Db.execute("INSERT INTO items (name) VALUES (?)", SqlValue.text("outer-before") :: Nil);
                        let innerRes = run {
                            Db.transaction(() -> {
                                // Sabotage savepoint _weft_sp_1 so inner commitTx()'s RELEASE SAVEPOINT fails!
                                let _ = Db.executeSql("RELEASE SAVEPOINT _weft_sp_1");
                                ()
                            })
                        } with DbError.runToResult;
                        match innerRes {
                            case Err((DbErrorKind.TransactionFailed, _)) => ()
                            case _ => Assert.fail("Expected TransactionFailed on broken nested savepoint release")
                        };
                        let _ = Db.execute("INSERT INTO items (name) VALUES (?)", SqlValue.text("outer-after") :: Nil);
                        ()
                    });

                    // Db.transactionAbort rolls back cleanly on Abort
                    let abortRes = Abort.runWithResult(() ->
                        Db.transactionAbort(() -> {
                            let _ = Db.execute("INSERT INTO items (name) VALUES (?)", SqlValue.text("should-rollback-abort") :: Nil);
                            Abort.abortWithTrace("abort inside tx")
                        })
                    );
                    assertTrue(Result.isErr(abortRes));
                    ()
                } with Sqlite.runWith(db)
                  with DbError.runToResult;

                match res {
                    case Err((k, m)) => Assert.fail("Unexpected DbError (${k}): ${m}")
                    case Ok(())      => ()
                };

                // Unchecked JVM RuntimeException after a DB write inside Db.transaction unwinds
                // through Sqlite.runWith, triggering cleanupLeakedTx() (rollback + unlock!)
                let caughtRuntime = try {
                    let _ = run {
                        Db.transaction(() -> {
                            let _ = Db.execute("INSERT INTO items (name) VALUES (?)", SqlValue.text("should-rollback-runtime") :: Nil);
                            throw new RuntimeException("handler crash")
                        })
                    } with Sqlite.runWith(db)
                      with DbError.runToResult;
                    false
                } catch {
                    case _: RuntimeException => true
                };
                assertTrue(caughtRuntime);

                // Subsequent Sqlite.runWith succeeds immediately (lock not deadlocked) and only
                // outer-before + outer-after exist (runtime & abort inserts rolled back!)
                let finalRes = run {
                    Db.queryMap("SELECT name FROM items ORDER BY rowid ASC", Nil, r ->
                        Option.getWithDefault("", Weft.Row.getString("name", r))
                    )
                } with Sqlite.runWith(db)
                  with DbError.runToResult;

                Sqlite.close(db);
                match finalRes {
                    case Err((k, m)) => Assert.fail("Unexpected final DbError (${k}): ${m}")
                    case Ok(names)   => assertEq(expected = "outer-before" :: "outer-after" :: Nil, names)
                }
        }
    }

    // =========================================================================
    // 3. Cache Distributed Lock Release on RuntimeException & Abort
    // =========================================================================

    @Test
    def testCacheLocksReleasedOnExceptionAndAbort(): Unit \ {Assert, IO} = {
        run {
            // 1. withLockOwner releases lock when f() throws a JVM RuntimeException
            let threw = try {
                let _ = Cache.withLockOwner("job:sync", "owner-1", 60000i64, () -> {
                    throw new IllegalStateException("lock body boom")
                });
                false
            } catch {
                case _: IllegalStateException => true
            };
            assertTrue(threw);
            assertTrue(Cache.tryLock("job:sync", "owner-2", 60000i64));
            let _ = Cache.unlock("job:sync", "owner-2");

            // 2. withLockOwnerAbort releases lock when f() aborts via Abort
            let aborted = Abort.runWithResult(() ->
                Cache.withLockOwnerAbort("job:abort", "owner-1", 60000i64, () ->
                    Abort.abortWithTrace("aborted while locked")
                )
            );
            assertTrue(Result.isErr(aborted));
            assertTrue(Cache.tryLock("job:abort", "owner-2", 60000i64));
            let _ = Cache.unlock("job:abort", "owner-2");

            // 3. Scheduler.taskWithoutOverlapping releases lock on Abort
            let sched = Scheduler.empty()
                |> Scheduler.taskWithoutOverlapping("nightly", Schedule.everySeconds(5i64), 60000i64, () ->
                    Abort.abortWithTrace("scheduled task boom")
                );
            let _ = run {
                Scheduler.tick(sched)
            } with ScheduleStore.runPure
              with TestEffects.runCollectingLogger;
            assertTrue(Cache.tryLock("_weft_sched_lock:nightly", "other-node", 60000i64))
        } with Cache.runPure
          with TestEffects.runFixedClock(5000i64)
    }

    // =========================================================================
    // 4. RequestStream.copyToLocalFile Temp-File Cleanup on HttpError Abort
    // =========================================================================

    @Test
    def testRequestStreamCopyToLocalFileCleansUpTempFilesOnAbort(): Unit \ {Assert, IO} = {
        let dirPath = Files.createTempDirectory("weft-stream-cleanup-");
        let rootDir = dirPath.toAbsolutePath().toString();

        // Case A: Stream exceeds maxBytes enforced by runFromInputStream -> aborts with HttpError 413
        let payload = Vector.repeat(256, 65i8);
        let bais: InputStream = region rc {
            checked_cast(new ByteArrayInputStream(Vector.toArray(rc, payload)))
        };
        let res413 = run {
            Ok(RequestStream.copyToLocalFile(rootDir, "uploads/big.bin", 10000i64))
        } with RequestStream.runFromInputStream(bais, 64i64)
          with StorageError.runToHttpError
          with handler HttpError {
              def raise(st, msg, _k) = Err((st, msg))
          };
        match res413 {
            case Err((st, _)) => assertEq(expected = Status.payloadTooLarge(), st)
            case Ok(_)        => Assert.fail("Expected 413 Payload Too Large")
        };

        // Case B: Underlying InputStream throws IOException after 1 chunk -> aborts with HttpError 400
        let reads = new AtomicInteger(0);
        let failingStream = new InputStream {
            def read(_this: InputStream): Int32 = 65
            def read(_this: InputStream, buf: Array[Int8, Global], off: Int32, _len: Int32): Int32 \ IO = {
                if (reads.incrementAndGet() == 1) {
                    unsafe Write[Global] as IO { Array.put(65i8, off, buf) };
                    1
                } else {
                    throw new IOException("client reset mid-upload")
                }
            }
        };
        let res400 = run {
            Ok(RequestStream.copyToLocalFile(rootDir, "uploads/broken.bin", 10000i64))
        } with RequestStream.runFromInputStream(failingStream, 10000i64)
          with StorageError.runToHttpError
          with handler HttpError {
              def raise(st, msg, _k) = Err((st, msg))
          };
        match res400 {
            case Err((st, _)) => assertEq(expected = Status.badRequest(), st)
            case Ok(_)        => Assert.fail("Expected 400 Bad Request on stream IO failure")
        };

        // Verify ZERO leaked .weft-upload-*.tmp files or final files remain inside uploads/
        let uploadsDir = new JFile(rootDir, "uploads");
        let files = uploadsDir.listFiles();
        let fileCount = if (Objects.isNull(files)) 0 else Array.length(files);
        assertEq(expected = 0, fileCount);

        let _ = uploadsDir.delete();
        let _ = (new JFile(rootDir)).delete();
        ()
    }

    // =========================================================================
    // 5. WebSocket Abrupt Disconnect onClose & PubSub Empty Topic GC
    // =========================================================================

    @Test
    def testWebSocketAbruptDisconnectFiresOnCloseOnceAndPubSubTopicGc(): Unit \ {Assert, IO} = {
        // PubSub empty-topic GC
        let broker = PubSub.makeInMemory();
        let s1 = PubSub.subscribe(broker, "chat:ephemeral", _ -> checked_ecast(()));
        let s2 = PubSub.subscribe(broker, "chat:ephemeral", _ -> checked_ecast(()));
        assertEq(expected = 1, PubSub.topicCount(broker));
        PubSub.unsubscribe(broker, "chat:ephemeral", s1);
        assertEq(expected = 1, PubSub.topicCount(broker));
        PubSub.unsubscribe(broker, "chat:ephemeral", s2);
        assertEq(expected = 0, PubSub.topicCount(broker));

        // Live Undertow WebSocket abrupt TCP abort -> onClose fires exactly once
        let openedLatch = new CountDownLatch(1);
        let closedLatch = new CountDownLatch(1);
        let closeCount = new AtomicInteger(0);

        let wsRouter = WebSocket.empty()
            |> WebSocket.route(
                "/ws/drop",
                WebSocket.onMessage((_, _) -> checked_ecast(()))
                    |> WebSocket.withOnOpen(_ -> openedLatch.countDown())
                    |> WebSocket.withOnClose((_, _, _) -> {
                        let _ = closeCount.incrementAndGet();
                        closedLatch.countDown()
                    })
            );

        let httpApp: App[IO] = _ -> checked_ecast(Response.text("ok"));
        match Server.startWithWebSockets(ServerConfig.local(0), wsRouter, httpApp) {
            case Err(e) => Assert.fail("Failed to start WS server: ${e}")
            case Ok(handle) =>
                let port = ServerHandle.port(handle);
                let outcome = try {
                    let client = JHttpClient.newHttpClient();
                    let listener = new JWsListener {
                        def onText(_this: JWsListener, ws: JWebSocket, _data: CharSequence, _last: Bool): CompletionStage[JObject] \ IO = {
                            let _ = ws.request(1i64);
                            let done: CompletableFuture[JObject] = CompletableFuture.completedFuture(unchecked_cast(null as JObject));
                            checked_cast(done)
                        }
                    };
                    let wsBuilder = client.newWebSocketBuilder();
                    let wsFuture = wsBuilder.buildAsync(URI.create("ws://127.0.0.1:${port}/ws/drop"), listener);
                    let ws: JWebSocket = wsFuture.get(5i64, TimeUnit.SECONDS);
                    assertTrue(openedLatch.await(5i64, TimeUnit.SECONDS));

                    // Abruptly sever the TCP connection without sending a WebSocket Close frame!
                    ws.abort();
                    assertTrue(closedLatch.await(5i64, TimeUnit.SECONDS));
                    Thread.sleep(50i64);
                    assertEq(expected = 1, closeCount.get());
                    Ok(())
                } catch {
                    case ex: Exception => Err(ex.getMessage())
                };
                ServerHandle.stop(0, handle);
                match outcome {
                    case Ok(())   => ()
                    case Err(msg) => Assert.fail("Abrupt WS close test failed: ${msg}")
                }
        }
    }

    // =========================================================================
    // 6. JobWorker & Scheduler Isolate JVM Exceptions (No Stuck Running Jobs)
    // =========================================================================

    @Test
    def testJobWorkerAndSchedulerIsolateJvmExceptions(): Unit \ {Assert, IO} = {
        region rc {
            let nowRef = Ref.fresh(rc, 1000i64);
            let reg = JobRegistry.empty()
                |> JobRegistry.register("crash.job", _job -> {
                    throw new RuntimeException("unexpected NPE")
                });
            let cfg = WorkerConfig.default()
                |> WorkerConfig.withRetryBackoffMs(500i64);

            let ((jobAfter1, jobAfter2), jobLogs) = run {
                let job = JobQueue.enqueue(
                    JobSpec.make("crash.job", Json.obj(Nil)) |> JobSpec.withMaxAttempts(2)
                );
                let jobId = Job.id(job);
                // Attempt 1 throws RuntimeException -> cleanly marked Pending for retry (NOT stuck Running!)
                assertTrue(JobWorker.runNext(cfg, reg));
                let j1 = JobStore.findJob(jobId);

                // Advance past backoff and run attempt 2 -> cleanly marked Dead
                Ref.put(2000i64, nowRef);
                assertTrue(JobWorker.runNext(cfg, reg));
                let j2 = JobStore.findJob(jobId);
                (j1, j2)
            } with TestEffects.runCollectingLogger
              with JobQueue.runWithStore
              with JobStore.runPure
              with handler Clock {
                  def currentTime(_, k) = k(Ref.get(nowRef))
              };

            match jobAfter1 {
                case Some(j) =>
                    assertEq(expected = JobStatus.Pending, Job.status(j));
                    assertEq(expected = 1, Job.attempts(j));
                    assertTrue(String.contains({substr = "Unhandled RuntimeException: unexpected NPE"}, Option.getWithDefault("", Job.lastError(j))))
                case None => Assert.fail("Expected job after attempt 1")
            };
            match jobAfter2 {
                case Some(j) =>
                    assertEq(expected = JobStatus.Dead, Job.status(j));
                    assertEq(expected = 2, Job.attempts(j))
                case None => Assert.fail("Expected job after attempt 2")
            };
            assertTrue(List.length(jobLogs) >= 2);

            // Scheduler: JVM exception in task 1 does NOT prevent task 2 from executing
            let task2Count = Ref.fresh(rc, 0);
            let sched = Scheduler.empty()
                |> Scheduler.task("throws-jvm", Schedule.everySeconds(5i64), () -> {
                    throw new RuntimeException("scheduler boom")
                })
                |> Scheduler.task("still-runs", Schedule.everySeconds(5i64), () ->
                    Ref.transform(n -> n + 1, task2Count)
                );
            let (ran, schedLogs) = run {
                Scheduler.tick(sched)
            } with TestEffects.runCollectingLogger
              with ScheduleStore.runPure
              with TestEffects.runFixedClock(5000i64);

            assertEq(expected = "throws-jvm" :: "still-runs" :: Nil, ran);
            assertEq(expected = 1, Ref.get(task2Count));
            assertTrue(List.exists(match (_, m) -> String.contains({substr = "RuntimeException: scheduler boom"}, m), schedLogs))
        }
    }

    // =========================================================================
    // 7. Metrics In-Flight Gauge & Tracing Span Safety on Exceptions & Aborts
    // =========================================================================

    @Test
    def testMetricsAndTracingCleanupOnExceptionsAndAborts(): Unit \ {Assert, IO} = {
        // 1. Middleware.metrics decrements in_flight gauge and records 500 on unhandled RuntimeException
        let crashingApp: App[IO] = _ -> {
            throw new RuntimeException("metrics crash")
        };
        let meteredApp = crashingApp |> Middleware.metrics;
        let promOut = run {
            let threw = try {
                let _ = meteredApp(Request.get("/explode"));
                false
            } catch {
                case _: RuntimeException => true
            };
            assertTrue(threw);
            Metrics.renderPrometheus()
        } with Metrics.runPure
          with TestEffects.runSteppingClock(1000i64, 15i64);

        assertTrue(String.contains({substr = "weft_http_requests_in_flight 0.0"}, promOut));
        assertTrue(String.contains({substr = "weft_http_requests_total{method=\"GET\",status=\"500\",status_class=\"5xx\"} 1.0"}, promOut));

        // 2. Middleware.tracing + Tracing.inSpan* record error spans on exceptions and aborts
        let tracedCrashApp = crashingApp |> Middleware.tracing;
        let (_, spans) = run {
            let threw1 = try {
                let _ = tracedCrashApp(Request.get("/trace-boom"));
                false
            } catch {
                case _: RuntimeException => true
            };
            assertTrue(threw1);

            let threw2 = try {
                let _: Unit = Tracing.inSpan("child.runtime", "internal", Nil, () -> {
                    throw new RuntimeException("child boom")
                });
                false
            } catch {
                case _: RuntimeException => true
            };
            assertTrue(threw2);

            let resErr: Result[String, Int32] = Tracing.inSpanResult("child.result", "client", Nil, () -> Err("upstream 503"));
            assertTrue(Result.isErr(resErr));

            let abortErr = Abort.runWithResult(() ->
                Tracing.inSpanAbort("child.abort", "internal", Nil, () ->
                    Abort.abortWithTrace("child aborted")
                )
            );
            assertTrue(Result.isErr(abortErr));

            let httpErr = run {
                Ok(Tracing.inSpanHttp("child.http", "internal", Nil, () ->
                    HttpError.badRequest("bad input")
                ))
            } with handler HttpError {
                def raise(st, msg, _k) = Err((st, msg))
            };
            assertTrue(Result.isErr(httpErr));

            let dbErr = DbError.runToResult(() ->
                Tracing.inSpanDb("child.db", "client", Nil, () ->
                    DbError.raise(DbErrorKind.QueryFailed, "syntax error")
                )
            );
            assertTrue(Result.isErr(dbErr))
        } with Tracing.runRecording
          with TestEffects.runSteppingClock(2000i64, 10i64)
          with Random.runDeterministic(99i64);

        assertEq(expected = 6, List.length(spans));
        List.forEach(s -> {
            assertFalse(Span.statusOk(s));
            assertTrue(Option.nonEmpty(Span.errorMessage(s)))
        }, spans)
    }

}
