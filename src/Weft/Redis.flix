pub mod Weft.Redis {
    use Weft.Cache
    use Weft.PubSub
    use Weft.RateLimiter
    use Weft.Redis.Adapters
    use Weft.Redis.Protocol
    use Weft.Redis.RedisClient
    use Weft.Redis.RedisConfig
    use Weft.Redis.RespValue
    use Weft.SessionStore
    use Weft.Url

    import java.io.BufferedInputStream
    import java.io.OutputStream
    import java.lang.Exception
    import java.lang.InterruptedException
    import java.net.InetSocketAddress
    import java.net.Socket
    import java.net.URI
    import java.util.Objects
    import java.util.concurrent.LinkedBlockingDeque
    import java.util.concurrent.Semaphore
    import java.util.concurrent.TimeUnit
    import java.util.concurrent.atomic.AtomicBoolean
    import javax.net.ssl.SSLSocketFactory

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
            connectTimeoutMs = Int32,
            readTimeoutMs    = Int32,
            maxConnections   = Int32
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
            connectTimeoutMs = 5000,
            readTimeoutMs    = 5000,
            maxConnections   = 16
        })

    pub def make(host: String, port: Int32): RedisConfig =
        let RedisConfig.RedisConfig(r) = local(port);
        RedisConfig.RedisConfig({ host = host | r })

    ///
    /// Parses a standard `redis://[user:pass@]host[:port][/db]` or `rediss://...` URL.
    ///
    pub def fromUrl(rawUrl: String): Result[String, RedisConfig] =
        try {
            unsafe IO {
                let u = URI.create(String.trim(rawUrl));
                let schemeObj = u.getScheme();
                let scheme = if (Objects.isNull(schemeObj)) "" else String.toLowerCase(schemeObj);
                if (scheme != "redis" and scheme != "rediss")
                    Err("Redis URL must start with redis:// or rediss://")
                else {
                    let hostObj = u.getHost();
                    let host = if (Objects.isNull(hostObj) or String.isEmpty(hostObj)) "127.0.0.1" else hostObj;
                    let p = u.getPort();
                    let port = if (p > 0) p else 6379;
                    let userInfoObj = u.getRawUserInfo();
                    let (userOpt, passOpt) = if (Objects.isNull(userInfoObj) or String.isEmpty(userInfoObj)) {
                        (None, None)
                    } else {
                        match String.indexOfLeft({substr = ":"}, userInfoObj) {
                            case Some(idx) =>
                                let rawU = Url.decodePathSegment(String.sliceLeft({end = idx}, userInfoObj));
                                let rawP = Url.decodePathSegment(String.sliceRight({start = idx + 1}, userInfoObj));
                                (if (String.isEmpty(rawU)) None else Some(rawU), if (String.isEmpty(rawP)) None else Some(rawP))
                            case None =>
                                (None, Some(Url.decodePathSegment(userInfoObj)))
                        }
                    };
                    let pathObj = u.getPath();
                    let db = if (Objects.isNull(pathObj) or String.isEmpty(pathObj) or pathObj == "/") {
                        0
                    } else {
                        let stripped = match String.stripPrefix({substr = "/"}, pathObj) {
                            case Some(rest) => rest
                            case None       => pathObj
                        };
                        Option.getWithDefault(0, Int32.fromString(stripped))
                    };
                    Ok(RedisConfig.RedisConfig({
                        host             = host,
                        port             = port,
                        username         = userOpt,
                        password         = passOpt,
                        database         = Int32.max(0, db),
                        tls              = scheme == "rediss",
                        connectTimeoutMs = 5000,
                        readTimeoutMs    = 5000,
                        maxConnections   = 16
                    }))
                }
            }
        } catch {
            case ex: Exception =>
                let raw = ex.getMessage();
                Err("Invalid Redis URL: ${if (Objects.isNull(raw)) "parse error" else raw}")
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
    /// Reads and decodes one RESP2 value from `inStream`.
    ///
    pub def readResp(inStream: BufferedInputStream): Result[String, RespValue] \ IO =
        Protocol.readResp(inStream)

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
                case _: InterruptedException => false
            };
            if (not acquired)
                Err("Timed out waiting for a pooled Redis connection")
            else {
                let connRes = pollOrOpenConn(r#config, r#idle);
                match connRes {
                    case Err(e) =>
                        r#permits.release();
                        Err(e)
                    case Ok(conn) =>
                        let execRes = execOnConn(conn, args);
                        match execRes {
                            case Ok(respVal) =>
                                if (r#closed.get()) closeConn(conn)
                                else {
                                    let _ = r#idle.offerFirst(conn);
                                    ()
                                };
                                r#permits.release();
                                Ok(respVal)
                            case Err(e) =>
                                closeConn(conn);
                                r#permits.release();
                                Err(e)
                        }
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

    def pollOrOpenConn(cfg: RedisConfig, idle: LinkedBlockingDeque[RedisConn]): Result[String, RedisConn] \ IO = {
        let entry = idle.pollFirst();
        if (Objects.isNull(entry)) {
            openRawConn(cfg)
        } else {
            let RedisConn.RedisConn(sock, _, _) = entry;
            if (not sock.isClosed() and sock.isConnected())
                Ok(entry)
            else {
                closeConn(entry);
                pollOrOpenConn(cfg, idle)
            }
        }
    }

    def openRawConn(cfg: RedisConfig): Result[String, RedisConn] \ IO = {
        let RedisConfig.RedisConfig(c) = cfg;
        try {
            let rawSock: Socket = if (c#tls) {
                let ssf = SSLSocketFactory.getDefault();
                ssf.createSocket()
            } else {
                new Socket()
            };
            rawSock.connect(new InetSocketAddress(c#host, c#port), c#connectTimeoutMs);
            rawSock.setSoTimeout(c#readTimeoutMs);
            rawSock.setTcpNoDelay(true);
            let bin = new BufferedInputStream(rawSock.getInputStream());
            let out = rawSock.getOutputStream();
            let conn = RedisConn.RedisConn(rawSock, bin, out);

            let authRes = match (c#username, c#password) {
                case (Some(u), Some(p)) =>
                    match execOnConn(conn, "AUTH" :: u :: p :: Nil) {
                        case Ok(RespValue.Error(e)) => Err("Redis AUTH failed: ${e}")
                        case Ok(_)                  => Ok(())
                        case Err(e)                 => Err(e)
                    }
                case (None, Some(p)) =>
                    match execOnConn(conn, "AUTH" :: p :: Nil) {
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
                        match execOnConn(conn, "SELECT" :: "${c#database}" :: Nil) {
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
                let raw = ex.getMessage();
                Err("Failed to connect to Redis at ${c#host}:${c#port}: ${if (Objects.isNull(raw)) "connection error" else raw}")
        }
    }

    def execOnConn(conn: RedisConn, args: List[String]): Result[String, RespValue] \ IO = {
        let RedisConn.RedisConn(_, bin, out) = conn;
        try {
            Protocol.writeCommand(out, args);
            out.flush();
            Protocol.readResp(bin)
        } catch {
            case ex: Exception =>
                let raw = ex.getMessage();
                Err("Redis I/O error: ${if (Objects.isNull(raw)) "socket error" else raw}")
        }
    }

    def closeConn(conn: RedisConn): Unit \ IO = {
        let RedisConn.RedisConn(sock, _, _) = conn;
        try { sock.close() } catch { case _: Exception => () }
    }

}
