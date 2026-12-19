pub mod Weft.Jwt {
    use Time.Clock
    use Weft.Body
    use Weft.Cache
    use Weft.ClientRequest
    use Weft.ClientResponse
    use Weft.Crypto
    use Weft.HttpClient
    use Weft.Json
    use Weft.Jwt
    use Weft.Jwt.JwtClaims
    use Weft.Jwt.JwtValidation
    use Weft.Principal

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
    /// Parsed RFC 7519 JWT payload claims.
    ///
    pub enum JwtClaims {
        case JwtClaims({
            subject      = Option[String],
            issuer       = Option[String],
            audience     = Option[String],
            expiresAtSec = Option[Int64],
            notBeforeSec = Option[Int64],
            issuedAtSec  = Option[Int64],
            jwtId        = Option[String],
            raw          = Json
        })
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
        JwtClaims.JwtClaims({
            subject      = None,
            issuer       = None,
            audience     = None,
            expiresAtSec = None,
            notBeforeSec = None,
            issuedAtSec  = None,
            jwtId        = None,
            raw          = Json.obj(Nil)
        })

    pub def withSubject(sub: String, c: JwtClaims): JwtClaims =
        let JwtClaims.JwtClaims(r) = c;
        JwtClaims.JwtClaims({ subject = Some(sub), raw = setJsonField("sub", Json.str(sub), r#raw) | r })

    pub def withIssuer(iss: String, c: JwtClaims): JwtClaims =
        let JwtClaims.JwtClaims(r) = c;
        JwtClaims.JwtClaims({ issuer = Some(iss), raw = setJsonField("iss", Json.str(iss), r#raw) | r })

    pub def withAudience(aud: String, c: JwtClaims): JwtClaims =
        let JwtClaims.JwtClaims(r) = c;
        JwtClaims.JwtClaims({ audience = Some(aud), raw = setJsonField("aud", Json.str(aud), r#raw) | r })

    pub def withExpiresAt(epochSec: Int64, c: JwtClaims): JwtClaims =
        let JwtClaims.JwtClaims(r) = c;
        JwtClaims.JwtClaims({ expiresAtSec = Some(epochSec), raw = setJsonField("exp", Json.int64(epochSec), r#raw) | r })

    pub def withNotBefore(epochSec: Int64, c: JwtClaims): JwtClaims =
        let JwtClaims.JwtClaims(r) = c;
        JwtClaims.JwtClaims({ notBeforeSec = Some(epochSec), raw = setJsonField("nbf", Json.int64(epochSec), r#raw) | r })

    pub def withIssuedAt(epochSec: Int64, c: JwtClaims): JwtClaims =
        let JwtClaims.JwtClaims(r) = c;
        JwtClaims.JwtClaims({ issuedAtSec = Some(epochSec), raw = setJsonField("iat", Json.int64(epochSec), r#raw) | r })

    pub def withJwtId(jti: String, c: JwtClaims): JwtClaims =
        let JwtClaims.JwtClaims(r) = c;
        JwtClaims.JwtClaims({ jwtId = Some(jti), raw = setJsonField("jti", Json.str(jti), r#raw) | r })

    pub def withClaim(key: String, valJson: Json, c: JwtClaims): JwtClaims =
        let JwtClaims.JwtClaims(r) = c;
        JwtClaims.JwtClaims({ raw = setJsonField(key, valJson, r#raw) | r })

    pub def subject(c: JwtClaims): Option[String]    = let JwtClaims.JwtClaims(r) = c; r#subject
    pub def issuer(c: JwtClaims): Option[String]     = let JwtClaims.JwtClaims(r) = c; r#issuer
    pub def audience(c: JwtClaims): Option[String]   = let JwtClaims.JwtClaims(r) = c; r#audience
    pub def expiresAt(c: JwtClaims): Option[Int64]   = let JwtClaims.JwtClaims(r) = c; r#expiresAtSec
    pub def notBefore(c: JwtClaims): Option[Int64]   = let JwtClaims.JwtClaims(r) = c; r#notBeforeSec
    pub def issuedAt(c: JwtClaims): Option[Int64]    = let JwtClaims.JwtClaims(r) = c; r#issuedAtSec
    pub def jwtId(c: JwtClaims): Option[String]      = let JwtClaims.JwtClaims(r) = c; r#jwtId
    pub def rawJson(c: JwtClaims): Json              = let JwtClaims.JwtClaims(r) = c; r#raw

    pub def claimString(key: String, c: JwtClaims): Option[String] =
        Option.flatMap(Json.asString, Json.getField(key, rawJson(c)))

    ///
    /// Converts verified `JwtClaims` into a `Weft.Principal` (reading `sub`, `name`/`email`,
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
                let roleList = match Option.flatMap(Json.asArray, Json.getField("roles", rawJson(c))) {
                    case Some(xs) => List.filterMap(Json.asString, xs)
                    case None     => Nil
                };
                Some(Principal.make(sub, displayName, roleList))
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
        let hdr = Json.obj(("alg", Json.str("HS256")) :: ("typ", Json.str("JWT")) :: Nil);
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
        let baseHdr = ("alg", Json.str(algName)) :: ("typ", Json.str("JWT")) :: Nil;
        let hdrFields = match kidOpt {
            case Some(kid) => ("kid", Json.str(kid)) :: baseHdr
            case None      => baseHdr
        };
        let signingInput = encodeSigningInput(Json.obj(hdrFields), rawJson(c));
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
    /// supporting RSA (`kty: "RSA"`) and Ed25519 (`kty: "OKP"`, `crv: "Ed25519"`) public keys.
    ///
    pub def parseJwks(jwksJson: Json): Result[String, Map[String, PublicKey]] =
        match Option.flatMap(Json.asArray, Json.getField("keys", jwksJson)) {
            case None => Err("JWKS payload missing 'keys' array")
            case Some(keyObjs) =>
                let parsed = List.foldLeft((acc, kJson) -> {
                    match Option.flatMap(Json.asString, Json.getField("kid", kJson)) {
                        case None => acc
                        case Some(kid) =>
                            match parseSingleJwk(kJson) {
                                case Some(pubKey) => Map.insert(kid, pubKey, acc)
                                case None         => acc
                            }
                    }
                }, Map.empty(), keyObjs);
                Ok(parsed)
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
    /// Verifies a JWT against a remote JWKS URL (e.g. Auth0, Clerk, Cognito, Keycloak),
    /// caching the fetched JWKS JSON in `Weft.Cache` for `cacheTtlMs` milliseconds and
    /// automatically performing one cache-busting refetch if an unknown `kid` is encountered.
    ///
    /// 100% pure-testable with `HttpClient.runMock` + `Cache.runPure`!
    ///
    pub def verifyWithJwksUrl(
        jwksUrl: String,
        cacheTtlMs: Int64,
        validation: JwtValidation,
        token: String
    ): Result[String, JwtClaims] \ {HttpClient, Cache, Clock} = {
        let cacheKey = "_weft_jwks:${jwksUrl}";
        def loadKeys(forceRefresh: Bool): Result[String, Map[String, PublicKey]] \ {HttpClient, Cache, Clock} = {
            let cachedOpt = if (forceRefresh) None else Cache.getJson(cacheKey);
            match cachedOpt {
                case Some(j) => parseJwks(j)
                case None =>
                    match HttpClient.send(ClientRequest.get(jwksUrl)) {
                        case Err(e) => Err("Failed to fetch JWKS from ${jwksUrl}: ${e}")
                        case Ok(resp) =>
                            if (not ClientResponse.isSuccess(resp))
                                Err("JWKS endpoint returned HTTP ${ClientResponse.status(resp)}")
                            else
                                match ClientResponse.parseJson(resp) {
                                    case Err(e) => Err("Invalid JWKS JSON: ${e}")
                                    case Ok(j) =>
                                        Cache.putJson(cacheKey, j, Int64.max(1000i64, cacheTtlMs));
                                        parseJwks(j)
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
                        // Key rotation: refetch JWKS once on unknown kid
                        match loadKeys(true) {
                            case Err(e)       => Err(e)
                            case Ok(newKeys)  => verifyWithJwksMap(newKeys, validation, token)
                        }
                    case Err(e) => Err(e)
                }
        }
    }

    // --- Internal JWK & Claim Helpers ---

    def parseSingleJwk(kJson: Json): Option[PublicKey] =
        match Option.flatMap(Json.asString, Json.getField("kty", kJson)) {
            case Some("RSA") =>
                match (
                    Option.flatMap(Json.asString, Json.getField("n", kJson)),
                    Option.flatMap(Json.asString, Json.getField("e", kJson))
                ) {
                    case (Some(nB64), Some(eB64)) =>
                        match (Crypto.base64UrlDecode(nB64), Crypto.base64UrlDecode(eB64)) {
                            case (Ok(nBytes), Ok(eBytes)) =>
                                try {
                                    region rc {
                                        let nArr = Vector.toArray(rc, nBytes);
                                        let eArr = Vector.toArray(rc, eBytes);
                                        unsafe IO {
                                            let modulus = new BigInteger(1, nArr);
                                            let exponent = new BigInteger(1, eArr);
                                            let spec = new RSAPublicKeySpec(modulus, exponent);
                                            Some(KeyFactory.getInstance("RSA").generatePublic(spec))
                                        }
                                    }
                                } catch {
                                    case _: Exception => None
                                }
                            case _ => None
                        }
                    case _ => None
                }
            case Some("OKP") =>
                match (
                    Option.flatMap(Json.asString, Json.getField("crv", kJson)),
                    Option.flatMap(Json.asString, Json.getField("x", kJson))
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
        let h = Crypto.base64UrlEncode(Body.utf8Bytes(Json.encode(hdr)));
        let p = Crypto.base64UrlEncode(Body.utf8Bytes(Json.encode(payload)));
        "${h}.${p}"
    }

    def splitAndDecodeJwt(token: String): Result[String, (Json, Json, String, Vector[Int8])] = {
        let parts = String.splitOn({substr = "."}, String.trim(token));
        match parts {
            case hB64 :: pB64 :: sB64 :: Nil =>
                match (Crypto.base64UrlDecode(hB64), Crypto.base64UrlDecode(pB64), Crypto.base64UrlDecode(sB64)) {
                    case (Ok(hBytes), Ok(pBytes), Ok(sBytes)) =>
                        match (Json.parse(Body.utf8String(hBytes)), Json.parse(Body.utf8String(pBytes))) {
                            case (Ok(hdr), Ok(payload)) =>
                                Ok((hdr, payload, "${hB64}.${pB64}", sBytes))
                            case (Err(e), _) => Err("Invalid JWT header JSON: ${e}")
                            case (_, Err(e)) => Err("Invalid JWT payload JSON: ${e}")
                        }
                    case _ => Err("Malformed JWT Base64URL encoding")
                }
            case _ => Err("JWT must have 3 dot-separated segments")
        }
    }

    def validateClaims(v: JwtValidation, payload: Json, nowSec: Int64): Result[String, JwtClaims] = {
        let JwtValidation.JwtValidation(cfg) = v;
        let subOpt = Option.flatMap(Json.asString, Json.getField("sub", payload));
        let issOpt = Option.flatMap(Json.asString, Json.getField("iss", payload));
        let audOpt = extractAudience(payload);
        let expOpt = Option.flatMap(Json.asInt64, Json.getField("exp", payload));
        let nbfOpt = Option.flatMap(Json.asInt64, Json.getField("nbf", payload));
        let iatOpt = Option.flatMap(Json.asInt64, Json.getField("iat", payload));
        let jtiOpt = Option.flatMap(Json.asString, Json.getField("jti", payload));

        let expOk = match expOpt {
            case None => not cfg#requireExpiration
            case Some(exp) => nowSec <= (exp + cfg#clockSkewSeconds)
        };
        let nbfOk = match nbfOpt {
            case None => true
            case Some(nbf) => (nowSec + cfg#clockSkewSeconds) >= nbf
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
            Ok(JwtClaims.JwtClaims({
                subject      = subOpt,
                issuer       = issOpt,
                audience     = audOpt,
                expiresAtSec = expOpt,
                notBeforeSec = nbfOpt,
                issuedAtSec  = iatOpt,
                jwtId        = jtiOpt,
                raw          = payload
            }))
    }

    def extractAudience(payload: Json): Option[String] =
        match Json.getField("aud", payload) {
            case Some(Json.JString(s)) => Some(s)
            case Some(Json.JArray(xs)) => Option.flatMap(Json.asString, List.head(xs))
            case _                     => None
        }

    def audienceMatches(expected: String, payload: Json): Bool =
        match Json.getField("aud", payload) {
            case Some(Json.JString(s)) => s == expected
            case Some(Json.JArray(xs)) => List.exists(j -> Json.asString(j) == Some(expected), xs)
            case _                     => false
        }

    def headerString(key: String, hdr: Json): Option[String] =
        Option.flatMap(Json.asString, Json.getField(key, hdr))

    def setJsonField(key: String, value: Json, obj: Json): Json =
        match Json.asObject(obj) {
            case Some(m) => Json.JObject(Map.insert(key, value, m))
            case None    => Json.obj((key, value) :: Nil)
        }

}
