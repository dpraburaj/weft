[← Previous: Chapter 04](04-streaming-multipart-static-and-hot-tls.md) · [Table of Contents](README.md) · [Next: Chapter 06 →](06-effect-accumulating-radix-router.md)

*Part I · Bedrock · Chapter 05*

# Real-Time Protocols: WebSocket Actor Trampolines, Typed `PubSub` & Server-Sent Events

> *Request-response HTTP is forgiving because each exchange is born, runs on one thread, and dies. Real-time sockets stay alive across minutes of concurrent broadcasts, out-of-order network callbacks, and unannounced TCP disconnects—where one forgotten `.free()` or one missed queue re-check leaks a server to death.*

When applications need live updates—order status tickers, collaborative cursors, chat rooms, live job-progress logs—Weft provides three composable primitives:

1. **RFC 6455 WebSockets ([`src/Weft/WebSocket.flix`](../src/Weft/WebSocket.flix) & [`src/Weft/Internal/UndertowWs.flix`](../src/Weft/Internal/UndertowWs.flix))** for full-duplex bidirectional messaging.
2. **Codec-typed Publish/Subscribe ([`src/Weft/PubSub.flix`](../src/Weft/PubSub.flix) & [`src/Weft/Redis/Adapters.flix`](../src/Weft/Redis/Adapters.flix))** for zero-IO pure testing, single-node lock-free fan-out, and multi-node Redis `PUBLISH` distribution.
3. **WHATWG Server-Sent Events ([`src/Weft/SseEvent.flix`](../src/Weft/SseEvent.flix) & [`src/Weft/Response.flix`](../src/Weft/Response.flix))** for lightweight unidirectional server push that multiplexes natively over HTTP/2 and pairs seamlessly with HTMX's SSE extension.

Under the hood, bridging Undertow's callback-driven XNIO WebSocket channels onto Flix functions and JDK 21 virtual threads required solving five subtle concurrency, security, and off-heap memory problems. We are going to read every module from top to bottom so you own every lock, atomic flag, buffer release, and wire newline.

---

## 1. WebSocket Routing & Cross-Site WebSocket Hijacking (CSWSH) Defense

Open [`src/Weft/WebSocket.flix`](../src/Weft/WebSocket.flix) (`331` lines) alongside `Server.makeHttpHandler` (`src/Weft/Server.flix:495-581`).

### The Pure Value Surface (`WebSocket`, `WsMessage`, `WsSession`, `WsHandler`)

Notice first that `Weft.WebSocket` contains **zero Undertow imports** (`WebSocket.flix:1-11`). Every Undertow and XNIO class is quarantined inside `Weft.Internal.UndertowWs`, while public application code interacts purely with four algebraic data types (`WebSocket.flix:17-61`):

```flix
pub enum WebSocket {
    case WebSocket(List[(String, List[WsSeg], WsHandler)])
}

pub enum WsMessage with Eq, ToString {
    case Text(String)
    case Binary(Vector[Int8])
    case Close(Int32, String)
}

pub enum WsSession {
    case WsSession({
        path        = String,
        params      = Map[String, String],
        queryParams = Map[String, String],
        headers     = Headers,
        sendTextFn  = String -> Unit \ IO,
        sendBinFn   = Vector[Int8] -> Unit \ IO,
        closeFn     = (Int32, String) -> Unit \ IO
    })
}

pub enum WsHandler {
    case WsHandler({
        onOpen    = WsSession -> Unit \ IO,
        onMessage = (WsSession, WsMessage) -> Unit \ IO,
        onClose   = (WsSession, Int32, String) -> Unit \ IO
    })
}
```

Making `WsSession` a plain record of immutable handshake metadata (`path`, `params`, `queryParams`, `headers`) plus three outbound action closures (`sendTextFn`, `sendBinFn`, `closeFn`) buys two immediate architectural wins:
- Application handlers read path parameters (`WebSocket.param("roomId", s)`), query parameters (`WebSocket.queryParam("cursor", s)`), and upgrade headers (`WebSocket.header("Cookie", s)`) with the exact same ergonomic vocabulary as `Weft.Request`.
- In-memory tests can construct a real `WsSession` backed by `Global` `Ref` list accumulators (`WebSocket.testExchange`, Section 3) without mocking Java interfaces or opening a socket.

WebSocket path routing (`WebSocket.route`, `matchRoute`, `compilePattern`, and `matchSegs` at `WebSocket.flix:155-160, 257-269, 308-329`) compiles normalized route patterns into `List[WsSeg]` segments supporting `:param` extraction and trailing `*wildcard` capture (`"/ws/rooms/:roomId"` or `"/ws/files/*path"`). When an HTTP request arrives at Undertow (`Server.flix:510-521`), `Server.makeHttpHandler` checks whether `wsRouter` is non-empty, the method is `GET`, `Upgrade` equals `"websocket"` (case-insensitive), and `WebSocket.matchRoute(rawPath, wsRouter)` returns `Some((wsHandler, wsParams))`.

### Why Browser `Origin` Validation Before `101` Is Non-Negotiable

Here is a browser security quirk that catches seasoned backend engineers off guard: **the browser's Same-Origin Policy and CORS preflight rules do NOT apply to `new WebSocket("wss://bank.example.com/ws")`!**

If a user is logged into `bank.example.com` with a session cookie (`SameSite=Lax` on top-level/same-site subdomains or `SameSite=None`), a malicious tab at `https://evil.example` can execute `new WebSocket("wss://bank.example.com/ws")`. Without firing an `OPTIONS` preflight, the browser attaches `Cookie: weft_session=...` directly to the `GET` upgrade request and—if the server replies `101 Switching Protocols`—hands full bidirectional read/write socket access straight to `evil.example`'s JavaScript!

Because standard browser `new WebSocket(url)` calls cannot attach custom `X-CSRF-Token` headers, **validating the `Origin` header before completing the HTTP `101` handshake is your primary defense against Cross-Site WebSocket Hijacking (CSWSH)**.

Trace the exact two-step gate in `Server.flix:522-532`:
1. `hasUpgradeConnectionToken(flixHeaders)` (`Server.flix:488-493`) splits every `Connection` header line on `","` and verifies that `"upgrade"` is present (`Connection: keep-alive, Upgrade`), rejecting malformed handshakes with `400 Bad Request`.
2. `WebSocket.isOriginAllowed(wsAllowedOrigins, Headers.get("Host", flixHeaders), Headers.get("Origin", flixHeaders))` runs *before* `Handlers.websocket(cb).handleRequest(exchange)` is ever invoked, rejecting disallowed origins with `403 Forbidden`.

### Verbatim Walkthrough: `isOriginAllowed` & IPv6-Safe Authority Parsing (`WebSocket.flix:175-252`)

Read every line of `isOriginAllowed`, `defaultPortForScheme`, `extractOriginAuthority`, and `parseHostAuthority` (`WebSocket.flix:175-252`):

```flix
pub def isOriginAllowed(
    allowedOriginsOpt: Option[List[String]],
    hostHeaderOpt: Option[String],
    originHeaderOpt: Option[String]
): Bool =
    match originHeaderOpt {
        case None => true
        case Some(rawOrigin) =>
            let origin = String.trim(rawOrigin);
            if (String.isEmpty(origin) or String.toLowerCase(origin) == "null")
                false
            else
                match allowedOriginsOpt {
                    case Some(allowed) =>
                        let lowOrigin = String.toLowerCase(origin);
                        List.exists(entry -> {
                            let clean = String.toLowerCase(String.trim(entry));
                            clean == "*" or clean == lowOrigin
                        }, allowed)
                    case None =>
                        match (extractOriginAuthority(origin), hostHeaderOpt) {
                            case (Some((origScheme, origHost, origPortOpt)), Some(rawHost)) =>
                                match parseHostAuthority(String.trim(rawHost), origScheme) {
                                    case Some((reqHost, reqPort)) =>
                                        let origPort = Option.getWithDefault(defaultPortForScheme(origScheme), origPortOpt);
                                        origHost == reqHost and origPort == reqPort
                                    case None => false
                                }
                            case _ => false
                        }
                }
    }

def defaultPortForScheme(scheme: String): Int32 =
    if (scheme == "https" or scheme == "wss") 443 else 80

def extractOriginAuthority(origin: String): Option[(String, String, Option[Int32])] =
    try {
        unsafe IO {
            let u = URI.create(origin);
            let schemeObj = u.getScheme();
            let hostObj = u.getHost();
            if (Objects.isNull(schemeObj) or Objects.isNull(hostObj))
                None
            else {
                let scheme = String.toLowerCase(schemeObj);
                if (scheme != "http" and scheme != "https" and scheme != "ws" and scheme != "wss")
                    None
                else {
                    let host = String.toLowerCase(hostObj);
                    let p = u.getPort();
                    Some((scheme, host, if (p > 0) Some(p) else None))
                }
            }
        }
    } catch {
        case _: Exception => None
    }

def parseHostAuthority(hostHdr: String, scheme: String): Option[(String, Int32)] =
    if (String.isEmpty(hostHdr))
        None
    else
        try {
            unsafe IO {
                let u = URI.create("${scheme}://${hostHdr}");
                let hostObj = u.getHost();
                if (Objects.isNull(hostObj) or String.isEmpty(hostObj))
                    None
                else {
                    let p = u.getPort();
                    let effPort = if (p > 0) p else defaultPortForScheme(scheme);
                    Some((String.toLowerCase(hostObj), effPort))
                }
            }
        } catch {
            case _: Exception => None
        }
```

Four engineering details in those 78 lines deserve close study:

1. **Why `None` for `Origin` returns `true`, whereas `Origin: null` returns `false`:**
   Browsers *always* send an `Origin` header on WebSocket handshakes. Sandboxed `<iframe sandbox>` elements, `data:` URLs, and local `file://` pages send the literal four-character string `Origin: null`—and an attacker can trivially host malicious JavaScript inside a sandboxed iframe to force `Origin: null`! Hence `String.toLowerCase(origin) == "null"` is unconditionally rejected (`false`), while non-browser CLI/backend clients (`websocat`, `curl`, Go/Rust/Java microservices) that omit `Origin` entirely (`None`) do not carry a victim's browser cookie jar and remain allowed.
2. **Why `parseHostAuthority` synthesizes `"${scheme}://${hostHdr}"` for `java.net.URI` instead of splitting on `":"`:**
   Suppose you are testing or running over IPv6 loopback: `Origin: http://[::1]:8080` and `Host: [::1]:8080`. A naive `String.splitOn({substr = ":"}, hostHdr)` shatters `"[::1]:8080"` into four pieces! By prepending `"${scheme}://"` onto `hostHdr` and feeding it to RFC 2396/3986 `URI.create`, `u.getHost()` returns `"[::1]"` and `u.getPort()` returns `8080` on *both* `Origin` and `Host`—while rejecting malformed authority syntax like `Host: bank.com:badport`, `Host: bank.com:80:90`, or `Host: [::1` (where `u.getHost()` is `null` or `URI.create` throws `IllegalArgumentException`) and isolating the authority host cleanly.
3. **Effective Port Normalization Across Implicit & Explicit Ports:**
   If a reverse proxy or client sends `Origin: https://app.example.com:443` alongside `Host: app.example.com` (where `u.getPort()` returns `-1`), `defaultPortForScheme("https")` resolves both `origPort` and `effPort` to `443`, while `Origin: http://app.example.com:8080` against `Host: app.example.com` (`8080 != 80`) is strictly rejected.
4. **Scheme Whitelist (`http`, `https`, `ws`, `wss`):**
   `extractOriginAuthority` rejects exotic schemes (`chrome-extension://`, `ftp://`, `javascript:`) under the default same-origin policy; cross-origin deployments (`https://ui.example.com` talking to `wss://ws.example.com`) opt in explicitly via `cfg |> ServerConfig.withWsAllowedOrigins("https://ui.example.com" :: Nil)`.

---

## 2. Line-by-Line Inside `UndertowWs.flix`: The Per-Socket Actor Trampoline

Once `isOriginAllowed` passes, Undertow performs the RFC 6455 `Sec-WebSocket-Accept` handshake and invokes `UndertowWs.makeWsConnectCallback` ([`src/Weft/Internal/UndertowWs.flix:90-230`](../src/Weft/Internal/UndertowWs.flix)).

Here we confront four unforgiving concurrency realities of raw NIO WebSockets:
1. **XNIO selector threads must never block:** Undertow fires `onFullTextMessage`, `onFullBinaryMessage`, `onCloseMessage`, and `onError` directly on non-blocking XNIO I/O threads. Executing a 5 ms Postgres query or taking a contended lock on an I/O thread stalls hundreds of unrelated sockets sharing that selector.
2. **Naive virtual-thread-per-frame destroys FIFO ordering:** If you simply spawned `vExec.submit(() -> invokeMessage(...))` on each incoming frame, a client pipelining `HTTP Upgrade` + `Frame 1` + `Frame 2` in one TCP burst could watch **`Frame 2` execute before `Frame 1`—or `Frame 1` execute before `onOpen` finishes registering the socket's `PubSub` subscription!**
3. **Clients disconnect three different ways (sometimes simultaneously):** Clean peer shutdown fires `onCloseMessage` (`0x8` close frame); mid-stream protocol/reset faults fire `onError` *and then* XNIO's `channel.addCloseTask`; silent network drops (closing a laptop lid) never send a `0x8` frame at all and *only* fire `channel.addCloseTask` when TCP keep-alive or a write fails!
4. **Concurrent outbound broadcasts interleave frames:** Twenty virtual threads publishing to a chat room will call `WebSocket.sendText(msg, session)` on the same recipient `WebSocketChannel` at the exact same microsecond.

`UndertowWs.flix` solves inbound ordering with a **lock-free per-connection actor mailbox** (`eventQueue` + `draining`) and solves outbound broadcasts with a **per-connection `sendLock` + 10-second `CountDownLatch` slow-consumer cutout**:

```mermaid
sequenceDiagram
    participant XNIO as "XNIO Selector Thread"
    participant Q as "eventQueue (ConcurrentLinkedQueue) + draining (AtomicBoolean)"
    participant VT as "Virtual Thread Pool (vExec)"
    participant Handler as "User WsHandler (onOpen / onMessage / onClose)"

    XNIO->>Q: "1. enqueueEvent('onOpen') BEFORE channel.resumeReceives()"
    XNIO->>VT: "draining.CAS(false -> true) -> vExec.submit(drainLoop)"
    XNIO->>XNIO: "2. set(listener) & channel.resumeReceives()"
    VT->>Handler: "Runs onOpen(session)"
    XNIO->>Q: "Binary frame -> mergeBuffers, copy to Vector[Int8], pooled.free(), offer()"
    XNIO->>Q: "draining.CAS(false -> true) is false -> returns to selector in ~50ns"
    VT->>Handler: "Polls & runs Frame 1 strictly after onOpen"
    Note over Q,VT: "poll() == null -> draining.set(false) -> RE-CHECK not eventQueue.isEmpty()"
    XNIO->>Q: "TCP drop -> closedFired.CAS(false -> true) -> enqueueEvent('onClose', 1006)"
    VT->>Handler: "Runs onClose(session, 1006, 'Connection closed') exactly ONCE"
```

Let's dissect each region of `UndertowWs.flix` line by line.

### Part A: Per-Connection State & The Trampoline Drain Loop (`UndertowWs.flix:101-150`)

When a socket connects, `onConnect` allocates four connection-scoped Java concurrency primitives (`lines 102-105`):

```flix
let sendLock = new ReentrantLock();
let closedFired = new AtomicBoolean(false);
let eventQueue: ConcurrentLinkedQueue[JObject] = new ConcurrentLinkedQueue();
let draining = new AtomicBoolean(false);
```

Why `ConcurrentLinkedQueue[JObject]` with `unchecked_cast(item as JObject)`? Because Flix compiles tuple values `(String, Unit -> Unit \ IO)` into heap `Object` references at runtime, while Java's generic `ConcurrentLinkedQueue` erases its element parameter to `java.lang.Object`. Casting the `(label, action)` pair to `JObject` on `offer` (`line 148`) and back to `(String, Unit -> Unit \ IO)` after `poll` (`lines 113, 118`) avoids allocating an extra wrapper box around every WebSocket event.

Now inspect `scheduleDrain` and `drainLoop` (`UndertowWs.flix:107-144`) verbatim:

```flix
def scheduleDrain(): Unit \ IO =
    if (draining.compareAndSet(false, true)) {
        try {
            let _ = vExec.submit(new Runnable {
                def $run(_r: Runnable): Unit \ IO = {
                    def drainLoop(): Unit \ IO = {
                        let raw = eventQueue.poll();
                        if (Objects.isNull(raw)) {
                            draining.set(false);
                            if (not eventQueue.isEmpty()) scheduleDrain() else ()
                        } else {
                            let task: (String, Unit -> Unit \ IO) = unchecked_cast(raw as (String, Unit -> Unit \ IO));
                            let (label, action) = task;
                            try {
                                action()
                            } catch {
                                case ex: Throwable =>
                                    logWsWarn(logErrors, "WebSocket ${label} error on ${reqPath}: ${Server.formatThrowable(ex)}")
                            };
                            drainLoop()
                        }
                    };
                    try {
                        drainLoop()
                    } catch {
                        case ex: Throwable =>
                            draining.set(false);
                            logWsWarn(logErrors, "WebSocket dispatcher failure on ${reqPath}: ${Server.formatThrowable(ex)}")
                    }
                }
            });
            ()
        } catch {
            case ex: Throwable =>
                draining.set(false);
                logWsWarn(logErrors, "WebSocket failed to schedule dispatcher on ${reqPath}: ${Server.formatThrowable(ex)}")
        }
    } else ();
```

Every `try/catch` and atomic write here closes a real failure mode:
1. **The Lost-Wakeup Race Fence (`lines 114-116`):**
   Suppose Consumer VT polls `eventQueue.poll()` and receives `null` at *t* = 0. At *t* = 1 ns—*before* Consumer VT executes `draining.set(false)`—Producer XNIO calls `eventQueue.offer(item)` and calls `draining.compareAndSet(false, true)`. That CAS returns `false` because `draining` is still `true`, so Producer XNIO returns to the selector assuming Consumer VT will drain `item`. At *t* = 2 ns, Consumer VT executes `draining.set(false)`.
   If Consumer VT simply returned right there, `item` would sit in `eventQueue` forever with `draining == false`! Because `eventQueue.offer` (volatile node write) happens-before `draining.compareAndSet` in Producer, and `draining.set(false)` (volatile write) happens-before `eventQueue.isEmpty()` (volatile head read) in Consumer, the Java Memory Model guarantees sequentially consistent visibility: **either Producer's CAS sees `false` and spawns a new virtual thread, or Consumer's post-`set(false)` check sees `not eventQueue.isEmpty()` and calls `scheduleDrain()` itself!**
2. **Handler Exception Isolation (`lines 120-126`) & Tail-Recursive Drain:**
   If a user's `onMessage` throws an unhandled exception on malformed input, `catch { case ex: Throwable => logWsWarn(...) }` logs the warning and immediately tail-calls `drainLoop()`—so one bad message never wedges the actor (`draining` stuck `true`) or orphans the later `onClose` cleanup hook!
3. **Executor Shutdown Safety (`lines 139-143`):**
   During graceful server shutdown, `vExec.submit(...)` can throw `RejectedExecutionException`. Catching `Throwable` around `vExec.submit` resets `draining.set(false)` cleanly and logs via `weft.server` rather than crashing the XNIO thread.

### Part B: Pre-Resume `onOpen` Ordering, Off-Heap `pooled.free()`, and Close Deduplication (`UndertowWs.flix:168-228`)

Look at the exact setup sequence in the second half of `onConnect`:

```flix
def fireCloseOnce(code: Int32, reason: String): Unit \ IO =
    if (closedFired.compareAndSet(false, true))
        enqueueEvent("onClose", () ->
            WebSocket.invokeClose(session, code, reason, wsHandler)
        )
    else ();

// Enqueue onOpen BEFORE resuming receives so onOpen always runs strictly first
enqueueEvent("onOpen", () ->
    WebSocket.invokeOpen(session, wsHandler)
);
```

1. **Strict `onOpen` Precedence (`lines 176-178` vs `line 228`):**
   XNIO hands `onConnect` a `WebSocketChannel` with read interest **suspended**. By enqueueing `"onOpen"` at `line 176` and calling `channel.resumeReceives()` on the very last line (`line 228`), `"onOpen"` is guaranteed to occupy slot 0 of `eventQueue` before `AbstractReceiveListener` can fire a single `onFullTextMessage`, `onFullBinaryMessage`, or `onCloseMessage`.
2. **Off-Heap Direct Buffer Hygiene in `onFullBinaryMessage` (`lines 190-209`):**

```flix
def onFullBinaryMessage(_l: AbstractReceiveListener, _ch: WebSocketChannel, message: BufferedBinaryMessage): Unit \ IO = {
    let pooled = message.getData();
    let vec = try {
        region rc {
            let merged = WebSockets.mergeBuffers(pooled.getResource());
            let len = merged.remaining();
            let arr: Array[Int8, rc] = Array.repeat(rc, len, 0i8);
            let _ = merged.get(arr);
            pooled.free();
            Array.toVector(arr)
        }
    } catch {
        case ex: Throwable =>
            try { pooled.free() } catch { case _: Throwable => () };
            throw ex
    };
    enqueueEvent("onMessage(binary)", () ->
        WebSocket.invokeMessage(session, WsMessage.Binary(vec), wsHandler)
    )
}
```

> [!WARNING]
> **Why `onFullBinaryMessage` Copies and Calls `pooled.free()` Immediately on the XNIO Thread**
> Undertow assembles multi-fragment binary WebSocket messages into an array of pooled off-heap NIO `ByteBuffer[]` slices (`org.xnio.Pooled<ByteBuffer[]>` from `message.getData()`). Two subtle traps await anyone modifying these 20 lines:
> 1. **Multi-buffer frames:** Large binary payloads span *multiple* 16 KiB pooled `ByteBuffer` slabs in `pooled.getResource()`. `WebSockets.mergeBuffers` coalesces all slabs into a single readable `ByteBuffer` before `merged.get(arr)` copies the exact `remaining()` bytes into a Flix `Array[Int8, rc]`.
> 2. **Off-heap OOM:** Direct `ByteBuffer` pool slabs live outside the JVM garbage-collected heap. Returning `pooled` to XNIO synchronously via `pooled.free()` inside *both* the `region rc` success path and `catch { case ex: Throwable => ... }` ensures off-heap slabs return to the XNIO pool in nanoseconds rather than lingering in `eventQueue` while a slow virtual thread waits on Postgres!

3. **Three-Source Close Deduplication (`fireCloseOnce`, `lines 168-173, 210-226`):**
   Look at all three places `fireCloseOnce` is wired:
   - `onCloseMessage` (`lines 210-215`): peer sent a clean RFC 6455 close frame (`cm.getCode()`, null-guarded `cm.getReason()`).
   - `onError` (`lines 216-221`): transport or frame-size violation (`maxMessageBytes` exceeded when `effectiveMax > 0i64`, `lines 180-183`) → logs warning, fires `fireCloseOnce(1011, reason)` (`1011 Internal Error` / unexpected condition), and closes `ch.close()`.
   - `channel.addCloseTask` (`lines 223-226`): XNIO low-level channel close hook → fires `fireCloseOnce(1006, "Connection closed")` (`1006 Abnormal Closure`).
   When a clean close happens, `onCloseMessage` wins `closedFired.compareAndSet(false, true)` with the peer's real close code (e.g., `1000`), and the subsequent `addCloseTask` becomes a no-op. When a laptop lid shuts abruptly, `onCloseMessage` never runs, and `addCloseTask` wins the CAS with `1006`—so `PubSub.unsubscribe` inside your `onClose` handler is **guaranteed to run once and only once on every connection**!

### Part C: `sendSerialized` & The 10-Second Slow-Consumer Cutout (`UndertowWs.flix:37-81`)

Now read `sendSerialized` at the top of `src/Weft/Internal/UndertowWs.flix:37-81`:

```flix
def sendSerialized(
    sendLock: ReentrantLock,
    channel: WebSocketChannel,
    logErrors: Bool,
    reqPath: String,
    label: String,
    closeAfter: Bool,
    dispatch: WebSocketCallback[JVoid] -> Unit \ IO
): Unit \ IO = {
    sendLock.lock();
    try {
        if (not channel.isOpen())
            ()
        else {
            let latch = new CountDownLatch(1);
            let cb = new WebSocketCallback[JVoid] {
                def complete(_this: WebSocketCallback[JVoid], _ch: WebSocketChannel, _ctx: JVoid): Unit \ IO =
                    latch.countDown()
                def onError(_this: WebSocketCallback[JVoid], ch: WebSocketChannel, _ctx: JVoid, err: Throwable): Unit \ IO = {
                    let msg = if (Objects.isNull(err)) "WebSocket send error" else Server.formatThrowable(err);
                    logWsWarn(logErrors, "WebSocket ${label} error on ${reqPath}: ${msg}");
                    try { ch.close() } catch { case _: Throwable => () };
                    latch.countDown()
                }
            };
            dispatch(cb);
            let completed = try {
                latch.await(10i64, TimeUnit.SECONDS)
            } catch {
                case _: InterruptedException =>
                    Thread.currentThread().interrupt();
                    false
            };
            if (closeAfter or not completed) {
                try { channel.close() } catch { case _: Throwable => () }
            } else ()
        };
        sendLock.unlock()
    } catch {
        case ex: Throwable =>
            sendLock.unlock();
            logWsWarn(logErrors, "WebSocket ${label} failure on ${reqPath}: ${Server.formatThrowable(ex)}");
            try { channel.close() } catch { case _: Throwable => () }
    }
}
```

Why doesn't Weft call Undertow's blocking `WebSockets.sendTextBlocking(txt, channel)`?
1. **Unbounded TCP Zero-Window Hang:** If a mobile client enters an elevator with a full TCP receive buffer (advertising `TCP Window = 0`) without sending a `RST` or `FIN`, `sendTextBlocking` blocks indefinitely until the OS TCP retransmission timer gives up (often 15 minutes!). While wedged, `sendLock` would stay locked, piling up every subsequent `PubSub` broadcast thread targeting that socket!
2. **Bounded Async Dispatch + `CountDownLatch(1)`:** Instead, `sendSerialized` acquires `sendLock` (Notice: `java.util.concurrent.locks.ReentrantLock`, *never* JVM `synchronized`, so JDK 21 virtual threads unmount cleanly from carrier OS threads while waiting!), dispatches Undertow's non-blocking `WebSockets.sendText` / `sendBinary` / `sendClose` with a `WebSocketCallback[JVoid]`, and parks the virtual thread on `latch.await(10i64, TimeUnit.SECONDS)`. If XNIO cannot flush the frame within 10 seconds (`not completed`), Weft force-closes `channel.close()` (which triggers `addCloseTask` → `onClose` → `PubSub.unsubscribe`) and releases `sendLock` so the broadcaster moves on immediately!

---

## 3. Zero-Socket In-Memory WebSocket Testing (`WebSocket.testExchange`)

Because `WsSession` abstracts the wire behind `sendTextFn`, `sendBinFn`, and `closeFn`, testing a multi-turn WebSocket protocol requires zero TCP ports and zero `Thread.sleep` flakiness. Look at `WebSocket.testExchange` (`src/Weft/WebSocket.flix:276-304`):

```flix
pub def testExchange(
    ws: WebSocket,
    rawPath: String,
    incoming: List[WsMessage]
): Option[List[WsMessage]] \ IO = {
    let (pathPart, rawQ) = match String.indexOfLeft({substr = "?"}, rawPath) {
        case Some(idx) => (String.sliceLeft({end = idx}, rawPath), String.sliceRight({start = idx + 1}, rawPath))
        case None      => (rawPath, "")
    };
    match matchRoute(pathPart, ws) {
        case None => None
        case Some((wsHandler, paramsMap)) =>
            let sentRef: Ref[List[WsMessage], Global] = unsafe Write[Global] as IO { Ref.fresh(Global, Nil) };
            let sess = makeSession(
                pathPart,
                paramsMap,
                Url.parseQuery(rawQ),
                Headers.empty(),
                txt -> unsafe { Read[Global], Write[Global] } as IO { Ref.transform(xs -> WsMessage.Text(txt) :: xs, sentRef) },
                bs  -> unsafe { Read[Global], Write[Global] } as IO { Ref.transform(xs -> WsMessage.Binary(bs) :: xs, sentRef) },
                (code, reason) -> unsafe { Read[Global], Write[Global] } as IO { Ref.transform(xs -> WsMessage.Close(code, reason) :: xs, sentRef) }
            );
            invokeOpen(sess, wsHandler);
            List.forEach(msg -> invokeMessage(sess, msg, wsHandler), incoming);
            invokeClose(sess, 1000, "Normal closure", wsHandler);
            let sent = unsafe Read[Global] as IO { Ref.get(sentRef) };
            Some(List.reverse(sent))
    }
}
```

Trace what a single call `WebSocket.testExchange(wsRouter, "/ws/rooms/lobby?token=abc", WsMessage.Text("ping") :: Nil)` exercises deterministically in `<0.2 ms`:
1. Splits `rawPath` at `"?"` into `pathPart = "/ws/rooms/lobby"` and `rawQ = "token=abc"`, returning `None` if no WebSocket route matches `pathPart`.
2. Populates `paramsMap` (`Map#{"roomId" => "lobby"}`) via `matchRoute` and `queryParams` (`Map#{"token" => "abc"}`) via `Url.parseQuery`.
3. Executes the exact lifecycle sequence `onOpen` → every inbound `WsMessage` in `incoming` → `onClose(1000, "Normal closure")`, capturing every `sendText`, `sendBinary`, and server-initiated `close` frame in `sentRef` and returning `Some(List.reverse(sent))` in chronological send order.

---

## 4. Codec-Typed `PubSub` Across Three Backends (`PubSub.flix` & `Redis/Adapters.flix`)

Open [`src/Weft/PubSub.flix`](../src/Weft/PubSub.flix) (`274` lines) and [`src/Weft/Redis/Adapters.flix:258-268`](../src/Weft/Redis/Adapters.flix).

Most framework pub/sub buses pass untyped `String` or `Object` payloads over raw channel strings (`publish("orders:live", jsonStr)`), creating an invisible boundary where a publisher renames `"orderId"` to `"id"` and live WebSocket/SSE subscribers silently fail in production.

Weft pairs a minimal two-operation algebraic effect `eff PubSub` with **`Topic[m]` backed by `Weft.Codec[m]`** (`PubSub.flix:24-77`):

```flix
pub eff PubSub {
    def publish(topic: String, message: String): Int32
    def subscriberCount(topic: String): Int32
}

pub enum Topic[m] {
    case Topic({
        name  = String,
        codec = Codec[m]
    })
}
```

- `PubSub.publishTyped(t, msg)` encodes `msg` into compact JSON via `Codec.encode(topicCodec(t), msg)` and emits `PubSub.publish(topicName(t), ...)`.
- `PubSub.subscribeTyped(broker, t, onMsg, onError)` (`PubSub.flix:62-77`) parses incoming JSON and decodes it through `topicCodec(t)`, delivering typed values `m` to `onMsg` while routing malformed JSON or schema violations (`ValidationError.summary(errs)`) cleanly to `onError`.
- Because `Topic[m]` embeds `Codec[m]`, `ContractFuzz.assertTopicContract(42i64, 50, liveOrderTopic())` generatively verifies wire round-trips across 50 constraint-valid domain events in CI!

Because `PubSub` is an algebraic effect, identical domain code (`OrderService.markShipped` calling `PubSub.publishTyped(liveOrderTopic(), evt)`) runs unchanged across **three interchangeable handlers**:

### Backend 1: Pure Region-Scoped Recording (`runRecording`, `runPure`, `runRecordingTyped`)

Look at `PubSub.flix:82-112, 131-148`:

```flix
pub def runRecording(f: Unit -> a \ ef): (a, List[(String, String)]) \ (ef - PubSub) =
    region rc {
        let logRef = Ref.fresh(rc, Nil);
        let res = run {
            f()
        } with handler PubSub {
            def publish(topic, message, k) = {
                Ref.transform(xs -> (topic, message) :: xs, logRef);
                k(0)
            }
            def subscriberCount(_topic, k) = k(0)
        };
        (res, List.reverse(Ref.get(logRef)))
    }
```

Notice the effect signature: `(ef - PubSub)` with **zero `IO` added**! Inside pure unit tests and `Behavior` specs, `PubSub.runRecordingTyped(liveOrderTopic(), () -> ...)` runs `runRecording`, filters captured `(topic, message)` pairs matching `topicName(t)`, and decodes every published JSON string back into `List[Result[String, m]]` via `decodeRecorded`.

### Backend 2: Lock-Free Fan-Out With Atomic Empty-Topic GC (`PubSub.Memory`)

In a single-node server where HTTP actions, background jobs, and WebSocket handlers share a JVM, `PubSub.makeInMemory()` (`PubSub.flix:117-123, 155-272`) provides the live concurrent broker:

```flix
pub enum Memory {
    case Memory(
        ConcurrentHashMap[String, ConcurrentHashMap[String, String -> Unit \ IO]],
        AtomicLong,
        ReentrantLock
    )
}
```

Read `subscribe`, `unsubscribe`, and `publishTo` side by side (`PubSub.flix:170-247`) to appreciate the lock design:

```flix
pub def subscribe(broker: Memory, topic: String, listener: String -> Unit \ IO): String \ IO = {
    let Memory.Memory(topics, nextId, lock) = broker;
    let subId = "sub-${nextId.incrementAndGet()}";
    lock.lock();
    try {
        let existing = topics.get(topic);
        let subs = if (not Objects.isNull(existing)) existing else {
            let fresh = new ConcurrentHashMap();
            let _ = topics.put(topic, fresh);
            fresh
        };
        let _ = subs.put(subId, listener);
        lock.unlock();
        subId
    } catch { case ex: Throwable => lock.unlock(); throw ex }
}

pub def unsubscribe(broker: Memory, topic: String, subId: String): Unit \ IO = {
    let Memory.Memory(topics, _, lock) = broker;
    lock.lock();
    try {
        let subs = topics.get(topic);
        if (not Objects.isNull(subs)) {
            let _ = subs.remove(subId);
            if (subs.isEmpty()) { let _ = topics.remove(topic); () } else ()
        } else ();
        lock.unlock()
    } catch { case ex: Throwable => lock.unlock(); throw ex }
}

pub def publishTo(broker: Memory, topic: String, message: String): Int32 \ IO = {
    let subs = topicsOf(broker).get(topic);
    if (Objects.isNull(subs)) 0
    else {
        let iter = subs.values().iterator();
        def loop(delivered: Int32): Int32 \ IO =
            if (iter.hasNext()) {
                let listener: String -> Unit \ IO = iter.next();
                let ok = try { listener(message); true } catch { case _: Throwable => false };
                loop(if (ok) delivered + 1 else delivered)
            } else delivered;
        loop(0)
    }
}
```

Why do `subscribe` and `unsubscribe` acquire `lock: ReentrantLock` even though both the outer `topics` map and inner `subs` map are already `ConcurrentHashMap`s—while `publishTo` never touches `lock` at all?

Consider an e-commerce platform opening ephemeral per-order topics (`"order:10001"` through `"order:5000000"`). When the customer closes the order tracking tab, `unsubscribe` **must delete `"order:10001"` from `topics` when `subs.isEmpty()`**, or five million empty `ConcurrentHashMap` instances will leak gigabytes of heap over weeks of uptime.

Yet without `lock` mutually excluding `subscribe` and `unsubscribe`, deleting an empty nested map races fatally against concurrent creation:
1. Thread A (`unsubscribe`) removes the last subscriber from `subs`, observes `subs.isEmpty() == true`, and pauses just before `topics.remove("order:10001")`.
2. Thread B (`subscribe`) calls `topics.get("order:10001")`, receives a reference to that **doomed `subs` map**, and calls `subs.put("sub-99", listener)`!
3. Thread A resumes and executes `topics.remove("order:10001")`—**unlinking Thread B's brand-new subscriber from `topics` forever!**

Serializing only `subscribe` and `unsubscribe` (rare connection open/close events) makes nested creation and empty-topic garbage collection atomic, while hot-path `publishTo` reads `topics.get(topic)` and iterates `subs.values().iterator()` **100% lock-free**. Even if `unsubscribe` concurrently unlinks `subs` mid-broadcast, `ConcurrentHashMap`'s weakly consistent iterator completes cleanly without `ConcurrentModificationException`, and the per-listener `try { listener(message); true } catch { case _: Throwable => false }` guard guarantees one broken listener never aborts delivery to the remaining 999 subscribers.

### Backend 3: Distributed Multi-Node Redis Bridge (`Redis.runPubSub`)

When horizontal replicas need to publish events across a Redis or Valkey cluster, `Redis.runPubSub` (`src/Weft/Redis.flix:535-536`, delegating to `Adapters.runPubSub` in `src/Weft/Redis/Adapters.flix:258-268`) discharges `eff PubSub` directly onto RESP2 `PUBLISH`:

```flix
pub def runPubSub(client: RedisClient, f: Unit -> a \ ef): a \ (ef - PubSub) + IO =
    run {
        f()
    } with handler PubSub {
        def publish(topic, message, k) =
            match Redis.publish(client, topic, message) {
                case Ok(n)  => k(n)
                case Err(_) => k(0)
            }
        def subscriberCount(_topic, k) = k(0)
    }
```

Notice the deliberate fail-soft `case Err(_) => k(0)` semantics: if a transient Redis blip occurs right after Postgres committed an order status update, live notification push degrades gracefully (`0` subscribers notified) rather than failing a committed checkout with `500 Internal Server Error`.

---

## 5. WHATWG Server-Sent Events Wire Grammar & Streaming Push (`SseEvent.flix`)

When client-to-server socket frames aren't needed, Server-Sent Events (`Content-Type: text/event-stream; charset=utf-8`) beat WebSockets on operational simplicity: they are plain HTTP responses, multiplex natively over HTTP/2 streams without consuming one TCP socket per tab, traverse corporate proxies without `Connection: Upgrade` failures, and automatically reconnect in browsers sending `Last-Event-ID`.

Open [`src/Weft/SseEvent.flix`](../src/Weft/SseEvent.flix) (`115` lines) and examine the complete wire grammar implementation (`lines 77-113`):

```flix
/// Encodes a keep-alive SSE comment frame (`": <text>\n\n"`).
pub def comment(text: String): String =
    ": ${sanitizeField(text)}\n\n"

/// Encodes `e` into a spec-compliant SSE text frame terminated by `\n\n`.
/// Multi-line payloads are automatically split into consecutive `data: ` lines.
pub def encode(e: SseEvent): String = region rc {
    let sb = StringBuilder.empty(rc);
    match id(e) {
        case Some(v) => StringBuilder.appendString("id: ${sanitizeField(v)}\n", sb)
        case None    => ()
    };
    match event(e) {
        case Some(v) => StringBuilder.appendString("event: ${sanitizeField(v)}\n", sb)
        case None    => ()
    };
    match retryMs(e) {
        case Some(ms) => StringBuilder.appendString("retry: ${ms}\n", sb)
        case None     => ()
    };
    let normalized = String.replace({src = "\r\n"}, {dst = "\n"}, payload(e))
        |> String.replace({src = "\r"}, {dst = "\n"});
    let lines = String.splitOn({substr = "\n"}, normalized);
    List.forEach(line -> {
        StringBuilder.appendString("data: ${line}\n", sb)
    }, lines);
    StringBuilder.appendString("\n", sb);
    StringBuilder.toString(sb)
}

def sanitizeField(s: String): String =
    String.replace({src = "\r"}, {dst = ""}, s)
        |> String.replace({src = "\n"}, {dst = ""})
```

Every rule of the WHATWG `EventSource` specification is enforced in those 37 lines:
1. **Four Standard Fields + Heartbeat Comments:**
   - `id: <eventId>\n` updates the browser's `EventSource.lastEventId` so auto-reconnects send `Last-Event-ID: <eventId>`.
   - `event: <eventName>\n` dispatches to named DOM listeners (`es.addEventListener("order-updated", ...)` or HTMX `sse-swap="order-updated"` instead of default `"message"`).
   - `retry: <ms>\n` (clamped non-negative via `Int64.max(0i64, ms)` in `withRetryMs`, `line 75`) sets the browser's reconnection backoff interval in milliseconds.
   - `: <text>\n\n` (`SseEvent.comment("keepalive")`) emits an ignored comment frame every 15–30 seconds to keep idle AWS ALB / Cloudflare / Nginx load-balancer timeouts from severing quiet streams.
2. **SSE Frame-Splitting Injection Defense (`sanitizeField`):**
   In SSE, a blank line (`\n\n`) terminates an event. If `eventId` or `eventName` ever echoed an untrusted correlation string containing `"1\n\nevent: admin-alert\ndata: {\"pwned\":true}"`, naive string interpolation would **inject a second forged SSE event into the victim's stream**! `sanitizeField` strips every `\r` and `\n` on both `withId`/`withEvent` construction *and* inside `encode` and `comment`.
3. **Multi-Line CRLF Normalization for HTML Fragments (`lines 101-107`):**
   When pushing multi-line rendered `Weft.View` HTML fragments into HTMX (`hx-ext="sse" sse-connect="/events" sse-swap="toast"`), any raw `\n` inside `payload(e)` without a leading `data: ` prefix would either truncate the HTML or terminate the frame prematurely! `SseEvent.encode` normalizes Windows `\r\n` and legacy `\r` into `\n`, splits on `\n`, emits `data: ${line}\n` for every line, and appends the final `\n` frame delimiter—which the browser's `EventSource` parser reassembles with `\n` separators automatically.

### Pairing `SseEvent` With `Response.sse` and `Response.sseEvents` (`Response.flix:105-124`)

Look at how [`src/Weft/Response.flix:105-124`](../src/Weft/Response.flix) bridges `SseEvent` onto `Body.Stream` and `Body.Text`:

```flix
pub def sse(writer: StreamWriter -> Unit \ IO): Response = {
    let h = Headers.empty()
        |> Headers.set("Content-Type", "text/event-stream; charset=utf-8")
        |> Headers.set("Cache-Control", "no-cache")
        |> Headers.set("X-Accel-Buffering", "no");
    makeBody(Status.ok(), h, Body.stream(writer))
}

pub def sseEvents(events: List[SseEvent]): Response = {
    let encoded = List.map(SseEvent.encode, events) |> String.intercalate("");
    let h = Headers.empty()
        |> Headers.set("Content-Type", "text/event-stream; charset=utf-8")
        |> Headers.set("Cache-Control", "no-cache")
        |> Headers.set("X-Accel-Buffering", "no");
    makeBody(Status.ok(), h, Body.text(encoded))
}
```

> [!TIP]
> **Why `X-Accel-Buffering: no` Is Set Automatically on Every SSE Response**
> By default, Nginx (`proxy_buffering on`) buffers upstream HTTP response chunks into 4 KiB–32 KiB memory pages before forwarding a single byte to the browser—turning a real-time 1-event-per-second ticker into a broken 45-second stall! Setting `X-Accel-Buffering: no` alongside `Cache-Control: no-cache` instructs Nginx and compatible ingress proxies to flush every `StreamWriter.writeText(SseEvent.encode(ev), w)` + `StreamWriter.flush(w)` chunk straight down the wire immediately, while `Response.sseEvents` lets pure `TestClient` suites test finite SSE bursts with zero `IO`.

---

## 6. Mainstream Real-Time Comparison & Maintainer Playbook

How does Weft's real-time triad (`UndertowWs` + `PubSub.Topic[m]` + `SseEvent`) stack up against the real-time layers of Phoenix, Rails, Node, and Rust?

| Dimension | Phoenix Channels / LiveView (Elixir) | Rails ActionCable (Ruby) | Socket.IO (Node.js) | Axum `ws` + `tokio::sync::broadcast` (Rust) | **Weft (`WebSocket`, `PubSub`, `SseEvent`)** |
|---|---|---|---|---|---|
| **Per-Socket Concurrency** | Dedicated BEAM process mailbox per socket (gold standard) | Thread pool + NIO reactor (historically bottlenecked under GVL) | Single V8 event loop (CPU-bound JSON serialization blocks all sockets) | Single async `tokio::spawn` split `Sink`/`Stream` loop per socket | **Lock-free `ConcurrentLinkedQueue` actor mailbox per socket drained on JDK 21 virtual threads** |
| **CSWSH `Origin` Defense** | Enforced via `check_origin` in `Endpoint` config | `allowed_request_origins` (historically misconfigured via regexes) | Manual `cors: { origin }` config required | Manual middleware check on `Origin` header | **Built-in IPv6-safe `Host`+port matching & `Origin: null` rejection before HTTP `101` upgrade** |
| **Topic Wire Contracts** | Untyped Elixir maps / terms | Untyped Ruby hashes / JSON | Untyped JS objects | Typed `serde` structs over `broadcast::channel<T>` (single-node) | **`Codec[m]`-backed `PubSub.Topic[m]` verified by `ContractFuzz.assertTopicContract` across Mem & Redis** |
| **Zero-Socket Testing** | `Phoenix.ChannelTest` (in-memory message passing!) | `ActionCable::TestCase` | Requires booting HTTP port + client socket | Usually boots localhost TCP `TcpListener` | **`WebSocket.testExchange`, `PubSub.runRecordingTyped`, and `Response.sseEvents` run in `<0.2ms` with zero ports!** |

### Extending Real-Time Features Safely in the Future

- **Bridging Multi-Node Redis `SUBSCRIBE` Into Local `PubSub.Memory`:** Right now `PubSub.publish` supports `Redis.runPubSub` (publishing outbound `PUBLISH` frames to Redis), while local WebSocket and SSE streams subscribe to `PubSub.Memory`. If you add a persistent inbound Redis `SUBSCRIBE` pump forwarding cluster messages into `PubSub.Memory`, **open a dedicated unpooled TCP `Socket` on its own daemon virtual thread**—never issue `SUBSCRIBE` on a pooled `RedisClient` connection, because entering Redis pub/sub mode permanently alters that socket's RESP2 state machine and forbids normal `GET`/`SET`/`EVAL` commands!
- **Bounding `eventQueue` Against Untrusted Frame Floods:** Undertow already caps single WebSocket message byte sizes via `getMaxTextBufferSize` and `getMaxBinaryBufferSize` (`effectiveMax` in `UndertowWs.flix:180-183`), and `drainLoop` processes sequentially per socket. If you ever expose high-rate WebSocket ingestion to anonymous internet clients behind slow DB handlers, adding an `AtomicInteger` pending-frame counter incremented in `enqueueEvent` and decremented in `drainLoop` (closing the channel with `1008 Policy Violation` if pending frames exceed `1024`) slots cleanly into `UndertowWs.flix:146-150` in eight lines.

That completes **Part I: Bedrock**. We have walked from the 23-line type core, through Flix's JVM escape hatches, all the way out to Undertow selectors, Slowloris deadlines, binary multipart streams, zero-byte `304`s, hot-reloading TLS, and lock-free WebSocket actors.

In **Part II (Chapters 06–09)**, we step inside the HTTP request pipeline itself: the effect-accumulating radix router, `Req`/`Res`/`Accept`/`Cors`/`Middleware`, the 10-projection `Codec` engine, typed `Endpoint`s and `FormView`, and `Weft.View` + `Htmx` hypermedia.

---

[← Previous: Chapter 04](04-streaming-multipart-static-and-hot-tls.md) · [Table of Contents](README.md) · [Next: Chapter 06 →](06-effect-accumulating-radix-router.md)
