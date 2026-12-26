pub mod Weft.HttpClient {
    use Time.Clock
    use Util.Json
    use Util.Json.JsonError
    use Weft.Body
    use Weft.Headers
    use Weft.HttpClient
    use Weft.HttpClient.ClientRequest
    use Weft.HttpClient.ClientResponse
    use Weft.HttpClient.JdkConfig
    use Weft.HttpClient.JdkHttpClient
    use Weft.HttpClient.PendingResponse
    use Weft.HttpError
    use Weft.Method
    use Weft.Random
    use Weft.Status
    use Weft.Tracing
    use Weft.Url

    import java.io.ByteArrayOutputStream
    import java.io.InputStream
    import java.util.Base64
    import java.util.Objects
    import java.lang.Exception
    import java.lang.InterruptedException
    import java.lang.{Object => JObject}
    import java.lang.Thread
    import java.lang.Throwable
    import java.net.URI
    import java.net.http.{HttpClient => JHttpClient}
    import java.net.http.{HttpClient$Redirect => JRedirect}
    import java.net.http.{HttpHeaders => JHttpHeaders}
    import java.net.http.{HttpRequest => JHttpRequest}
    import java.net.http.{HttpRequest$BodyPublishers => JBodyPublishers}
    import java.net.http.{HttpResponse => JHttpResponse}
    import java.net.http.{HttpResponse$BodyHandlers => JBodyHandlers}
    import java.time.Duration
    import java.util.concurrent.CancellationException
    import java.util.concurrent.CompletableFuture
    import java.util.concurrent.ConcurrentHashMap
    import java.util.concurrent.ExecutionException
    import java.util.concurrent.atomic.AtomicBoolean
    import java.util.{List => JList}
    import java.util.{Map => JMap}

    ///
    /// Algebraic effect for outbound HTTP requests (payment gateways, email APIs,
    /// shipping calculators, OAuth providers, object storage).
    ///
    /// Supports both synchronous requests (`send`, `get`, `postJson`) and non-blocking
    /// intra-request fan-out (`sendAsync`, `getAsync`, `await`, `sendAll`, `getAll`) while
    /// keeping route handlers 100% `IO`-free and purely testable.
    ///
    /// Production code handles this with `HttpClient.runWithJdkClient` / `runWithJdk` (`IO`);
    /// tests handle it 100% purely with `HttpClient.runMock` or `HttpClient.runRecording`.
    ///
    pub eff HttpClient {
        def send(req: ClientRequest): Result[String, ClientResponse]
        def sendAsync(req: ClientRequest): PendingResponse
        def await(pending: PendingResponse): Result[String, ClientResponse]
    }

    ///
    /// Handle representing an in-flight (or already-resolved, in pure tests) outbound HTTP
    /// request started via `HttpClient.sendAsync` / `getAsync`.
    ///
    /// Resolve it with `HttpClient.await`, `awaitOrBadGateway`, or `awaitAll`. Any un-awaited
    /// `InFlight` requests are automatically cancelled when `HttpClient.runWithJdkClient` exits
    /// (on normal return, `HttpError` handled inside the runner, or `Throwable`).
    ///
    pub enum PendingResponse {
        case Ready(Result[String, ClientResponse])
        case InFlight(CompletableFuture[JHttpResponse[InputStream]], AtomicBoolean, Int64)
    }

    // --- ClientRequest & ClientResponse Types ---

    ///
    /// Represents an immutable outbound HTTP request for `Weft.HttpClient`.
    ///
    pub enum ClientRequest {
        case ClientRequest({
            method    = Method,
            url       = String,
            headers   = Headers,
            body      = Body,
            timeoutMs = Int64
        })
    }

    instance Eq[ClientRequest] {
        pub def eq(a: ClientRequest, b: ClientRequest): Bool =
            let ClientRequest.ClientRequest(x) = a;
            let ClientRequest.ClientRequest(y) = b;
            x#method == y#method and
            x#url == y#url and
            x#headers == y#headers and
            x#body == y#body and
            x#timeoutMs == y#timeoutMs
    }

    instance ToString[ClientRequest] {
        pub def toString(req: ClientRequest): String =
            "${reqMethod(req)} ${reqUrl(req)}"
    }

    ///
    /// Represents an immutable HTTP response received from `Weft.HttpClient`.
    ///
    pub enum ClientResponse {
        case ClientResponse({
            status  = Int32,
            headers = Headers,
            body    = Body
        })
    }

    instance Eq[ClientResponse] {
        pub def eq(a: ClientResponse, b: ClientResponse): Bool =
            let ClientResponse.ClientResponse(x) = a;
            let ClientResponse.ClientResponse(y) = b;
            x#status == y#status and
            x#headers == y#headers and
            x#body == y#body
    }

    instance ToString[ClientResponse] {
        pub def toString(res: ClientResponse): String =
            "ClientResponse(status=${resStatus(res)}, bytes=${Body.byteLength(resBodyValue(res))})"
    }

    // --- Pure ClientRequest Constructors, Builders & Accessors ---

    ///
    /// Creates a `ClientRequest` with a default 15-second timeout.
    ///
    pub def makeReq(m: Method, targetUrl: String): ClientRequest =
        ClientRequest.ClientRequest({
            method    = m,
            url       = targetUrl,
            headers   = Headers.empty(),
            body      = Body.empty(),
            timeoutMs = 15000i64
        })

    pub def getReq(targetUrl: String): ClientRequest    = makeReq(Method.Get, targetUrl)
    pub def postReq(targetUrl: String): ClientRequest   = makeReq(Method.Post, targetUrl)
    pub def putReq(targetUrl: String): ClientRequest    = makeReq(Method.Put, targetUrl)
    pub def patchReq(targetUrl: String): ClientRequest  = makeReq(Method.Patch, targetUrl)
    pub def deleteReq(targetUrl: String): ClientRequest = makeReq(Method.Delete, targetUrl)

    pub def postJsonReq(targetUrl: String, payload: Json): ClientRequest =
        postReq(targetUrl) |> withJson(payload)

    pub def postFormReq(targetUrl: String, fields: List[(String, String)]): ClientRequest =
        postReq(targetUrl)
            |> withHeader("Content-Type", "application/x-www-form-urlencoded")
            |> withBody(Url.encodeQuery(fields))

    pub def reqMethod(req: ClientRequest): Method          = let ClientRequest.ClientRequest(r) = req; r#method
    pub def reqUrl(req: ClientRequest): String             = let ClientRequest.ClientRequest(r) = req; r#url
    pub def reqHeaders(req: ClientRequest): Headers        = let ClientRequest.ClientRequest(r) = req; r#headers
    pub def reqBodyValue(req: ClientRequest): Body         = let ClientRequest.ClientRequest(r) = req; r#body
    pub def reqBody(req: ClientRequest): String            = Body.asText(reqBodyValue(req))
    pub def reqBodyBytes(req: ClientRequest): Vector[Int8] = Body.asBytes(reqBodyValue(req))
    pub def reqTimeoutMs(req: ClientRequest): Int64        = let ClientRequest.ClientRequest(r) = req; r#timeoutMs

    pub def reqHeader(name: String, req: ClientRequest): Option[String] =
        Headers.get(name, reqHeaders(req))

    pub def withHeader(name: String, value: String, req: ClientRequest): ClientRequest =
        let ClientRequest.ClientRequest(r) = req;
        ClientRequest.ClientRequest({ headers = Headers.set(name, value, r#headers) | r })

    pub def addHeader(name: String, value: String, req: ClientRequest): ClientRequest =
        let ClientRequest.ClientRequest(r) = req;
        ClientRequest.ClientRequest({ headers = Headers.add(name, value, r#headers) | r })

    pub def withHeaders(h: Headers, req: ClientRequest): ClientRequest =
        let ClientRequest.ClientRequest(r) = req;
        ClientRequest.ClientRequest({ headers = h | r })

    pub def withBearer(token: String, req: ClientRequest): ClientRequest =
        withHeader("Authorization", "Bearer ${token}", req)

    pub def withBasicAuth(username: String, password: String, req: ClientRequest): ClientRequest = {
        let raw = Body.utf8Bytes("${username}:${password}");
        let encoded: String = region rc {
            let arr = Vector.toArray(rc, raw);
            unsafe IO {
                let enc = Base64.getEncoder();
                let s: String = enc.encodeToString(arr);
                s
            }
        };
        withHeader("Authorization", "Basic ${encoded}", req)
    }

    pub def withBody(b: String, req: ClientRequest): ClientRequest =
        let ClientRequest.ClientRequest(r) = req;
        ClientRequest.ClientRequest({ body = Body.text(b) | r })

    pub def withBytes(bs: Vector[Int8], req: ClientRequest): ClientRequest =
        let ClientRequest.ClientRequest(r) = req;
        ClientRequest.ClientRequest({ body = Body.bytes(bs) | r })

    pub def withJson(payload: Json, req: ClientRequest): ClientRequest =
        req
            |> withHeader("Content-Type", "application/json")
            |> withBody(Json.toCompactString(payload))

    pub def withTimeoutMs(ms: Int64, req: ClientRequest): ClientRequest =
        let ClientRequest.ClientRequest(r) = req;
        ClientRequest.ClientRequest({ timeoutMs = ms | r })

    // --- Pure ClientResponse Constructors & Accessors ---

    pub def makeResponse(st: Int32, h: Headers, b: Body): ClientResponse =
        ClientResponse.ClientResponse({ status = st, headers = h, body = b })

    pub def okResponse(text: String): ClientResponse =
        makeResponse(200, Headers.singleton("Content-Type", "text/plain; charset=utf-8"), Body.text(text))

    pub def jsonResponse(st: Int32, payload: Json): ClientResponse =
        makeResponse(st, Headers.singleton("Content-Type", "application/json; charset=utf-8"), Body.text(Json.toCompactString(payload)))

    pub def bytesResponse(st: Int32, contentType: String, data: Vector[Int8]): ClientResponse =
        makeResponse(st, Headers.singleton("Content-Type", contentType), Body.bytes(data))

    pub def resStatus(res: ClientResponse): Int32          = let ClientResponse.ClientResponse(r) = res; r#status
    pub def resIsSuccess(res: ClientResponse): Bool        = resStatus(res) >= 200 and resStatus(res) < 300
    pub def resHeaders(res: ClientResponse): Headers       = let ClientResponse.ClientResponse(r) = res; r#headers
    pub def resBodyValue(res: ClientResponse): Body        = let ClientResponse.ClientResponse(r) = res; r#body
    pub def resBody(res: ClientResponse): String           = Body.asText(resBodyValue(res))
    pub def resBodyBytes(res: ClientResponse): Vector[Int8] = Body.asBytes(resBodyValue(res))

    pub def resHeader(name: String, res: ClientResponse): Option[String] =
        Headers.get(name, resHeaders(res))

    pub def resParseJson(res: ClientResponse): Result[JsonError, Json] =
        Json.parse(resBody(res))

    // --- Ergonomic Effectful Helpers ---

    pub def get(url: String): Result[String, ClientResponse] \ HttpClient =
        HttpClient.send(getReq(url))

    pub def postJson(url: String, payload: Json): Result[String, ClientResponse] \ HttpClient =
        HttpClient.send(postJsonReq(url, payload))

    pub def postForm(url: String, fields: List[(String, String)]): Result[String, ClientResponse] \ HttpClient =
        HttpClient.send(postFormReq(url, fields))

    ///
    /// Sends `req` and translates any transport failure into `502 Bad Gateway` via `HttpError`.
    ///
    pub def sendOrBadGateway(req: ClientRequest): ClientResponse \ {HttpClient, HttpError} =
        unwrapOrBadGateway(HttpClient.send(req))

    // --- Concurrent Fan-Out Helpers (IO-Free & Purely Testable!) ---

    ///
    /// Starts an asynchronous `GET` request immediately, returning a `PendingResponse`
    /// that can be awaited later while other HTTP calls or DB queries run in parallel.
    ///
    pub def getAsync(url: String): PendingResponse \ HttpClient =
        HttpClient.sendAsync(getReq(url))

    ///
    /// Starts an asynchronous JSON `POST` request immediately.
    ///
    pub def postJsonAsync(url: String, payload: Json): PendingResponse \ HttpClient =
        HttpClient.sendAsync(postJsonReq(url, payload))

    ///
    /// Starts an asynchronous form-encoded `POST` request immediately.
    ///
    pub def postFormAsync(url: String, fields: List[(String, String)]): PendingResponse \ HttpClient =
        HttpClient.sendAsync(postFormReq(url, fields))

    ///
    /// Awaits `pending` and translates any transport failure into `502 Bad Gateway` via `HttpError`.
    ///
    pub def awaitOrBadGateway(pending: PendingResponse): ClientResponse \ {HttpClient, HttpError} =
        unwrapOrBadGateway(HttpClient.await(pending))

    ///
    /// Awaits two `PendingResponse` handles in order.
    ///
    pub def await2(
        p1: PendingResponse,
        p2: PendingResponse
    ): (Result[String, ClientResponse], Result[String, ClientResponse]) \ HttpClient =
        (HttpClient.await(p1), HttpClient.await(p2))

    ///
    /// Awaits three `PendingResponse` handles in order.
    ///
    pub def await3(
        p1: PendingResponse,
        p2: PendingResponse,
        p3: PendingResponse
    ): (Result[String, ClientResponse], Result[String, ClientResponse], Result[String, ClientResponse]) \ HttpClient =
        (HttpClient.await(p1), HttpClient.await(p2), HttpClient.await(p3))

    ///
    /// Awaits a list of `PendingResponse` handles, preserving original order.
    ///
    pub def awaitAll(pendings: List[PendingResponse]): List[Result[String, ClientResponse]] \ HttpClient =
        List.map(HttpClient.await, pendings)

    ///
    /// Awaits a list of `PendingResponse` handles, raising `502 Bad Gateway` on the first
    /// transport failure (un-awaited handles are cancelled when `runWithJdkClient` exits).
    ///
    pub def awaitAllOrBadGateway(pendings: List[PendingResponse]): List[ClientResponse] \ {HttpClient, HttpError} =
        List.map(awaitOrBadGateway, pendings)

    ///
    /// Fans out all `reqs` concurrently (via `sendAsync`), then awaits every response
    /// in original order. Runs concurrently via JDK NIO under `runWithJdkClient` and
    /// deterministically with zero IO under `runMock` / `runRecording`.
    ///
    pub def sendAll(reqs: List[ClientRequest]): List[Result[String, ClientResponse]] \ HttpClient = {
        let pendings = List.map(HttpClient.sendAsync, reqs);
        awaitAll(pendings)
    }

    ///
    /// Fans out `GET` requests to all `urls` concurrently and awaits all responses in order.
    ///
    pub def getAll(urls: List[String]): List[Result[String, ClientResponse]] \ HttpClient =
        sendAll(List.map(getReq, urls))

    ///
    /// Fans out all `reqs` concurrently and raises `502 Bad Gateway` if any transport fails.
    ///
    pub def sendAllOrBadGateway(reqs: List[ClientRequest]): List[ClientResponse] \ {HttpClient, HttpError} = {
        let pendings = List.map(HttpClient.sendAsync, reqs);
        awaitAllOrBadGateway(pendings)
    }

    ///
    /// Returns `true` if `pending` has already completed (succeeded, failed, or was cancelled).
    ///
    pub def isPendingDone(pending: PendingResponse): Bool \ IO = match pending {
        case PendingResponse.Ready(_)           => true
        case PendingResponse.InFlight(cf, _, _) => cf.isDone()
    }

    ///
    /// Returns `true` if an `InFlight` `PendingResponse` was cancelled.
    ///
    pub def isPendingCancelled(pending: PendingResponse): Bool \ IO = match pending {
        case PendingResponse.Ready(_)               => false
        case PendingResponse.InFlight(cf, cFlag, _) => cFlag.get() or cf.isCancelled()
    }

    def unwrapOrBadGateway(res: Result[String, ClientResponse]): ClientResponse \ HttpError =
        match res {
            case Ok(resp) => resp
            case Err(msg) => HttpError.raise(Status.badGateway(), "Upstream HTTP error: ${msg}")
        }

    def unwrapReady(pending: PendingResponse): Result[String, ClientResponse] = match pending {
        case PendingResponse.Ready(res)        => res
        case PendingResponse.InFlight(_, _, _) => Err("Cannot await live InFlight PendingResponse in pure mock handler")
    }

    // --- Pure Test Handlers ---

    ///
    /// 100% pure mock handler for `HttpClient` (zero sockets, zero `IO`).
    ///
    pub def runMock(
        responder: ClientRequest -> Result[String, ClientResponse] \ ef2,
        f: Unit -> a \ ef1
    ): a \ (ef1 - HttpClient) + ef2 =
        run {
            f()
        } with handler HttpClient {
            def send(req, k)      = k(responder(req))
            def sendAsync(req, k) = k(PendingResponse.Ready(responder(req)))
            def await(pending, k) = k(unwrapReady(pending))
        }

    ///
    /// 100% pure mock handler that ALSO records every outbound `ClientRequest` in order
    /// (including `sendAsync` / `sendAll` calls), returning `(result, sentRequests)`.
    ///
    pub def runRecording(
        responder: ClientRequest -> Result[String, ClientResponse] \ ef2,
        f: Unit -> a \ ef1
    ): (a, List[ClientRequest]) \ (ef1 - HttpClient) + ef2 =
        region rc {
            let logRef = Ref.fresh(rc, Nil);
            let result = run {
                f()
            } with handler HttpClient {
                def send(req, k) = {
                    Ref.transform(xs -> req :: xs, logRef);
                    k(responder(req))
                }
                def sendAsync(req, k) = {
                    Ref.transform(xs -> req :: xs, logRef);
                    k(PendingResponse.Ready(responder(req)))
                }
                def await(pending, k) =
                    k(unwrapReady(pending))
            };
            (result, List.reverse(Ref.get(logRef)))
        }

    // --- Production JDK 21 HttpClient Handler ---

    ///
    /// Configuration for `JdkHttpClient`:
    /// - `connectTimeoutSec`: TCP/TLS connect timeout (default `10s`)
    /// - `followRedirects`: whether to follow 3xx redirects automatically (default `false`
    ///   to prevent SSRF & credential leakage on redirects; opt in explicitly when needed)
    /// - `maxResponseBytes`: maximum response body bytes buffered in memory (default `16 MiB`)
    ///
    pub enum JdkConfig {
        case JdkConfig({
            connectTimeoutSec = Int64,
            followRedirects   = Bool,
            maxResponseBytes  = Int64
        })
    }

    pub def defaultJdkConfig(): JdkConfig =
        JdkConfig.JdkConfig({
            connectTimeoutSec = 10i64,
            followRedirects   = false,
            maxResponseBytes  = 16777216i64
        })

    pub def withConnectTimeoutSec(secs: Int64, cfg: JdkConfig): JdkConfig = {
        let JdkConfig.JdkConfig(r) = cfg;
        JdkConfig.JdkConfig({ connectTimeoutSec = Int64.max(1i64, secs) | r })
    }

    pub def withFollowRedirects(enabled: Bool, cfg: JdkConfig): JdkConfig = {
        let JdkConfig.JdkConfig(r) = cfg;
        JdkConfig.JdkConfig({ followRedirects = enabled | r })
    }

    pub def withMaxResponseBytes(maxBytes: Int64, cfg: JdkConfig): JdkConfig = {
        let JdkConfig.JdkConfig(r) = cfg;
        JdkConfig.JdkConfig({ maxResponseBytes = Int64.max(1i64, maxBytes) | r })
    }

    ///
    /// Reusable, thread-safe handle wrapping a pooled JDK 21 `java.net.http.HttpClient`
    /// along with its bounded response size cap.
    ///
    pub enum JdkHttpClient {
        case JdkHttpClient(JHttpClient, Int64)
    }

    ///
    /// Creates a reusable pooled JDK 21 `JdkHttpClient` using `defaultJdkConfig()`
    /// (10s connect timeout, no automatic redirects, 16 MiB max response body).
    ///
    pub def makeJdk(): JdkHttpClient \ IO =
        makeJdkWithConfig(defaultJdkConfig())

    ///
    /// Creates a reusable pooled JDK 21 `JdkHttpClient` with a custom connect timeout in seconds.
    ///
    pub def makeJdkWithTimeout(connectTimeoutSec: Int64): JdkHttpClient \ IO =
        makeJdkWithConfig(defaultJdkConfig() |> withConnectTimeoutSec(connectTimeoutSec))

    ///
    /// Creates a reusable pooled JDK 21 `JdkHttpClient` from an explicit `JdkConfig`.
    ///
    pub def makeJdkWithConfig(cfg: JdkConfig): JdkHttpClient \ IO = {
        let JdkConfig.JdkConfig(c) = cfg;
        let safeSecs = Int64.max(1i64, c#connectTimeoutSec);
        let b0 = JHttpClient.newBuilder();
        let redir = if (c#followRedirects) JRedirect.NORMAL else JRedirect.NEVER;
        let b1 = b0.followRedirects(redir);
        let b2 = b1.connectTimeout(Duration.ofSeconds(safeSecs));
        JdkHttpClient.JdkHttpClient(b2.build(), Int64.max(1i64, c#maxResponseBytes))
    }

    ///
    /// Closes a `JdkHttpClient`, releasing its underlying connection pool and selector threads.
    ///
    pub def closeJdk(client: JdkHttpClient): Unit \ IO = {
        let JdkHttpClient.JdkHttpClient(jClient, _) = client;
        try {
            jClient.close()
        } catch {
            case _: Exception => ()
        }
    }

    ///
    /// Handles `HttpClient` against a shared, long-lived `JdkHttpClient` (recommended for
    /// production servers to reuse pooled HTTP/1.1 & HTTP/2 connections across requests).
    ///
    /// Thread-safely tracks in-flight `sendAsync` futures, removes them as soon as they are
    /// awaited (avoiding memory retention on long-lived scopes), and cancels any remaining
    /// un-awaited futures when this scope exits.
    ///
    pub def runWithJdkClient(client: JdkHttpClient, f: Unit -> a \ ef): a \ (ef - HttpClient) + IO = {
        let JdkHttpClient.JdkHttpClient(jClient, maxRespBytes) = client;
        let tracked: ConcurrentHashMap[JObject, AtomicBoolean] = new ConcurrentHashMap();
        def cancelUnawaited(): Unit \ IO = {
            let iter = tracked.entrySet().iterator();
            def loop(): Unit \ IO =
                if (iter.hasNext()) {
                    let e = iter.next();
                    let cfObj = e.getKey();
                    let cFlag = e.getValue();
                    let cf: CompletableFuture[JHttpResponse[InputStream]] =
                        unchecked_cast(cfObj as CompletableFuture[JHttpResponse[InputStream]]);
                    try {
                        if (not cf.isDone()) {
                            cFlag.set(true);
                            let _ = cf.cancel(true);
                            ()
                        } else if (not cf.isCancelled() and not cf.isCompletedExceptionally()) {
                            let resp = cf.getNow(unchecked_cast(null as JHttpResponse[InputStream]));
                            if (not Objects.isNull(resp)) {
                                let bodyStream = resp.body();
                                if (not Objects.isNull(bodyStream)) bodyStream.close() else ()
                            } else ()
                        } else ()
                    } catch {
                        case _: Exception => ()
                    };
                    loop()
                } else ();
            loop();
            tracked.clear()
        };
        let res = try {
            run {
                f()
            } with handler HttpClient {
                def send(req, k) = k(executeJdk(jClient, maxRespBytes, req))
                def sendAsync(req, k) = {
                    let pending = startJdkAsync(jClient, maxRespBytes, req);
                    match pending {
                        case PendingResponse.InFlight(cf, cFlag, _) =>
                            let _ = tracked.put(unchecked_cast(cf as JObject), cFlag);
                            ()
                        case PendingResponse.Ready(_) => ()
                    };
                    k(pending)
                }
                def await(pending, k) = {
                    match pending {
                        case PendingResponse.InFlight(cf, _, _) =>
                            let _ = tracked.remove(unchecked_cast(cf as JObject));
                            ()
                        case PendingResponse.Ready(_) => ()
                    };
                    k(awaitJdk(pending))
                }
            }
        } catch {
            case ex: Throwable =>
                cancelUnawaited();
                rethrow(ex)
        };
        cancelUnawaited();
        res
    }

    ///
    /// Convenience handler creating a scoped JDK 21 `HttpClient` and closing it automatically
    /// when `f` completes so one-off scripts/tests never leak selector threads.
    /// For high-throughput HTTP servers, prefer creating one client at startup with
    /// `HttpClient.makeJdk()` and wiring `HttpClient.runWithJdkClient(client)`.
    ///
    pub def runWithJdk(f: Unit -> a \ ef): a \ (ef - HttpClient) + IO = {
        let client = makeJdk();
        try {
            let res = runWithJdkClient(client, f);
            closeJdk(client);
            res
        } catch {
            case ex: Throwable =>
                closeJdk(client);
                rethrow(ex)
        }
    }

    def rethrow(ex: Throwable): a =
        unsafe IO { throw ex }

    def exceptionMsg(fallback: String, ex: Throwable): String = {
        let rawMsg = ex.getMessage();
        if (Objects.isNull(rawMsg)) fallback else rawMsg
    }

    def buildJdkRequest(req: ClientRequest): JHttpRequest \ IO = {
        let uri = URI.create(reqUrl(req));
        let b0 = JHttpRequest.newBuilder(uri);
        let timeoutMs = reqTimeoutMs(req);
        let b1 = if (timeoutMs > 0i64) b0.timeout(Duration.ofMillis(timeoutMs)) else b0;
        List.forEach(match (k, v) -> {
            let _ = b1.header(k, v);
            ()
        }, Headers.toList(reqHeaders(req)));
        region rc {
            let bodyBytes = reqBodyBytes(req);
            let publisher = if (Vector.isEmpty(bodyBytes))
                JBodyPublishers.noBody()
            else
                JBodyPublishers.ofByteArray(Vector.toArray(rc, bodyBytes));
            let methodStr = "${reqMethod(req)}";
            b1.method(methodStr, publisher).build()
        }
    }

    def readBoundedStream(inStream: InputStream, maxBytes: Int64): Result[String, Vector[Int8]] \ IO = {
        if (Objects.isNull(inStream))
            Ok(Vector.empty())
        else {
            let res = region rc {
                let buf: Array[Int8, rc] = Array.repeat(rc, 8192, 0i8);
                let out = new ByteArrayOutputStream();
                def loop(total: Int64): Result[String, Vector[Int8]] \ {Read[rc], Write[rc], IO} = {
                    let n = inStream.read(buf, 0, 8192);
                    if (n < 0)
                        Ok(unsafe Read[Global] as IO { Array.toVector(out.toByteArray()) })
                    else {
                        let nextTotal = total + Int32.toInt64(n);
                        if (nextTotal > maxBytes)
                            Err("HTTP response body exceeded limit of ${maxBytes} bytes")
                        else {
                            out.write(buf, 0, n);
                            loop(nextTotal)
                        }
                    }
                };
                try {
                    loop(0i64)
                } catch {
                    case ex: Exception => Err(exceptionMsg("Failed reading HTTP response body", checked_cast(ex)))
                }
            };
            try { inStream.close() } catch { case _: Throwable => () };
            res
        }
    }

    def fromJdkResponse(maxBytes: Int64, jResp: JHttpResponse[InputStream]): Result[String, ClientResponse] \ IO = {
        let status = jResp.statusCode();
        let respHeaders = readJdkHeaders(jResp.headers());
        let inStream = jResp.body();
        match Headers.get("Content-Length", respHeaders) |> Option.flatMap(Int64.fromString) {
            case Some(cl) if cl > maxBytes =>
                if (not Objects.isNull(inStream)) {
                    try { inStream.close() } catch { case _: Throwable => () }
                } else ();
                Err("HTTP response Content-Length (${cl}) exceeds limit of ${maxBytes} bytes")
            case _ =>
                Result.map(bs -> makeResponse(status, respHeaders, Body.bytes(bs)), readBoundedStream(inStream, maxBytes))
        }
    }

    def executeJdk(client: JHttpClient, maxBytes: Int64, req: ClientRequest): Result[String, ClientResponse] \ IO =
        try {
            let jReq = buildJdkRequest(req);
            let jResp = client.send(jReq, JBodyHandlers.ofInputStream());
            fromJdkResponse(maxBytes, jResp)
        } catch {
            case ex: Exception =>
                Err(exceptionMsg("HTTP client request failed", checked_cast(ex)))
        }

    def startJdkAsync(client: JHttpClient, maxBytes: Int64, req: ClientRequest): PendingResponse \ IO =
        try {
            let jReq = buildJdkRequest(req);
            let cf = client.sendAsync(jReq, JBodyHandlers.ofInputStream());
            PendingResponse.InFlight(cf, new AtomicBoolean(false), maxBytes)
        } catch {
            case ex: Exception =>
                PendingResponse.Ready(Err(exceptionMsg("HTTP client request failed", checked_cast(ex))))
        }

    def awaitJdk(pending: PendingResponse): Result[String, ClientResponse] \ IO =
        match pending {
            case PendingResponse.Ready(res) => res
            case PendingResponse.InFlight(cf, cFlag, maxBytes) =>
                if (cFlag.get())
                    Err("HTTP client request was cancelled")
                else
                    try {
                        let jResp = cf.get();
                        fromJdkResponse(maxBytes, jResp)
                    } catch {
                        case ex: ExecutionException =>
                            if (cFlag.get())
                                Err("HTTP client request was cancelled")
                            else {
                                let cause = ex.getCause();
                                let msg = if (Objects.isNull(cause))
                                    exceptionMsg("HTTP client async request failed", checked_cast(ex))
                                else
                                    exceptionMsg("HTTP client async request failed", cause);
                                Err(msg)
                            }
                        case _: CancellationException =>
                            Err("HTTP client request was cancelled")
                        case _: InterruptedException =>
                            Thread.currentThread().interrupt();
                            Err("HTTP client request was interrupted")
                        case ex: Exception =>
                            Err(exceptionMsg("HTTP client async request failed", checked_cast(ex)))
                    }
        }

    def readJdkHeaders(jHeaders: JHttpHeaders): Headers \ IO = {
        let m: JMap[String, JList[String]] = jHeaders.map();
        let keyIter = m.keySet().iterator();
        def loopKeys(acc: Headers): Headers \ IO = {
            if (keyIter.hasNext()) {
                let key: String = keyIter.next();
                let vals: JList[String] = m.get(key);
                let nextAcc = if (Objects.isNull(vals))
                    acc
                else {
                    let valIter = vals.iterator();
                    def loopVals(hAcc: Headers): Headers \ IO = {
                        if (valIter.hasNext()) {
                            let v: String = valIter.next();
                            loopVals(Headers.add(key, v, hAcc))
                        } else {
                            hAcc
                        }
                    };
                    loopVals(acc)
                };
                loopKeys(nextAcc)
            } else {
                acc
            }
        };
        loopKeys(Headers.empty())
    }

    ///
    /// Wraps `f` in `Tracing.traceHttpClient`, automatically propagating W3C `traceparent`
    /// headers and emitting `"client"` spans for every outbound `Weft.HttpClient` call.
    ///
    pub def withTracing(f: Unit -> a \ ef): a \ ef + {HttpClient, Tracing, Clock, Random} =
        Tracing.traceHttpClient(f)

}
