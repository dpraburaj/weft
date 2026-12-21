pub mod Weft.Internal.UndertowWs {
    use Weft.Headers
    use Weft.Server
    use Weft.WebSocket
    use Weft.WebSocket.WsHandler
    use Weft.WebSocket.WsMessage

    import io.undertow.websockets.WebSocketConnectionCallback
    import io.undertow.websockets.core.AbstractReceiveListener
    import io.undertow.websockets.core.BufferedBinaryMessage
    import io.undertow.websockets.core.BufferedTextMessage
    import io.undertow.websockets.core.CloseMessage
    import io.undertow.websockets.core.WebSocketCallback
    import io.undertow.websockets.core.WebSocketChannel
    import io.undertow.websockets.core.WebSockets
    import io.undertow.websockets.spi.WebSocketHttpExchange
    import java.lang.InterruptedException
    import java.lang.{Object => JObject}
    import java.lang.Runnable
    import java.lang.Thread
    import java.lang.Throwable
    import java.lang.{Void => JVoid}
    import java.nio.ByteBuffer
    import java.util.Objects
    import java.util.concurrent.ConcurrentLinkedQueue
    import java.util.concurrent.CountDownLatch
    import java.util.concurrent.ExecutorService
    import java.util.concurrent.TimeUnit
    import java.util.concurrent.atomic.AtomicBoolean
    import java.util.concurrent.locks.ReentrantLock
    import java.util.logging.{Logger => JulLogger}
    import org.xnio.ChannelListener

    def logWsWarn(enabled: Bool, msg: String): Unit \ IO =
        if (enabled) JulLogger.getLogger("weft.server").warning(msg) else ()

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

    ///
    /// Builds an Undertow `WebSocketConnectionCallback` bridging Undertow frames and lifecycle
    /// events onto `Weft.WebSocket` handlers with:
    /// - Strict per-connection FIFO lifecycle ordering (`onOpen` -> `onMessage`* -> `onClose`).
    /// - Per-connection serialized frame sending with error logging and close-timeout cleanup.
    /// - Configurable maximum text/binary message buffer size (`maxMessageBytes`, `<= 0` unlimited).
    ///
    pub def makeWsConnectCallback(
        reqPath: String,
        wsParams: Map[String, String],
        queryMap: Map[String, String],
        flixHeaders: Headers,
        wsHandler: WsHandler,
        maxMessageBytes: Int64,
        logErrors: Bool,
        vExec: ExecutorService
    ): WebSocketConnectionCallback \ IO =
        new WebSocketConnectionCallback {
            def onConnect(_this: WebSocketConnectionCallback, _wsEx: WebSocketHttpExchange, channel: WebSocketChannel): Unit \ IO = {
                let sendLock = new ReentrantLock();
                let closedFired = new AtomicBoolean(false);
                let eventQueue: ConcurrentLinkedQueue[JObject] = new ConcurrentLinkedQueue();
                let draining = new AtomicBoolean(false);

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

                def enqueueEvent(label: String, action: Unit -> Unit \ IO): Unit \ IO = {
                    let item: (String, Unit -> Unit \ IO) = (label, action);
                    let _ = eventQueue.offer(unchecked_cast(item as JObject));
                    scheduleDrain()
                };

                let session = WebSocket.makeSession(
                    reqPath,
                    wsParams,
                    queryMap,
                    flixHeaders,
                    txt -> sendSerialized(sendLock, channel, logErrors, reqPath, "sendText", false, cb ->
                        WebSockets.sendText(txt, channel, cb)
                    ),
                    bs  -> sendSerialized(sendLock, channel, logErrors, reqPath, "sendBinary", false, cb ->
                        region rc { WebSockets.sendBinary(ByteBuffer.wrap(Vector.toArray(rc, bs)), channel, cb) }
                    ),
                    (code, reason) -> sendSerialized(sendLock, channel, logErrors, reqPath, "sendClose", true, cb ->
                        WebSockets.sendClose(code, reason, channel, cb)
                    )
                );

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

                let effectiveMax = if (maxMessageBytes <= 0i64) -1i64 else maxMessageBytes;
                let listener = new AbstractReceiveListener {
                    def getMaxTextBufferSize(_l: AbstractReceiveListener): Int64 = effectiveMax
                    def getMaxBinaryBufferSize(_l: AbstractReceiveListener): Int64 = effectiveMax
                    def onFullTextMessage(_l: AbstractReceiveListener, _ch: WebSocketChannel, message: BufferedTextMessage): Unit \ IO = {
                        let txt = message.getData();
                        enqueueEvent("onMessage(text)", () ->
                            WebSocket.invokeMessage(session, WsMessage.Text(txt), wsHandler)
                        )
                    }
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
                    def onCloseMessage(_l: AbstractReceiveListener, cm: CloseMessage, _ch: WebSocketChannel): Unit \ IO = {
                        let code = cm.getCode();
                        let rawReason = cm.getReason();
                        let reason = if (Objects.isNull(rawReason)) "" else rawReason;
                        fireCloseOnce(code, reason)
                    }
                    def onError(_l: AbstractReceiveListener, ch: WebSocketChannel, err: Throwable): Unit \ IO = {
                        let reason = if (Objects.isNull(err)) "WebSocket error" else Server.formatThrowable(err);
                        logWsWarn(logErrors, "WebSocket transport error on ${reqPath}: ${reason}");
                        fireCloseOnce(1011, reason);
                        try { ch.close() } catch { case _: Throwable => () }
                    }
                };
                channel.addCloseTask(new ChannelListener[WebSocketChannel] {
                    def handleEvent(_this: ChannelListener[WebSocketChannel], _ch: WebSocketChannel): Unit \ IO =
                        fireCloseOnce(1006, "Connection closed")
                });
                channel.getReceiveSetter().set(listener);
                channel.resumeReceives()
            }
        }

}
