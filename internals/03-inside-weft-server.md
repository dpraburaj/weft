[← Previous: Chapter 02](02-speaking-jvm-from-flix.md) · [Table of Contents](README.md) · [Next: Chapter 04 →](04-streaming-multipart-static-and-hot-tls.md)

*Part I · Bedrock · Chapter 03*

# Inside `Weft.Server`: Undertow XNIO Event Loops, Slowloris Deadlines & Graceful Drain

> *Writing a happy-path HTTP adapter around a Java server takes an afternoon. Making sure it doesn't smuggle pipelined requests after a `413`, hang on a 1-byte-per-10-seconds Slow-POST, falsely `408` a packet that arrived during scheduler wakeup, emit a fake `0\r\n\r\n` EOF chunk after a mid-stream crash, or lose logger settings to garbage collection is where the real craft lives.*

Every byte entering or leaving a live Weft process passes through three files: [`src/Weft/Server.flix`](../src/Weft/Server.flix) (`953` lines), [`src/Weft/ServerConfig.flix`](../src/Weft/ServerConfig.flix) (`233` lines), and [`src/Weft/ServerHandle.flix`](../src/Weft/ServerHandle.flix) (`101` lines).

Before writing a line of `Server.flix`, we evaluated four JVM HTTP substrates against our **Three Maven Jars** budget:
1. **`com.sun.net.httpserver.HttpServer` (JDK built-in):** Zero dependencies, *but* HTTP/1.1 only (no HTTP/2 multiplexing), no RFC 6455 WebSocket upgrade support, and coarse blocking stream semantics.
2. **Netty:** Battle-tested, *but* pulls in half a dozen transitive jars (`netty-buffer`, `netty-codec-http`, `netty-codec-http2`, `netty-transport`, `netty-common`) and exposes low-level reference-counted `ByteBuf` pipelines where one forgotten `.release()` leaks off-heap memory.
3. **Jetty 12:** Clean architecture, *but* split across roughly a dozen artifacts.
4. **Undertow Core (`io.undertow:undertow-core:2.3.18.Final`):** One compact dependency over XNIO non-blocking selectors (`kqueue` on macOS/BSD, `epoll` on Linux) supporting HTTP/1.1 keep-alive, full **HTTP/2** (`h2` over TLS ALPN and `h2c` upgrade), RFC 6455 **WebSockets**, non-blocking `StreamSourceChannel` reads, `GracefulShutdownHandler`, and a first-class `exchange.dispatch(Executor, Runnable)` handoff built specifically to move exchanges off selector threads onto an executor.

Pairing Undertow's non-blocking XNIO framing edge with JDK 21's `Executors.newVirtualThreadPerTaskExecutor()` gives Weft C10K+ socket multiplexing on a handful of OS selector threads and clean sequential Flix execution on virtual threads. This chapter walks through every configuration knob, startup invariant, protocol defense, timeout state machine, and shutdown fence in `Server.flix`.

---

## 1. Anatomy of `ServerConfig`: Why Every Default Number Was Chosen

Open [`src/Weft/ServerConfig.flix`](../src/Weft/ServerConfig.flix) (`lines 21-74`). Every one of the 18 fields in `ServerConfig.default()` closes a specific operational failure mode:

| Field | Default | Enforced Where | Engineering Rationale |
|---|---|---|---|
| `host` | `"127.0.0.1"` | `addHttpListener` / `addHttpsListener` | Safe loopback-only bind by default (`ServerConfig.local`); `ServerConfig.onPort(p)` explicitly opts into `"0.0.0.0"` across all interfaces. |
| `port` | `8080` | `addHttpListener` + `extractBoundPort` | Unprivileged HTTP port; passing `0` binds an OS-assigned ephemeral port whose actual port is recovered via `extractBoundPort`. |
| `backlog` | `128` | `Options.BACKLOG` (`Int32.max(1, ...)`) | Kernel TCP `SYN`/accept queue depth absorbing short connection bursts between `accept()` syscalls. |
| `ioThreads` | `0` (auto) | `Server.flix:190-192` | `<= 0` resolves to `Int32.max(1, Runtime.getRuntime().availableProcessors())`—one pinned XNIO selector loop per CPU core. |
| `enableHttp2` | `true` | `UndertowOptions.ENABLE_HTTP2` | Enables multiplexed HTTP/2 (`h2` ALPN on TLS and cleartext `h2c`) alongside HTTP/1.1 keep-alive. |
| `maxBodyBytes` | `10,485,760` (`10 MiB`) | `readRequestWithTimeout` + `readBoundedChannel` + `RequestStream` | Caps per-request buffered heap (and streaming upload quota unless raised); `<= 0` disables the server-level cap. |
| `exposeInternalErrors` | `false` | `processExchange` (`400` & `500` fallbacks) | Redacts raw JVM `Throwable` class/message strings in HTTP bodies in production; enable only in local dev. |
| `readTimeoutMs` | `15000i64` (`15s`) | `readBoundedChannel` (`nanoTime` total budget) | Monotonic **wall-clock** deadline for receiving the entire request body (`408 Request Timeout`), defeating Slow-POST trickle attacks. |
| `handlerTimeoutMs` | `30000i64` (`30s`) | `runWithTimeout` (`CountDownLatch` + `fut.cancel(true)`) | Interrupts wedged route handlers (`Thread.interrupt()`) and returns `504 Gateway Timeout` before upstream load balancers drop the TCP connection. |
| `idleTimeoutMs` | `60000` (`60s`) | `UndertowOptions.IDLE_TIMEOUT` | Closes idle HTTP keep-alive sockets at 60s so XNIO reaps inactive descriptors cleanly. |
| `noRequestTimeoutMs` | `15000` (`15s`) | `UndertowOptions.NO_REQUEST_TIMEOUT` | **Slowloris header shield:** XNIO kills newly accepted TCP sockets that fail to finish sending HTTP request headers within 15s—*before* spawning a virtual thread! |
| `maxHeaderSize` | `16384` (`16 KiB`) | `UndertowOptions.MAX_HEADER_SIZE` (clamped `>= 1024`) | Prevents oversized cookie/header memory exhaustion on XNIO selector buffers. |
| `maxHeaders` | `100` | `UndertowOptions.MAX_HEADERS` (clamped `>= 1`) | Blocks 10,000-header HashDoS / CPU-amplification requests at the parser gate. |
| `logServerErrors` | `true` | `logServerError` / `logServerWarn` (`weft.server`) | Emits `403` WS, `408`, `500`, and `504` diagnostics to `java.util.logging`; silenced only in tests intentionally triggering faults. |
| `shutdownGraceSeconds` | `5` | `awaitShutdown` → `ServerHandle.stop` | Maximum drain window (`5s`) waiting for in-flight virtual threads to complete after flipping new traffic to `503`. |
| `maxWsMessageBytes` | `1048576i64` (`1 MiB`) | `UndertowWs.makeWsConnectCallback` | Caps reassembled multi-fragment WebSocket frames (`1009 Message Too Big` close frame on breach). |
| `wsAllowedOrigins` | `None` | `makeHttpHandler` (`WebSocket.isOriginAllowed`) | `None` enforces strict same-origin (`Origin` host must match `Host`) to block Cross-Site WebSocket Hijacking (CSWSH) out of the box! |
| `tls` | `None` | `startInternal` (`TlsConfig.buildSslContext`) | Optional PEM / PKCS12 / JKS / custom `SSLContext` HTTPS configuration (`Weft.TlsConfig`). |

---

## 2. Booting the Engine: Verbatim Walkthrough of `startInternal` & `extractBoundPort`

Open [`src/Weft/Server.flix`](../src/Weft/Server.flix) (`lines 109-329`). Notice first how all seven public server entry points—non-blocking `start`, `startWithWebSockets`, and `startStreaming` (returning `Result[String, ServerHandle]` immediately for tests and embedded harnesses) alongside blocking `serve`, `serveWithShutdown`, `serveWithWebSockets`, and `serveStreaming` (parking until `SIGTERM` / `Ctrl+C`)—funnel through one single private kernel: `startInternal(cfg, streamPrefixes, wsRouter, dispatchApp)`. Keeping one unified boot path guarantees that plain HTTP apps, WebSocket servers, and streaming upload gateways inherit the exact same header limits, TLS offload executor, and startup rollback guarantees. Now trace the four-phase boot sequence inside `startInternal` (`lines 182-288`):

1. **Silencing JBoss/XNIO startup banners (`silenceRoutineServerLogs`, `lines 56-73`):** Sets `"jboss.log-version"` to `"false"` and raises eight JUL loggers (`"io.undertow"`, `"io.undertow.Undertow"`, `"org.xnio"`, `"org.xnio.nio"`, `"org.jboss.xnio"`, `"org.jboss.threads"`, `"org.jboss.threads.version"`, `"org.jboss.logging"`) to `JulLevel.WARNING`, returning the `List[JulLogger]` list so `ServerHandle` keeps strong references alive against JVM `WeakReference` GC (Section 6).
2. **Fail-fast TLS validation (`lines 193-203`):** `TlsConfig.buildSslContext(tlsCfg)` runs *before* `Executors.newVirtualThreadPerTaskExecutor()` or Undertow builders are created. If a certificate path is missing or its private key does not match its X.509 public key, `startInternal` returns `Err(tlsErr)` immediately with zero leaked threads.
3. **Two-tier thread architecture & `GracefulShutdownHandler` wrapping (`lines 204-251`):**
   - `vExec = Executors.newVirtualThreadPerTaskExecutor()` creates the unbounded JDK 21 virtual-thread factory.
   - `graceful = new GracefulShutdownHandler(coreHandler)` wraps our root `HttpHandler` at the outermost Undertow edge so shutdown gating happens before WebSocket upgrades or virtual-thread dispatch.
   - `setIoThreads(resolvedIoThreads)` pins one XNIO selector loop per core; `setWorkerThreads(2)` shrinks Undertow's legacy platform-thread worker pool to a tiny 2-thread internal minimum (because Weft dispatches onto `vExec`, never onto XNIO's platform pool!); and `setSslEngineDelegatedTaskExecutor(vExec)` offloads CPU-intensive TLS handshake tasks off XNIO selectors onto virtual threads.
   - `MAX_ENTITY_SIZE` is set to **`-1i64`** (disabled inside Undertow—we will see *why* in Section 4!), while `MAX_HEADER_SIZE`, `MAX_HEADERS`, `IDLE_TIMEOUT`, `NO_REQUEST_TIMEOUT`, and `ENABLE_HTTP2` are wired onto XNIO's native framing layer, ending with `addHttpListener` or `addHttpsListener`.
4. **Transactional startup rollback & `port = 0` discovery (`lines 252-305`):**

```flix
region rc {
    let startedRef = Ref.fresh(rc, false);
    try {
        srv.start();
        Ref.put(true, startedRef);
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
```

Notice the two-level `try/catch` (`lines 224-287`): if `srv.start()` fails with `BindException: Address already in use`, `startedRef` is `false` and the outer `catch` calls `vExec.shutdownNow()` and returns `Err("Failed to start HTTP server on 127.0.0.1:8080: BindException: ...")`. If `srv.start()` succeeded (`startedRef == true`) and anything subsequent threw, `srv.stop()` unbinds the socket *and* the outer `catch` shuts down `vExec`!

And look at `extractBoundPort` (`lines 291-305`):

```flix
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
```

When parallel live-socket tests pass `ServerConfig.local(0)`, the OS kernel assigns a free port atomically at `bind()` time, `extractBoundPort` reads the live `InetSocketAddress` back from `srv.getListenerInfo().get(0)`, and `ServerHandle.url(handle)` (`ServerHandle.flix:64-65`, selecting `"https"` vs `"http"` via `ServerHandle.scheme` based on `ServerHandle.isTls`) immediately returns `"http://127.0.0.1:54321"` (alongside `ServerHandle.host`, `ServerHandle.port`, and `ServerHandle.ioThreads`) with zero port-collision races across dozens of concurrent test suites!

---

## 3. From Selector to Virtual Thread: `makeHttpHandler` & `processExchange`

Follow an arriving packet from `makeHttpHandler` (`Server.flix:495-581`) into `processExchange` (`Server.flix:583-684`):

```mermaid
sequenceDiagram
    participant Peer as TCP / HTTP2 Client
    participant XNIO as XNIO Selector Thread
    participant VT as Exchange Virtual Thread
    participant WorkerVT as Handler Timeout VT (when timeout > 0)

    Peer->>XNIO: Request Line + Headers (<= 16 KiB, <= 100 hdrs, <= 15s NO_REQUEST_TIMEOUT)
    alt GET + Upgrade: websocket matching wsRouter
        XNIO->>XNIO: Verify Connection: upgrade (400) & WebSocket.isOriginAllowed (403)
        XNIO->>Peer: 101 Switching Protocols (frames dispatched onto vExec)
    else Standard HTTP / Streaming Route
        XNIO->>VT: exchange.dispatch(vExec, processExchange)
        Note over XNIO: Immediately returns to epoll/kqueue!
        VT->>VT: 1. readRequestWithTimeout (fast Content-Length 413 or readBoundedChannel)
        VT->>WorkerVT: 2. exchange.startBlocking() + runWithTimeout(handlerTimeoutMs)
        WorkerVT-->>VT: Completed(Response) | TimedOut (504) | Failed (500)
        VT->>Peer: 3. writeResponse (Fixed Content-Length or chunked Body.Stream)
    end
```

### 1. What Runs on the XNIO Selector Thread (`makeHttpHandler`, `lines 508-581`)

On the XNIO selector thread, Weft performs **zero blocking I/O and zero body reads**:
- First, it checks whether `wsRouter` is non-empty, method is `"GET"`, and `Upgrade` equals `"websocket"` (`lines 514-519`). If `WebSocket.matchRoute(rawPath, wsRouter)` matches, it validates two RFC 6455 / browser security invariants *before* completing the `101` handshake:
  1. `hasUpgradeConnectionToken(flixHeaders)` (`lines 489-493`): scans all `Connection` header lines for a comma-separated `"upgrade"` token, rejecting malformed upgrades with `400`.
  2. `WebSocket.isOriginAllowed` (`line 527`): enforces `wsAllowedOrigins` (or same-origin `Origin == Host`), rejecting Cross-Site WebSocket Hijacking attempts with `403` before a socket ever opens!
- For every HTTP request, `if (exchange.isInIoThread())` calls `exchange.dispatch(vExec, new Runnable { def $run ... })` (`lines 550-565`). Notice `exchange.dispatch` simultaneously marks the exchange "dispatched" inside Undertow (preventing Undertow from auto-ending the exchange when `handleRequest` returns!) and schedules `processExchange` onto a fresh virtual thread on `vExec`.

### 2. Full Control Flow & The Double Safety Net in `processExchange` (`lines 583-684`)

Read `processExchange` carefully—it contains **two nested fault boundaries** and **protocol-aware connection teardown** on every error branch:

```flix
def processExchange(...): Unit \ IO =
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
                        // Logs warning, returns 504 Gateway Timeout (+ setPersistent(false) & Connection: close on HTTP/1.1)
                        ...
                    case TimedOutcome.Failed(errMsg) =>
                        // Safety Net #1: Unhandled exception inside app(req)
                        logServerError(logErrors, "500 Internal Server Error on ${Request.method(req)} ${Request.path(req)}: ${errMsg}");
                        let bodyMsg = if (exposeInternalErrors)
                            "Internal Server Error: ${errMsg}"
                        else
                            "Internal Server Error";
                        let fallback = Response.text(bodyMsg)
                            |> Response.withStatus(Status.internalServerError());
                        writeResponse(req, fallback, logErrors, exchange)
                }
            case Err(ReadError.TooLarge(limitMsg)) => // 413 Payload Too Large (+ Connection: close on HTTP/1.1)
            case Err(ReadError.ReadTimeout)        => // 408 Request Timeout   (+ Connection: close on HTTP/1.1)
            case Err(ReadError.ReadFailed(msg))    => // 400 Bad Request       (honors exposeInternalErrors!)
        }
    } catch {
        case ex: Throwable =>
            // Safety Net #2: Pre-commit vs. Post-commit server/IO crash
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
```

Why **two** safety nets?
1. **Safety Net #1 (`TimedOutcome.Failed(errMsg)`, `lines 617-625`):** Catches any uncaught Java `RuntimeException`, `Error`, or `Throwable` thrown inside `dispatchApp(req, streamOpt)` while knowing the exact parsed `Request.method(req)` and `Request.path(req)` for logging, formatting `ex` safely via `formatThrowable` (`lines 79-87`, which handles `null` messages cleanly as `"<SimpleClassName>"` rather than `"NullPointerException: null"`!), and redacting `bodyMsg` to `"Internal Server Error"` whenever `exposeInternalErrors` is `false`.
2. **Safety Net #2 (`catch case ex: Throwable`, `lines 665-683`):** Protects the server infrastructure itself (e.g., if `writeResponse` throws an `IOException` because the client slammed its laptop lid mid-write). Crucially, it checks **`if (not exchange.isResponseStarted())`**:
   - **Pre-commit** (`isResponseStarted() == false`): HTTP status and headers have not left Undertow's buffer yet, so Weft can still write a valid `500 Internal Server Error` response.
   - **Post-commit** (`isResponseStarted() == true`): status/headers are already on the wire—writing a `500` body on top of half-sent `200` headers would corrupt the framing stream, so Weft immediately closes `exchange.getConnection().close()`.

---

## 4. Dissecting `readRequestWithTimeout` & `readBoundedChannel`

Earlier we saw `startInternal` set `UndertowOptions.MAX_ENTITY_SIZE` to `-1i64`. Why? Because when an incoming chunked upload breaches Undertow's built-in `MAX_ENTITY_SIZE`, Undertow aborts the channel with an exception that drops the TCP connection (`ERR_CONNECTION_RESET`) instead of returning a clean HTTP `413 Payload Too Large` response!

By taking full ownership of request assembly in `readRequestWithTimeout` (`Server.flix:686-755`) and `readBoundedChannel` (`Server.flix:773-837`), Weft builds the Flix `Request` cleanly and neutralizes three distinct network attacks.

### Step 1: Assembling `Request` Without Reverse-DNS Stalls (`readRequestWithTimeout`, `lines 686-755`)

Trace lines 692–754 of `src/Weft/Server.flix`:
- **Query & Cookie hydration:** Concatenating `"${rawPath}?${rawQueryObj}"` into `Request.make(method, fullRawPath)` populates `path`, `rawQuery`, `queryMap`, and `queryAll` in one pass. Piping `|> Request.withHeaders(flixHeaders)` (where `readHeaders` at `lines 839-860` walks Undertow's `HeaderMap` and inner `HeaderValues` iterators via `Headers.add`) automatically parses all `Cookie` headers into `Request.cookies`!
- **Zero-DNS peer IP extraction (`extractRemoteIp`, `lines 757-771`):** Notice `extractRemoteIp` calls `src.getAddress().getHostAddress()` first and only falls back to `src.getHostString()` (never `getHostName()`, which can trigger a blocking 5-second reverse-DNS lookup on every request!).
- **Zero-byte `Content-Length` pre-check (`lines 705-721`):** Parses `Content-Length` (`Int64.fromString`, falling back to `exchange.getRequestContentLength()`). If `maxBodyBytes > 0` and `cl > Int32.toInt64(maxBodyBytes)`, it immediately returns `Err(ReadError.TooLarge(...))` (`413`) **without reading a single byte off the socket**.
- **Streaming route bypass (`lines 726-739`):** Computes `hasBody` (`hasTransferEnc or (not exchange.isRequestComplete()) or cl > 0i64`). If `hasBody` is true and `matchesStreamPrefix(streamPrefixes, rawPath)` holds, it calls `exchange.startBlocking()` and returns `Ok((baseReq, Some(exchange.getInputStream())))` with **zero heap buffering** (Chapter 04).

### Step 2: Verbatim Dissection of `readBoundedChannel` (`Server.flix:773-837`)

Now study every branch of `readBoundedChannel`—especially lines `795-817`:

```flix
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
```

Four subtle systems engineering details live inside that loop:
1. **Total wall-clock `nanoTime()` subtraction vs. Slow-POST:** Per-read idle socket timeouts (`SO_TIMEOUT = 15s`) are defeated by dripping **1 byte every 10 seconds**—each byte resets the idle timer forever. `readBoundedChannel` captures `startNanos = System.nanoTime()` once before `loop(0i64)` and computes `System.nanoTime() - startNanos` (wraparound-safe signed two's-complement difference!), capping the *entire* body read to `15,000ms` total.
2. **Ceiling division on `remMs` (`(remNanos + 999999i64) / 1000000i64`):** `StreamSourceChannel.awaitReadable(time, MILLISECONDS)` only accepts integer milliseconds (`0` means return immediately or wait differently depending on XNIO provider!). Rounding sub-millisecond remainders (e.g. `400,000ns`) *up* to `1ms` prevents a tight CPU spin-loop during the final millisecond before deadline expiry.
3. **Why the post-`awaitReadable` second `ch.read(buf)` (`n2`) is critical (`lines 799-816`):** Imagine a test or mobile client whose final body packet arrives at `t = 14.998s` (`2ms` *before* the `15.000s` deadline). XNIO wakes the parked virtual thread from `awaitReadable`, **but under heavy CPU load the `ForkJoinPool` carrier thread schedules that virtual thread `4ms` later at `t = 15.002s`!** If the code checked `elapsedAfter >= limitNanos` immediately after `awaitReadable` returned, it would falsely throw `408 Request Timeout` even though the complete body bytes were already sitting in the kernel socket buffer! Performing one non-blocking `n2 = ch.read(buf)` *before* checking `elapsedAfter >= limitNanos` drains any bytes that arrived in time (including EOF `n2 < 0`) and only returns `ReadTimeout` if `n2 == 0` *and* `elapsedAfter >= limitNanos`.
4. **Closing HTTP/1.1 keep-alive sockets after `413` / `408` / `504` (`lines 605-653`):** Whenever a request aborts early with unconsumed body bytes still in flight on an HTTP/1.1 persistent connection (`not isHttp2`), leaving `keep-alive` enabled would cause Undertow's parser to read byte `maxBodyBytes + 1` of the rejected upload as the `GET /...` request line of a smuggled second request! Calling `exchange.setPersistent(false)` and setting `Connection: close` forces a clean TCP close after flushing the error response.

---

## 5. `runWithTimeout` & `writeResponse`: Cancellation, `HEAD` & Truncation Safety

### Verbatim Dissection of `runWithTimeout` (`Server.flix:396-448`)

```flix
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
```

Study three crucial synchronization invariants in `runWithTimeout`:
1. **Happens-before memory visibility without extra locks:** The worker writes `Ref.put(Some(out), resultRef)` *before* `latch.countDown()`, and the parent reads `Ref.get(resultRef)` *after* `latch.await(...)` returns `true`. Under the Java Memory Model (`java.util.concurrent.CountDownLatch`), `countDown()` happens-before `await()` returns, guaranteeing visibility of `resultRef` across virtual/carrier threads without allocating a lock!
2. **Why `onTimeout()` closes `streamOpt` alongside `fut.cancel(true)`:** `fut.cancel(true)` sends `Thread.interrupt()` to the worker virtual thread, which unblocks JDBC queries, `Semaphore.tryAcquire`, and `HttpClient` calls. However, if a streaming upload route (`startStreaming`) is parked inside Undertow's `InputStream.read()` waiting on a stalled client socket, closing `inStream.close()` inside `onTimeout()` (`Server.flix:598-601`) guarantees `stream.read(...)` immediately wakes with an `IOException` instead of lingering!
3. **Why `latch.await(50i64, TimeUnit.MILLISECONDS)` waits up to 50ms after `fut.cancel(true)` (`line 446`):** The moment `fut.cancel(true)` interrupts a handler inside `Db.transaction`, the worker thread needs a few hundred microseconds to execute `ROLLBACK` and return its pooled JDBC connection to `ConnectionPool`—and must stop touching Undertow's `exchange` streams before the parent virtual thread writes the `504 Gateway Timeout` response onto `exchange`! If the worker unwinds in `0.4ms`, `latch.countDown()` wakes that 50ms wait immediately in `0.4ms`; if the worker is genuinely stuck in a pure CPU loop, the parent caps the grace wait at `50ms` and sends `504` on schedule.

### Verbatim Dissection of `writeResponse` (`Server.flix:891-951`)

Now inspect every detail of how `writeResponse` serializes a Flix `Response` onto Undertow's `HttpServerExchange`:

```flix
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
```

Trace three RFC 9110 framing invariants in `writeResponse`:
1. **Multi-value `Set-Cookie` preservation & ASCII header validation via `HttpString.tryFromString` (`lines 895-903`):** `Headers.toList(Response.headers(res))` expands multi-value keys like `"Set-Cookie"` into separate `("Set-Cookie", cookie1) :: ("Set-Cookie", cookie2) :: Nil` pairs. Undertow represents wire header names as `io.undertow.util.HttpString` (pre-encoded US-ASCII byte tokens); calling `HttpString.tryFromString(k)` guarded by `not Objects.isNull(hs)` safely skips any invalid empty/non-token header name rather than throwing `IllegalArgumentException` mid-response, while `respHeaders.add(hs, v)` (never `put`, which overwrites prior values!) emits distinct `Set-Cookie` lines on HTTP/1.1 and distinct `set-cookie` header fields on HTTP/2 HPACK.
2. **Why `noBodyStatus` (`204`, `304`, `HEAD`) calls `endExchange()` *without* `writeEmptyResponse` (`lines 904-909`):** Look closely! `writeEmptyResponse` (`lines 865-869`) calls `exchange.setResponseContentLength(0i64)`. If a `HEAD /static/video.mp4` request ran `Router.toApp`'s `HeadFallback` (`Router.flix:338-349`) or `StaticFiles.serveFileStream` (`StaticFiles.flix:238-244`), `Response.headers(res)` **already carries `Content-Length: 104857600`** (telling `curl -I` or download managers the exact byte size of the `GET` resource!) while suppressing body bytes. Calling `endExchange()` directly in `if (noBodyStatus)` preserves that `Content-Length` header verbatim instead of clobbering it to `0`—and avoids emitting an illegal `Content-Length: 0` on `204 No Content` or `304 Not Modified`!
3. **Defeating the `0\r\n\r\n` truncation lie on `Body.Stream` crashes (`lines 912-934`):** Leaving `Content-Length` unset on `Body.Stream` switches HTTP/1.1 to `Transfer-Encoding: chunked` (and HTTP/2 to streamed `DATA` frames). If `streamFn(writer)` crashes *after* flushing `200 OK` and the first 64 KiB of CSV/file data, calling `out.close()` or `exchange.endExchange()` would emit a syntactically valid terminating **`0\r\n\r\n`** EOF chunk—tricking browsers, `curl`, and CDNs into caching a half-written file as complete! Catching `Throwable`, calling `exchange.getConnection().close()`, and skipping `endExchange()` drops the TCP stream (or sends an HTTP/2 `RST_STREAM`) so every client detects `Premature EOF` immediately.

---

## 6. Idempotent Graceful Drain & The `JulLogger` Garbage-Collection Trap

Open [`src/Weft/Server.flix`](../src/Weft/Server.flix) (`lines 331-386`) and [`src/Weft/ServerHandle.flix`](../src/Weft/ServerHandle.flix) (`lines 71-99`) to see how a production server drains cleanly on `SIGTERM` or `Ctrl+C`.

### 1. Race-Free `awaitShutdown` & Reverse-Dependency Drain

Look at `awaitShutdown` (`Server.flix:331-361`):

```flix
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
```

Why both `Runtime.addShutdownHook` *and* `catch (InterruptedException)` gated by `ran.compareAndSet(false, true)`?
- When Kubernetes sends `SIGTERM` to PID 1 (or a user hits `Ctrl+C`), the JVM starts registered shutdown-hook threads (`hookThread`), which runs `runOnce()` and then counts down `latch` so `main` exits *after* graceful teardown completes (rather than `main` exiting early while hooks are mid-flight!).
- If an embedding host instead interrupts the thread blocked inside `Server.serve` (`InterruptedException`), it removes `hookThread` (ignoring `IllegalStateException` if JVM shutdown already started!) and calls `runOnce()`. Because `AtomicBoolean.compareAndSet(false, true)` wins at most once, `ServerHandle.stop` and `onShutdown` hooks **never execute twice** even if `Thread.interrupt()` and `SIGTERM` fire in the same microsecond!

Inside `shutdownGracefully` (`Server.flix:368-386`) → `ServerHandle.stop` (`ServerHandle.flix:71-99`), teardown runs in strict **reverse-dependency order**:
1. `r#graceful.shutdown()`: Immediately closes the admission gate—new HTTP requests receive `503 Service Unavailable`, while already-dispatched virtual threads continue running their SQL transactions.
2. `r#graceful.awaitShutdown(Int32.toInt64(delaySeconds) * 1000i64)`: Waits up to `shutdownGraceSeconds` (`5s`) for active exchanges to hit zero.
3. `r#server.stop()` and `r#executor.shutdown()`: Unbinds Undertow TCP listeners and closes `vExec`.
4. `List.forEach` over `onShutdown`: Runs `WorkerHandle.stop`, `Postgres.close`, `Redis.close`, etc. *only after* HTTP traffic has drained completely, isolating each hook in its own `try/catch` so a failure in hook #1 never skips hook #2.

### 2. The `silencedLoggers` Reachability Fence (`ServerHandle.flix:23, 93`)

> [!WARNING]
> **Why `ServerHandle.stop` Sums Logger Name Lengths—Never Delete Line 93!**
> Open [`src/Weft/ServerHandle.flix`](../src/Weft/ServerHandle.flix) and look at line 23 and line 93:
> ```flix
> // Field in ServerHandle (`line 23`):
> silencedLoggers = List[JulLogger]
>
> // Inside ServerHandle.stop (`line 93`):
> let _ = List.foldLeft((acc, l) -> acc + String.length(l.getName()), 0, r#silencedLoggers);
> ```
> To an uninitiated reader, summing `String.length(l.getName())` and discarding the integer right before `r#executor.shutdown()` looks like dead debug code.
>
> Here is the notorious JDK trap it defeats: **`java.util.logging.LogManager` stores `Logger` instances internally inside `WeakReference<Logger>` entries!** When `Server.silenceRoutineServerLogs` (`Server.flix:56-73`) calls `JulLogger.getLogger("org.xnio")` and sets its level to `WARNING`, if no live object holds a strong reference to that `JulLogger` instance, **the next young-generation GC cycle collects the `Logger`!** Moments later, when XNIO logs a connection event and calls `Logger.getLogger("org.xnio")`, `LogManager` sees a cleared `WeakReference`, creates a *fresh* `Logger` reset back to `Level.INFO`, and floods `stderr` with JBoss/XNIO noise!
>
> Worse still, under aggressive HotSpot C2 escape/liveness analysis, an unread record field (`r#silencedLoggers`) can become unreachable before `server.stop()` finishes logging its teardown messages unless a live read occurs after `r#server.stop()`. Folding `l.getName()` on line 93 acts as an explicit **JVM GC reachability fence** keeping all eight `JulLogger` instances strongly reachable until the exact millisecond Undertow finishes stopping. Leave that line right where it is!

With core HTTP/1.1 and HTTP/2 server mechanics completely demystified, Chapter 04 examines the four heavy-payload engines layered onto this edge: zero-buffer streaming uploads (`RequestStream`), binary KMP `Multipart` parsing, `StaticFiles` + 64-bit `ByteRange` seeking + `Compression`, and zero-`keytool` ASN.1 DER hot-reloading TLS (`TlsLoader`).

---

[← Previous: Chapter 02](02-speaking-jvm-from-flix.md) · [Table of Contents](README.md) · [Next: Chapter 04 →](04-streaming-multipart-static-and-hot-tls.md)
