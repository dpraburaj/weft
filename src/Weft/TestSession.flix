pub mod Weft.TestSession {
    use Util.Json
    use Util.Json.Json.{JObject, JString}
    use Weft.App
    use Weft.Body
    use Weft.Headers
    use Weft.Method
    use Weft.Multipart
    use Weft.Multipart.UploadedFile
    use Weft.Request
    use Weft.Response
    use Weft.Status
    use Weft.TestClient
    use Weft.TestSession
    use Weft.Url

    import java.lang.Exception
    import java.lang.System
    import java.time.ZonedDateTime
    import java.time.ZoneOffset
    import java.time.format.DateTimeFormatter
    import java.util.Locale

    ///
    /// Pure, region-scoped stateful test browser for multi-step HTTP journeys
    /// (zero sockets, zero `IO`).
    ///
    /// Automatically persists `Set-Cookie` headers across requests (honoring `Max-Age`,
    /// `Expires`, `Path`, `Domain`, and `Secure`, including intermediate redirect hops),
    /// caches the latest CSRF token seen in HTML responses (`<meta name="csrf-token">`
    /// or `_csrf` input) for opt-in `*WithCsrf` helpers, supports explicit (`follow`,
    /// `followOnce`, `getFollowing`) and automatic (`withFollowRedirects`) redirect following,
    /// first-class HTMX requests (`hxGet`, `hxPostForm`, `hxPostWithCsrf`, `hxDelete`, ...),
    /// and JSON helpers.
    ///
    pub enum TestSession[r: Region] {
        case TestSession({
            cookies         = Ref[Map[String, CookieEntry], r],
            defaultHeaders  = Ref[Headers, r],
            followRedirects = Ref[Bool, r],
            maxRedirects    = Ref[Int32, r],
            autoCsrf        = Ref[Bool, r],
            csrfToken       = Ref[Option[String], r],
            remoteAddr      = Ref[Option[String], r],
            secure          = Ref[Bool, r],
            host            = Ref[Option[String], r],
            nowMs           = Ref[Option[Int64], r],
            lastUrl         = Ref[Option[String], r],
            lastRequest     = Ref[Option[Request], r],
            lastResponse    = Ref[Option[Response], r]
        })
    }

    type alias CookieEntry = {
        value    = String,
        path     = String,
        domain   = Option[String],
        hostOnly = Option[String],
        secure   = Bool
    }

    ///
    /// Creates a fresh stateful `TestSession[r]` in local region `rc`.
    /// Redirect following and automatic CSRF attachment default to `false`
    /// (enable with `withFollowRedirects(true)` / `withAutoCsrf(true)`).
    ///
    pub def make(rc: Region[r]): TestSession[r] \ Write[r] =
        TestSession.TestSession({
            cookies         = Ref.fresh(rc, Map.empty()),
            defaultHeaders  = Ref.fresh(rc, Headers.empty()),
            followRedirects = Ref.fresh(rc, false),
            maxRedirects    = Ref.fresh(rc, 10),
            autoCsrf        = Ref.fresh(rc, false),
            csrfToken       = Ref.fresh(rc, None),
            remoteAddr      = Ref.fresh(rc, None),
            secure          = Ref.fresh(rc, false),
            host            = Ref.fresh(rc, None),
            nowMs           = Ref.fresh(rc, None),
            lastUrl         = Ref.fresh(rc, None),
            lastRequest     = Ref.fresh(rc, None),
            lastResponse    = Ref.fresh(rc, None)
        })

    // --- Configuration (Chainable) ---

    ///
    /// Enables or disables automatic CSRF token header attachment (`X-CSRF-Token`) on
    /// unsafe methods (`POST`/`PUT`/`PATCH`/`DELETE`) whenever a CSRF token has been seen.
    ///
    pub def withAutoCsrf(enabled: Bool, s: TestSession[r]): TestSession[r] \ Write[r] = {
        let TestSession.TestSession(st) = s;
        Ref.put(enabled, st#autoCsrf);
        s
    }

    ///
    /// Enables or disables automatic redirect following (`301`/`302`/`303`/`307`/`308`).
    ///
    pub def withFollowRedirects(enabled: Bool, s: TestSession[r]): TestSession[r] \ Write[r] = {
        let TestSession.TestSession(st) = s;
        Ref.put(enabled, st#followRedirects);
        s
    }

    ///
    /// Sets the maximum number of redirect hops before returning the last redirect response.
    ///
    pub def withMaxRedirects(n: Int32, s: TestSession[r]): TestSession[r] \ Write[r] = {
        let TestSession.TestSession(st) = s;
        Ref.put(Int32.max(0, n), st#maxRedirects);
        s
    }

    ///
    /// Sets a default header attached to every subsequent request unless overridden per-request.
    ///
    pub def withHeader(name: String, value: String, s: TestSession[r]): TestSession[r] \ {Read[r], Write[r]} = {
        let TestSession.TestSession(st) = s;
        Ref.transform(h -> Headers.set(name, value, h), st#defaultHeaders);
        s
    }

    ///
    /// Sets a default `Authorization: Bearer <token>` header on the session.
    ///
    pub def withBearer(token: String, s: TestSession[r]): TestSession[r] \ {Read[r], Write[r]} =
        withHeader("Authorization", "Bearer ${token}", s)

    ///
    /// Removes a single default header (case-insensitive) from the session.
    ///
    pub def withoutHeader(name: String, s: TestSession[r]): TestSession[r] \ {Read[r], Write[r]} = {
        let TestSession.TestSession(st) = s;
        Ref.transform(h -> Headers.remove(name, h), st#defaultHeaders);
        s
    }

    ///
    /// Sets a simulated client peer IP (`Request.remoteAddr`) attached to every request
    /// unless overridden per-request (useful for rate-limiter and proxy tests).
    ///
    pub def withRemoteAddr(ip: String, s: TestSession[r]): TestSession[r] \ Write[r] = {
        let TestSession.TestSession(st) = s;
        Ref.put(Some(ip), st#remoteAddr);
        s
    }

    ///
    /// Marks the simulated browser connection as HTTPS (`true`) or plain HTTP (`false`).
    /// Cookies with the `Secure` attribute are only sent when `withSecure(true)` is active
    /// (or when the request carries `X-Forwarded-Proto: https`).
    ///
    pub def withSecure(enabled: Bool, s: TestSession[r]): TestSession[r] \ Write[r] = {
        let TestSession.TestSession(st) = s;
        Ref.put(enabled, st#secure);
        s
    }

    ///
    /// Sets the simulated browser host (and default `Host` header) used for RFC 6265
    /// cookie `Domain` matching.
    ///
    pub def withHost(hostVal: String, s: TestSession[r]): TestSession[r] \ {Read[r], Write[r]} = {
        let TestSession.TestSession(st) = s;
        let trimmed = String.trim(hostVal);
        if (String.isEmpty(trimmed)) {
            Ref.put(None, st#host);
            Ref.transform(h -> Headers.remove("Host", h), st#defaultHeaders)
        } else {
            Ref.put(Some(normalizeHost(trimmed)), st#host);
            Ref.transform(h -> Headers.set("Host", trimmed, h), st#defaultHeaders)
        };
        s
    }

    ///
    /// Sets an explicit simulated timestamp (epoch ms) for deterministic `Expires` cookie checks.
    ///
    pub def withNowMs(tsMs: Int64, s: TestSession[r]): TestSession[r] \ Write[r] = {
        let TestSession.TestSession(st) = s;
        Ref.put(Some(tsMs), st#nowMs);
        s
    }

    ///
    /// Removes all default headers from the session.
    ///
    pub def clearHeaders(s: TestSession[r]): Unit \ Write[r] = {
        let TestSession.TestSession(st) = s;
        Ref.put(Headers.empty(), st#defaultHeaders)
    }

    ///
    /// Resets cookies, cached CSRF token, default headers, remoteAddr, and last URL/response
    /// (simulates opening a fresh browser session).
    ///
    pub def reset(s: TestSession[r]): Unit \ Write[r] = {
        let TestSession.TestSession(st) = s;
        Ref.put(Map.empty(), st#cookies);
        Ref.put(Headers.empty(), st#defaultHeaders);
        Ref.put(None, st#csrfToken);
        Ref.put(None, st#remoteAddr);
        Ref.put(None, st#host);
        Ref.put(None, st#lastUrl);
        Ref.put(None, st#lastRequest);
        Ref.put(None, st#lastResponse)
    }

    // --- Cookie Jar Inspection & Manipulation ---

    pub def cookies(s: TestSession[r]): Map[String, String] \ Read[r] = {
        let TestSession.TestSession(st) = s;
        Map.map(e -> e#value, Ref.get(st#cookies))
    }

    pub def cookie(name: String, s: TestSession[r]): Option[String] \ Read[r] = {
        let TestSession.TestSession(st) = s;
        Map.get(name, Ref.get(st#cookies)) |> Option.map(e -> e#value)
    }

    pub def setCookie(name: String, value: String, s: TestSession[r]): Unit \ {Read[r], Write[r]} = {
        let TestSession.TestSession(st) = s;
        let entry: CookieEntry = {
            value    = value,
            path     = "/",
            domain   = None,
            hostOnly = None,
            secure   = false
        };
        Ref.transform(m -> Map.insert(name, entry, m), st#cookies)
    }

    pub def deleteCookie(name: String, s: TestSession[r]): Unit \ {Read[r], Write[r]} = {
        let TestSession.TestSession(st) = s;
        Ref.transform(m -> Map.remove(name, m), st#cookies)
    }

    pub def clearCookies(s: TestSession[r]): Unit \ Write[r] = {
        let TestSession.TestSession(st) = s;
        Ref.put(Map.empty(), st#cookies)
    }

    // --- Cached CSRF Token Inspection & Manipulation ---

    ///
    /// Returns the most recent CSRF token automatically extracted from an HTML
    /// response (`<meta name="csrf-token" content="...">` or `<input name="_csrf" value="...">`).
    ///
    pub def csrfToken(s: TestSession[r]): Option[String] \ Read[r] = {
        let TestSession.TestSession(st) = s;
        Ref.get(st#csrfToken)
    }

    ///
    /// Explicitly sets the cached CSRF token used by `*WithCsrf` helpers.
    ///
    pub def setCsrfToken(token: String, s: TestSession[r]): Unit \ Write[r] = {
        let TestSession.TestSession(st) = s;
        Ref.put(Some(token), st#csrfToken)
    }

    ///
    /// Clears the cached CSRF token.
    ///
    pub def clearCsrfToken(s: TestSession[r]): Unit \ Write[r] = {
        let TestSession.TestSession(st) = s;
        Ref.put(None, st#csrfToken)
    }

    // --- Navigation History Inspection ---

    ///
    /// Returns the URL (path + optional `?query`) of the most recently executed request
    /// (including the final target of any followed redirects).
    ///
    pub def lastUrl(s: TestSession[r]): Option[String] \ Read[r] = {
        let TestSession.TestSession(st) = s;
        Ref.get(st#lastUrl)
    }

    ///
    /// Returns the most recently received `Response`, if any request has been sent.
    ///
    pub def lastResponse(s: TestSession[r]): Option[Response] \ Read[r] = {
        let TestSession.TestSession(st) = s;
        Ref.get(st#lastResponse)
    }

    // --- Sending Requests ---

    ///
    /// Sends `req` through `app` with stored cookies and default headers, updating the
    /// cookie jar from any `Set-Cookie` response headers and following redirects if enabled.
    ///
    pub def send(req: Request, app: App[ef], s: TestSession[r]): Response \ ef + {Read[r], Write[r]} = {
        let TestSession.TestSession(st) = s;
        if (Ref.get(st#followRedirects))
            sendFollowing(req, app, s)
        else
            sendNoRedirect(req, app, s)
    }

    ///
    /// Sends `req` through `app` without following redirects (still updates cookies and cached CSRF token).
    ///
    pub def sendNoRedirect(req: Request, app: App[ef], s: TestSession[r]): Response \ ef + {Read[r], Write[r]} = {
        let TestSession.TestSession(st) = s;
        let basePrepared = attachSessionState(req, s);
        let prepared =
            if (Ref.get(st#autoCsrf) and isUnsafeMethod(Request.method(basePrepared)) and not hasExplicitCsrfInBody(basePrepared))
                attachCsrfHeader(basePrepared, s)
            else
                basePrepared;
        let reqUrl = formatRequestUrl(prepared);
        let res = app(prepared);
        absorbCookies(prepared, res, s);
        absorbCsrfToken(res, s);
        Ref.put(Some(reqUrl), st#lastUrl);
        Ref.put(Some(prepared), st#lastRequest);
        Ref.put(Some(res), st#lastResponse);
        res
    }

    def hasExplicitCsrfInBody(req: Request): Bool = {
        let ct = Request.header("Content-Type", req) |> Option.getWithDefault("") |> String.toLowerCase;
        if (String.contains({substr = "application/x-www-form-urlencoded"}, ct)) {
            Map.memberOf("_csrf", Url.parseQueryAll(Request.body(req)))
        } else if (String.contains({substr = "multipart/form-data"}, ct)) {
            String.contains({substr = "name=\"_csrf\""}, Request.body(req))
        } else {
            false
        }
    }

    def isUnsafeMethod(m: Method): Bool = match m {
        case Method.Post   => true
        case Method.Put    => true
        case Method.Patch  => true
        case Method.Delete => true
        case _             => false
    }

    ///
    /// Sends an empty-body `POST` request to `path`.
    ///
    pub def post(path: String, app: App[ef], s: TestSession[r]): Response \ ef + {Read[r], Write[r]} =
        send(Request.make(Method.Post, path), app, s)

    ///
    /// Sends `req` through `app` and follows redirects (`301`/`302`/`303`/`307`/`308`)
    /// up to `maxRedirects`, persisting cookies and CSRF tokens seen on every hop.
    ///
    def buildRedirectRequest(curReq: Request, code: Int32, rawLoc: String, s: TestSession[r]): Request \ Read[r] = {
        let curHostOpt = currentRequestHost(curReq, s);
        let (resolvedPath, targetHostOpt, isCrossOrigin) = resolveRedirectTarget(Request.path(curReq), curHostOpt, rawLoc);
        let baseReq = if (code == 307 or code == 308) {
            // Never forward stale Cookie header (let attachSessionState apply updated jar);
            // on cross-origin redirects also strip Authorization, X-CSRF-Token, and old Host.
            let h0 = Headers.remove("Cookie", Request.headers(curReq));
            let h1 = if (isCrossOrigin) {
                h0
                    |> Headers.remove("Authorization")
                    |> Headers.remove("X-CSRF-Token")
                    |> Headers.remove("Host")
            } else h0;
            Request.make(Request.method(curReq), resolvedPath)
                |> Request.withHeaders(h1)
                |> Request.withBodyValue(Request.bodyValue(curReq))
        } else {
            Request.get(resolvedPath)
        };
        match targetHostOpt {
            case Some(h) => Request.withHeader("Host", h, baseReq)
            case None    => baseReq
        }
    }

    pub def sendFollowing(req: Request, app: App[ef], s: TestSession[r]): Response \ ef + {Read[r], Write[r]} = {
        let TestSession.TestSession(st) = s;
        let maxHops = Ref.get(st#maxRedirects);
        def loop(curReq: Request, hopsRemaining: Int32): Response \ ef + {Read[r], Write[r]} = {
            let res = sendNoRedirect(curReq, app, s);
            let code = Status.code(Response.status(res));
            if (isRedirectCode(code) and hopsRemaining > 0) {
                match nonEmptyHeader("Location", res) {
                    case None => res
                    case Some(loc) =>
                        let nextReq = buildRedirectRequest(curReq, code, loc, s);
                        loop(nextReq, hopsRemaining - 1)
                }
            } else {
                res
            }
        };
        loop(req, maxHops)
    }

    ///
    /// Follows a redirect response returned by an earlier request — ideal for asserting a
    /// `303 See Other` + `Location` (or HTMX `HX-Redirect`) before loading the target page.
    ///
    /// Follows standard HTTP redirects (`301`/`302`/`303`/`307`/`308` via `Location`,
    /// preserving method & body on `307`/`308` and resolving relative URLs) as well as
    /// HTMX `HX-Redirect` headers, continuing through any subsequent redirect chain up to
    /// `maxRedirects`. Returns `res` unchanged if it is not a redirect.
    ///
    pub def follow(res: Response, app: App[ef], s: TestSession[r]): Response \ ef + {Read[r], Write[r]} = {
        let TestSession.TestSession(st) = s;
        match redirectLocation(res) {
            case None => res
            case Some(loc) =>
                let code = Status.code(Response.status(res));
                let curReq = Option.getWithDefault(Request.get("/"), Ref.get(st#lastRequest));
                let nextReq = buildRedirectRequest(curReq, code, loc, s);
                sendFollowing(nextReq, app, s)
        }
    }

    ///
    /// Follows at most one redirect hop from `res` (`Location` on 3xx, or `HX-Redirect`),
    /// preserving method & body on `307`/`308` and resolving relative URLs.
    /// Returns `res` unchanged if it is not a redirect.
    ///
    pub def followOnce(res: Response, app: App[ef], s: TestSession[r]): Response \ ef + {Read[r], Write[r]} = {
        let TestSession.TestSession(st) = s;
        match redirectLocation(res) {
            case None => res
            case Some(loc) =>
                let code = Status.code(Response.status(res));
                let curReq = Option.getWithDefault(Request.get("/"), Ref.get(st#lastRequest));
                let nextReq = buildRedirectRequest(curReq, code, loc, s);
                sendNoRedirect(nextReq, app, s)
        }
    }

    ///
    /// Sends `GET path` and follows any redirect chain regardless of the session's
    /// `followRedirects` setting.
    ///
    pub def getFollowing(path: String, app: App[ef], s: TestSession[r]): Response \ ef + {Read[r], Write[r]} =
        sendFollowing(Request.get(path), app, s)

    // --- Ergonomic HTTP Verb Helpers ---

    pub def get(path: String, app: App[ef], s: TestSession[r]): Response \ ef + {Read[r], Write[r]} =
        send(Request.get(path), app, s)

    ///
    /// Sends `GET` to `path` with URL-encoded query parameters `params`.
    ///
    pub def getQuery(
        path: String,
        params: List[(String, String)],
        app: App[ef],
        s: TestSession[r]
    ): Response \ ef + {Read[r], Write[r]} =
        send(Request.get(appendQuery(path, params)), app, s)

    pub def head(path: String, app: App[ef], s: TestSession[r]): Response \ ef + {Read[r], Write[r]} =
        send(Request.head(path), app, s)

    pub def delete(path: String, app: App[ef], s: TestSession[r]): Response \ ef + {Read[r], Write[r]} =
        send(Request.delete(path), app, s)

    ///
    /// Sends `DELETE path` attaching the cached CSRF token in `X-CSRF-Token` when present.
    ///
    pub def deleteWithCsrf(path: String, app: App[ef], s: TestSession[r]): Response \ ef + {Read[r], Write[r]} =
        send(attachCsrfHeader(Request.delete(path), s), app, s)

    pub def postText(path: String, body: String, app: App[ef], s: TestSession[r]): Response \ ef + {Read[r], Write[r]} =
        send(
            Request.post(path)
                |> Request.withHeader("Content-Type", "text/plain")
                |> Request.withBody(body),
            app,
            s
        )

    pub def postBytes(
        path: String,
        contentType: String,
        data: Vector[Int8],
        app: App[ef],
        s: TestSession[r]
    ): Response \ ef + {Read[r], Write[r]} =
        send(
            Request.post(path)
                |> Request.withHeader("Content-Type", contentType)
                |> Request.withBytes(data),
            app,
            s
        )

    pub def postForm(
        path: String,
        fields: List[(String, String)],
        app: App[ef],
        s: TestSession[r]
    ): Response \ ef + {Read[r], Write[r]} =
        send(
            Request.post(path)
                |> Request.withHeader("Content-Type", "application/x-www-form-urlencoded")
                |> Request.withBody(Url.encodeQuery(fields)),
            app,
            s
        )

    ///
    /// Like `postForm`, automatically injecting the session's last cached CSRF token as
    /// `_csrf` (unless `fields` already includes `"_csrf"`).
    ///
    pub def postFormWithCsrf(
        path: String,
        fields: List[(String, String)],
        app: App[ef],
        s: TestSession[r]
    ): Response \ ef + {Read[r], Write[r]} =
        postForm(path, injectCsrfField(fields, s), app, s)

    pub def postMultipart(
        path: String,
        fields: List[(String, String)],
        files: List[UploadedFile],
        app: App[ef],
        s: TestSession[r]
    ): Response \ ef + {Read[r], Write[r]} = {
        let boundary = "WeftSessionBoundary7MA4YWxkTrZu0gW";
        let payload = Multipart.encode(boundary, fields, files);
        send(
            Request.post(path)
                |> Request.withHeader("Content-Type", "multipart/form-data; boundary=${boundary}")
                |> Request.withBytes(payload),
            app,
            s
        )
    }

    ///
    /// Like `postMultipart`, automatically injecting the session's last cached CSRF token as
    /// `_csrf` (unless `fields` already includes `"_csrf"`).
    ///
    pub def postMultipartWithCsrf(
        path: String,
        fields: List[(String, String)],
        files: List[UploadedFile],
        app: App[ef],
        s: TestSession[r]
    ): Response \ ef + {Read[r], Write[r]} =
        postMultipart(path, injectCsrfField(fields, s), files, app, s)

    // --- JSON Helpers ---

    ///
    /// Sends `GET path` with `Accept: application/json`.
    ///
    pub def getJson(path: String, app: App[ef], s: TestSession[r]): Response \ ef + {Read[r], Write[r]} =
        send(Request.get(path) |> Request.withHeader("Accept", "application/json"), app, s)

    ///
    /// Sends `DELETE path` with `Accept: application/json`.
    ///
    pub def deleteJson(path: String, app: App[ef], s: TestSession[r]): Response \ ef + {Read[r], Write[r]} =
        send(Request.delete(path) |> Request.withHeader("Accept", "application/json"), app, s)

    pub def postJson(path: String, payload: Json, app: App[ef], s: TestSession[r]): Response \ ef + {Read[r], Write[r]} =
        send(
            Request.post(path)
                |> Request.withHeader("Content-Type", "application/json")
                |> Request.withHeader("Accept", "application/json")
                |> Request.withBody(Json.toCompactString(payload)),
            app,
            s
        )

    ///
    /// Sends `POST path` with a pre-encoded JSON string body (`Content-Type: application/json`).
    ///
    pub def postJsonString(path: String, rawJson: String, app: App[ef], s: TestSession[r]): Response \ ef + {Read[r], Write[r]} =
        send(
            Request.post(path)
                |> Request.withHeader("Content-Type", "application/json")
                |> Request.withHeader("Accept", "application/json")
                |> Request.withBody(rawJson),
            app,
            s
        )

    ///
    /// Sends a GraphQL query/mutation to `/graphql` via `POST` with properly JSON-encoded `{"query": ...}`.
    ///
    pub def postGraphQl(gqlQuery: String, app: App[ef], s: TestSession[r]): Response \ ef + {Read[r], Write[r]} =
        postGraphQlAt("/graphql", gqlQuery, app, s)

    ///
    /// Sends a GraphQL query/mutation to `path` via `POST` with properly JSON-encoded `{"query": ...}`.
    ///
    pub def postGraphQlAt(path: String, gqlQuery: String, app: App[ef], s: TestSession[r]): Response \ ef + {Read[r], Write[r]} =
        postJson(path, JObject(Map#{"query" => JString(gqlQuery)}), app, s)

    ///
    /// Sends a one-shot `GET path` with `Authorization: Bearer <token>` without mutating session default headers.
    ///
    pub def getBearer(path: String, token: String, app: App[ef], s: TestSession[r]): Response \ ef + {Read[r], Write[r]} =
        send(
            Request.get(path)
                |> Request.withHeader("Authorization", "Bearer ${token}")
                |> Request.withHeader("Accept", "application/json"),
            app,
            s
        )

    ///
    /// Sends a one-shot `POST path` with `Authorization: Bearer <token>` and a raw JSON string body
    /// without mutating session default headers.
    ///
    pub def postBearerJson(path: String, token: String, rawJson: String, app: App[ef], s: TestSession[r]): Response \ ef + {Read[r], Write[r]} =
        send(
            Request.post(path)
                |> Request.withHeader("Authorization", "Bearer ${token}")
                |> Request.withHeader("Content-Type", "application/json")
                |> Request.withHeader("Accept", "application/json")
                |> Request.withBody(rawJson),
            app,
            s
        )

    ///
    /// Convenience login flow: performs `GET loginPath` (to establish a session & absorb CSRF token),
    /// then `POST loginPath` with URL-encoded `fields` and the absorbed CSRF token.
    ///
    pub def submitLoginForm(
        loginPath: String,
        fields: List[(String, String)],
        app: App[ef],
        s: TestSession[r]
    ): Response \ ef + {Read[r], Write[r]} = {
        let _ = get(loginPath, app, s);
        postFormWithCsrf(loginPath, fields, app, s)
    }

    ///
    /// Extracts the first `href="<prefix>..."` attribute value from an HTML response body
    /// (respecting exact attribute name boundaries and HTML entity decoding).
    ///
    pub def extractHref(prefix: String, res: Response): Option[String] =
        TestClient.extractAttrWithPrefix(None, "href", prefix, Response.body(res))

    ///
    /// Extracts the first `<form ... action="<prefix>...">` attribute value from an HTML response body
    /// (respecting exact attribute name boundaries and HTML entity decoding).
    ///
    pub def extractFormAction(prefix: String, res: Response): Option[String] =
        TestClient.extractAttrWithPrefix(Some("form"), "action", prefix, Response.body(res))

    ///
    /// Like `postJson`, also attaching the cached CSRF token in `X-CSRF-Token` when present.
    ///
    pub def postJsonWithCsrf(path: String, payload: Json, app: App[ef], s: TestSession[r]): Response \ ef + {Read[r], Write[r]} =
        send(
            Request.post(path)
                |> Request.withHeader("Content-Type", "application/json")
                |> Request.withHeader("Accept", "application/json")
                |> Request.withBody(Json.toCompactString(payload))
                |> (req -> attachCsrfHeader(req, s)),
            app,
            s
        )

    pub def putJson(path: String, payload: Json, app: App[ef], s: TestSession[r]): Response \ ef + {Read[r], Write[r]} =
        send(
            Request.put(path)
                |> Request.withHeader("Content-Type", "application/json")
                |> Request.withHeader("Accept", "application/json")
                |> Request.withBody(Json.toCompactString(payload)),
            app,
            s
        )

    ///
    /// Like `putJson`, also attaching the cached CSRF token in `X-CSRF-Token` when present.
    ///
    pub def putJsonWithCsrf(path: String, payload: Json, app: App[ef], s: TestSession[r]): Response \ ef + {Read[r], Write[r]} =
        send(
            Request.put(path)
                |> Request.withHeader("Content-Type", "application/json")
                |> Request.withHeader("Accept", "application/json")
                |> Request.withBody(Json.toCompactString(payload))
                |> (req -> attachCsrfHeader(req, s)),
            app,
            s
        )

    pub def patchJson(path: String, payload: Json, app: App[ef], s: TestSession[r]): Response \ ef + {Read[r], Write[r]} =
        send(
            Request.patch(path)
                |> Request.withHeader("Content-Type", "application/json")
                |> Request.withHeader("Accept", "application/json")
                |> Request.withBody(Json.toCompactString(payload)),
            app,
            s
        )

    ///
    /// Like `patchJson`, also attaching the cached CSRF token in `X-CSRF-Token` when present.
    ///
    pub def patchJsonWithCsrf(path: String, payload: Json, app: App[ef], s: TestSession[r]): Response \ ef + {Read[r], Write[r]} =
        send(
            Request.patch(path)
                |> Request.withHeader("Content-Type", "application/json")
                |> Request.withHeader("Accept", "application/json")
                |> Request.withBody(Json.toCompactString(payload))
                |> (req -> attachCsrfHeader(req, s)),
            app,
            s
        )

    // --- HTMX Helpers ---

    ///
    /// Sends an HTMX `GET path` request (`HX-Request: true`).
    ///
    pub def hxGet(path: String, app: App[ef], s: TestSession[r]): Response \ ef + {Read[r], Write[r]} =
        send(Request.get(path) |> Request.withHeader("HX-Request", "true"), app, s)

    ///
    /// Sends an HTMX `GET` request (`HX-Request: true`) to `path` with URL-encoded `params`.
    ///
    pub def hxGetQuery(
        path: String,
        params: List[(String, String)],
        app: App[ef],
        s: TestSession[r]
    ): Response \ ef + {Read[r], Write[r]} =
        send(Request.get(appendQuery(path, params)) |> Request.withHeader("HX-Request", "true"), app, s)

    ///
    /// Sends an HTMX `POST path` URL-encoded form request (`HX-Request: true`) without
    /// auto-attaching a CSRF token (useful for testing CSRF rejection).
    ///
    pub def hxPostForm(
        path: String,
        fields: List[(String, String)],
        app: App[ef],
        s: TestSession[r]
    ): Response \ ef + {Read[r], Write[r]} =
        send(
            Request.post(path)
                |> Request.withHeader("HX-Request", "true")
                |> Request.withHeader("Content-Type", "application/x-www-form-urlencoded")
                |> Request.withBody(Url.encodeQuery(fields)),
            app,
            s
        )

    ///
    /// Sends an HTMX `POST path` URL-encoded form request (`HX-Request: true`) and
    /// automatically attaches the cached CSRF token in `X-CSRF-Token` when present.
    ///
    pub def hxPostFormWithCsrf(
        path: String,
        fields: List[(String, String)],
        app: App[ef],
        s: TestSession[r]
    ): Response \ ef + {Read[r], Write[r]} =
        send(
            Request.post(path)
                |> Request.withHeader("HX-Request", "true")
                |> Request.withHeader("Content-Type", "application/x-www-form-urlencoded")
                |> Request.withBody(Url.encodeQuery(fields))
                |> (req -> attachCsrfHeader(req, s)),
            app,
            s
        )

    ///
    /// Alias for `hxPostFormWithCsrf`.
    ///
    pub def hxPostWithCsrf(
        path: String,
        fields: List[(String, String)],
        app: App[ef],
        s: TestSession[r]
    ): Response \ ef + {Read[r], Write[r]} =
        hxPostFormWithCsrf(path, fields, app, s)

    ///
    /// Sends an HTMX `PUT path` URL-encoded form request (`HX-Request: true`) without auto-CSRF.
    ///
    pub def hxPutForm(
        path: String,
        fields: List[(String, String)],
        app: App[ef],
        s: TestSession[r]
    ): Response \ ef + {Read[r], Write[r]} =
        send(
            Request.put(path)
                |> Request.withHeader("HX-Request", "true")
                |> Request.withHeader("Content-Type", "application/x-www-form-urlencoded")
                |> Request.withBody(Url.encodeQuery(fields)),
            app,
            s
        )

    ///
    /// Like `hxPutForm`, automatically attaching the cached CSRF token in `X-CSRF-Token`.
    ///
    pub def hxPutFormWithCsrf(
        path: String,
        fields: List[(String, String)],
        app: App[ef],
        s: TestSession[r]
    ): Response \ ef + {Read[r], Write[r]} =
        send(
            Request.put(path)
                |> Request.withHeader("HX-Request", "true")
                |> Request.withHeader("Content-Type", "application/x-www-form-urlencoded")
                |> Request.withBody(Url.encodeQuery(fields))
                |> (req -> attachCsrfHeader(req, s)),
            app,
            s
        )

    ///
    /// Sends an HTMX `PATCH path` URL-encoded form request (`HX-Request: true`) without auto-CSRF.
    ///
    pub def hxPatchForm(
        path: String,
        fields: List[(String, String)],
        app: App[ef],
        s: TestSession[r]
    ): Response \ ef + {Read[r], Write[r]} =
        send(
            Request.patch(path)
                |> Request.withHeader("HX-Request", "true")
                |> Request.withHeader("Content-Type", "application/x-www-form-urlencoded")
                |> Request.withBody(Url.encodeQuery(fields)),
            app,
            s
        )

    ///
    /// Like `hxPatchForm`, automatically attaching the cached CSRF token in `X-CSRF-Token`.
    ///
    pub def hxPatchFormWithCsrf(
        path: String,
        fields: List[(String, String)],
        app: App[ef],
        s: TestSession[r]
    ): Response \ ef + {Read[r], Write[r]} =
        send(
            Request.patch(path)
                |> Request.withHeader("HX-Request", "true")
                |> Request.withHeader("Content-Type", "application/x-www-form-urlencoded")
                |> Request.withBody(Url.encodeQuery(fields))
                |> (req -> attachCsrfHeader(req, s)),
            app,
            s
        )

    ///
    /// Sends an HTMX `DELETE path` request (`HX-Request: true`) without auto-CSRF.
    ///
    pub def hxDelete(path: String, app: App[ef], s: TestSession[r]): Response \ ef + {Read[r], Write[r]} =
        send(Request.delete(path) |> Request.withHeader("HX-Request", "true"), app, s)

    ///
    /// Sends an HTMX `DELETE path` request (`HX-Request: true`) and automatically attaches
    /// the cached CSRF token in `X-CSRF-Token` when present.
    ///
    pub def hxDeleteWithCsrf(path: String, app: App[ef], s: TestSession[r]): Response \ ef + {Read[r], Write[r]} =
        send(
            Request.delete(path)
                |> Request.withHeader("HX-Request", "true")
                |> (req -> attachCsrfHeader(req, s)),
            app,
            s
        )

    ///
    /// Extracts a CSRF token from an HTML response (checks `<meta name="csrf-token" content="...">`
    /// and `<input ... name="_csrf" ... value="...">`).
    ///
    pub def extractCsrfToken(res: Response): Option[String] =
        TestClient.extractCsrfToken(res)

    ///
    /// Extracts the `value="..."` attribute from an `<input ... name="<fieldName>" ...>` tag
    /// in an HTML response body.
    ///
    pub def extractInputValue(fieldName: String, res: Response): Option[String] =
        TestClient.extractInputValue(fieldName, res)

    // --- Internal Cookie Jar, CSRF, Redirect & Header Helpers ---

    def isRedirectCode(code: Int32): Bool =
        code == 301 or code == 302 or code == 303 or code == 307 or code == 308

    def nonEmptyHeader(name: String, res: Response): Option[String] =
        match Response.header(name, res) {
            case Some(v) if not String.isEmpty(String.trim(v)) => Some(String.trim(v))
            case _                                             => None
        }

    def redirectLocation(res: Response): Option[String] = {
        let code = Status.code(Response.status(res));
        if (isRedirectCode(code))
            match nonEmptyHeader("Location", res) {
                case Some(loc) => Some(loc)
                case None      => nonEmptyHeader("HX-Redirect", res)
            }
        else
            nonEmptyHeader("HX-Redirect", res)
    }

    def stripFragment(u: String): String =
        match String.indexOfLeft({substr = "#"}, u) {
            case Some(i) => String.sliceLeft({end = i}, u)
            case None    => u
        }

    def resolveDotSegments(path: String): String = {
        let (pathPart, queryPart) = match String.indexOfLeft({substr = "?"}, path) {
            case Some(qi) => (String.sliceLeft({end = qi}, path), String.sliceRight({start = qi}, path))
            case None     => (path, "")
        };
        let trailingSlash = String.length(pathPart) > 1 and String.endsWith({suffix = "/"}, pathPart);
        let segs = String.splitOn({substr = "/"}, pathPart) |> List.filter(s -> not String.isEmpty(s));
        let resolved = List.foldLeft((stack, seg) ->
            if (seg == ".") stack
            else if (seg == "..") match stack { case _ :: rest => rest case Nil => Nil }
            else seg :: stack
        , Nil, segs) |> List.reverse;
        let base = match resolved {
            case Nil => "/"
            case xs  => "/" + String.intercalate("/", xs) + (if (trailingSlash) "/" else "")
        };
        "${base}${queryPart}"
    }

    def resolveRedirectTarget(
        currentPath: String,
        currentHostOpt: Option[String],
        rawLoc: String
    ): (String, Option[String], Bool) = {
        let clean = stripFragment(String.trim(rawLoc));
        let lower = String.toLowerCase(clean);
        let absRestOpt = match String.stripPrefix({substr = "https://"}, lower) {
            case Some(_) => Some(String.drop(8, clean))
            case None => match String.stripPrefix({substr = "http://"}, lower) {
                case Some(_) => Some(String.drop(7, clean))
                case None    => None
            }
        };
        match absRestOpt {
            case Some(afterScheme) =>
                let (auth, pathAndQ) = match String.indexOfLeft({substr = "/"}, afterScheme) {
                    case Some(si) => (String.sliceLeft({end = si}, afterScheme), String.sliceRight({start = si}, afterScheme))
                    case None =>
                        match String.indexOfLeft({substr = "?"}, afterScheme) {
                            case Some(qi) => (String.sliceLeft({end = qi}, afterScheme), "/" + String.sliceRight({start = qi}, afterScheme))
                            case None     => (afterScheme, "/")
                        }
                };
                let targetHost = normalizeHost(auth);
                let cross = match currentHostOpt {
                    case Some(ch) => ch != targetHost
                    case None     => true
                };
                (resolveDotSegments(pathAndQ), Some(auth), cross)
            case None =>
                if (String.startsWith({prefix = "/"}, clean)) {
                    (resolveDotSegments(clean), None, false)
                } else if (String.startsWith({prefix = "?"}, clean)) {
                    let basePathOnly = match String.indexOfLeft({substr = "?"}, currentPath) {
                        case Some(qi) => String.sliceLeft({end = qi}, currentPath)
                        case None     => currentPath
                    };
                    let normBase = if (String.isEmpty(basePathOnly)) "/" else basePathOnly;
                    ("${normBase}${clean}", None, false)
                } else {
                    let basePathOnly = match String.indexOfLeft({substr = "?"}, currentPath) {
                        case Some(qi) => String.sliceLeft({end = qi}, currentPath)
                        case None     => currentPath
                    };
                    let dir = match String.indexOfRight({substr = "/"}, basePathOnly) {
                        case Some(si) => String.sliceLeft({end = si + 1}, basePathOnly)
                        case None     => "/"
                    };
                    (resolveDotSegments("${dir}${clean}"), None, false)
                }
        }
    }

    def injectCsrfField(fields: List[(String, String)], s: TestSession[r]): List[(String, String)] \ Read[r] =
        if (List.exists(match (k, _) -> k == "_csrf", fields))
            fields
        else
            match csrfToken(s) {
                case Some(tok) => ("_csrf", tok) :: fields
                case None      => fields
            }

    def attachCsrfHeader(req: Request, s: TestSession[r]): Request \ Read[r] =
        if (Option.nonEmpty(Request.header("X-CSRF-Token", req)))
            req
        else
            match csrfToken(s) {
                case Some(tok) => Request.withHeader("X-CSRF-Token", tok, req)
                case None      => req
            }

    def isHtmlResponse(res: Response): Bool =
        match Response.header("Content-Type", res) {
            case None => false
            case Some(ct) =>
                let lower = String.toLowerCase(ct);
                String.contains({substr = "text/html"}, lower) or
                String.contains({substr = "application/xhtml+xml"}, lower)
        }

    def absorbCsrfToken(res: Response, s: TestSession[r]): Unit \ Write[r] =
        if (not isHtmlResponse(res)) ()
        else match Response.bodyValue(res) {
            case Body.Text(_) =>
                match TestClient.extractCsrfToken(res) {
                    case Some(tok) if not String.isEmpty(tok) =>
                        let TestSession.TestSession(st) = s;
                        Ref.put(Some(tok), st#csrfToken)
                    case _ => ()
                }
            case _ => ()
        }

    def appendQuery(path: String, params: List[(String, String)]): String =
        if (List.isEmpty(params)) path
        else {
            let (beforeFrag, fragPart) = match String.indexOfLeft({substr = "#"}, path) {
                case Some(hi) => (String.sliceLeft({end = hi}, path), String.sliceRight({start = hi}, path))
                case None     => (path, "")
            };
            let encoded = Url.encodeQuery(params);
            let sep = if (String.contains({substr = "?"}, beforeFrag)) "&" else "?";
            "${beforeFrag}${sep}${encoded}${fragPart}"
        }

    def formatRequestUrl(req: Request): String = {
        let p = Request.path(req);
        let q = Request.rawQuery(req);
        if (String.isEmpty(q)) p else "${p}?${q}"
    }

    def normalizeHost(raw: String): String = {
        let lower = String.toLowerCase(String.trim(raw));
        if (String.startsWith({prefix = "["}, lower)) {
            match String.indexOfLeft({substr = "]"}, lower) {
                case Some(rb) => String.sliceLeft({end = rb + 1}, lower)
                case None     => lower
            }
        } else {
            match String.indexOfLeft({substr = ":"}, lower) {
                case Some(c) => String.sliceLeft({end = c}, lower)
                case None    => lower
            }
        }
    }

    def currentRequestHost(req: Request, s: TestSession[r]): Option[String] \ Read[r] = {
        let TestSession.TestSession(st) = s;
        match Request.header("Host", req) {
            case Some(h) if not String.isEmpty(String.trim(h)) => Some(normalizeHost(h))
            case _ => Ref.get(st#host)
        }
    }

    def cookiePathMatches(cookiePath: String, reqPath: String): Bool =
        if (cookiePath == "/" or cookiePath == reqPath) true
        else if (String.startsWith({prefix = cookiePath}, reqPath)) {
            if (String.endsWith({suffix = "/"}, cookiePath)) true
            else String.charAt(String.length(cookiePath), reqPath) == '/'
        } else false

    def cookieDomainMatches(domainOpt: Option[String], hostOnlyOpt: Option[String], reqHostOpt: Option[String]): Bool =
        match (domainOpt, hostOnlyOpt, reqHostOpt) {
            case (Some(dom), _, Some(h)) =>
                h == dom or String.endsWith({suffix = ".${dom}"}, h)
            case (Some(dom), _, None) =>
                dom == "localhost"
            case (None, Some(origH), Some(h)) =>
                h == origH
            case (None, _, _) =>
                true
        }

    def defaultCookiePath(reqPath: String): String =
        if (String.isEmpty(reqPath) or not String.startsWith({prefix = "/"}, reqPath)) "/"
        else match String.indexOfRight({substr = "/"}, reqPath) {
            case Some(i) if i > 0 => String.sliceLeft({end = i}, reqPath)
            case _                => "/"
        }

    def attachSessionState(req: Request, s: TestSession[r]): Request \ Read[r] = {
        let TestSession.TestSession(st) = s;
        // Merge default headers under explicit request headers (request wins)
        let mergedHeaders = Headers.merge(Ref.get(st#defaultHeaders), Request.headers(req));
        let r1 = Request.withHeaders(mergedHeaders, req);
        // Apply default remoteAddr if request does not already specify one
        let r2 = match (Request.remoteAddr(r1), Ref.get(st#remoteAddr)) {
            case (None, Some(ip)) => Request.withRemoteAddr(ip, r1)
            case _                => r1
        };
        let reqPath = Request.path(r2);
        let isReqSecure =
            Ref.get(st#secure) or
            String.toLowerCase(Option.getWithDefault("", Request.header("X-Forwarded-Proto", r2))) == "https";
        let reqHostOpt = currentRequestHost(r2, s);
        // Merge matching session cookies under explicit request cookies (request wins)
        let jar = Ref.get(st#cookies);
        Map.foldLeftWithKey((acc, name, entry) ->
            if (Option.nonEmpty(Request.cookie(name, acc))) acc
            else if (entry#secure and not isReqSecure) acc
            else if (not cookiePathMatches(entry#path, reqPath)) acc
            else if (not cookieDomainMatches(entry#domain, entry#hostOnly, reqHostOpt)) acc
            else Request.withCookie(name, entry#value, acc)
        , r2, jar)
    }

    def stripOptionalQuotes(s: String): String = {
        let t = String.trim(s);
        let n = String.length(t);
        if (n >= 2 and String.charAt(0, t) == '"' and String.charAt(n - 1, t) == '"')
            String.trim(String.slice({start = 1}, {end = n - 1}, t))
        else t
    }

    def isAllAsciiDigits(s: String): Bool =
        not String.isEmpty(s) and String.forAll(c -> c >= '0' and c <= '9', s)

    def parseMaxAgeExpired(rawVal: String): Option[Bool] = {
        let v = stripOptionalQuotes(rawVal);
        if (String.isEmpty(v)) None
        else match Int64.fromString(v) {
            case Some(n) => Some(n <= 0i64)
            case None =>
                // Handle overflowing integers (> Int64.maxValue or < Int64.minValue)
                if (String.startsWith({prefix = "-"}, v) and isAllAsciiDigits(String.drop(1, v)))
                    Some(true)
                else if (String.startsWith({prefix = "+"}, v) and isAllAsciiDigits(String.drop(1, v)))
                    Some(false)
                else if (isAllAsciiDigits(v))
                    Some(false)
                else
                    None
        }
    }

    def parseHttpDateMs(rawVal: String): Option[Int64] = {
        let v = stripOptionalQuotes(rawVal);
        if (String.isEmpty(v)) None
        else unsafe IO {
            def tryFmt(fmt: DateTimeFormatter): Option[Int64] \ IO =
                try {
                    let zdt = ZonedDateTime.parse(v, fmt);
                    Some(zdt.toInstant().toEpochMilli())
                } catch {
                    case _: Exception => None
                };
            match tryFmt(DateTimeFormatter.RFC_1123_DATE_TIME) {
                case Some(ms) => Some(ms)
                case None =>
                    let p1 = DateTimeFormatter.ofPattern("EEE, dd-MMM-yyyy HH:mm:ss z", Locale.US);
                    match tryFmt(p1) {
                        case Some(ms) => Some(ms)
                        case None =>
                            let p2 = DateTimeFormatter.ofPattern("EEE, dd MMM yyyy HH:mm:ss z", Locale.US);
                            match tryFmt(p2) {
                                case Some(ms) => Some(ms)
                                case None =>
                                    let p3 = DateTimeFormatter.ofPattern("EEE, dd-MMM-yy HH:mm:ss z", Locale.US).withZone(ZoneOffset.UTC);
                                    tryFmt(p3)
                            }
                    }
            }
        }
    }

    def referenceNowMs(res: Response, s: TestSession[r]): Int64 \ Read[r] = {
        let TestSession.TestSession(st) = s;
        match Ref.get(st#nowMs) {
            case Some(t) => t
            case None =>
                match Option.flatMap(parseHttpDateMs, Response.header("Date", res)) {
                    case Some(t) => t
                    case None    => unsafe IO { System.currentTimeMillis() }
                }
        }
    }

    def parseCookieAttrs(
        attrs: List[String],
        reqPath: String,
        reqHostOpt: Option[String],
        res: Response,
        s: TestSession[r]
    ): (Bool, String, Option[String], Option[String], Bool) \ Read[r] = {
        let initPath = defaultCookiePath(reqPath);
        let (maxAgeExpOpt, expiresMsOpt, pathVal, domainOpt, isSec) =
            List.foldLeft((acc, attr) -> {
                let (maOpt, exOpt, pVal, dOpt, secFlag) = acc;
                match String.indexOfLeft({substr = "="}, attr) {
                    case None =>
                        if (String.toLowerCase(String.trim(attr)) == "secure")
                            (maOpt, exOpt, pVal, dOpt, true)
                        else acc
                    case Some(idx) =>
                        let k = String.toLowerCase(String.trim(String.sliceLeft({end = idx}, attr)));
                        let rawV = String.trim(String.sliceRight({start = idx + 1}, attr));
                        if (k == "max-age") {
                            match parseMaxAgeExpired(rawV) {
                                case Some(expBool) => (Some(expBool), exOpt, pVal, dOpt, secFlag)
                                case None          => acc
                            }
                        } else if (k == "expires") {
                            match parseHttpDateMs(rawV) {
                                case Some(ms) => (maOpt, Some(ms), pVal, dOpt, secFlag)
                                case None     => acc
                            }
                        } else if (k == "path") {
                            let cleanP = stripOptionalQuotes(rawV);
                            if (String.startsWith({prefix = "/"}, cleanP))
                                (maOpt, exOpt, cleanP, dOpt, secFlag)
                            else acc
                        } else if (k == "domain") {
                            let cleanD = stripOptionalQuotes(rawV) |> String.toLowerCase;
                            let noDot = if (String.startsWith({prefix = "."}, cleanD)) String.drop(1, cleanD) else cleanD;
                            if (not String.isEmpty(noDot))
                                (maOpt, exOpt, pVal, Some(noDot), secFlag)
                            else acc
                        } else acc
                }
            }, (None, None, initPath, None, false), attrs);
        // RFC 6265 §5.3: Max-Age takes precedence over Expires
        let expired = match maxAgeExpOpt {
            case Some(expBool) => expBool
            case None =>
                match expiresMsOpt {
                    case Some(expMs) => expMs <= referenceNowMs(res, s)
                    case None        => false
                }
        };
        let hostOnly = match domainOpt {
            case Some(_) => None
            case None    => reqHostOpt
        };
        (expired, pathVal, domainOpt, hostOnly, isSec)
    }

    def absorbCookies(req: Request, res: Response, s: TestSession[r]): Unit \ {Read[r], Write[r]} = {
        let TestSession.TestSession(st) = s;
        let reqPath = Request.path(req);
        let reqHostOpt = currentRequestHost(req, s);
        let setCookies = Headers.getAll("Set-Cookie", Response.headers(res));
        List.forEach(rawHeader -> {
            let parts = String.splitOn({substr = ";"}, rawHeader) |> List.map(String.trim);
            match parts {
                case nameVal :: attrs =>
                    match String.indexOfLeft({substr = "="}, nameVal) {
                        case None => ()
                        case Some(idx) =>
                            let k = String.trim(String.sliceLeft({end = idx}, nameVal));
                            let v = String.trim(String.sliceRight({start = idx + 1}, nameVal));
                            if (String.isEmpty(k))
                                ()
                            else {
                                let (expired, pathVal, domainOpt, hostOnlyOpt, isSec) =
                                    parseCookieAttrs(attrs, reqPath, reqHostOpt, res, s);
                                if (expired)
                                    Ref.transform(m -> Map.remove(k, m), st#cookies)
                                else {
                                    let entry: CookieEntry = {
                                        value    = v,
                                        path     = pathVal,
                                        domain   = domainOpt,
                                        hostOnly = hostOnlyOpt,
                                        secure   = isSec
                                    };
                                    Ref.transform(m -> Map.insert(k, entry, m), st#cookies)
                                }
                            }
                    }
                case Nil => ()
            }
        }, setCookies)
    }

}
