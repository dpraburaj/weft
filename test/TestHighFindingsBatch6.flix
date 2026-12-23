mod TestHighFindingsBatch6 {
    use Assert.assertEq
    use Assert.assertFalse
    use Assert.assertTrue
    use Weft.App
    use Weft.Behavior
    use Weft.BehaviorRunner
    use Weft.BehaviorUi
    use Weft.Csrf
    use Weft.Endpoint
    use Util.Json
    use Util.Json.Json.{JObject, JString}
    use Util.Json.ToJson
    use Weft.Middleware
    use Weft.Random
    use Weft.Req
    use Weft.Request
    use Weft.Response
    use Weft.Router
    use Weft.Session
    use Weft.SessionStore
    use Weft.Status
    use Weft.TestAssert
    use Weft.TestClient
    use Weft.TestEffects
    use Weft.TestSession
    use Weft.View

    import java.io.{File => JFile}
    import java.lang.IllegalStateException
    import java.lang.RuntimeException
    import java.lang.System
    import java.lang.Throwable
    import java.util.Objects

    def assertFailsAssert(f: Unit -> Unit \ ef + Assert): Unit \ ef + Assert = {
        let failed = run {
            f();
            false
        } with handler Assert {
            def assert(cond, _msg, k) =
                if (cond) k()
                else true
        };
        assertTrue(failed)
    }

    def cleanupDir(dir: String): Unit \ IO = {
        let d = new JFile(dir);
        let files = d.listFiles();
        if (not Objects.isNull(files)) {
            unsafe Read[Global] as IO {
                Array.forEach(f -> { let _ = f.delete(); () }, files)
            }
        } else ();
        let _ = d.delete();
        ()
    }

    @Test
    def testBehaviorModeValidationAndIsPassing(): Unit \ {IO, Assert} = {
        assertEq(expected = Ok("both"), Behavior.parseMode(""));
        assertEq(expected = Ok("both"), Behavior.parseMode("  BOTH "));
        assertEq(expected = Ok("pure"), Behavior.parseMode("pure"));
        assertEq(expected = Ok("real"), Behavior.parseMode("Real"));
        assertTrue(Result.isErr(Behavior.parseMode("sqlite")));
        assertTrue(Result.isErr(Behavior.parseMode("all")));

        // A BehaviorRecord where neither backend ran MUST NOT be passing
        let unrunRec = {
            id = "unrun", area = "A", persona = "P", title = "T",
            pureRan = false, purePassed = false, pureMs = 0i64,
            realRan = false, realPassed = false, realMs = 0i64,
            steps = Nil, updatedAtMs = 0i64
        };
        assertFalse(Behavior.isPassing(unrunRec));
        assertTrue(Behavior.isPassing({ pureRan = true, purePassed = true | unrunRec }));
        assertFalse(Behavior.isPassing({ pureRan = true, purePassed = false | unrunRec }));

        // BehaviorRunner.executeWithMode and recordWithMode fail loudly on invalid mode
        let tmpDir = "${System.getProperty("java.io.tmpdir")}/weft-batch6-mode-${System.nanoTime()}";
        let dummyApp: App[IO] = _ -> checked_ecast(Response.text("ok"));
        let runner = BehaviorRunner.make(
            sc -> sc({ backend = BehaviorRunner.Backend.Pure, nowMs = 0i64 }, dummyApp),
            sc -> sc({ backend = BehaviorRunner.Backend.Real, nowMs = 0i64 }, dummyApp)
        ) |> BehaviorRunner.withDir(tmpDir);

        assertFailsAssert(() -> BehaviorRunner.executeWithMode("sqlite", (_, _) -> (), runner));
        assertFailsAssert(() -> BehaviorRunner.recordWithMode("typo", "Area", "User", "Title", (_, _) -> (), runner));
        // Must NOT have written a fake green record on invalid mode
        assertEq(expected = 0, List.length(Behavior.loadAll(tmpDir)));
        cleanupDir(tmpDir)
    }

    @Test
    def testBehaviorRunnerBridgePureAppNoDeadlockOnEarlyExit(): Unit \ {IO, Assert} = {
        // 1. runPureEnv returns immediately without calling `serve` -> must throw instead of hanging
        let threwEarlyExit = try {
            BehaviorRunner.bridgePureApp(_serve -> (), 0i64, (_ctx, app) -> {
                let _ = app(Request.get("/"));
                ()
            });
            false
        } catch {
            case _: IllegalStateException => true
        };
        assertTrue(threwEarlyExit);

        // 2. runPureEnv throws before calling `serve` -> propagates original exception without hanging
        let threwInitErr = try {
            BehaviorRunner.bridgePureApp(_serve -> {
                if (System.currentTimeMillis() >= 0i64) throw new RuntimeException("env init boom") else ()
            }, 0i64, (_ctx, app) -> {
                let _ = app(Request.get("/"));
                ()
            });
            false
        } catch {
            case ex: RuntimeException => ex.getMessage() == "env init boom"
        };
        assertTrue(threwInitErr)
    }

    @Test
    def testBehaviorPayloadRedactionAndBehaviorUiGuard(): Unit \ {IO, Assert} = {
        let tmpDir = "${System.getProperty("java.io.tmpdir")}/weft-batch6-redact-${System.nanoTime()}";
        let router: Router[{}] = Router.empty()
            |> Router.post("/auth/form", () -> Response.text("form-ok"))
            |> Router.post("/auth/json", () -> Response.jsonString("{\"access_token\":\"jwt_live_999\",\"status\":\"ok\"}"))
            |> Router.get("/public", () -> Response.text("public-ok"));
        let innerApp: App[{}] = Router.toApp(router) |> Middleware.errorJson;
        let ioApp: App[IO] = req -> checked_ecast(innerApp(req));

        Behavior.recordInDir(tmpDir, true, "Auth", "Customer", "Login secrets are redacted", ioApp, app -> region rc {
            let s = TestSession.make(rc);
            let r1 = TestSession.postForm(
                "/auth/form?api_key=q_secret_1&page=2",
                ("api_key", "sk_live_form_123") :: ("password", "pw_super_9") :: ("email", "ada@example.com") :: Nil,
                app,
                s
            );
            TestAssert.ok(r1);
            let r2 = TestSession.postJson(
                "/auth/json",
                JObject(Map#{
                    "token"         => JString("tok_secret_456"),
                    "client_secret" => JString("cs_secret_789"),
                    "otp"           => JString("654321"),
                    "sku"           => JString("DAC-1")
                }),
                app,
                s
            );
            TestAssert.ok(r2)
        });

        let loaded = Behavior.loadAll(tmpDir);
        assertEq(expected = 1, List.length(loaded));
        let persistedJson = Json.toCompactString(Behavior.reportJson("Demo", loaded));
        // Secrets MUST be redacted from persisted behavior records
        assertFalse(String.contains({substr = "q_secret_1"}, persistedJson));
        assertFalse(String.contains({substr = "sk_live_form_123"}, persistedJson));
        assertFalse(String.contains({substr = "pw_super_9"}, persistedJson));
        assertFalse(String.contains({substr = "tok_secret_456"}, persistedJson));
        assertFalse(String.contains({substr = "cs_secret_789"}, persistedJson));
        assertFalse(String.contains({substr = "654321"}, persistedJson));
        assertFalse(String.contains({substr = "jwt_live_999"}, persistedJson));
        // Non-sensitive fields remain readable
        assertTrue(String.contains({substr = "ada"}, persistedJson));
        assertTrue(String.contains({substr = "DAC-1"}, persistedJson));
        assertTrue(String.contains({substr = "page=2"}, persistedJson));
        assertTrue(String.contains({substr = "[REDACTED]"}, persistedJson));

        // Guarded BehaviorUi protects portal & docs routes without blocking inner app
        let ep = Endpoint.get("/public") |> Endpoint.summary("Public");
        let ui = BehaviorUi.make("Demo", "1.0.0")
            |> BehaviorUi.withBehaviorsDir(tmpDir)
            |> BehaviorUi.withBasePath("//evil.example/_beh")
            |> BehaviorUi.withEndpoints(Endpoint.meta(ep) :: Nil)
            |> BehaviorUi.withBearerToken("portal-secret-token");
        let served = BehaviorUi.serve(ui, innerApp);

        // Protocol-relative basePath normalized to single leading `/`
        assertEq(expected = 401, Response.statusCode(served(Request.get("/evil.example/_beh"))));
        assertEq(expected = 401, Response.statusCode(served(Request.get("/evil.example/_beh/report.json"))));
        assertEq(expected = 401, Response.statusCode(served(Request.get("/evil.example/_beh/spec.md"))));
        assertEq(expected = 401, Response.statusCode(served(Request.get("/_docs/openapi.json"))));
        assertEq(expected = 401, Response.statusCode(served(Request.get("/_docs/swagger"))));
        assertEq(expected = 401, Response.statusCode(
            served(Request.get("/evil.example/_beh") |> Request.withHeader("Authorization", "Bearer wrong"))
        ));

        let okPortal = served(Request.get("/evil.example/_beh") |> Request.withHeader("Authorization", "Bearer portal-secret-token"));
        assertEq(expected = 200, Response.statusCode(okPortal));
        let portalHtml = Response.body(okPortal);
        assertFalse(String.contains({substr = "action=\"//"}, portalHtml));
        assertFalse(String.contains({substr = "sk_live_form_123"}, portalHtml));
        assertFalse(String.contains({substr = "tok_secret_456"}, portalHtml));
        assertTrue(String.contains({substr = "••••"}, portalHtml));

        // Inner app passthrough still works without portal bearer token
        let pubRes = served(Request.get("/public"));
        assertEq(expected = 200, Response.statusCode(pubRes));
        assertEq(expected = "public-ok", Response.body(pubRes));

        cleanupDir(tmpDir)
    }

    @Test
    def testTestSessionCookieJarExpiresQuotedMaxAgePathDomainSecure(): Unit \ Assert = {
        let app: App[{}] = Router.empty()
            |> Router.get("/set-all", () ->
                Response.text("ok")
                    |> Response.addHeader("Set-Cookie", "sid=alive; Path=/")
                    |> Response.addHeader("Set-Cookie", "quoted_del=gone; Max-Age=\"0\"; Path=/")
                    |> Response.addHeader("Set-Cookie", "huge_ma=stay; Max-Age=9999999999; Path=/")
                    |> Response.addHeader("Set-Cookie", "ma_wins=yes; Max-Age=60; Expires=Thu, 01 Jan 1970 00:00:00 GMT; Path=/")
                    |> Response.addHeader("Set-Cookie", "admin_only=adm; Path=/admin")
                    |> Response.addHeader("Set-Cookie", "sec_only=tls; Path=/; Secure")
                    |> Response.addHeader("Set-Cookie", "dom_tok=dom; Path=/; Domain=example.com")
            )
            |> Router.get("/expire-sid", () ->
                Response.text("expired")
                    |> Response.withHeader("Set-Cookie", "sid=deleted; Expires=Thu, 01 Jan 1970 00:00:00 GMT; Path=/")
            )
            |> Router.get("/echo", () -> {
                let names = "sid" :: "quoted_del" :: "huge_ma" :: "ma_wins" :: "admin_only" :: "sec_only" :: "dom_tok" :: Nil;
                names
                    |> List.filterMap(n -> Option.map(v -> "${n}=${v}", Req.cookie(n)))
                    |> String.intercalate(";")
                    |> Response.text
            })
            |> Router.get("/admin", () -> Response.text(Option.getWithDefault("none", Req.cookie("admin_only"))))
            |> Router.get("/admin/users", () -> Response.text(Option.getWithDefault("none", Req.cookie("admin_only"))))
            |> Router.get("/administrator", () -> Response.text(Option.getWithDefault("none", Req.cookie("admin_only"))))
            |> Router.toApp
            |> Middleware.errorText;

        region rc {
            let s = TestSession.make(rc)
                |> TestSession.withNowMs(1700000000000i64)
                |> TestSession.withHost("app.example.com");
            TestSession.setCookie("quoted_del", "preexisting", s);
            assertEq(expected = Some("preexisting"), TestSession.cookie("quoted_del", s));

            let _ = TestSession.get("/set-all", app, s);
            assertEq(expected = Some("alive"), TestSession.cookie("sid", s));
            assertEq(expected = None, TestSession.cookie("quoted_del", s));
            assertEq(expected = Some("stay"), TestSession.cookie("huge_ma", s));
            assertEq(expected = Some("yes"), TestSession.cookie("ma_wins", s));

            // Plain HTTP to /echo on app.example.com: gets sid, huge_ma, ma_wins, dom_tok; NOT admin_only or sec_only
            let rPlain = Response.body(TestSession.get("/echo", app, s));
            assertTrue(String.contains({substr = "sid=alive"}, rPlain));
            assertTrue(String.contains({substr = "huge_ma=stay"}, rPlain));
            assertTrue(String.contains({substr = "ma_wins=yes"}, rPlain));
            assertTrue(String.contains({substr = "dom_tok=dom"}, rPlain));
            assertFalse(String.contains({substr = "admin_only"}, rPlain));
            assertFalse(String.contains({substr = "sec_only"}, rPlain));

            // Path scoping: /admin and /admin/users match; /administrator does NOT
            assertEq(expected = "adm", Response.body(TestSession.get("/admin", app, s)));
            assertEq(expected = "adm", Response.body(TestSession.get("/admin/users", app, s)));
            assertEq(expected = "none", Response.body(TestSession.get("/administrator", app, s)));

            // Secure scoping: sent once withSecure(true)
            let _ = TestSession.withSecure(true, s);
            let rTls = Response.body(TestSession.get("/echo", app, s));
            assertTrue(String.contains({substr = "sec_only=tls"}, rTls));

            // Domain scoping: evil-example.com must NOT receive Domain=example.com cookie
            let _ = TestSession.withHost("evil-example.com", s);
            let rEvil = Response.body(TestSession.get("/echo", app, s));
            assertFalse(String.contains({substr = "dom_tok"}, rEvil));

            // Past Expires deletes cookie instead of storing "deleted"
            let _ = TestSession.get("/expire-sid", app, s);
            assertEq(expected = None, TestSession.cookie("sid", s))
        }
    }

    @Test
    def testTestClientHtmlExtractionAndTestSessionAutoCsrf(): Unit \ Assert = {
        // 1. Attribute boundary, tag boundary, quotes, case-insensitivity, empty meta fallback, entities
        let trickyHtml = Response.html(
            "<html><head><meta name=\"csrf-token\" content=\"\"></head><body>" +
            "<input value=\"WRONG_PREV\"><textarea name=\"email\"><input name=\"_csrf\" value=\"poison\"></textarea>" +
            "<INPUT NAME='email' data-value='WRONG_DATA' VALUE = 'a&amp;b&amp;lt;c'>" +
            "<input type=\"hidden\" name=\"_csrf\" value=\"real-csrf-tok\">" +
            "<a data-href=\"/wrong\" href=\"/items?a=1&amp;b=2\">link</a>" +
            "<button formaction=\"/wrong-act\"></button><form data-action=\"/wrong-form\" action=\"/submit?x=1&amp;y=2\"></form>" +
            "</body></html>"
        );
        assertEq(expected = Some("a&b&lt;c"), TestClient.extractInputValue("email", trickyHtml));
        assertEq(expected = Some("real-csrf-tok"), TestClient.extractCsrfToken(trickyHtml));
        assertEq(expected = Some("/items?a=1&b=2"), TestSession.extractHref("/items", trickyHtml));
        assertEq(expected = Some("/submit?x=1&y=2"), TestSession.extractFormAction("/submit", trickyHtml));

        // 2. TestSession: non-HTML responses never poison CSRF token; withAutoCsrf respects explicit bad _csrf
        let sessionCfg = Session.config("batch6-csrf-secret");
        let csrfCfg = Csrf.defaultConfig();
        let app = Router.empty()
            |> Router.get("/page", () -> View.pageWithHead("P", Csrf.metaTag(), View.pText("ok")))
            |> Router.get("/api/poison", () -> Response.jsonString("{\"html\":\"<input name=\\\"_csrf\\\" value=\\\"poisoned\\\">\"}"))
            |> Router.post("/save", () -> Response.text("saved"))
            |> Router.withMiddleware(Csrf.routeMiddleware(csrfCfg))
            |> Router.toApp
            |> Middleware.errorText
            |> Session.middleware(sessionCfg);

        run {
            region rc {
                let s = TestSession.make(rc) |> TestSession.withAutoCsrf(true);
                let _ = TestSession.get("/page", app, s);
                let realTok = TestSession.csrfToken(s);
                assertTrue(Option.nonEmpty(realTok));

                // JSON response containing fake `_csrf` HTML MUST NOT overwrite cached CSRF token
                let _ = TestSession.get("/api/poison", app, s);
                assertEq(expected = realTok, TestSession.csrfToken(s));

                // Normal post without _csrf succeeds via autoCsrf X-CSRF-Token
                let rOk = TestSession.postForm("/save", ("item", "beans") :: Nil, app, s);
                assertEq(expected = Status.ok(), Response.status(rOk));

                // Negative test submitting an explicitly bad _csrf form field MUST fail 403 (not silently attach valid header!)
                let rForged = TestSession.postForm("/save", ("_csrf", "bad-token") :: ("item", "beans") :: Nil, app, s);
                assertEq(expected = Status.forbidden(), Response.status(rForged))
            }
        } with SessionStore.runPure
          with Random.runDeterministic(42i64)
          with TestEffects.runFixedClock(100000i64)
    }

    @Test
    def testTestAssertJsonPathArraysValidationAndEntityUnescaping(): Unit \ Assert = {
        let jsonRes = Response.jsonString(
            "{\"items\":[{\"id\":10,\"name\":\"first\"},{\"id\":20,\"name\":\"second\"}],\"matrix\":[[1,2],[3,4]],\"meta\":{\"a.b\":\"dotted\"}}"
        );
        TestAssert.jsonPathEq("items[0].id", ToJson.toJson(10), jsonRes);
        assertEq(expected = 10i64, TestAssert.jsonPathInt64("items[0].id", jsonRes));
        assertEq(expected = "second", TestAssert.jsonPathString("items.1.name", jsonRes));
        assertEq(expected = 3i64, TestAssert.jsonPathInt64("matrix[1][0]", jsonRes));
        assertEq(expected = "dotted", TestAssert.jsonPathString("meta.a\\.b", jsonRes));

        let arrRes = Response.jsonString("[\"alpha\",\"beta\"]");
        assertEq(expected = "beta", TestAssert.jsonPathString("[1]", arrRes));

        // Malformed / empty / out-of-bounds paths MUST fail Assert
        assertFailsAssert(() -> { let _ = TestAssert.jsonPath("", jsonRes); () });
        assertFailsAssert(() -> { let _ = TestAssert.jsonPath(".", jsonRes); () });
        assertFailsAssert(() -> { let _ = TestAssert.jsonPath("..", jsonRes); () });
        assertFailsAssert(() -> { let _ = TestAssert.jsonPath("items..0", jsonRes); () });
        assertFailsAssert(() -> { let _ = TestAssert.jsonPath("items[]", jsonRes); () });
        assertFailsAssert(() -> { let _ = TestAssert.jsonPath("items[-1]", jsonRes); () });
        assertFailsAssert(() -> { let _ = TestAssert.jsonPath("items[abc]", jsonRes); () });
        assertFailsAssert(() -> { let _ = TestAssert.jsonPath("items[99]", jsonRes); () });

        // bodyContainsText must NOT double-unescape `&amp;lt;script&amp;gt;` into `<script>`
        let escapedHtml = Response.html("<p>&amp;lt;script&amp;gt; &amp; &quot;ok&quot;</p>");
        TestAssert.bodyContainsText("&lt;script&gt; & \"ok\"", escapedHtml);
        assertFailsAssert(() -> TestAssert.bodyContainsText("<script>", escapedHtml))
    }

}
