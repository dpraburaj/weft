mod TestHighFindingsBatch1 {
    use Assert.assertEq
    use Assert.assertFalse
    use Assert.assertTrue
    use Weft.Body
    use Weft.Compression
    use Weft.Internal.SafeFs
    use Weft.Internal.TlsLoader
    use Weft.Middleware
    use Weft.Multipart
    use Weft.PubSub
    use Weft.Request
    use Weft.Response
    use Weft.Router
    use Weft.Server
    use Weft.ServerConfig
    use Weft.ServerHandle
    use Weft.Status
    use Weft.TestClient
    use Weft.WebSocket
    use Weft.WebSocket.WsMessage

    import java.io.{File => JFile}
    import java.io.FileInputStream
    import java.lang.CharSequence
    import java.lang.{Object => JObject}
    import java.lang.ProcessBuilder
    import java.lang.Runnable
    import java.lang.System
    import java.lang.Thread
    import java.lang.Throwable
    import java.net.Socket
    import java.net.URI
    import java.net.http.{HttpClient => JHttpClient}
    import java.net.http.{HttpRequest => JHttpRequest}
    import java.net.http.{HttpRequest$BodyPublishers => JBodyPublishers}
    import java.net.http.{HttpResponse$BodyHandlers => JBodyHandlers}
    import java.net.http.{WebSocket => JWebSocket}
    import java.net.http.{WebSocket$Listener => JWsListener}
    import java.nio.file.Files
    import java.nio.file.Paths
    import java.security.KeyStore
    import java.security.{Principal => JPrincipal}
    import java.security.Signature
    import java.security.cert.X509Certificate
    import java.util.Base64
    import java.util.Objects
    import java.util.concurrent.CompletableFuture
    import java.util.concurrent.CompletionStage
    import java.util.concurrent.ConcurrentHashMap
    import java.util.concurrent.ConcurrentLinkedQueue
    import java.util.concurrent.CountDownLatch
    import java.util.concurrent.TimeUnit
    import java.util.concurrent.atomic.AtomicInteger

    @Test
    def testCompressionSkips206ContentRangeAndNoTransform(): Unit \ Assert = {
        let sliceBody = String.repeat(600, "A");
        let app = Router.empty()
            |> Router.get("/partial", () ->
                Response.text(sliceBody)
                    |> Response.withStatus(Status.partialContent())
                    |> Response.withHeader("Content-Range", "bytes 0-599/10000")
            )
            |> Router.get("/range-hdr", () ->
                Response.text(sliceBody)
                    |> Response.withHeader("Content-Range", "bytes 0-599/10000")
            )
            |> Router.get("/no-transform", () ->
                Response.text(sliceBody)
                    |> Response.withHeader("Cache-Control", "public, no-transform, max-age=60")
            )
            |> Router.get("/normal", () -> Response.text(sliceBody))
            |> Router.toApp
            |> Middleware.errorJson
            |> Compression.middleware;

        let mkReq = p -> Request.get(p) |> Request.withHeader("Accept-Encoding", "gzip");

        let r206 = TestClient.send(mkReq("/partial"), app);
        assertEq(expected = Status.partialContent(), Response.status(r206));
        assertEq(expected = None, Response.header("Content-Encoding", r206));
        assertEq(expected = sliceBody, Response.body(r206));

        let rRange = TestClient.send(mkReq("/range-hdr"), app);
        assertEq(expected = None, Response.header("Content-Encoding", rRange));
        assertEq(expected = sliceBody, Response.body(rRange));

        let rNoTx = TestClient.send(mkReq("/no-transform"), app);
        assertEq(expected = None, Response.header("Content-Encoding", rNoTx));
        assertEq(expected = sliceBody, Response.body(rNoTx));

        // Normal compressible response is still gzipped
        let rNormal = TestClient.send(mkReq("/normal"), app);
        assertEq(expected = Some("gzip"), Response.header("Content-Encoding", rNormal))
    }

    @Test
    def testMultipartBoundaryInsidePayloadNotTruncatedOrRejected(): Unit \ Assert = {
        let b = "abc";
        let fieldPayload = "hello --abc world and --abc-- and --abcdef\r\nstill inside";
        let filePayload = Body.utf8Bytes("part1 --abc-- rest\n--abcdef\nend");
        let encoded = Multipart.encode(
            b,
            ("note", fieldPayload) :: ("after", "ok") :: Nil,
            Multipart.makeUploadedFile("doc", "a.txt", "text/plain", filePayload) :: Nil
        );
        match Multipart.parse(b, encoded) {
            case Err(e) => Assert.fail("Expected valid multipart parse, got Err: ${e}")
            case Ok(form) =>
                assertEq(expected = Some(fieldPayload), Multipart.field("note", form));
                assertEq(expected = Some("ok"), Multipart.field("after", form));
                match Multipart.file("doc", form) {
                    case None => Assert.fail("Expected uploaded file 'doc'")
                    case Some(f) => assertEq(expected = filePayload, Multipart.fileData(f))
                }
        }
    }

    @Test
    def testSafeFsMakeTempSiblingConcurrentUniqueness(): Unit \ {Assert, IO} = {
        let dir = region rc {
            let emptyParts: Array[String, rc] = Array#{} @ rc;
            let p = Paths.get(System.getProperty("java.io.tmpdir"), emptyParts).resolve("weft-safefs-tmp-${System.nanoTime()}");
            let _ = Files.createDirectories(p);
            p
        };
        let seen: ConcurrentHashMap[String, String] = new ConcurrentHashMap();
        let n = 32;
        let latch = new CountDownLatch(n);
        let failures = new AtomicInteger(0);
        try {
            def launchWorkers(rem: Int32): Unit \ IO =
                if (rem <= 0) ()
                else {
                    let _ = Thread.ofVirtual().start(new Runnable {
                        def $run(_r: Runnable): Unit \ IO = {
                            try {
                                let tmp = SafeFs.makeTempSibling(dir, "upload");
                                let key = tmp.toString();
                                let prev = seen.putIfAbsent(key, "1");
                                if (not Objects.isNull(prev)) {
                                    let _ = failures.incrementAndGet();
                                    ()
                                } else ();
                                SafeFs.safeDelete(tmp)
                            } catch {
                                case _: Throwable =>
                                    let _ = failures.incrementAndGet();
                                    ()
                            };
                            latch.countDown()
                        }
                    });
                    launchWorkers(rem - 1)
                };
            launchWorkers(n);
            assertTrue(latch.await(10i64, TimeUnit.SECONDS));
            assertEq(expected = 0, failures.get());
            assertEq(expected = n, seen.size());
            SafeFs.safeDelete(dir)
        } catch {
            case ex: Throwable =>
                SafeFs.safeDelete(dir);
                throw ex
        }
    }

    @Test
    def testPubSubConcurrentSubscribeUnsubscribeNoZombiesOrLeaks(): Unit \ {Assert, IO} = {
        let broker = PubSub.makeInMemory();
        let threads = 12;
        let iters = 150;
        let latch = new CountDownLatch(threads);
        let zombieHits = new AtomicInteger(0);
        def launchWorkers(rem: Int32): Unit \ IO =
            if (rem <= 0) ()
            else {
                let _ = Thread.ofVirtual().start(new Runnable {
                    def $run(_r: Runnable): Unit \ IO = {
                        def loop(i: Int32): Unit \ IO =
                            if (i <= 0) ()
                            else {
                                let sid = PubSub.subscribe(broker, "hot-room", msg -> {
                                    if (msg == "after") {
                                        let _ = zombieHits.incrementAndGet();
                                        ()
                                    } else ()
                                });
                                let _ = PubSub.publishTo(broker, "hot-room", "ping");
                                PubSub.unsubscribe(broker, "hot-room", sid);
                                loop(i - 1)
                            };
                        loop(iters);
                        latch.countDown()
                    }
                });
                launchWorkers(rem - 1)
            };
        launchWorkers(threads);
        assertTrue(latch.await(15i64, TimeUnit.SECONDS));
        assertEq(expected = 0, PubSub.countSubscribers(broker, "hot-room"));
        assertEq(expected = 0, PubSub.topicCount(broker));
        assertEq(expected = 0, PubSub.publishTo(broker, "hot-room", "after"));
        assertEq(expected = 0, zombieHits.get())
    }

    @Test
    def testWebSocketOriginPolicyOrderingAndMaxMessageSize(): Unit \ {Assert, IO} = {
        // 1. Pure Origin policy checks
        assertTrue(WebSocket.isOriginAllowed(None, Some("127.0.0.1:8080"), None));
        assertTrue(WebSocket.isOriginAllowed(None, Some("127.0.0.1:8080"), Some("http://127.0.0.1:8080")));
        assertTrue(WebSocket.isOriginAllowed(None, Some("app.example.com"), Some("https://app.example.com")));
        assertTrue(WebSocket.isOriginAllowed(None, Some("app.example.com:443"), Some("https://app.example.com")));
        assertFalse(WebSocket.isOriginAllowed(None, Some("127.0.0.1:8080"), Some("https://evil.example")));
        assertFalse(WebSocket.isOriginAllowed(None, Some("127.0.0.1:8080"), Some("http://127.0.0.1:9999")));
        assertFalse(WebSocket.isOriginAllowed(None, Some("127.0.0.1:8080"), Some("null")));
        assertTrue(WebSocket.isOriginAllowed(Some("https://frontend.example" :: Nil), Some("api.example"), Some("https://frontend.example")));
        assertFalse(WebSocket.isOriginAllowed(Some("https://frontend.example" :: Nil), Some("api.example"), Some("https://evil.example")));
        assertTrue(WebSocket.isOriginAllowed(Some("*" :: Nil), Some("api.example"), Some("https://any.example")));

        // 2. Live Undertow CSWSH Origin rejection (403) + FIFO lifecycle ordering + maxWsMessageBytes
        let events: ConcurrentLinkedQueue[String] = new ConcurrentLinkedQueue();
        let closedLatch = new CountDownLatch(1);
        let wsRouter = WebSocket.empty()
            |> WebSocket.route(
                "/ws/fifo",
                WebSocket.onMessage((sess, msg) -> match msg {
                    case WsMessage.Text(t) =>
                        let _ = events.offer("msg:${t}");
                        WebSocket.sendText("ack:${t}", sess)
                    case _ => ()
                })
                |> WebSocket.withOnOpen(sess -> {
                    Thread.sleep(60i64);
                    let _ = events.offer("open");
                    WebSocket.sendText("ready", sess)
                })
                |> WebSocket.withOnClose((_, _, _) -> {
                    let _ = events.offer("close");
                    closedLatch.countDown()
                })
            );

        let cfg = ServerConfig.local(0)
            |> ServerConfig.withMaxWsMessageBytes(64i64)
            |> ServerConfig.withLogServerErrors(false);
        let httpApp = Router.empty() |> Router.get("/ok", () -> "ok") |> Router.toApp |> Middleware.errorJson;
        match Server.startWithWebSockets(cfg, wsRouter, req -> checked_ecast(httpApp(req))) {
            case Err(e) => Assert.fail("Failed to start WS server: ${e}")
            case Ok(handle) =>
                let port = ServerHandle.port(handle);
                let client = JHttpClient.newHttpClient();
                try {
                    // Disallowed cross-origin WS handshake must be rejected with 403
                    let rawSock = new Socket("127.0.0.1", port);
                    rawSock.setSoTimeout(3000);
                    try {
                        let out = rawSock.getOutputStream();
                        let rawReq =
                            "GET /ws/fifo HTTP/1.1\r\n" +
                            "Host: 127.0.0.1:${port}\r\n" +
                            "Connection: Upgrade\r\n" +
                            "Upgrade: websocket\r\n" +
                            "Sec-WebSocket-Version: 13\r\n" +
                            "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n" +
                            "Origin: https://evil.example\r\n\r\n";
                        region rc { out.write(Vector.toArray(rc, Body.utf8Bytes(rawReq))) };
                        out.flush();
                        let buf = region rc {
                            let arr: Array[Int8, rc] = Array.repeat(rc, 512, 0i8);
                            let n = rawSock.getInputStream().read(arr, 0, 512);
                            if (n > 0) Body.utf8String(Vector.slice({start = 0}, {end = n}, Array.toVector(arr))) else ""
                        };
                        assertTrue(String.contains({substr = "403"}, buf));
                        rawSock.close()
                    } catch {
                        case ex: Throwable =>
                            try { rawSock.close() } catch { case _: Throwable => () };
                            throw ex
                    };

                    // Same-origin WS connection delivers open -> msg1..4 -> close strictly in order
                    let received: ConcurrentLinkedQueue[String] = new ConcurrentLinkedQueue();
                    let recvLatch = new CountDownLatch(5);
                    let listener = new JWsListener {
                        def onText(_this: JWsListener, ws: JWebSocket, data: CharSequence, _last: Bool): CompletionStage[JObject] \ IO = {
                            let _ = received.offer(data.toString());
                            recvLatch.countDown();
                            ws.request(1i64);
                            checked_cast(CompletableFuture.completedFuture(unchecked_cast(null as JObject)))
                        }
                    };
                    let wb = client.newWebSocketBuilder();
                    let wb2 = wb.header("Origin", "http://127.0.0.1:${port}");
                    let ws = wb2.buildAsync(URI.create("ws://127.0.0.1:${port}/ws/fifo"), listener).get(5i64, TimeUnit.SECONDS);
                    let _ = ws.sendText("1", true).get(5i64, TimeUnit.SECONDS);
                    let _ = ws.sendText("2", true).get(5i64, TimeUnit.SECONDS);
                    let _ = ws.sendText("3", true).get(5i64, TimeUnit.SECONDS);
                    let _ = ws.sendText("4", true).get(5i64, TimeUnit.SECONDS);
                    assertTrue(recvLatch.await(5i64, TimeUnit.SECONDS));
                    let _ = ws.sendClose(1000, "done").get(5i64, TimeUnit.SECONDS);
                    assertTrue(closedLatch.await(5i64, TimeUnit.SECONDS));

                    let drainQueue = q -> {
                        def go(acc: List[String]): List[String] \ IO = {
                            let v = q.poll();
                            if (Objects.isNull(v)) List.reverse(acc) else go(v :: acc)
                        };
                        go(Nil)
                    };
                    assertEq(
                        expected = "open" :: "msg:1" :: "msg:2" :: "msg:3" :: "msg:4" :: "close" :: Nil,
                        drainQueue(events)
                    );
                    assertEq(
                        expected = "ready" :: "ack:1" :: "ack:2" :: "ack:3" :: "ack:4" :: Nil,
                        drainQueue(received)
                    );

                    // Oversized message (> 64 bytes) triggers server-side disconnect
                    let bigClosed = new CountDownLatch(1);
                    let bigListener = new JWsListener {
                        def onClose(_this: JWsListener, _ws: JWebSocket, _status: Int32, _reason: String): CompletionStage[JObject] \ IO = {
                            bigClosed.countDown();
                            checked_cast(CompletableFuture.completedFuture(unchecked_cast(null as JObject)))
                        }
                        def onError(_this: JWsListener, _ws: JWebSocket, _err: Throwable): Unit \ IO =
                            bigClosed.countDown()
                    };
                    let ws2 = client.newWebSocketBuilder().buildAsync(URI.create("ws://127.0.0.1:${port}/ws/fifo"), bigListener).get(5i64, TimeUnit.SECONDS);
                    let _ = ws2.sendText(String.repeat(200, "X"), true).get(5i64, TimeUnit.SECONDS);
                    assertTrue(bigClosed.await(5i64, TimeUnit.SECONDS));
                    ServerHandle.stop(0, handle)
                } catch {
                    case ex: Throwable =>
                        ServerHandle.stop(0, handle);
                        throw ex
                }
        }
    }

    @Test
    def testServerReadAndHandlerTimeoutSetConnectionClose(): Unit \ {Assert, IO} = {
        let app = Router.empty()
            |> Router.get("/slow", () -> {
                Thread.sleep(600i64);
                Response.text("late")
            })
            |> Router.post("/upload", () -> Response.text("ok"))
            |> Router.toApp
            |> Middleware.errorJson;
        let cfg = ServerConfig.local(0)
            |> ServerConfig.withReadTimeoutMs(150i64)
            |> ServerConfig.withHandlerTimeoutMs(150i64)
            |> ServerConfig.withLogServerErrors(false);
        match Server.start(cfg, req -> checked_ecast(app(req))) {
            case Err(e) => Assert.fail("Failed to start server: ${e}")
            case Ok(handle) =>
                let port = ServerHandle.port(handle);
                try {
                    let client = JHttpClient.newHttpClient();
                    let req = JHttpRequest.newBuilder().uri(URI.create("http://127.0.0.1:${port}/slow")).method("GET", JBodyPublishers.noBody()).build();
                    let resp = client.send(req, JBodyHandlers.ofString());
                    assertEq(expected = 504, resp.statusCode());

                    let sock = new Socket("127.0.0.1", port);
                    sock.setSoTimeout(3000);
                    try {
                        let out = sock.getOutputStream();
                        let partial = "POST /upload HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: 100\r\n\r\nhello";
                        region rc { out.write(Vector.toArray(rc, Body.utf8Bytes(partial))) };
                        out.flush();
                        let respBytes = sock.getInputStream().readAllBytes();
                        let respText = Body.utf8String(unsafe Read[Global] as IO { Array.toVector(respBytes) });
                        if (not String.contains({substr = "408"}, respText))
                            Assert.fail("Expected 408 response, got: '${respText}'")
                        else ();
                        sock.close()
                    } catch {
                        case ex: Throwable =>
                            try { sock.close() } catch { case _: Throwable => () };
                            throw ex
                    };
                    ServerHandle.stop(0, handle)
                } catch {
                    case ex: Throwable =>
                        ServerHandle.stop(0, handle);
                        throw ex
                }
        }
    }

    def writeTestPemPair(cn: String, certFile: JFile, keyFile: JFile): Unit \ {Assert, IO} = {
        let tmpDir = System.getProperty("java.io.tmpdir");
        let p12 = new JFile(tmpDir, "weft-tlspin-${cn}-${System.nanoTime()}.p12");
        let pass = "tlspin123";
        let keytoolBin = "${System.getProperty("java.home")}/bin/keytool";
        try {
            let code = region rc {
                let cmd: Array[String, rc] = Array#{
                    keytoolBin, "-genkeypair", "-alias", "weft",
                    "-keyalg", "RSA", "-keysize", "2048",
                    "-storetype", "PKCS12",
                    "-keystore", p12.getAbsolutePath(),
                    "-storepass", pass,
                    "-keypass", pass,
                    "-validity", "1",
                    "-dname", "CN=${cn}"
                } @ rc;
                new ProcessBuilder(cmd).redirectErrorStream(true).start().waitFor()
            };
            assertEq(expected = 0, code);
            let ks = KeyStore.getInstance("PKCS12");
            let fis = new FileInputStream(p12);
            try {
                region rc {
                    let passChars = String.toArray(rc, pass);
                    ks.load(fis, passChars);
                    let cert = ks.getCertificate("weft");
                    let priv = ks.getKey("weft", passChars);
                    let enc = Base64.getMimeEncoder(64, Vector.toArray(rc, Body.utf8Bytes("\n")));
                    let certPem = "-----BEGIN CERTIFICATE-----\n${enc.encodeToString(cert.getEncoded())}\n-----END CERTIFICATE-----\n";
                    let keyPem = "-----BEGIN PRIVATE KEY-----\n${enc.encodeToString(priv.getEncoded())}\n-----END PRIVATE KEY-----\n";
                    let emptyParts: Array[String, rc] = Array#{} @ rc;
                    let _ = Files.write(Paths.get(certFile.getAbsolutePath(), emptyParts), Vector.toArray(rc, Body.utf8Bytes(certPem)));
                    let _ = Files.write(Paths.get(keyFile.getAbsolutePath(), emptyParts), Vector.toArray(rc, Body.utf8Bytes(keyPem)));
                    ()
                };
                fis.close()
            } catch {
                case ex: Throwable =>
                    try { fis.close() } catch { case _: Throwable => () };
                    throw ex
            };
            let _ = p12.delete();
            ()
        } catch {
            case ex: Throwable =>
                let _ = try { p12.delete() } catch { case _: Throwable => false };
                throw ex
        }
    }

    @Test
    def testTlsHotReloadPinsCertAndKeyGenerationPerHandshake(): Unit \ {Assert, IO} = {
        let tmpDir = System.getProperty("java.io.tmpdir");
        let stamp = System.nanoTime();
        let certFile = new JFile(tmpDir, "weft-pin-cert-${stamp}.pem");
        let keyFile = new JFile(tmpDir, "weft-pin-key-${stamp}.pem");
        def cleanup(): Unit \ IO = {
            let _ = try { certFile.delete() } catch { case _: Throwable => false };
            let _ = try { keyFile.delete() } catch { case _: Throwable => false };
            ()
        };
        try {
            writeTestPemPair("cert-gen-1", certFile, keyFile);
            match TlsLoader.buildPemKeyManager(certFile.getAbsolutePath(), keyFile.getAbsolutePath(), Some(10i64), false) {
                case Err(e) => Assert.fail("Expected PEM KeyManager: ${e}")
                case Ok(km) =>
                    let nullIssuers: Array[JPrincipal, Global] = unchecked_cast(null as Array[JPrincipal, Global]);
                    let nullSocket: Socket = unchecked_cast(null as Socket);
                    let alias1 = km.chooseServerAlias("RSA", nullIssuers, nullSocket);
                    assertFalse(Objects.isNull(alias1));
                    let chain1 = km.getCertificateChain(alias1);
                    let cert1: X509Certificate = unsafe Read[Global] as IO { Array.get(0, chain1) };
                    assertTrue(String.contains({substr = "CN=cert-gen-1"}, cert1.getSubjectX500Principal().getName()));

                    // Hot-swap cert+key to gen-2 (even within the same second!)
                    writeTestPemPair("cert-gen-2", certFile, keyFile);
                    Thread.sleep(25i64);
                    let alias2 = km.chooseServerAlias("RSA", nullIssuers, nullSocket);
                    assertFalse(alias1 == alias2);
                    let chain2 = km.getCertificateChain(alias2);
                    let cert2: X509Certificate = unsafe Read[Global] as IO { Array.get(0, chain2) };
                    assertTrue(String.contains({substr = "CN=cert-gen-2"}, cert2.getSubjectX500Principal().getName()));

                    // Mid-handshake call for alias1 AFTER reload must STILL return private key matching cert1!
                    let key1 = km.getPrivateKey(alias1);
                    let payload = Body.utf8Bytes("tls-pin-check");
                    let sig = Signature.getInstance("SHA256withRSA");
                    sig.initSign(key1);
                    region rc { sig.update(Vector.toArray(rc, payload)) };
                    let signed = sig.sign();
                    let verifier = Signature.getInstance("SHA256withRSA");
                    verifier.initVerify(cert1.getPublicKey());
                    region rc { verifier.update(Vector.toArray(rc, payload)) };
                    assertTrue(verifier.verify(signed))
            };
            cleanup()
        } catch {
            case ex: Throwable =>
                cleanup();
                throw ex
        }
    }

}
