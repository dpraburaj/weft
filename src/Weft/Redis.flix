pub mod Weft.Redis {
    use Weft.Cache
    use Weft.PubSub
    use Weft.RateLimiter
    use Weft.Redis.Adapters
    use Weft.Redis.Protocol
    use Weft.Redis.Protocol.RespLimits
    use Weft.Redis.RedisClient
    use Weft.Redis.RedisConfig
    use Weft.Redis.RespValue
    use Weft.SessionStore
    use Weft.Url

    import java.io.BufferedInputStream
    import java.io.OutputStream
    import java.lang.Exception
    import java.lang.IllegalArgumentException
    import java.lang.InterruptedException
    import java.lang.Thread
    import java.lang.Throwable
    import java.net.InetSocketAddress
    import java.net.Socket
    import java.util.Collections
    import java.util.Objects
    import java.util.concurrent.LinkedBlockingDeque
    import java.util.concurrent.Semaphore
    import java.util.concurrent.TimeUnit
    import java.util.concurrent.atomic.AtomicBoolean
    import java.util.concurrent.atomic.AtomicReference
    import javax.net.ssl.SNIHostName
    import javax.net.ssl.SNIServerName
    import javax.net.ssl.SSLContext
    import javax.net.ssl.SSLSocket

    ///
    /// Configuration for connecting to Redis / Valkey / KeyDB / Dragonfly.
    ///
    pub enum RedisConfig {
        case RedisConfig({
            host             = String,
            port             = Int32,
            username         = Option[String],
            password         = Option[String],
            database         = Int32,
            tls              = Bool,
            sslContext       = Option[SSLContext],
            connectTimeoutMs = Int32,
            readTimeoutMs    = Int32,
            maxConnections   = Int32,
            respLimits       = RespLimits
        })
    }

    ///
    /// Pooled, thread-safe, virtual-thread-friendly Redis/Valkey TCP client.
    ///
    pub enum RedisClient {
        case RedisClient({
            config  = RedisConfig,
            permits = Semaphore,
            idle    = LinkedBlockingDeque[RedisConn],
            closed  = AtomicBoolean
        })
    }

    enum RedisConn {
        case RedisConn(Socket, BufferedInputStream, OutputStream)
    }

    // --- Configuration Constructors ---

    pub def local(port: Int32): RedisConfig =
        RedisConfig.RedisConfig({
            host             = "127.0.0.1",
            port             = port,
            username         = None,
            password         = None,
            database         = 0,
            tls              = false,
            sslContext       = None,
            connectTimeoutMs = 5000,
            readTimeoutMs    = 5000,
            maxConnections   = 16,
            respLimits       = Protocol.defaultLimits()
        })

    pub def make(host: String, port: Int32): RedisConfig =
        let RedisConfig.RedisConfig(r) = local(port);
        RedisConfig.RedisConfig({ host = host | r })

    ///
    /// Parses a standard `redis://[user:pass@]host[:port][/db]` or `rediss://...` URL.
    /// Supports underscore container hostnames, IPv6 literals, and strictly validates
    /// host, port, credentials, and database index (never silently falling back to localhost or DB 0).
    ///
    pub def fromUrl(rawUrl: String): Result[String, RedisConfig] = {
        let trimmed = String.trim(rawUrl);
        let lower = String.toLowerCase(trimmed);
        let (tlsRes, restAfterScheme) =
            if (String.startsWith({prefix = "rediss://"}, lower))
                (Ok(true), String.sliceRight({start = 9}, trimmed))
            else if (String.startsWith({prefix = "redis://"}, lower))
                (Ok(false), String.sliceRight({start = 8}, trimmed))
            else
                (Err("Redis URL must start with redis:// or rediss://"), "");
        match tlsRes {
            case Err(msg) => Err(msg)
            case Ok(isTls) =>
                let withoutQuery = match String.indexOfLeft({substr = "?"}, restAfterScheme) {
                    case Some(q) => String.sliceLeft({end = q}, restAfterScheme)
                    case None    => restAfterScheme
                };
                let withoutFrag = match String.indexOfLeft({substr = "#"}, withoutQuery) {
                    case Some(h) => String.sliceLeft({end = h}, withoutQuery)
                    case None    => withoutQuery
                };
                let (authority, pathPart) = match String.indexOfLeft({substr = "/"}, withoutFrag) {
                    case Some(sl) => (String.sliceLeft({end = sl}, withoutFrag), String.sliceRight({start = sl + 1}, withoutFrag))
                    case None     => (withoutFrag, "")
                };
                let (userInfoOpt, hostPortRaw) = match String.indexOfRight({substr = "@"}, authority) {
                    case Some(at) => (Some(String.sliceLeft({end = at}, authority)), String.sliceRight({start = at + 1}, authority))
                    case None     => (None, authority)
                };
                let credsRes = match userInfoOpt {
                    case None => Ok((None, None))
                    case Some(ui) if String.isEmpty(ui) => Ok((None, None))
                    case Some(ui) =>
                        match String.indexOfLeft({substr = ":"}, ui) {
                            case Some(colon) =>
                                let rawU = Url.decodePathSegment(String.sliceLeft({end = colon}, ui));
                                let rawP = Url.decodePathSegment(String.sliceRight({start = colon + 1}, ui));
                                if (not String.isEmpty(rawU) and String.isEmpty(rawP))
                                    Err("Redis URL specifies username '${rawU}' with an empty password")
                                else
                                    Ok((
                                        if (String.isEmpty(rawU)) None else Some(rawU),
                                        if (String.isEmpty(rawP)) None else Some(rawP)
                                    ))
                            case None =>
                                Ok((None, Some(Url.decodePathSegment(ui))))
                        }
                };
                let hostPortRes = parseRedisHostPort(hostPortRaw);
                let dbRes = if (String.isEmpty(pathPart)) {
                    Ok(0)
                } else {
                    match Int32.fromString(pathPart) {
                        case Some(n) if n >= 0 => Ok(n)
                        case _                 => Err("Invalid Redis database index '${pathPart}'")
                    }
                };
                match (credsRes, hostPortRes, dbRes) {
                    case (Err(e), _, _) => Err(e)
                    case (_, Err(e), _) => Err(e)
                    case (_, _, Err(e)) => Err(e)
                    case (Ok((userOpt, passOpt)), Ok((host, port)), Ok(db)) =>
                        Ok(RedisConfig.RedisConfig({
                            host             = host,
                            port             = port,
                            username         = userOpt,
                            password         = passOpt,
                            database         = db,
                            tls              = isTls,
                            sslContext       = None,
                            connectTimeoutMs = 5000,
                            readTimeoutMs    = 5000,
                            maxConnections   = 16,
                            respLimits       = Protocol.defaultLimits()
                        }))
                }
        }
    }

    def parseRedisHostPort(raw: String): Result[String, (String, Int32)] =
        if (String.isEmpty(raw))
            Err("Missing host in Redis URL")
        else if (String.startsWith({prefix = "["}, raw)) {
            match String.indexOfLeft({substr = "]"}, raw) {
                case None => Err("Malformed IPv6 host in Redis URL")
                case Some(endIdx) =>
                    let host = String.slice({start = 1}, {end = endIdx}, raw);
                    let tail = String.sliceRight({start = endIdx + 1}, raw);
                    if (String.isEmpty(host)) Err("Empty IPv6 host in Redis URL")
                    else if (String.isEmpty(tail)) Ok((host, 6379))
                    else if (String.startsWith({prefix = ":"}, tail)) {
                        match Int32.fromString(String.sliceRight({start = 1}, tail)) {
                            case Some(p) if p > 0 and p <= 65535 => Ok((host, p))
                            case _ => Err("Invalid port in Redis URL")
                        }
                    } else Err("Malformed IPv6 host:port in Redis URL")
            }
        } else {
            match String.indexOfRight({substr = ":"}, raw) {
                case None => Ok((raw, 6379))
                case Some(idx) =>
                    let host = String.sliceLeft({end = idx}, raw);
                    let pStr = String.sliceRight({start = idx + 1}, raw);
                    if (String.isEmpty(host))
                        Err("Missing host in Redis URL")
                    else match Int32.fromString(pStr) {
                        case Some(p) if p > 0 and p <= 65535 => Ok((host, p))
                        case _ => Err("Invalid port '${pStr}' in Redis URL")
                    }
            }
        }

    pub def withPassword(pass: String, cfg: RedisConfig): RedisConfig =
        let RedisConfig.RedisConfig(r) = cfg;
        RedisConfig.RedisConfig({ password = Some(pass) | r })

    pub def withUsername(user: String, cfg: RedisConfig): RedisConfig =
        let RedisConfig.RedisConfig(r) = cfg;
        RedisConfig.RedisConfig({ username = Some(user) | r })

    pub def withDatabase(db: Int32, cfg: RedisConfig): RedisConfig =
        let RedisConfig.RedisConfig(r) = cfg;
        RedisConfig.RedisConfig({ database = Int32.max(0, db) | r })

    pub def withTls(flag: Bool, cfg: RedisConfig): RedisConfig =
        let RedisConfig.RedisConfig(r) = cfg;
        RedisConfig.RedisConfig({ tls = flag | r })

    ///
    /// Enables TLS using a custom `javax.net.ssl.SSLContext` (for private CAs, mTLS,
    /// or test trust stores). Hostname verification (`"HTTPS"`) and SNI remain enforced.
    ///
    pub def withSslContext(ctx: SSLContext, cfg: RedisConfig): RedisConfig =
        let RedisConfig.RedisConfig(r) = cfg;
        RedisConfig.RedisConfig({ tls = true, sslContext = Some(ctx) | r })

    ///
    /// Overrides the defensive RESP2 frame limits (line length, bulk payload size,
    /// array length, and nesting depth) for replies read by this client.
    ///
    pub def withRespLimits(limits: RespLimits, cfg: RedisConfig): RedisConfig =
        let RedisConfig.RedisConfig(r) = cfg;
        RedisConfig.RedisConfig({ respLimits = limits | r })

    pub def withMaxConnections(n: Int32, cfg: RedisConfig): RedisConfig =
        let RedisConfig.RedisConfig(r) = cfg;
        RedisConfig.RedisConfig({ maxConnections = Int32.max(1, n) | r })

    pub def withTimeouts(connectMs: Int32, readMs: Int32, cfg: RedisConfig): RedisConfig =
        let RedisConfig.RedisConfig(r) = cfg;
        RedisConfig.RedisConfig({
            connectTimeoutMs = Int32.max(100, connectMs),
            readTimeoutMs    = Int32.max(100, readMs)
            | r
        })

    // --- RESP2 Wire Protocol Codec (delegated to `Weft.Redis.Protocol`) ---

    ///
    /// Encodes a Redis command argument list into a UTF-8 byte-accurate RESP2 array frame.
    ///
    pub def encodeCommand(args: List[String]): Vector[Int8] =
        Protocol.encodeCommand(args)

    ///
    /// Reads and decodes one RESP2 value from `inStream` using `Protocol.defaultLimits()`.
    ///
    pub def readResp(inStream: BufferedInputStream): Result[String, RespValue] \ IO =
        Protocol.readResp(inStream)

    ///
    /// Reads and decodes one RESP2 value from `inStream` enforcing custom `RespLimits`.
    ///
    pub def readRespWithLimits(limits: RespLimits, inStream: BufferedInputStream): Result[String, RespValue] \ IO =
        Protocol.readRespWithLimits(limits, inStream)

    // --- Connection Lifecycle & Command Execution ---

    ///
    /// Opens a pooled `RedisClient` and validates connectivity with a `PING` round-trip.
    ///
    pub def open(cfg: RedisConfig): Result[String, RedisClient] \ IO = {
        let RedisConfig.RedisConfig(c) = cfg;
        let client = RedisClient.RedisClient({
            config  = cfg,
            permits = new Semaphore(c#maxConnections, true),
            idle    = new LinkedBlockingDeque(),
            closed  = new AtomicBoolean(false)
        });
        match ping(client) {
            case Ok(()) => Ok(client)
            case Err(e) =>
                close(client);
                Err(e)
        }
    }

    pub def close(client: RedisClient): Unit \ IO = {
        let RedisClient.RedisClient(r) = client;
        r#closed.set(true);
        def drain(): Unit \ IO = {
            let conn = r#idle.pollFirst();
            if (Objects.isNull(conn)) ()
            else {
                closeConn(conn);
                drain()
            }
        };
        drain()
    }

    ///
    /// Executes a raw Redis command on a pooled connection, returning `Ok(RespValue)` or `Err(msg)`.
    ///
    pub def command(client: RedisClient, args: List[String]): Result[String, RespValue] \ IO = {
        let RedisClient.RedisClient(r) = client;
        if (r#closed.get())
            Err("RedisClient is closed")
        else {
            let RedisConfig.RedisConfig(c) = r#config;
            let acquired = try {
                r#permits.tryAcquire(Int32.toInt64(c#connectTimeoutMs), TimeUnit.MILLISECONDS)
            } catch {
                case _: InterruptedException =>
                    Thread.currentThread().interrupt();
                    false
            };
            if (not acquired)
                Err("Timed out waiting for a pooled Redis connection")
            else {
                let released = new AtomicBoolean(false);
                def releaseOnce(): Unit \ IO =
                    if (released.compareAndSet(false, true)) r#permits.release() else ();
                try {
                    let connRes = pollOrOpenConn(r#config, r#idle);
                    match connRes {
                        case Err(e) =>
                            releaseOnce();
                            Err(e)
                        case Ok((conn, fromIdle)) =>
                            let firstTry = try {
                                execOnConn(c#respLimits, conn, args)
                            } catch {
                                case ex: Throwable =>
                                    closeConn(conn);
                                    throw ex
                            };
                            let isStaleDisconnect = errStr ->
                                errStr == "Unexpected EOF reading RESP line" or
                                String.startsWith({prefix = "Redis I/O error:"}, errStr);
                            let (finalConn, execRes) = match firstTry {
                                case Ok(v) => (conn, Ok(v))
                                case Err(e) if fromIdle and isStaleDisconnect(e) =>
                                    // Pooled keep-alive socket may have been closed remotely while idle;
                                    // discard it and retry once on a freshly opened connection.
                                    closeConn(conn);
                                    match openRawConn(r#config) {
                                        case Err(openErr) => (conn, Err(openErr))
                                        case Ok(freshConn) =>
                                            let retryRes = try {
                                                execOnConn(c#respLimits, freshConn, args)
                                            } catch {
                                                case ex: Throwable =>
                                                    closeConn(freshConn);
                                                    throw ex
                                            };
                                            (freshConn, retryRes)
                                    }
                                case Err(e) => (conn, Err(e))
                            };
                            match execRes {
                                case Ok(respVal) =>
                                    if (r#closed.get()) {
                                        closeConn(finalConn)
                                    } else {
                                        let _ = r#idle.offerFirst(finalConn);
                                        if (r#closed.get() and r#idle.remove(finalConn))
                                            closeConn(finalConn)
                                        else ()
                                    };
                                    releaseOnce();
                                    Ok(respVal)
                                case Err(e) =>
                                    closeConn(finalConn);
                                    releaseOnce();
                                    Err(e)
                            }
                    }
                } catch {
                    case ex: Throwable =>
                        releaseOnce();
                        throw ex
                }
            }
        }
    }

    // --- Typed Redis Convenience Commands ---

    pub def ping(client: RedisClient): Result[String, Unit] \ IO =
        match command(client, "PING" :: Nil) {
            case Ok(RespValue.SimpleString(_)) => Ok(())
            case Ok(RespValue.BulkString(_))   => Ok(())
            case Ok(RespValue.Error(e))        => Err("Redis PING error: ${e}")
            case Ok(_)                         => Err("Unexpected PING response")
            case Err(e)                        => Err(e)
        }

    pub def get(client: RedisClient, key: String): Result[String, Option[String]] \ IO =
        match command(client, "GET" :: key :: Nil) {
            case Ok(RespValue.BulkString(s))   => Ok(Some(s))
            case Ok(RespValue.SimpleString(s)) => Ok(Some(s))
            case Ok(RespValue.Null)            => Ok(None)
            case Ok(RespValue.Error(e))        => Err(e)
            case Ok(_)                         => Ok(None)
            case Err(e)                        => Err(e)
        }

    pub def set(client: RedisClient, key: String, value: String): Result[String, Unit] \ IO =
        match command(client, "SET" :: key :: value :: Nil) {
            case Ok(RespValue.Error(e)) => Err(e)
            case Ok(_)                  => Ok(())
            case Err(e)                 => Err(e)
        }

    pub def setPx(client: RedisClient, key: String, value: String, ttlMs: Int64): Result[String, Unit] \ IO =
        match command(client, "SET" :: key :: value :: "PX" :: "${Int64.max(1i64, ttlMs)}" :: Nil) {
            case Ok(RespValue.Error(e)) => Err(e)
            case Ok(_)                  => Ok(())
            case Err(e)                 => Err(e)
        }

    pub def setPxAt(client: RedisClient, key: String, value: String, expiresAtMs: Int64): Result[String, Unit] \ IO =
        match command(client, "SET" :: key :: value :: "PXAT" :: "${Int64.max(1i64, expiresAtMs)}" :: Nil) {
            case Ok(RespValue.Error(e)) => Err(e)
            case Ok(_)                  => Ok(())
            case Err(e)                 => Err(e)
        }

    pub def setNxPx(client: RedisClient, key: String, value: String, ttlMs: Int64): Result[String, Bool] \ IO =
        match command(client, "SET" :: key :: value :: "PX" :: "${Int64.max(1i64, ttlMs)}" :: "NX" :: Nil) {
            case Ok(RespValue.SimpleString("OK")) => Ok(true)
            case Ok(RespValue.BulkString("OK"))   => Ok(true)
            case Ok(RespValue.Null)               => Ok(false)
            case Ok(RespValue.Error(e))           => Err(e)
            case Ok(_)                            => Ok(false)
            case Err(e)                           => Err(e)
        }

    ///
    /// Updates `key` with TTL `ttlMs` ONLY if `key` already exists (`SET key value PX ttl XX`).
    ///
    pub def setPxXx(client: RedisClient, key: String, value: String, ttlMs: Int64): Result[String, Bool] \ IO =
        match command(client, "SET" :: key :: value :: "PX" :: "${Int64.max(1i64, ttlMs)}" :: "XX" :: Nil) {
            case Ok(RespValue.SimpleString("OK")) => Ok(true)
            case Ok(RespValue.BulkString("OK"))   => Ok(true)
            case Ok(RespValue.Null)               => Ok(false)
            case Ok(RespValue.Error(e))           => Err(e)
            case Ok(_)                            => Ok(false)
            case Err(e)                           => Err(e)
        }

    pub def del(client: RedisClient, key: String): Result[String, Int64] \ IO =
        match command(client, "DEL" :: key :: Nil) {
            case Ok(RespValue.Integer(n)) => Ok(n)
            case Ok(RespValue.Error(e))   => Err(e)
            case Ok(_)                    => Ok(0i64)
            case Err(e)                   => Err(e)
        }

    pub def incr(client: RedisClient, key: String): Result[String, Int64] \ IO =
        match command(client, "INCR" :: key :: Nil) {
            case Ok(RespValue.Integer(n)) => Ok(n)
            case Ok(RespValue.Error(e))   => Err(e)
            case Ok(_)                    => Err("Unexpected INCR response")
            case Err(e)                   => Err(e)
        }

    pub def pexpire(client: RedisClient, key: String, ttlMs: Int64): Result[String, Bool] \ IO =
        match command(client, "PEXPIRE" :: key :: "${Int64.max(1i64, ttlMs)}" :: Nil) {
            case Ok(RespValue.Integer(n)) => Ok(n > 0i64)
            case Ok(RespValue.Error(e))   => Err(e)
            case Ok(_)                    => Ok(false)
            case Err(e)                   => Err(e)
        }

    pub def pttl(client: RedisClient, key: String): Result[String, Int64] \ IO =
        match command(client, "PTTL" :: key :: Nil) {
            case Ok(RespValue.Integer(n)) => Ok(n)
            case Ok(RespValue.Error(e))   => Err(e)
            case Ok(_)                    => Ok(-2i64)
            case Err(e)                   => Err(e)
        }

    pub def publish(client: RedisClient, channel: String, message: String): Result[String, Int32] \ IO =
        match command(client, "PUBLISH" :: channel :: message :: Nil) {
            case Ok(RespValue.Integer(n)) => Ok(Int64.clampToInt32(min = 0, max = 2147483647, n))
            case Ok(RespValue.Error(e))   => Err(e)
            case Ok(_)                    => Ok(0)
            case Err(e)                   => Err(e)
        }

    // --- Drop-In Weft Effect Handlers (delegated to `Weft.Redis.Adapters`) ---

    ///
    /// Discharges `Weft.Cache` against Redis/Valkey with native TTL expiration and atomic
    /// distributed locks (`SET key owner PX ttl NX` + owner-checked release).
    ///
    pub def runCache(
        client: RedisClient,
        keyPrefix: String,
        f: Unit -> a \ ef
    ): a \ (ef - Cache) + IO =
        Adapters.runCache(client, keyPrefix, f)

    ///
    /// Discharges `Weft.SessionStore` against Redis/Valkey with native TTL expiration.
    ///
    pub def runSessionStore(
        client: RedisClient,
        keyPrefix: String,
        f: Unit -> a \ ef
    ): a \ (ef - SessionStore) + IO =
        Adapters.runSessionStore(client, keyPrefix, f)

    ///
    /// Discharges `Weft.RateLimiter` against Redis/Valkey using atomic `INCR` + `PEXPIRE`
    /// fixed-window counters shared cleanly across all application replicas.
    ///
    pub def runRateLimiter(
        client: RedisClient,
        keyPrefix: String,
        f: Unit -> a \ ef
    ): a \ (ef - RateLimiter) + IO =
        Adapters.runRateLimiter(client, keyPrefix, f)

    ///
    /// Discharges `Weft.PubSub` by publishing messages to Redis/Valkey channels via `PUBLISH`.
    ///
    pub def runPubSub(client: RedisClient, f: Unit -> a \ ef): a \ (ef - PubSub) + IO =
        Adapters.runPubSub(client, f)

    // --- Internal Socket & Pool Helpers ---

    def pollOrOpenConn(cfg: RedisConfig, idle: LinkedBlockingDeque[RedisConn]): Result[String, (RedisConn, Bool)] \ IO = {
        let entry = idle.pollFirst();
        if (Objects.isNull(entry)) {
            Result.map(c -> (c, false), openRawConn(cfg))
        } else {
            let RedisConn.RedisConn(sock, _, _) = entry;
            if (not sock.isClosed() and sock.isConnected())
                Ok((entry, true))
            else {
                closeConn(entry);
                pollOrOpenConn(cfg, idle)
            }
        }
    }

    def configureTlsSocket(sslSock: SSLSocket, host: String): Unit \ IO = {
        let params = sslSock.getSSLParameters();
        // Enforce RFC 2818 / RFC 6125 certificate hostname (and IP SAN) verification.
        params.setEndpointIdentificationAlgorithm("HTTPS");
        // Explicitly send SNI for valid DNS hostnames; skip for IP literals (RFC 6066).
        try {
            let sni: SNIServerName = unchecked_cast(new SNIHostName(host) as SNIServerName);
            params.setServerNames(Collections.singletonList(sni))
        } catch {
            case _: IllegalArgumentException => ()
        };
        sslSock.setSSLParameters(params)
    }

    def closeSocketQuietly(sock: Socket): Unit \ IO =
        if (Objects.isNull(sock)) ()
        else try { sock.close() } catch { case _: Throwable => () }

    def openRawConn(cfg: RedisConfig): Result[String, RedisConn] \ IO = {
        let RedisConfig.RedisConfig(c) = cfg;
        let plainSock = new Socket();
        let activeSock = new AtomicReference(plainSock);
        try {
            plainSock.connect(new InetSocketAddress(c#host, c#port), c#connectTimeoutMs);
            plainSock.setSoTimeout(c#readTimeoutMs);
            plainSock.setTcpNoDelay(true);
            let rawSock: Socket = if (c#tls) {
                let sslCtx = match c#sslContext {
                    case Some(ctx) => ctx
                    case None      => SSLContext.getDefault()
                };
                let ssf = sslCtx.getSocketFactory();
                let wrapped = ssf.createSocket(plainSock, c#host, c#port, true);
                activeSock.set(wrapped);
                let sslSock: SSLSocket = unchecked_cast(wrapped as SSLSocket);
                configureTlsSocket(sslSock, c#host);
                sslSock.startHandshake();
                wrapped
            } else {
                plainSock
            };
            let bin = new BufferedInputStream(rawSock.getInputStream());
            let out = rawSock.getOutputStream();
            let conn = RedisConn.RedisConn(rawSock, bin, out);

            let authRes = match (c#username, c#password) {
                case (Some(u), Some(p)) =>
                    match execOnConn(c#respLimits, conn, "AUTH" :: u :: p :: Nil) {
                        case Ok(RespValue.Error(e)) => Err("Redis AUTH failed: ${e}")
                        case Ok(_)                  => Ok(())
                        case Err(e)                 => Err(e)
                    }
                case (None, Some(p)) =>
                    match execOnConn(c#respLimits, conn, "AUTH" :: p :: Nil) {
                        case Ok(RespValue.Error(e)) => Err("Redis AUTH failed: ${e}")
                        case Ok(_)                  => Ok(())
                        case Err(e)                 => Err(e)
                    }
                case _ => Ok(())
            };
            match authRes {
                case Err(e) =>
                    closeConn(conn);
                    Err(e)
                case Ok(()) =>
                    if (c#database > 0) {
                        match execOnConn(c#respLimits, conn, "SELECT" :: "${c#database}" :: Nil) {
                            case Ok(RespValue.Error(e)) =>
                                closeConn(conn);
                                Err("Redis SELECT ${c#database} failed: ${e}")
                            case Err(e) =>
                                closeConn(conn);
                                Err(e)
                            case Ok(_) => Ok(conn)
                        }
                    } else {
                        Ok(conn)
                    }
            }
        } catch {
            case ex: Exception =>
                closeSocketQuietly(activeSock.get());
                let raw = ex.getMessage();
                Err("Failed to connect to Redis at ${c#host}:${c#port}: ${if (Objects.isNull(raw)) "connection error" else raw}")
            case ex: Throwable =>
                closeSocketQuietly(activeSock.get());
                throw ex
        }
    }

    def execOnConn(limits: RespLimits, conn: RedisConn, args: List[String]): Result[String, RespValue] \ IO = {
        let RedisConn.RedisConn(_, bin, out) = conn;
        try {
            Protocol.writeCommand(out, args);
            out.flush();
            Protocol.readRespWithLimits(limits, bin)
        } catch {
            case ex: Exception =>
                let raw = ex.getMessage();
                Err("Redis I/O error: ${if (Objects.isNull(raw)) "socket error" else raw}")
        }
    }

    def closeConn(conn: RedisConn): Unit \ IO = {
        let RedisConn.RedisConn(sock, _, _) = conn;
        closeSocketQuietly(sock)
    }

}
