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
    import java.lang.Runnable
    import java.lang.Throwable
    import java.lang.{Void => JVoid}
    import java.nio.ByteBuffer
    import java.util.Objects
    import java.util.concurrent.ExecutorService
    import java.util.concurrent.atomic.AtomicBoolean
    import java.util.logging.{Logger => JulLogger}
    import org.xnio.ChannelListener

    def logWsWarn(enabled: Bool, msg: String): Unit \ IO =
        if (enabled) JulLogger.getLogger("weft.server").warning(msg) else ()

    def submitWsTask(
        vExec: ExecutorService,
        logErrors: Bool,
        reqPath: String,
        label: String,
        action: Unit -> Unit \ IO
    ): Unit \ IO =
        try {
            let _ = vExec.submit(new Runnable {
                def $run(_r: Runnable): Unit \ IO =
                    try {
                        action()
                    } catch {
                        case ex: Throwable =>
                            logWsWarn(logErrors, "WebSocket ${label} error on ${reqPath}: ${Server.formatThrowable(ex)}")
                    }
            });
            ()
        } catch {
            case ex: Throwable =>
                logWsWarn(logErrors, "WebSocket failed to schedule ${label} on ${reqPath}: ${Server.formatThrowable(ex)}")
        }

    ///
    /// Builds an Undertow `WebSocketConnectionCallback` bridging Undertow frames and lifecycle
    /// events onto `Weft.WebSocket` handlers dispatched on virtual threads via `vExec`.
    ///
    pub def makeWsConnectCallback(
        reqPath: String,
        wsParams: Map[String, String],
        queryMap: Map[String, String],
        flixHeaders: Headers,
        wsHandler: WsHandler,
        logErrors: Bool,
        vExec: ExecutorService
    ): WebSocketConnectionCallback \ IO =
        new WebSocketConnectionCallback {
            def onConnect(_this: WebSocketConnectionCallback, _wsEx: WebSocketHttpExchange, channel: WebSocketChannel): Unit \ IO = {
                let nullCb: WebSocketCallback[JVoid] = unchecked_cast(null as WebSocketCallback[JVoid]);
                let closedFired = new AtomicBoolean(false);
                let session = WebSocket.makeSession(
                    reqPath,
                    wsParams,
                    queryMap,
                    flixHeaders,
                    txt -> WebSockets.sendText(txt, channel, nullCb),
                    bs  -> region rc { WebSockets.sendBinary(ByteBuffer.wrap(Vector.toArray(rc, bs)), channel, nullCb) },
                    (code, reason) -> WebSockets.sendClose(code, reason, channel, nullCb)
                );

                def fireCloseOnce(code: Int32, reason: String): Unit \ IO =
                    if (closedFired.compareAndSet(false, true))
                        submitWsTask(vExec, logErrors, reqPath, "onClose", () ->
                            WebSocket.invokeClose(session, code, reason, wsHandler)
                        )
                    else ();

                submitWsTask(vExec, logErrors, reqPath, "onOpen", () ->
                    WebSocket.invokeOpen(session, wsHandler)
                );
                let listener = new AbstractReceiveListener {
                    def onFullTextMessage(_l: AbstractReceiveListener, _ch: WebSocketChannel, message: BufferedTextMessage): Unit \ IO = {
                        let txt = message.getData();
                        submitWsTask(vExec, logErrors, reqPath, "onMessage(text)", () ->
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
                        submitWsTask(vExec, logErrors, reqPath, "onMessage(binary)", () ->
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
