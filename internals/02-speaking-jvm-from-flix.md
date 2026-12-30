[← Previous: Chapter 01](01-the-physics-of-the-loom.md) · [Table of Contents](README.md) · [Next: Chapter 03 →](03-inside-weft-server.md)

*Part I · Bedrock · Chapter 02*

# Speaking JVM from Flix: Representation Patterns, Regions & Escape Hatches

> *High-level purity at the API surface is rarely pure all the way down. It is bought by putting a small number of sharp, honest escape hatches inside thick concrete walls.*

Open `src/Weft/` for the first time after working in Kotlin, Rust, or Go, and two contrasting textures jump off the screen.

In modules like [`src/Weft/Res.flix`](../src/Weft/Res.flix) or [`src/Weft/Headers.flix`](../src/Weft/Headers.flix), the code reads like pure mathematical daylight: immutable algebraic data types, exhaustive pattern matching, local scoped regions, and zero `null` pointers. Flip over to [`src/Weft/Internal/SyncCell.flix`](../src/Weft/Internal/SyncCell.flix), [`src/Weft/Router.flix`](../src/Weft/Router.flix), or [`src/Weft/Compression.flix`](../src/Weft/Compression.flix), and you encounter low-level JVM joinery: `unchecked_cast(raw as JObject)`, `unsafe { Read[Global], IO }`, `Array#{} @ rc`, `def $run(_this: Runnable)`, and `System.getProperties()`.

Every single one of those idioms exists for a precise mechanical reason. Flix `0.82.3` enforces purity, sound region lifetimes, and Hindley-Milner type inference **on top of a JVM designed thirty years ago around mutable arrays, `null` references, type-erased generics, and 64 KiB method bytecode tables**. Master the Layer-0 and Layer-1 primitives and the JVM bridge patterns in this chapter, and not a single line of `src/Weft/` will ever look mysterious to you again.

---

## 1. Nominal Single-Case Record Enums & Co-Maintained Invariants (`Request.flix`)

Look at [`src/Weft/Request.flix`](../src/Weft/Request.flix) (`lines 13-26`), [`src/Weft/Response.flix`](../src/Weft/Response.flix) (`lines 17-23`), [`src/Weft/ServerConfig.flix`](../src/Weft/ServerConfig.flix) (`lines 21-42`), [`src/Weft/Codec.flix`](../src/Weft/Codec.flix), and [`src/Weft/Endpoint.flix`](../src/Weft/Endpoint.flix). Almost every structured record in Weft is wrapped inside a single-case `pub enum` whose `case` constructor is **module-private**:

```flix
pub enum Request {
    case Request({
        method     = Method,
        path       = String,
        rawQuery   = String,
        queryMap   = Map[String, String],
        queryAll   = Map[String, List[String]],
        params     = Map[String, String],
        headers    = Headers,
        cookies    = Map[String, String],
        body       = Body,
        remoteAddr = Option[String]
    })
}
```

Why not write `pub type alias Request = { method = Method, ... }`? Four structural reasons pay off every time you refactor the framework:

1. **Typeclasses (`Eq`, `ToString`, `IntoResponse`, `ToJson`) require nominal type heads.** Flix forbids structural-record trait instances (`instance Eq[{ ... }]` is a syntax/type error). Wrapping the record in `pub enum Request` or `pub enum Response` gives the compiler a concrete nominal type constructor.
2. **Encapsulation without Java getter/builder ceremony.** Notice `pub enum Request` is public, while `case Request(...)` omits `pub`. Outside `mod Weft.Request`, callers *cannot* construct or destructure `Request.Request(r)` directly—they go through `Request.make`, `Request.queryParamAll("tag", req)`, and `Request.withHeader(...)`. Inside the module, updating fields of a 10-field record uses Flix's concise record-update syntax `{ params = ps | r }`.
3. **Readable compiler errors.** Passing a `Response` where a `Request` was expected prints `Expected: Request, Actual: Response` rather than dumping a 14-field structural row unification failure.
4. **Co-maintaining derived representations at every mutation gate.** Look closely at the ten fields of `Request` above: `rawQuery`, `queryMap`, and `queryAll` are three projections of the query string, while `headers` and `cookies` both reflect the `Cookie` header! Because callers cannot mutate fields directly, `Request.flix` keeps those projections 100% synchronized across every constructor and transformer:
   - **`Request.make` (`Request.flix:47-71`):** Strips any `#fragment` suffix first (`String.indexOfLeft({substr = "#"}, rawPath)`), splits `?` into `(pathPart, rawQ)` (defaulting an empty `pathPart` to `"/"`), parses `parsedAll = Url.parseQueryAll(rawQ)` once, and derives `parsedSingle = Map.map(vs -> Option.getWithDefault("", List.last(vs)), parsedAll)`.
   - **Bidirectional `Cookie` synchronization (`Request.flix:219-292`):** Calling `Request.withHeader("Cookie", "sid=abc; theme=dark", req)` automatically re-parses `r#cookies` via `Cookie.parseHeader(value)`; calling `Request.withoutHeader("cookie", req)` clears `r#cookies` to `Map.empty()`; and calling `Request.withCookie("sid", "abc", req)` updates `r#cookies` *and* serializes the updated map back into `Headers.set("Cookie", cookieHeader, r#headers)`! Whether downstream code inspects `Req.cookie("sid")` or `Req.header("Cookie")`, the two can never drift out of sync.
   - **Bidirectional query synchronization (`Request.flix:267-283`):** Calling `Request.withQueryAll(k, vs, req)` or `Request.addQuery(k, v, req)` updates `queryAll`, derives `queryMap` (`List.last(vs)`), and re-encodes `rawQuery` via `Url.encodeQuery(flatPairs)`.
   - **Spoof-proof right-to-left `Request.clientIp` (`Request.flix:106-156`):** Naive apps read the *leftmost* IP in `X-Forwarded-For: <spoofed>, <realClient>, <edgeProxy>`, allowing any client to forge `X-Forwarded-For: 1.2.3.4` and bypass IP rate limits! `Request.clientIp(trustedProxies, req)` ignores `X-Forwarded-For` completely unless the direct TCP socket peer (`remoteAddr`) itself matches `trustedProxies` (`Weft.IpAddr.matchesAnyRule`—supporting IPv4/IPv6 literals, CIDR blocks like `"10.0.0.0/8"` or `"fc00::/7"`, or `"*"`). Only when the direct peer is trusted does `resolveForwardedIp` flatten all `X-Forwarded-For` header lines, reverse the hop list (**right to left**), skip every hop matching explicit `trustedProxies`, and return the **rightmost untrusted IP** (falling back to `X-Real-IP` when no `X-Forwarded-For` hops exist).
   - **Header-parameter & credential normalization (`Request.contentType` & `Request.bearerToken`, `Request.flix:165-217`):** HTTP clients routinely send `"Content-Type: application/json; charset=UTF-8"` or lowercase `"Authorization: bearer eyJhbGci..."` (common in HTTP/2 proxy gateways and OAuth2 mobile SDKs). `Request.contentType` slices before the first `";"` and lowercases/trims the media token so pattern matches against `"application/json"` or `"application/x-www-form-urlencoded"` never miss due to trailing `; charset=utf-8` parameters. Similarly, `Request.bearerToken` accepts both `"Bearer "` and `"bearer "` prefixes, trims the extracted credential after index `7`, and rejects whitespace-only `"Bearer    "` headers as `None`.

---

## 2. Inside the Layer-1 Value Primitives: `Headers`, `Response`, `Body`, `Url`, `Mime` & `Random`

Before climbing into Undertow or SQL pools, read the six Layer-1 value modules line by line. Nearly every subtle HTTP protocol bug Weft avoids is prevented right here at the data-structure level.

### 1. Case-Insensitive, Case-Preserving, CRLF-Proof `Headers` (`src/Weft/Headers.flix`)

HTTP/1.1 header names are case-insensitive (`Content-Type` ≡ `content-type`), HTTP/2 mandates lowercase header names on the wire, and headers like `Set-Cookie` or `Vary` require preserving **multiple distinct values** in exact insertion order without comma-folding (`Set-Cookie` dates contain commas like `Expires=Wed, 21 Oct 2026...`!). Open [`src/Weft/Headers.flix`](../src/Weft/Headers.flix) (`lines 8-57`):

```flix
pub enum Headers with Eq {
    case Headers(Map[String, (String, List[String])])
}

def sanitizeHeaderText(s: String): String =
    if (not String.contains({substr = "\r"}, s) and not String.contains({substr = "\n"}, s) and not String.contains({substr = "\u0000"}, s))
        s
    else
        s |> String.replace({src = "\r"}, {dst = ""})
          |> String.replace({src = "\n"}, {dst = ""})
          |> String.replace({src = "\u0000"}, {dst = ""})

pub def set(name: String, value: String, h: Headers): Headers =
    let Headers.Headers(m) = h;
    let cleanName = sanitizeHeaderText(name);
    let cleanVal = sanitizeHeaderText(value);
    let key = String.toLowerCase(cleanName);
    Headers.Headers(Map.insert(key, (cleanName, cleanVal :: Nil), m))

pub def add(name: String, value: String, h: Headers): Headers =
    let Headers.Headers(m) = h;
    let cleanName = sanitizeHeaderText(name);
    let cleanVal = sanitizeHeaderText(value);
    let key = String.toLowerCase(cleanName);
    match Map.get(key, m) {
        case Some((origName, vals)) =>
            Headers.Headers(Map.insert(key, (origName, List.append(vals, cleanVal :: Nil)), m))
        case None =>
            Headers.Headers(Map.insert(key, (cleanName, cleanVal :: Nil), m))
    }
```

Notice three deliberate details in those lines:
1. **Zero-allocation fast path in `sanitizeHeaderText`:** 99.999% of header strings contain no `\r`, `\n`, or `\u0000`. Checking `not String.contains` upfront avoids allocating three intermediate `String.replace` objects on every header write, while guaranteeing that an unvalidated redirect URL or filename containing `\r\nSet-Cookie: admin=1` can **never** split an HTTP/1.1 response header anywhere in Weft.
2. **`set` vs. `add` vs. `merge` display-casing & round-trip invariants:** `set` replaces both the display name (`cleanName`) and value list (`cleanVal :: Nil`). `add` preserves the first-registered `origName` when appending `List.append(vals, cleanVal :: Nil)`, while `remove` (`lines 88-90`) deletes by `String.toLowerCase(name)` so `Headers.remove("content-length", h)` reliably removes `"Content-Length"`. When overlaying default middleware headers with route-specific headers, `Headers.merge(base, overlay)` (`lines 95-98`) performs `Map.unionWith((_, v2) -> v2, m1, m2)` so `overlay` wins cleanly on case-insensitive collisions, while `Headers.toList` / `Headers.fromList` (`lines 103-115`) round-trip multi-value headers losslessly by folding via `add` rather than `set`.
3. **Outbound `Response` constructors & token-deduplicating `Response.appendVary` ([`src/Weft/Response.flix:105-124, 208-236`](../src/Weft/Response.flix)):** Notice how `Response.flix` pairs dual pure/live constructors for Server-Sent Events (`Response.sse` wrapping `Body.stream(writer)` for live virtual-thread feeds vs. `Response.sseEvents(events)` encoding a finite `List[SseEvent]` into a pure `Body.text` payload—both stamping `Content-Type: text/event-stream; charset=utf-8`, `Cache-Control: no-cache`, and `X-Accel-Buffering: no` so reverse proxies like nginx never buffer real-time frames!). And because multiple middlewares routinely touch `Vary` on the same response—`Cors.middleware` adds `Origin`, `Htmx` adds `HX-Request`, and `Compression.middleware` adds `Accept-Encoding`—look at how `Response.appendVary` prevents duplicate `Vary: Origin, Accept-Encoding, Origin` clutter:
   ```flix
   pub def appendVary(headerToken: String, res: Response): Response = {
       let trimmedTarget = String.trim(headerToken);
       if (String.isEmpty(trimmedTarget)) res
       else {
           let lowerTarget = String.toLowerCase(trimmedTarget);
           let existingLines = Headers.getAll("Vary", headers(res));
           if (List.isEmpty(existingLines)) {
               withHeader("Vary", trimmedTarget, res)
           } else {
               let allTokens = existingLines
                   |> List.flatMap(line -> String.splitOn({substr = ","}, line))
                   |> List.map(String.trim)
                   |> List.filter(t -> not String.isEmpty(t));
               let already = List.exists(tok -> {
                   let t = String.toLowerCase(tok);
                   t == lowerTarget or t == "*"
               }, allTokens);
               if (already) res
               else {
                   let merged =
                       if (List.isEmpty(allTokens)) trimmedTarget
                       else String.intercalate(", ", List.append(allTokens, trimmedTarget :: Nil));
                   withHeader("Vary", merged, res)
               }
           }
       }
   }
   ```
   It collects **every** `Vary` line (`Headers.getAll`), splits comma-separated tokens, checks case-insensitively whether `headerToken` *or* wildcard `"*"` is already listed, and folds the merged list back into one clean `Vary` header via `withHeader`.

### 2. Cross-Representation Equality & *O*(1) UTF-8 Bounds on `Body` (`src/Weft/Body.flix`)

Open [`src/Weft/Body.flix`](../src/Weft/Body.flix) (`lines 11-122`):

```flix
pub enum Body {
    case Empty
    case Text(String)
    case Bytes(Vector[Int8])
    case Stream(StreamWriter -> Unit \ IO)
}

instance Eq[Body] {
    pub def eq(a: Body, b: Body): Bool = match (a, b) {
        case (Body.Empty, Body.Empty)         => true
        case (Body.Text(x), Body.Text(y))     => x == y
        case (Body.Bytes(x), Body.Bytes(y))   => x == y
        case (Body.Stream(_), _)              => false
        case (_, Body.Stream(_))              => false
        case _                                => asBytes(a) == asBytes(b)
    }
}
```

Why write a custom `Eq[Body]` instead of `with Eq`? Two reasons:
1. `Body.Stream(StreamWriter -> Unit \ IO)` holds a function closure, which has no structural equality in Flix (`with Eq` would not even compile!).
2. On the wire, `Server.flix` reads incoming request payloads into `Body.Bytes(bodyVec)` (`Server.flix:749`), whereas in-process `TestClient` tests often construct `Request.withBody("{\"ok\":true}", req)` (`Body.Text`). Custom `Eq[Body]` canonicalizes empty values (`Body.text("")` → `Body.Empty`, `Body.bytes(Vector.empty())` → `Body.Empty`) and falls through to `asBytes(a) == asBytes(b)` when comparing `Body.Text` against `Body.Bytes`, so `Request` and `Response` equality reflects semantic HTTP payload equality!

Now inspect `Body.meetsMinBytes` (`Body.flix:110-122`), invoked on every compressible response by `Compression.middlewareWith`:

```flix
pub def meetsMinBytes(minBytes: Int32, b: Body): Bool =
    if (minBytes <= 0)
        not isStream(b)
    else match b {
        case Body.Empty     => false
        case Body.Stream(_) => false
        case Body.Bytes(bs) => Vector.length(bs) >= minBytes
        case Body.Text(s)   =>
            let chars = String.length(s);
            if (chars >= minBytes) true
            else if (chars * 4 < minBytes) false
            else byteLength(b) >= minBytes
    }
```

Every UTF-16 `char` in a JVM `String` encodes to at least `1` UTF-8 byte, and even supplementary Unicode planes (2 UTF-16 surrogate `char`s = 4 UTF-8 bytes, or 1 BMP `char` = at most 3 UTF-8 bytes) never exceed `4` UTF-8 bytes per `String.length(s)` unit. Therefore:
- An HTML page with `chars = 4,200` (`>= 256`) returns `true` in **O(1)** without calling `String.toBytes(s)`!
- A JSON `"{\"ok\":true}"` response with `chars = 11` (`11 * 4 = 44 < 256`) returns `false` in **O(1)** without allocating a byte array!
- Only strings in the tiny `[64, 255]` character window containing multi-byte UTF-8 characters pay for `byteLength(b)`.

And when you test SSE or chunked streaming endpoints in-process without starting Undertow, `Body.collectBytes` (`Body.flix:150-162`) materializes any `Body.Stream(fn)` directly into an immutable `Vector[Int8]` using a local `ByteArrayOutputStream` and `StreamWriter.make`:

```flix
pub def collectBytes(b: Body): Vector[Int8] \ IO = match b {
    case Body.Stream(fn) =>
        let out = new ByteArrayOutputStream();
        let writer = StreamWriter.make(
            bs -> region rc { out.write(Vector.toArray(rc, bs)) },
            () -> checked_ecast(())
        );
        fn(writer);
        let raw = out.toByteArray();
        unsafe Read[Global] as IO { Array.toVector(raw) }
    case other =>
        asBytes(other)
}
```

Notice `() -> checked_ecast(())` on line 155: `StreamWriter.make` expects a flush callback of type `Unit -> Unit \ IO`, whereas `()` is pure (`\ {}`)—a textbook micro-use of `checked_ecast` widening `{}` to `IO` so unit tests (`Response.collectBody(res)`) can inspect streamed HTML/CSV/SSE payloads without opening a single TCP socket!

### 3. Query vs. Path Percent-Encoding & MIME Edge Cases (`Url.flix` & `Mime.flix`)

Two classic web framework bugs live in URL percent-encoding: treating `+` identically in paths and queries, and crashing on malformed `%ZZ` hex sequences from fuzzers. Open [`src/Weft/Url.flix`](../src/Weft/Url.flix) (`lines 12-133`):

- **`+` in queries vs. `+` in path segments (`lines 12-44`):** HTML forms (`application/x-www-form-urlencoded`) encode spaces as `+`, which `java.net.URLDecoder.decode` expects. In an RFC 3986 **URL path** (`/docs/c++20.pdf`), however, `+` is a literal plus sign! Look at `Url.decodePathSegment` (`lines 23-25`):
  ```flix
  pub def decodePathSegment(s: String): String =
      let escaped = String.replace({src = "+"}, {dst = "%2B"}, s);
      decodeQueryComponent(escaped)
  ```
  Pre-escaping `+` to `%2B` before calling `URLDecoder.decode` (inside `try/catch (IllegalArgumentException)` so malformed `%2` sequences fall back to raw `s` instead of throwing a `500`!) preserves literal `+` in every path parameter. Conversely, `Url.encodePathSegment` (`lines 38-44`) converts `URLEncoder`'s `+` → `%20`, `%7E` → `~`, and `*` → `%2A` to satisfy strict RFC 3986 / AWS S3 SigV4 canonical URI rules!
- **`splitPath` vs. `splitPattern` (`lines 98-112`):** `Url.splitPath` strips any `?query`, splits on `"/"`, drops empty segments, and calls `decodePathSegment` on every segment (so `/users/alice%2Fbob` decodes to a *single* segment `"alice/bob"`, never splitting into two route segments!). By contrast, `Url.splitPattern` splits route definitions (`"/users/:id"`) *without* URL decoding, and `Url.normalizePath` / `Url.joinPaths` (`lines 117-133`) guarantee canonical leading `"/"` and zero trailing slashes (except root `"/"`).
- **`parseQueryAll` vs. `parseQuery` (`lines 58-92`):** `parseQueryAll` strips an optional leading `?`, splits on `&`, folds non-empty pairs in *O*(*N*) by prepending (`v :: prev`)—mapping bare flags like `?debug` (no `=`) to `""`—and reverses each key's list (`Map.map(List.reverse, reversed)`). `parseQuery` then projects `List.last(vs)` so multi-checkbox hidden-input overrides (`_active=false&_active=true`) resolve to the last submitted value (`"true"`).

Alongside `Url.flix`, check [`src/Weft/Mime.flix`](../src/Weft/Mime.flix) (`lines 1-79`): `Mime.fromExtension` maps 37 common extensions—attaching `; charset=utf-8` automatically to all UTF-8 text/code formats (`html`, `css`, `js`, `mjs`, `json`, `xml`, `txt`, `csv`, `md`, `map`) while keeping binary types (`application/wasm`, `image/avif`, `font/woff2`, `video/mp4`, `application/pdf`) bare. Look at the guard in `Mime.fromPath` (`line 71`):
```flix
match String.indexOfRight({substr = "."}, baseName) {
    case Some(dotIdx) if dotIdx > 0 and dotIdx + 1 < String.length(baseName) => ...
```
Requiring `dotIdx > 0` ensures a leading-dot filename with no extension (`".bashrc"` or `".env"`) is **not** misclassified as having extension `"bashrc"`—it falls straight through to `"application/octet-stream"`! Likewise, requiring `dotIdx + 1 < String.length(baseName)` ensures a trailing-dot filename (`"README."`) never slices an empty extension string, and extracting `baseName` after the rightmost `"/"` first ensures dots inside parent directory names (`"/releases/v1.2.0/binary"`) never masquerade as file extensions. Pair `Mime.fromPath` with `Compression.isCompressibleContentType` (`src/Weft/Compression.flix:234-255`), which strips `; charset=utf-8` parameters and compresses `text/*` (except `text/event-stream`), `application/json`, `application/javascript`, `application/xml`, `application/xhtml+xml`, `application/wasm`, `image/svg+xml`, `+json`, and `+xml` while leaving already-compressed PNG/JPEG/AVIF/WOFF2/MP4/ZIP binaries untouched.

### 4. Dual Randomness: `SecureRandom` vs. Pure Region SplitMix64 (`src/Weft/Random.flix`)

Open [`src/Weft/Random.flix`](../src/Weft/Random.flix) (`lines 1-169`). Security tokens (`Session`, `Csrf`, `OAuth2` PKCE, `Crypto` salts) and observability IDs (`Tracing` 128-bit trace IDs, `Middleware.requestId`) all draw entropy from one minimal effect:

```flix
pub eff Random {
    def nextBytes(count: Int32): Vector[Int8]
}
```

Look at two bit-exact implementations inside `Random.flix`:
1. **RFC 4122 Version 4 UUIDs over signed `Int8` (`Random.uuidV4`, `lines 36-48`):**
   ```flix
   let raw = Random.nextBytes(16);
   let b6 = Int8.bitwiseOr(Int8.bitwiseAnd(Vector.get(6, raw), 15i8), 64i8);   // 0100xxxx (version 4)
   let b8 = Int8.bitwiseOr(Int8.bitwiseAnd(Vector.get(8, raw), 63i8), -128i8); // 10xxxxxx (RFC 4122 variant)
   ```
   Because JVM/Flix bytes are **two's-complement signed `Int8` (`-128i8..127i8`)**, bit mask `0x80` (`1000_0000₂`) is written **`-128i8`** and `0x40` (`0100_0000₂`) is **`64i8`**!
2. **Production `SecureRandom` vs. Pure Deterministic SplitMix64 (`lines 56-167`):**
   In production, `let sr = Random.makeSecure()` allocates one thread-safe `java.security.SecureRandom` at startup, and `Random.runWithSecure(sr, f)` fills a region-local `Array.repeat(rc, count, 0i8)` via `sr.nextBytes(arr)` and copies it to `Vector[Int8]`. In pure tests, `Random.runDeterministic(seed, f)` (`lines 90-104`) opens `region rc`, stores `seed` in `Ref.fresh(rc, seed)`, and steps 64-bit **SplitMix64** (`nextSplitMix64`, `lines 139-145`) using signed 64-bit two's-complement constants (`-7046029254386353131i64` = `0x9e3779b97f4a7c15`, Stafford Mix13 multipliers `-4658895280553007687i64` = `0xbf58476d1ce4e5b9` and `-7723592293110705685i64` = `0x94d049bb133111eb`, and unsigned `Int64.logicalRightShift`), unpacking 8 bytes per 64-bit word (`generateSplitMixBytes`, `lines 147-167`) with zero `IO`! (Meanwhile, `Random.runFixedSequence` lets unit tests inject exact known byte vectors to test collision or edge cases.)

---

## 3. The Cast Taxonomy: `checked_ecast`, `checked_cast`, and `unchecked_cast`

Because Flix combines Hindley-Milner type inference (which forbids implicit subtyping!) with Java FFI (whose class hierarchy revolves around subtyping and type-erased `Object` slots), casts appear at effect and JVM boundaries. Weft enforces a strict three-tier hierarchy—never reach for a stronger hammer when a checked one suffices:

```mermaid
flowchart TD
    Start["Need a Type or Effect Coercion?"] --> C1{"Widening ONLY an effect row\nef -> ef + ExtraEffects?"}
    C1 -->|"Yes"| E1["1. checked_ecast(expr)\nCompiler verifies value type & effect subset"]
    C1 -->|"No"| C2{"Upcasting Java Subclass\nto Java Superclass / Interface?"}
    C2 -->|"Yes"| E2["2. checked_cast(expr)\nCompiler verifies JVM class hierarchy"]
    C2 -->|"No"| E3["3. unchecked_cast(expr as T)\nRESTRICTED to 4 audited cases!"]
```

### Tier 1: `checked_ecast(expr)` — Sound Effect-Row Widening

In Flix's Boolean effect algebra, both branches of an `if/else` or `match` must unify to the same effect row. Consider `Middleware.maxBodySize` ([`src/Weft/Middleware.flix:144-149`](../src/Weft/Middleware.flix)):

```flix
pub def maxBodySize(maxBytes: Int32, app: App[ef]): App[ef + HttpError] = req -> {
    let len = Request.bodyLength(req);
    if (len > maxBytes)
        HttpError.payloadTooLarge("Request body size (${len} bytes) exceeds limit of ${maxBytes} bytes")
    else
        checked_ecast(app(req))
}
```

Without `checked_ecast(app(req))`, passing a pure `app: App[{}]` forces Flix to unify `{}` with `{HttpError}`, constraining polymorphic `ef` to *already* include `HttpError`. `checked_ecast` is **100% sound**: the compiler verifies that the value type (`Response`) is identical and that the expression's effect row (`ef`) is a subset of the target effect row (`ef + HttpError`).

### Tier 2: `checked_cast(expr)` — Compiler-Verified JVM Subtyping

Java methods frequently expect `java.lang.Object` (`JObject`), `java.io.InputStream`, `java.nio.file.CopyOption`, or `javax.net.ssl.KeyManager` while you hold a concrete subclass (`Integer`, `GZIPInputStream`, `StandardCopyOption`, `X509ExtendedKeyManager`). Writing `checked_cast(gis)` for `gis: GZIPInputStream` (`Compression.flix:136`) asks the Flix compiler to inspect the JVM class hierarchy at compile time and verify `GZIPInputStream <: InputStream`. Passing an unrelated type fails compilation immediately.

### Tier 3: The Four Audited Uses of `unchecked_cast(expr as T)`

`unchecked_cast` bypasses static checking and emits a raw JVM `checkcast` (or phantom erasure coercion). Across the entire repository, it is restricted to **four audited patterns**:

1. **Phantom effect covariance on `Router` / `Route` (`src/Weft/Router.flix:141-153, 370-381`):**
   At JVM runtime, effect rows `ef` are completely erased—`Route[{Req}]` and `Route[{Req, Db}]` have identical memory layout. Widening `List[Route[ef2]]` to `List[Route[ef1 + ef2]]` in `Router.merge`, `Router.widen`, and `Router.addEntry` avoids wrapping *N* existing routes in *O*(*N*) nested `() -> checked_ecast(h())` closures and prevents exponential Boolean unification trees on 100-route routers (Chapter 06).
2. **Boxing Flix values into Java generic collections (`ConcurrentHashMap`, `PriorityQueue`, `ConcurrentLinkedQueue`, `ArrayBlockingQueue`):**
   Flix types erased Java collection slots as `java.lang.Object` (`JObject`). Concurrent modules (`SessionStore`, `RateLimiter`, `Cache`, `UndertowWs`, `PgTestServer`, `BehaviorRunner`) box Flix values on write (`unchecked_cast(entry as JObject)`) and unbox on read (`unchecked_cast(raw as Session.Data)`).
3. **Typed `null` sentinels required by legacy Java APIs:**
   E.g., `unchecked_cast(null as Array[TrustManager, rc])` in `TlsLoader.flix:119` (telling `SSLContext.init` to use the JVM's default CA trust store) and `unchecked_cast(null as FileInputStream)` in `TlsLoader.flix:378` (initializing an empty in-memory `PKCS12` `KeyStore`).
4. **Verified Java interface downcasts:**
   E.g., downcasting `Undertow$ListenerInfo.getAddress()` from `SocketAddress` to `InetSocketAddress` in `Server.flix:291-305` (`extractBoundPort`), `Files.readAttributes` to `BasicFileAttributes` in `StaticFiles.flix:224`, and `KeyManager` to `X509ExtendedKeyManager` inside a `try/catch` loop in `TlsLoader.flix:401`.

> [!WARNING]
> **Always Guard Java FFI Lookups With `Objects.isNull` Before Unboxing!**
> Pure Flix values are never `null`, which trains you to pattern-match fearlessly. **Java `Map.get`, `Queue.poll`, `HttpServerExchange.getQueryString`, and `Throwable.getMessage` return raw `null`!** Unboxing `null` into a Flix enum or `String` and matching on it triggers an instant `NullPointerException`. Every Java lookup in `src/Weft/` MUST follow this two-line guard:
> ```flix
> let raw = map.get(key);
> if (Objects.isNull(raw)) None else Some(unchecked_cast(raw as MyFlixType))
> ```

---

## 4. Lexical Regions (`region rc`), Varargs Arrays, `unsafe` Soundness & `SyncCell`

Flix lets us write zero-allocation imperative loops and call Java `byte[]`/varargs methods inside pure functions via **lexically scoped regions**:

```flix
// 1. Region array literal for Java varargs (`LinkOption...`, `String...`, `CopyOption...`)
region rc {
    let emptyParts: Array[String, rc] = Array#{} @ rc;
    let copyOpts: Array[CopyOption, rc] =
        Array#{checked_cast(StandardCopyOption.ATOMIC_MOVE), checked_cast(StandardCopyOption.REPLACE_EXISTING)} @ rc;
    ...
}

// 2. Pure byte-array FFI wrapper (`src/Weft/Compression.flix:71-88`)
pub def gzip(data: Vector[Int8]): Vector[Int8] =
    region rc {
        let dataArr = Vector.toArray(rc, data);
        unsafe { Read[Global], IO } {
            let baos = new ByteArrayOutputStream();
            let gos = new GZIPOutputStream(baos);
            try {
                gos.write(dataArr);
                gos.finish();
                gos.close();
                Array.toVector(baos.toByteArray())
            } catch {
                case ex: Throwable =>
                    try { gos.close() } catch { case _: Throwable => () };
                    throw ex
            }
        }
    }
```

Whenever you see or write `region rc` + `unsafe { Read[Global], IO }` in Weft, verify **all three soundness rules**:

1. **Java varargs are explicit region arrays (`Array#{...} @ rc`):** Flix does not synthesize hidden varargs arrays behind your back. When calling Java `Paths.get(String first, String... more)` or `Files.readAttributes(Path, Class, LinkOption...)`, allocate `Array#{} @ rc` inside a tiny `region rc` (`SafeFs.flix:45-55`, `StaticFiles.flix:221-226`). The region capability `Read[rc]` / `Write[rc]` is discharged automatically at the closing `}` of `region rc`!
2. **Why `Read[Global]` appears on Java-returned arrays:** When Java allocates and returns a `byte[]` (`baos.toByteArray()`, `s.getBytes(StandardCharsets.UTF_8)`, or `Mac.doFinal()`), Flix stamps that array with the `Global` region (`Array[Int8, Global]`). Calling `Array.toVector(...)` copies those bytes into a fresh, immutable `Vector[Int8]`, emitting effect `Read[Global]`.
3. **The strict contract for `unsafe { Read[Global], IO }`:** You may **only** suppress `IO` / `Read[Global]` with `unsafe` when the block is **referentially transparent**:
   - Inputs are immutable values (`String`, `Vector[Int8]`, `Int64`);
   - Every mutable Java buffer (`ByteArrayOutputStream`, `GZIPOutputStream`, `Mac`, `MessageDigest`) is allocated *freshly inside the call* and never stored in or read from external state;
   - The return value is copied into an immutable Flix value (`Vector[Int8]`, `String`, `Bool`) before exiting, so no `Array[_, rc]` or `Array[_, Global]` alias ever escapes!
   Functions that read clocks, environment variables, files, sockets, or shared caches are **not** referentially transparent and MUST keep `\ IO` (or an algebraic effect) in their signature—note `unsafe Read[Global] as IO { Array.toVector(raw) }` (`Body.flix:159`, and `Array.toVector(resBytes)` at `Server.flix:787`), which converts `Read[Global]` *into* `IO` rather than erasing `IO`!

### Cross-Thread State: `SyncCell[s]` (`src/Weft/Internal/SyncCell.flix`)

Because references in `region rc` cannot outlive their lexical scope or cross onto background virtual threads, single-node in-memory stores (`Cache`, `SessionStore`, `RateLimiter`, `JobStore`, `ScheduleStore`, `Storage`) isolate cross-thread state inside [`src/Weft/Internal/SyncCell.flix`](../src/Weft/Internal/SyncCell.flix) (`lines 1-52`):

```flix
pub enum SyncCell[s] {
    case SyncCell(ReentrantLock, Ref[s, Global])
}

pub def make(initial: s): SyncCell[s] \ IO =
    SyncCell.SyncCell(
        new ReentrantLock(),
        unsafe Write[Global] as IO { Ref.fresh(Global, initial) }
    )

pub def withLock(lock: ReentrantLock, action: Unit -> a \ IO): a \ IO = {
    lock.lock();
    try {
        let r = action();
        lock.unlock();
        r
    } catch {
        case ex: Throwable =>
            lock.unlock();
            throw ex
    }
}

pub def modify(cell: SyncCell[s], f: s -> (a, s)): a \ IO = {
    let SyncCell.SyncCell(lock, stateRef) = cell;
    withLock(lock, () -> {
        let cur = unsafe Read[Global] as IO { Ref.get(stateRef) };
        let (res, next) = f(cur);
        unsafe Write[Global] as IO { Ref.put(next, stateRef) };
        res
    })
}
```

Look closely at `SyncCell.modify`:
- **`ReentrantLock` unmounts virtual threads cleanly** under contention instead of pinning OS carrier threads like `synchronized`.
- **Why `f: s -> (a, s)` MUST be pure (`\ {}`):** Flix has `try / catch (Throwable)`, not `try / finally`. If `f` were allowed to perform an unhandled algebraic effect (`\ ef`), raising that effect would unwind via Flix's effect continuation mechanism—*not* by throwing a JVM `Throwable`—**skipping `catch (Throwable)` and leaving `ReentrantLock` permanently deadlocked!** Keeping `f` pure (`s -> (a, s)`) makes effect-unwind lock leaks statically impossible, and enables **Golden Law #1** (`f` is reused identically inside `region rc` for `runPure`!).

---

## 5. Anonymous JVM Subclasses, Process Singletons & `Clo$...applyFrame` Bytecode Anatomy

Three final JVM runtime mechanics complete your mastery of Flix's backend:

### 1. Anonymous Java Implementations & Keyword Escaping (`def $run`)

Flix compiles `new JavaInterfaceOrAbstractClass { ... }` directly into an anonymous JVM class capturing lexical variables (`Server.flix:343-348, 508-581`, `TlsLoader.flix:231-271`):
- The **first parameter** of every method is explicitly `_this: EnclosingJavaType` (binding JVM local slot 0, `aload_0`).
- Any Java method whose name collides with a Flix reserved keyword—most notably `java.lang.Runnable.run()`, colliding with Flix's `run { ... } with ...` keyword—is prefixed with **`$`** (`def $run(_this: Runnable): Unit \ IO`), instructing the Flix parser to treat `run` as an identifier while emitting `public void run()` in the generated `.class` file.

### 2. Per-JVM Singletons Without `static` (`System.getProperties()`)

Flix bans mutable module-level `static` fields, keeping 99% of the framework free of global state. In **one** internal test-infrastructure module—[`src/Weft/Internal/PgTestServer.flix`](../src/Weft/Internal/PgTestServer.flix) (`lines 58-79`)—all 39 parallel test suites in `flix test` need to coordinate around **one** shared ephemeral PostgreSQL server and template-DB registry:

```flix
def stateRegistryKey(): String = "weft.internal.pg_test_server.v1"

def getRegistry(): ConcurrentHashMap[String, JObject] \ IO = {
    let props = System.getProperties();
    let keyObj: JObject = unchecked_cast(stateRegistryKey() as JObject);
    let existing = props.get(keyObj);
    if (not Objects.isNull(existing)) {
        unchecked_cast(existing as ConcurrentHashMap[String, JObject])
    } else {
        let fresh: ConcurrentHashMap[String, JObject] = new ConcurrentHashMap();
        ...
        let prev = props.putIfAbsent(keyObj, unchecked_cast(fresh as JObject));
        if (Objects.isNull(prev)) fresh
        else unchecked_cast(prev as ConcurrentHashMap[String, JObject])
    }
}
```

Because `java.util.Properties` inherits directly from `java.util.Hashtable<Object, Object>`, `props.putIfAbsent` is atomically synchronized across the entire JVM process—giving `PgTestServer` a race-free singleton anchor with zero helper Java `.java` files!

### 3. Concrete Bytecode Anatomy of `Clo$...applyFrame` & The 64 KiB Limit

How does Flix `0.82.3` compile algebraic effects (`Req`, `Res`, `Db`, `Session`, `Assert`) onto a standard JVM that has no native delimited-continuation bytecode for user-defined effects?

Understanding the generated state machine explains both why Flix effects are fast and why one specific JVM limit exists:

```text
Source Flix function with 3 effectful calls:
  def checkout(): Response \ {Req, Auth, Db} = {
      let cart = Req.requireTypedJson();      // Effect call #0 -> suspension point pc = 1
      let uid  = Auth.userId();               // Effect call #1 -> suspension point pc = 2
      let id   = Db.execute(insertOrder(...));// Effect call #2 -> suspension point pc = 3
      Response.created("${id}")
  }

Conceptual JVM class emitted by Flix backend (`Clo$checkout...` implementing `Resumption` frame):
  class Clo$checkout extends Fn... {
      int pc;                 // Current resumption state (0 = initial entry, 1, 2, 3...)
      Object loc_cart;        // Spilled live local variables across suspension points!
      long   loc_uid;

      Object applyFrame(Object resumeArg) {
          switch (this.pc) {  // JVM `tableswitch` instruction!
              case 0:
                  this.pc = 1;
                  // Call Req.requireTypedJson(); if it suspends to handler Req,
                  // stack unwinds capturing `this` frame in a one-shot continuation list!
                  ...
              case 1:
                  this.loc_cart = resumeArg;
                  this.pc = 2;
                  // Call Auth.userId() ...
              case 2:
                  this.loc_uid = ((Long) resumeArg).longValue();
                  this.pc = 3;
                  // Call Db.execute(...) ...
              case 3:
                  long id = ((Long) resumeArg).longValue();
                  return Response.created(Long.toString(id));
          }
      }
  }
```

Look closely at what that transformation does:
1. **Direct fast path + lightweight frame capture on suspension:** When a function performs effect operations, Flix compiles its body into a `Clo$...` closure class whose **`applyFrame`** method contains a `tableswitch` over `pc` and fields saving live local variables across suspension points. When `handler Req { def request(k) = k(req) }` invokes `k(req)`, it simply passes `req` into the captured `applyFrame` chain, jumping via `tableswitch` straight to the exact `case` label after `Req.request()`!
2. **Why giant monolithic functions hit 65,535 bytes (`MethodTooLargeException`):**

> [!WARNING]
> **Respect the 64 KiB JVM `applyFrame` Ceiling**
> Section 4.7.3 of the JVM Class File Specification stores every method's `code_length` in an unsigned 16-bit integer—hard-capping any single JVM method at **65,535 bytes (64 KiB)** of bytecode.
>
> Each sequential effectful call inside **one single function or lambda** adds another `tableswitch` arm, local-variable spill/restore instructions, and continuation-unwind check inside that single `Clo$...applyFrame` method. Inline 150+ effectful statements (`Db.execute`, `TestSession.postForm`, `TestAssert.status`) inside one huge monolithic `@Test` or route body, and `applyFrame` crosses 65,535 bytes, crashing bytecode emission with:
> `org.objectweb.asm.MethodTooLargeException: Method too large: Clo$...applyFrame`
>
> **The 30-second cure:** Decompose any long effectful workflow or multi-persona E2E test into 3–5 cohesive named helper `def`s (`def seedCatalog(...)`, `def submitOrderStep(...)`, `def verifyAuditLog(...)`). Each named `def` compiles into its **own** separate `Clo$...` class with its own compact `applyFrame` `tableswitch` well under 8 KiB!

With Flix's data representations, regions, cast discipline, and `applyFrame` execution model under our belt, Chapter 03 opens [`src/Weft/Server.flix`](../src/Weft/Server.flix) and traces every line of the live Undertow XNIO + Virtual Thread HTTP/1.1 and HTTP/2 engine.

---

[← Previous: Chapter 01](01-the-physics-of-the-loom.md) · [Table of Contents](README.md) · [Next: Chapter 03 →](03-inside-weft-server.md)
