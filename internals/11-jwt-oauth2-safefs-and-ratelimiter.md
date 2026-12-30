[← Previous: Chapter 10](10-cookies-sessions-and-csrf.md) · [Table of Contents](README.md) · [Next: Chapter 12 →](12-connection-pools-sqlite-wal-and-savepoints.md)

*Part III · Defense-in-Depth Identity & Edge Security · Chapter 11*

# Stateless Identity (`Auth`, `Jwt`, `OAuth2`/OIDC), `SafeFs` & Anti-Eviction Rate Limiting

> *Stateless tokens, filesystem paths, and rate limiters share one trait: 99% of tutorials stop right before the edge case that attackers actually use—non-zero Base64 pad bits, random `kid` JWKS floods, multi-audience `azp` spoofing, symlinked upload ancestors, `::ffff:` dual-stack proxy IPs, and dummy-key lockout eviction.*

Chapter 10 covered stateful browser sessions and CSRF. Modern web platforms also expose stateless Bearer-JWT APIs, federate login with OAuth 2.0 and OpenID Connect identity providers, stream user file uploads and range downloads against local disks, and rate-limit abusive clients behind reverse-proxy meshes.

In most ecosystems, those four domains pull in a sprawling dependency tree—`nimbus-jose-jwt` or `jjwt`, Spring Security OAuth2, Apache Commons IO, `ipaddress`, and Resilience4j or Bucket4j. Weft implements all four from first principles in **2,652 lines of pure Flix + JDK 21 standard-library classes**:
- [`src/Weft/Auth.flix`](../src/Weft/Auth.flix) (`213` lines) & [`src/Weft/OptionalAuth.flix`](../src/Weft/OptionalAuth.flix) (`130` lines)
- [`src/Weft/Jwt.flix`](../src/Weft/Jwt.flix) (`680` lines) & [`src/Weft/OAuth2.flix`](../src/Weft/OAuth2.flix) (`417` lines)
- [`src/Weft/Internal/SafeFs.flix`](../src/Weft/Internal/SafeFs.flix) (`312` lines)
- [`src/Weft/IpAddr.flix`](../src/Weft/IpAddr.flix) (`140` lines) & [`src/Weft/RateLimiter.flix`](../src/Weft/RateLimiter.flix) (`760` lines)

Let's read every invariant in these seven modules so you can audit, extend, or debug any line of them with total confidence.

---

## 1. Encoding Authorization in Effect Rows (`Auth.flix` & `OptionalAuth.flix`)

In mainstream web frameworks, "who is making this request?" lives in a nullable field or thread-local (`req.user == null` in Express, `SecurityContextHolder.getContext().getAuthentication()` in Spring, `conn.assigns[:current_user]` in Phoenix). Ambient nullable principals create two mirror-image failure modes:
- **Forgotten middleware on a protected handler:** If a refactor drops `requireAuth` from a route group, `req.user` is `null` at runtime—causing either a `500 NullPointerException` or, worse, a fail-open bypass when downstream code treats `null` as "no tenant filter."
- **Accidental `401` on hybrid pages:** Public storefront pages, documentation portals, and community feeds serve anonymous guests *and* customize the navbar or pricing tier when a user happens to be signed in. Mounting a strict `401` middleware breaks anonymous browsing.

Open [`src/Weft/Auth.flix`](../src/Weft/Auth.flix) (`lines 16-64`) and [`src/Weft/OptionalAuth.flix`](../src/Weft/OptionalAuth.flix) (`lines 14-40`). Weft separates those two security postures at compile time into **two distinct algebraic effects** sharing a single immutable `Principal`:

```flix
// src/Weft/Auth.flix:16-18, 23-29
pub eff Auth {
    def principal(): Principal
}

pub enum Principal {
    case Principal({
        id    = String,
        name  = String,
        roles = List[String]
    })
}
```

### 1. Capabilities, Role Guards & Discharge Strategies (`Auth.flix:49-211`)

Look at what happens when a handler calls `Auth.userId(): String \ Auth` or `Auth.requireRole("admin"): Unit \ {Auth, HttpError}`:
- `Auth.userId()` (`line 52`), `Auth.userName()` (`line 53`), `Auth.roles()` (`line 54`), and `Auth.hasRole(role)` (`line 55`) return **non-optional** values (`String`, `List[String]`, `Bool`) carrying `\ Auth` in the function's effect row. If *any* route calling `Auth.userId()` is mounted onto `Server.start` without an `Auth`-discharging middleware, **the Flix compiler rejects the build before the server can even boot!**
- `Auth.requireRole(role)` (`lines 60-64`) and route-level `Auth.guardRole(role, h)` (`lines 208-211`) check `hasRole(role)` (`List.memberOf(role, principalRoles(p))`) and raise `403 Forbidden` via `HttpError.forbidden("Missing required role '${role}'")` when absent.
- Notice the **six symmetric ways** `Auth.flix` can discharge `\ Auth` depending on transport and test context:
  1. **`Auth.runWithPrincipal(p, f)` (`lines 94-99`, plus `Auth.runWithLoader` at `lines 105-111`):** Pure zero-IO test harness—injects a synthetic `Principal` directly into any handler or service test!
  2. **`Auth.bearer(verify, h)` (`lines 151-155`) / `Auth.runWithBearer` (`lines 117-120`):** Extracts `Authorization: Bearer <tok>` via `Req.requireBearerToken()`, runs `verify(token)`, and raises `401 Unauthorized` on missing or invalid tokens (paired with `Jwt.hs256Auth` or `Jwt.jwksAuth`).
  3. **`Auth.session(loadUser, h)` (`lines 161-165`) / `Auth.runWithSession` & `Auth.runWithSessionKey` (`lines 126-130, 135-143`):** Reads `Session.get("_weft_auth_user_id")` (`Auth.sessionUserIdKey()`), resolves the live user via `loadUser(uid)` (so deactivated or role-demoted users lose access immediately!), or raises `401 Unauthorized` for JSON/API routes.
  4. **`Auth.sessionOrRedirect(loginUrl, loadUser, h)` (`lines 171-184`):** SSR browser counterpart to `Auth.session`—redirects unauthenticated visitors with **`303 See Other`** to `loginUrl` without even requiring `HttpError` in the handler's effect row!
  5. **`Auth.fromOptional(h)` (`lines 190-193`):** Zero-re-query API `401` promotion from `OptionalAuth`.
  6. **`Auth.fromOptionalOrRedirect(loginUrl, h)` (`lines 199-203`):** Zero-re-query SSR `303` promotion from `OptionalAuth`!

### 2. Zero-Re-Query Promotion (`OptionalAuth` → `Auth`)

Trace how `OptionalAuth` (`OptionalAuth.flix:14-128`) and `Auth.fromOptional` compose in an SSR or hybrid API router:
1. At the outer router boundary, you mount `Router.withMiddleware(OptionalAuth.session(loadUser))` (or `OptionalAuth.bearer(verifyJwt)`). It runs `loadUser` **once per request**, discharging `OptionalAuth` with `Some(p)` for signed-in users and `None` for anonymous guests (even if an old Bearer token expired, `OptionalAuth.runWithBearer` at `lines 75-84` resolves cleanly to `None` rather than blocking public content with `401`).
2. Public routes read `OptionalAuth.current(): Option[Principal] \ OptionalAuth`, `OptionalAuth.isAuthenticated()`, or `OptionalAuth.hasRole("staff")` to render personalized navbars.
3. Protected sub-routers (`/account/*`, `/admin/*`) attach `Router.withMiddleware(Auth.fromOptional)` (API `401`) or `Router.withMiddleware(Auth.fromOptionalOrRedirect("/login"))` (SSR `303`). Look at the effect signature of `Auth.fromOptional` (`Auth.flix:190-193`):
   ```flix
   pub def fromOptional(h: Handler[ef]): Handler[(ef - Auth) + {OptionalAuth, HttpError}] = () -> {
       let p = OptionalAuth.requireAuth();
       runWithPrincipal(p, h)
   }
   ```
   It subtracts `- Auth`, delegates to the already-resolved `OptionalAuth`, and **never hits PostgreSQL or JWKS a second time!**

---

## 2. Inside `Weft.Jwt`: Algorithm-Typed Signatures, ASN.1 DER Key Specs & The 3-Key JWKS Shield

Open [`src/Weft/Jwt.flix`](../src/Weft/Jwt.flix) (`lines 1-680`). JSON Web Tokens (RFC 7515 JWS / RFC 7519 JWT / RFC 7517 JWK) are notorious across every language ecosystem for subtle cryptographic implementation bugs. Let's walk through the complete anatomy of `Jwt.flix` and see how each classic CVE class is closed structurally.

### 1. Canonical Single-Map `JwtClaims` & Clock-Skew `JwtValidation` (`Jwt.flix:34-135, 552-630`)

Notice how `JwtClaims` is represented (`lines 34-36`):
```flix
pub enum JwtClaims {
    case JwtClaims(Json)
}
```
Why wrap a single `Json` (`JObject`) instead of keeping typed fields `(sub: Option[String], exp: Option[Int64], extra: Map[String, Json])` alongside raw JSON? Because dual representations drift! If a caller writes `Jwt.claims() |> Jwt.withSubject("u1") |> Jwt.withClaim("sub", JString("u2"))`, storing one canonical `JObject` guarantees `Jwt.subject(c)` and the serialized payload bytes can **never disagree**. Meanwhile, `Jwt.toPrincipal(c)` (`lines 96-109`) maps verified claims straight into `Auth.Principal`: requiring `sub`, picking `name` → `email` → `sub` for display name, and extracting string elements from optional `"roles": ["admin", ...]`.

Now inspect `JwtValidation` (`lines 41-48, 113-135`) and `validateClaims` (`lines 574-616`):
- `Jwt.defaultValidation()` sets `expectedIssuer = None`, `expectedAudience = None`, `clockSkewSeconds = 30i64`, and **`requireExpiration = true`** (tokens omitting `"exp"` are rejected by default unless `withRequireExpiration(false)` is explicitly opted into!).
- Look closely at `parseNumericDateClaim` (`lines 552-560`) and `validateClaims` (`lines 574-616`):
  - RFC 7519 §2 defines `NumericDate` (`exp`, `nbf`, `iat`) as JSON numbers (which some IdPs emit with fractional sub-second precision like `1735689600.25`, while malformed tokens might send `"exp": "tomorrow"` or `NaN`/`Infinity`). `parseNumericDateClaim` requires `JNumber(d)` with finite `Float64`, immediately rejecting non-numeric or non-finite `"exp"`, `"nbf"`, or `"iat"` claims with `"Malformed JWT '<field>' claim (expected RFC 7519 NumericDate)"` rather than silently ignoring an unparseable `"exp"`!
  - Time window inequalities apply `clockSkewSeconds` symmetrically (`withClockSkewSeconds` clamps `Int64.max(0i64, secs)` so negative skew can never invert the window):
    - `expOk`: `nowF <= (exp + skewF)`
    - `nbfOk`: `(nowF + skewF) >= nbf`
  - `audienceMatches(expected, payload)` (`lines 625-630`) handles both forms allowed by RFC 7519 §4.1.3: a single `"aud": "my-api"` string *or* a multi-audience `"aud": ["my-api", "billing-api"]` JSON array.

### 2. Why `alg: none` & `RS256 → HS256` Algorithm Confusion Are Unrepresentable (`Jwt.flix:139-240, 279-302, 517-550`)

In the infamous `RS256 → HS256` JWT confusion vulnerability, an application holds an asymmetric RSA public key file and calls a polymorphic `jwt.verify(token, key)` API that switches algorithms based on the *untrusted JWT header's `"alg"` field*. The attacker flips `"alg": "RS256"` to `"alg": "HS256"` and computes an HMAC-SHA256 tag using the server's publicly downloadable RSA public key bytes as the symmetric secret!

Look at `Jwt.flix`: **no untyped `verify(token, key)` function exists anywhere in the module.**
1. `splitAndDecodeJwt` (`lines 517-550`) splits `String.trim(token)` into **strictly 3 dot-separated segments** (`hB64 :: pB64 :: sB64 :: Nil`), decodes all three via **`Crypto.base64UrlDecodeStrict`** (blocking trailing-pad-bit token malleability!), parses `hdr` and `payload` requiring both to be `JObject(_)` (rejecting JSON arrays/primitives), and enforces **RFC 7515 §4.1.11 `"crit"` rejection** (`lines 532-535`):
   ```flix
   if (Option.nonEmpty(jsonField("crit", hdr)))
       Err("Unsupported critical JWT header extension(s) in 'crit'")
   else
       Ok((hdr, payload, "${hB64}.${pB64}", sBytes))
   ```
2. Every verification entrypoint pins **one exact `"alg"` string** and **one exact cryptographic key type**:
   - `verifyHs256(secret: String, ...)` (`lines 146-160`) matches `Some("HS256")` only and compares raw 32-byte tags via `Crypto.constantTimeEqBytes(expectedBytes, sigBytes)`.
   - `verifyRs256(publicKey: PublicKey, ...)` (`lines 167-168`) delegates to `verifyAsymmetric("RS256", "SHA256withRSA", ...)` (`lines 207-240`).
   - `verifyEdDsa(publicKey: PublicKey, ...)` (`lines 173-174`) delegates to `verifyAsymmetric("EdDSA", "Ed25519", ...)`.
   - `verifyWithJwksMap` (`lines 279-302`) accepts **`"RS256"` and `"EdDSA"` ONLY**—rejecting `"HS256"`, `"none"`, or any other `"alg"` string before touching signature verification!

### 3. Verbatim JWK Key Construction: RSA 2048-Bit Guards & Raw ASN.1 DER Ed25519 Synthesis (`Jwt.flix:422-509`)

When an Identity Provider (Auth0, Keycloak, Google, Clerk, Entra ID) publishes `/.well-known/jwks.json`, keys arrive as RFC 7517 / RFC 8037 JSON objects—not PEM files! Read `jwkUsageAllowed` and `parseSingleJwk` verbatim (`Jwt.flix:422-509`) to see how Weft turns raw JSON numbers into JCA `java.security.PublicKey` instances without third-party JOSE libraries:

```flix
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
```

Every single byte in those two JWK parsers earns its keep:
- **Key-usage & duplicate-`kid` hygiene:** `jwkUsageAllowed` skips encryption keys (`"use": "enc"`, which enterprise IdPs often publish in the *same* `jwks.json` alongside signing keys!), requires `"verify"` when `"key_ops"` is specified, and ensures `"alg"` (if present on the JWK) matches `"RS256"` for RSA or `"EdDSA"` for OKP. Up in `parseJwks` (`lines 252-274`), if two signing keys declare the same `"kid"`, `parseJwks` rejects the entire JWKS payload with `Err("Duplicate JWKS key id '${kid}'")` so ambiguous key shadowing never occurs.
- **RSA cryptographic floor:** `new BigInteger(1, nArr)` interprets the unsigned big-endian Base64URL modulus bytes as positive (`signum = 1`), enforcing **`modulus.bitLength() >= 2048`** (RFC 7518 §3.3 minimum, blocking weak 512/1024-bit factorable keys!) and **`exponent >= 3` with `exponent.testBit(0)` (odd)** (rejecting `e = 1`—which makes `m^1 mod n == m` trivial to forge!—and invalid even exponents).
- **Why that exact 12-byte `spkiPrefix` for Ed25519?** RFC 8037 encodes an Ed25519 public key `"x"` as raw 32 bytes, whereas JDK's `KeyFactory.getInstance("Ed25519")` expects an RFC 8410 X.509 `SubjectPublicKeyInfo` ASN.1 DER structure (without awkward big-endian `EdECPoint` coordinate sign-bit reversal!). Decode those 12 bytes by hand so they are never magic to you:
  - `0x30, 0x2a` — outer `SEQUENCE` of `42` (`0x2a`) body bytes (`(2 + 5) + (2 + 33) = 42` body bytes, plus `2` outer tag/length bytes = `44` bytes total SPKI)
  - `0x30, 0x05` — inner `AlgorithmIdentifier` `SEQUENCE` of `5` bytes
  - `0x06, 0x03, 0x2b, 0x65, 0x70` — `OBJECT IDENTIFIER` of `3` bytes encoding **`1.3.101.112`** (`id-Ed25519` per RFC 8410: `1*40 + 3 = 43 = 0x2b`, `101 = 0x65`, `112 = 0x70`)
  - `0x03, 0x21, 0x00` — `BIT STRING` of `33` (`0x21`) bytes: `0x00` (`0` unused padding bits) followed immediately by the 32 raw `xBytes`!

### 4. Verbatim 3-Key JWKS Cache, Single-Flight Lock & 30s Unknown-`kid` Cooldown (`Jwt.flix:329-408`)

```mermaid
sequenceDiagram
    participant Attacker as Attacker (5,000 req/s, forged kid)
    participant API as Jwt.verifyWithJwksUrlWithCooldown
    participant Cache as Weft.Cache (JWKS + Lock + Cooldown)
    participant IdP as Identity Provider /.well-known/jwks.json

    Attacker->>API: Bearer JWT with kid="forged-0001"
    API->>Cache: getJson("_weft_jwks:<url>") -> Hit, but kid "forged-0001" unknown!
    API->>Cache: get("_weft_jwks_cooldown:<url>") -> None
    API->>Cache: put("_weft_jwks_cooldown:<url>", "1", 30000ms)
    API->>Cache: tryLock("_weft_jwks_lock:<url>", owner, 10000ms) -> true
    API->>IdP: 1 GET /.well-known/jwks.json
    IdP-->>API: 200 OK -> parseJwks(j) validated BEFORE Cache.putJson!
    API-->>Attacker: Err("Unknown JWKS key id 'forged-0001'") -> 401
    Attacker->>API: Next 149,999 requests with kid="forged-0002..99999"
    API->>Cache: Cooldown key active! Zero outbound HTTP calls for 30s!
    API-->>Attacker: Instant <0.05ms 401 Unauthorized!
```

Read `verifyWithJwksUrlWithCooldown` verbatim (`Jwt.flix:329-408`):

```flix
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
```

Notice how all four production requirements interlock here:
1. **Poison-proof caching:** `fetchAndValidate` runs `parseJwks(j)` *before* `Cache.putJson(cacheKey, j, safeTtl)`. If your IdP suffers a transient outage and returns a `200 OK` HTML captive-portal error or empty JSON, your existing cached keys are never poisoned.
2. **Cold-boot single-flight lock (`_weft_jwks_lock:<url>`, 10s TTL):** Double-checks `Cache.getJson(cacheKey)` after acquiring `Cache.tryLock` so concurrent requests waking up don't re-fetch what the lock winner just populated.
3. **Instant IdP key rotation + 30s outbound amplification shield (`_weft_jwks_cooldown:<url>`):** When your IdP legitimately rotates signing keys, the very first request carrying the new `kid` triggers `"Unknown JWKS key id..."`, sees `onCooldown == false`, sets the 30-second cooldown key *before* calling `loadKeys(true)`, fetches the rotated JWKS, and verifies the user seamlessly! Yet if an attacker sprays 10,000 requests/second with random `kid` values to make your API DDoS Auth0/Keycloak (and get your IP rate-limited by your own IdP!), 9,999.97 req/s hit `onCooldown == true` and abort in `<0.05ms` with zero network I/O!
4. **100% Pure Effect Testability:** Because the signature is `\ {HttpClient, Cache, Clock}`, Weft's own test suite verifies cold load, key rotation, cooldown throttling, and malformed-`200` JSON cache-poison rejection deterministically using `HttpClient.runRecording` / `HttpClient.runMock` + `Cache.runPure` + `TestEffects.runFixedClock` with **zero sockets and zero `Thread.sleep`!**

---

## 3. Inside `Weft.OAuth2`: RFC 7636 PKCE, Session Binding & OIDC `azp` Defense

Open [`src/Weft/OAuth2.flix`](../src/Weft/OAuth2.flix) (`lines 1-417`). `OAuth2.flix` implements the full OAuth 2.0 Authorization Code + **PKCE (`S256`)** and OpenID Connect 1.0 verification flow (including turnkey `OAuth2.github` and `OAuth2.google` provider presets at `lines 112-136`).

Trace the four cryptographic bindings across a login handshake:

1. **PKCE `S256` Challenge Math (`generatePkce`, `OAuth2.flix:157-165`):**
   ```flix
   pub def generatePkce(): PkceChallenge \ Random = {
       let verifier = Random.tokenBase64Url(48);
       let challenge = Crypto.base64UrlEncode(Crypto.sha256(Body.utf8Bytes(verifier)));
       PkceChallenge.PkceChallenge({
           verifier  = verifier,
           challenge = challenge,
           method    = "S256"
       })
   }
   ```
   `Random.tokenBase64Url(48)` generates 48 CSPRNG bytes encoded as **64 URL-safe Base64 characters** (right inside RFC 7636 §4.1's `43..128` character requirement with 384 bits of entropy!). Only `code_challenge = BASE64URL(SHA256(ASCII(verifier)))` and `code_challenge_method=S256` travel over the browser redirect (`authorizationUrlWithNonce`, `lines 218-252`).
2. **Session-Bound `state`, `pkceVerifier`, and OIDC `nonce` (`startOidcAuth`, `OAuth2.flix:200-206`):**
   `OAuth2.startOidcAuth(cfg)` mints a 24-byte `state` (`192` bits), a `PkceChallenge`, and a 24-byte OIDC `nonce`, returning `(authorizationUrl, state, pkce, nonce)`. Your `/auth/login` handler stores `state`, `pkceVerifier(pkce)`, and `nonce` inside the caller's `Session` before returning `Response.seeOther(authorizationUrl)`.
3. **Constant-Time Login-CSRF Check & Back-Channel Code Exchange (`verifyState` & `exchangeCode`, `OAuth2.flix:258-259, 267-310`):**
   On `GET /auth/callback?code=...&state=...`, your callback handler checks **`OAuth2.verifyState(expectedState, receivedState)`** (`not String.isEmpty(expectedState) and Crypto.constantTimeEq(expectedState, receivedState)`—blocking OAuth Login-CSRF where an attacker tricks a victim's browser into logging into the *attacker's* social account!), removes the one-time `state`/`verifier`/`nonce` keys from `Session`, and calls `OAuth2.exchangeCode(cfg, code, Some(verifier))`, which `POST`s `grant_type=authorization_code` + `code_verifier` over `HttpClient` to `tokenUrl`.
4. **OIDC Core §3.1.3.7 & Multi-Audience `azp` Defense (`verifyIdTokenStr`, `OAuth2.flix:369-415`):**
   Read lines `384-413` of `verifyIdTokenStr` verbatim:
   ```flix
   match Jwt.verifyWithJwksUrl(jwks, jwksCacheTtlMs, validation, rawIdToken) {
       case Err(e) => Err("OIDC ID token verification failed: ${e}")
       case Ok(claims) =>
           let payload = Jwt.rawJson(claims);
           let isMultiAud = match FromJson.getAtKey("aud", payload) {
               case Ok(JArray(auds)) => Vector.length(auds) > 1
               case _                => false
           };
           let azpOk = match FromJson.getAtKey("azp", payload) {
               case Ok(azpJson) =>
                   (FromJson.fromJson(azpJson): Result[_, String]) == Ok(c#clientId)
               case Err(_) =>
                   not isMultiAud
           };
           if (not azpOk)
               Err("OIDC ID token verification failed: 'azp' claim must match client_id")
           else
               match expectedNonceOpt {
                   case None => Ok(claims)
                   case Some(expectedNonce) =>
                       match Jwt.claimString("nonce", claims) {
                           case Some(receivedNonce) if verifyNonce(expectedNonce, receivedNonce) =>
                               Ok(claims)
                           case Some(_) =>
                               Err("OIDC ID token verification failed: 'nonce' mismatch")
                           case None =>
                               Err("OIDC ID token verification failed: missing required 'nonce' claim")
                       }
               }
   }
   ```
   **Why does OIDC Core §3.1.3.7 clauses 4–5 mandate that `azp` (Authorized Party) check?**
   In enterprise SSO ecosystems (Google Workspace, Kubernetes/Dex, Keycloak SSO realms), an IdP sometimes mints an `id_token` whose `"aud"` array lists *multiple* federated relying parties: `"aud": ["mobile-client", "admin-portal"]`, with `"azp": "mobile-client"`. If `"admin-portal"` only checks that `"aud"` *contains* `"admin-portal"`, a compromised or third-party `"mobile-client"` can replay that `id_token` directly against `"admin-portal"`! `verifyIdTokenStr` enforces both rules:
   - If `"aud"` has `> 1` audience entries, `"azp"` **must** be present; and
   - Whenever `"azp"` is present (even on single-audience tokens!), `"azp"` **must** equal `c#clientId`—followed by constant-time `verifyNonce(expectedNonce, receivedNonce)` (`lines 177-178, 403-411`).

---

## 4. Inside `SafeFs.flix`: Five-Layer Path Traversal, Ancestor-Symlink & Atomic-Replace Defense

Open [`src/Weft/Internal/SafeFs.flix`](../src/Weft/Internal/SafeFs.flix) (`lines 1-312`). Every local filesystem operation in Weft—`StaticFiles` asset & HTTP `206 Partial Content` range serving, `Storage.runWithDir`, and `RequestStream.copyToLocalFile`—routes through `SafeFs`'s five entrypoints:
1. `sanitizeRelPath(enableDotfiles, rawPath)` (`lines 27-40`)
2. `resolveReadableUnder(root, cleanRel)` & `resolveReadable(rootDir, cleanRel)` (`lines 79-96, 140-144`)
3. `resolveDeletableUnder(root, cleanRel)` (`lines 103-135`)
4. `prepareWriteTarget(rootDir, cleanRel)` (`lines 150-206`) + `atomicReplace` & `makeTempSibling` (`lines 212-233, 250-253`)
5. `streamFileSlice(filePath, startOffset, length, writer)` (`lines 269-310`)

### Why `Path.normalize().startsWith(root)` Is Broken in Java NIO

Almost every Java tutorial confines user paths with `Path cand = root.resolve(rel).normalize(); if (!cand.startsWith(root)) throw ...`. On POSIX filesystems, that has **three fatal holes**:
1. **Lexical blindness to existing symlinks:** `Path.normalize()` never stats the disk! If `uploads/shared` is a symlink pointing to `/etc/cron.d`, `root.resolve("shared/job").normalize()` lexically begins with `root` and writes straight into `/etc/cron.d/job`.
2. **The `Files.createDirectories` pre-creation Catch-22:** When uploading a *new* nested key `"avatars/2026/12/ada.png"`, neither `2026/12` nor `ada.png` exists yet—so `target.toRealPath()` throws `NoSuchFileException`. If you call `Files.createDirectories(target.getParent())` *first* and check `toRealPath()` afterward, **`createDirectories` has already traversed any symlink in `avatars` and created `2026/12` inside `/etc` on the host OS!**
3. **Unlinking external targets on `delete`:** If you resolve `toRealPath()` before `Files.delete(...)` on a symlink inside `root` that points to `/srv/secrets/key.pem`, `Files.delete(realPath)` deletes `/srv/secrets/key.pem` instead of unlinking the symlink!

### Tracing All Five Entrypoints in `SafeFs.flix`

1. **`sanitizeRelPath(enableDotfiles, rawPath)` (`lines 27-40`):**
   Rejects any path containing `\` (blocking Windows/mixed-separator confusion!) or `\u0000` NUL bytes, splits on `/`, strips empty segments, and requires every segment `seg` to satisfy `seg != "." and seg != ".." and (enableDotfiles or not String.startsWith({prefix = "."}, seg))`—blocking `.env`, `.git/config`, `.ssh/authorized_keys`, and `.htaccess` leaks by default!
2. **`resolveReadableUnder(root, cleanRel)` (`lines 79-96`):**
   Rejects empty `cleanRel`, checks `cand.startsWith(root)` and `Files.isRegularFile(cand, linkOpts)`, resolves all symlinks via **`let real = cand.toRealPath(linkOpts)`**, and requires **`real.startsWith(root) and Files.isReadable(real)`**. Any symlink escaping canonical `root` (or pointing to a directory, FIFO pipe, or device node!) returns `None`.
3. **`resolveDeletableUnder(root, cleanRel)` (`lines 103-135`):**
   Verifies `parent.toRealPath(linkOpts).startsWith(root)` (so we never traverse an escaping parent directory symlink!), and then inspects `cand` **without following a leaf symlink**:
   ```flix
   if (not parentOk)
       None
   else if (Files.isSymbolicLink(cand))
       Some(cand)
   else if (Files.isRegularFile(cand, noFollow))
       Some(cand)
   else
       None
   ```
   If `cand` is a symlink, `Storage.delete` unlinks the symlink *entry itself* (`cand`) without ever touching its target; if `cand` is a directory, `resolveDeletableUnder` refuses deletion (`None`).
4. **`prepareWriteTarget(rootDir, cleanRel)` + `makeTempSibling` + `atomicReplace` (`lines 150-253`):**
   Read the `NOFOLLOW_LINKS` deepest-existing-ancestor climb inside `prepareWriteTarget` (`lines 168-177`, followed by directory creation and TOCTOU re-verification at `lines 179-198`):
   ```flix
   def existingAncestorOk(p: Path): Bool \ IO =
       if (Objects.isNull(p))
           true
       else if (Files.exists(p, noFollow) or Files.isSymbolicLink(p))
           if (Files.isSymbolicLink(p))
               Files.exists(p, linkOpts) and p.toRealPath(linkOpts).startsWith(root)
           else
               p.toRealPath(linkOpts).startsWith(root)
       else
           existingAncestorOk(p.getParent());
   ```
   Look at the precision of `Files.exists(p, noFollow) or Files.isSymbolicLink(p)`: default `Files.exists(p)` returns **`false`** on a *dangling* symlink pointing to a non-existent external directory (`/etc/new_dir`)! Checking `Files.isSymbolicLink(p)` catches dangling symlinks too, while `p.toRealPath(linkOpts).startsWith(root)` proves the deepest existing ancestor stays inside `root` *before* `Files.createDirectories(parent)` is called—and then **re-verifies `parent.toRealPath(linkOpts).startsWith(root)` and `target`** *after* directory creation to close concurrent TOCTOU swap windows! Writes then stream into `makeTempSibling` (`Files.createTempFile(parentDir, ".${prefix}-", ".tmp")`, atomic `O_CREAT | O_EXCL` on the same mount) and commit via `atomicReplace` (`ATOMIC_MOVE + REPLACE_EXISTING`, falling back to `REPLACE_EXISTING` and `safeDelete(tmpPath)` on error).
5. **Bounded-Heap `streamFileSlice` (`lines 269-310`):**
   Opens a `FileChannel`, validates `startOffset >= 0 and startOffset + length <= ch.size()` up front (throwing `IOException` if a file was concurrently truncated before streaming), seeks to `startOffset`, and streams into `StreamWriter` using a single region-allocated **16 KiB (`16384`-byte)** `ByteBuffer`—serving multi-gigabyte video HTTP `Range` requests with constant 16 KiB memory overhead and guaranteed `ch.close()` cleanup on client disconnect.

---

## 5. Inside `IpAddr.flix` & `RateLimiter.flix`: Bit-Mask CIDR Math & Anti-Eviction Throttling

### 1. Zero-DNS Dual-Stack CIDR Bit-Mask Math (`IpAddr.flix:1-140` & `Request.flix:106-156`)

Open [`src/Weft/IpAddr.flix`](../src/Weft/IpAddr.flix) (`lines 1-140`). As we saw in `Request.clientIp` (`Request.flix:106-156`), trusted-proxy IP extraction checks that the physical TCP socket peer `remoteAddr` matches `trustedProxies`, then walks `X-Forwarded-For` hops **from right to left** (`List.reverse(hops)`), stopping at the first hop where `not IpAddr.matchesAnyRule(explicitRules, hop)`.

Why write `IpAddr.flix` instead of calling `java.net.InetAddress.getByName(hop)`? Because `InetAddress.getByName` triggers a **blocking outbound DNS lookup** whenever `hop` is a hostname rather than an IP literal—allowing `X-Forwarded-For: evil.attacker.dns` to stall worker threads and leak internal network reconnaissance via DNS SSRF!

Read `isIpv4Mapped`, `normalizeIpBytes`, `matchPrefixBits`, and `matchAlignedCidr` verbatim (`IpAddr.flix:48-105`):

```flix
def isIpv4Mapped(bs: Vector[Int8]): Bool =
    Vector.length(bs) == 16 and
    Vector.get(0, bs) == 0i8 and Vector.get(1, bs) == 0i8 and
    Vector.get(2, bs) == 0i8 and Vector.get(3, bs) == 0i8 and
    Vector.get(4, bs) == 0i8 and Vector.get(5, bs) == 0i8 and
    Vector.get(6, bs) == 0i8 and Vector.get(7, bs) == 0i8 and
    Vector.get(8, bs) == 0i8 and Vector.get(9, bs) == 0i8 and
    Vector.get(10, bs) == -1i8 and Vector.get(11, bs) == -1i8

def normalizeIpBytes(bs: Vector[Int8]): Vector[Int8] =
    if (isIpv4Mapped(bs))
        Vector#{Vector.get(12, bs), Vector.get(13, bs), Vector.get(14, bs), Vector.get(15, bs)}
    else
        bs

def matchPrefixBits(net: Vector[Int8], ip: Vector[Int8], prefixLen: Int32): Bool = {
    let len = Vector.length(net);
    let maxBits = len * 8;
    if (Vector.length(ip) != len or prefixLen < 0 or prefixLen > maxBits)
        false
    else {
        let fullBytes = prefixLen / 8;
        let remBits = Int32.modulo(prefixLen, 8);
        def checkBytes(i: Int32): Bool =
            if (i >= fullBytes) true
            else if (Vector.get(i, net) != Vector.get(i, ip)) false
            else checkBytes(i + 1);
        if (not checkBytes(0))
            false
        else if (remBits == 0)
            true
        else {
            let mask = Int32.bitwiseAnd(Int32.leftShift(255, 8 - remBits), 255);
            let nb = Int32.bitwiseAnd(Int8.toInt32(Vector.get(fullBytes, net)), mask);
            let ib = Int32.bitwiseAnd(Int8.toInt32(Vector.get(fullBytes, ip)), mask);
            nb == ib
        }
    }
}

def matchAlignedCidr(netRaw: Vector[Int8], ipRaw: Vector[Int8], prefixLen: Int32): Bool =
    if (Vector.length(netRaw) == 4) {
        // IPv4 rule (e.g. 10.0.0.0/8) matches IPv4 and IPv4-mapped IPv6 (::ffff:10.x.y.z)
        let ipNorm = normalizeIpBytes(ipRaw);
        matchPrefixBits(netRaw, ipNorm, prefixLen)
    } else if (Vector.length(netRaw) == 16) {
        if (Vector.length(ipRaw) == 16) {
            // IPv6 rule vs IPv6 address (including ::ffff:a.b.c.d): compare full 128-bit prefix
            matchPrefixBits(netRaw, ipRaw, prefixLen)
        } else if (Vector.length(ipRaw) == 4 and isIpv4Mapped(netRaw) and prefixLen >= 96 and prefixLen <= 128) {
            // IPv4-mapped IPv6 rule confined to ::ffff:0:0/96 (e.g. ::ffff:10.0.0.0/104) vs IPv4
            matchPrefixBits(normalizeIpBytes(netRaw), ipRaw, prefixLen - 96)
        } else {
            false
        }
    } else {
        false
    }
```

Trace the bit-level precision of those 58 lines:
1. **Embedded IPv4-in-IPv6 Expansion (`expandEmbeddedIpv4`, `lines 121-138`):** Dual-stack Linux/macOS sockets regularly report IPv4 peers as `::ffff:10.0.4.12` (and link-local IPv6 peers with `%eth0` zone suffixes or `[::1]` brackets). `stripZoneId` strips `%...`, `parseIpBytes` unwraps `[...]`, and `expandEmbeddedIpv4` rewrites trailing dotted-quad `10.0.4.12` into hex groups `0a00:040c` before calling Flix's pure `Net.IpAddr.fromString`—zero DNS, zero exceptions!
2. **Symmetric Dual-Stack Alignment (`matchAlignedCidr`):** Notice that `0xff` in signed `Int8` is **`-1i8`** (`line 55`). `isIpv4Mapped` detects the 96-bit `::ffff:0:0/96` prefix (`10` zero bytes + two `-1i8` bytes) and `matchAlignedCidr` handles *both* directions: an IPv4 CIDR rule `"172.16.0.0/12"` matches a dual-stack socket `"::ffff:172.20.1.9"`, *and* an IPv4-mapped CIDR rule `"::ffff:10.0.0.0/104"` (`prefixLen >= 96`) matches pure IPv4 `"10.0.5.1"` at `prefixLen - 96 = 8`!
3. **Sub-Byte Boundary Masking (`matchPrefixBits`, `lines 80-84`):** For `"172.16.0.0/12"`, `fullBytes = 12 / 8 = 1` (byte `0` must equal `172`) and `remBits = 12 mod 8 = 4`. `mask = (255 << (8 - 4)) & 255 = 0xF0` (`1111_0000₂`). Note why `& 255` (`Int32.bitwiseAnd(..., 255)`) is essential on signed `Int8.toInt32`: a byte `>= 128` (like `172 = -84i8`) sign-extends to `0xFFFFFFAC` in `Int32`, and masking both `nb` and `ib` with `0xF0` (`0x000000F0`) simultaneously zeroes the upper 24 sign-extension bits *and* the lower `8 - remBits` host bits!

### 2. Pure Window Transitions, Anti-Eviction Min-Heap & Atomic SQL Upsert (`RateLimiter.flix:1-760`)

Open [`src/Weft/RateLimiter.flix`](../src/Weft/RateLimiter.flix) (`lines 1-760`). Like `SessionStore`, `RateLimiter` (`hit`, `peek`, `reset`, `pruneExpired`) separates a pure fixed-window transition kernel (`evalHit` and `evalPeek`, `lines 250-289`) from four interchangeable backends: `runPure` (`lines 353-364`), `runInMemory` (`lines 490-593`), `runWithDb` (`lines 622-686`), and distributed Lua-backed `Redis.runRateLimiter` (Chapter 16).

#### A. Pure Fixed-Window Transition (`evalHit`, `RateLimiter.flix:250-270`) & HTTP Headers (`lines 163-189, 743-758`)
- `evalHit(existing, maxRequests, windowMs, nowMs)` checks `case Some((hits, resetMs)) if nowMs < resetMs => (hits, resetMs)`; otherwise starts a fresh window `(0, nowMs + safeWin)`. If `curHits < safeMax`, it increments `nextHits = curHits + 1` and returns `makeDecision(true, safeMax, safeMax - nextHits, resetAt, 0i64)`. Once `curHits >= safeMax`, it leaves `curHits` capped without integer overflow and returns `makeDecision(false, safeMax, 0, resetAt, Int64.max(0i64, resetAt - nowMs))`.
- `RateLimiter.applyHeaders(d, res)` (`lines 180-189`) attaches `X-RateLimit-Limit`, `X-RateLimit-Remaining`, and ceiling-rounded Unix-second `X-RateLimit-Reset` (`(resetAtMs(d) + 999i64) / 1000i64`) to *every* response, plus ceiling-rounded `Retry-After` (`Int64.max(1i64, (retryAfterMs(d) + 999i64) / 1000i64)`) whenever blocked—while `tooManyRequestsResponse` (`lines 743-758`) content-negotiates `429 Too Many Requests` via `Accept.prefersHtml(req)` into styled HTML for browsers or `{"status":429,"reason":"Too Many Requests","error":...,"retryAfterMs":...}` JSON for APIs!

#### B. Verbatim Anti-Eviction Min-Heap (`evictRateBucketLocked`, `RateLimiter.flix:397-463`)

Here is a subtle adversarial attack that defeats ordinary bounded LRU / min-heap rate limiters—**especially per-account login limiters** (`RateLimiter.enforce(loginCfg, email)`):
1. An attacker brute-forcing `ceo@acme.com` hits 5 failed attempts and gets locked out for 15 minutes (`resetAtMs = t0 + 15m`, `isBlocked = true`).
2. Suppose `maxEntries = 100,000`. The attacker now sends **1 single failed login attempt each** for `dummy-1@x` through `dummy-100000@x` (`resetAtMs = t0 + 15m + 2s`, `hits = 1`, `isBlocked = false`).
3. In a naive min-heap ordered purely by `resetAtMs` (or an LRU cache!), **`ceo@acme.com` has the earliest `resetAtMs` (and oldest access time)**—so inserting `dummy-100000@x` **evicts `ceo@acme.com`'s lockout bucket**, resetting `ceo@acme.com` back to 5 fresh password guesses over and over!

Read `evictRateBucketLocked` verbatim (`RateLimiter.flix:397-463`) to see how Weft defeats dummy-key lockout eviction:

```flix
def evictRateBucketLocked(
    nowMs: Int64,
    maxEntries: Int32,
    buckets: ConcurrentHashMap[String, JObject],
    heap: PriorityQueue[JObject]
): Unit \ IO = {
    // 1. Drain expired entries from the top of the min-heap in O(log N) each
    def popExpired(): Unit \ IO = {
        let head = heap.peek();
        if (Objects.isNull(head)) ()
        else {
            let (resetMs, key): (Int64, String) = unchecked_cast(head as (Int64, String));
            let curRaw = buckets.get(key);
            if (Objects.isNull(curRaw)) {
                let _ = heap.poll();
                popExpired()
            } else {
                let (_, curReset, _): (Int32, Int64, Bool) = unchecked_cast(curRaw as (Int32, Int64, Bool));
                if (curReset != resetMs) {
                    let _ = heap.poll();
                    popExpired()
                } else if (nowMs >= resetMs) {
                    let _ = heap.poll();
                    let _ = buckets.remove(key, curRaw);
                    popExpired()
                } else ()
            }
        }
    };
    popExpired();

    // 2. If still at capacity, scan the expiry heap to evict the earliest-expiring
    //    UNBLOCKED bucket before ever evicting an active lockout bucket, preventing
    //    dummy-lockout heap-prefix attacks from evicting a locked-out target account.
    if (buckets.size() >= maxEntries) {
        def probe(rem: Int32, deferredBlocked: List[JObject]): Unit \ IO = {
            let top = if (rem <= 0) unchecked_cast(null as JObject) else heap.poll();
            if (Objects.isNull(top)) {
                // Fallback: evict the earliest blocked entry only if NO unblocked entries were found
                match List.reverse(deferredBlocked) {
                    case firstBlocked :: restBlocked =>
                        let (_, bKey): (Int64, String) = unchecked_cast(firstBlocked as (Int64, String));
                        let _ = buckets.remove(bKey);
                        List.forEach(item -> { let _ = heap.offer(item); () }, restBlocked)
                    case Nil => ()
                }
            } else {
                let (resetMs, key): (Int64, String) = unchecked_cast(top as (Int64, String));
                let curRaw = buckets.get(key);
                if (Objects.isNull(curRaw)) {
                    probe(rem - 1, deferredBlocked)
                } else {
                    let (_, curReset, isBlocked): (Int32, Int64, Bool) = unchecked_cast(curRaw as (Int32, Int64, Bool));
                    if (curReset != resetMs) {
                        probe(rem - 1, deferredBlocked)
                    } else if (not isBlocked) {
                        let _ = buckets.remove(key, curRaw);
                        List.forEach(item -> { let _ = heap.offer(item); () }, deferredBlocked)
                    } else {
                        probe(rem - 1, top :: deferredBlocked)
                    }
                }
            }
        };
        probe(heap.size() + 1, Nil)
    } else ()
}
```

Trace `probe` against the dummy-key flood:
- Each live bucket stores `(nextHits, nextReset, isBlockedNow)` where `isBlockedNow = nextHits >= Int32.max(1, maxReqs)` (`line 513`). Notice `heap.offer` is only called when `heapChanged` (`oldReset != nextReset` or `None`, `lines 516-524`), so repeated hits within the same window don't even allocate duplicate heap nodes!
- When capacity is full after `popExpired()`, `probe` polls `(resetMs, key)` from `heap`. Whenever it encounters an active lockout (`isBlocked == true`), it **defers** `top` onto `deferredBlocked` and keeps probing until it finds the earliest-expiring *unblocked* probe bucket (`not isBlocked`), removes *that* unblocked bucket, and restores all `deferredBlocked` lockouts back onto `heap`! Only in the extreme case where 100% of all `maxEntries` buckets are active lockouts does it fall back to `List.reverse(deferredBlocked)` (`firstBlocked`).

#### C. Single-Roundtrip Atomic SQL Upsert (`RateLimiter.runWithDb`, `RateLimiter.flix:600-686`)

Finally, look at `RateLimiter.runWithDb` (migration version **`1006`**, `_weft_rate_limits (key TEXT PRIMARY KEY, hits INTEGER NOT NULL, reset_at_ms BIGINT NOT NULL)`). If a SQL rate limiter executed `SELECT hits ...` followed by `UPDATE _weft_rate_limits SET hits = ?`, two concurrent requests arriving simultaneously would read the same `hits` count and lose increments!

Instead, `RateLimiter.runWithDb` (`lines 632-664`) executes **one atomic `INSERT ... ON CONFLICT(key) DO UPDATE ... RETURNING hits, reset_at_ms`** inside `Db.transaction`:

```sql
INSERT INTO _weft_rate_limits (key, hits, reset_at_ms) VALUES (?, 1, ?)
ON CONFLICT(key) DO UPDATE SET
  hits = CASE
    WHEN _weft_rate_limits.reset_at_ms <= ? THEN 1
    WHEN _weft_rate_limits.hits <= ? THEN _weft_rate_limits.hits + 1
    ELSE _weft_rate_limits.hits
  END,
  reset_at_ms = CASE
    WHEN _weft_rate_limits.reset_at_ms <= ? THEN ?
    ELSE _weft_rate_limits.reset_at_ms
  END
RETURNING hits, reset_at_ms
```

Study that `CASE` expression:
- If the old window expired (`reset_at_ms <= nowMs`), it atomically resets `hits = 1` and `reset_at_ms = freshReset` in place!
- If the window is active and `hits <= safeMax`, it increments `hits` up to `safeMax + 1` (so `hits <= safeMax` means `allowed = true` with `remaining = safeMax - hits`, while `hits == safeMax + 1` means `allowed = false` without ever overflowing `INTEGER` under sustained floods!).
- Because PostgreSQL acquires a row-level lock during `ON CONFLICT DO UPDATE` and SQLite serializes `Db.transaction` on `writerConn`, **zero increments can ever be lost under concurrent load**, in a single SQL roundtrip portable across both SQLite and PostgreSQL!

---

## 6. Summary of Part III Defense-in-Depth Controls

| Threat Vector | Where Naive Implementations Break | Exact Weft Mechanism & Location |
|---|---|---|
| **JWT Algorithm Confusion & Malleable Blacklists** | Generic `verify(tok, key)` trusts header `alg`; lenient Base64 ignores low pad bits | Separate `verifyHs256`/`verifyRs256`/`verifyEdDsa`/`verifyWithJwksMap` + `Crypto.base64UrlDecodeStrict` (`Jwt.flix:146-302, 521-525`) |
| **Weak JWK Keys & Unknown-`kid` IdP DDoS** | Accepts 1024-bit RSA or `"use": "enc"` keys; refetches JWKS on every forged `kid` | RSA `>= 2048`-bit & odd `e >= 3`, raw ASN.1 DER Ed25519 SPKI, validate-before-cache + 30s `_weft_jwks_cooldown` (`Jwt.flix:329-509`) |
| **OAuth Login-CSRF & Multi-Audience ID-Token Replay** | Non-constant-time `state` check; skips OIDC `azp` when `aud` is an array | `S256` PKCE + `verifyState` + `verifyIdTokenStr` mandatory `azp == clientId` & constant-time `nonce` (`OAuth2.flix:157-415`) |
| **Ancestor Symlink & TOCTOU Upload Escapes** | `Path.normalize()` ignores symlinks; `createDirectories` follows escaping symlinks | `NOFOLLOW_LINKS` `existingAncestorOk` *before* `createDirectories` + post-creation `toRealPath` + sibling `ATOMIC_MOVE` (`SafeFs.flix:150-253`) |
| **Spoofed `X-Forwarded-For` & DNS SSRF** | Reads leftmost XFF token; calls `InetAddress.getByName` (triggers DNS!) | Pure bit-mask CIDR + `::ffff:` dual-stack normalization (`IpAddr.flix:48-138`) + right-to-left hop walk (`Request.flix:106-156`) |
| **Dummy-Key Lockout Eviction** | Attacker sprays 100k dummy keys to evict their own locked-out account from heap/LRU | `evictRateBucketLocked` defers `isBlocked` buckets and evicts unblocked probe keys first (`RateLimiter.flix:397-463`) |

That completes **Part III**. We now descend into **Part IV (Chapters 12–16)**—the relational persistence, SQL AST, live schema diffing, transactional outbox, and zero-dependency wire-driver core of Weft.

---

[← Previous: Chapter 10](10-cookies-sessions-and-csrf.md) · [Table of Contents](README.md) · [Next: Chapter 12 →](12-connection-pools-sqlite-wal-and-savepoints.md)
