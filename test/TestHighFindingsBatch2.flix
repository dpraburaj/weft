mod TestHighFindingsBatch2 {
    use Assert.assertEq
    use Assert.assertFalse
    use Assert.assertTrue
    use Time.Clock
    use Weft.Body
    use Weft.Cache
    use Weft.Crypto
    use Weft.Db.Sqlite
    use Weft.DbError
    use Weft.Headers
    use Weft.HttpClient
    use Util.Json
    use Util.Json.Json.{JArray, JObject, JString}
    use Weft.Jwt
    use Weft.Middleware
    use Weft.OAuth2
    use Weft.Random
    use Weft.RateLimiter
    use Weft.Request
    use Weft.Response
    use Weft.Router
    use Weft.Session
    use Weft.SessionStore
    use Weft.TestClient
    use Weft.TestEffects

    import java.math.BigInteger
    import java.security.KeyPairGenerator
    import java.security.interfaces.RSAPublicKey

    def unsignedBigIntBytes(bi: BigInteger): Vector[Int8] \ IO = {
        let raw = bi.toByteArray();
        let vec = unsafe Read[Global] as IO { Array.toVector(raw) };
        if (Vector.length(vec) > 1 and Vector.get(0, vec) == 0i8)
            Vector.slice({start = 1}, {end = Vector.length(vec)}, vec)
        else
            vec
    }

    def makeRsaJwk(kid: String, pubKey: RSAPublicKey): Json \ IO =
        JObject(Map#{
            "kty" => JString("RSA"),
            "kid" => JString(kid),
            "n"   => JString(Crypto.base64UrlEncode(unsignedBigIntBytes(pubKey.getModulus()))),
            "e"   => JString(Crypto.base64UrlEncode(unsignedBigIntBytes(pubKey.getPublicExponent())))
        })

    @Test
    def testOidcNonceAndIdTokenVerification(): Unit \ {Assert, IO} = {
        let googleCfg = OAuth2.google("my-client-id", "my-secret", "https://app.example.com/cb");
        assertEq(expected = Some("https://accounts.google.com"), OAuth2.issuer(googleCfg));
        assertEq(expected = Some("https://www.googleapis.com/oauth2/v3/certs"), OAuth2.jwksUrl(googleCfg));

        let (authUrl, state, _pkce, nonce) = Random.runDeterministic(99i64, () -> OAuth2.startOidcAuth(googleCfg));
        assertTrue(String.contains({substr = "nonce=${nonce}"}, authUrl));
        assertTrue(OAuth2.verifyState(state, state));
        assertTrue(OAuth2.verifyNonce(nonce, nonce));
        assertFalse(OAuth2.verifyNonce(nonce, "wrong-nonce"));
        assertFalse(OAuth2.verifyNonce("", ""));

        let kpg = KeyPairGenerator.getInstance("RSA");
        kpg.initialize(2048);
        let kp = kpg.generateKeyPair();
        let pubKey: RSAPublicKey = unchecked_cast(kp.getPublic() as RSAPublicKey);
        let jwksBody = Json.toCompactString(JObject(Map#{"keys" => JArray(Vector#{makeRsaJwk("g1", pubKey)})}));

        let nowMs = 1735689600000i64;
        let nowSec = nowMs / 1000i64;

        let validClaims = Jwt.claims()
            |> Jwt.withIssuer("https://accounts.google.com")
            |> Jwt.withAudience("my-client-id")
            |> Jwt.withSubject("google-user-42")
            |> Jwt.withExpiresAt(nowSec + 600i64)
            |> Jwt.withClaim("nonce", JString(nonce));
        let validIdTok = Result.getWithDefault("", Jwt.signRs256(kp.getPrivate(), Some("g1"), validClaims));

        let badNonceTok = Result.getWithDefault("", Jwt.signRs256(
            kp.getPrivate(), Some("g1"),
            validClaims |> Jwt.withClaim("nonce", JString("replayed-nonce"))
        ));
        let missingNonceClaims = Jwt.claims()
            |> Jwt.withIssuer("https://accounts.google.com")
            |> Jwt.withAudience("my-client-id")
            |> Jwt.withSubject("google-user-42")
            |> Jwt.withExpiresAt(nowSec + 600i64);
        let missingNonceTok = Result.getWithDefault("", Jwt.signRs256(kp.getPrivate(), Some("g1"), missingNonceClaims));
        let wrongIssTok = Result.getWithDefault("", Jwt.signRs256(
            kp.getPrivate(), Some("g1"),
            validClaims |> Jwt.withIssuer("https://evil.example")
        ));
        let wrongAudTok = Result.getWithDefault("", Jwt.signRs256(
            kp.getPrivate(), Some("g1"),
            validClaims |> Jwt.withAudience("other-client")
        ));
        let multiAudBadAzp = Result.getWithDefault("", Jwt.signRs256(
            kp.getPrivate(), Some("g1"),
            validClaims
                |> Jwt.withClaim("aud", JArray(Vector#{JString("my-client-id"), JString("other-app")}))
                |> Jwt.withClaim("azp", JString("other-app"))
        ));
        let multiAudGoodAzp = Result.getWithDefault("", Jwt.signRs256(
            kp.getPrivate(), Some("g1"),
            validClaims
                |> Jwt.withClaim("aud", JArray(Vector#{JString("my-client-id"), JString("other-app")}))
                |> Jwt.withClaim("azp", JString("my-client-id"))
        ));

        let _ = run {
            match OAuth2.verifyIdTokenStr(googleCfg, 60000i64, Some(nonce), validIdTok) {
                case Ok(c)  => assertEq(expected = Some("google-user-42"), Jwt.subject(c))
                case Err(e) => Assert.fail("Expected valid OIDC ID token, got Err: ${e}")
            };
            assertTrue(Result.isErr(OAuth2.verifyIdTokenStr(googleCfg, 60000i64, Some(nonce), badNonceTok)));
            assertTrue(Result.isErr(OAuth2.verifyIdTokenStr(googleCfg, 60000i64, Some(nonce), missingNonceTok)));
            assertTrue(Result.isErr(OAuth2.verifyIdTokenStr(googleCfg, 60000i64, Some(nonce), wrongIssTok)));
            assertTrue(Result.isErr(OAuth2.verifyIdTokenStr(googleCfg, 60000i64, Some(nonce), wrongAudTok)));
            assertTrue(Result.isErr(OAuth2.verifyIdTokenStr(googleCfg, 60000i64, Some(nonce), multiAudBadAzp)));
            assertTrue(Result.isOk(OAuth2.verifyIdTokenStr(googleCfg, 60000i64, Some(nonce), multiAudGoodAzp)))
        } with HttpClient.runMock(_req ->
            Ok(HttpClient.makeResponse(200, Headers.empty(), Body.text(jwksBody)))
        )
          with Cache.runPure
          with TestEffects.runFixedClock(nowMs);
        ()
    }

    @Test
    def testJwksUnknownKidCooldownAndNoPoisonCache(): Unit \ {Assert, IO} = {
        let kpg = KeyPairGenerator.getInstance("RSA");
        kpg.initialize(2048);
        let kp1 = kpg.generateKeyPair();
        let pub1: RSAPublicKey = unchecked_cast(kp1.getPublic() as RSAPublicKey);
        let jwksBody = Json.toCompactString(JObject(Map#{"keys" => JArray(Vector#{makeRsaJwk("k1", pub1)})}));

        let nowMs = 1735689600000i64;
        let nowSec = nowMs / 1000i64;
        let claims = Jwt.claims() |> Jwt.withSubject("u1") |> Jwt.withExpiresAt(nowSec + 600i64);
        let goodTok = Result.getWithDefault("", Jwt.signRs256(kp1.getPrivate(), Some("k1"), claims));
        let validation = Jwt.defaultValidation();
        let jwksUrl = "https://idp.example.com/.well-known/jwks.json";

        // 1. Unknown-kid flood must NOT trigger 1:1 HTTP requests (at most 1 refetch during cooldown)
        let (_, sentReqs) = run {
            assertTrue(Result.isOk(Jwt.verifyWithJwksUrl(jwksUrl, 60000i64, validation, goodTok)));
            // Flood 10 unknown kids within cooldown window
            List.forEach(i -> {
                let badTok = Result.getWithDefault("", Jwt.signRs256(kp1.getPrivate(), Some("bogus-${i}"), claims));
                assertTrue(Result.isErr(Jwt.verifyWithJwksUrl(jwksUrl, 60000i64, validation, badTok)))
            }, List.range(0, 10))
        } with HttpClient.runRecording(_req ->
            Ok(HttpClient.makeResponse(200, Headers.empty(), Body.text(jwksBody)))
        )
          with Cache.runPure
          with TestEffects.runFixedClock(nowMs);
        // 1 initial fetch + at most 1 refetch on the first unknown kid; remaining 9 blocked by cooldown!
        assertEq(expected = 2, List.length(sentReqs));

        // 2. Malformed/error JWKS JSON must NOT poison the cache
        let callNum: Ref[Int32, Global] = unsafe Write[Global] as IO { Ref.fresh(Global, 0) };
        let _ = run {
            // First call returns invalid JWKS JSON (no "keys" array)
            assertTrue(Result.isErr(Jwt.verifyWithJwksUrl(jwksUrl, 60000i64, validation, goodTok)));
            // Second call must retry (not read poisoned cache) and succeed!
            assertTrue(Result.isOk(Jwt.verifyWithJwksUrl(jwksUrl, 60000i64, validation, goodTok)))
        } with HttpClient.runMock(_req -> {
            let n = unsafe { Read[Global], Write[Global] } {
                let c = Ref.get(callNum) + 1;
                Ref.put(c, callNum);
                c
            };
            let body = if (n == 1) "{\"error\":\"rate_limited\"}" else jwksBody;
            Ok(HttpClient.makeResponse(200, Headers.empty(), Body.text(body)))
        })
          with Cache.runPure
          with TestEffects.runFixedClock(nowMs);
        ()
    }

    @Test
    def testSessionToStringRedactionAndAbsoluteMaxLifetime(): Unit \ Assert = {
        // 1. Session.Data ToString must NOT leak raw session ID or payload values
        let d = Session.makeData(
            "secret-sid-12345",
            Map#{"oauth_state" => "top-secret-val", "user_id" => "42"},
            Map#{"notice" => "private-flash"},
            9000i64,
            1000i64,
            1000i64
        );
        let rendered = "${d}";
        assertFalse(String.contains({substr = "secret-sid-12345"}, rendered));
        assertFalse(String.contains({substr = "top-secret-val"}, rendered));
        assertFalse(String.contains({substr = "private-flash"}, rendered));
        assertTrue(String.contains({substr = "<redacted>"}, rendered));

        // 2. Absolute max lifetime bounds sliding expiration
        let cfg = Session.config("max-life-secret")
            |> Session.withTtlSeconds(60)
            |> Session.withSlidingRefreshSeconds(10)
            |> Session.withMaxLifetimeSeconds(100);
        let app = Router.empty()
            |> Router.post("/login", () -> { Session.put("uid", "ada"); "in" })
            |> Router.get("/me", () -> Session.getOrDefault("uid", "anon"))
            |> Router.toApp
            |> Middleware.errorJson
            |> Session.middleware(cfg);

        let extractCookieVal = res ->
            match Response.header("Set-Cookie", res) {
                case None => ""
                case Some(sc) =>
                    let pair = match String.indexOfLeft({substr = ";"}, sc) {
                        case Some(i) => String.sliceLeft({end = i}, sc)
                        case None    => sc
                    };
                    match String.indexOfLeft({substr = "="}, pair) {
                        case Some(i) => String.sliceRight({start = i + 1}, pair)
                        case None    => ""
                    }
            };

        run {
            region rc {
                let clockRef = Ref.fresh(rc, 1000000i64);
                run {
                    // t = 0s: login -> createdAt = 1000s, abs cap = 1100s
                    let r1 = TestClient.send(Request.post("/login"), app);
                    let sidCookie = extractCookieVal(r1);
                    assertFalse(String.isEmpty(sidCookie));

                    // t = 50s: sliding refresh extends TTL from 1050s -> clamped to 1100s
                    Ref.put(1050000i64, clockRef);
                    let r2 = TestClient.send(Request.get("/me") |> Request.withCookie("weft_session", sidCookie), app);
                    assertEq(expected = "ada", Response.body(r2));

                    // t = 90s: still within 100s absolute lifetime
                    Ref.put(1090000i64, clockRef);
                    let r3 = TestClient.send(Request.get("/me") |> Request.withCookie("weft_session", sidCookie), app);
                    assertEq(expected = "ada", Response.body(r3));

                    // t = 105s: past 100s absolute lifetime despite sliding refreshes -> expired!
                    Ref.put(1105000i64, clockRef);
                    let r4 = TestClient.send(Request.get("/me") |> Request.withCookie("weft_session", sidCookie), app);
                    assertEq(expected = "anon", Response.body(r4))
                } with TestEffects.runManualClock(clockRef)
            }
        } with SessionStore.runPure
          with Random.runDeterministic(42i64)
    }

    @Test
    def testSessionConcurrentDestroyDoesNotResurrectAcrossBackends(): Unit \ {Assert, IO} = {
        let cfg = Session.config("no-resurrect-secret")
            |> Session.withTtlSeconds(300)
            |> Session.withSlidingRefreshSeconds(0);

        // Handler simulates Request B loading session, concurrent logout deleting it from SessionStore,
        // and Request B then mutating the session before returning.
        let app = Router.empty()
            |> Router.post("/login", () -> { Session.put("uid", "ada"); "ok" })
            |> Router.post("/concurrent-race", () -> {
                let sid = Session.sessionId();
                // Simulate concurrent Request A executing Session.destroy() -> deleteSession(sid)
                SessionStore.deleteSession(sid);
                // Now Request B writes to the session before returning
                Session.put("cart", "item-1");
                "done"
            })
            |> Router.get("/me", () -> Session.getOrDefault("uid", "anon"))
            |> Router.toApp
            |> Middleware.errorJson
            |> Session.middleware(cfg);

        let extractCookieVal = res ->
            match Response.header("Set-Cookie", res) {
                case None => ""
                case Some(sc) =>
                    let pair = match String.indexOfLeft({substr = ";"}, sc) {
                        case Some(i) => String.sliceLeft({end = i}, sc)
                        case None    => sc
                    };
                    match String.indexOfLeft({substr = "="}, pair) {
                        case Some(i) => String.sliceRight({start = i + 1}, pair)
                        case None    => ""
                    }
            };

        let verifyScenario = () -> {
            let r1 = TestClient.send(Request.post("/login"), app);
            let cookieVal = extractCookieVal(r1);
            let r2 = TestClient.send(Request.post("/concurrent-race") |> Request.withCookie("weft_session", cookieVal), app);
            // Must NOT emit a fresh Set-Cookie resurrecting the destroyed session
            assertEq(expected = None, Response.header("Set-Cookie", r2));
            // Subsequent request with the old cookie MUST be anonymous (session stayed deleted!)
            let r3 = TestClient.send(Request.get("/me") |> Request.withCookie("weft_session", cookieVal), app);
            assertEq(expected = "anon", Response.body(r3))
        };

        // 1. Pure SessionStore
        run { verifyScenario() }
            with SessionStore.runPure
            with Random.runDeterministic(1i64)
            with TestEffects.runFixedClock(10000i64);

        // 2. InMemory SessionStore
        let memStore = SessionStore.makeInMemory();
        run { verifyScenario() }
            with SessionStore.runInMemory(memStore)
            with Random.runDeterministic(2i64)
            with TestEffects.runFixedClock(10000i64);

        // 3. Real SQLite DB SessionStore
        let dbRes = DbError.runToResult(() -> Sqlite.withDb(Sqlite.inMemoryConfig(), () -> {
            SessionStore.initSchema();
            run { verifyScenario() }
                with SessionStore.runWithDb
                with Random.runDeterministic(3i64)
                with TestEffects.runFixedClock(10000i64)
        }));
        assertTrue(Result.isOk(dbRes))
    }

    @Test
    def testBoundedInMemorySessionAndRateLimiterHeapEviction(): Unit \ {Assert, IO} = {
        // 1. SessionStore.Memory handles high insert volume above capacity with O(log N) eviction
        let sessMem = SessionStore.makeInMemoryWithCapacity(200);
        SessionStore.runInMemory(sessMem, () -> {
            List.forEach(i -> {
                let exp = 10000i64 + Int32.toInt64(i) * 10i64;
                SessionStore.saveSession(Session.makeData("s-${i}", Map.empty(), Map.empty(), exp, 1000i64, 1000i64))
            }, List.range(0, 1000));
            // Oldest sessions (0..799) evicted; newest 200 (800..999) retained
            assertEq(expected = None, SessionStore.loadSession("s-0", 5000i64));
            assertEq(expected = None, SessionStore.loadSession("s-799", 5000i64));
            assertTrue(Option.nonEmpty(SessionStore.loadSession("s-800", 5000i64)));
            assertTrue(Option.nonEmpty(SessionStore.loadSession("s-999", 5000i64)))
        });

        // 2. RateLimiter.Memory prefers evicting unblocked buckets over actively blocked lockouts
        let rlMem = RateLimiter.makeInMemoryWithCapacity(3);
        RateLimiter.runInMemory(rlMem, () -> {
            // Attacker hits limit (2/2) -> blocked, earliest reset (2000ms)
            let _ = RateLimiter.hit("attacker", 2, 1000i64, 1000i64);
            let _ = RateLimiter.hit("attacker", 2, 1000i64, 1000i64);
            assertTrue(RateLimiter.isBlocked(RateLimiter.peek("attacker", 2, 1000i64, 1000i64)));
            // Two normal unblocked users with later resets (3000ms, 4000ms)
            let _ = RateLimiter.hit("user-a", 5, 2000i64, 1000i64);
            let _ = RateLimiter.hit("user-b", 5, 3000i64, 1000i64);
            // Fourth key arrives at capacity -> must evict unblocked "user-a", NOT reset "attacker"'s lockout!
            let _ = RateLimiter.hit("user-c", 5, 4000i64, 1000i64);
            assertTrue(RateLimiter.isBlocked(RateLimiter.peek("attacker", 2, 1000i64, 1500i64)));
            assertEq(expected = 5, RateLimiter.decisionRemaining(RateLimiter.peek("user-a", 5, 2000i64, 1500i64)))
        })
    }

}
