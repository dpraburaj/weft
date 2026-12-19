mod TestP0ProductionSafety {
    use Assert.assertEq
    use Assert.assertFalse
    use Assert.assertTrue
    use Time.Clock
    use Weft.App
    use Weft.Body
    use Weft.Cookie
    use Weft.CorsConfig
    use Weft.Crypto
    use Weft.Db
    use Weft.DbError
    use Weft.Headers
    use Weft.Job
    use Weft.JobStatus
    use Weft.JobStore
    use Weft.JobWorker
    use Weft.Json
    use Weft.Method
    use Weft.Middleware
    use Weft.Random
    use Weft.RateLimitConfig
    use Weft.RateLimiter
    use Weft.Request
    use Weft.Response
    use Weft.Router
    use Weft.Row
    use Weft.Server
    use Weft.ServerConfig
    use Weft.ServerHandle
    use Weft.Session
    use Weft.SessionConfig
    use Weft.SessionStore
    use Weft.SqlValue
    use Weft.Status
    use Weft.TestClient
    use Weft.TestEffects
    use Weft.TlsConfig
    use Weft.WorkerConfig
    use Weft.WorkerHandle

    import java.io.ByteArrayInputStream
    import java.io.{File => JFile}
    import java.io.FileInputStream
    import java.io.FileOutputStream
    import java.lang.Exception
    import java.lang.InterruptedException
    import java.lang.ProcessBuilder
    import java.lang.System
    import java.lang.Thread
    import java.net.URI
    import java.net.http.{HttpClient => JHttpClient}
    import java.net.http.{HttpRequest => JHttpRequest}
    import java.net.http.{HttpRequest$BodyPublishers => JBodyPublishers}
    import java.net.http.{HttpResponse$BodyHandlers => JBodyHandlers}
    import java.security.KeyStore
    import java.security.PrivateKey
    import java.security.SecureRandom
    import java.security.cert.CertificateFactory
    import java.security.cert.X509Certificate
    import java.util.Base64
    import java.util.concurrent.CountDownLatch
    import java.util.concurrent.TimeUnit
    import java.util.concurrent.atomic.AtomicBoolean
    import javax.net.ssl.KeyManager
    import javax.net.ssl.SSLContext
    import javax.net.ssl.TrustManagerFactory

    // =========================================================================
    // 1. Right-to-Left CIDR X-Forwarded-For & Spoofing Defense
    // =========================================================================

    @Test
    def testCidrMatchingAndRightToLeftXForwardedFor(): Unit \ Assert = {
        // IPv4 exact & CIDR rules
        assertTrue(Request.ipMatchesRule("10.0.0.1", "10.0.0.1"));
        assertFalse(Request.ipMatchesRule("10.0.0.1", "10.0.0.2"));
        assertTrue(Request.ipMatchesRule("10.0.0.0/8", "10.254.12.99"));
        assertFalse(Request.ipMatchesRule("10.0.0.0/8", "11.0.0.1"));
        assertTrue(Request.ipMatchesRule("172.16.0.0/12", "172.31.255.254"));
        assertFalse(Request.ipMatchesRule("172.16.0.0/12", "172.32.0.1"));
        assertTrue(Request.ipMatchesRule("192.168.1.0/24", "192.168.1.42"));
        assertFalse(Request.ipMatchesRule("192.168.1.0/24", "192.168.2.42"));

        // IPv6 exact, compressed, CIDR, and IPv4-mapped IPv6
        assertTrue(Request.ipMatchesRule("::1", "0:0:0:0:0:0:0:1"));
        assertTrue(Request.ipMatchesRule("fc00::/7", "fd12:3456:789a::1"));
        assertFalse(Request.ipMatchesRule("fc00::/7", "2001:db8::1"));
        assertTrue(Request.ipMatchesRule("2001:db8::/32", "2001:db8:abcd::42"));
        assertTrue(Request.ipMatchesRule("10.0.0.0/8", "::ffff:10.1.2.3"));
        assertTrue(Request.ipMatchesRule("10.0.0.1", "::ffff:10.0.0.1"));

        // Spoofed leftmost X-Forwarded-For is defeated by right-to-left traversal!
        let trusted = "10.0.0.0/8" :: "172.16.0.0/12" :: Nil;
        let spoofedReq = Request.get("/api")
            |> Request.withRemoteAddr("10.0.0.1")
            |> Request.withHeader("X-Forwarded-For", "1.1.1.1, 203.0.113.50, 172.16.0.9, 10.0.0.2");
        assertEq(expected = Some("203.0.113.50"), Request.clientIp(trusted, spoofedReq));

        // Multiple X-Forwarded-For headers are concatenated in order before right-to-left walk
        let multiXffHeaders = Headers.empty()
            |> Headers.add("X-Forwarded-For", "9.9.9.9, 198.51.100.77")
            |> Headers.add("X-Forwarded-For", "172.16.4.1");
        let multiReq = Request.get("/api")
            |> Request.withRemoteAddr("10.0.0.5")
            |> Request.withHeaders(multiXffHeaders);
        assertEq(expected = Some("198.51.100.77"), Request.clientIp(trusted, multiReq));

        // All hops trusted (internal service-to-service) -> falls back to leftmost hop
        let internalReq = Request.get("/api")
            |> Request.withRemoteAddr("10.0.0.1")
            |> Request.withHeader("X-Forwarded-For", "10.0.0.55, 172.16.0.4");
        assertEq(expected = Some("10.0.0.55"), Request.clientIp(trusted, internalReq));

        // Untrusted direct peer -> XFF ignored completely
        let untrustedReq = Request.get("/api")
            |> Request.withRemoteAddr("198.51.100.99")
            |> Request.withHeader("X-Forwarded-For", "1.2.3.4");
        assertEq(expected = Some("198.51.100.99"), Request.clientIp(trusted, untrustedReq));

        // End-to-end throttleTrustedProxy with CIDR defeats leftmost XFF rotation attack
        let app = Router.empty()
            |> Router.get("/login", () -> "ok")
            |> Router.toApp
            |> Middleware.errorJson
            |> Middleware.throttleTrustedProxy("10.0.0.0/8" :: Nil, RateLimitConfig.make(1, 60000i64));

        run {
            let r1 = app(
                Request.get("/login")
                    |> Request.withRemoteAddr("10.42.0.5")
                    |> Request.withHeader("X-Forwarded-For", "1.1.1.1, 203.0.113.88, 10.42.0.1")
            );
            // Attacker rotates the forged leftmost IP to 2.2.2.2 -> still bucketed as 203.0.113.88 -> 429!
            let r2 = app(
                Request.get("/login")
                    |> Request.withRemoteAddr("10.42.0.6")
                    |> Request.withHeader("X-Forwarded-For", "2.2.2.2, 203.0.113.88, 10.42.0.2")
            );
            assertEq(expected = Status.ok(), Response.status(r1));
            assertEq(expected = Status.tooManyRequests(), Response.status(r2))
        } with RateLimiter.runPure
          with TestEffects.runFixedClock(1000i64)
    }

    // =========================================================================
    // 2. CORS Preflight Method & Header Validation
    // =========================================================================

    @Test
    def testCorsPreflightValidation(): Unit \ Assert = {
        let cfg = CorsConfig.origins("https://app.example.com" :: Nil)
            |> CorsConfig.withMethods("GET" :: "POST" :: Nil)
            |> CorsConfig.withHeaders("Content-Type" :: "Authorization" :: Nil);

        let app = Router.empty()
            |> Router.post("/orders", () -> "created")
            |> Router.toApp
            |> Middleware.errorJson
            |> Middleware.cors(cfg);

        // Allowed origin + method + headers -> 204 with ACAO and Vary
        let okPre = app(
            Request.options("/orders")
                |> Request.withHeader("Origin", "https://app.example.com")
                |> Request.withHeader("Access-Control-Request-Method", "POST")
                |> Request.withHeader("Access-Control-Request-Headers", "content-type, Authorization")
        );
        assertEq(expected = Status.noContent(), Response.status(okPre));
        assertEq(expected = Some("https://app.example.com"), Response.header("Access-Control-Allow-Origin", okPre));
        let varyHdr = Option.getWithDefault("", Response.header("Vary", okPre));
        assertTrue(String.contains({substr = "Origin"}, varyHdr));
        assertTrue(String.contains({substr = "Access-Control-Request-Method"}, varyHdr));
        assertTrue(String.contains({substr = "Access-Control-Request-Headers"}, varyHdr));

        // Disallowed method -> 403 and NO ACAO
        let badMethod = app(
            Request.options("/orders")
                |> Request.withHeader("Origin", "https://app.example.com")
                |> Request.withHeader("Access-Control-Request-Method", "DELETE")
        );
        assertEq(expected = Status.forbidden(), Response.status(badMethod));
        assertEq(expected = None, Response.header("Access-Control-Allow-Origin", badMethod));

        // Disallowed header -> 403 and NO ACAO
        let badHeader = app(
            Request.options("/orders")
                |> Request.withHeader("Origin", "https://app.example.com")
                |> Request.withHeader("Access-Control-Request-Method", "POST")
                |> Request.withHeader("Access-Control-Request-Headers", "Content-Type, X-Secret-Admin")
        );
        assertEq(expected = Status.forbidden(), Response.status(badHeader));
        assertEq(expected = None, Response.header("Access-Control-Allow-Origin", badHeader));

        // Disallowed origin on preflight -> 403 and NO ACAO
        let badOrigin = app(
            Request.options("/orders")
                |> Request.withHeader("Origin", "https://evil.example.com")
                |> Request.withHeader("Access-Control-Request-Method", "POST")
        );
        assertEq(expected = Status.forbidden(), Response.status(badOrigin));
        assertEq(expected = None, Response.header("Access-Control-Allow-Origin", badOrigin))
    }

    // =========================================================================
    // 3. Session Key Rotation & Sliding Session Expiration
    // =========================================================================

    def extractCookieVal(res: Response): Option[String] =
        Response.header("Set-Cookie", res) |> Option.flatMap(hdr -> {
            let first = match String.indexOfLeft({substr = ";"}, hdr) {
                case Some(idx) => String.sliceLeft({end = idx}, hdr)
                case None      => hdr
            };
            match String.indexOfLeft({substr = "="}, first) {
                case Some(eqIdx) => Some(String.sliceRight({start = eqIdx + 1}, first))
                case None        => None
            }
        })

    @Test
    def testSessionKeyRotationAndSlidingExpiration(): Unit \ Assert = {
        // 1. Direct Crypto/Cookie rotating verification
        let signedV1 = Crypto.signValue("secret-v1", "sid-abc");
        assertEq(expected = Some(("sid-abc", false)), Crypto.verifySignedValueRotating("secret-v1", Nil, signedV1));
        assertEq(expected = Some(("sid-abc", true)), Crypto.verifySignedValueRotating("secret-v2", "secret-v1" :: Nil, signedV1));
        assertEq(expected = None, Crypto.verifySignedValueRotating("secret-v2", "secret-v0" :: Nil, signedV1));

        let buildApp = cfg -> Router.empty()
            |> Router.post("/set", () -> {
                Session.put("user", "ada");
                "ok"
            })
            |> Router.get("/me", () -> Session.getOrDefault("user", "guest"))
            |> Router.toApp
            |> Middleware.errorJson
            |> Middleware.session(cfg);

        // 2. Zero-downtime key rotation across active sessions
        let appV1 = buildApp(SessionConfig.default("secret-v1") |> SessionConfig.withTtlSeconds(100));
        let appV2Rotating = buildApp(
            SessionConfig.default("secret-v2")
                |> SessionConfig.withPreviousSecret("secret-v1")
                |> SessionConfig.withTtlSeconds(100)
        );
        let appV2Only = buildApp(SessionConfig.default("secret-v2") |> SessionConfig.withTtlSeconds(100));

        region rc {
            let nowMs = Ref.fresh(rc, 1000000i64);
            let step1: Unit -> Unit \ {SessionStore, Random, Clock, Assert} = () -> {
                // Login under secret-v1
                let rLogin = TestClient.send(Request.post("/set"), appV1);
                let cookieV1 = Option.getWithDefault("", extractCookieVal(rLogin));
                assertTrue(not String.isEmpty(cookieV1));

                // Read-only request hits rotated server (secret-v2 + previous secret-v1)
                // -> authenticates cleanly AND transparently re-signs cookie with secret-v2!
                let rRead = TestClient.send(Request.get("/me") |> Request.withCookie("weft_session", cookieV1), appV2Rotating);
                assertEq(expected = "ada", Response.body(rRead));
                let cookieV2 = match extractCookieVal(rRead) {
                    case Some(c) => c
                    case None    => { Assert.fail("Expected re-signed Set-Cookie under primary secret-v2"); "" }
                };
                assertFalse(cookieV1 == cookieV2);
                assertEq(expected = Some((Option.getWithDefault("", Cookie.verifySigned("secret-v1", cookieV1)), false)),
                    Cookie.verifySignedRotating("secret-v2", Nil, cookieV2));

                // After secret-v1 is retired completely, re-signed cookieV2 continues working!
                let rAfterRetire = TestClient.send(Request.get("/me") |> Request.withCookie("weft_session", cookieV2), appV2Only);
                assertEq(expected = "ada", Response.body(rAfterRetire));
                assertEq(expected = None, Response.header("Set-Cookie", rAfterRetire))
            };
            TestEffects.runManualClock(nowMs, () ->
                Random.runDeterministic(42i64, () ->
                    SessionStore.runPure(step1)
                )
            );

            // 3. Sliding session expiration with refresh threshold
            let slidingCfg = SessionConfig.default("sliding-secret")
                |> SessionConfig.withTtlSeconds(100)
                |> SessionConfig.withSlidingRefreshSeconds(40);
            let slidingApp = buildApp(slidingCfg);
            Ref.put(1000000i64, nowMs);

            let step2: Unit -> Unit \ {SessionStore, Random, Clock, Assert, Write[rc]} = () -> {
                // Create session at t = 1000s -> expires at 1100s
                let rCreate = TestClient.send(Request.post("/set"), slidingApp);
                let c = Option.getWithDefault("", extractCookieVal(rCreate));

                // t = 1020s (20s < 40s refresh threshold) -> read succeeds, NO Set-Cookie emitted
                Ref.put(1020000i64, nowMs);
                let rEarly = TestClient.send(Request.get("/me") |> Request.withCookie("weft_session", c), slidingApp);
                assertEq(expected = "ada", Response.body(rEarly));
                assertEq(expected = None, Response.header("Set-Cookie", rEarly));

                // t = 1050s (50s >= 40s threshold) -> read refreshes TTL to 1150s and emits Set-Cookie!
                Ref.put(1050000i64, nowMs);
                let rSlide = TestClient.send(Request.get("/me") |> Request.withCookie("weft_session", c), slidingApp);
                assertEq(expected = "ada", Response.body(rSlide));
                assertTrue(Option.nonEmpty(Response.header("Set-Cookie", rSlide)));

                // t = 1120s (past original 1100s expiry, before extended 1150s) -> STILL ALIVE!
                Ref.put(1120000i64, nowMs);
                let rExtended = TestClient.send(Request.get("/me") |> Request.withCookie("weft_session", c), slidingApp);
                assertEq(expected = "ada", Response.body(rExtended));

                // t = 1300s (well past extended expiry) -> expired!
                Ref.put(1300000i64, nowMs);
                let rExpired = TestClient.send(Request.get("/me") |> Request.withCookie("weft_session", c), slidingApp);
                assertEq(expected = "guest", Response.body(rExpired))
            };
            TestEffects.runManualClock(nowMs, () ->
                Random.runDeterministic(43i64, () ->
                    SessionStore.runPure(step2)
                )
            )
        }
    }

    // =========================================================================
    // 4. Graceful WorkerHandle Draining & Postgres SKIP LOCKED SQL
    // =========================================================================

    @Test
    def testWorkerHandleGracefulDrainAndIdleWakeup(): Unit \ {Assert, IO} = {
        // 1. In-flight job completes cleanly during graceful stop (never interrupted mid-job!)
        let started = new CountDownLatch(1);
        let finishedCleanly = new AtomicBoolean(false);
        let wasInterrupted = new AtomicBoolean(false);
        let ranOnce = new AtomicBoolean(false);

        let cfg = WorkerConfig.default()
            |> WorkerConfig.withConcurrency(1)
            |> WorkerConfig.withPollIntervalMs(5000i64);

        let h1 = JobWorker.startBackground(cfg, () -> {
            if (ranOnce.compareAndSet(false, true)) {
                started.countDown();
                try {
                    Thread.sleep(120i64);
                    finishedCleanly.set(true)
                } catch {
                    case _: InterruptedException =>
                        wasInterrupted.set(true)
                };
                true
            } else {
                false
            }
        });

        assertTrue(started.await(2i64, TimeUnit.SECONDS));
        let drainedCleanly = WorkerHandle.stopGracefully(2000i64, h1);
        assertTrue(drainedCleanly);
        assertTrue(finishedCleanly.get());
        assertFalse(wasInterrupted.get());
        assertFalse(WorkerHandle.isRunning(h1));
        assertEq(expected = 0, WorkerHandle.activeThreadCount(h1));

        // 2. Idle worker with 10s pollInterval wakes up immediately via stopSignal (< 500ms)
        let idleCfg = WorkerConfig.default()
            |> WorkerConfig.withConcurrency(2)
            |> WorkerConfig.withPollIntervalMs(10000i64);
        let hIdle = JobWorker.startBackground(idleCfg, () -> checked_ecast(false));
        Thread.sleep(30i64);
        let t0 = System.currentTimeMillis();
        let idleDrained = WorkerHandle.stopGracefully(2000i64, hIdle);
        let elapsed = System.currentTimeMillis() - t0;
        assertTrue(idleDrained);
        assertTrue(elapsed < 1000i64);
        assertEq(expected = 0, WorkerHandle.activeThreadCount(hIdle));

        // 3. Straggler exceeding grace window gets interrupted and returns false
        let stuckStarted = new CountDownLatch(1);
        let stuckInterrupted = new AtomicBoolean(false);
        let hStuck = JobWorker.startBackground(cfg, () -> {
            stuckStarted.countDown();
            try {
                Thread.sleep(5000i64)
            } catch {
                case _: InterruptedException =>
                    stuckInterrupted.set(true)
            };
            false
        });
        assertTrue(stuckStarted.await(2i64, TimeUnit.SECONDS));
        let stuckDrained = WorkerHandle.stopGracefully(80i64, hStuck);
        assertFalse(stuckDrained);
        assertTrue(stuckInterrupted.get())
    }

    @Test
    def testPostgresJobStoreSkipLockedClaimQuery(): Unit \ Assert = {
        region rc {
            let capturedSql = Ref.fresh(rc, "");
            let mockRow = Row.fromList(
                ("id",            SqlValue.int64(7i64)) ::
                ("queue",         SqlValue.text("emails")) ::
                ("kind",          SqlValue.text("send.welcome")) ::
                ("payload",       SqlValue.text("{\"to\":\"a@b.com\"}")) ::
                ("status",        SqlValue.text("running")) ::
                ("attempts",      SqlValue.int(1)) ::
                ("max_attempts",  SqlValue.int(3)) ::
                ("run_at_ms",     SqlValue.int64(1000i64)) ::
                ("last_error",    SqlValue.nullVal()) ::
                ("unique_key",    SqlValue.nullVal()) ::
                ("created_at_ms", SqlValue.int64(900i64)) ::
                ("updated_at_ms", SqlValue.int64(2000i64)) ::
                Nil
            );

            let res = DbError.runToResult(() ->
                Db.runMock(
                    (sql, _params) -> {
                        Ref.put(sql, capturedSql);
                        mockRow :: Nil
                    },
                    (_sql, _params) -> 0,
                    (_sql, _params) -> 0i64,
                    () -> JobStore.runWithPostgresDb(() -> JobStore.claimNext("emails", 2000i64))
                )
            );
            match res {
                case Ok(Some(job)) =>
                    assertEq(expected = 7i64, Job.id(job));
                    assertEq(expected = JobStatus.Running, Job.status(job));
                    assertEq(expected = 1, Job.attempts(job))
                case _ =>
                    Assert.fail("Expected claimed job from Postgres SKIP LOCKED query")
            };
            let sql = Ref.get(capturedSql);
            assertTrue(String.contains({substr = "FOR UPDATE SKIP LOCKED"}, sql));
            assertTrue(String.contains({substr = "RETURNING"}, sql))
        }
    }

    // =========================================================================
    // 5. PEM TLS Loading & Zero-Downtime Hot Certificate Reloading
    // =========================================================================

    def writePemKeyPair(cn: String, certFile: JFile, keyFile: JFile): Unit \ {Assert, IO} = {
        let tmpDir = System.getProperty("java.io.tmpdir");
        let p12File = new JFile(tmpDir, "weft-pem-gen-${cn}-${System.nanoTime()}.p12");
        let p12Path = p12File.getAbsolutePath();
        let pass = "weftgen123";
        let keytoolBin = "${System.getProperty("java.home")}/bin/keytool";
        let exitCode = region rc {
            let cmd: Array[String, rc] = Array#{
                keytoolBin, "-genkeypair", "-alias", "weft",
                "-keyalg", "RSA", "-keysize", "2048",
                "-storetype", "PKCS12",
                "-keystore", p12Path,
                "-storepass", pass,
                "-keypass", pass,
                "-validity", "1",
                "-dname", "CN=${cn}",
                "-ext", "SAN=IP:127.0.0.1,DNS:localhost"
            } @ rc;
            let proc = new ProcessBuilder(cmd).redirectErrorStream(true).start();
            proc.waitFor()
        };
        assertEq(expected = 0, exitCode);

        let ks = KeyStore.getInstance("PKCS12");
        let fis = new FileInputStream(p12Path);
        ks.load(fis, pass.toCharArray());
        fis.close();
        let cert = ks.getCertificate("weft");
        let keyObj = ks.getKey("weft", pass.toCharArray());
        let privKey: PrivateKey = unchecked_cast(keyObj as PrivateKey);

        let (certB64, keyB64): (String, String) = region rc {
            let enc = Base64.getMimeEncoder(64, Vector.toArray(rc, Body.utf8Bytes("\n")));
            let cb: String = enc.encodeToString(cert.getEncoded());
            let kb: String = enc.encodeToString(privKey.getEncoded());
            (cb, kb)
        };

        let certPem = "-----BEGIN CERTIFICATE-----\n${certB64}\n-----END CERTIFICATE-----\n";
        let keyPem = "-----BEGIN PRIVATE KEY-----\n${keyB64}\n-----END PRIVATE KEY-----\n";

        let cOut = new FileOutputStream(certFile);
        region rc { cOut.write(Vector.toArray(rc, Body.utf8Bytes(certPem))) };
        cOut.close();

        let kOut = new FileOutputStream(keyFile);
        region rc { kOut.write(Vector.toArray(rc, Body.utf8Bytes(keyPem))) };
        kOut.close();

        let _ = p12File.delete();
        ()
    }

    def buildClientTrustingPemCert(certFile: JFile): JHttpClient \ IO = {
        let cf = CertificateFactory.getInstance("X.509");
        let fis = new FileInputStream(certFile);
        let cert = cf.generateCertificate(fis);
        fis.close();
        let ks = KeyStore.getInstance("PKCS12");
        let nullStream: FileInputStream = unchecked_cast(null as FileInputStream);
        let emptyChars = "".toCharArray();
        ks.load(nullStream, emptyChars);
        ks.setCertificateEntry("trusted", cert);
        let tmf = TrustManagerFactory.getInstance(TrustManagerFactory.getDefaultAlgorithm());
        tmf.init(ks);
        let ssl = SSLContext.getInstance("TLS");
        region rc {
            let noKeys: Array[KeyManager, rc] = Array#{} @ rc;
            ssl.init(noKeys, tmf.getTrustManagers(), new SecureRandom())
        };
        JHttpClient.newBuilder().sslContext(ssl).build()
    }

    @Test
    def testLivePemTlsAndHotCertificateReload(): Unit \ {Assert, IO} = {
        // Missing PEM returns clean Err
        let missing = ServerConfig.local(0)
            |> ServerConfig.withTls(TlsConfig.pem("/nonexistent/cert.pem", "/nonexistent/key.pem"));
        match Server.start(missing, _ -> checked_ecast(Response.ok("never"))) {
            case Err(msg) => assertTrue(String.contains({substr = "TLS configuration error"}, msg))
            case Ok(h) =>
                ServerHandle.stop(0, h);
                Assert.fail("Expected TLS error for missing PEM")
        };

        let tmpDir = System.getProperty("java.io.tmpdir");
        let tag = "${System.nanoTime()}";
        let certFile = new JFile(tmpDir, "weft-live-cert-${tag}.pem");
        let keyFile = new JFile(tmpDir, "weft-live-key-${tag}.pem");
        let v1CertCopy = new JFile(tmpDir, "weft-v1-cert-${tag}.pem");
        let v2CertCopy = new JFile(tmpDir, "weft-v2-cert-${tag}.pem");
        let v2KeyCopy = new JFile(tmpDir, "weft-v2-key-${tag}.pem");

        writePemKeyPair("weft-cert-v1", certFile, keyFile);
        writePemKeyPair("weft-cert-v2", v2CertCopy, v2KeyCopy);
        // Save a copy of v1 cert for client trust verification
        let v1In = new FileInputStream(certFile);
        let v1Bytes = v1In.readAllBytes();
        v1In.close();
        let v1Out = new FileOutputStream(v1CertCopy);
        v1Out.write(v1Bytes);
        v1Out.close();

        let tlsCfg = TlsConfig.pem(certFile.getAbsolutePath(), keyFile.getAbsolutePath())
            |> TlsConfig.withAutoReload(50i64)
            |> TlsConfig.withLogReloadEvents(false);
        let srvCfg = ServerConfig.local(0) |> ServerConfig.withTls(tlsCfg);
        let app: App[IO] = _ -> checked_ecast(Response.text("hello pem tls"));

        match Server.start(srvCfg, app) {
            case Err(msg) =>
                let _ = certFile.delete();
                let _ = keyFile.delete();
                let _ = v1CertCopy.delete();
                let _ = v2CertCopy.delete();
                let _ = v2KeyCopy.delete();
                Assert.fail("Failed to start PEM HTTPS server: ${msg}")
            case Ok(handle) =>
                let baseUrl = ServerHandle.url(handle);
                let outcome = try {
                    // 1. Initial handshake serves cert-v1
                    let clientV1 = buildClientTrustingPemCert(v1CertCopy);
                    let req1 = JHttpRequest.newBuilder(URI.create("${baseUrl}/v1")).method("GET", JBodyPublishers.noBody()).build();
                    let resp1 = clientV1.send(req1, JBodyHandlers.ofString());
                    let b1: String = resp1.body();
                    assertEq(expected = 200, resp1.statusCode());
                    assertEq(expected = "hello pem tls", b1);

                    // 2. Corrupt PEM on disk -> fail-safe keeps serving last-known-good cert-v1!
                    let badOut = new FileOutputStream(certFile);
                    region rc { badOut.write(Vector.toArray(rc, Body.utf8Bytes("NOT A VALID PEM"))) };
                    badOut.close();
                    let _ = certFile.setLastModified(System.currentTimeMillis() + 2000i64);
                    Thread.sleep(80i64);

                    let clientV1Again = buildClientTrustingPemCert(v1CertCopy);
                    let reqBad = JHttpRequest.newBuilder(URI.create("${baseUrl}/still-v1")).method("GET", JBodyPublishers.noBody()).build();
                    let respBad = clientV1Again.send(reqBad, JBodyHandlers.ofString());
                    assertEq(expected = 200, respBad.statusCode());

                    // 3. Replace PEM files with cert-v2 -> new client trusting ONLY cert-v2 succeeds with zero restart!
                    let v2cIn = new FileInputStream(v2CertCopy);
                    let v2cBytes = v2cIn.readAllBytes();
                    v2cIn.close();
                    let cReplace = new FileOutputStream(certFile);
                    cReplace.write(v2cBytes);
                    cReplace.close();

                    let v2kIn = new FileInputStream(v2KeyCopy);
                    let v2kBytes = v2kIn.readAllBytes();
                    v2kIn.close();
                    let kReplace = new FileOutputStream(keyFile);
                    kReplace.write(v2kBytes);
                    kReplace.close();

                    let bumpTime = System.currentTimeMillis() + 5000i64;
                    let _ = certFile.setLastModified(bumpTime);
                    let _ = keyFile.setLastModified(bumpTime);
                    Thread.sleep(80i64);

                    let clientV2 = buildClientTrustingPemCert(v2CertCopy);
                    let req2 = JHttpRequest.newBuilder(URI.create("${baseUrl}/v2")).method("GET", JBodyPublishers.noBody()).build();
                    let resp2 = clientV2.send(req2, JBodyHandlers.ofString());
                    let b2: String = resp2.body();
                    assertEq(expected = 200, resp2.statusCode());
                    assertEq(expected = "hello pem tls", b2);
                    Ok(())
                } catch {
                    case ex: Exception => Err(ex.getMessage())
                };
                ServerHandle.stop(0, handle);
                let _ = certFile.delete();
                let _ = keyFile.delete();
                let _ = v1CertCopy.delete();
                let _ = v2CertCopy.delete();
                let _ = v2KeyCopy.delete();
                match outcome {
                    case Ok(())   => ()
                    case Err(msg) => Assert.fail("Live PEM/hot-reload TLS test failed: ${msg}")
                }
        }
    }

}
