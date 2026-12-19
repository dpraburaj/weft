pub mod Weft.TestSession {
    use Weft.App
    use Weft.Body
    use Weft.Headers
    use Weft.Json
    use Weft.Method
    use Weft.Multipart
    use Weft.Multipart.UploadedFile
    use Weft.Request
    use Weft.Response
    use Weft.Status
    use Weft.TestClient
    use Weft.TestSession
    use Weft.Url

    ///
    /// Pure, region-scoped stateful test browser for multi-step HTTP journeys
    /// (zero sockets, zero `IO`).
    ///
    /// Automatically persists `Set-Cookie` headers across requests (including
    /// `Max-Age=0` deletions and intermediate redirect hops), caches the latest
    /// CSRF token seen in HTML responses (`<meta name="csrf-token">` or `_csrf` input)
    /// for opt-in `*WithCsrf` helpers, supports explicit (`follow`, `followOnce`,
    /// `getFollowing`) and automatic (`withFollowRedirects`) redirect following,
    /// first-class HTMX requests (`hxGet`, `hxPostForm`, `hxPostWithCsrf`, `hxDelete`, ...),
    /// and JSON helpers.
    ///
    pub enum TestSession[r: Region] {
        case TestSession({
            cookies         = Ref[Map[String, String], r],
            defaultHeaders  = Ref[Headers, r],
            followRedirects = Ref[Bool, r],
            maxRedirects    = Ref[Int32, r],
            autoCsrf        = Ref[Bool, r],
            csrfToken       = Ref[Option[String], r],
            remoteAddr      = Ref[Option[String], r],
            lastUrl         = Ref[Option[String], r],
            lastResponse    = Ref[Option[Response], r]
        })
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
            lastUrl         = Ref.fresh(rc, None),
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
        Ref.put(None, st#lastUrl);
        Ref.put(None, st#lastResponse)
    }

    // --- Cookie Jar Inspection & Manipulation ---

    pub def cookies(s: TestSession[r]): Map[String, String] \ Read[r] = {
        let TestSession.TestSession(st) = s;
        Ref.get(st#cookies)
    }

    pub def cookie(name: String, s: TestSession[r]): Option[String] \ Read[r] =
        Map.get(name, cookies(s))

    pub def setCookie(name: String, value: String, s: TestSession[r]): Unit \ {Read[r], Write[r]} = {
        let TestSession.TestSession(st) = s;
        Ref.transform(m -> Map.insert(name, value, m), st#cookies)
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
        let prepared = if (Ref.get(st#autoCsrf) and isUnsafeMethod(Request.method(basePrepared)))
            attachCsrfHeader(basePrepared, s)
        else
            basePrepared;
        let reqUrl = formatRequestUrl(prepared);
        let res = app(prepared);
        absorbCookies(res, s);
        absorbCsrfToken(res, s);
        Ref.put(Some(reqUrl), st#lastUrl);
        Ref.put(Some(res), st#lastResponse);
        res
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
    pub def sendFollowing(req: Request, app: App[ef], s: TestSession[r]): Response \ ef + {Read[r], Write[r]} = {
        let TestSession.TestSession(st) = s;
        let maxHops = Ref.get(st#maxRedirects);
        def loop(curReq: Request, hopsRemaining: Int32): Response \ ef + {Read[r], Write[r]} = {
            let res = sendNoRedirect(curReq, app, s);
            let code = Status.code(Response.status(res));
            if (isRedirectCode(code) and hopsRemaining > 0) {
                match Response.header("Location", res) {
                    case None => res
                    case Some(loc) =>
                        let nextReq = if (code == 307 or code == 308) {
                            Request.make(Request.method(curReq), loc)
                                |> Request.withHeaders(Request.headers(curReq))
                                |> Request.withBodyValue(Request.bodyValue(curReq))
                        } else {
                            Request.get(loc)
                        };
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
    /// Follows standard HTTP redirects (`301`/`302`/`303`/`307`/`308` via `Location`) as well as
    /// HTMX `HX-Redirect` headers, continuing through any subsequent redirect chain up to
    /// `maxRedirects`. Returns `res` unchanged if it is not a redirect.
    ///
    pub def follow(res: Response, app: App[ef], s: TestSession[r]): Response \ ef + {Read[r], Write[r]} =
        match redirectLocation(res) {
            case Some(loc) => sendFollowing(Request.get(loc), app, s)
            case None      => res
        }

    ///
    /// Follows at most one redirect hop from `res` (`Location` on 3xx, or `HX-Redirect`),
    /// returning `res` unchanged if it is not a redirect.
    ///
    pub def followOnce(res: Response, app: App[ef], s: TestSession[r]): Response \ ef + {Read[r], Write[r]} =
        match redirectLocation(res) {
            case Some(loc) => sendNoRedirect(Request.get(loc), app, s)
            case None      => res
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
                |> Request.withBody(Json.encode(payload)),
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
        postJson(path, Json.obj(("query", Json.str(gqlQuery)) :: Nil), app, s)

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
    /// Extracts the first `href="<prefix>..."` attribute value from an HTML response body.
    ///
    pub def extractHref(prefix: String, res: Response): Option[String] =
        extractAttrWithPrefix("href=\"", prefix, Response.body(res))

    ///
    /// Extracts the first `action="<prefix>..."` attribute value from an HTML response body.
    ///
    pub def extractFormAction(prefix: String, res: Response): Option[String] =
        extractAttrWithPrefix("action=\"", prefix, Response.body(res))

    def extractAttrWithPrefix(attrHead: String, prefix: String, html: String): Option[String] = {
        let marker = "${attrHead}${prefix}";
        match String.indexOf({substr = marker}, html) {
            case None => None
            case Some(idx) =>
                let rest = String.drop(idx + String.length(attrHead), html);
                match String.indexOf({substr = "\""}, rest) {
                    case None    => None
                    case Some(e) => Some(String.slice({start = 0}, {end = e}, rest))
                }
        }
    }

    ///
    /// Like `postJson`, also attaching the cached CSRF token in `X-CSRF-Token` when present.
    ///
    pub def postJsonWithCsrf(path: String, payload: Json, app: App[ef], s: TestSession[r]): Response \ ef + {Read[r], Write[r]} =
        send(
            Request.post(path)
                |> Request.withHeader("Content-Type", "application/json")
                |> Request.withHeader("Accept", "application/json")
                |> Request.withBody(Json.encode(payload))
                |> (req -> attachCsrfHeader(req, s)),
            app,
            s
        )

    pub def putJson(path: String, payload: Json, app: App[ef], s: TestSession[r]): Response \ ef + {Read[r], Write[r]} =
        send(
            Request.put(path)
                |> Request.withHeader("Content-Type", "application/json")
                |> Request.withHeader("Accept", "application/json")
                |> Request.withBody(Json.encode(payload)),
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
                |> Request.withBody(Json.encode(payload))
                |> (req -> attachCsrfHeader(req, s)),
            app,
            s
        )

    pub def patchJson(path: String, payload: Json, app: App[ef], s: TestSession[r]): Response \ ef + {Read[r], Write[r]} =
        send(
            Request.patch(path)
                |> Request.withHeader("Content-Type", "application/json")
                |> Request.withHeader("Accept", "application/json")
                |> Request.withBody(Json.encode(payload)),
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
                |> Request.withBody(Json.encode(payload))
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

    def redirectLocation(res: Response): Option[String] = {
        let code = Status.code(Response.status(res));
        if (isRedirectCode(code))
            Response.header("Location", res)
        else
            match Response.header("HX-Redirect", res) {
                case Some(loc) if not String.isEmpty(String.trim(loc)) => Some(String.trim(loc))
                case _                                                  => None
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

    def absorbCsrfToken(res: Response, s: TestSession[r]): Unit \ Write[r] =
        match Response.bodyValue(res) {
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
            let encoded = Url.encodeQuery(params);
            let sep = if (String.contains({substr = "?"}, path)) "&" else "?";
            "${path}${sep}${encoded}"
        }

    def formatRequestUrl(req: Request): String = {
        let p = Request.path(req);
        let q = Request.rawQuery(req);
        if (String.isEmpty(q)) p else "${p}?${q}"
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
        // Merge session cookies under explicit request cookies (request wins)
        let jar = Ref.get(st#cookies);
        Map.foldLeftWithKey((acc, name, value) ->
            if (Option.nonEmpty(Request.cookie(name, acc))) acc
            else Request.withCookie(name, value, acc)
        , r2, jar)
    }

    def absorbCookies(res: Response, s: TestSession[r]): Unit \ {Read[r], Write[r]} = {
        let TestSession.TestSession(st) = s;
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
                            else if (isExpiredCookie(attrs))
                                Ref.transform(m -> Map.remove(k, m), st#cookies)
                            else
                                Ref.transform(m -> Map.insert(k, v, m), st#cookies)
                    }
                case Nil => ()
            }
        }, setCookies)
    }

    def isExpiredCookie(attrs: List[String]): Bool =
        List.exists(attr -> {
            match String.indexOfLeft({substr = "="}, attr) {
                case None => false
                case Some(idx) =>
                    let k = String.toLowerCase(String.trim(String.sliceLeft({end = idx}, attr)));
                    let v = String.trim(String.sliceRight({start = idx + 1}, attr));
                    if (k == "max-age")
                        match Int32.fromString(v) {
                            case Some(n) => n <= 0
                            case None    => false
                        }
                    else
                        false
            }
        }, attrs)

}
