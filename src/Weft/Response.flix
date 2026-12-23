pub mod Weft.Response {
    use Util.Json
    use Util.Json.FromJson
    use Util.Json.JsonError
    use Util.Json.ToJson
    use Weft.Body
    use Weft.Cookie
    use Weft.Headers
    use Weft.Response
    use Weft.SseEvent
    use Weft.Status
    use Weft.StreamWriter

    ///
    /// Represents an immutable outgoing HTTP response.
    ///
    pub enum Response {
        case Response({
            status  = Status,
            headers = Headers,
            body    = Body
        })
    }

    instance Eq[Response] {
        pub def eq(a: Response, b: Response): Bool =
            let Response.Response(x) = a;
            let Response.Response(y) = b;
            x#status == y#status and
            x#headers == y#headers and
            x#body == y#body
    }

    instance ToString[Response] {
        pub def toString(res: Response): String =
            "Response(status=${Weft.Response.status(res)}, bytes=${Weft.Response.bodyLength(res)})"
    }

    ///
    /// Constructs a `Response` with the given status, headers, and UTF-8 text body.
    ///
    pub def make(st: Status, h: Headers, b: String): Response =
        Response.Response({ status = st, headers = h, body = Body.text(b) })

    ///
    /// Constructs a `Response` with the given status, headers, and `Body` (text or binary).
    ///
    pub def makeBody(st: Status, h: Headers, b: Body): Response =
        Response.Response({ status = st, headers = h, body = b })

    ///
    /// Returns a `200 OK` plain-text response.
    ///
    pub def text(b: String): Response =
        make(Status.ok(), Headers.singleton("Content-Type", "text/plain; charset=utf-8"), b)

    ///
    /// Alias for `Response.text`.
    ///
    pub def ok(b: String): Response = text(b)

    ///
    /// Returns a `200 OK` HTML response.
    ///
    pub def html(b: String): Response =
        make(Status.ok(), Headers.singleton("Content-Type", "text/html; charset=utf-8"), b)

    ///
    /// Returns a `200 OK` JSON response from a pre-encoded JSON string.
    ///
    pub def jsonString(b: String): Response =
        make(Status.ok(), Headers.singleton("Content-Type", "application/json; charset=utf-8"), b)

    ///
    /// Encodes any `Util.Json.ToJson` value (including `Util.Json.Json`) into a `200 OK`
    /// `application/json` `Response`.
    ///
    pub def encodeJson(x: a): Response with ToJson[a] =
        jsonString(Json.toCompactString(ToJson.toJson(x)))

    ///
    /// Encodes any `Util.Json.ToJson` value (including `Util.Json.Json`) into an
    /// `application/json` `Response` with a custom `Status`.
    ///
    pub def encodeJsonWithStatus(st: Status, x: a): Response with ToJson[a] =
        encodeJson(x) |> withStatus(st)

    ///
    /// Returns a `200 OK` binary response with the given `Content-Type` and raw bytes.
    ///
    pub def bytes(contentType: String, data: Vector[Int8]): Response =
        makeBody(Status.ok(), Headers.singleton("Content-Type", contentType), Body.bytes(data))

    ///
    /// Returns a `200 OK` chunked streaming response with the given `Content-Type`.
    /// The server flushes chunks as `writer` emits them without buffering the full response.
    ///
    pub def stream(contentType: String, writer: StreamWriter -> Unit \ IO): Response =
        makeBody(Status.ok(), Headers.singleton("Content-Type", contentType), Body.stream(writer))

    ///
    /// Returns a `200 OK` Server-Sent Events (`text/event-stream`) live streaming response
    /// with `Cache-Control: no-cache` and `X-Accel-Buffering: no`.
    ///
    pub def sse(writer: StreamWriter -> Unit \ IO): Response = {
        let h = Headers.empty()
            |> Headers.set("Content-Type", "text/event-stream; charset=utf-8")
            |> Headers.set("Cache-Control", "no-cache")
            |> Headers.set("X-Accel-Buffering", "no");
        makeBody(Status.ok(), h, Body.stream(writer))
    }

    ///
    /// Returns a 100% pure `200 OK` Server-Sent Events (`text/event-stream`) response
    /// encoding a finite list of `SseEvent` frames (ideal for short bursts and zero-IO tests).
    ///
    pub def sseEvents(events: List[SseEvent]): Response = {
        let encoded = List.map(SseEvent.encode, events) |> String.intercalate("");
        let h = Headers.empty()
            |> Headers.set("Content-Type", "text/event-stream; charset=utf-8")
            |> Headers.set("Cache-Control", "no-cache")
            |> Headers.set("X-Accel-Buffering", "no");
        makeBody(Status.ok(), h, Body.text(encoded))
    }

    ///
    /// Returns a `201 Created` plain-text response.
    ///
    pub def created(b: String): Response =
        text(b) |> withStatus(Status.created())

    ///
    /// Returns a `204 No Content` empty response.
    ///
    pub def noContent(): Response =
        makeBody(Status.noContent(), Headers.empty(), Body.empty())

    ///
    /// Returns a `304 Not Modified` empty response.
    ///
    pub def notModified(): Response =
        makeBody(Status.notModified(), Headers.empty(), Body.empty())

    ///
    /// Returns a `302 Found` redirect response to `location`.
    ///
    pub def redirect(location: String): Response =
        makeBody(Status.found(), Headers.singleton("Location", location), Body.empty())

    ///
    /// Returns a `303 See Other` redirect response (ideal for Post/Redirect/Get forms).
    ///
    pub def seeOther(location: String): Response =
        makeBody(Status.seeOther(), Headers.singleton("Location", location), Body.empty())

    ///
    /// Returns a `301 Moved Permanently` redirect response to `location`.
    ///
    pub def permanentRedirect(location: String): Response =
        makeBody(Status.movedPermanently(), Headers.singleton("Location", location), Body.empty())

    pub def status(res: Response): Status       = let Response.Response(r) = res; r#status
    pub def statusCode(res: Response): Int32    = Status.code(status(res))
    pub def headers(res: Response): Headers     = let Response.Response(r) = res; r#headers
    pub def location(res: Response): Option[String] = header("Location", res)
    pub def bodyValue(res: Response): Body      = let Response.Response(r) = res; r#body
    pub def body(res: Response): String         = Body.asText(bodyValue(res))
    pub def bodyBytes(res: Response): Vector[Int8] = Body.asBytes(bodyValue(res))
    pub def bodyLength(res: Response): Int32    = Body.byteLength(bodyValue(res))
    pub def isStream(res: Response): Bool       = Body.isStream(bodyValue(res))
    pub def collectBodyBytes(res: Response): Vector[Int8] \ IO = Body.collectBytes(bodyValue(res))
    pub def collectBody(res: Response): String \ IO = Body.collectText(bodyValue(res))

    pub def header(name: String, res: Response): Option[String] =
        Headers.get(name, headers(res))

    ///
    /// Parses the response text body as RFC 8259 JSON.
    ///
    pub def json(res: Response): Result[JsonError, Json] =
        Json.parse(body(res))

    ///
    /// Alias for `Response.json` (mirrors `ClientResponse.parseJson`).
    ///
    pub def parseJson(res: Response): Result[JsonError, Json] =
        json(res)

    ///
    /// Parses and decodes the response body into a typed value `a` using `Util.Json.FromJson`.
    ///
    pub def decodeJson(res: Response): Result[JsonError, a] with FromJson[a] =
        Json.decode(body(res))

    pub def withStatus(st: Status, res: Response): Response =
        let Response.Response(r) = res;
        Response.Response({ status = st | r })

    pub def withHeader(name: String, value: String, res: Response): Response =
        let Response.Response(r) = res;
        Response.Response({ headers = Headers.set(name, value, r#headers) | r })

    pub def addHeader(name: String, value: String, res: Response): Response =
        let Response.Response(r) = res;
        Response.Response({ headers = Headers.add(name, value, r#headers) | r })

    ///
    /// Appends `headerToken` to the `Vary` response header if not already present (case-insensitive)
    /// across ALL existing `Vary` header lines and not already `*`.
    ///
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

    pub def withContentType(ct: String, res: Response): Response =
        withHeader("Content-Type", ct, res)

    pub def withCookie(c: Cookie, res: Response): Response =
        addHeader("Set-Cookie", Cookie.toHeaderValue(c), res)

    pub def withBody(b: String, res: Response): Response =
        let Response.Response(r) = res;
        Response.Response({ body = Body.text(b) | r })

    pub def withBytes(bs: Vector[Int8], res: Response): Response =
        let Response.Response(r) = res;
        Response.Response({ body = Body.bytes(bs) | r })

    pub def withBodyValue(b: Body, res: Response): Response =
        let Response.Response(r) = res;
        Response.Response({ body = b | r })

}
