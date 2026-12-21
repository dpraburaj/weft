pub mod Weft.WebSocket {
    use Weft.Headers
    use Weft.Url
    use Weft.WebSocket
    use Weft.WebSocket.WsHandler
    use Weft.WebSocket.WsMessage
    use Weft.WebSocket.WsSession

    import java.lang.Exception
    import java.net.URI
    import java.util.Objects

    ///
    /// Immutable router for WebSocket upgrade endpoints (`:param` and `*wildcard` patterns),
    /// mounted alongside regular HTTP routes via `Server.startWithWebSockets`.
    ///
    pub enum WebSocket {
        case WebSocket(List[(String, List[WsSeg], WsHandler)])
    }

    enum WsSeg {
        case Literal(String)
        case Param(String)
        case Wildcard(String)
    }

    ///
    /// Incoming or outgoing WebSocket frame payload.
    ///
    pub enum WsMessage with Eq, ToString {
        case Text(String)
        case Binary(Vector[Int8])
        case Close(Int32, String)
    }

    ///
    /// Handle to an active WebSocket connection (live Undertow channel or in-memory test harness).
    ///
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

    ///
    /// WebSocket lifecycle callbacks (`onOpen`, `onMessage`, `onClose`), executed on Java 21
    /// virtual threads so blocking DB/PubSub calls never stall Undertow I/O loops.
    ///
    pub enum WsHandler {
        case WsHandler({
            onOpen    = WsSession -> Unit \ IO,
            onMessage = (WsSession, WsMessage) -> Unit \ IO,
            onClose   = (WsSession, Int32, String) -> Unit \ IO
        })
    }

    // --- Session Operations ---

    pub def path(s: WsSession): String                    = let WsSession.WsSession(r) = s; r#path
    pub def params(s: WsSession): Map[String, String]     = let WsSession.WsSession(r) = s; r#params
    pub def param(name: String, s: WsSession): Option[String] = Map.get(name, params(s))
    pub def queryParams(s: WsSession): Map[String, String] = let WsSession.WsSession(r) = s; r#queryParams
    pub def queryParam(name: String, s: WsSession): Option[String] = Map.get(name, queryParams(s))
    pub def headers(s: WsSession): Headers                = let WsSession.WsSession(r) = s; r#headers
    pub def header(name: String, s: WsSession): Option[String] = Headers.get(name, headers(s))

    pub def sendText(text: String, s: WsSession): Unit \ IO =
        let WsSession.WsSession(r) = s;
        (r#sendTextFn)(text)

    pub def sendBinary(bytes: Vector[Int8], s: WsSession): Unit \ IO =
        let WsSession.WsSession(r) = s;
        (r#sendBinFn)(bytes)

    pub def close(code: Int32, reason: String, s: WsSession): Unit \ IO =
        let WsSession.WsSession(r) = s;
        (r#closeFn)(code, reason)

    pub def closeNormal(s: WsSession): Unit \ IO =
        close(1000, "Normal closure", s)

    pub def makeSession(
        p: String,
        ps: Map[String, String],
        qp: Map[String, String],
        hdrs: Headers,
        onSendText: String -> Unit \ IO,
        onSendBin: Vector[Int8] -> Unit \ IO,
        onClose: (Int32, String) -> Unit \ IO
    ): WsSession =
        WsSession.WsSession({
            path        = p,
            params      = ps,
            queryParams = qp,
            headers     = hdrs,
            sendTextFn  = onSendText,
            sendBinFn   = onSendBin,
            closeFn     = onClose
        })

    // --- Handler Builders ---

    ///
    /// Creates a `WsHandler` responding to incoming messages (with no-op open/close hooks).
    ///
    pub def onMessage(fn: (WsSession, WsMessage) -> Unit \ IO): WsHandler =
        WsHandler.WsHandler({
            onOpen    = _ -> (),
            onMessage = fn,
            onClose   = (_, _, _) -> ()
        })

    pub def makeHandler(
        openFn: WsSession -> Unit \ IO,
        msgFn: (WsSession, WsMessage) -> Unit \ IO,
        closeFn: (WsSession, Int32, String) -> Unit \ IO
    ): WsHandler =
        WsHandler.WsHandler({
            onOpen    = openFn,
            onMessage = msgFn,
            onClose   = closeFn
        })

    pub def withOnOpen(fn: WsSession -> Unit \ IO, h: WsHandler): WsHandler =
        let WsHandler.WsHandler(r) = h;
        WsHandler.WsHandler({ onOpen = fn | r })

    pub def withOnClose(fn: (WsSession, Int32, String) -> Unit \ IO, h: WsHandler): WsHandler =
        let WsHandler.WsHandler(r) = h;
        WsHandler.WsHandler({ onClose = fn | r })

    pub def invokeOpen(s: WsSession, h: WsHandler): Unit \ IO =
        let WsHandler.WsHandler(r) = h;
        (r#onOpen)(s)

    pub def invokeMessage(s: WsSession, m: WsMessage, h: WsHandler): Unit \ IO =
        let WsHandler.WsHandler(r) = h;
        (r#onMessage)(s, m)

    pub def invokeClose(s: WsSession, code: Int32, reason: String, h: WsHandler): Unit \ IO =
        let WsHandler.WsHandler(r) = h;
        (r#onClose)(s, code, reason)

    // --- WebSocket Router ---

    pub def empty(): WebSocket =
        WebSocket.WebSocket(Nil)

    pub def route(pattern: String, wsHandler: WsHandler, ws: WebSocket): WebSocket = {
        let WebSocket.WebSocket(entries) = ws;
        let normalized = Url.normalizePath(pattern);
        let segs = compilePattern(normalized);
        WebSocket.WebSocket(List.append(entries, (normalized, segs, wsHandler) :: Nil))
    }

    pub def isEmpty(ws: WebSocket): Bool =
        let WebSocket.WebSocket(entries) = ws;
        List.isEmpty(entries)

    ///
    /// Validates a WebSocket handshake's `Origin` header to defend against Cross-Site WebSocket
    /// Hijacking (CSWSH):
    /// - Requests with no `Origin` header (non-browser native/CLI clients) are allowed.
    /// - When `allowedOriginsOpt` is `Some(allowed)`: allows `"*"` or any normalized exact origin
    ///   match (scheme + host + effective port).
    /// - When `allowedOriginsOpt` is `None` (default same-origin policy): requires the `Origin`
    ///   header's host and port to match the request's `Host` header.
    ///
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

    ///
    /// Matches a request path against `ws`, returning `Some((handler, extractedParams))` on match.
    ///
    pub def matchRoute(reqPath: String, ws: WebSocket): Option[(WsHandler, Map[String, String])] = {
        let WebSocket.WebSocket(entries) = ws;
        let reqSegs = Url.splitPath(reqPath);
        def loop(xs) = match xs {
            case Nil => None
            case (_, segs, h) :: rest =>
                match matchSegs(segs, reqSegs, Map.empty()) {
                    case Some(ps) => Some((h, ps))
                    case None     => loop(rest)
                }
        };
        loop(entries)
    }

    ///
    /// In-process WebSocket test harness (no sockets required): connects to `rawPath`,
    /// executes `onOpen`, feeds `incoming`, triggers `onClose`, and returns all outbound
    /// `WsMessage` frames sent by the handler in order.
    ///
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

    // --- Internal Pattern Matching ---

    def compilePattern(pattern: String): List[WsSeg] =
        Url.splitPattern(pattern) |> List.map(seg ->
            if (String.startsWith({prefix = ":"}, seg))
                WsSeg.Param(String.sliceRight({start = 1}, seg))
            else if (String.startsWith({prefix = "*"}, seg))
                WsSeg.Wildcard(String.sliceRight({start = 1}, seg))
            else
                WsSeg.Literal(seg)
        )

    def matchSegs(pat: List[WsSeg], actual: List[String], acc: Map[String, String]): Option[Map[String, String]] =
        match (pat, actual) {
            case (Nil, Nil) => Some(acc)
            case (WsSeg.Wildcard(name) :: Nil, rest) =>
                let joined = String.intercalate("/", rest);
                Some(if (String.isEmpty(name)) acc else Map.insert(name, joined, acc))
            case (WsSeg.Literal(e) :: pTail, a :: aTail) =>
                if (e == a) matchSegs(pTail, aTail, acc) else None
            case (WsSeg.Param(name) :: pTail, a :: aTail) =>
                matchSegs(pTail, aTail, Map.insert(name, a, acc))
            case _ => None
        }

}
