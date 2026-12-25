pub mod Weft.Server {
    use Weft.App
    use Weft.Body
    use Weft.Headers
    use Weft.Internal.UndertowWs
    use Weft.Method
    use Weft.Request
    use Weft.RequestStream
    use Weft.Response
    use Weft.ServerConfig
    use Weft.ServerHandle
    use Weft.Status
    use Weft.StreamWriter
    use Weft.TlsConfig
    use Weft.Url
    use Weft.WebSocket

    import java.util.Objects
    import io.undertow.Handlers
    import io.undertow.Undertow
    import io.undertow.Undertow$ListenerInfo
    import io.undertow.UndertowOptions
    import io.undertow.server.HttpHandler
    import io.undertow.server.HttpServerExchange
    import io.undertow.server.handlers.GracefulShutdownHandler
    import io.undertow.util.HeaderMap
    import io.undertow.util.HeaderValues
    import io.undertow.util.HttpString
    import java.io.ByteArrayOutputStream
    import java.io.InputStream
    import java.io.OutputStream
    import java.lang.{Boolean => JBoolean}
    import java.lang.Exception
    import java.lang.Integer
    import java.lang.InterruptedException
    import java.lang.{Long => JLong}
    import java.lang.{Object => JObject}
    import java.lang.Runnable
    import java.lang.Runtime
    import java.lang.System
    import java.lang.Thread
    import java.lang.Throwable
    import java.net.InetSocketAddress
    import java.nio.ByteBuffer
    import java.nio.charset.StandardCharsets
    import java.util.concurrent.CountDownLatch
    import java.util.concurrent.ExecutorService
    import java.util.concurrent.Executors
    import java.util.concurrent.TimeUnit
    import java.util.concurrent.atomic.AtomicBoolean
    import java.util.logging.{Level => JulLevel}
    import java.util.logging.{Logger => JulLogger}
    import org.xnio.Options
    import org.xnio.channels.StreamSourceChannel

    def silenceRoutineServerLogs(): List[JulLogger] \ IO = {
        let _ = System.setProperty("jboss.log-version", "false");
        let names =
            "io.undertow" ::
            "io.undertow.Undertow" ::
            "org.xnio" ::
            "org.xnio.nio" ::
            "org.jboss.xnio" ::
            "org.jboss.threads" ::
            "org.jboss.threads.version" ::
            "org.jboss.logging" ::
            Nil;
        List.map(name -> {
            let logger = JulLogger.getLogger(name);
            logger.setLevel(JulLevel.WARNING);
            logger
        }, names)
    }

    ///
    /// Formats a Java `Throwable` into `"<ClassName>: <message>"` (or `"<ClassName>"`
    /// when `getMessage()` is `null` or empty).
    ///
    pub def formatThrowable(ex: Throwable): String \ IO =
        if (Objects.isNull(ex))
            "Unknown error"
        else {
            let simple = ex.getClass().getSimpleName();
            let cls = if (Objects.isNull(simple) or String.isEmpty(simple)) ex.getClass().getName() else simple;
            let raw = ex.getMessage();
            if (Objects.isNull(raw) or String.isEmpty(raw)) cls else "${cls}: ${raw}"
        }

    def logServerError(enabled: Bool, msg: String): Unit \ IO =
        if (enabled) JulLogger.getLogger("weft.server").severe(msg) else ()

    def logServerWarn(enabled: Bool, msg: String): Unit \ IO =
        if (enabled) JulLogger.getLogger("weft.server").warning(msg) else ()

    ///
    /// Starts the embedded Undertow HTTP/1.1 + HTTP/2 (or HTTPS when `ServerConfig.withTls`
    /// is set) multi-event-loop server backed by Java 21 virtual threads and returns
    /// immediately with a `ServerHandle`.
    ///
    /// Undertow's XNIO I/O event loops (defaulting to one per CPU core) handle socket
    /// accept/read/write across all cores, then dispatch each incoming exchange onto its
    /// own virtual thread so blocking Flix handlers and database calls never stall an
    /// event-loop thread.
    ///
    /// Notice that `app` has type `App[IO]` (`Request -> Response \ IO`), so the Flix
    /// compiler statically guarantees that EVERY custom algebraic effect (`Req`, `Res`,
    /// `HttpError`, `Auth`, `Logger`, `Clock`, domain stores, etc.) has been handled!
    ///
    pub def start(cfg: ServerConfig, app: App[IO]): Result[String, ServerHandle] \ IO =
        startInternal(cfg, Nil, WebSocket.empty(), (req, _streamOpt) -> app(req))

    ///
    /// Starts the embedded Undertow HTTP/HTTPS server with live WebSocket upgrade routes
    /// (`Weft.WebSocket`) mounted alongside your HTTP `App[IO]`.
    ///
    /// WebSocket callbacks (`onOpen`, `onMessage`, `onClose`) execute on Java 21 virtual
    /// threads so handlers can safely call `Weft.PubSub`, `Weft.Db`, or `HttpClient`.
    ///
    pub def startWithWebSockets(
        cfg: ServerConfig,
        wsRouter: WebSocket,
        app: App[IO]
    ): Result[String, ServerHandle] \ IO =
        startInternal(cfg, Nil, wsRouter, (req, _streamOpt) -> app(req))

    ///
    /// Starts the server with WebSocket routes and blocks until Ctrl+C / SIGTERM,
    /// coordinating graceful shutdown and running `onShutdown` hooks.
    ///
    pub def serveWithWebSockets(
        cfg: ServerConfig,
        wsRouter: WebSocket,
        onShutdown: List[Unit -> Unit \ IO],
        app: App[IO]
    ): Result[String, Unit] \ IO =
        match startWithWebSockets(cfg, wsRouter, app) {
            case Err(e)     => Err(e)
            case Ok(handle) => awaitShutdown(cfg, handle, onShutdown)
        }

    ///
    /// Starts the embedded Undertow server with streaming incoming request body support
    /// (`Weft.RequestStream`) for any path matching `streamPrefixes` (e.g. `"/uploads"` or `"*"`).
    ///
    /// - Requests matching `streamPrefixes` skip eager heap buffering and discharge
    ///   `RequestStream` lazily straight from Undertow's `InputStream` (enforcing
    ///   `ServerConfig.maxBodyBytes` while streaming).
    /// - Non-matching requests are buffered normally into `Request` and also expose their
    ///   bytes via `RequestStream.runFromBytes`.
    ///
    pub def startStreaming(
        cfg: ServerConfig,
        streamPrefixes: List[String],
        app: App[{RequestStream, IO}]
    ): Result[String, ServerHandle] \ IO = {
        let maxBytes64 = Int32.toInt64(ServerConfig.maxBodyBytes(cfg));
        startInternal(cfg, streamPrefixes, WebSocket.empty(), (req, streamOpt) ->
            match streamOpt {
                case Some(inStream) =>
                    RequestStream.runFromInputStream(inStream, maxBytes64, () -> app(req))
                case None =>
                    RequestStream.runFromBytes(Request.bodyBytes(req), () -> app(req))
            }
        )
    }

    ///
    /// Like `serveWithShutdown`, using `startStreaming` to support zero-heap-buffering
    /// streaming request uploads on `streamPrefixes`.
    ///
    pub def serveStreaming(
        cfg: ServerConfig,
        streamPrefixes: List[String],
        onShutdown: List[Unit -> Unit \ IO],
        app: App[{RequestStream, IO}]
    ): Result[String, Unit] \ IO =
        match startStreaming(cfg, streamPrefixes, app) {
            case Err(e)     => Err(e)
            case Ok(handle) => awaitShutdown(cfg, handle, onShutdown)
        }

    def startInternal(
        cfg: ServerConfig,
        streamPrefixes: List[String],
        wsRouter: WebSocket,
        dispatchApp: (Request, Option[InputStream]) -> Response \ IO
    ): Result[String, ServerHandle] \ IO = {
        let silencedLoggers = silenceRoutineServerLogs();
        let ServerConfig.ServerConfig(c) = cfg;
        let resolvedIoThreads =
            if (c#ioThreads > 0) c#ioThreads
            else Int32.max(1, Runtime.getRuntime().availableProcessors());
        let sslResult = match c#tls {
            case None         => Ok(None)
            case Some(tlsCfg) =>
                match TlsConfig.buildSslContext(tlsCfg) {
                    case Ok(ctx)  => Ok(Some(ctx))
                    case Err(err) => Err(err)
                }
        };
        match sslResult {
            case Err(tlsErr) => Err(tlsErr)
            case Ok(sslCtxOpt) =>
                let vExec = Executors.newVirtualThreadPerTaskExecutor();
                let coreHandler = makeHttpHandler(
                    c#maxBodyBytes,
                    c#readTimeoutMs,
                    c#handlerTimeoutMs,
                    c#exposeInternalErrors,
                    c#logServerErrors,
                    c#maxWsMessageBytes,
                    c#wsAllowedOrigins,
                    streamPrefixes,
                    wsRouter,
                    vExec,
                    dispatchApp
                );
                let graceful = new GracefulShutdownHandler(coreHandler);
                try {
                    let b0 = Undertow.builder();
                    let b1 = b0.setIoThreads(resolvedIoThreads);
                    let b2 = b1.setWorkerThreads(2);
                    let b3 = b2.setSslEngineDelegatedTaskExecutor(vExec);
                    let backlogObj: JObject = checked_cast(Integer.valueOf(Int32.max(1, c#backlog)));
                    let maxEntityObj: JObject = checked_cast(JLong.valueOf(-1i64));
                    let maxHeaderSizeObj: JObject = checked_cast(Integer.valueOf(Int32.max(1024, c#maxHeaderSize)));
                    let maxHeadersObj: JObject = checked_cast(Integer.valueOf(Int32.max(1, c#maxHeaders)));
                    let http2Obj: JObject = checked_cast(JBoolean.valueOf(true));
                    let b4 = b3.setSocketOption(Options.BACKLOG, backlogObj);
                    let b5 = b4.setServerOption(UndertowOptions.MAX_ENTITY_SIZE, maxEntityObj);
                    let b5h1 = b5.setServerOption(UndertowOptions.MAX_HEADER_SIZE, maxHeaderSizeObj);
                    let b5h2 = b5h1.setServerOption(UndertowOptions.MAX_HEADERS, maxHeadersObj);
                    let b5a = if (c#idleTimeoutMs > 0) {
                        let idleObj: JObject = checked_cast(Integer.valueOf(c#idleTimeoutMs));
                        b5h2.setServerOption(UndertowOptions.IDLE_TIMEOUT, idleObj)
                    } else b5h2;
                    let b5b = if (c#noRequestTimeoutMs > 0) {
                        let noReqObj: JObject = checked_cast(Integer.valueOf(c#noRequestTimeoutMs));
                        b5a.setServerOption(UndertowOptions.NO_REQUEST_TIMEOUT, noReqObj)
                    } else b5a;
                    let b6 = b5b.setHandler(graceful);
                    let b7 = if (c#enableHttp2)
                        b6.setServerOption(UndertowOptions.ENABLE_HTTP2, http2Obj)
                    else
                        b6;
                    let isTls = Option.nonEmpty(sslCtxOpt);
                    let b8 = match sslCtxOpt {
                        case None         => b7.addHttpListener(c#port, c#host)
                        case Some(sslCtx) => b7.addHttpsListener(c#port, c#host, sslCtx)
                    };
                    let srv = b8.build();
                    region rc {
                        let startedRef = Ref.fresh(rc, false);
                        try {
                            srv.start();
                            Ref.put(true, startedRef);
                            // Keep strong references to JUL loggers alive through Undertow/XNIO initialization and ServerHandle lifetime
                            let _ = List.foldLeft((acc, l) -> acc + String.length(l.getName()), 0, silencedLoggers);
                            let boundPort = extractBoundPort(srv, c#port);
                            Ok(ServerHandle.ServerHandle({
                                server          = srv,
                                graceful        = graceful,
                                executor        = vExec,
                                host            = c#host,
                                boundPort       = boundPort,
                                ioThreads       = resolvedIoThreads,
                                tls             = isTls,
                                silencedLoggers = silencedLoggers
                            }))
                        } catch {
                            case ex: Throwable =>
                                if (Ref.get(startedRef)) {
                                    try { srv.stop() } catch { case _: Throwable => () }
                                } else ();
                                throw ex
                        }
                    }
                } catch {
                    case ex: Exception =>
                        try { vExec.shutdownNow(); () } catch { case _: Throwable => () };
                        let msg = formatThrowable(checked_cast(ex));
                        let proto = if (Option.nonEmpty(sslCtxOpt)) "HTTPS" else "HTTP";
                        Err("Failed to start ${proto} server on ${c#host}:${c#port}: ${msg}")
                    case ex: Throwable =>
                        try { vExec.shutdownNow(); () } catch { case _: Throwable => () };
                        throw ex
                }
        }
    }

    def extractBoundPort(srv: Undertow, fallbackPort: Int32): Int32 \ IO = {
        let listeners = srv.getListenerInfo();
        if (Objects.isNull(listeners) or listeners.isEmpty())
            fallbackPort
        else {
            let info: Undertow$ListenerInfo = listeners.get(0);
            let addr = info.getAddress();
            if (Objects.isNull(addr))
                fallbackPort
            else {
                let inet: InetSocketAddress = unchecked_cast(addr as InetSocketAddress);
                inet.getPort()
            }
        }
    }

    ///
    /// Starts the server and blocks the current thread until the JVM receives a
    /// shutdown signal (Ctrl+C / SIGTERM), then gracefully drains active requests.
    ///
    pub def serve(cfg: ServerConfig, app: App[IO]): Result[String, Unit] \ IO =
        serveWithShutdown(cfg, Nil, app)

    ///
    /// Starts the server and coordinates graceful shutdown on Ctrl+C / SIGTERM:
    /// 1. Stops accepting new connections and waits up to `ServerConfig.shutdownGraceSeconds(cfg)`
    ///    for in-flight HTTP requests to complete.
    /// 2. Runs each registered cleanup hook in `onShutdown` (e.g. `() -> WorkerHandle.stop(w)`,
    ///    `() -> Sqlite.close(db)`) in order, isolating any hook exceptions so every cleanup runs.
    ///
    pub def serveWithShutdown(
        cfg: ServerConfig,
        onShutdown: List[Unit -> Unit \ IO],
        app: App[IO]
    ): Result[String, Unit] \ IO =
        match start(cfg, app) {
            case Err(e)     => Err(e)
            case Ok(handle) => awaitShutdown(cfg, handle, onShutdown)
        }

    def awaitShutdown(
        cfg: ServerConfig,
        handle: ServerHandle,
        onShutdown: List[Unit -> Unit \ IO]
    ): Result[String, Unit] \ IO = {
        let graceSecs = ServerConfig.shutdownGraceSeconds(cfg);
        let latch = new CountDownLatch(1);
        let ran = new AtomicBoolean(false);
        let runOnce: Unit -> Unit \ IO = () -> {
            if (ran.compareAndSet(false, true))
                shutdownGracefully(graceSecs, handle, onShutdown)
            else ()
        };
        let shutdownRunnable = new Runnable {
            def $run(_this: Runnable): Unit \ IO = {
                runOnce();
                latch.countDown()
            }
        };
        let hookThread = new Thread(shutdownRunnable);
        Runtime.getRuntime().addShutdownHook(hookThread);
        try {
            latch.await();
            Ok(())
        } catch {
            case _: InterruptedException =>
                try { let _ = Runtime.getRuntime().removeShutdownHook(hookThread); () } catch { case _: Exception => () };
                runOnce();
                Ok(())
        }
    }

    ///
    /// Stops `handle` (waiting up to `graceSeconds` for in-flight HTTP requests) and then
    /// runs every hook in `onShutdown` in order, catching exceptions per hook so one
    /// failing cleanup never skips the remaining hooks.
    ///
    pub def shutdownGracefully(
        graceSeconds: Int32,
        handle: ServerHandle,
        onShutdown: List[Unit -> Unit \ IO]
    ): Unit \ IO = {
        try {
            ServerHandle.stop(Int32.max(0, graceSeconds), handle)
        } catch {
            case _: Exception => ()
        };
        List.forEach(hook ->
            try {
                hook()
            } catch {
                case _: Exception => ()
            },
            onShutdown
        )
    }

    // --- Timeout Execution Helper (Virtual Thread + CountDownLatch) ---

    enum TimedOutcome[a] {
        case Completed(a)
        case Failed(String)
        case TimedOut
    }

    def runWithTimeout(
        vExec: ExecutorService,
        timeoutMs: Int64,
        onTimeout: Unit -> Unit \ IO,
        action: Unit -> a \ IO
    ): TimedOutcome[a] \ IO =
        if (timeoutMs <= 0i64) {
            try {
                TimedOutcome.Completed(action())
            } catch {
                case ex: Throwable => TimedOutcome.Failed(formatThrowable(ex))
            }
        } else {
            let latch = new CountDownLatch(1);
            let resultRef: Ref[Option[TimedOutcome[a]], Global] = unsafe Write[Global] as IO { Ref.fresh(Global, None) };
            let worker = new Runnable {
                def $run(_this: Runnable): Unit \ IO = {
                    let out = try {
                        TimedOutcome.Completed(action())
                    } catch {
                        case ex: Throwable => TimedOutcome.Failed(formatThrowable(ex))
                    };
                    unsafe Write[Global] as IO { Ref.put(Some(out), resultRef) };
                    latch.countDown()
                }
            };
            let fut = vExec.submit(worker);
            let waitRes: Result[Unit, Bool] = try {
                Ok(latch.await(timeoutMs, TimeUnit.MILLISECONDS))
            } catch {
                case _: InterruptedException =>
                    Thread.currentThread().interrupt();
                    Err(())
            };
            match waitRes {
                case Err(()) =>
                    let _ = fut.cancel(true);
                    try { onTimeout() } catch { case _: Throwable => () };
                    TimedOutcome.Failed("Request interrupted")
                case Ok(true) =>
                    let resOpt = unsafe Read[Global] as IO { Ref.get(resultRef) };
                    match resOpt {
                        case Some(out) => out
                        case None      => TimedOutcome.Failed("Empty timeout result")
                    }
                case Ok(false) =>
                    let _ = fut.cancel(true);
                    try { onTimeout() } catch { case _: Throwable => () };
                    // Give the interrupted worker a brief window to unwind before the exchange completes
                    let _ = try { latch.await(50i64, TimeUnit.MILLISECONDS) } catch { case _: Throwable => false };
                    TimedOutcome.TimedOut
            }
        }

    // --- Undertow HttpServerExchange <-> Weft Bridge ---

    enum ReadError {
        case TooLarge(String)
        case ReadTimeout
        case ReadFailed(String)
    }

    ///
    /// Decodes percent-encoded segments and resolves `.` / `..` dot-segments before prefix matching
    /// so encoded paths (`/%75ploads/file`) match `/uploads` and traversals (`/uploads/../admin`)
    /// do not bypass prefix scoping.
    ///
    pub def normalizeStreamPath(rawPath: String): String = {
        let decodedSegs = Url.splitPath(rawPath);
        let resolved = List.foldLeft((stack, seg) ->
            if (seg == "." or String.isEmpty(seg)) stack
            else if (seg == "..") match stack { case _ :: rest => rest case Nil => Nil }
            else seg :: stack
        , Nil, decodedSegs) |> List.reverse;
        match resolved {
            case Nil => "/"
            case xs  => "/" + String.intercalate("/", xs)
        }
    }

    pub def matchesStreamPrefix(prefixes: List[String], rawPath: String): Bool = {
        let normPath = normalizeStreamPath(rawPath);
        List.exists(p -> {
            let trimmed = String.trim(p);
            if (trimmed == "*" or trimmed == "/") true
            else {
                let clean = Url.normalizePath(trimmed);
                normPath == clean or String.startsWith({prefix = "${clean}/"}, normPath)
            }
        }, prefixes)
    }

    def hasUpgradeConnectionToken(hdrs: Headers): Bool =
        Headers.getAll("Connection", hdrs)
            |> List.exists(v ->
                String.splitOn({substr = ","}, v)
                    |> List.exists(tok -> String.toLowerCase(String.trim(tok)) == "upgrade")
            )

    def makeHttpHandler(
        maxBodyBytes: Int32,
        readTimeoutMs: Int64,
        handlerTimeoutMs: Int64,
        exposeInternalErrors: Bool,
        logErrors: Bool,
        maxWsMessageBytes: Int64,
        wsAllowedOrigins: Option[List[String]],
        streamPrefixes: List[String],
        wsRouter: WebSocket,
        vExec: ExecutorService,
        dispatchApp: (Request, Option[InputStream]) -> Response \ IO
    ): HttpHandler \ IO =
        new HttpHandler {
            def handleRequest(_this: HttpHandler, exchange: HttpServerExchange): Unit \ IO = {
                let rawPathObj = exchange.getRequestURI();
                let rawPath = if (Objects.isNull(rawPathObj)) "/" else rawPathObj;
                let methodStr = exchange.getRequestMethod().toString();
                let upgradeVal = exchange.getRequestHeaders().getFirst("Upgrade");
                let isWsUpgrade =
                    not WebSocket.isEmpty(wsRouter) and
                    String.toUpperCase(methodStr) == "GET" and
                    not Objects.isNull(upgradeVal) and
                    String.toLowerCase(String.trim(upgradeVal)) == "websocket";
                let wsMatchOpt = if (isWsUpgrade) WebSocket.matchRoute(rawPath, wsRouter) else None;
                match wsMatchOpt {
                    case Some((wsHandler, wsParams)) =>
                        let flixHeaders = readHeaders(exchange.getRequestHeaders());
                        if (not hasUpgradeConnectionToken(flixHeaders)) {
                            let _ = exchange.setStatusCode(400);
                            let _ = exchange.endExchange();
                            ()
                        } else if (not WebSocket.isOriginAllowed(wsAllowedOrigins, Headers.get("Host", flixHeaders), Headers.get("Origin", flixHeaders))) {
                            logServerWarn(logErrors, "403 Forbidden WebSocket upgrade from disallowed Origin on ${rawPath}");
                            let _ = exchange.setStatusCode(403);
                            let _ = exchange.endExchange();
                            ()
                        } else {
                            let rawQObj = exchange.getQueryString();
                            let rawQ = if (Objects.isNull(rawQObj)) "" else rawQObj;
                            let queryMap = Url.parseQuery(rawQ);
                            let cb = UndertowWs.makeWsConnectCallback(
                                rawPath,
                                wsParams,
                                queryMap,
                                flixHeaders,
                                wsHandler,
                                maxWsMessageBytes,
                                logErrors,
                                vExec
                            );
                            let handshakeHandler = Handlers.websocket(cb);
                            handshakeHandler.handleRequest(exchange)
                        }
                    case None =>
                        if (exchange.isInIoThread()) {
                            let _ = exchange.dispatch(vExec, new Runnable {
                                def $run(_r: Runnable): Unit \ IO =
                                    processExchange(
                                        maxBodyBytes,
                                        readTimeoutMs,
                                        handlerTimeoutMs,
                                        exposeInternalErrors,
                                        logErrors,
                                        streamPrefixes,
                                        vExec,
                                        dispatchApp,
                                        exchange
                                    )
                            });
                            ()
                        } else {
                            processExchange(
                                maxBodyBytes,
                                readTimeoutMs,
                                handlerTimeoutMs,
                                exposeInternalErrors,
                                logErrors,
                                streamPrefixes,
                                vExec,
                                dispatchApp,
                                exchange
                            )
                        }
                }
            }
        }

    def processExchange(
        maxBodyBytes: Int32,
        readTimeoutMs: Int64,
        handlerTimeoutMs: Int64,
        exposeInternalErrors: Bool,
        logErrors: Bool,
        streamPrefixes: List[String],
        vExec: ExecutorService,
        dispatchApp: (Request, Option[InputStream]) -> Response \ IO,
        exchange: HttpServerExchange
    ): Unit \ IO =
        try {
            match readRequestWithTimeout(maxBodyBytes, readTimeoutMs, streamPrefixes, exchange) {
                case Ok((req, streamOpt)) =>
                    let _ = exchange.startBlocking();
                    let closeStreamOnTimeout = () -> match streamOpt {
                        case Some(inStream) => try { inStream.close() } catch { case _: Throwable => () }
                        case None           => ()
                    };
                    match runWithTimeout(vExec, handlerTimeoutMs, closeStreamOnTimeout, () -> dispatchApp(req, streamOpt)) {
                        case TimedOutcome.Completed(res) =>
                            writeResponse(req, res, logErrors, exchange)
                        case TimedOutcome.TimedOut =>
                            logServerWarn(logErrors, "504 Gateway Timeout on ${Request.method(req)} ${Request.path(req)} after ${handlerTimeoutMs}ms");
                            let isHttp2 = String.startsWith({prefix = "HTTP/2"}, exchange.getProtocol().toString());
                            let baseRes = Response.text("Gateway Timeout: handler exceeded ${handlerTimeoutMs}ms")
                                |> Response.withStatus(Status.gatewayTimeout());
                            let timeoutRes = if (isHttp2) {
                                baseRes
                            } else {
                                let _ = exchange.setPersistent(false);
                                Response.withHeader("Connection", "close", baseRes)
                            };
                            writeResponse(req, timeoutRes, logErrors, exchange)
                        case TimedOutcome.Failed(errMsg) =>
                            logServerError(logErrors, "500 Internal Server Error on ${Request.method(req)} ${Request.path(req)}: ${errMsg}");
                            let bodyMsg = if (exposeInternalErrors)
                                "Internal Server Error: ${errMsg}"
                            else
                                "Internal Server Error";
                            let fallback = Response.text(bodyMsg)
                                |> Response.withStatus(Status.internalServerError());
                            writeResponse(req, fallback, logErrors, exchange)
                    }
                case Err(ReadError.TooLarge(limitMsg)) =>
                    let _ = exchange.startBlocking();
                    let isHttp2 = String.startsWith({prefix = "HTTP/2"}, exchange.getProtocol().toString());
                    let baseTooLarge = Response.text(limitMsg)
                        |> Response.withStatus(Status.payloadTooLarge());
                    let tooLarge = if (isHttp2) {
                        baseTooLarge
                    } else {
                        let _ = exchange.setPersistent(false);
                        Response.withHeader("Connection", "close", baseTooLarge)
                    };
                    let dummyReq = Request.make(Method.parse(exchange.getRequestMethod().toString()), "/");
                    writeResponse(dummyReq, tooLarge, logErrors, exchange)
                case Err(ReadError.ReadTimeout) =>
                    let _ = exchange.startBlocking();
                    logServerWarn(logErrors, "408 Request Timeout reading body on ${exchange.getRequestMethod().toString()} ${exchange.getRequestURI()} after ${readTimeoutMs}ms");
                    let isHttp2 = String.startsWith({prefix = "HTTP/2"}, exchange.getProtocol().toString());
                    let baseRes = Response.text("Request Timeout: reading request body exceeded ${readTimeoutMs}ms")
                        |> Response.withStatus(Status.requestTimeout());
                    let timedOut = if (isHttp2) {
                        baseRes
                    } else {
                        let _ = exchange.setPersistent(false);
                        Response.withHeader("Connection", "close", baseRes)
                    };
                    let dummyReq = Request.make(Method.parse(exchange.getRequestMethod().toString()), "/");
                    writeResponse(dummyReq, timedOut, logErrors, exchange)
                case Err(ReadError.ReadFailed(msg)) =>
                    let _ = exchange.startBlocking();
                    logServerWarn(logErrors, "400 Bad Request reading body on ${exchange.getRequestMethod().toString()} ${exchange.getRequestURI()}: ${msg}");
                    let bodyMsg = if (exposeInternalErrors) "Bad Request: ${msg}" else "Bad Request";
                    let bad = Response.text(bodyMsg)
                        |> Response.withStatus(Status.badRequest());
                    let dummyReq = Request.make(Method.parse(exchange.getRequestMethod().toString()), "/");
                    writeResponse(dummyReq, bad, logErrors, exchange)
            }
        } catch {
            case ex: Throwable =>
                let safeMsg = formatThrowable(ex);
                logServerError(logErrors, "500 Unhandled server failure: ${safeMsg}");
                try {
                    if (not exchange.isResponseStarted()) {
                        let bodyMsg = if (exposeInternalErrors)
                            "Internal Server Error: ${safeMsg}"
                        else
                            "Internal Server Error";
                        let fallback = Response.text(bodyMsg)
                            |> Response.withStatus(Status.internalServerError());
                        let dummyReq = Request.get("/");
                        writeResponse(dummyReq, fallback, logErrors, exchange)
                    } else {
                        try { exchange.getConnection().close() } catch { case _: Throwable => () }
                    }
                } catch {
                    case _: Throwable =>
                        try { exchange.getConnection().close() } catch { case _: Throwable => () }
                }
        }

    def readRequestWithTimeout(
        maxBodyBytes: Int32,
        readTimeoutMs: Int64,
        streamPrefixes: List[String],
        exchange: HttpServerExchange
    ): Result[ReadError, (Request, Option[InputStream])] \ IO = {
        let method = Method.parse(exchange.getRequestMethod().toString());
        let rawPathObj = exchange.getRequestURI();
        let rawPath = if (Objects.isNull(rawPathObj)) "/" else rawPathObj;
        let rawQueryObj = exchange.getQueryString();
        let fullRawPath =
            if (Objects.isNull(rawQueryObj) or String.isEmpty(rawQueryObj)) rawPath
            else "${rawPath}?${rawQueryObj}";
        let flixHeaders = readHeaders(exchange.getRequestHeaders());
        let peerAddrOpt = extractRemoteIp(exchange);
        let attachPeer = req -> match peerAddrOpt {
            case Some(ip) => Request.withRemoteAddr(ip, req)
            case None     => req
        };
        let contentLenOpt = match Headers.get("Content-Length", flixHeaders) {
            case Some(clStr) => Int64.fromString(String.trim(clStr))
            case None =>
                let cl = exchange.getRequestContentLength();
                if (cl >= 0i64) Some(cl) else None
        };
        let hasTransferEnc = Option.nonEmpty(Headers.get("Transfer-Encoding", flixHeaders));
        let declaredTooLarge = if (maxBodyBytes > 0) {
            match contentLenOpt {
                case Some(cl) => cl > Int32.toInt64(maxBodyBytes)
                case None     => false
            }
        } else {
            false
        };
        if (declaredTooLarge)
            Err(ReadError.TooLarge("Request body exceeds maximum allowed size of ${maxBodyBytes} bytes"))
        else {
            let baseReq = Request.make(method, fullRawPath)
                |> Request.withHeaders(flixHeaders)
                |> attachPeer;
            let hasBody =
                hasTransferEnc
                or (not exchange.isRequestComplete())
                or match contentLenOpt {
                    case Some(cl) => cl > 0i64
                    case None     => false
                };
            if (not hasBody) {
                Ok((baseReq, None))
            } else if (not List.isEmpty(streamPrefixes) and matchesStreamPrefix(streamPrefixes, rawPath)) {
                // Leave body unbuffered and stream lazily via `Weft.RequestStream`
                let _ = exchange.startBlocking();
                Ok((baseReq, Some(exchange.getInputStream())))
            } else {
                let reqChan = exchange.getRequestChannel();
                if (Objects.isNull(reqChan)) {
                    Ok((baseReq, None))
                } else {
                    match readBoundedChannel(reqChan, maxBodyBytes, readTimeoutMs) {
                        case Ok(bodyVec) =>
                            if (Vector.isEmpty(bodyVec))
                                Ok((baseReq, None))
                            else
                                Ok((Request.withBytes(bodyVec, baseReq), None))
                        case Err(e) => Err(e)
                    }
                }
            }
        }
    }

    def extractRemoteIp(exchange: HttpServerExchange): Option[String] \ IO = {
        let src = exchange.getSourceAddress();
        if (Objects.isNull(src))
            None
        else {
            let inetAddr = src.getAddress();
            if (not Objects.isNull(inetAddr)) {
                let hostAddr = inetAddr.getHostAddress();
                if (Objects.isNull(hostAddr) or String.isEmpty(hostAddr)) None else Some(hostAddr)
            } else {
                let hostStr = src.getHostString();
                if (Objects.isNull(hostStr) or String.isEmpty(hostStr)) None else Some(hostStr)
            }
        }
    }

    def readBoundedChannel(ch: StreamSourceChannel, maxBodyBytes: Int32, readTimeoutMs: Int64): Result[ReadError, Vector[Int8]] \ IO =
        try {
            let hasDeadline = readTimeoutMs > 0i64;
            let startNanos = if (hasDeadline) System.nanoTime() else 0i64;
            let limitNanos = if (hasDeadline) readTimeoutMs * 1000000i64 else 0i64;
            region rc {
                let out = new ByteArrayOutputStream();
                let arr: Array[Int8, rc] = Array.repeat(rc, 8192, 0i8);
                let buf = ByteBuffer.wrap(arr);
                def loop(total: Int64): Result[ReadError, Vector[Int8]] \ IO = {
                    let _ = buf.clear();
                    let n = ch.read(buf);
                    if (n < 0) {
                        let resBytes = out.toByteArray();
                        Ok(unsafe Read[Global] as IO { Array.toVector(resBytes) })
                    } else if (n == 0) {
                        if (hasDeadline) {
                            let elapsedNanos = System.nanoTime() - startNanos;
                            let remNanos = limitNanos - elapsedNanos;
                            if (remNanos <= 0i64)
                                Err(ReadError.ReadTimeout)
                            else {
                                let remMs = Int64.max(1i64, (remNanos + 999999i64) / 1000000i64);
                                ch.awaitReadable(remMs, TimeUnit.MILLISECONDS);
                                let elapsedAfter = System.nanoTime() - startNanos;
                                // Try one more read before declaring timeout in case bytes just arrived
                                let _ = buf.clear();
                                let n2 = ch.read(buf);
                                if (n2 < 0) {
                                    let resBytes = out.toByteArray();
                                    Ok(unsafe Read[Global] as IO { Array.toVector(resBytes) })
                                } else if (n2 > 0) {
                                    let nextTotal = total + Int32.toInt64(n2);
                                    if (maxBodyBytes > 0 and nextTotal > Int32.toInt64(maxBodyBytes))
                                        Err(ReadError.TooLarge("Request body exceeds maximum allowed size of ${maxBodyBytes} bytes"))
                                    else {
                                        out.write(arr, 0, n2);
                                        loop(nextTotal)
                                    }
                                } else if (elapsedAfter >= limitNanos) {
                                    Err(ReadError.ReadTimeout)
                                } else {
                                    loop(total)
                                }
                            }
                        } else {
                            ch.awaitReadable();
                            loop(total)
                        }
                    } else {
                        let nextTotal = total + Int32.toInt64(n);
                        if (maxBodyBytes > 0 and nextTotal > Int32.toInt64(maxBodyBytes))
                            Err(ReadError.TooLarge("Request body exceeds maximum allowed size of ${maxBodyBytes} bytes"))
                        else {
                            out.write(arr, 0, n);
                            loop(nextTotal)
                        }
                    }
                };
                loop(0i64)
            }
        } catch {
            case ex: Exception =>
                Err(ReadError.ReadFailed(formatThrowable(checked_cast(ex))))
        }

    def readHeaders(jHeaders: HeaderMap): Headers \ IO = {
        let iter = jHeaders.iterator();
        def loopHeaders(acc: Headers): Headers \ IO = {
            if (iter.hasNext()) {
                let hv: HeaderValues = iter.next();
                let key = hv.getHeaderName().toString();
                let valIter = hv.iterator();
                def loopVals(hAcc: Headers): Headers \ IO = {
                    if (valIter.hasNext()) {
                        let v: String = valIter.next();
                        loopVals(Headers.add(key, v, hAcc))
                    } else {
                        hAcc
                    }
                };
                loopHeaders(loopVals(acc))
            } else {
                acc
            }
        };
        loopHeaders(Headers.empty())
    }

    def safeCloseOut(out: OutputStream): Unit \ IO =
        try { out.close() } catch { case _: Throwable => () }

    def writeEmptyResponse(exchange: HttpServerExchange): Unit \ IO = {
        let _ = exchange.setResponseContentLength(0i64);
        let _ = exchange.endExchange();
        ()
    }

    def writeFixedBytes(bodyBytes: Array[Int8, r], exchange: HttpServerExchange): Unit \ IO = {
        let len = Array.length(bodyBytes);
        if (len == 0) {
            writeEmptyResponse(exchange)
        } else {
            let _ = exchange.setResponseContentLength(Int32.toInt64(len));
            let out = exchange.getOutputStream();
            try {
                out.write(bodyBytes);
                out.close()
            } catch {
                case ex: Throwable =>
                    safeCloseOut(out);
                    throw ex
            };
            let _ = exchange.endExchange();
            ()
        }
    }

    def writeResponse(req: Request, res: Response, logErrors: Bool, exchange: HttpServerExchange): Unit \ IO = {
        let statusCode = Status.code(Response.status(res));
        let _ = exchange.setStatusCode(statusCode);
        let respHeaders = exchange.getResponseHeaders();
        List.forEach(match (k, v) -> {
            let hs = HttpString.tryFromString(k);
            if (not Objects.isNull(hs)) {
                let _ = respHeaders.add(hs, v);
                ()
            } else {
                ()
            }
        }, Headers.toList(Response.headers(res)));
        let isHead = Request.method(req) == Method.Head;
        let noBodyStatus = statusCode == 204 or statusCode == 304 or isHead;
        if (noBodyStatus) {
            let _ = exchange.endExchange();
            ()
        } else {
            match Response.bodyValue(res) {
                case Body.Stream(streamFn) =>
                    // Leaving Content-Length unset enables HTTP/1.1 chunked transfer and HTTP/2 DATA frames
                    let out = exchange.getOutputStream();
                    let writer = StreamWriter.make(
                        bs -> region rc { out.write(Vector.toArray(rc, bs)) },
                        () -> out.flush()
                    );
                    let completedOk = try {
                        streamFn(writer);
                        out.flush();
                        out.close();
                        true
                    } catch {
                        case ex: Throwable =>
                            let msg = formatThrowable(ex);
                            logServerError(logErrors, "Streaming response error on ${Request.method(req)} ${Request.path(req)}: ${msg}");
                            // Abort the underlying connection rather than sending a deceptive clean chunked EOF
                            try { exchange.getConnection().close() } catch { case _: Throwable => () };
                            false
                    };
                    if (completedOk) {
                        let _ = exchange.endExchange();
                        ()
                    } else ()
                case Body.Empty =>
                    writeEmptyResponse(exchange)
                case Body.Text(s) =>
                    if (String.isEmpty(s))
                        writeEmptyResponse(exchange)
                    else
                        writeFixedBytes(s.getBytes(StandardCharsets.UTF_8), exchange)
                case Body.Bytes(bodyVec) =>
                    if (Vector.isEmpty(bodyVec))
                        writeEmptyResponse(exchange)
                    else
                        region rc {
                            writeFixedBytes(Vector.toArray(rc, bodyVec), exchange)
                        }
            }
        }
    }

}
