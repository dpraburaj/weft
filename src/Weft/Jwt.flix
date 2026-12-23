pub mod Weft.Jwt {
    use Time.Clock
    use Util.Json
    use Util.Json.FromJson
    use Util.Json.Json.{JArray, JNumber, JObject, JString}
    use Util.Json.ToJson
    use Weft.Auth
    use Weft.Auth.Principal
    use Weft.Body
    use Weft.Cache
    use Weft.Crypto
    use Weft.Handler
    use Weft.HttpClient
    use Weft.HttpError
    use Weft.Jwt
    use Weft.Jwt.JwtClaims
    use Weft.Jwt.JwtValidation
    use Weft.Req

    import java.util.Objects
    import java.lang.Exception
    import java.math.BigInteger
    import java.security.KeyFactory
    import java.security.PrivateKey
    import java.security.PublicKey
    import java.security.Signature
    import java.security.spec.RSAPublicKeySpec
    import java.security.spec.X509EncodedKeySpec

    ///
    /// Parsed RFC 7519 JWT payload claims backed by a single canonical `Json` object
    /// so `withSubject`/`withClaim`/etc. and accessors can never drift out of sync.
    ///
    pub enum JwtClaims {
        case JwtClaims(Json)
    }

    ///
    /// Validation rules applied when verifying a JWT (`exp`, `nbf`, `iss`, `aud`, clock skew).
    ///
    pub enum JwtValidation {
        case JwtValidation({
            expectedIssuer    = Option[String],
            expectedAudience  = Option[String],
            clockSkewSeconds  = Int64,
            requireExpiration = Bool
        })
    }

    // --- Claims Construction & Inspection ---

    pub def claims(): JwtClaims =
        JwtClaims.JwtClaims(JObject(Map.empty()))

    pub def withSubject(sub: String, c: JwtClaims): JwtClaims =
        withClaim("sub", JString(sub), c)

    pub def withIssuer(iss: String, c: JwtClaims): JwtClaims =
        withClaim("iss", JString(iss), c)

    pub def withAudience(aud: String, c: JwtClaims): JwtClaims =
        withClaim("aud", JString(aud), c)

    pub def withExpiresAt(epochSec: Int64, c: JwtClaims): JwtClaims =
        withClaim("exp", ToJson.toJson(epochSec), c)

    pub def withNotBefore(epochSec: Int64, c: JwtClaims): JwtClaims =
        withClaim("nbf", ToJson.toJson(epochSec), c)

    pub def withIssuedAt(epochSec: Int64, c: JwtClaims): JwtClaims =
        withClaim("iat", ToJson.toJson(epochSec), c)

    pub def withJwtId(jti: String, c: JwtClaims): JwtClaims =
        withClaim("jti", JString(jti), c)

    pub def withClaim(key: String, valJson: Json, c: JwtClaims): JwtClaims =
        let JwtClaims.JwtClaims(raw) = c;
        JwtClaims.JwtClaims(setJsonField(key, valJson, raw))

    pub def subject(c: JwtClaims): Option[String]    = claimString("sub", c)
    pub def issuer(c: JwtClaims): Option[String]     = claimString("iss", c)
    pub def audience(c: JwtClaims): Option[String]   = extractAudience(rawJson(c))
    pub def expiresAt(c: JwtClaims): Option[Int64]   = extractNumericClaimInt64("exp", rawJson(c))
    pub def notBefore(c: JwtClaims): Option[Int64]   = extractNumericClaimInt64("nbf", rawJson(c))
    pub def issuedAt(c: JwtClaims): Option[Int64]    = extractNumericClaimInt64("iat", rawJson(c))
    pub def jwtId(c: JwtClaims): Option[String]      = claimString("jti", c)
    pub def rawJson(c: JwtClaims): Json              = let JwtClaims.JwtClaims(raw) = c; raw

    pub def claimString(key: String, c: JwtClaims): Option[String] =
        Result.toOption(FromJson.decodeAtKey(key, rawJson(c)))

    ///
    /// Converts verified `JwtClaims` into a `Weft.Auth.Principal` (reading `sub`, `name`/`email`,
    /// and optional `roles` string array). Returns `None` if `sub` is absent.
    ///
    pub def toPrincipal(c: JwtClaims): Option[Principal] =
        match subject(c) {
            case None => None
            case Some(sub) =>
                let displayName = match claimString("name", c) {
                    case Some(n) => n
                    case None    => Option.getWithDefault(sub, claimString("email", c))
                };
                let roleList = match jsonField("roles", rawJson(c)) {
                    case Some(JArray(xs)) => List.filterMap(jsonAsString, Vector.toList(xs))
                    case _                => Nil
                };
                Some(Auth.makePrincipal(sub, displayName, roleList))
        }

    // --- Validation Config ---

    pub def defaultValidation(): JwtValidation =
        JwtValidation.JwtValidation({
            expectedIssuer    = None,
            expectedAudience  = None,
            clockSkewSeconds  = 30i64,
            requireExpiration = true
        })

    pub def withExpectedIssuer(iss: String, v: JwtValidation): JwtValidation =
        let JwtValidation.JwtValidation(r) = v;
        JwtValidation.JwtValidation({ expectedIssuer = Some(iss) | r })

    pub def withExpectedAudience(aud: String, v: JwtValidation): JwtValidation =
        let JwtValidation.JwtValidation(r) = v;
        JwtValidation.JwtValidation({ expectedAudience = Some(aud) | r })

    pub def withClockSkewSeconds(secs: Int64, v: JwtValidation): JwtValidation =
        let JwtValidation.JwtValidation(r) = v;
        JwtValidation.JwtValidation({ clockSkewSeconds = Int64.max(0i64, secs) | r })

    pub def withRequireExpiration(flag: Bool, v: JwtValidation): JwtValidation =
        let JwtValidation.JwtValidation(r) = v;
        JwtValidation.JwtValidation({ requireExpiration = flag | r })

    // --- HS256 (HMAC-SHA256) ---

    pub def signHs256(secret: String, c: JwtClaims): String = {
        let hdr = JObject(Map#{"alg" => JString("HS256"), "typ" => JString("JWT")});
        let signingInput = encodeSigningInput(hdr, rawJson(c));
        let sig = Crypto.hmacSha256Base64Url(secret, signingInput);
        "${signingInput}.${sig}"
    }

    pub def verifyHs256(secret: String, validation: JwtValidation, token: String): Result[String, JwtClaims] \ Clock =
        match splitAndDecodeJwt(token) {
            case Err(e) => Err(e)
            case Ok((hdr, payload, signingInput, sigBytes)) =>
                match headerString("alg", hdr) {
                    case Some("HS256") =>
                        let expectedBytes = Crypto.hmacSha256(secret, Body.utf8Bytes(signingInput));
                        if (Crypto.constantTimeEqBytes(expectedBytes, sigBytes))
                            validateClaims(validation, payload, Clock.now() / 1000i64)
                        else
                            Err("Invalid HS256 JWT signature")
                    case Some(other) => Err("Unexpected JWT algorithm '${other}', expected HS256")
                    case None        => Err("Missing JWT alg header")
                }
        }

    // --- RS256 (RSA-SHA256) & EdDSA (Ed25519) ---

    pub def signRs256(privateKey: PrivateKey, kidOpt: Option[String], c: JwtClaims): Result[String, String] =
        signAsymmetric("RS256", "SHA256withRSA", privateKey, kidOpt, c)

    pub def verifyRs256(publicKey: PublicKey, validation: JwtValidation, token: String): Result[String, JwtClaims] \ Clock =
        verifyAsymmetric("RS256", "SHA256withRSA", publicKey, validation, token)

    pub def signEdDsa(privateKey: PrivateKey, kidOpt: Option[String], c: JwtClaims): Result[String, String] =
        signAsymmetric("EdDSA", "Ed25519", privateKey, kidOpt, c)

    pub def verifyEdDsa(publicKey: PublicKey, validation: JwtValidation, token: String): Result[String, JwtClaims] \ Clock =
        verifyAsymmetric("EdDSA", "Ed25519", publicKey, validation, token)

    def signAsymmetric(
        algName: String,
        jcaAlg: String,
        privateKey: PrivateKey,
        kidOpt: Option[String],
        c: JwtClaims
    ): Result[String, String] = {
        let baseHdr = ("alg", JString(algName)) :: ("typ", JString("JWT")) :: Nil;
        let hdrFields = match kidOpt {
            case Some(kid) => ("kid", JString(kid)) :: baseHdr
            case None      => baseHdr
        };
        let signingInput = encodeSigningInput(JObject(List.toMap(hdrFields)), rawJson(c));
        try {
            region rc {
                let inputArr = Vector.toArray(rc, Body.utf8Bytes(signingInput));
                unsafe { Read[Global], IO } {
                    let sig = Signature.getInstance(jcaAlg);
                    sig.initSign(privateKey);
                    sig.update(inputArr);
                    let rawSig = Array.toVector(sig.sign());
                    Ok("${signingInput}.${Crypto.base64UrlEncode(rawSig)}")
                }
            }
        } catch {
            case ex: Exception =>
                let raw = ex.getMessage();
                Err("Failed to sign ${algName} JWT: ${if (Objects.isNull(raw)) "signing error" else raw}")
        }
    }

    def verifyAsymmetric(
        expectedAlg: String,
        jcaAlg: String,
        publicKey: PublicKey,
        validation: JwtValidation,
        token: String
    ): Result[String, JwtClaims] \ Clock =
        match splitAndDecodeJwt(token) {
            case Err(e) => Err(e)
            case Ok((hdr, payload, signingInput, sigBytes)) =>
                match headerString("alg", hdr) {
                    case Some(alg) if alg == expectedAlg =>
                        let validSig = try {
                            region rc {
                                let inputArr = Vector.toArray(rc, Body.utf8Bytes(signingInput));
                                let sigArr = Vector.toArray(rc, sigBytes);
                                unsafe IO {
                                    let sig = Signature.getInstance(jcaAlg);
                                    sig.initVerify(publicKey);
                                    sig.update(inputArr);
                                    sig.verify(sigArr)
                                }
                            }
                        } catch {
                            case _: Exception => false
                        };
                        if (validSig)
                            validateClaims(validation, payload, Clock.now() / 1000i64)
                        else
                            Err("Invalid ${expectedAlg} JWT signature")
                    case Some(other) => Err("Unexpected JWT algorithm '${other}', expected ${expectedAlg}")
                    case None        => Err("Missing JWT alg header")
                }
        }

    // --- JWKS Parsing & Cached Remote Verification ---

    ///
    /// Parses a JWKS JSON object (`{"keys": [...]}`) into a `Map[kid, PublicKey]`
    /// supporting RSA (`kty: "RSA"`, `>= 2048`-bit modulus, odd `e >= 3`) and Ed25519
    /// (`kty: "OKP"`, `crv: "Ed25519"`) signature verification keys.
    ///
    /// Rejects duplicate `kid` entries and skips non-signing keys (`use != "sig"`,
    /// `key_ops` without `"verify"`, or mismatched `alg`).
    ///
    pub def parseJwks(jwksJson: Json): Result[String, Map[String, PublicKey]] =
        match jsonField("keys", jwksJson) {
            case Some(JArray(keyObjs)) =>
                def step(rem: List[Json], acc: Map[String, PublicKey]): Result[String, Map[String, PublicKey]] =
                    match rem {
                        case Nil => Ok(acc)
                        case kJson :: rest =>
                            match Option.flatMap(jsonAsString, jsonField("kid", kJson)) {
                                case None => step(rest, acc)
                                case Some(kid) =>
                                    match parseSingleJwk(kJson) {
                                        case None => step(rest, acc)
                                        case Some(pubKey) =>
                                            if (Map.memberOf(kid, acc))
                                                Err("Duplicate JWKS key id '${kid}'")
                                            else
                                                step(rest, Map.insert(kid, pubKey, acc))
                                    }
                            }
                    };
                step(Vector.toList(keyObjs), Map.empty())
            case _ => Err("JWKS payload missing 'keys' array")
        }

    ///
    /// Verifies a `RS256` or `EdDSA` JWT against a pre-parsed `Map[kid, PublicKey]`.
    ///
    pub def verifyWithJwksMap(
        keys: Map[String, PublicKey],
        validation: JwtValidation,
        token: String
    ): Result[String, JwtClaims] \ Clock =
        match splitAndDecodeJwt(token) {
            case Err(e) => Err(e)
            case Ok((hdr, _, _, _)) =>
                match (headerString("kid", hdr), headerString("alg", hdr)) {
                    case (None, _) => Err("JWT header missing 'kid' for JWKS verification")
                    case (_, None) => Err("JWT header missing 'alg'")
                    case (Some(kid), Some(alg)) =>
                        match Map.get(kid, keys) {
                            case None => Err("Unknown JWKS key id '${kid}'")
                            case Some(pubKey) =>
                                if (alg == "RS256")
                                    verifyRs256(pubKey, validation, token)
                                else if (alg == "EdDSA")
                                    verifyEdDsa(pubKey, validation, token)
                                else
                                    Err("Unsupported JWKS algorithm '${alg}' (expected RS256 or EdDSA)")
                        }
                }
        }

    ///
    /// Default minimum cooldown (30 seconds) between unknown-`kid` JWKS force-refetches for
    /// the same `jwksUrl`, preventing unauthenticated cache-busting DoS against the IdP.
    ///
    pub def defaultJwksRefetchCooldownMs(): Int64 = 30000i64

    ///
    /// Verifies a JWT against a remote JWKS URL (e.g. Auth0, Clerk, Cognito, Keycloak),
    /// caching validated JWKS JSON in `Weft.Cache` for `cacheTtlMs` milliseconds and
    /// performing at most one unknown-`kid` refetch per `defaultJwksRefetchCooldownMs()` (30s).
    ///
    /// 100% pure-testable with `HttpClient.runMock` + `Cache.runPure`!
    ///
    pub def verifyWithJwksUrl(
        jwksUrl: String,
        cacheTtlMs: Int64,
        validation: JwtValidation,
        token: String
    ): Result[String, JwtClaims] \ {HttpClient, Cache, Clock} =
        verifyWithJwksUrlWithCooldown(jwksUrl, cacheTtlMs, defaultJwksRefetchCooldownMs(), validation, token)

    ///
    /// Like `verifyWithJwksUrl`, with an explicit `refetchCooldownMs` rate-limiting unknown-`kid`
    /// force-refetches.
    ///
    pub def verifyWithJwksUrlWithCooldown(
        jwksUrl: String,
        cacheTtlMs: Int64,
        refetchCooldownMs: Int64,
        validation: JwtValidation,
        token: String
    ): Result[String, JwtClaims] \ {HttpClient, Cache, Clock} = {
        let cacheKey = "_weft_jwks:${jwksUrl}";
        let cooldownKey = "_weft_jwks_cooldown:${jwksUrl}";
        let lockKey = "_weft_jwks_lock:${jwksUrl}";
        let safeTtl = Int64.max(1000i64, cacheTtlMs);
        let safeCooldown = Int64.max(0i64, Int64.min(refetchCooldownMs, safeTtl));

        def fetchAndValidate(): Result[String, Map[String, PublicKey]] \ {HttpClient, Cache, Clock} =
            match HttpClient.send(HttpClient.getReq(jwksUrl)) {
                case Err(e) => Err("Failed to fetch JWKS from ${jwksUrl}: ${e}")
                case Ok(resp) =>
                    if (not HttpClient.resIsSuccess(resp))
                        Err("JWKS endpoint returned HTTP ${HttpClient.resStatus(resp)}")
                    else
                        match HttpClient.resParseJson(resp) {
                            case Err(e) => Err("Invalid JWKS JSON: ${e}")
                            case Ok(j) =>
                                // Validate JWKS payload BEFORE caching so invalid/error bodies never poison the cache
                                match parseJwks(j) {
                                    case Err(e) => Err(e)
                                    case Ok(parsedKeys) =>
                                        Cache.putJson(cacheKey, j, safeTtl);
                                        Ok(parsedKeys)
                                }
                        }
            };

        def loadKeys(forceRefresh: Bool): Result[String, Map[String, PublicKey]] \ {HttpClient, Cache, Clock} = {
            let cachedOpt = if (forceRefresh) None else Cache.getJson(cacheKey);
            match cachedOpt {
                case Some(j) => parseJwks(j)
                case None =>
                    let lockOwner = "jwks-${Clock.now()}";
                    if (Cache.tryLock(lockKey, lockOwner, 10000i64)) {
                        // Double-check cache after acquiring single-flight lock (non-forced path)
                        let out = match if (forceRefresh) None else Cache.getJson(cacheKey) {
                            case Some(j) => parseJwks(j)
                            case None    => fetchAndValidate()
                        };
                        let _ = Cache.unlock(lockKey, lockOwner);
                        out
                    } else {
                        // Another worker is already refreshing; use cached keys if present or fetch directly
                        match Cache.getJson(cacheKey) {
                            case Some(j) if not forceRefresh => parseJwks(j)
                            case _                           => fetchAndValidate()
                        }
                    }
            }
        };

        match loadKeys(false) {
            case Err(e) => Err(e)
            case Ok(keys) =>
                match verifyWithJwksMap(keys, validation, token) {
                    case Ok(c) => Ok(c)
                    case Err(msg) if String.startsWith({prefix = "Unknown JWKS key id"}, msg) =>
                        // Key rotation: refetch at most once per cooldown window to prevent unknown-kid DoS
                        let onCooldown = safeCooldown > 0i64 and Option.nonEmpty(Cache.get(cooldownKey));
                        if (onCooldown)
                            Err(msg)
                        else {
                            if (safeCooldown > 0i64)
                                Cache.put(cooldownKey, "1", safeCooldown)
                            else ();
                            match loadKeys(true) {
                                case Err(e)      => Err(e)
                                case Ok(newKeys) => verifyWithJwksMap(newKeys, validation, token)
                            }
                        }
                    case Err(e) => Err(e)
                }
        }
    }

    // --- Internal JWK & Claim Helpers ---

    def jsonField(key: String, j: Json): Option[Json] = match j {
        case JObject(m) => Map.get(key, m)
        case _          => None
    }

    def jsonAsString(j: Json): Option[String] = match j {
        case JString(s) => Some(s)
        case _          => None
    }

    def jwkUsageAllowed(expectedAlg: String, kJson: Json): Bool = {
        let useOk = match jsonField("use", kJson) {
            case None                 => true
            case Some(JString("sig")) => true
            case _                    => false
        };
        let opsOk = match jsonField("key_ops", kJson) {
            case None => true
            case Some(JArray(ops)) =>
                Vector.exists(op -> jsonAsString(op) == Some("verify"), ops)
            case _ => false
        };
        let algOk = match jsonField("alg", kJson) {
            case None             => true
            case Some(JString(a)) => a == expectedAlg
            case _                => false
        };
        useOk and opsOk and algOk
    }

    def parseSingleJwk(kJson: Json): Option[PublicKey] =
        match Option.flatMap(jsonAsString, jsonField("kty", kJson)) {
            case Some("RSA") if jwkUsageAllowed("RS256", kJson) =>
                match (
                    Option.flatMap(jsonAsString, jsonField("n", kJson)),
                    Option.flatMap(jsonAsString, jsonField("e", kJson))
                ) {
                    case (Some(nB64), Some(eB64)) =>
                        match (Crypto.base64UrlDecode(nB64), Crypto.base64UrlDecode(eB64)) {
                            case (Ok(nBytes), Ok(eBytes)) if not Vector.isEmpty(nBytes) and not Vector.isEmpty(eBytes) =>
                                try {
                                    region rc {
                                        let nArr = Vector.toArray(rc, nBytes);
                                        let eArr = Vector.toArray(rc, eBytes);
                                        unsafe IO {
                                            let modulus = new BigInteger(1, nArr);
                                            let exponent = new BigInteger(1, eArr);
                                            let strongModulus = modulus.bitLength() >= 2048;
                                            let validExponent =
                                                exponent.compareTo(BigInteger.valueOf(3i64)) >= 0 and
                                                exponent.testBit(0);
                                            if (strongModulus and validExponent) {
                                                let spec = new RSAPublicKeySpec(modulus, exponent);
                                                Some(KeyFactory.getInstance("RSA").generatePublic(spec))
                                            } else {
                                                None
                                            }
                                        }
                                    }
                                } catch {
                                    case _: Exception => None
                                }
                            case _ => None
                        }
                    case _ => None
                }
            case Some("OKP") if jwkUsageAllowed("EdDSA", kJson) =>
                match (
                    Option.flatMap(jsonAsString, jsonField("crv", kJson)),
                    Option.flatMap(jsonAsString, jsonField("x", kJson))
                ) {
                    case (Some("Ed25519"), Some(xB64)) =>
                        match Crypto.base64UrlDecode(xB64) {
                            case Ok(xBytes) if Vector.length(xBytes) == 32 =>
                                try {
                                    // ASN.1 SubjectPublicKeyInfo header for Ed25519 (OID 1.3.101.112)
                                    let spkiPrefix = Vector#{
                                        0x30i8, 0x2ai8, 0x30i8, 0x05i8,
                                        0x06i8, 0x03i8, 0x2bi8, 0x65i8, 0x70i8,
                                        0x03i8, 0x21i8, 0x00i8
                                    };
                                    let spki = Vector.append(spkiPrefix, xBytes);
                                    region rc {
                                        let spkiArr = Vector.toArray(rc, spki);
                                        unsafe IO {
                                            let spec = new X509EncodedKeySpec(spkiArr);
                                            Some(KeyFactory.getInstance("Ed25519").generatePublic(spec))
                                        }
                                    }
                                } catch {
                                    case _: Exception => None
                                }
                            case _ => None
                        }
                    case _ => None
                }
            case _ => None
        }

    def encodeSigningInput(hdr: Json, payload: Json): String = {
        let h = Crypto.base64UrlEncode(Body.utf8Bytes(Json.toCompactString(hdr)));
        let p = Crypto.base64UrlEncode(Body.utf8Bytes(Json.toCompactString(payload)));
        "${h}.${p}"
    }

    def splitAndDecodeJwt(token: String): Result[String, (Json, Json, String, Vector[Int8])] = {
        let parts = String.splitOn({substr = "."}, String.trim(token));
        match parts {
            case hB64 :: pB64 :: sB64 :: Nil =>
                match (
                    Crypto.base64UrlDecodeStrict(hB64),
                    Crypto.base64UrlDecodeStrict(pB64),
                    Crypto.base64UrlDecodeStrict(sB64)
                ) {
                    case (Ok(hBytes), Ok(pBytes), Ok(sBytes)) =>
                        match (Json.parse(Body.utf8String(hBytes)), Json.parse(Body.utf8String(pBytes))) {
                            case (Ok(hdr), Ok(payload)) =>
                                match (hdr, payload) {
                                    case (JObject(_), JObject(_)) =>
                                        // RFC 7515 §4.1.11: reject any unsupported critical header extensions
                                        if (Option.nonEmpty(jsonField("crit", hdr)))
                                            Err("Unsupported critical JWT header extension(s) in 'crit'")
                                        else
                                            Ok((hdr, payload, "${hB64}.${pB64}", sBytes))
                                    case (JObject(_), _) =>
                                        Err("JWT payload must be a JSON object")
                                    case _ =>
                                        Err("JWT header must be a JSON object")
                                }
                            case (Err(e), _) => Err("Invalid JWT header JSON: ${e}")
                            case (_, Err(e)) => Err("Invalid JWT payload JSON: ${e}")
                        }
                    case (Err(e), _, _) => Err("Malformed JWT header Base64URL: ${e}")
                    case (_, Err(e), _) => Err("Malformed JWT payload Base64URL: ${e}")
                    case (_, _, Err(e)) => Err("Malformed JWT signature Base64URL: ${e}")
                }
            case _ => Err("JWT must have 3 dot-separated segments")
        }
    }

    def parseNumericDateClaim(field: String, payload: Json): Result[String, Option[Float64]] =
        match jsonField(field, payload) {
            case None => Ok(None)
            case Some(JNumber(d)) => match BigDecimal.tryToFloat64(d) {
                case Some(f) if not Float64.isNan(f) and not Float64.isInfinite(f) => Ok(Some(f))
                case _ => Err("Malformed JWT '${field}' claim (expected RFC 7519 NumericDate)")
            }
            case Some(_) => Err("Malformed JWT '${field}' claim (expected RFC 7519 NumericDate)")
        }

    def extractNumericClaimInt64(field: String, payload: Json): Option[Int64] =
        match jsonField(field, payload) {
            case Some(JNumber(d)) => match BigDecimal.tryToInt64(d) {
                case Some(n) => Some(n)
                case None => match BigDecimal.tryToFloat64(d) {
                    case Some(f) if not Float64.isNan(f) and not Float64.isInfinite(f) => Float64.tryToInt64(f)
                    case _ => None
                }
            }
            case _ => None
        }

    def validateClaims(v: JwtValidation, payload: Json, nowSec: Int64): Result[String, JwtClaims] = {
        let JwtValidation.JwtValidation(cfg) = v;
        let nowF = Int64.toFloat64(nowSec);
        let skewF = Int64.toFloat64(cfg#clockSkewSeconds);
        match (
            parseNumericDateClaim("exp", payload),
            parseNumericDateClaim("nbf", payload),
            parseNumericDateClaim("iat", payload)
        ) {
            case (Err(e), _, _) => Err(e)
            case (_, Err(e), _) => Err(e)
            case (_, _, Err(e)) => Err(e)
            case (Ok(expOpt), Ok(nbfOpt), Ok(_)) =>
                let issOpt = Option.flatMap(jsonAsString, jsonField("iss", payload));
                let expOk = match expOpt {
                    case None      => not cfg#requireExpiration
                    case Some(exp) => nowF <= (exp + skewF)
                };
                let nbfOk = match nbfOpt {
                    case None      => true
                    case Some(nbf) => (nowF + skewF) >= nbf
                };
                let issOk = match cfg#expectedIssuer {
                    case None      => true
                    case Some(exp) => issOpt == Some(exp)
                };
                let audOk = match cfg#expectedAudience {
                    case None      => true
                    case Some(exp) => audienceMatches(exp, payload)
                };

                if (not expOk)
                    Err("JWT has expired or is missing required 'exp' claim")
                else if (not nbfOk)
                    Err("JWT is not yet valid ('nbf' in the future)")
                else if (not issOk)
                    Err("JWT issuer mismatch")
                else if (not audOk)
                    Err("JWT audience mismatch")
                else
                    Ok(JwtClaims.JwtClaims(payload))
        }
    }

    def extractAudience(payload: Json): Option[String] =
        match jsonField("aud", payload) {
            case Some(JString(s)) => Some(s)
            case Some(JArray(xs)) => Option.flatMap(jsonAsString, Vector.head(xs))
            case _                => None
        }

    def audienceMatches(expected: String, payload: Json): Bool =
        match jsonField("aud", payload) {
            case Some(JString(s)) => s == expected
            case Some(JArray(xs)) => Vector.exists(j -> jsonAsString(j) == Some(expected), xs)
            case _                => false
        }

    def headerString(key: String, hdr: Json): Option[String] =
        Option.flatMap(jsonAsString, jsonField(key, hdr))

    def setJsonField(key: String, value: Json, obj: Json): Json =
        match obj {
            case JObject(m) => JObject(Map.insert(key, value, m))
            case _          => JObject(Map#{key => value})
        }

    // --- Route Middleware (for `Router.withMiddleware`) ---

    ///
    /// Route middleware discharging `Auth` by verifying an HS256 Bearer JWT against `secret`
    /// and `validation` (using `Clock`), mapping verified claims to a `Principal` via `toPrincipal`.
    ///
    pub def hs256Auth(
        secret: String,
        validation: JwtValidation,
        toPrincipal: JwtClaims -> Option[Principal] \ ef2,
        h: Handler[ef1]
    ): Handler[(ef1 - Auth) + {Req, HttpError, Clock} + ef2] = () ->
        Auth.runWithBearer(token ->
            match verifyHs256(secret, validation, token) {
                case Ok(claims) => toPrincipal(claims)
                case Err(_)     => None
            },
            h
        )

    ///
    /// Route middleware discharging `Auth` by verifying an `RS256` / `EdDSA` Bearer JWT
    /// against a cached remote JWKS URL (via `HttpClient` + `Cache` + `Clock`).
    ///
    pub def jwksAuth(
        jwksUrl: String,
        cacheTtlMs: Int64,
        validation: JwtValidation,
        toPrincipal: JwtClaims -> Option[Principal] \ ef2,
        h: Handler[ef1]
    ): Handler[(ef1 - Auth) + {Req, HttpError, HttpClient, Cache, Clock} + ef2] = () ->
        Auth.runWithBearer(token ->
            match verifyWithJwksUrl(jwksUrl, cacheTtlMs, validation, token) {
                case Ok(claims) => toPrincipal(claims)
                case Err(_)     => None
            },
            h
        )

}
