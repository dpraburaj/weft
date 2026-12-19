pub mod Weft.TestSession {
    use Weft.App
    use Weft.Body
    use Weft.Headers
    use Weft.Json
    use Weft.Method
    use Weft.Multipart
    use Weft.Request
    use Weft.Response
    use Weft.Status
    use Weft.TestClient
    use Weft.TestSession
    use Weft.TestSession.HttpExchange
    use Weft.UploadedFile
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
            csrfToken       = Ref[Option[String], r],
            remoteAddr      = Ref[Option[String], r],
            lastUrl         = Ref[Option[String], r],
            lastResponse    = Ref[Option[Response], r],
            recording       = Ref[Bool, r],
            exchanges       = Ref[List[HttpExchange], r]
        })
    }

    ///
    /// A single HTTP request/response exchange captured by `TestSession` when
    /// recording is enabled (`TestSession.withRecording(true)`).
    ///
    pub enum HttpExchange {
        case HttpExchange({
            method     = Method,
            path       = String,
            status     = Int32,
            reqPreview = Option[String],
            resPreview = Option[String]
        })
    }

    ///
    /// Creates a fresh stateful `TestSession[r]` in local region `rc`.
    /// Redirect following defaults to `false` (enable with `TestSession.withFollowRedirects(true)`).
    /// Exchange recording defaults to `false` (enable with `TestSession.withRecording(true)`).
    ///
    pub def make(rc: Region[r]): TestSession[r] \ Write[r] =
        TestSession.TestSession({
            cookies         = Ref.fresh(rc, Map.empty()),
            defaultHeaders  = Ref.fresh(rc, Headers.empty()),
            followRedirects = Ref.fresh(rc, false),
            maxRedirects    = Ref.fresh(rc, 10),
            csrfToken       = Ref.fresh(rc, None),
            remoteAddr      = Ref.fresh(rc, None),
            lastUrl         = Ref.fresh(rc, None),
            lastResponse    = Ref.fresh(rc, None),
            recording       = Ref.fresh(rc, false),
            exchanges       = Ref.fresh(rc, Nil)
        })

    // --- Configuration (Chainable) ---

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
        Ref.put(None, st#lastResponse);
        Ref.put(Nil, st#exchanges)
    }

    // --- E2E HTTP Exchange Recording ---

    ///
    /// Enables or disables recording of HTTP request/response exchanges on `s`
    /// (useful for inspecting request/response exchanges in E2E tests and `Weft.Behavior`).
    ///
    pub def withRecording(enabled: Bool, s: TestSession[r]): TestSession[r] \ Write[r] = {
        let TestSession.TestSession(st) = s;
        Ref.put(enabled, st#recording);
        s
    }

    ///
    /// Returns all recorded `HttpExchange`s in chronological order without clearing them.
    ///
    pub def exchanges(s: TestSession[r]): List[HttpExchange] \ Read[r] = {
        let TestSession.TestSession(st) = s;
        List.reverse(Ref.get(st#exchanges))
    }

    ///
    /// Returns all recorded `HttpExchange`s in chronological order and clears the buffer.
    ///
    pub def drainExchanges(s: TestSession[r]): List[HttpExchange] \ {Read[r], Write[r]} = {
        let TestSession.TestSession(st) = s;
        let captured = List.reverse(Ref.get(st#exchanges));
        Ref.put(Nil, st#exchanges);
        captured
    }

    ///
    /// Clears any recorded `HttpExchange`s buffered on `s`.
    ///
    pub def clearExchanges(s: TestSession[r]): Unit \ Write[r] = {
        let TestSession.TestSession(st) = s;
        Ref.put(Nil, st#exchanges)
    }

    pub def exchangeMethod(e: HttpExchange): Method              = let HttpExchange.HttpExchange(r) = e; r#method
    pub def exchangePath(e: HttpExchange): String                = let HttpExchange.HttpExchange(r) = e; r#path
    pub def exchangeStatus(e: HttpExchange): Int32               = let HttpExchange.HttpExchange(r) = e; r#status
    pub def exchangeReqPreview(e: HttpExchange): Option[String]  = let HttpExchange.HttpExchange(r) = e; r#reqPreview
    pub def exchangeResPreview(e: HttpExchange): Option[String]  = let HttpExchange.HttpExchange(r) = e; r#resPreview

    pub def exchangeToJson(e: HttpExchange): Json = {
        let HttpExchange.HttpExchange(r) = e;
        let base =
            ("method", Json.str("${r#method}")) ::
            ("path",   Json.str(r#path)) ::
            ("status", Json.int(r#status)) ::
            Nil;
        let withReq = match r#reqPreview {
            case Some(p) => List.append(base, ("reqPreview", Json.str(p)) :: Nil)
            case None    => base
        };
        let withRes = match r#resPreview {
            case Some(p) => List.append(withReq, ("resPreview", Json.str(p)) :: Nil)
            case None    => withReq
        };
        Json.obj(withRes)
    }

    ///
    /// Generates a Mermaid `sequenceDiagram` from recorded E2E `HttpExchange`s.
    ///
    pub def exchangesToMermaid(exs: List[HttpExchange]): String = region rc {
        let sb = StringBuilder.empty(rc);
        StringBuilder.appendLine("sequenceDiagram", sb);
        StringBuilder.appendLine("    participant Client", sb);
        StringBuilder.appendLine("    participant App", sb);
        List.forEach(e -> {
            let HttpExchange.HttpExchange(r) = e;
            let cleanPath = String.replace({src = ";"}, {dst = ","}, r#path);
            StringBuilder.appendLine("    Client->>App: ${r#method} ${cleanPath}", sb);
            StringBuilder.appendLine("    App-->>Client: HTTP ${r#status}", sb)
        }, exs);
        StringBuilder.toString(sb)
    }

    ///
    /// Renders a clean, zero-dependency, theme-aware native SVG HTTP sequence diagram
    /// from recorded E2E `HttpExchange`s.
    ///
    pub def exchangesToSvg(exs: List[HttpExchange]): String = region rc {
        let width = 520;
        let xClient = 100;
        let xApp = 420;
        let topY = 42;
        let rowH = 34;
        let startY = topY + 28;
        let pairCount = List.length(exs);
        let bottomY = startY + pairCount * rowH * 2 + 10;
        let height = bottomY + 16;

        let sb = StringBuilder.empty(rc);
        StringBuilder.appendString(
            "<svg class=\"seq-svg\" viewBox=\"0 0 ${width} ${height}\" style=\"max-width:${width}px\" role=\"img\" aria-label=\"HTTP sequence diagram\" xmlns=\"http://www.w3.org/2000/svg\">",
            sb
        );
        StringBuilder.appendString(
            "<defs>" +
            "<marker id=\"arr-accent\" viewBox=\"0 0 10 10\" refX=\"9\" refY=\"5\" markerWidth=\"6\" markerHeight=\"6\" orient=\"auto-start-reverse\"><path d=\"M0,1 L9,5 L0,9 z\" fill=\"var(--accent)\"/></marker>" +
            "<marker id=\"arr-fail\" viewBox=\"0 0 10 10\" refX=\"9\" refY=\"5\" markerWidth=\"6\" markerHeight=\"6\" orient=\"auto-start-reverse\"><path d=\"M0,1 L9,5 L0,9 z\" fill=\"var(--fail)\"/></marker>" +
            "<marker id=\"arr-muted\" viewBox=\"0 0 10 10\" refX=\"9\" refY=\"5\" markerWidth=\"6\" markerHeight=\"6\" orient=\"auto-start-reverse\"><path d=\"M0,1 L9,5 L0,9 z\" fill=\"var(--muted)\"/></marker>" +
            "</defs>",
            sb
        );

        // Lifelines & headers
        List.forEach(match (cx, label) -> {
            let bx = cx - 48;
            StringBuilder.appendString(
                "<line x1=\"${cx}\" y1=\"${topY}\" x2=\"${cx}\" y2=\"${bottomY}\" stroke=\"var(--border-strong)\" stroke-width=\"1\" stroke-dasharray=\"3 4\"/>",
                sb
            );
            StringBuilder.appendString(
                "<rect x=\"${bx}\" y=\"12\" width=\"96\" height=\"28\" rx=\"2\" fill=\"var(--surface)\" stroke=\"var(--border-strong)\" stroke-width=\"1\"/>",
                sb
            );
            StringBuilder.appendString(
                "<text x=\"${cx}\" y=\"30\" text-anchor=\"middle\" font-size=\"11.5\" font-weight=\"600\" fill=\"var(--text)\">${label}</text>",
                sb
            )
        }, (xClient, "Client") :: (xApp, "App") :: Nil);

        let midX = (xClient + xApp) / 2;
        List.forEach(match (idx, e) -> {
            let HttpExchange.HttpExchange(r) = e;
            let yReq = startY + idx * rowH * 2;
            let yRes = yReq + rowH;
            let reqLabel = "${r#method} ${truncatePreview(44, r#path)}";
            StringBuilder.appendString(
                "<line x1=\"${xClient}\" y1=\"${yReq}\" x2=\"${xApp - 4}\" y2=\"${yReq}\" stroke=\"var(--accent)\" stroke-width=\"1.5\" marker-end=\"url(#arr-accent)\"/>",
                sb
            );
            StringBuilder.appendString(
                "<text x=\"${midX}\" y=\"${yReq - 6}\" text-anchor=\"middle\" font-size=\"11\" font-weight=\"500\" font-family=\"var(--font-mono)\" fill=\"var(--text)\">${escapeSvgXml(reqLabel)}</text>",
                sb
            );
            let isErr = r#status >= 400;
            let resStroke = if (isErr) "var(--fail)" else "var(--muted)";
            let resMarker = if (isErr) "url(#arr-fail)" else "url(#arr-muted)";
            let resFill = if (isErr) "var(--fail)" else "var(--text-2)";
            StringBuilder.appendString(
                "<line x1=\"${xApp}\" y1=\"${yRes}\" x2=\"${xClient + 4}\" y2=\"${yRes}\" stroke=\"${resStroke}\" stroke-width=\"1.4\" stroke-dasharray=\"5 4\" marker-end=\"${resMarker}\"/>",
                sb
            );
            StringBuilder.appendString(
                "<text x=\"${midX}\" y=\"${yRes - 6}\" text-anchor=\"middle\" font-size=\"11\" font-family=\"var(--font-mono)\" fill=\"${resFill}\">HTTP ${r#status}</text>",
                sb
            )
        }, List.zipWithIndex(exs));

        StringBuilder.appendString("</svg>", sb);
        StringBuilder.toString(sb)
    }

    def previewBody(raw: String): Option[String] =
        if (String.isEmpty(raw)) None
        else Some(truncatePreview(240, raw))

    def truncatePreview(maxLen: Int32, s: String): String =
        if (String.length(s) <= maxLen) s
        else String.sliceLeft({end = maxLen}, s) + "..."

    def escapeSvgXml(s: String): String =
        s
            |> String.replace({src = "&"},  {dst = "&amp;"})
            |> String.replace({src = "<"},  {dst = "&lt;"})
            |> String.replace({src = ">"},  {dst = "&gt;"})
            |> String.replace({src = "\""}, {dst = "&quot;"})
            |> String.replace({src = "'"},  {dst = "&#39;"})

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
        let prepared = attachSessionState(req, s);
        let reqUrl = formatRequestUrl(prepared);
        let res = app(prepared);
        absorbCookies(res, s);
        absorbCsrfToken(res, s);
        Ref.put(Some(reqUrl), st#lastUrl);
        Ref.put(Some(res), st#lastResponse);
        if (Ref.get(st#recording)) {
            let ex = HttpExchange.HttpExchange({
                method     = Request.method(prepared),
                path       = reqUrl,
                status     = Response.statusCode(res),
                reqPreview = previewBody(Request.body(prepared)),
                resPreview = previewBody(Response.body(res))
            });
            Ref.transform(xs -> ex :: xs, st#exchanges)
        } else ();
        res
    }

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
