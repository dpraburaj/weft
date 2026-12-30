[← Previous: Chapter 09](09-view-engine-and-progressive-htmx.md) · [Table of Contents](README.md) · [Next: Chapter 11 →](11-jwt-oauth2-safefs-and-ratelimiter.md)

*Part III · Defense-in-Depth Identity & Edge Security · Chapter 10*

# Cryptographic Cookies, Lazy Sessions, Fixation Rotation & Dual-Layer CSRF

> *Authentication bugs almost never break SHA-256. They exploit the seam where a sibling subdomain tosses a broader cookie ahead of yours, a signed `username` cookie gets pasted into `role`, a slow tab resurrects a logged-out session row, or a login handler forgets to rotate the pre-login CSRF token.*

Browser-based stateful authentication—signed cookies, server-side sessions, password hashing, one-shot flash messages, and Cross-Site Request Forgery (CSRF) defense—looks deceptively simple from 10,000 feet. Down in the trenches of RFC 6265, HTTP/2 multi-line headers, multi-tab concurrency, rolling secret rotations, and browser privacy headers, naive implementations harbor half a dozen subtle vulnerabilities.

When you maintain a web framework over years, you quickly discover that security bugs hide in **boundary mismatches**:
- Java's `javax.crypto.spec.SecretKeySpec` disagrees with RFC 2104 on zero-length HMAC keys.
- Browsers sort `Cookie` headers by path length and creation age, while naive server parsers overwrite map entries left-to-right.
- Two HTTP tabs mutate the same session simultaneously while one of them logs out.
- Privacy extensions strip `Origin` to `"null"` on legitimate same-origin `POST`s—the exact same header value sent by a malicious `<iframe sandbox="allow-forms">` attack.

In this chapter, we open all 1,964 lines of Weft's stateful browser identity stack—[`src/Weft/Crypto.flix`](../src/Weft/Crypto.flix) (`343` lines), [`src/Weft/Cookie.flix`](../src/Weft/Cookie.flix) (`219` lines), [`src/Weft/Session.flix`](../src/Weft/Session.flix) (`614` lines), [`src/Weft/SessionStore.flix`](../src/Weft/SessionStore.flix) (`465` lines), and [`src/Weft/Csrf.flix`](../src/Weft/Csrf.flix) (`323` lines)—and dissect every primitive, state transition, and concurrency guard from bottom to top.

---

## 1. Inside `Weft.Crypto`: Constant-Time Primitives, Purpose-Bound HMACs & PBKDF2 DoS Caps

Open [`src/Weft/Crypto.flix`](../src/Weft/Crypto.flix) (`lines 1-343`). Rather than pulling in BouncyCastle or external password-hashing jars, `Weft.Crypto` builds directly on JDK 21's `java.security` and `javax.crypto` providers, wrapping their sharp edges in total, pure-looking Flix functions (isolated inside `region rc` blocks). Five mechanisms in this file deserve line-by-line mastery.

### 1. Constant-Time Byte Comparison (`constantTimeEqBytes`, `Crypto.flix:81-94`)

Standard `a == b` string or vector equality short-circuits on the first mismatched byte. Over thousands of requests—especially over HTTP/2 multiplexing on a shared LAN or cloud VPC—statistical response-time differences leak expected HMAC or synchronizer token prefixes one byte at a time.

Look at `Crypto.constantTimeEqBytes` and `Crypto.constantTimeEq` (`Crypto.flix:81-94`):

```flix
pub def constantTimeEqBytes(a: Vector[Int8], b: Vector[Int8]): Bool =
    region rc {
        let aArr = Vector.toArray(rc, a);
        let bArr = Vector.toArray(rc, b);
        unsafe IO {
            MessageDigest.isEqual(aArr, bArr)
        }
    }

pub def constantTimeEq(a: String, b: String): Bool =
    constantTimeEqBytes(Body.utf8Bytes(a), Body.utf8Bytes(b))
```

Notice the region discipline: `Vector.toArray(rc, a)` copies the immutable `Vector[Int8]` into a short-lived `region rc` scratch `byte[]` and delegates to JDK's `MessageDigest.isEqual`, which since Java 6u17+ uses a branchless bitwise-OR accumulator across the entire array without early return on byte mismatch. Right beneath it, `Crypto.verifyHmacHex` (`lines 100-103`) builds on `constantTimeEq` to verify hex-encoded webhook signatures (`X-Hub-Signature-256`, Stripe, Razorpay) over raw request bytes after trimming and lowercasing the header value.

### 2. The RFC 2104 Empty-Key Guard on JCA `Mac` (`hmacSha256Bytes`, `Crypto.flix:43-56`)

Here is a sharp edge buried inside Java's Cryptography Architecture (JCA). RFC 2104 §2 defines HMAC for keys of *any* length ≥ 0 bytes: keys shorter than the 64-byte SHA-256 block size `B` are padded on the right with `0x00` bytes out to 64 bytes (`K ⊕ ipad`, `K ⊕ opad`). Under RFC 2104, a 0-byte key `""` and a 1-byte NUL key `Vector#{0i8}` expand to the **exact same 64 zero bytes** and produce identical RFC 2104 / RFC 4231 test-vector digests.

Yet in Java, calling `new SecretKeySpec(new byte[0], "HmacSHA256")` throws an unchecked `IllegalArgumentException("Empty key")`! Look at how `Crypto.hmacSha256Bytes` (`Crypto.flix:43-56`) neutralizes this JCA landmine:

```flix
pub def hmacSha256Bytes(key: Vector[Int8], msg: Vector[Int8]): Vector[Int8] =
    region rc {
        // Per RFC 2104, an empty key is zero-padded to the block size (avoiding JCA's Empty key exception)
        let effectiveKey = if (Vector.isEmpty(key)) Vector#{0i8} else key;
        let keyArr = Vector.toArray(rc, effectiveKey);
        let msgArr = Vector.toArray(rc, msg);
        unsafe { Read[Global], IO } {
            let mac = Mac.getInstance("HmacSHA256");
            let keySpec = new SecretKeySpec(keyArr, "HmacSHA256");
            mac.init(keySpec);
            let out = mac.doFinal(msgArr);
            Array.toVector(out)
        }
    }
```

Substituting `Vector#{0i8}` when `Vector.isEmpty(key)` preserves 100% mathematical equivalence with RFC 2104 block zero-padding while making `hmacSha256Bytes`—and everything built on top of it—a **total, non-throwing function** even under adversarial property fuzzing.

### 3. Length-Prefixed Purpose-Bound Signatures & Zero-Downtime Key Rotation (`Crypto.flix:111-209`)

`Crypto.flix` provides two tiers of signed tokens:
- Raw value signing (`signValue` / `verifySignedValue` / `verifySignedValueRotating`, `lines 111-159`), used when a dedicated secret or opaque random session ID is already single-purpose. Notice `verifySignedValue` splits on **`String.indexOfRight({substr = "."}, signed)`**—the *rightmost* period—so values that themselves contain dots (like JSON fragments, versions, or email addresses) round-trip cleanly without ambiguity, while rejecting empty trailing signatures (`if (String.isEmpty(providedSig)) None`).
- Domain-separated purpose signing (`signValueForPurpose` / `verifySignedValueForPurpose` / `verifySignedValueForPurposeRotating`, `lines 166-209`).

Why does domain separation matter so much when an application shares one `APP_SECRET` across multiple signed cookies or tokens? Suppose your app sets two signed cookies:
- `Set-Cookie: display_name=enterprise.<HMAC(secret, "enterprise")>` (freely editable on the user's profile page)
- `Set-Cookie: plan_tier=free.<HMAC(secret, "free")>`

If both cookies only sign `value`, any user can change their `display_name` to `"enterprise"`, open browser DevTools, copy `enterprise.<sig>`, and paste it into `plan_tier=enterprise.<sig>`—valid HMAC, instant privilege escalation! And as noted in cryptographic protocol design, naive string concatenation `"${purpose}:${value}"` is *still* vulnerable to canonicalization collisions whenever `purpose` can contain the delimiter (`("a:b", "c")` and `("a", "b:c")` both produce `"a:b:c"`).

Read `signValueForPurpose` and `verifySignedValueForPurposeRotating` verbatim (`Crypto.flix:166-209`):

```flix
pub def signValueForPurpose(secret: String, purpose: String, value: String): String = {
    let sig = hmacSha256Base64Url(secret, "${String.length(purpose)}:${purpose}\u0000${value}");
    "${value}.${sig}"
}

pub def verifySignedValueForPurpose(secret: String, purpose: String, signed: String): Option[String] =
    match String.indexOfRight({substr = "."}, signed) {
        case None => None
        case Some(dotIdx) =>
            let value = String.sliceLeft({end = dotIdx}, signed);
            let providedSig = String.sliceRight({start = dotIdx + 1}, signed);
            if (String.isEmpty(providedSig))
                None
            else {
                let expectedSig = hmacSha256Base64Url(secret, "${String.length(purpose)}:${purpose}\u0000${value}");
                if (constantTimeEq(expectedSig, providedSig)) Some(value) else None
            }
    }

pub def verifySignedValueForPurposeRotating(
    primarySecret: String,
    previousSecrets: List[String],
    purpose: String,
    signed: String
): Option[(String, Bool)] =
    match verifySignedValueForPurpose(primarySecret, purpose, signed) {
        case Some(v) => Some((v, false))
        case None =>
            def tryPrev(xs: List[String]): Option[(String, Bool)] = match xs {
                case Nil => None
                case sec :: rest =>
                    match verifySignedValueForPurpose(sec, purpose, signed) {
                        case Some(v) => Some((v, true))
                        case None    => tryPrev(rest)
                    }
            };
            tryPrev(previousSecrets)
    }
```

Study two details here:
1. **Injective Framing:** Prefixing `${String.length(purpose)}:` before `${purpose}\u0000${value}` forms a bijective length-prefixed encoding (like Netstrings / ASN.1 TLV). No two distinct `(purpose, value)` pairs can ever serialize to the same HMAC input bytes, even if `purpose` or `value` contains colons, periods, or embedded `\u0000` characters!
2. **Rotation Signal (`needsResign: Bool`):** `verifySignedValueForPurposeRotating` (and `verifySignedValueRotating`) returns `Option[(String, Bool)]`. Matching `primarySecret` returns `Some((v, false))`; matching any retired secret in `previousSecrets` returns `Some((v, true))`. Callers like `Session.runWithRequest` inspect that boolean to silently re-issue the cookie under `primarySecret` without forcing a global logout.

### 4. PBKDF2-HMAC-SHA256 Format Parsing, RAM Zeroing & The 5M Iteration Cap (`Crypto.flix:18-24, 220-254, 329-341`)

Read the complete password hashing pipeline in `Crypto.flix`:

```flix
pub def defaultPasswordIterations(): Int32 = 600000
pub def maxPasswordIterations(): Int32 = 5000000

pub def hashPassword(password: String): String \ Random =
    hashPasswordWithIterations(defaultPasswordIterations(), password)

pub def hashPasswordWithIterations(iterations: Int32, password: String): String \ Random = {
    let safeIters = Int32.min(maxPasswordIterations(), Int32.max(1, iterations));
    let salt = Random.nextBytes(16);
    let derived = pbkdf2Sha256(password, salt, safeIters, 32);
    "pbkdf2_sha256\$${safeIters}\$${base64UrlEncode(salt)}\$${base64UrlEncode(derived)}"
}

pub def verifyPassword(password: String, encodedHash: String): Bool = {
    let parts = String.splitOn({substr = "$"}, encodedHash);
    match parts {
        case "pbkdf2_sha256" :: iterStr :: saltB64 :: hashB64 :: Nil =>
            match (Int32.fromString(iterStr), base64UrlDecode(saltB64), base64UrlDecode(hashB64)) {
                case (Some(iters), Ok(salt), Ok(expectedHash))
                    if iters > 0 and iters <= maxPasswordIterations() and
                       Vector.length(salt) > 0 and
                       Vector.length(expectedHash) > 0 and Vector.length(expectedHash) <= 128 =>
                    let derived = pbkdf2Sha256(password, salt, iters, Vector.length(expectedHash));
                    constantTimeEqBytes(derived, expectedHash)
                case _ => false
            }
        case _ => false
    }
}
```

And look at the internal JCA call `pbkdf2Sha256` (`Crypto.flix:329-341`):
- Allocates a 16-byte random salt via the `Random` algebraic effect (`Random.nextBytes(16)`—meaning `hashPasswordWithIterations(1000, "secret")` is **100% deterministic in unit tests** under `Random.runDeterministic`, while production uses `Random.runWithSecure` backed by `java.security.SecureRandom`!).
- Derives 32 bytes (`256` bits) via `PBKDF2WithHmacSHA256` at **600,000 iterations** (matching the OWASP 2023+ Password Storage Cheat Sheet recommendation for PBKDF2-HMAC-SHA256) and calls **`spec.clearPassword()`** immediately after `generateSecret(spec)` so the mutable `char[]` inside `PBEKeySpec` is overwritten with zeros in JVM heap memory.
- **Why guard `iters <= 5000000` and `Vector.length(expectedHash) <= 128` in `verifyPassword`?**
  Because `verifyPassword` parses the work factor `iterStr` and key length `Vector.length(expectedHash)` directly from `encodedHash`! If an attacker compromises a read/write import table, injects a fixture in a multi-tenant SAML/SCIM directory, or crafts a hash with `pbkdf2_sha256$2147483647$...` or a 10 MB `hashB64`, passing 2.14 billion iterations (or multi-megabyte PBKDF2 output blocks) to `SecretKeyFactory.generateSecret` will lock a CPU core at 100% for **over 30 minutes per login request**! Clamping `1 <= iters <= 5,000,000` and `1 <= expectedHash <= 128` eliminates CPU-amplification DoS while preserving >8× headroom for future work-factor increases.

> [!NOTE]
> `Crypto.flix` also houses `base64UrlDecodeStrict` (`lines 295-313`), which enforces canonical RFC 4648 §5 unpadded Base64URL by rejecting `=`, checking `len mod 4 != 1`, verifying every character is in `[A-Za-z0-9_-]`, and **round-trip asserting `base64UrlEncode(bytes) == s`** so non-zero trailing pad bits can never create malleable token aliases. Chapter 11 §2 shows how `Jwt.flix` uses `base64UrlDecodeStrict` to prevent JWT revocation-blacklist bypasses.

---

## 2. Inside `Weft.Cookie`: Header-Injection Sanitization & First-Wins Anti-Tossing

Open [`src/Weft/Cookie.flix`](../src/Weft/Cookie.flix) (`lines 1-219`). `Cookie` models an HTTP `Set-Cookie` directive as an immutable record-backed enum (`name`, `value`, `path`, `domain`, `maxAge`, `httpOnly`, `secure`, `sameSite`), defaulting via `Cookie.make` (`lines 56-67`) to `Path=/`, `HttpOnly=true`, `Secure=false` (overridable via `Cookie.withSecure(true)` in HTTPS production), and `SameSite=Lax`.

### 1. Attribute-Injection Sanitization (`toHeaderValue` & `sanitizeCookiePart`, `Cookie.flix:154-184`)

What happens if an application builds a cookie from partially user-influenced text (say, a locale or UI preference cookie) and a user submits `en-US; Domain=.acme.com; Max-Age=9999999` or `en-US\r\nSet-Cookie: weft_session=evil`?

Read `Cookie.toHeaderValue` and `sanitizeCookiePart` verbatim (`Cookie.flix:154-184`):

```flix
pub def toHeaderValue(c: Cookie): String =
    let Cookie.Cookie(r) = c;
    let safeName = sanitizeCookiePart(r#name);
    let safeVal = sanitizeCookiePart(r#value);
    let parts0 = "${safeName}=${safeVal}" :: Nil;
    let parts1 = match r#path {
        case Some(p) => List.append(parts0, "Path=${sanitizeCookiePart(p)}" :: Nil)
        case None    => parts0
    };
    let parts2 = match r#domain {
        case Some(d) => List.append(parts1, "Domain=${sanitizeCookiePart(d)}" :: Nil)
        case None    => parts1
    };
    let parts3 = match r#maxAge {
        case Some(s) => List.append(parts2, "Max-Age=${s}" :: Nil)
        case None    => parts2
    };
    let parts4 = if (r#httpOnly) List.append(parts3, "HttpOnly" :: Nil) else parts3;
    let parts5 = if (r#secure) List.append(parts4, "Secure" :: Nil) else parts4;
    let parts6 = match r#sameSite {
        case Some(ss) => List.append(parts5, "SameSite=${ss}" :: Nil)
        case None     => parts5
    };
    String.intercalate("; ", parts6)

def sanitizeCookiePart(s: String): String =
    s
        |> String.replace({src = "\r"}, {dst = ""})
        |> String.replace({src = "\n"}, {dst = ""})
        |> String.replace({src = "\u0000"}, {dst = ""})
        |> String.replace({src = ";"}, {dst = ""})
```

Notice why stripping `;` alongside `\r`, `\n`, and `\u0000` across `name`, `value`, `path`, and `domain` is crucial: HTTP servers already guard against raw CRLF header splitting, **but `;` is the attribute delimiter inside a single `Set-Cookie` header!** Stripping `;` guarantees a cookie value or path can never smuggle `Domain=`, `Path=`, or `SameSite=None` attributes into the serialized directive.

Right above `toHeaderValue`, notice how `Cookie.flix` exposes domain-separated signing (`lines 99-118`):
- `Cookie.makeSignedScoped(secret, name, value)` calls `Crypto.signValueForPurpose(secret, "cookie:${name}", value)`.
- `Cookie.verifySignedForName(secret, name, rawValue)` and `Cookie.verifySignedForNameRotating(primarySecret, previousSecrets, name, rawValue)` verify against `"cookie:${name}"`—preventing a signed `theme` cookie from ever validating when pasted into `role`.

### 2. RFC 6265 First-Wins Parsing Against Subdomain "Cookie Tossing" (`Cookie.flix:191-217`)

Now read `Cookie.parseHeader` and `Cookie.parseHeaders` (`Cookie.flix:191-217`):

```flix
pub def parseHeader(headerVal: String): Map[String, String] =
    if (String.isEmpty(String.trim(headerVal)))
        Map.empty()
    else
        String.splitOn({substr = ";"}, headerVal)
            |> List.foldLeft((acc, part) -> {
                let trimmed = String.trim(part);
                match String.indexOfLeft({substr = "="}, trimmed) {
                    case Some(idx) =>
                        let k = String.trim(String.sliceLeft({end = idx}, trimmed));
                        let v = String.trim(String.sliceRight({start = idx + 1}, trimmed));
                        if (String.isEmpty(k) or Map.memberOf(k, acc)) acc
                        else Map.insert(k, v, acc)
                    case None => acc
                }
            }, Map.empty())

pub def parseHeaders(headerVals: List[String]): Map[String, String] =
    List.foldLeft(
        (acc, hv) -> Map.unionWith((v1, _) -> v1, acc, parseHeader(hv)),
        Map.empty(),
        headerVals
    )
```

Look at those two tiny guards:
- `if (String.isEmpty(k) or Map.memberOf(k, acc)) acc` inside `parseHeader`, and
- `Map.unionWith((v1, _) -> v1, acc, parseHeader(hv))` inside `parseHeaders`.

Why is **first-wins** a critical security boundary rather than an arbitrary tie-breaker? Trace the **Subdomain Cookie-Tossing Attack**:
1. Your production app runs at `app.acme.com` and issues a host-only session cookie `weft_session` (or path-specific cookie on `/billing`).
2. An attacker finds an XSS vulnerability—or controls a marketing landing page or abandoned CNAME—on a sibling subdomain `blog.acme.com`.
3. Same-Origin Policy prevents JavaScript on `blog.acme.com` from *reading* `app.acme.com`'s `HttpOnly` cookies. **However, RFC 6265 permits `blog.acme.com` to write a parent-domain cookie**:
   `document.cookie = "weft_session=<attacker_session>; Domain=.acme.com; Path=/; Secure"`.
4. When the victim's browser next sends a request to `app.acme.com/billing`, RFC 6265 §5.4 rule 2 requires the browser to sort cookies with **longer `Path` attributes first** (and older creation times first when path lengths tie):
   `Cookie: weft_session=<legitimate_specific_cookie>; weft_session=<tossed_attacker_cookie>`.
   Furthermore, under RFC 9113 §8.2.3 (HTTP/2 and HTTP/3), clients are explicitly permitted to split cookies across **multiple separate lowercase `cookie:` header fields** instead of concatenating them with `; `—in that exact wire order!
5. If a server folds cookie pairs with naive `Map.insert(k, v, acc)` (**last-wins**), the trailing tossed cookie overwrites the legitimate first cookie—forcing the victim onto the attacker's pre-authenticated session (Session Fixation and CSRF bypass, since the attacker knows the CSRF token inside their own tossed session!).

By enforcing first-wins in *both* `parseHeader` (`Map.memberOf(k, acc)`) and multi-header `parseHeaders` (`Map.unionWith((v1, _) -> v1, ...)`), `Cookie.flix` guarantees trailing duplicate cookies can never shadow earlier, more-specific ones. Also notice `String.indexOfLeft({substr = "="}, trimmed)` splits on the *first* `=` only, so Base64 values or query strings containing `=` inside `v` are preserved intact.

---

## 3. Inside `Weft.Session`: Lazy Lifecycle, Flash Consumption, Sliding Clamps & Anti-Resurrection

Open [`src/Weft/Session.flix`](../src/Weft/Session.flix) (`lines 1-614`). Every stateful browser feature in Weft—login principals, OAuth2 PKCE verifiers, CSRF tokens, and post-redirect flash banners—flows through the ten-operation `Session` algebraic effect (`lines 24-35`):

```flix
pub eff Session {
    def sessionId(): String
    def get(key: String): Option[String]
    def put(key: String, value: String): Unit
    def remove(key: String): Unit
    def clear(): Unit
    def regenerate(): String
    def putFlash(key: String, message: String): Unit
    def takeFlash(key: String): Option[String]
    def peekFlashes(): Map[String, String]
    def destroy(): Unit
}
```

### 1. `Session.Config` Defaults, Privacy Redaction & Middleware Ordering (`Session.flix:42-296`)

`Session.config(secret)` (`lines 67-81`) initializes sensible defaults:
- `cookieName = "weft_session"`, `path = "/"`, `domain = None`, `httpOnly = true`, `secure = false` (call `Session.withSecure(true)` in HTTPS production!), `sameSite = SameSite.Lax`.
- `ttlSeconds = 604800` (7 days), `maxLifetimeSeconds = None`, `slidingExpiration = false`, `slidingRefreshSeconds = None`.
- Notice `slidingRefreshSeconds(cfg)` (`lines 89-93`): when `slidingExpiration` is enabled without an explicit refresh threshold, it defaults to **`Int32.max(1, r#ttlSeconds / 2)`** (half the TTL—3.5 days for a 7-day session), whereas `withSlidingRefreshSeconds(secs, cfg)` (`lines 149-155`) enables sliding expiration *and* sets a custom minimum interval (`0` refreshes on every request).
- Notice `ToString[Data]` (`lines 205-208`):
  `"SessionData(id=<redacted>, expiresAtMs=..., values=${Map.size(...)}, flashes=${Map.size(...)})"`—if a `Session.Data` value ever hits a structured log or assertion failure message, **neither the bearer session ID nor the sensitive session/flash payloads are printed!**
- Notice the doc-comment invariant on `Session.middleware` (`lines 285-296`): mount `Session.middleware` **outside** (after in pipeline application order, wrapping around) `Middleware.errorJson` / `Middleware.errorHtml`. Why? Because when a route handler calls `Session.putFlash("error", "Card declined")` and then raises `HttpError` (or returns a `303` redirect from an error boundary), `Middleware.errorHtml` catches `HttpError` and converts it into a normal `Response` *inside* `Session.runWithRequest`, allowing `Session.runWithRequest` to persist the flash message and attach `Set-Cookie` cleanly!

### 2. Demand-Driven Flash Message Lifecycle (`putFlash`, `takeFlash`, `peekFlashes`)

Flash messages solve the classic Post/Redirect/Get (`POST -> 303 See Other -> GET`) UX problem: after `POST /settings` saves changes and redirects to `GET /settings`, you want to show a green `"Settings saved!"` banner **once**, and have it vanish if the user hits `Cmd+R` to reload `/settings`.

Many web frameworks implement flashes by *unconditionally wiping all flashes from the session the moment ANY next request loads the session*. That eager-wipe shortcut causes an infamous production bug: if the browser fires a parallel `GET /favicon.ico`, an HTMX background poll, or an intermediate `303` redirect (`GET /app -> 303 /app/onboarding`) *before* the HTML layout renders, **the background request wipes the flash map and the user never sees the banner!**

Look at how `Session.runWithRequest` (`Session.flix:341-344, 352, 407-424`) solves this cleanly via demand-driven `takeFlash`:

```flix
// On request entry (`Session.flix:341-344, 352`):
let initFlashes = match loadedOpt {
    case Some(s) => dataFlashes(s)
    case None    => Map.empty()
};
let flashesRef = Ref.fresh(rc, initFlashes);

// Inside `handler Session` (`Session.flix:407-424`):
def putFlash(key, message, k) = {
    Ref.transform(m -> Map.insert(key, message, m), flashesRef);
    Ref.put(true, dirtyRef);
    Ref.put(false, destroyedRef);
    k()
}
def takeFlash(key, k) = {
    let fls = Ref.get(flashesRef);
    match Map.get(key, fls) {
        case None => k(None)
        case Some(msg) =>
            Ref.put(Map.remove(key, fls), flashesRef);
            Ref.put(true, dirtyRef);
            k(Some(msg))
    }
}
def peekFlashes(k) =
    k(Ref.get(flashesRef))
```

Trace the exact three-step lifecycle across `POST -> 303 -> GET -> Refresh`:
1. **`POST /orders`:** Handler calls `Session.putFlash("notice", "Order #1042 placed!")` and returns `Response.seeOther("/orders/1042")`. `dirtyRef` is `true`, so `Session.encodePayload` writes `{"values":{...},"flashes":{"notice":"Order #1042 placed!"}}` to `SessionStore`.
2. **Intermediate redirect or background poll (doesn't render flash banner):** Never calls `takeFlash("notice")` (or only calls `peekFlashes()`, which does *not* touch `dirtyRef`). Zero store write occurs, and `"notice"` remains safely queued!
3. **`GET /orders/1042`:** Layout template calls `Session.takeFlash("notice")` → receives `Some("Order #1042 placed!")` to render the alert banner, removes `"notice"` from `flashesRef`, and sets **`dirtyRef = true`**. On response exit, `SessionStore.updateSession` saves `{"values":{...},"flashes":{}}`. When the user presses Refresh (`GET /orders/1042`), `takeFlash("notice")` returns `None` and the banner is gone!

### 3. Fixation Rotation (`regenerate`) & Immediate Old-Row Deletion (`Session.flix:394-406, 442`)

In a **Session Fixation** attack, an attacker plants a known session ID `s_old` in the victim's browser (via a shared kiosk browser or tossed subdomain cookie) and waits for the victim to log in. If login simply calls `Session.put("_weft_auth_user_id", "ada")` without changing the session ID, the attacker already holds `s_old` and is now logged in as Ada!

Look at `regenerate` inside `Session.runWithRequest` (`Session.flix:394-406, 442`):

```flix
def regenerate(k) = {
    match Ref.get(idRef) {
        case Some(oldId) =>
            SessionStore.deleteSession(oldId);
            Ref.transform(xs -> oldId :: xs, staleIdsRef)
        case None => ()
    };
    let newId = Random.tokenBase64Url(32);
    Ref.put(Some(newId), idRef);
    Ref.put(true, dirtyRef);
    Ref.put(false, destroyedRef);
    k(newId)
}
```

Notice what `regenerate` preserves and what it destroys:
- **Preserves `valuesRef` and `flashesRef` in RAM:** Any pre-login shopping cart items or post-login flash messages stay intact under the newly minted 256-bit (`32`-byte Base64URL) `newId`.
- **Deletes `oldId` immediately *and* tracks `staleIdsRef`:** `SessionStore.deleteSession(oldId)` deletes the old row right away, and line `442` (`List.forEach(oldId -> SessionStore.deleteSession(oldId), Ref.get(staleIdsRef))`) sweeps `staleIdsRef` again after `f()` completes. And because `finalId != dataId(orig)`, exit persistence takes the `SessionStore.saveSession(data)` branch for `newId` while `oldId` is permanently dead in the store!

### 4. Lazy Sessions, Secret Rotation, Sliding Clamps & Concurrent Logout Anti-Resurrection (`Session.flix:303-521`)

```mermaid
sequenceDiagram
    participant Client as Browser
    participant Sess as Session.runWithRequest
    participant Store as SessionStore (Pure / Memory / SQL / Redis)

    Client->>Sess: GET /catalog (no session cookie)
    Note over Sess: Handler reads catalog, never mutates Session (dirtyRef == false)
    Sess-->>Client: 200 OK (0 store writes! 0 Set-Cookie headers! CDN-cacheable!)

    Client->>Sess: GET /dashboard (Cookie: weft_session=s1.<oldKeyHmac>)
    Sess->>Sess: Cookie.verifySignedRotating -> Some(("s1", true))
    Sess->>Store: loadSession("s1", nowMs) -> checks expiresAtMs & maxLifetimeSeconds
    Sess-->>Client: 200 OK + Set-Cookie: weft_session=s1.<newPrimaryKeyHmac> (0 DB writes!)

    Client->>Sess: Tab A (slow request mutating Session) vs Tab B (POST /logout -> destroy())
    Store->>Store: Tab B executes deleteSession("s1")!
    Sess->>Store: Tab A finishes -> dataId(orig) == finalId -> updateSession(data)
    Store-->>Sess: Returns false (0 rows matched)! Tab A drops write & suppresses Set-Cookie!
```

Read the complete exit persistence state machine of `Session.runWithRequest` (`Session.flix:444-520`):

```flix
if (Ref.get(destroyedRef)) {
    let expired = buildExpiredCookie(cfg);
    Response.withCookie(expired, res)
} else {
    let isDirty = Ref.get(dirtyRef);
    let slidingDue = if (slidingExpiration(cfg)) {
        match loadedOpt {
            case Some(existing) =>
                let refreshIntervalMs = Int32.toInt64(slidingRefreshSeconds(cfg)) * 1000i64;
                (Clock.now() - dataUpdatedAtMs(existing)) >= refreshIntervalMs
            case None =>
                false
        }
    } else {
        false
    };
    if (isDirty or slidingDue) {
        let finalId = match Ref.get(idRef) {
            case Some(sid) => sid
            case None      => Random.tokenBase64Url(32)
        };
        let saveNow = Clock.now();
        let createdAt = Ref.get(createdAtRef);
        let ttlMs = Int32.toInt64(ttlSeconds(cfg)) * 1000i64;
        let rawExpiresAt = saveNow + ttlMs;
        let clampedExpiresAt = match maxLifetimeSeconds(cfg) {
            case None         => rawExpiresAt
            case Some(maxSec) =>
                let absCap = createdAt + Int32.toInt64(maxSec) * 1000i64;
                Int64.min(rawExpiresAt, absCap)
        };
        if (clampedExpiresAt <= saveNow) {
            SessionStore.deleteSession(finalId);
            let expired = buildExpiredCookie(cfg);
            Response.withCookie(expired, res)
        } else {
            let data = makeData(
                finalId,
                Ref.get(valuesRef),
                Ref.get(flashesRef),
                clampedExpiresAt,
                createdAt,
                saveNow
            );
            let isUpdatingExisting = match loadedOpt {
                case Some(orig) => dataId(orig) == finalId
                case None       => false
            };
            let persisted = if (isUpdatingExisting) {
                // Update in-place only if still present; prevents resurrecting a concurrently destroyed/rotated session
                SessionStore.updateSession(data)
            } else {
                SessionStore.saveSession(data);
                true
            };
            if (persisted) {
                let remSecs = Int64.clampToInt32(min = 1, max = ttlSeconds(cfg), (clampedExpiresAt - saveNow + 999i64) / 1000i64);
                let cookie = buildSessionCookieWithMaxAge(cfg, finalId, remSecs);
                Response.withCookie(cookie, res)
            } else {
                res
            }
        }
    } else if (rotatedFromOldKey) {
        // Transparently re-sign cookie with primary secret without rewriting the store
        match Ref.get(idRef) {
            case Some(sid) =>
                let cookie = buildSessionCookie(cfg, sid);
                Response.withCookie(cookie, res)
            case None =>
                res
        }
    } else {
        res
    }
}
```

Trace all five interlocking invariants in those 77 lines:
1. **Lazy Allocation (`isDirty == false` on guest requests):** Anonymous crawlers, health checks, and public page views never allocate a CSPRNG token, never touch `SessionStore`, and never emit `Set-Cookie` (which would otherwise force upstream CDNs like Cloudflare or Fastly to bypass shared edge caching!). Notice also that even calling `Session.remove("nonexistent")` (`lines 381-387`) checks `Map.memberOf` first so removing an absent key does *not* dirty a guest session.
2. **Thresholded Sliding Refresh Clamped by `maxLifetimeSeconds`:** When `slidingExpiration` is enabled, Weft only writes a sliding TTL extension once `(Clock.now() - dataUpdatedAtMs(existing)) >= refreshIntervalMs`—avoiding a SQL `UPDATE` on every single HTMX keystroke! Furthermore, `clampedExpiresAt` caps `saveNow + ttlMs` against `createdAt + maxSec * 1000` (checked on load at `lines 317-329` *and* on save at `lines 469-478`), and sets the browser cookie's `Max-Age` to the ceiling-rounded remaining seconds `(clampedExpiresAt - saveNow + 999i64) / 1000i64` so a stolen session can never outlive `maxLifetimeSeconds`.
3. **Resurrection After `destroy()` Within the Same Request:** Notice `put`, `putFlash`, `sessionId` (when `None`), and `regenerate` explicitly reset `Ref.put(false, destroyedRef)` (`lines 369, 378, 404, 410`). If a handler calls `Session.destroy()` to wipe an old session and immediately calls `Session.putFlash("info", "You have been signed out")` for the post-logout landing page, Weft cleanly mints a fresh anonymous session carrying *only* that flash banner!
4. **Concurrent Multi-Tab Logout Anti-Resurrection (`updateSession` vs. `saveSession`):** When Tab A loaded `orig` (`"s1"`) at *t* = 0 and mutates a key at *t* = 2s, while Tab B logged out (`SessionStore.deleteSession("s1")`) at *t* = 1s, `isUpdatingExisting` (`dataId(orig) == finalId`) is `true`. Tab A calls `SessionStore.updateSession(data)`—which updates *only if `"s1"` still exists*. Because Tab B deleted `"s1"`, `updateSession` returns `false`, and Tab A drops both the stale write and `Set-Cookie`!
5. **Zero-Write Cookie Re-Keying (`rotatedFromOldKey`):** On a clean read-only `GET` whose incoming cookie verified via `previousSecrets`, `Session.runWithRequest` skips `SessionStore` completely and attaches a freshly signed `Set-Cookie` under `secret(cfg)`.

### 5. Zero-IO Unit Testing via `Session.runPure` (`Session.flix:527-582`)

Because `Session` is an algebraic effect, unit-testing a route or helper that reads/writes session keys, flashes, or calls `Auth.loginSession` doesn't need HTTP cookies, `SessionStore`, `Clock`, or `Random`. `Session.runPure(initialValues, f)` (`lines 527-582`) discharges `Session` in a local `region rc` using deterministic IDs (`"pure-session-1"`, `"pure-session-2"` on `regenerate`) and returns `(result, finalSessionValues)` in microseconds!

---

## 4. Inside `Weft.SessionStore`: Three Built-In Backends & Lazy Min-Heap Eviction

Open [`src/Weft/SessionStore.flix`](../src/Weft/SessionStore.flix) (`lines 1-465`). The `SessionStore` effect defines five operations (`loadSession`, `saveSession`, `updateSession`, `deleteSession`, `pruneExpired`), and `SessionStore.flix` ships three complete interchangeable handlers out of the box (with Redis `SET ... PX ttl XX` provided in `Redis/Adapters.flix`, covered in Chapter 16).

### Backend 1: `SessionStore.runPure` (`SessionStore.flix:50-125`)

Backed by an immutable `Map[String, Data]` inside `Ref.fresh(rc, Map.empty())`, `runPure` steps pure state-transition functions (`stepLoadSession`, `stepSaveSession`, `stepUpdateSession`, `stepDeleteSession`, `stepPruneExpired`). Pairing `Session.middleware` + `SessionStore.runPure` + `TestEffects.runFixedClock` lets multi-request integration suites test full cookie signing, key rotation, sliding expiration, and concurrent logout races with **zero `IO`**.

### Backend 2: `SessionStore.runInMemory` — *O*(1) Reads + Lazy `PriorityQueue` Expiry (`SessionStore.flix:129-354`)

Single-node virtual-thread deployments often want an in-memory session store capable of handling 100,000 active sessions without an external database. Naive in-memory stores fall into one of two traps:
- An unbounded `ConcurrentHashMap` leaks JVM heap until `OutOfMemoryError` when an unauthenticated bot triggers millions of form/CSRF sessions.
- Scanning all 100,000 entries under a lock (`O(N)`) whenever capacity fills stalls virtual threads for tens of milliseconds.

Look at `SessionStore.Memory` (`lines 39-46`) and `evictOneExpiredOrOldestLocked` + `maybeCompactHeapLocked` (`lines 157-235`):

```flix
pub enum Memory {
    case Memory({
        maxEntries = Int32,
        entries    = ConcurrentHashMap[String, JObject],
        expiryHeap = PriorityQueue[JObject],
        writeLock  = ReentrantLock
    })
}
```

How does `Memory` achieve **lock-free *O*(1) `loadSession`** alongside ***O*(log *N*) bounded eviction** without Java's `PriorityQueue.remove(Object)` (*O*(*N*) linear scan!)?
1. **Lock-Free Read Path (`loadSession`, `lines 248-261`):** Reads `entries.get(id)` directly from `ConcurrentHashMap` without acquiring `writeLock`! If `Session.dataIsExpired(nowMs, s)` is true, it atomically unlinks the stale value via two-argument `entries.remove(id, raw)` (so a concurrent `saveSession` isn't clobbered!) and returns `None`.
2. **Lazy Versioned Min-Heap Entries (`saveSession` & `updateSession`, `lines 263-302`):** Under `ReentrantLock` (virtual-thread friendly—never pins carrier threads like `synchronized`!), every insert/update offers `(expiresAtMs, sid)` onto `expiryHeap` **without searching the heap to delete the previous `(oldExpiresAtMs, sid)` tuple!**
3. **Lazy Tombstone Skipping on Eviction (`evictOneExpiredOrOldestLocked`, `lines 157-212`):** When a new session arrives at `entries.size() >= maxEntries` (default `100,000`), `popExpired()` peeks the min-heap root `(exp, sid)`:
   - If `entries.get(sid)` is `null` (already deleted) or `Session.dataExpiresAtMs(cur) != exp` (**a stale heap node from an earlier sliding-TTL update!**), it simply `heap.poll()`s and discards the ghost tuple in *O*(log *N*)!
   - If `exp <= nowMs`, it polls the heap and removes `(sid, curRaw)` from `entries`.
   - If after draining all expired entries `entries.size()` is *still* `>= maxEntries`, `evictEarliest()` evicts the single live session closest to expiring.
4. **Bounded Heap Compaction (`maybeCompactHeapLocked`, `lines 214-235`):** What if a single long-lived session updates 500,000 times, accumulating ghost tuples in `expiryHeap`? Whenever `heap.size() > Int32.max(128, maxEntries * 2 + 64)`, `maybeCompactHeapLocked` clears and rebuilds `expiryHeap` from the live `entries.entrySet()` in one linear pass—bounding heap memory strictly to *O*(`maxEntries`)!

### Backend 3: `SessionStore.runWithDb` — `_weft_sessions` Dialect-Portable SQL (`SessionStore.flix:361-463`)

`SessionStore.migrations()` (`lines 361-375`) registers migration version **`1002`** (carved into Weft's `1001..1099` framework namespace so it never collides with application migrations `1..999` or `_weft_jobs` `1001`), creating `_weft_sessions (id TEXT PRIMARY KEY, payload TEXT NOT NULL, expires_at_ms BIGINT NOT NULL, created_at_ms BIGINT NOT NULL, updated_at_ms BIGINT NOT NULL)` plus `idx_weft_sessions_expires (expires_at_ms)`.

Compare `saveSession` vs. `updateSession` in `SessionStore.runWithDb` (`lines 406-435`):
- `saveSession` runs `INSERT INTO _weft_sessions ... VALUES (?, ?, ?, ?, ?) ON CONFLICT(id) DO UPDATE SET payload = excluded.payload, expires_at_ms = excluded.expires_at_ms, updated_at_ms = excluded.updated_at_ms`—valid ANSI/SQLite/PostgreSQL upsert syntax that works unchanged on both dialects!
- `updateSession` runs `UPDATE _weft_sessions SET payload = ?, expires_at_ms = ?, updated_at_ms = ? WHERE id = ?` and resumes `k(affected > 0)`—enforcing the anti-resurrection invariant at the database row level, while `pruneExpired(nowMs)` uses `idx_weft_sessions_expires` to purge expired rows in a single index range delete.

---

## 5. Inside `Weft.Csrf`: Fetch-Metadata Headers, `Origin: null` Nuances & Multi-Transport Extraction

Open [`src/Weft/Csrf.flix`](../src/Weft/Csrf.flix) (`lines 1-323`). Cross-Site Request Forgery exploits the browser's automatic attachment of cookies to cross-origin requests. While `SameSite=Lax` blocks cross-site `POST` cookies in modern browsers, `SameSite=Lax` alone does **not** protect against sibling-subdomain attacks (`evil-promo.acme.com` is *same-site* with `app.acme.com`!), legacy `SameSite=None` embeds, or top-level navigation gadgets.

`Weft.Csrf` enforces **two independent defensive walls** on every unsafe HTTP method (`isSafeMethod` at `lines 294-300` allows only `GET`, `HEAD`, `OPTIONS`, and `TRACE`; `POST`, `PUT`, `PATCH`, `DELETE`, and custom verbs must pass both walls).

### Wall 1: Verbatim `verifyOriginHeaders` (`Csrf.flix:188-258`)

Read `verifyOriginHeaders` (`Csrf.flix:188-221`, inline comment elided; backed by `parseOriginHostPort` and `normalizeHostPort` at `lines 223-259`):

```flix
def verifyOriginHeaders(req: Request): Unit \ HttpError = {
    let sfsOpt = Request.header("Sec-Fetch-Site", req)
        |> Option.map(s -> String.toLowerCase(String.trim(s)));
    match sfsOpt {
        case Some("cross-site") =>
            HttpError.forbidden("Cross-site request blocked by Sec-Fetch-Site")
        case _ => ()
    };
    match Request.header("Origin", req) {
        case None => ()
        case Some(rawOrigin) =>
            let trimmed = String.trim(rawOrigin);
            if (String.isEmpty(trimmed)) ()
            else if (String.toLowerCase(trimmed) == "null") {
                if (sfsOpt == Some("same-origin")) ()
                else HttpError.forbidden("Null Origin header rejected")
            }
            else
                match Request.header("Host", req) {
                    case None => ()
                    case Some(rawHost) =>
                        let reqHost = normalizeHostPort(rawHost, None);
                        match parseOriginHostPort(trimmed) {
                            case Some(originHost) if originHost == reqHost => ()
                            case _ => HttpError.forbidden("Cross-origin request rejected")
                        }
                }
    }
}
```

Trace every branch of Wall 1:
1. **Immediate `Sec-Fetch-Site: cross-site` Rejection:** Every Chromium, Firefox, and Safari release since 2023 attaches W3C Fetch Metadata (`Sec-Fetch-Site` is a forbidden request header that malicious JS cannot forge!). If `Sec-Fetch-Site` is `"cross-site"`, Weft aborts with `403 Forbidden` before touching session state or parsing a single byte of form/multipart body.
2. **The `Origin: null` Privacy vs. Sandboxed-Iframe Dilemma (`lines 198-206`):**
   - Attackers routinely force browsers to emit `Origin: null` on cross-site `POST` forms by submitting from `<iframe sandbox="allow-forms">` or `data:` URI redirects. Any CSRF filter that treats `Origin: null` as "missing/benign" completely breaks `Origin` checking!
   - *However*, when a page sets `Referrer-Policy: no-referrer` or a user runs privacy extensions (Brave shields / uBlock), browsers *also* emit `Origin: null` on legitimate same-origin `<form method="POST">` submissions—**alongside `Sec-Fetch-Site: same-origin`** (whereas a sandboxed iframe even on the same host is assigned an opaque origin and sends `Sec-Fetch-Site: cross-site` or `none`, never `same-origin`!).
   - Checking `if (sfsOpt == Some("same-origin")) () else HttpError.forbidden("Null Origin header rejected")` blocks every sandboxed-iframe and cross-site `Origin: null` attack while keeping strict-privacy browsers working—and **still requires Wall 2 next!**
3. **Port-Normalized `Origin` vs. `Host` (`parseOriginHostPort` & `normalizeHostPort`, `lines 223-259`):**
   Notice that `Origin: https://app.acme.com:443` and `Host: app.acme.com` (or `http://localhost:80` and `Host: localhost`) represent the exact same authority, while `Origin: https://app.acme.com:8443` vs. `Host: app.acme.com` is a cross-port attack! `parseOriginHostPort` strips `https://` (passing default port `Some("443")`) or `http://` (passing `Some("80")`), rejects non-HTTP schemes, and compares normalized `host[:nonDefaultPort]` against `Host`. Notice too that sibling subdomain `Origin: https://blog.acme.com` (`Sec-Fetch-Site: same-site`, which passed step 1!) **fails `originHost == reqHost` right here at step 3** with `403 Cross-origin request rejected`!

### Wall 2: Multi-Transport Synchronizer Token Extraction & Dual Login Rotation (`Csrf.flix:173-186, 302-321`)

Once Wall 1 passes, `verifyRequest` (`lines 173-186`) fetches the expected 32-byte Base64URL token from `Session.get("_weft_csrf_token")`, extracts the submitted token via `extractSubmittedToken` (`lines 302-321`), and compares them with **`Crypto.constantTimeEq(expected, submitted)`**:

```flix
def extractSubmittedToken(cfg: Config, req: Request): Option[String] =
    match Request.header(headerName(cfg), req) {
        case Some(h) if not String.isEmpty(String.trim(h)) =>
            Some(String.trim(h))
        case _ =>
            let fName = fieldName(cfg);
            match Request.contentType(req) {
                case Some("multipart/form-data") =>
                    match Multipart.parseRequest(req) {
                        case Ok(form) => Multipart.field(fName, form)
                        case Err(_)   => None
                    }
                case Some("application/x-www-form-urlencoded") =>
                    Map.get(fName, Request.formParams(req))
                case None =>
                    Map.get(fName, Request.formParams(req))
                case _ =>
                    None
            }
    }
```

Look at the transport precedence and content-type discipline in `extractSubmittedToken`:
1. **`X-CSRF-Token` Header First (`Csrf.metaTag()` + HTMX / `fetch`):** HTMX (`hx-headers='{"X-CSRF-Token": "..."}'`) and JSON SPAs submit the token in `X-CSRF-Token`—even on `application/json` or streaming file uploads—without touching the request body.
2. **`multipart/form-data` (`Csrf.hiddenInput()` in file-upload forms):** Parses the multipart fields and extracts `_csrf` via `Multipart.field(fName, form)`.
3. **`application/x-www-form-urlencoded` (or omitted `Content-Type`):** Extracts `_csrf` from `Request.formParams(req)`. Notice that **URL query parameters (`? _csrf=...`) are NEVER accepted** (`Request.formParams` parses the request *body* only, never `Request.queryParams`), so CSRF tokens never leak into browser history, `Referer` headers, or Nginx access logs! And unknown content types like `text/plain` (which HTML `<form enctype="text/plain">` can send cross-origin without CORS preflight!) hit `case _ => None` and fail with `403`.

Finally, inspect `Auth.loginSessionWithCsrfRotation` in [`src/Weft/Auth.flix`](../src/Weft/Auth.flix) (`lines 70-83`):

```flix
pub def loginSession(uid: String): Unit \ Session = {
    let _ = Session.regenerate();
    Session.put(sessionUserIdKey(), uid)
}

pub def loginSessionWithCsrfRotation(uid: String): Unit \ {Session, Random} = {
    loginSession(uid);
    let _ = Csrf.rotateToken();
    ()
}
```

Why rotate **both** the session ID *and* `_weft_csrf_token` at login? Because `Session.regenerate()` preserves `valuesRef` (so a guest shopping cart carries over into the authenticated session). If `_weft_csrf_token` inside `valuesRef` were *not* rotated alongside the session ID, any pre-login CSRF token rendered while the browser was unauthenticated (or planted before login) would remain valid after privilege elevation. `loginSessionWithCsrfRotation` invalidates both tokens atomically in two lines of code.

---

## 6. Mainstream Comparison: Stateful Cookie, Session & CSRF Architecture

| Security Property | Express (`express-session` + `csurf`) | Rails CookieStore / CacheStore | Spring Security (`HttpSession` + `CsrfFilter`) | Phoenix (`Plug.Session` + `Plug.CSRFProtection`) | **Weft (`Crypto`, `Cookie`, `Session`, `SessionStore`, `Csrf`)** |
|---|---|---|---|---|---|
| **Subdomain Cookie-Tossing Defense** | Modern `cookie` npm uses first-wins (legacy middlewares used last-wins) | Rack parses first-wins | Servlet `getCookies()` returns array; custom map collectors often do **last-wins**! | `Plug.Conn.Cookies` uses first-wins | **First-wins (`Map.memberOf` & `Map.unionWith`) across `;` pairs and multi-header HTTP/2 `cookie` lists + `;` attribute sanitization** |
| **Cross-Cookie Replay Binding** | `cookie-signature` signs **raw value only** (vulnerable when cookies share secret!) | Purpose-tagged AEAD (`_rails` purpose metadata) | Opaque server session ID | `Plug.Crypto` signs with key-derivation salt context | **Injective length-prefixed NUL purpose HMAC `"${len}:cookie:${name}\0${val}"`** |
| **Flash Survival Across Intermediate Redirects** | `connect-flash` mutates session on read; race-prone on parallel XHRs | Rails `ActionDispatch::Flash` tracks `used` set per key | `FlashMapManager` time/path-scoped | `Phoenix.Flash.get` + explicit sweep | **Demand-driven `Session.takeFlash(key)` consumes only read keys; `peekFlashes()` never dirties store** |
| **Concurrent Logout Resurrection** | `store.set(sid, sess)` unconditionally overwrites Redis (`SET`)—**resurrects logged-out sessions!** | Client CookieStore cannot revoke server-side without DB check | `RedisIndexedSessionRepository` delta saves can race with `invalidate()` | Cookie store unrevokable; custom DB/ETS stores often `put` unconditionally | **`updateSession` (`UPDATE` / Redis `SET PX XX` / locked `containsKey`) drops stale concurrent writes after logout!** |
| **PBKDF2 Iteration DoS Guard** | Manual (`crypto.pbkdf2` takes raw count) | `ActiveSupport` / `bcrypt` cost cap (`<= 31`) | `Pbkdf2PasswordEncoder` uses fixed configured iterations | `Pbkdf2` / `Argon2` Elixir NIFs | **Enforces `1 <= iters <= 5,000,000` & `expectedHash <= 128` bytes + `PBEKeySpec.clearPassword()`** |
| **CSRF Defense Layers** | Synchronizer token only (`csurf` deprecated!) | `Origin` check + per-form masked synchronizer token | Synchronizer token (optional `SameSite`) | Masked session token (`Plug.CSRFProtection`) | **Dual-layer: `Sec-Fetch-Site` + port-normalized `Origin` (`Origin: null` privacy rule) + constant-time token + login dual-rotation** |
| **Zero-IO Pure Testing** | Requires `supertest` HTTP sockets | Fast `ActionDispatch::IntegrationTest` | Heavy `MockMvc` servlet mocks | Fast `Phoenix.ConnTest` | **`Session.runPure` / `SessionStore.runPure` + `TestSession.withAutoCsrf` in `<0.5ms` with zero `IO`!** |

Next, Chapter 11 completes Part III by dissecting stateless bearer security (`Auth` vs. `OptionalAuth`, `Jwt`, ASN.1 Ed25519/RSA JWK construction, JWKS cache-busting shields, `OAuth2`/OIDC PKCE & `azp`), five-layer `SafeFs` symlink defense, and dual-stack CIDR `RateLimiter` internals.

---

[← Previous: Chapter 09](09-view-engine-and-progressive-htmx.md) · [Table of Contents](README.md) · [Next: Chapter 11 →](11-jwt-oauth2-safefs-and-ratelimiter.md)
