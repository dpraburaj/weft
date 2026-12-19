mod TestP1ProductionOps {
    use Assert.assertEq
    use Assert.assertFalse
    use Assert.assertTrue
    use Logger.Severity
    use Time.Clock
    use Weft.App
    use Weft.Body
    use Weft.Db.ConnectionPool
    use Weft.Db.Sqlite
    use Weft.Health
    use Weft.HttpClient
    use Weft.HttpError
    use Weft.Json
    use Weft.Metrics
    use Weft.Middleware
    use Weft.Random
    use Weft.Req
    use Weft.Request
    use Weft.RequestStream
    use Weft.Response
    use Weft.Router
    use Weft.Server
    use Weft.ServerConfig
    use Weft.ServerHandle
    use Weft.StaticFiles
    use Weft.Status
    use Weft.Storage
    use Weft.StorageError
    use Weft.StreamWriter
    use Weft.TestClient
    use Weft.TestEffects
    use Weft.Tracing

    import java.io.ByteArrayInputStream
    import java.io.ByteArrayOutputStream
    import java.io.{File => JFile}
    import java.lang.Exception
    import java.lang.Runnable
    import java.lang.System
    import java.lang.Thread
    import java.net.URI
    import java.net.http.{HttpClient => JHttpClient}
    import java.net.http.{HttpRequest => JHttpRequest}
    import java.net.http.{HttpRequest$BodyPublishers => JBodyPublishers}
    import java.net.http.{HttpResponse$BodyHandlers => JBodyHandlers}
    import java.util.concurrent.CountDownLatch
    import java.util.concurrent.TimeUnit

    // =========================================================================
    // 1. Structured JSON Logging + X-Request-Id + W3C TraceContext Correlation
    // =========================================================================

    @Test
    def testStructuredJsonRequestLoggingAndCorrelation(): Unit \ Assert = {
        let app = Router.empty()
            |> Router.get("/items", () -> "ok")
            |> Router.get("/boom", () -> {
                let _: String = HttpError.raise(Status.internalServerError(), "db down");
                "never"
            })
            |> Router.toApp
            |> Middleware.errorJson
            |> Middleware.requestLoggerJsonWith((req, _res) ->
                ("agent", Json.str(Option.getWithDefault("none", Request.header("User-Agent", req)))) :: Nil
            )
            |> Tracing.middleware
            |> Middleware.requestId;

        let inboundTp = "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01";
        let (((resOk, resErr), spans), logs) = run {
            let r1 = app(
                Request.get("/items")
                    |> Request.withRemoteAddr("198.51.100.7")
                    |> Request.withHeader("X-Request-Id", "req-corr-42")
                    |> Request.withHeader("User-Agent", "weft-test/1.0")
                    |> Request.withHeader("traceparent", inboundTp)
            );
            let r2 = app(
                Request.get("/boom")
                    |> Request.withRemoteAddr("198.51.100.7")
            );
            (r1, r2)
        } with Tracing.runRecording
          with TestEffects.runCollectingLogger
          with TestEffects.runSteppingClock(1000i64, 5i64)
          with Random.runDeterministic(123i64);

        assertEq(expected = Status.ok(), Response.status(resOk));
        assertEq(expected = Status.internalServerError(), Response.status(resErr));
        assertEq(expected = 2, List.length(logs));
        assertEq(expected = 2, List.length(spans));

        // Verify first JSON log entry correlates request_id, remote_addr, trace_id, span_id, and custom field
        match logs {
            case (sev1, raw1) :: (sev2, raw2) :: Nil =>
                assertEq(expected = Severity.Info, sev1);
                assertEq(expected = Severity.Fatal, sev2);
                match Json.parse(raw1) {
                    case Err(e) => Assert.fail("Expected valid JSON log line: ${e}")
                    case Ok(j) =>
                        assertEq(expected = Some("http.request"), Option.flatMap(Json.asString, Json.getField("event", j)));
                        assertEq(expected = Some("info"), Option.flatMap(Json.asString, Json.getField("level", j)));
                        assertEq(expected = Some("GET"), Option.flatMap(Json.asString, Json.getField("method", j)));
                        assertEq(expected = Some("/items"), Option.flatMap(Json.asString, Json.getField("path", j)));
                        assertEq(expected = Some(200), Option.flatMap(Json.asInt, Json.getField("status", j)));
                        assertEq(expected = Some("req-corr-42"), Option.flatMap(Json.asString, Json.getField("request_id", j)));
                        assertEq(expected = Some("198.51.100.7"), Option.flatMap(Json.asString, Json.getField("remote_addr", j)));
                        assertEq(expected = Some("4bf92f3577b34da6a3ce929d0e0e4736"), Option.flatMap(Json.asString, Json.getField("trace_id", j)));
                        assertEq(expected = Some("weft-test/1.0"), Option.flatMap(Json.asString, Json.getField("agent", j)));
                        assertTrue(Option.nonEmpty(Json.getField("span_id", j)))
                };
                match Json.parse(raw2) {
                    case Err(e) => Assert.fail("Expected valid JSON log line 2: ${e}")
                    case Ok(j) =>
                        assertEq(expected = Some("error"), Option.flatMap(Json.asString, Json.getField("level", j)));
                        assertEq(expected = Some(500), Option.flatMap(Json.asInt, Json.getField("status", j)))
                }
            case _ => Assert.fail("Expected 2 log entries")
        }
    }

    // =========================================================================
    // 2. Prometheus Metrics Effect, Middleware, /metrics Endpoint & Lock-Free Concurrency
    // =========================================================================

    @Test
    def testPrometheusMetricsPureMiddlewareAndPoolStats(): Unit \ Assert = {
        let app = Router.empty()
            |> Router.get("/ok", () -> "hi")
            |> Router.get("/missing", () -> {
                let _: String = HttpError.notFound("nope");
                "never"
            })
            |> Router.merge(Metrics.routes("/metrics"))
            |> Router.toApp
            |> Middleware.errorJson
            |> Metrics.middleware;

        run {
            let _ = TestClient.get("/ok", app);
            let _ = TestClient.get("/ok", app);
            let _ = TestClient.get("/missing", app);

            // Record DB pool stats gauge
            Metrics.recordPoolStats("primary", ConnectionPool.makeStats(16, 3, 5, 10i64, false));

            // Scrape Prometheus /metrics endpoint
            let scrape = TestClient.get("/metrics", app);
            assertEq(expected = Status.ok(), Response.status(scrape));
            assertEq(expected = Some("text/plain; version=0.0.4; charset=utf-8"), Response.header("Content-Type", scrape));
            let body = Response.body(scrape);
            assertTrue(String.contains({substr = "# TYPE weft_http_requests_total counter"}, body));
            assertTrue(String.contains({substr = "weft_http_requests_total{method=\"GET\",status=\"200\",status_class=\"2xx\"} 2.0"}, body));
            assertTrue(String.contains({substr = "weft_http_requests_total{method=\"GET\",status=\"404\",status_class=\"4xx\"} 1.0"}, body));
            assertTrue(String.contains({substr = "# TYPE weft_http_request_duration_seconds histogram"}, body));
            assertTrue(String.contains({substr = "weft_http_request_duration_seconds_bucket{method=\"GET\",status_class=\"2xx\",le=\"+Inf\"} 2"}, body));
            assertTrue(String.contains({substr = "weft_http_request_duration_seconds_count{method=\"GET\",status_class=\"2xx\"} 2"}, body));
            assertTrue(String.contains({substr = "weft_db_pool_active{pool=\"primary\"} 3.0"}, body));
            assertTrue(String.contains({substr = "weft_db_pool_max{pool=\"primary\"} 16.0"}, body))
        } with Metrics.runPure
          with TestEffects.runSteppingClock(1000i64, 15i64)
    }

    @Test
    def testLockFreeConcurrentInMemoryMetrics(): Unit \ {Assert, IO} = {
        let store = Metrics.makeInMemory();
        let workers = 8;
        let perWorker = 50;
        let latch = new CountDownLatch(workers);

        List.forEach(_ -> {
            let _ = Thread.ofVirtual().start(new Runnable {
                def $run(_r: Runnable): Unit \ IO = {
                    Metrics.runInMemory(store, () ->
                        List.forEach(_ -> {
                            Metrics.inc("jobs_processed_total", ("queue", "default") :: Nil);
                            Metrics.incGauge("workers_balance", Nil);
                            Metrics.decGauge("workers_balance", Nil);
                            Metrics.observeWithBuckets("job_ms", Nil, 0.02, 0.01 :: 0.05 :: Nil)
                        }, List.range(0, perWorker))
                    );
                    latch.countDown()
                }
            });
            ()
        }, List.range(0, workers));

        assertTrue(latch.await(10i64, TimeUnit.SECONDS));
        let rendered = Metrics.runInMemory(store, () -> Metrics.renderPrometheus());
        assertTrue(String.contains({substr = "jobs_processed_total{queue=\"default\"} 400.0"}, rendered));
        assertTrue(String.contains({substr = "workers_balance 0.0"}, rendered));
        assertTrue(String.contains({substr = "job_ms_bucket{le=\"0.01\"} 0"}, rendered));
        assertTrue(String.contains({substr = "job_ms_bucket{le=\"0.05\"} 400"}, rendered));
        assertTrue(String.contains({substr = "job_ms_count 400"}, rendered))
    }

    // =========================================================================
    // 3. W3C Trace Context Parsing, Propagation & Nested Spans
    // =========================================================================

    @Test
    def testW3cTraceContextAndNestedDistributedSpans(): Unit \ Assert = {
        // Valid & invalid W3C traceparent parsing
        let validTp = "00-0af7651916cd43dd8448eb211c80319c-b7ad6b7169203331-01";
        match Tracing.parseTraceparent(validTp) {
            case None => Assert.fail("Expected valid traceparent")
            case Some(ctx) =>
                assertEq(expected = "0af7651916cd43dd8448eb211c80319c", Tracing.traceId(ctx));
                assertEq(expected = "b7ad6b7169203331", Tracing.spanId(ctx));
                assertTrue(Tracing.isSampled(ctx));
                assertEq(expected = validTp, Tracing.toTraceparent(ctx))
        };
        assertEq(expected = None, Tracing.parseTraceparent("ff-0af7651916cd43dd8448eb211c80319c-b7ad6b7169203331-01"));
        assertEq(expected = None, Tracing.parseTraceparent("00-00000000000000000000000000000000-b7ad6b7169203331-01"));
        assertEq(expected = None, Tracing.parseTraceparent("00-0af7651916cd43dd8448eb211c80319c-0000000000000000-01"));
        assertEq(expected = None, Tracing.parseTraceparent("garbage"));

        // Nested child span inside Tracing.middleware shares traceId and links parentSpanId
        let app = Router.empty()
            |> Router.get("/checkout", () -> {
                let outboundTp = Tracing.inSpan("stripe.charge", "client", ("provider", "stripe") :: Nil, () -> {
                    let outboundReq = HttpClient.getReq("https://api.stripe.com/v1/charges")
                        |> Tracing.injectClientRequest;
                    Option.getWithDefault("", Weft.Headers.get("traceparent", HttpClient.reqHeaders(outboundReq)))
                });
                outboundTp
            })
            |> Router.toApp
            |> Middleware.errorJson
            |> Tracing.middleware;

        let (res, spans) = run {
            app(Request.get("/checkout") |> Request.withHeader("traceparent", validTp))
        } with Tracing.runRecording
          with TestEffects.runSteppingClock(5000i64, 10i64)
          with Random.runDeterministic(99i64);

        assertEq(expected = Status.ok(), Response.status(res));
        let respTp = Option.getWithDefault("", Response.header("traceparent", res));
        assertTrue(String.startsWith({prefix = "00-0af7651916cd43dd8448eb211c80319c-"}, respTp));
        assertTrue(String.startsWith({prefix = "00-0af7651916cd43dd8448eb211c80319c-"}, Response.body(res)));

        // Child span recorded first, then server span
        match spans {
            case child :: server :: Nil =>
                assertEq(expected = "stripe.charge", Tracing.spanName(child));
                assertEq(expected = "client", Tracing.spanKind(child));
                assertEq(expected = "0af7651916cd43dd8448eb211c80319c", Tracing.spanTraceId(child));
                assertEq(expected = Some(Tracing.spanSpanId(server)), Tracing.spanParentSpanId(child));

                assertEq(expected = "HTTP GET /checkout", Tracing.spanName(server));
                assertEq(expected = "server", Tracing.spanKind(server));
                assertEq(expected = "0af7651916cd43dd8448eb211c80319c", Tracing.spanTraceId(server));
                assertEq(expected = Some("b7ad6b7169203331"), Tracing.spanParentSpanId(server));
                assertTrue(Tracing.spanStatusOk(server));
                assertTrue(Result.isOk(Json.parse(Json.encode(Tracing.spanToJson(server)))))
            case _ =>
                Assert.fail("Expected 2 recorded spans (child + server)")
        }
    }

    // =========================================================================
    // 4. Composable Health, Liveness & Readiness Probes (with Shutdown Drain)
    // =========================================================================

    @Test
    def testHealthLivenessReadinessAndShutdownDrain(): Unit \ {Assert, IO} = {
        match Sqlite.open(Sqlite.inMemoryConfig()) {
            case Err(e) => Assert.fail("Failed to open SQLite: ${e}")
            case Ok(db) =>
                let drainState = Health.makeDrainState();
                let healthyChecks = Health.empty()
                    |> Health.checkSqlite("sqlite", db)
                    |> Health.check("cache", () -> Ok(()));
                let degradedChecks = Health.empty()
                    |> Health.check("db", () -> Ok(()))
                    |> Health.check("redis", () -> Err("connection refused"))
                    |> Health.check("panic_probe", () -> Abort.abort(RichString.fromString("probe boom")));

                let app = Router.empty()
                    |> Router.merge(Health.livenessRoute("/healthz"))
                    |> Router.merge(Health.readinessRouteWithDrain("/readyz", drainState, healthyChecks))
                    |> Router.merge(Health.readinessRoute("/readyz-bad", degradedChecks))
                    |> Router.toApp
                    |> Middleware.errorJson;

                run {
                    // 1. Liveness -> 200 OK
                    let live = TestClient.get("/healthz", app);
                    assertEq(expected = Status.ok(), Response.status(live));
                    assertTrue(String.contains({substr = "\"status\":\"ok\""}, Response.body(live)));

                    // 2. Healthy readiness -> 200 OK with checks
                    let ready = TestClient.get("/readyz", app);
                    assertEq(expected = Status.ok(), Response.status(ready));
                    assertTrue(String.contains({substr = "\"status\":\"ok\""}, Response.body(ready)));
                    assertTrue(String.contains({substr = "\"sqlite\""}, Response.body(ready)));

                    // 3. Degraded readiness (Err + Abort isolated) -> 503 Service Unavailable
                    let bad = TestClient.get("/readyz-bad", app);
                    assertEq(expected = Status.serviceUnavailable(), Response.status(bad));
                    assertTrue(String.contains({substr = "\"status\":\"degraded\""}, Response.body(bad)));
                    assertTrue(String.contains({substr = "connection refused"}, Response.body(bad)));
                    assertTrue(String.contains({substr = "probe boom"}, Response.body(bad)));

                    // 4. Graceful shutdown drain -> /readyz flips immediately to 503 draining
                    Health.markDraining(drainState);
                    assertTrue(Health.isDraining(drainState));
                    let draining = TestClient.get("/readyz", app);
                    assertEq(expected = Status.serviceUnavailable(), Response.status(draining));
                    assertTrue(String.contains({substr = "\"status\":\"draining\""}, Response.body(draining)))
                } with TestEffects.runSteppingClock(1000i64, 2i64);

                Sqlite.close(db)
        }
    }

    // =========================================================================
    // 5. Streaming I/O: RequestStream, Storage Streams, FileChannel StaticFiles & Live Server
    // =========================================================================

    @Test
    def testPureRequestStreamAndLocalStorageStreaming(): Unit \ {Assert, IO} = {
        // Pure chunked RequestStream consumption and maxBytes enforcement
        let payload = Body.utf8Bytes("hello-streaming-world");
        let (collected, chunksSeen) = region rc {
            let count = Ref.fresh(rc, 0);
            let total = run {
                RequestStream.runFromBytes(payload, () ->
                    RequestStream.forEachChunk(5, _chunk -> Ref.transform(n -> n + 1, count))
                )
            } with handler HttpError {
                def raise(_, msg, _k) = { Assert.fail("Unexpected HttpError: ${msg}"); 0i64 }
            };
            (total, Ref.get(count))
        };
        assertEq(expected = 21i64, collected);
        assertEq(expected = 5, chunksSeen);

        let tooBigRes = HttpError.runAsJson(() ->
            RequestStream.runFromBytes(payload, () -> {
                let _ = RequestStream.collectBytes(10);
                Response.ok("never")
            })
        );
        assertEq(expected = Status.payloadTooLarge(), Response.status(tooBigRes));

        // Local Storage streaming write + FileChannel streamLocalFile read
        let tmpDir = new JFile(System.getProperty("java.io.tmpdir"), "weft-stream-storage-${System.nanoTime()}");
        let rootDir = tmpDir.getAbsolutePath();
        let sample = Body.utf8Bytes(String.repeat(2000, "0123456789ABCDEF")); // 32 KiB
        let ioOk: Bool = region rc {
            let inStream = new ByteArrayInputStream(Vector.toArray(rc, sample));
            let res = StorageError.runToResult(() -> {
                let written = Storage.writeLocalStream(rootDir, "nested/data.bin", checked_cast(inStream), 1024i64 * 1024i64);
                assertEq(expected = 32000i64, written);
                let baos = new ByteArrayOutputStream();
                let writer = StreamWriter.make(
                    bs -> region rc2 { baos.write(Vector.toArray(rc2, bs)) },
                    () -> checked_ecast(())
                );
                let streamed = Storage.streamLocalFile(rootDir, "nested/data.bin", writer);
                assertEq(expected = 32000i64, streamed);
                assertEq(expected = sample, unsafe Read[Global] as IO { Array.toVector(baos.toByteArray()) })
            });
            Result.isOk(res)
        };
        assertTrue(ioOk);

        // Cleanup
        let _ = (new JFile(tmpDir, "nested/data.bin")).delete();
        let _ = (new JFile(tmpDir, "nested")).delete();
        let _ = tmpDir.delete();
        ()
    }

    @Test
    def testLiveStreamingUploadAndFileChannelStaticRangeServing(): Unit \ {Assert, IO} = {
        let tmpDir = new JFile(System.getProperty("java.io.tmpdir"), "weft-live-stream-${System.nanoTime()}");
        let _ = tmpDir.mkdirs();
        let rootDir = tmpDir.getAbsolutePath();

        // Build a 128 KiB deterministic payload
        let unitBlock = "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789abcdefghijklmnopqrstuvwxyz-_"; // 64 bytes
        let bigPayloadStr = String.repeat(2048, unitBlock); // 131,072 bytes (128 KiB)
        let bigPayloadVec = Body.utf8Bytes(bigPayloadStr);

        let router = Router.empty()
            |> Router.post("/uploads/:name", () -> {
                let name = Req.requireParam("name");
                let written = RequestStream.copyToLocalFile(rootDir, name, 256i64 * 1024i64);
                Json.obj(("written", Json.int64(written)) :: Nil)
            })
            |> Router.merge(StaticFiles.routesFromDir("/files", rootDir, StaticFiles.defaultConfig()));

        let routed: App[{HttpError, RequestStream, StorageError, IO}] = Router.toApp(router);
        let withStorageErr: App[{HttpError, RequestStream, IO}] = Middleware.storageErrorToHttp(routed);
        let app: App[{RequestStream, IO}] = Middleware.errorJson(withStorageErr);

        let srvCfg = ServerConfig.local(0)
            |> ServerConfig.withMaxBodyBytes(196608) // 192 KiB cap
            |> ServerConfig.withLogServerErrors(false);

        match Server.startStreaming(srvCfg, "/uploads" :: Nil, app) {
            case Err(msg) =>
                let _ = tmpDir.delete();
                Assert.fail("Failed to start streaming server: ${msg}")
            case Ok(handle) =>
                let baseUrl = ServerHandle.url(handle);
                let outcome = try {
                    let client = JHttpClient.newHttpClient();

                    // 1. Stream 128 KiB upload directly to disk via RequestStream.copyToLocalFile
                    let (upCode, upBody): (Int32, String) = region rc {
                        let upPub = JBodyPublishers.ofByteArray(Vector.toArray(rc, bigPayloadVec));
                        let upReq = JHttpRequest.newBuilder(URI.create("${baseUrl}/uploads/big.bin")).method("POST", upPub).build();
                        let upResp = client.send(upReq, JBodyHandlers.ofString());
                        let b: String = upResp.body();
                        (upResp.statusCode(), b)
                    };
                    assertEq(expected = 200, upCode);
                    assertTrue(String.contains({substr = "\"written\":131072"}, upBody));

                    // 2. Serve full file back via FileChannel streaming StaticFiles.routesFromDir
                    let getReq = JHttpRequest.newBuilder(URI.create("${baseUrl}/files/big.bin")).method("GET", JBodyPublishers.noBody()).build();
                    let getResp = client.send(getReq, JBodyHandlers.ofString());
                    let getBody: String = getResp.body();
                    assertEq(expected = 200, getResp.statusCode());
                    assertEq(expected = bigPayloadStr, getBody);
                    let etagOpt = getResp.headers().firstValue("etag");
                    assertTrue(etagOpt.isPresent());
                    let etagVal: String = etagOpt.get();

                    // 3. HTTP Range 206 Partial Content via FileChannel seek (bytes 1000..1999)
                    let rangeReq = JHttpRequest.newBuilder(URI.create("${baseUrl}/files/big.bin")).header("Range", "bytes=1000-1999").method("GET", JBodyPublishers.noBody()).build();
                    let rangeResp = client.send(rangeReq, JBodyHandlers.ofString());
                    let rangeBody: String = rangeResp.body();
                    assertEq(expected = 206, rangeResp.statusCode());
                    assertEq(expected = 1000, String.length(rangeBody));
                    assertEq(expected = String.slice({start = 1000}, {end = 2000}, bigPayloadStr), rangeBody);

                    // 4. Conditional GET with metadata ETag -> 304 Not Modified (zero file bytes read)
                    let condReq = JHttpRequest.newBuilder(URI.create("${baseUrl}/files/big.bin")).header("If-None-Match", etagVal).method("GET", JBodyPublishers.noBody()).build();
                    let condResp = client.send(condReq, JBodyHandlers.ofString());
                    assertEq(expected = 304, condResp.statusCode());

                    // 5. Oversized streaming upload (> 192 KiB) rejected with 413
                    let bigCode: Int32 = region rc {
                        let tooBigPub = JBodyPublishers.ofByteArray(Vector.toArray(rc, Body.utf8Bytes(String.repeat(4096, unitBlock))));
                        let bigReq = JHttpRequest.newBuilder(URI.create("${baseUrl}/uploads/huge.bin")).method("POST", tooBigPub).build();
                        let bigResp = client.send(bigReq, JBodyHandlers.ofString());
                        bigResp.statusCode()
                    };
                    assertEq(expected = 413, bigCode);
                    Ok(())
                } catch {
                    case ex: Exception => Err(ex.getMessage())
                };
                ServerHandle.stop(0, handle);
                let _ = (new JFile(tmpDir, "big.bin")).delete();
                let _ = (new JFile(tmpDir, "huge.bin")).delete();
                let _ = tmpDir.delete();
                match outcome {
                    case Ok(())   => ()
                    case Err(msg) => Assert.fail("Live streaming I/O test failed: ${msg}")
                }
        }
    }

}
