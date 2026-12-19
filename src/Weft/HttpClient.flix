pub mod Weft.HttpClient {
    use Weft.Body
    use Weft.Headers
    use Weft.HttpClient
    use Weft.HttpClient.ClientRequest
    use Weft.HttpClient.ClientResponse
    use Weft.HttpClient.JdkHttpClient
    use Weft.HttpError
    use Weft.Json
    use Weft.Method
    use Weft.Status
    use Weft.Url

    import java.util.Base64
    import java.util.Objects
    import java.lang.Exception
    import java.net.URI
    import java.net.http.{HttpClient => JHttpClient}
    import java.net.http.{HttpClient$Redirect => JRedirect}
    import java.net.http.{HttpHeaders => JHttpHeaders}
    import java.net.http.{HttpRequest => JHttpRequest}
    import java.net.http.{HttpRequest$BodyPublishers => JBodyPublishers}
    import java.net.http.{HttpResponse$BodyHandlers => JBodyHandlers}
    import java.time.Duration
    import java.util.{List => JList}
    import java.util.{Map => JMap}

    ///
    /// Algebraic effect for outbound HTTP requests (payment gateways, email APIs,
    /// shipping calculators, OAuth providers, object storage).
    ///
    /// Production code handles this with `HttpClient.runWithJdk` (`IO`);
    /// tests handle it 100% purely with `HttpClient.runMock` or `HttpClient.runRecording`.
    ///
    pub eff HttpClient {
        def send(req: ClientRequest): Result[String, ClientResponse]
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
            |> withBody(Json.encode(payload))

    pub def withTimeoutMs(ms: Int64, req: ClientRequest): ClientRequest =
        let ClientRequest.ClientRequest(r) = req;
        ClientRequest.ClientRequest({ timeoutMs = ms | r })

    // --- Pure ClientResponse Constructors & Accessors ---

    pub def makeResponse(st: Int32, h: Headers, b: Body): ClientResponse =
        ClientResponse.ClientResponse({ status = st, headers = h, body = b })

    pub def okResponse(text: String): ClientResponse =
        makeResponse(200, Headers.singleton("Content-Type", "text/plain; charset=utf-8"), Body.text(text))

    pub def jsonResponse(st: Int32, payload: Json): ClientResponse =
        makeResponse(st, Headers.singleton("Content-Type", "application/json; charset=utf-8"), Body.text(Json.encode(payload)))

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

    pub def resParseJson(res: ClientResponse): Result[String, Json] =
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
        match HttpClient.send(req) {
            case Ok(res)  => res
            case Err(msg) => HttpError.raise(Status.badGateway(), "Upstream HTTP error: ${msg}")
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
            def send(req, k) = k(responder(req))
        }

    ///
    /// 100% pure mock handler that ALSO records every outbound `ClientRequest` in order,
    /// returning `(result, sentRequests)`.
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
            };
            (result, List.reverse(Ref.get(logRef)))
        }

    // --- Production JDK 21 HttpClient Handler ---

    ///
    /// Reusable, thread-safe handle wrapping a pooled JDK 21 `java.net.http.HttpClient`.
    /// Create once at application startup with `HttpClient.makeJdk()`, pass into
    /// `HttpClient.runWithJdkClient(client, ...)` inside your `App[IO]` wiring, and close on
    /// shutdown with `HttpClient.closeJdk(client)` to reuse TCP/TLS connections and avoid
    /// leaking selector threads.
    ///
    pub enum JdkHttpClient {
        case JdkHttpClient(JHttpClient)
    }

    ///
    /// Creates a reusable pooled JDK 21 `JdkHttpClient` with a 10-second connect timeout.
    ///
    pub def makeJdk(): JdkHttpClient \ IO =
        makeJdkWithTimeout(10i64)

    ///
    /// Creates a reusable pooled JDK 21 `JdkHttpClient` with a custom connect timeout in seconds.
    ///
    pub def makeJdkWithTimeout(connectTimeoutSec: Int64): JdkHttpClient \ IO = {
        let safeSecs = Int64.max(1i64, connectTimeoutSec);
        let b0 = JHttpClient.newBuilder();
        let b1 = b0.followRedirects(JRedirect.NORMAL);
        let b2 = b1.connectTimeout(Duration.ofSeconds(safeSecs));
        JdkHttpClient.JdkHttpClient(b2.build())
    }

    ///
    /// Closes a `JdkHttpClient`, releasing its underlying connection pool and selector threads.
    ///
    pub def closeJdk(client: JdkHttpClient): Unit \ IO = {
        let JdkHttpClient.JdkHttpClient(jClient) = client;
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
    pub def runWithJdkClient(client: JdkHttpClient, f: Unit -> a \ ef): a \ (ef - HttpClient) + IO = {
        let JdkHttpClient.JdkHttpClient(jClient) = client;
        run {
            f()
        } with handler HttpClient {
            def send(req, k) = k(executeJdk(jClient, req))
        }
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
            case ex: Exception =>
                closeJdk(client);
                throw ex
        }
    }

    def executeJdk(client: JHttpClient, req: ClientRequest): Result[String, ClientResponse] \ IO =
        try {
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
                let jReq = b1.method(methodStr, publisher).build();
                let bodyHandler = JBodyHandlers.ofByteArray();
                let jResp = client.send(jReq, bodyHandler);
                let status = jResp.statusCode();
                let respHeaders = readJdkHeaders(jResp.headers());
                let respArr: Array[Int8, Global] = jResp.body();
                let respBody = Body.bytes(unsafe Read[Global] as IO { Array.toVector(respArr) });
                Ok(makeResponse(status, respHeaders, respBody))
            }
        } catch {
            case ex: Exception =>
                let rawMsg = ex.getMessage();
                let msg = if (Objects.isNull(rawMsg)) "HTTP client request failed" else rawMsg;
                Err(msg)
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

}
