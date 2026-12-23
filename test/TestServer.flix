mod TestServer {
    use Assert.assertEq
    use Assert.assertTrue
    use Time.Clock
    use Weft.App
    use Weft.Auth
    use Weft.Auth.Principal
    use Weft.Body
    use Weft.HttpError
    use Weft.IntoResponse.WithStatus
    use Util.Json.FromJson
    use Util.Json.Json.{JBool, JObject, JString}
    use Weft.Middleware
    use Weft.Multipart
    use Weft.Req
    use Weft.Res
    use Weft.Response
    use Weft.Router
    use Weft.Server
    use Weft.ServerConfig
    use Weft.ServerHandle
    use Weft.Status
    use Weft.TestEffects

    import java.lang.Exception
    import java.lang.Runnable
    import java.lang.Runtime
    import java.lang.System
    import java.lang.Thread
    import java.net.URI
    import java.net.http.HttpClient
    import java.net.http.HttpClient$Version
    import java.net.http.HttpRequest
    import java.net.http.HttpRequest$BodyPublishers
    import java.net.http.HttpResponse$BodyHandlers
    import java.util.concurrent.CountDownLatch
    import java.util.concurrent.atomic.AtomicInteger

    def verifyToken(token: String): Option[Principal] = match token {
        case "secret-token" => Some(Auth.makePrincipal("u-1", "alice", "writer" :: Nil))
        case _              => None
    }

    @Test
    def testLiveLoopbackHttpServer(): Unit \ {Assert, IO} = {
        let protectedRoutes = Router.empty()
            |> Router.post("/echo/:tag", () -> {
                let tag = Req.requireParam("tag");
                let body = Req.jsonBody();
                let msg = HttpError.fromResult(Status.badRequest(), FromJson.decodeAtKey("message", body)) |> String.trim;
                HttpError.ensure(not String.isEmpty(msg), Status.badRequest(), "Field 'message' must not be empty");
                Res.addHeader("X-Echo-User", Auth.userName());
                WithStatus.WithStatus(
                    Status.created(),
                    JObject(Map#{
                        "tag"     => JString(tag),
                        "message" => JString(msg),
                        "user"    => JString(Auth.userName())
                    })
                )
            })
            |> Router.withMiddleware(Auth.bearer(verifyToken));

        let app = Router.empty()
            |> Router.get("/health", () -> JObject(Map#{
                "service" => JString("Weft"),
                "ok"      => JBool(true),
                "peer"    => JString(Option.getWithDefault("", Req.remoteAddr()))
            }))
            |> Router.scope("/api", protectedRoutes)
            |> Router.toApp
            |> Middleware.errorJson
            |> Middleware.timingHeader
            |> Middleware.requestLogger;

        let ioApp: App[IO] = req ->
            run {
                app(req)
            } with TestEffects.runSilentLogger
              with Clock.runWithIO;

        match Server.start(ServerConfig.local(0), ioApp) {
            case Err(msg) =>
                Assert.fail("Failed to start live test server: ${msg}")
            case Ok(handle) =>
                let outcome = try {
                    let baseUrl = ServerHandle.url(handle);
                    let client = HttpClient.newHttpClient();
                    let strHandler = HttpResponse$BodyHandlers.ofString();
                    let noBody = HttpRequest$BodyPublishers.noBody();

                    // 1. Live GET /health
                    let getReq = HttpRequest.newBuilder(URI.create("${baseUrl}/health")).method("GET", noBody).build();
                    let getResp = client.send(getReq, strHandler);
                    let getBody: String = getResp.body();
                    assertEq(expected = 200, getResp.statusCode());
                    assertTrue(String.contains({substr = "\"service\":\"Weft\""}, getBody));
                    assertTrue(String.contains({substr = "\"peer\":\"127.0.0.1\""}, getBody));

                    // 2. Live POST /api/echo/v1 without auth -> 401
                    let bodyPub = HttpRequest$BodyPublishers.ofString("{\"message\":\"hello weft\"}");
                    let u0 = HttpRequest.newBuilder(URI.create("${baseUrl}/api/echo/v1"));
                    let u1 = u0.header("Content-Type", "application/json");
                    let unauthReq = u1.method("POST", bodyPub).build();
                    let unauthResp = client.send(unauthReq, strHandler);
                    assertEq(expected = 401, unauthResp.statusCode());

                    // 3. Live POST /api/echo/v1 with Bearer auth -> 201 + custom header + JSON body
                    let bodyPub2 = HttpRequest$BodyPublishers.ofString("{\"message\":\"hello weft\"}");
                    let a0 = HttpRequest.newBuilder(URI.create("${baseUrl}/api/echo/v1"));
                    let a1 = a0.header("Content-Type", "application/json");
                    let a2 = a1.header("Authorization", "Bearer secret-token");
                    let authReq = a2.method("POST", bodyPub2).build();
                    let authResp = client.send(authReq, strHandler);
                    let authBody: String = authResp.body();
                    assertEq(expected = 201, authResp.statusCode());
                    assertTrue(String.contains({substr = "\"tag\":\"v1\""}, authBody));
                    assertTrue(String.contains({substr = "\"message\":\"hello weft\""}, authBody));
                    assertTrue(String.contains({substr = "\"user\":\"alice\""}, authBody));

                    // 4. Live 404 check
                    let missingReq = HttpRequest.newBuilder(URI.create("${baseUrl}/does-not-exist")).method("GET", noBody).build();
                    let missingResp = client.send(missingReq, strHandler);
                    let missingBody: String = missingResp.body();
                    assertEq(expected = 404, missingResp.statusCode());
                    assertTrue(String.contains({substr = "Route not found"}, missingBody));
                    Ok(())
                } catch {
                    case ex: Exception => Err(ex.getMessage())
                };
                ServerHandle.stop(0, handle);
                match outcome {
                    case Ok(())   => ()
                    case Err(msg) => Assert.fail("Live HTTP request failed: ${msg}")
                }
        }
    }

    @Test
    def testLiveBinaryEchoMultipartAndMaxBodyLimit(): Unit \ {Assert, IO} = {
        let app = Router.empty()
            |> Router.post("/binary", () -> Response.bytes("application/octet-stream", Req.bodyBytes()))
            |> Router.post("/upload", () -> {
                let form = Req.multipartForm();
                let f = Multipart.requireFile("img", form);
                Response.bytes(Multipart.fileContentType(f), Multipart.fileData(f))
            })
            |> Router.toApp
            |> Middleware.errorJson;

        let ioApp: App[IO] = req -> checked_ecast(app(req));
        let cfg = ServerConfig.local(0) |> ServerConfig.withMaxBodyBytes(256);

        match Server.start(cfg, ioApp) {
            case Err(msg) =>
                Assert.fail("Failed to start live binary test server: ${msg}")
            case Ok(handle) =>
                let outcome = try {
                    let baseUrl = ServerHandle.url(handle);
                    let client = HttpClient.newHttpClient();
                    let bytesHandler = HttpResponse$BodyHandlers.ofByteArray();
                    let strHandler = HttpResponse$BodyHandlers.ofString();

                    // 1. Raw binary round-trip preserves non-UTF-8 bytes over TCP
                    let rawVec = Vector#{-119i8, 80i8, 78i8, 71i8, 13i8, 10i8, 26i8, 10i8, 0i8, -1i8, -2i8};
                    let (binCode, binBytes): (Int32, Vector[Int8]) = region rc {
                        let rawPub = HttpRequest$BodyPublishers.ofByteArray(Vector.toArray(rc, rawVec));
                        let b0 = HttpRequest.newBuilder(URI.create("${baseUrl}/binary"));
                        let b1 = b0.header("Content-Type", "application/octet-stream");
                        let binReq = b1.method("POST", rawPub).build();
                        let binResp = client.send(binReq, bytesHandler);
                        let binRespBytes: Array[Int8, Global] = binResp.body();
                        (binResp.statusCode(), unsafe Read[Global] as IO { Array.toVector(binRespBytes) })
                    };
                    assertEq(expected = 200, binCode);
                    assertEq(expected = rawVec, binBytes);

                    // 2. Live multipart/form-data upload returns exact uploaded bytes
                    let boundary = "LiveBoundary123";
                    let uploaded = Multipart.makeUploadedFile("img", "tiny.png", "image/png", rawVec);
                    let mpVec = Multipart.encode(boundary, ("title", "Logo") :: Nil, uploaded :: Nil);
                    let (mpCode, mpBytes): (Int32, Vector[Int8]) = region rc {
                        let mpPub = HttpRequest$BodyPublishers.ofByteArray(Vector.toArray(rc, mpVec));
                        let m0 = HttpRequest.newBuilder(URI.create("${baseUrl}/upload"));
                        let m1 = m0.header("Content-Type", "multipart/form-data; boundary=${boundary}");
                        let mpReq = m1.method("POST", mpPub).build();
                        let mpResp = client.send(mpReq, bytesHandler);
                        let mpRespBytes: Array[Int8, Global] = mpResp.body();
                        (mpResp.statusCode(), unsafe Read[Global] as IO { Array.toVector(mpRespBytes) })
                    };
                    assertEq(expected = 200, mpCode);
                    assertEq(expected = rawVec, mpBytes);

                    // 3. Payload exceeding ServerConfig.maxBodyBytes (256) is rejected with 413
                    let bigCode: Int32 = region rc {
                        let bigPub = HttpRequest$BodyPublishers.ofByteArray(Array.repeat(rc, 300, 65i8));
                        let g0 = HttpRequest.newBuilder(URI.create("${baseUrl}/binary"));
                        let g1 = g0.header("Content-Type", "application/octet-stream");
                        let bigReq = g1.method("POST", bigPub).build();
                        let bigResp = client.send(bigReq, strHandler);
                        bigResp.statusCode()
                    };
                    assertEq(expected = 413, bigCode);

                    // 4. Weft.HttpClient.runWithJdk talks cleanly to the live server (binary round-trip)
                    let clientOutcome = Weft.HttpClient.runWithJdk(() ->
                        Weft.HttpClient.send(
                            Weft.HttpClient.postReq("${baseUrl}/binary")
                                |> Weft.HttpClient.withHeader("Content-Type", "application/octet-stream")
                                |> Weft.HttpClient.withBytes(rawVec)
                        )
                    );
                    match clientOutcome {
                        case Ok(cResp) =>
                            assertEq(expected = 200, Weft.HttpClient.resStatus(cResp));
                            assertEq(expected = rawVec, Weft.HttpClient.resBodyBytes(cResp))
                        case Err(e) =>
                            Assert.fail("Weft.HttpClient.runWithJdk failed: ${e}")
                    };
                    Ok(())
                } catch {
                    case ex: Exception => Err(ex.getMessage())
                };
                ServerHandle.stop(0, handle);
                match outcome {
                    case Ok(())   => ()
                    case Err(msg) => Assert.fail("Live binary/multipart HTTP request failed: ${msg}")
                }
        }
    }

    @Test
    def testMultiEventLoopIoThreadsHttp2Head204AndParallelVirtualThreads(): Unit \ {Assert, IO} = {
        let app = Router.empty()
            |> Router.get("/ping", () -> Response.text("pong"))
            |> Router.get("/empty", () -> Response.noContent())
            |> Router.get("/work", () -> {
                Thread.sleep(60i64);
                Response.text("done")
            })
            |> Router.toApp
            |> Middleware.errorJson;

        let ioApp: App[IO] = req -> checked_ecast(app(req));

        // 1. Default ioThreads matches Runtime.availableProcessors()
        let expectedCores = Int32.max(1, Runtime.getRuntime().availableProcessors());
        match Server.start(ServerConfig.local(0), ioApp) {
            case Err(msg) => Assert.fail("Failed to start default Undertow server: ${msg}")
            case Ok(handle) =>
                assertEq(expected = expectedCores, ServerHandle.ioThreads(handle));
                ServerHandle.stop(0, handle)
        };

        // 2. Explicit ioThreads + HTTP/2 + HEAD/204 + parallel virtual-thread dispatch
        let cfg = ServerConfig.local(0)
            |> ServerConfig.withIoThreads(2)
            |> ServerConfig.withHttp2(true);

        match Server.start(cfg, ioApp) {
            case Err(msg) => Assert.fail("Failed to start configured Undertow server: ${msg}")
            case Ok(handle) =>
                assertEq(expected = 2, ServerHandle.ioThreads(handle));
                let outcome = try {
                    let baseUrl = ServerHandle.url(handle);
                    let client = HttpClient.newBuilder().version(HttpClient$Version.HTTP_2).build();
                    let strHandler = HttpResponse$BodyHandlers.ofString();
                    let noBody = HttpRequest$BodyPublishers.noBody();

                    // GET over HTTP/2 (h2c upgrade)
                    let pingReq = HttpRequest.newBuilder(URI.create("${baseUrl}/ping")).method("GET", noBody).build();
                    let pingResp = client.send(pingReq, strHandler);
                    let pingBody: String = pingResp.body();
                    assertEq(expected = 200, pingResp.statusCode());
                    assertEq(expected = "pong", pingBody);

                    // HEAD returns 200 with empty body
                    let headReq = HttpRequest.newBuilder(URI.create("${baseUrl}/ping")).method("HEAD", noBody).build();
                    let headResp = client.send(headReq, strHandler);
                    let headBody: String = headResp.body();
                    assertEq(expected = 200, headResp.statusCode());
                    assertEq(expected = "", headBody);

                    // 204 No Content
                    let emptyReq = HttpRequest.newBuilder(URI.create("${baseUrl}/empty")).method("GET", noBody).build();
                    let emptyResp = client.send(emptyReq, strHandler);
                    let emptyBody: String = emptyResp.body();
                    assertEq(expected = 204, emptyResp.statusCode());
                    assertEq(expected = "", emptyBody);

                    // 8 concurrent blocking requests execute in parallel on virtual threads
                    let total = 8;
                    let latch = new CountDownLatch(total);
                    let okCount = new AtomicInteger(0);
                    def spawnWorkers(rem: Int32): Unit \ IO =
                        if (rem <= 0) ()
                        else {
                            let _ = Thread.ofVirtual().start(new Runnable {
                                def $run(_this: Runnable): Unit \ IO = {
                                    try {
                                        let wReq = HttpRequest.newBuilder(URI.create("${baseUrl}/work")).method("GET", noBody).build();
                                        let wResp = client.send(wReq, strHandler);
                                        let wBody: String = wResp.body();
                                        if (wResp.statusCode() == 200 and wBody == "done") {
                                            let _ = okCount.incrementAndGet();
                                            ()
                                        } else {
                                            ()
                                        }
                                    } catch {
                                        case _: Exception => ()
                                    };
                                    latch.countDown()
                                }
                            });
                            spawnWorkers(rem - 1)
                        };
                    spawnWorkers(total);
                    latch.await();
                    assertEq(expected = total, okCount.get());
                    Ok(())
                } catch {
                    case ex: Exception => Err(ex.getMessage())
                };
                ServerHandle.stop(0, handle);
                match outcome {
                    case Ok(())   => ()
                    case Err(msg) => Assert.fail("Undertow multi-event-loop test failed: ${msg}")
                }
        }
    }

    @Test
    def testLiveHttpClientConcurrentFanOutAndStructuredCancellation(): Unit \ {Assert, IO} = {
        let upstream = Router.empty()
            |> Router.get("/slow/:id", () -> {
                let id = Req.requireParam("id");
                Thread.sleep(150i64);
                Response.text("resp-${id}")
            })
            |> Router.get("/very-slow", () -> {
                Thread.sleep(3000i64);
                Response.text("too-late")
            })
            |> Router.toApp
            |> Middleware.errorJson;

        match Server.start(ServerConfig.local(0), req -> checked_ecast(upstream(req))) {
            case Err(msg) => Assert.fail("Failed to start upstream server: ${msg}")
            case Ok(handle) =>
                let jdkClient = Weft.HttpClient.makeJdk();
                let outcome = try {
                    let baseUrl = ServerHandle.url(handle);

                    // 1. True concurrent fan-out: warm up connection/HTTP version, then 3 x 200ms calls
                    //    must overlap in flight and finish well under sequential 600ms!
                    let _ = Weft.HttpClient.runWithJdkClient(jdkClient, () ->
                        Weft.HttpClient.get("${baseUrl}/slow/warmup")
                    );
                    let t0 = System.nanoTime();
                    let batchRes = Weft.HttpClient.runWithJdkClient(jdkClient, () ->
                        Weft.HttpClient.getAll(
                            "${baseUrl}/slow/a" :: "${baseUrl}/slow/b" :: "${baseUrl}/slow/c" :: Nil
                        )
                    );
                    let elapsedMs = (System.nanoTime() - t0) / 1000000i64;
                    let bodies = List.map(Result.map(Weft.HttpClient.resBody), batchRes);
                    assertEq(expected = Ok("resp-a") :: Ok("resp-b") :: Ok("resp-c") :: Nil, bodies);
                    if (elapsedMs >= 420i64)
                        Assert.fail("Expected 3x150ms concurrent fan-out to finish < 420ms, took ${elapsedMs}ms")
                    else ();

                    // 2. Structured cancellation: HttpError short-circuit inside runWithJdkClient
                    //    cancels any un-awaited in-flight PendingResponse automatically!
                    region rc {
                        let capturedPendingRef = Ref.fresh(rc, None);
                        let baseGatewayApp = Router.empty()
                            |> Router.get("/cancel-test", () -> {
                                let pSlow = Weft.HttpClient.getAsync("${baseUrl}/very-slow");
                                Ref.put(Some(pSlow), capturedPendingRef);
                                let pBad = Weft.HttpClient.getAsync("http://[::invalid-host");
                                let _ = Weft.HttpClient.awaitOrBadGateway(pBad);
                                let _ = Weft.HttpClient.awaitOrBadGateway(pSlow);
                                Response.text("unreachable")
                            })
                            |> Router.toApp
                            |> Middleware.errorJson;
                        let gatewayApp = req ->
                            Weft.HttpClient.runWithJdkClient(jdkClient, () -> baseGatewayApp(req));

                        let c0 = System.nanoTime();
                        let res = gatewayApp(Weft.Request.get("/cancel-test"));
                        let cancelElapsedMs = (System.nanoTime() - c0) / 1000000i64;
                        assertEq(expected = Status.badGateway(), Response.status(res));
                        if (cancelElapsedMs >= 1500i64)
                            Assert.fail("Expected prompt 502 on short-circuit, took ${cancelElapsedMs}ms")
                        else ();
                        match Ref.get(capturedPendingRef) {
                            case None => Assert.fail("Expected captured PendingResponse")
                            case Some(pSlow) =>
                                let doneFlag = Weft.HttpClient.isPendingDone(pSlow);
                                let cancelFlag = Weft.HttpClient.isPendingCancelled(pSlow);
                                if (not cancelFlag or not doneFlag)
                                    Assert.fail("Expected pSlow cancelled=true done=true, got cancelled=${cancelFlag} done=${doneFlag}")
                                else ()
                        }
                    };
                    Ok(())
                } catch {
                    case ex: Exception => Err(ex.getMessage())
                };
                Weft.HttpClient.closeJdk(jdkClient);
                ServerHandle.stop(0, handle);
                match outcome {
                    case Ok(())   => ()
                    case Err(msg) => Assert.fail("Live HttpClient fan-out test failed: ${msg}")
                }
        }
    }

}
