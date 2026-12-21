mod TestMediumFindingsBatch1 {
    use Assert.assertEq
    use Assert.assertFalse
    use Assert.assertTrue
    use Weft.Auth
    use Weft.Body
    use Weft.Cookie
    use Weft.Cors
    use Weft.Crypto
    use Weft.Csrf
    use Weft.Env
    use Weft.Headers
    use Weft.IpAddr
    use Weft.Json
    use Weft.Jwt
    use Weft.Middleware
    use Weft.Random
    use Weft.Req
    use Weft.Request
    use Weft.Response
    use Weft.Router
    use Weft.Session
    use Weft.SessionStore
    use Weft.Status
    use Weft.TestClient
    use Weft.TestEffects

    import java.math.BigInteger
    import java.security.KeyPairGenerator
    import java.security.interfaces.RSAPublicKey

    def unsignedBigIntBytes(bi: BigInteger): Vector[Int8] = unsafe { Read[Global], IO } {
        let raw = Array.toVector(bi.toByteArray());
        if (Vector.length(raw) > 1 and Vector.get(0, raw) == 0i8)
            Vector.slice(start = 1, end = Vector.length(raw), raw)
        else
            raw
    }

    def rawHs256Jwt(secret: String, hdrJson: String, payloadJson: String): String = {
        let h = Crypto.base64UrlEncode(Body.utf8Bytes(hdrJson));
        let p = Crypto.base64UrlEncode(Body.utf8Bytes(payloadJson));
        let sig = Crypto.hmacSha256Base64Url(secret, "${h}.${p}");
        "${h}.${p}.${sig}"
    }

    @Test
    def testIpAddrIpv4MappedIpv6CidrMath(): Unit \ Assert = {
        // ::ffff:10.0.0.0/8 is an IPv6 /8 (top 8 bits = 0x00), NOT IPv4 10.0.0.0/8
        assertFalse(IpAddr.matchesRule("::ffff:10.0.0.0/8", "10.9.9.9"));
        assertTrue(IpAddr.matchesRule("::ffff:10.0.0.0/8", "::1"));
        assertTrue(IpAddr.matchesRule("::ffff:10.0.0.0/8", "::ffff:1.2.3.4"));
        assertTrue(IpAddr.matchesRule("::ffff:10.0.0.0/80", "::ffff:10.0.0.1"));
        assertTrue(IpAddr.matchesRule("::/0", "::ffff:127.0.0.1"));
        // Prefix >= 96 confined to ::ffff:0:0/96 matches IPv4
        assertTrue(IpAddr.matchesRule("::ffff:10.0.0.0/104", "10.9.9.9"));
        assertFalse(IpAddr.matchesRule("::ffff:10.0.0.0/104", "11.9.9.9"));
        // IPv4 rule matches IPv4-mapped IPv6
        assertTrue(IpAddr.matchesRule("10.0.0.0/8", "::ffff:10.1.2.3"));
        assertFalse(IpAddr.matchesRule("10.0.0.0/8", "::1"))
    }

    @Test
    def testCryptoEmptyKeyPasswordGuardsDomainSeparationAndCookieFirstWins(): Unit \ Assert = {
        assertEq(expected = 600000, Crypto.defaultPasswordIterations());

        // Empty HMAC secret computes RFC 2104 MAC without throwing IllegalArgumentException
        let emptyMac = Crypto.hmacSha256Hex("", "abc");
        assertEq(expected = 64, String.length(emptyMac));

        // Empty salt and excessive iterations fail cleanly without throwing or hanging
        assertFalse(Crypto.verifyPassword("pw", "pbkdf2_sha256$1000$$AAAA"));
        assertFalse(Crypto.verifyPassword("pw", "pbkdf2_sha256$99999999$AAAA$AAAA"));

        // Strict canonical Base64URL rejects `=` padding and non-zero trailing pad bits
        assertTrue(Result.isErr(Crypto.base64UrlDecodeStrict("YQ==")));
        assertTrue(Result.isErr(Crypto.base64UrlDecodeStrict("AB"))); // canonical for [0] is "AA"
        assertEq(expected = Ok(Vector#{0i8}), Crypto.base64UrlDecodeStrict("AA"));

        // Cookie-name domain separation blocks cross-cookie value replay
        let secret = "dom-sep-secret";
        let emailCookie = Cookie.makeSignedScoped(secret, "email", "admin");
        let hdr = Cookie.toHeaderValue(emailCookie);
        let rawVal = match String.indexOfLeft({substr = ";"}, hdr) {
            case Some(i) => String.slice({start = 6}, {end = i}, hdr)
            case None    => ""
        };
        assertEq(expected = Some("admin"), Cookie.verifySignedForName(secret, "email", rawVal));
        assertEq(expected = None, Cookie.verifySignedForName(secret, "role", rawVal));
        let req = Request.get("/") |> Request.withCookie("role", rawVal);
        assertEq(expected = None, Req.runWith(req, () -> Req.signedCookieScoped(secret, "role")));

        // RFC 6265 first-wins cookie parsing prevents cookie-tossing overrides
        let parsed = Cookie.parseHeader("sid=real; theme=dark; sid=tossed");
        assertEq(expected = Some("real"), Map.get("sid", parsed));
        assertEq(expected = Some("dark"), Map.get("theme", parsed));
        let merged = Cookie.parseHeaders("sid=real" :: "sid=tossed" :: Nil);
        assertEq(expected = Some("real"), Map.get("sid", merged))
    }

    @Test
    def testEnvDotEnvInlineCommentsAndQuotes(): Unit \ Assert = {
        let dotEnv =
            "SESSION_SECURE=true # prod comment\n" +
            "MSG=\"hello # not comment\" # trailing\n" +
            "SINGLE='a # b' # trailing\n" +
            "COLOR=#fff\n" +
            "URL=https://example.com/p#frag # trailing comment\n";
        let m = Env.parseDotEnv(dotEnv);
        assertEq(expected = Some("true"), Map.get("SESSION_SECURE", m));
        assertEq(expected = Some("hello # not comment"), Map.get("MSG", m));
        assertEq(expected = Some("a # b"), Map.get("SINGLE", m));
        assertEq(expected = Some("#fff"), Map.get("COLOR", m));
        assertEq(expected = Some("https://example.com/p#frag"), Map.get("URL", m));
        let secBool = Env.runWithMap(m, () -> Env.getBoolOrDefault("SESSION_SECURE", false));
        assertTrue(secBool)
    }

    @Test
    def testJwtClaimsCritPayloadTypeStrictBase64AndJwksHardening(): Unit \ {Assert, IO} = {
        let secret = "jwt-medium-secret";
        let nowMs = 1700000000000i64;
        let strictVal = Jwt.defaultValidation();
        let noReqExpVal = Jwt.defaultValidation() |> Jwt.withRequireExpiration(false);

        TestEffects.runFixedClock(nowMs, () -> {
            // Float nbf in future must NOT bypass
            let futureFloatNbf = rawHs256Jwt(secret, "{\"alg\":\"HS256\"}", "{\"nbf\":4102444800.5,\"exp\":4102445000}");
            assertTrue(Result.isErr(Jwt.verifyHs256(secret, strictVal, futureFloatNbf)));

            // Wrong-typed string nbf must NOT bypass
            let stringNbf = rawHs256Jwt(secret, "{\"alg\":\"HS256\"}", "{\"nbf\":\"2099-01-01\",\"exp\":4102445000}");
            assertTrue(Result.isErr(Jwt.verifyHs256(secret, strictVal, stringNbf)));

            // Expired float exp with requireExpiration=false must NOT bypass
            let expiredFloatExp = rawHs256Jwt(secret, "{\"alg\":\"HS256\"}", "{\"exp\":1.0}");
            assertTrue(Result.isErr(Jwt.verifyHs256(secret, noReqExpVal, expiredFloatExp)));

            // Valid future float exp IS accepted per RFC 7519
            let validFloatExp = rawHs256Jwt(secret, "{\"alg\":\"HS256\"}", "{\"sub\":\"u1\",\"exp\":1700000600.5}");
            assertTrue(Result.isOk(Jwt.verifyHs256(secret, strictVal, validFloatExp)));

            // Unsupported crit header extension rejected per RFC 7515 §4.1.11
            let critTok = rawHs256Jwt(secret, "{\"alg\":\"HS256\",\"crit\":[\"exp\"]}", "{\"exp\":1700000600}");
            assertTrue(Result.isErr(Jwt.verifyHs256(secret, strictVal, critTok)));

            // Non-object payload rejected
            let arrayPayload = rawHs256Jwt(secret, "{\"alg\":\"HS256\"}", "[\"not\",\"obj\"]");
            assertTrue(Result.isErr(Jwt.verifyHs256(secret, noReqExpVal, arrayPayload)));

            // Padded Base64URL rejected
            assertTrue(Result.isErr(Jwt.verifyHs256(secret, noReqExpVal, "${validFloatExp}=")))
        });

        // JWKS hardening: duplicate kid, use=enc, alg mismatch, key_ops, weak RSA modulus/exponent
        let rsa2048 = KeyPairGenerator.getInstance("RSA");
        rsa2048.initialize(2048);
        let pub2048: RSAPublicKey = unchecked_cast(rsa2048.generateKeyPair().getPublic() as RSAPublicKey);
        let n2048 = Crypto.base64UrlEncode(unsignedBigIntBytes(pub2048.getModulus()));
        let e2048 = Crypto.base64UrlEncode(unsignedBigIntBytes(pub2048.getPublicExponent()));

        let rsa1024 = KeyPairGenerator.getInstance("RSA");
        rsa1024.initialize(1024);
        let pub1024: RSAPublicKey = unchecked_cast(rsa1024.generateKeyPair().getPublic() as RSAPublicKey);
        let n1024 = Crypto.base64UrlEncode(unsignedBigIntBytes(pub1024.getModulus()));

        let goodJwk = Json.obj(("kty", Json.str("RSA")) :: ("kid", Json.str("k-good")) :: ("use", Json.str("sig")) :: ("alg", Json.str("RS256")) :: ("n", Json.str(n2048)) :: ("e", Json.str(e2048)) :: Nil);
        let encJwk = Json.obj(("kty", Json.str("RSA")) :: ("kid", Json.str("k-enc")) :: ("use", Json.str("enc")) :: ("n", Json.str(n2048)) :: ("e", Json.str(e2048)) :: Nil);
        let badAlgJwk = Json.obj(("kty", Json.str("RSA")) :: ("kid", Json.str("k-rs512")) :: ("alg", Json.str("RS512")) :: ("n", Json.str(n2048)) :: ("e", Json.str(e2048)) :: Nil);
        let badOpsJwk = Json.obj(("kty", Json.str("RSA")) :: ("kid", Json.str("k-ops")) :: ("key_ops", Json.arr(Json.str("encrypt") :: Nil)) :: ("n", Json.str(n2048)) :: ("e", Json.str(e2048)) :: Nil);
        let weakModJwk = Json.obj(("kty", Json.str("RSA")) :: ("kid", Json.str("k-1024")) :: ("n", Json.str(n1024)) :: ("e", Json.str(e2048)) :: Nil);
        let badExpJwk = Json.obj(("kty", Json.str("RSA")) :: ("kid", Json.str("k-e1")) :: ("n", Json.str(n2048)) :: ("e", Json.str(Crypto.base64UrlEncode(Vector#{1i8}))) :: Nil);

        match Jwt.parseJwks(Json.obj(("keys", Json.arr(goodJwk :: encJwk :: badAlgJwk :: badOpsJwk :: weakModJwk :: badExpJwk :: Nil)) :: Nil)) {
            case Err(e) => Assert.fail("Expected valid filtered JWKS, got: ${e}")
            case Ok(m) =>
                assertTrue(Map.memberOf("k-good", m));
                assertFalse(Map.memberOf("k-enc", m));
                assertFalse(Map.memberOf("k-rs512", m));
                assertFalse(Map.memberOf("k-ops", m));
                assertFalse(Map.memberOf("k-1024", m));
                assertFalse(Map.memberOf("k-e1", m))
        };

        // Duplicate kid MUST fail instead of silent overwrite
        assertTrue(Result.isErr(Jwt.parseJwks(Json.obj(("keys", Json.arr(goodJwk :: goodJwk :: Nil)) :: Nil))))
    }

    @Test
    def testCsrfOriginCheckRotationAndCorsMultiHeaderAndOptions(): Unit \ Assert = {
        // 1. CSRF Origin + Sec-Fetch-Site checks + loginSessionWithCsrfRotation
        let sessionCfg = Session.config("csrf-med-secret");
        let csrfCfg = Csrf.defaultConfig();
        let app = Router.empty()
            |> Router.get("/tok", () -> Response.text(Csrf.token()))
            |> Router.post("/login", () -> {
                Auth.loginSessionWithCsrfRotation("u-1");
                Response.text(Csrf.token())
            })
            |> Router.post("/act", () -> Response.text("done"))
            |> Router.withMiddleware(Csrf.routeMiddleware(csrfCfg))
            |> Router.toApp
            |> Middleware.errorText
            |> Session.middleware(sessionCfg);

        run {
            let rTok = TestClient.get("/tok", app);
            let tok1 = Response.body(rTok);
            let scHdr = Option.getWithDefault("", Response.header("Set-Cookie", rTok));
            let sidCookie = match String.indexOfLeft({substr = ";"}, scHdr) {
                case Some(i) => String.slice({start = 13}, {end = i}, scHdr)
                case None    => ""
            };

            // Cross-site Sec-Fetch-Site blocked even with valid CSRF token
            let rSfs = app(
                Request.post("/act")
                    |> Request.withCookie("weft_session", sidCookie)
                    |> Request.withHeader("X-CSRF-Token", tok1)
                    |> Request.withHeader("Sec-Fetch-Site", "cross-site")
            );
            assertEq(expected = Status.forbidden(), Response.status(rSfs));

            // Cross-origin Origin vs Host blocked
            let rCross = app(
                Request.post("/act")
                    |> Request.withCookie("weft_session", sidCookie)
                    |> Request.withHeader("X-CSRF-Token", tok1)
                    |> Request.withHeader("Host", "app.example.com")
                    |> Request.withHeader("Origin", "https://evil.example.com")
            );
            assertEq(expected = Status.forbidden(), Response.status(rCross));

            // Null Origin without Sec-Fetch-Site: same-origin is rejected
            let rNullNoSfs = app(
                Request.post("/act")
                    |> Request.withCookie("weft_session", sidCookie)
                    |> Request.withHeader("X-CSRF-Token", tok1)
                    |> Request.withHeader("Origin", "null")
            );
            assertEq(expected = Status.forbidden(), Response.status(rNullNoSfs));

            // Null Origin with browser-enforced Sec-Fetch-Site: same-origin + valid CSRF token succeeds
            let rNullSameOrigin = app(
                Request.post("/act")
                    |> Request.withCookie("weft_session", sidCookie)
                    |> Request.withHeader("X-CSRF-Token", tok1)
                    |> Request.withHeader("Origin", "null")
                    |> Request.withHeader("Sec-Fetch-Site", "same-origin")
            );
            assertEq(expected = Status.ok(), Response.status(rNullSameOrigin));

            // Same-origin Origin vs Host:443 succeeds
            let rSame = app(
                Request.post("/act")
                    |> Request.withCookie("weft_session", sidCookie)
                    |> Request.withHeader("X-CSRF-Token", tok1)
                    |> Request.withHeader("Host", "app.example.com:443")
                    |> Request.withHeader("Origin", "https://app.example.com")
            );
            assertEq(expected = Status.ok(), Response.status(rSame));

            // loginSessionWithCsrfRotation rotates the CSRF token
            let rLogin = app(
                Request.post("/login")
                    |> Request.withCookie("weft_session", sidCookie)
                    |> Request.withHeader("X-CSRF-Token", tok1)
            );
            assertEq(expected = Status.ok(), Response.status(rLogin));
            let tok2 = Response.body(rLogin);
            assertFalse(tok1 == tok2)
        } with SessionStore.runPure
          with Random.runDeterministic(17i64)
          with TestEffects.runFixedClock(100000i64);

        // 2. CORS inspects ALL Access-Control-Request-Headers lines and passes non-CORS OPTIONS through
        let corsCfg = Cors.origins("https://app.example.com" :: Nil)
            |> Cors.withMethods("GET" :: "POST" :: Nil)
            |> Cors.withHeaders("Content-Type" :: Nil);
        let corsApp = Router.empty()
            |> Router.options("/items", () -> Response.text("custom-options") |> Response.withHeader("Allow", "GET, POST, OPTIONS"))
            |> Router.post("/items", () -> Response.text("created"))
            |> Router.toApp
            |> Middleware.errorText
            |> Cors.middleware(corsCfg);

        // Non-CORS OPTIONS (no Access-Control-Request-Method) must reach Router.options handler
        let nonCorsOpt = corsApp(Request.options("/items") |> Request.withHeader("Origin", "https://app.example.com"));
        assertEq(expected = Status.ok(), Response.status(nonCorsOpt));
        assertEq(expected = "custom-options", Response.body(nonCorsOpt));

        // 2nd Access-Control-Request-Headers line carrying disallowed header MUST return 403
        let multiHdrs = Headers.empty()
            |> Headers.add("Origin", "https://app.example.com")
            |> Headers.add("Access-Control-Request-Method", "POST")
            |> Headers.add("Access-Control-Request-Headers", "Content-Type")
            |> Headers.add("Access-Control-Request-Headers", "X-Evil-Header");
        let multiHdrPreflight = corsApp(Request.options("/items") |> Request.withHeaders(multiHdrs));
        assertEq(expected = Status.forbidden(), Response.status(multiHdrPreflight))
    }

}
