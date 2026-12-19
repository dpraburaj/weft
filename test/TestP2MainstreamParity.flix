mod TestP2MainstreamParity {
    use Assert.assertEq
    use Assert.assertFalse
    use Assert.assertTrue
    use Time.Clock
    use Weft.App
    use Weft.Auth
    use Weft.Body
    use Weft.Cache
    use Weft.ClientRequest
    use Weft.ClientResponse
    use Weft.Crypto
    use Weft.Db
    use Weft.Db.Sqlite
    use Weft.Db.SqliteConfig
    use Weft.DbError
    use Weft.FromJson
    use Weft.Headers
    use Weft.HttpClient
    use Weft.HttpError
    use Weft.Json
    use Weft.Jwt
    use Weft.Method
    use Weft.Middleware
    use Weft.Migration
    use Weft.OAuth2
    use Weft.OpenApi
    use Weft.PubSub
    use Weft.Random
    use Weft.RateLimitConfig
    use Weft.RateLimitDecision
    use Weft.RateLimiter
    use Weft.Redis
    use Weft.Redis.RespValue
    use Weft.Req
    use Weft.Request
    use Weft.Response
    use Weft.Router
    use Weft.S3Storage
    use Weft.Server
    use Weft.ServerConfig
    use Weft.ServerHandle
    use Weft.Session
    use Weft.SessionConfig
    use Weft.SessionStore
    use Weft.Status
    use Weft.Storage
    use Weft.StorageError
    use Weft.StoredFile
    use Weft.TestClient
    use Weft.TestEffects
    use Weft.ToJson
    use Weft.WebSocket
    use Weft.WebSocket.WsMessage

    import java.util.Objects
    import java.io.BufferedInputStream
    import java.lang.CharSequence
    import java.lang.Exception
    import java.lang.{Object => JObject}
    import java.lang.Runnable
    import java.lang.Thread
    import java.math.BigInteger
    import java.net.ServerSocket
    import java.net.Socket
    import java.net.URI
    import java.net.http.{HttpClient => JHttpClient}
    import java.net.http.{WebSocket => JWebSocket}
    import java.net.http.{WebSocket$Listener => JWsListener}
    import java.security.KeyPairGenerator
    import java.security.interfaces.RSAPublicKey
    import java.util.concurrent.CompletableFuture
    import java.util.concurrent.CompletionStage
    import java.util.concurrent.ConcurrentHashMap
    import java.util.concurrent.CountDownLatch
    import java.util.concurrent.TimeUnit
    import java.util.concurrent.atomic.AtomicBoolean

    // =========================================================================
    // 1. Compiled Radix Trie Router Precedence & Scale
    // =========================================================================

    @Test
    def testCompiledRadixTrieRouterPrecedenceAndScale(): Unit \ Assert = {
        // Register 100 unrelated literal routes + param before literal to verify literal precedence
        let base = List.foldLeft((r, i) ->
            Router.get("/v1/resource-${i}/items", () -> "res-${i}", r),
            Router.empty(),
            List.range(0, 100)
        );
        let router = base
            |> Router.get("/users/:id", () -> "param:${Req.requireParam("id")}")
            |> Router.get("/users/me", () -> "literal:me")
            |> Router.post("/users/:userId", () -> "post:${Req.requireParam("userId")}")
            |> Router.get("/files/*rest", () -> "wild:${Req.requireParam("rest")}");

        let app = router |> Router.toApp |> Middleware.errorJson;

        assertEq(expected = "res-73", Response.body(TestClient.get("/v1/resource-73/items", app)));
        // Literal `/users/me` wins over `:id` even though registered after `:id`
        assertEq(expected = "literal:me", Response.body(TestClient.get("/users/me", app)));
        assertEq(expected = "param:42", Response.body(TestClient.get("/users/42", app)));
        assertEq(expected = "post:99", Response.body(TestClient.send(Request.post("/users/99"), app)));
        assertEq(expected = "wild:a/b/c.png", Response.body(TestClient.get("/files/a/b/c.png", app)));

        // HEAD fallback & 405 Method Not Allowed with Allow header
        let headRes = TestClient.send(Request.head("/users/me"), app);
        assertEq(expected = Status.ok(), Response.status(headRes));
        assertEq(expected = "", Response.body(headRes));

        let wrongMethod = TestClient.send(Request.delete("/users/42"), app);
        assertEq(expected = Status.methodNotAllowed(), Response.status(wrongMethod));
        let allow = Option.getWithDefault("", Response.header("Allow", wrongMethod));
        assertTrue(String.contains({substr = "GET"}, allow));
        assertTrue(String.contains({substr = "POST"}, allow))
    }

    // =========================================================================
    // 2. Migrations: Down / Rollback, Checksum Drift & Postgres $$ Dollar-Quoting
    // =========================================================================

    @Test
    def testMigrationsRollbackChecksumsAndDollarQuoting(): Unit \ {Assert, IO} = {
        // PostgreSQL $$ and $tag$ dollar-quoted function blocks stay intact when splitting statements
        let pgPlpgsql =
            "CREATE TABLE audit (id INT);" +
            "CREATE OR REPLACE FUNCTION touch_updated() RETURNS trigger AS $$ BEGIN NEW.updated_at := NOW(); RETURN NEW; END; $$ LANGUAGE plpgsql;" +
            "CREATE FUNCTION greet() RETURNS text AS $fn$ BEGIN RETURN 'hi; there'; END; $fn$ LANGUAGE plpgsql;";
        let stmts = Migration.splitStatements(pgPlpgsql);
        assertEq(expected = 3, List.length(stmts));
        match stmts {
            case s1 :: s2 :: s3 :: Nil =>
                assertEq(expected = "CREATE TABLE audit (id INT)", s1);
                assertTrue(String.contains({substr = "NEW.updated_at := NOW(); RETURN NEW;"}, s2));
                assertTrue(String.contains({substr = "'hi; there'"}, s3))
            case _ => Assert.fail("Expected 3 SQL statements")
        };

        // Reversible migrations, checksum verification, drift detection & rollback on SQLite
        let m1 = Migration.makeReversible(
            1,
            "create_widgets",
            "CREATE TABLE widgets (id INTEGER PRIMARY KEY, name TEXT NOT NULL)",
            "DROP TABLE widgets"
        );
        let m2 = Migration.makeReversible(
            2,
            "create_tags",
            "CREATE TABLE tags (id INTEGER PRIMARY KEY, label TEXT NOT NULL)",
            "DROP TABLE tags"
        );
        let allMigs = m1 :: m2 :: Nil;

        match Sqlite.open(SqliteConfig.inMemory()) {
            case Err(e) => Assert.fail(e)
            case Ok(db) =>
                let res = DbError.runToResult(() -> Sqlite.runWith(db, () -> {
                    assertEq(expected = 1 :: 2 :: Nil, Migration.pendingVersions(allMigs));
                    assertEq(expected = 1 :: 2 :: Nil, Migration.runAll(allMigs));
                    assertEq(expected = 1 :: 2 :: Nil, Migration.appliedVersions());
                    assertEq(expected = Nil, Migration.pendingVersions(allMigs));

                    // Clean checksums pass
                    assertEq(expected = Ok(()), Migration.verifyChecksums(allMigs));

                    // Edited SQL triggers checksum drift error!
                    let tamperedM1 = Migration.make(1, "create_widgets", "CREATE TABLE widgets (id INTEGER PRIMARY KEY)");
                    match Migration.verifyChecksums(tamperedM1 :: m2 :: Nil) {
                        case Err(drifts) =>
                            assertEq(expected = 1, List.length(drifts));
                            assertTrue(String.contains({substr = "checksum drift"}, Option.getWithDefault("", List.head(drifts))))
                        case Ok(()) => Assert.fail("Expected checksum drift detection")
                    };

                    // Rollback last (v2) drops `tags` and removes v2 from _weft_migrations
                    assertEq(expected = Some(2), Migration.rollbackLast(allMigs));
                    assertEq(expected = 1 :: Nil, Migration.appliedVersions());
                    assertEq(expected = 2 :: Nil, Migration.pendingVersions(allMigs));

                    // Re-apply v2, then rollbackTo(0) rolls back both v2 and v1
                    assertEq(expected = 2 :: Nil, Migration.runAll(allMigs));
                    assertEq(expected = 2 :: 1 :: Nil, Migration.rollbackTo(0, allMigs));
                    assertEq(expected = Nil, Migration.appliedVersions())
                }));
                Sqlite.close(db);
                assertTrue(Result.isOk(res))
        }
    }

    // =========================================================================
    // 3. Typed JSON Codecs (ToJson / FromJson) & OpenAPI 3.1 + Swagger UI
    // =========================================================================

    enum CreateTask {
        case CreateTask(String, Int32, Option[String])
    }

    instance ToJson[CreateTask] {
        pub def toJson(t: CreateTask): Json =
            let CreateTask.CreateTask(title, prio, note) = t;
            Json.obj(
                ("title",    ToJson.toJson(title)) ::
                ("priority", ToJson.toJson(prio)) ::
                ("note",     ToJson.toJson(note)) ::
                Nil
            )
    }

    instance FromJson[CreateTask] {
        pub def fromJson(j: Json): Result[String, CreateTask] =
            match (
                FromJson.field("title", j),
                FromJson.field("priority", j),
                FromJson.optionalField("note", j)
            ) {
                case (Ok(t), Ok(p), Ok(n)) => Ok(CreateTask.CreateTask(t, p, n))
                case (Err(e), _, _)        => Err(e)
                case (_, Err(e), _)        => Err(e)
                case (_, _, Err(e))        => Err(e)
            }
    }

    @Test
    def testTypedJsonCodecsAndOpenApi31SwaggerUi(): Unit \ Assert = {
        let taskSchema = OpenApi.objectSchema(
            ("title",    OpenApi.stringSchema(), true) ::
            ("priority", OpenApi.integerSchema(), true) ::
            ("note",     OpenApi.nullableSchema(OpenApi.stringSchema()), false) ::
            Nil
        );

        let apiRouter = Router.empty()
            |> Router.post("/api/tasks", () -> {
                let task: CreateTask = Req.requireTypedJson();
                ToJson.toResponseWithStatus(Status.created(), task)
            })
            |> Router.get("/api/tasks/:id", () -> Req.requireParam("id"));

        let spec = OpenApi.fromRouter("Tasks API", "1.0.0", apiRouter)
            |> OpenApi.withDescription("Weft typed API")
            |> OpenApi.withServer("https://api.example.com", "Production")
            |> OpenApi.withBearerSecurity
            |> OpenApi.withSchema("CreateTask", taskSchema)
            |> OpenApi.withOperation(
                "POST",
                "/api/tasks",
                OpenApi.operation("Create a task")
                    |> OpenApi.withTag("Tasks")
                    |> OpenApi.withBearerAuth
                    |> OpenApi.withJsonRequestBody(OpenApi.refSchema("CreateTask"), true)
                    |> OpenApi.withJsonResponse(201, "Created", OpenApi.refSchema("CreateTask"))
            );

        let app = apiRouter
            |> Router.merge(OpenApi.routes("/openapi.json", "/docs", spec))
            |> Router.toApp
            |> Middleware.errorJson;

        // 1. Valid typed JSON round-trip
        let inputJson = ToJson.encode(CreateTask.CreateTask("Ship P2", 1, Some("typed!")));
        let rCreated = TestClient.send(
            Request.post("/api/tasks")
                |> Request.withHeader("Content-Type", "application/json")
                |> Request.withBody(inputJson),
            app
        );
        assertEq(expected = Status.created(), Response.status(rCreated));
        match FromJson.decode(Response.body(rCreated)) {
            case Ok(CreateTask.CreateTask(t, p, n)) =>
                assertEq(expected = "Ship P2", t);
                assertEq(expected = 1, p);
                assertEq(expected = Some("typed!"), n)
            case Err(e) => Assert.fail("Expected valid CreateTask decode: ${e}")
        };

        // 2. Invalid typed payload -> 400 Bad Request
        let rBad = TestClient.send(
            Request.post("/api/tasks")
                |> Request.withHeader("Content-Type", "application/json")
                |> Request.withBody("{\"title\":\"Only title\"}"),
            app
        );
        assertEq(expected = Status.badRequest(), Response.status(rBad));

        // 3. OpenAPI 3.1 JSON spec & Swagger UI HTML
        let specRes = TestClient.get("/openapi.json", app);
        assertEq(expected = Status.ok(), Response.status(specRes));
        match Json.parse(Response.body(specRes)) {
            case Err(e) => Assert.fail("Invalid OpenAPI JSON: ${e}")
            case Ok(j) =>
                assertEq(expected = Some("3.1.0"), Option.flatMap(Json.asString, Json.getField("openapi", j)));
                let rawBody = Response.body(specRes);
                assertTrue(String.contains({substr = "\"/api/tasks/{id}\""}, rawBody));
                assertTrue(String.contains({substr = "\"#/components/schemas/CreateTask\""}, rawBody));
                assertTrue(String.contains({substr = "\"bearerAuth\""}, rawBody))
        };

        let docsRes = TestClient.get("/docs", app);
        assertEq(expected = Status.ok(), Response.status(docsRes));
        assertTrue(String.contains({substr = "SwaggerUIBundle"}, Response.body(docsRes)));
        assertTrue(String.contains({substr = "/openapi.json"}, Response.body(docsRes)))
    }

    // =========================================================================
    // 4. JWT (HS256, RS256, EdDSA), JWKS Caching + Rotation & OAuth2 PKCE
    // =========================================================================

    def unsignedBigIntBytes(bi: BigInteger): Vector[Int8] \ IO = {
        let raw = unsafe Read[Global] as IO { Array.toVector(bi.toByteArray()) };
        // Strip leading sign byte 0x00 if present per RFC 7518 JWK base64urlUInt encoding
        if (Vector.length(raw) > 1 and Vector.get(0, raw) == 0i8)
            Vector.slice({start = 1}, {end = Vector.length(raw)}, raw)
        else
            raw
    }

    @Test
    def testJwtHs256Rs256EdDsaJwksRotationAndOAuth2Pkce(): Unit \ {Assert, IO} = {
        let nowMs = 1700000000000i64;
        let nowSec = nowMs / 1000i64;
        let baseClaims = Jwt.claims()
            |> Jwt.withSubject("user-42")
            |> Jwt.withIssuer("https://auth.example.com")
            |> Jwt.withAudience("weft-api")
            |> Jwt.withExpiresAt(nowSec + 600i64)
            |> Jwt.withClaim("name", Json.str("Ada"))
            |> Jwt.withClaim("roles", Json.arr(Json.str("admin") :: Nil));
        let validation = Jwt.defaultValidation()
            |> Jwt.withExpectedIssuer("https://auth.example.com")
            |> Jwt.withExpectedAudience("weft-api");

        // 1. HS256 sign, verify, reject wrong secret / expired / alg confusion, and Middleware.jwtHs256Auth
        let hsTok = Jwt.signHs256("super-jwt-secret", baseClaims);
        run {
            assertTrue(Result.isOk(Jwt.verifyHs256("super-jwt-secret", validation, hsTok)));
            assertTrue(Result.isErr(Jwt.verifyHs256("wrong-secret", validation, hsTok)));
            let expiredTok = Jwt.signHs256("super-jwt-secret", Jwt.withExpiresAt(nowSec - 100i64, baseClaims));
            assertTrue(Result.isErr(Jwt.verifyHs256("super-jwt-secret", validation, expiredTok)));

            let authRouter: Router[Auth] =
                Router.empty() |> Router.get("/me", () -> Auth.userName());
            let protectedRoutes: Router[{Req, HttpError, Clock}] =
                Router.withMiddleware(
                    h -> Middleware.jwtHs256Auth("super-jwt-secret", validation, Jwt.toPrincipal, h),
                    authRouter
                );
            let protectedApp: App[Clock] =
                Middleware.errorJson(Router.toApp(protectedRoutes));
            let rOk = protectedApp(Request.get("/me") |> Request.withBearer(hsTok));
            assertEq(expected = Status.ok(), Response.status(rOk));
            assertEq(expected = "Ada", Response.body(rOk));
            let rUnauth = protectedApp(Request.get("/me") |> Request.withBearer("invalid.jwt.token"));
            assertEq(expected = Status.unauthorized(), Response.status(rUnauth))
        } with TestEffects.runFixedClock(nowMs);

        // 2. EdDSA (Ed25519) sign & verify
        let edGen = KeyPairGenerator.getInstance("Ed25519");
        let edKp = edGen.generateKeyPair();
        match Jwt.signEdDsa(edKp.getPrivate(), Some("ed-1"), baseClaims) {
            case Err(e) => Assert.fail(e)
            case Ok(edTok) =>
                TestEffects.runFixedClock(nowMs, () ->
                    assertTrue(Result.isOk(Jwt.verifyEdDsa(edKp.getPublic(), validation, edTok)))
                )
        };

        // 3. RS256 + JWKS caching + automatic refetch on key rotation (`kid-1` -> `kid-2`)!
        let rsaGen = KeyPairGenerator.getInstance("RSA");
        rsaGen.initialize(2048);
        let kp1 = rsaGen.generateKeyPair();
        let kp2 = rsaGen.generateKeyPair();
        let pub1: RSAPublicKey = unchecked_cast(kp1.getPublic() as RSAPublicKey);
        let pub2: RSAPublicKey = unchecked_cast(kp2.getPublic() as RSAPublicKey);

        let jwk1 = Json.obj(
            ("kty", Json.str("RSA")) ::
            ("kid", Json.str("kid-1")) ::
            ("n",   Json.str(Crypto.base64UrlEncode(unsignedBigIntBytes(pub1.getModulus())))) ::
            ("e",   Json.str(Crypto.base64UrlEncode(unsignedBigIntBytes(pub1.getPublicExponent())))) ::
            Nil
        );
        let jwk2 = Json.obj(
            ("kty", Json.str("RSA")) ::
            ("kid", Json.str("kid-2")) ::
            ("n",   Json.str(Crypto.base64UrlEncode(unsignedBigIntBytes(pub2.getModulus())))) ::
            ("e",   Json.str(Crypto.base64UrlEncode(unsignedBigIntBytes(pub2.getPublicExponent())))) ::
            Nil
        );
        let tok1 = Result.getWithDefault("", Jwt.signRs256(kp1.getPrivate(), Some("kid-1"), baseClaims));
        let tok2 = Result.getWithDefault("", Jwt.signRs256(kp2.getPrivate(), Some("kid-2"), baseClaims));

        let jwksStage: Ref[Int32, Global] = unsafe Write[Global] as IO { Ref.fresh(Global, 1) };
        let (_, sentReqs) = run {
            let jwksUrl = "https://auth.example.com/.well-known/jwks.json";
            // First verification fetches JWKS (call #1)
            assertTrue(Result.isOk(Jwt.verifyWithJwksUrl(jwksUrl, 60000i64, validation, tok1)));
            // Second verification hits Cache (0 extra HTTP calls!)
            assertTrue(Result.isOk(Jwt.verifyWithJwksUrl(jwksUrl, 60000i64, validation, tok1)));
            // Rotate remote JWKS to include kid-2 -> unknown kid triggers automatic refresh (call #2)
            unsafe Write[Global] as IO { Ref.put(2, jwksStage) };
            assertTrue(Result.isOk(Jwt.verifyWithJwksUrl(jwksUrl, 60000i64, validation, tok2)))
        } with HttpClient.runRecording(_req -> {
            let stage = unsafe Read[Global] { Ref.get(jwksStage) };
            let body = if (stage == 1)
                Json.encode(Json.obj(("keys", Json.arr(jwk1 :: Nil)) :: Nil))
            else
                Json.encode(Json.obj(("keys", Json.arr(jwk1 :: jwk2 :: Nil)) :: Nil));
            Ok(ClientResponse.make(200, Headers.empty(), Body.text(body)))
        })
          with Cache.runPure
          with TestEffects.runFixedClock(nowMs);
        assertEq(expected = 2, List.length(sentReqs));

        // 4. OAuth2 / OIDC PKCE flow (pure deterministic test!)
        let oauthCfg = OAuth2.github("gh-client", "gh-secret", "https://app.example.com/auth/cb");
        let (authUrl, state, pkce) = Random.runDeterministic(555i64, () -> OAuth2.startAuth(oauthCfg));
        assertTrue(String.contains({substr = "code_challenge_method=S256"}, authUrl));
        assertTrue(String.contains({substr = "client_id=gh-client"}, authUrl));
        assertEq(
            expected = Crypto.base64UrlEncode(Crypto.sha256(Body.utf8Bytes(OAuth2.pkceVerifier(pkce)))),
            OAuth2.pkceChallenge(pkce)
        );
        assertTrue(OAuth2.verifyState(state, state));
        assertFalse(OAuth2.verifyState(state, "forged-state"));

        let ((tokRes, userRes), oauthReqs) = run {
            let t = OAuth2.exchangeCode(oauthCfg, "code-xyz", Some(OAuth2.pkceVerifier(pkce)));
            let u = match t {
                case Ok(tok) => OAuth2.fetchUserInfo(oauthCfg, OAuth2.accessToken(tok))
                case Err(e)  => Err(e)
            };
            (t, u)
        } with HttpClient.runRecording(req ->
            if (String.contains({substr = "access_token"}, ClientRequest.url(req)))
                Ok(ClientResponse.make(200, Headers.empty(), Body.text("{\"access_token\":\"gho_123\",\"token_type\":\"bearer\"}")))
            else
                Ok(ClientResponse.make(200, Headers.empty(), Body.text("{\"id\":7,\"login\":\"octocat\"}")))
        );
        assertTrue(Result.isOk(tokRes));
        assertTrue(Result.isOk(userRes));
        assertEq(expected = 2, List.length(oauthReqs))
    }

    // =========================================================================
    // 5. PubSub & WebSockets (In-Process Harness + Live Undertow Upgrade)
    // =========================================================================

    @Test
    def testPubSubAndWebSocketsInProcessAndLiveUndertow(): Unit \ {Assert, IO} = {
        // 1. Pure PubSub recording
        let (_, recorded) = PubSub.runPureRecording(() -> {
            let _ = PubSub.publish("room:1", "hello");
            let _ = PubSub.publish("room:1", "world");
            ()
        });
        assertEq(expected = ("room:1", "hello") :: ("room:1", "world") :: Nil, recorded);

        // 2. Concurrent InMemoryPubSub + In-process WebSocket harness
        let broker = PubSub.makeInMemory();
        let wsRouter = WebSocket.empty()
            |> WebSocket.route(
                "/ws/chat/:room",
                WebSocket.onMessage((sess, msg) -> match msg {
                    case WsMessage.Text(txt) =>
                        let room = Option.getWithDefault("general", WebSocket.param("room", sess));
                        let _ = PubSub.publishTo(broker, "chat:${room}", "${room}:${txt}");
                        WebSocket.sendText("echo:${room}:${txt}", sess)
                    case _ => ()
                }) |> WebSocket.withOnOpen(sess -> {
                    let room = Option.getWithDefault("general", WebSocket.param("room", sess));
                    WebSocket.sendText("joined:${room}", sess)
                })
            );

        let brokerMsgs = unsafe Write[Global] as IO { Ref.fresh(Global, Nil) };
        let subId = PubSub.subscribe(broker, "chat:lobby", m ->
            unsafe { Read[Global], Write[Global] } as IO { Ref.transform(xs -> m :: xs, brokerMsgs) }
        );
        let exchanged = WebSocket.testExchange(wsRouter, "/ws/chat/lobby", WsMessage.Text("hi") :: Nil);
        assertEq(expected = Some(WsMessage.Text("joined:lobby") :: WsMessage.Text("echo:lobby:hi") :: Nil), exchanged);
        assertEq(expected = "lobby:hi" :: Nil, unsafe Read[Global] as IO { Ref.get(brokerMsgs) });
        PubSub.unsubscribe(broker, "chat:lobby", subId);

        // 3. Live Undertow WebSocket server + JDK 21 WebSocket client over loopback TCP!
        let httpApp: App[IO] = _ -> checked_ecast(Response.text("http-ok"));
        match Server.startWithWebSockets(ServerConfig.local(0), wsRouter, httpApp) {
            case Err(e) => Assert.fail("Failed to start WebSocket server: ${e}")
            case Ok(handle) =>
                let port = ServerHandle.port(handle);
                let received = unsafe Write[Global] as IO { Ref.fresh(Global, Nil) };
                let gotTwo = new CountDownLatch(2);
                let outcome = try {
                    let client = JHttpClient.newHttpClient();
                    let listener = new JWsListener {
                        def onText(_this: JWsListener, ws: JWebSocket, data: CharSequence, _last: Bool): CompletionStage[JObject] \ IO = {
                            let text = data.toString();
                            unsafe { Read[Global], Write[Global] } as IO { Ref.transform(xs -> text :: xs, received) };
                            gotTwo.countDown();
                            let _ = ws.request(1i64);
                            let done: CompletableFuture[JObject] = CompletableFuture.completedFuture(unchecked_cast(null as JObject));
                            checked_cast(done)
                        }
                    };
                    let wsBuilder = client.newWebSocketBuilder();
                    let wsFuture = wsBuilder.buildAsync(URI.create("ws://127.0.0.1:${port}/ws/chat/live"), listener);
                    let ws: JWebSocket = wsFuture.get(5i64, TimeUnit.SECONDS);
                    let _ = ws.sendText("ping-ws", true).get(5i64, TimeUnit.SECONDS);
                    let ok = gotTwo.await(5i64, TimeUnit.SECONDS);
                    let _ = ws.sendClose(1000, "done").get(5i64, TimeUnit.SECONDS);
                    assertTrue(ok);
                    let msgs = List.reverse(unsafe Read[Global] as IO { Ref.get(received) });
                    assertEq(expected = "joined:live" :: "echo:live:ping-ws" :: Nil, msgs);
                    Ok(())
                } catch {
                    case ex: Exception => Err(ex.getMessage())
                };
                ServerHandle.stop(0, handle);
                match outcome {
                    case Ok(())   => ()
                    case Err(msg) => Assert.fail("Live WebSocket test failed: ${msg}")
                }
        }
    }

    // =========================================================================
    // 6. S3-Compatible SigV4 Storage & Presigned URLs
    // =========================================================================

    @Test
    def testS3StorageSigV4AndPresignedUrls(): Unit \ Assert = {
        let cfg = S3Storage.r2("acct123", "my-bucket", "AKIA_TEST", "SECRET_TEST");
        let fixedMs = 1700000000000i64;

        // 1. Presigned GET & PUT URLs contain AWS4-HMAC-SHA256 query parameters
        let getUrl = S3Storage.presignUrl(cfg, Method.Get, "avatars/u1.png", 900i64, fixedMs);
        let putUrl = S3Storage.presignUrl(cfg, Method.Put, "avatars/u1.png", 300i64, fixedMs);
        assertTrue(String.startsWith({prefix = "https://acct123.r2.cloudflarestorage.com/my-bucket/avatars/u1.png?"}, getUrl));
        assertTrue(String.contains({substr = "X-Amz-Algorithm=AWS4-HMAC-SHA256"}, getUrl));
        assertTrue(String.contains({substr = "X-Amz-Expires=900"}, getUrl));
        assertTrue(String.contains({substr = "X-Amz-Signature="}, getUrl));
        assertTrue(String.contains({substr = "X-Amz-Expires=300"}, putUrl));
        assertFalse(getUrl == putUrl);

        // 2. Full Storage effect over S3 SigV4 + ListObjectsV2 XML parsing (100% pure!)
        let listXml =
            "<ListBucketResult>" +
            "<Contents><Key>docs/a.txt</Key><Size>12</Size></Contents>" +
            "<Contents><Key>docs/b.txt</Key><Size>34</Size></Contents>" +
            "</ListBucketResult>";

        let (storageRes, reqs) = run {
            StorageError.runToResult(() -> {
                Storage.putText("docs/a.txt", "hello-s3");
                let txt = Storage.getText("docs/a.txt");
                assertEq(expected = "hello-s3", txt);
                assertTrue(Storage.exists("docs/a.txt"));
                let listed = Storage.list("docs");
                assertEq(expected = 2, List.length(listed));
                assertTrue(Storage.delete("docs/a.txt"))
            })
        } with S3Storage.runWithS3(cfg)
          with HttpClient.runRecording(req -> {
              // Every single S3 request must carry valid SigV4 Authorization & x-amz-date headers
              let auth = Option.getWithDefault("", Headers.get("Authorization", ClientRequest.headers(req)));
              let amzDate = Option.getWithDefault("", Headers.get("x-amz-date", ClientRequest.headers(req)));
              if (not String.startsWith({prefix = "AWS4-HMAC-SHA256 Credential=AKIA_TEST/"}, auth) or String.isEmpty(amzDate))
                  Err("Missing SigV4 headers")
              else match ClientRequest.method(req) {
                  case Method.Put    => Ok(ClientResponse.make(200, Headers.empty(), Body.empty()))
                  case Method.Delete => Ok(ClientResponse.make(204, Headers.empty(), Body.empty()))
                  case Method.Head   => Ok(ClientResponse.make(200, Headers.empty() |> Headers.set("Content-Length", "8"), Body.empty()))
                  case Method.Get =>
                      if (String.contains({substr = "list-type=2"}, ClientRequest.url(req)))
                          Ok(ClientResponse.make(200, Headers.empty(), Body.text(listXml)))
                      else
                          Ok(ClientResponse.make(200, Headers.empty(), Body.text("hello-s3")))
                  case _ => Ok(ClientResponse.make(405, Headers.empty(), Body.empty()))
              }
          })
          with TestEffects.runFixedClock(fixedMs);

        assertTrue(Result.isOk(storageRes));
        assertEq(expected = 5, List.length(reqs))
    }

    // =========================================================================
    // 7. Redis/Valkey RESP2 Protocol & Live Pooled TCP Cache/Session/RateLimit/PubSub
    // =========================================================================

    def startMockRedisServer(): (ServerSocket, AtomicBoolean) \ IO = {
        let ss = new ServerSocket(0);
        let running = new AtomicBoolean(true);
        let kv: ConcurrentHashMap[String, String] = new ConcurrentHashMap();
        let _ = Thread.ofVirtual().start(new Runnable {
            def $run(_r: Runnable): Unit \ IO = {
                def acceptLoop(): Unit \ IO =
                    if (running.get()) {
                        try {
                            let sock = ss.accept();
                            let _ = Thread.ofVirtual().start(new Runnable {
                                def $run(_c: Runnable): Unit \ IO =
                                    handleMockRedisClient(sock, kv)
                            });
                            acceptLoop()
                        } catch {
                            case _: Exception => ()
                        }
                    } else ();
                acceptLoop()
            }
        });
        (ss, running)
    }

    def handleMockRedisClient(sock: Socket, kv: ConcurrentHashMap[String, String]): Unit \ IO = {
        try {
            let bin = new BufferedInputStream(sock.getInputStream());
            let out = sock.getOutputStream();
            def sendRaw(s: String): Unit \ IO = {
                region rc { out.write(Vector.toArray(rc, Body.utf8Bytes(s))) };
                out.flush()
            };
            def sendBulk(s: String): Unit \ IO = {
                let bs = Body.utf8Bytes(s);
                sendRaw("$${Vector.length(bs)}\r\n");
                region rc { out.write(Vector.toArray(rc, bs)) };
                sendRaw("\r\n")
            };
            def loop(): Unit \ IO =
                match Redis.readResp(bin) {
                    case Err(_) => ()
                    case Ok(RespValue.Array(items)) =>
                        let args = List.filterMap(v -> match v {
                            case RespValue.BulkString(s)   => Some(s)
                            case RespValue.SimpleString(s) => Some(s)
                            case _                         => None
                        }, items);
                        match args {
                            case cmd :: rest =>
                                let up = String.toUpperCase(cmd);
                                if (up == "PING") {
                                    sendRaw("+PONG\r\n")
                                } else if (up == "GET") {
                                    let k = Option.getWithDefault("", List.head(rest));
                                    let v = kv.get(k);
                                    if (Objects.isNull(v)) sendRaw("$-1\r\n") else sendBulk(v)
                                } else if (up == "SET") {
                                    match rest {
                                        case k :: v :: tail =>
                                            let isNx = List.exists(t -> String.toUpperCase(t) == "NX", tail);
                                            if (isNx) {
                                                let prev = kv.putIfAbsent(k, v);
                                                if (Objects.isNull(prev)) sendRaw("+OK\r\n") else sendRaw("$-1\r\n")
                                            } else {
                                                let _ = kv.put(k, v);
                                                sendRaw("+OK\r\n")
                                            }
                                        case _ => sendRaw("-ERR bad SET\r\n")
                                    }
                                } else if (up == "DEL") {
                                    let k = Option.getWithDefault("", List.head(rest));
                                    let removed = kv.remove(k);
                                    sendRaw(if (Objects.isNull(removed)) ":0\r\n" else ":1\r\n")
                                } else if (up == "INCR") {
                                    let k = Option.getWithDefault("", List.head(rest));
                                    let cur = kv.get(k);
                                    let next = (if (Objects.isNull(cur)) 0i64 else Option.getWithDefault(0i64, Int64.fromString(cur))) + 1i64;
                                    let _ = kv.put(k, "${next}");
                                    sendRaw(":${next}\r\n")
                                } else if (up == "PEXPIRE") {
                                    sendRaw(":1\r\n")
                                } else if (up == "PTTL") {
                                    sendRaw(":5000\r\n")
                                } else if (up == "PUBLISH") {
                                    sendRaw(":3\r\n")
                                } else if (up == "EVAL") {
                                    // Simulate unlock script: EVAL script 1 key owner
                                    match rest {
                                        case _ :: "1" :: k :: owner :: Nil =>
                                            let cur = kv.get(k);
                                            if (not Objects.isNull(cur) and cur == owner) {
                                                let _ = kv.remove(k);
                                                sendRaw(":1\r\n")
                                            } else {
                                                sendRaw(":0\r\n")
                                            }
                                        case _ => sendRaw(":0\r\n")
                                    }
                                } else {
                                    sendRaw("+OK\r\n")
                                };
                                loop()
                            case Nil => ()
                        }
                    case Ok(_) => ()
                };
            loop();
            sock.close()
        } catch {
            case _: Exception => try { sock.close() } catch { case _: Exception => () }
        }
    }

    @Test
    def testRedisUrlRespCodecAndLivePooledBackends(): Unit \ {Assert, IO} = {
        // 1. URL parsing & UTF-8 byte-accurate RESP2 command encoding
        assertTrue(Result.isOk(Redis.fromUrl("rediss://alice:s3cr3t@redis.internal:6380/2")));
        assertTrue(Result.isErr(Redis.fromUrl("http://not-redis")));
        let encoded = Body.utf8String(Redis.encodeCommand("SET" :: "k" :: "café" :: Nil));
        // "café" is 5 UTF-8 bytes (c, a, f, 0xC3, 0xA9)
        assertEq(expected = "*3\r\n$3\r\nSET\r\n$1\r\nk\r\n$5\r\ncafé\r\n", encoded);

        // 2. Live pooled TCP Redis client discharging Cache, SessionStore, RateLimiter, and PubSub!
        let (mockServer, running) = startMockRedisServer();
        let port = mockServer.getLocalPort();
        match Redis.open(Redis.local(port)) {
            case Err(e) =>
                running.set(false);
                try { mockServer.close() } catch { case _: Exception => () };
                Assert.fail("Failed to connect to mock Redis: ${e}")
            case Ok(redis) =>
                assertEq(expected = Ok(()), Redis.ping(redis));

                // Cache + atomic distributed locks
                run {
                    Cache.put("greeting", "hello-redis", 60000i64);
                    assertEq(expected = Some("hello-redis"), Cache.get("greeting"));
                    assertTrue(Cache.tryLock("job-lock", "node-1", 30000i64));
                    assertFalse(Cache.tryLock("job-lock", "node-2", 30000i64));
                    assertFalse(Cache.unlock("job-lock", "node-2"));
                    assertTrue(Cache.unlock("job-lock", "node-1"));
                    assertTrue(Cache.tryLock("job-lock", "node-2", 30000i64));
                    Cache.forget("greeting");
                    assertEq(expected = None, Cache.get("greeting"))
                } with Redis.runCache(redis, "testapp")
                  with TestEffects.runFixedClock(10000i64);

                // SessionStore over Redis
                let sessCfg = SessionConfig.default("redis-sess-secret") |> SessionConfig.withTtlSeconds(3600);
                let sessApp = Router.empty()
                    |> Router.post("/set", () -> { Session.put("k", "from-redis"); "ok" })
                    |> Router.get("/get", () -> Session.getOrDefault("k", "miss"))
                    |> Router.toApp
                    |> Middleware.errorJson
                    |> Middleware.session(sessCfg);
                run {
                    let r1 = TestClient.send(Request.post("/set"), sessApp);
                    let setCookie = Option.getWithDefault("", Response.header("Set-Cookie", r1));
                    let cookiePart = match String.indexOfLeft({substr = ";"}, setCookie) {
                        case Some(i) => String.sliceLeft({end = i}, setCookie)
                        case None    => setCookie
                    };
                    let cookieVal = match String.indexOfLeft({substr = "="}, cookiePart) {
                        case Some(i) => String.sliceRight({start = i + 1}, cookiePart)
                        case None    => ""
                    };
                    let r2 = TestClient.send(Request.get("/get") |> Request.withCookie("weft_session", cookieVal), sessApp);
                    assertEq(expected = "from-redis", Response.body(r2))
                } with Redis.runSessionStore(redis, "testapp")
                  with Random.runDeterministic(7i64)
                  with TestEffects.runFixedClock(10000i64);

                // RateLimiter over Redis
                run {
                    let rlCfg = RateLimitConfig.make(2, 10000i64);
                    let d1 = RateLimiter.check(rlCfg, "ip-1");
                    let d2 = RateLimiter.check(rlCfg, "ip-1");
                    let d3 = RateLimiter.check(rlCfg, "ip-1");
                    assertTrue(RateLimitDecision.isAllowed(d1));
                    assertEq(expected = 1, RateLimitDecision.remaining(d1));
                    assertTrue(RateLimitDecision.isAllowed(d2));
                    assertEq(expected = 0, RateLimitDecision.remaining(d2));
                    assertTrue(RateLimitDecision.isBlocked(d3));
                    RateLimiter.clear(rlCfg, "ip-1");
                    assertTrue(RateLimitDecision.isAllowed(RateLimiter.check(rlCfg, "ip-1")))
                } with Redis.runRateLimiter(redis, "testapp")
                  with TestEffects.runFixedClock(10000i64);

                // PubSub over Redis
                let delivered = Redis.runPubSub(redis, () -> PubSub.publish("events", "order.paid"));
                assertEq(expected = 3, delivered);

                Redis.close(redis);
                running.set(false);
                try { mockServer.close() } catch { case _: Exception => () }
        }
    }

}
