pub mod Weft.Redis {
    use Weft.Body
    use Weft.Cache
    use Weft.Json
    use Weft.PubSub
    use Weft.RateLimitDecision
    use Weft.RateLimiter
    use Weft.Redis
    use Weft.Redis.RedisClient
    use Weft.Redis.RedisConfig
    use Weft.Redis.RespValue
    use Weft.SessionData
    use Weft.SessionStore
    use Weft.Url

    import java.util.Objects
    import java.io.BufferedInputStream
    import java.io.ByteArrayOutputStream
    import java.io.InputStream
    import java.io.OutputStream
    import java.lang.Exception
    import java.lang.InterruptedException
    import java.lang.System
    import java.net.InetSocketAddress
    import java.net.Socket
    import java.net.URI
    import java.util.concurrent.LinkedBlockingDeque
    import java.util.concurrent.Semaphore
    import java.util.concurrent.TimeUnit
    import java.util.concurrent.atomic.AtomicBoolean
    import javax.net.ssl.SSLSocketFactory

    ///
    /// RESP2 protocol value used by `Weft.Redis`.
    ///
    pub enum RespValue with Eq {
        case SimpleString(String)
        case Error(String)
        case Integer(Int64)
        case BulkString(String)
        case Null
        case Array(List[RespValue])
    }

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

    // --- RESP2 Wire Protocol Codec (Pure & Testable) ---

    ///
    /// Encodes a Redis command argument list into a UTF-8 byte-accurate RESP2 array frame.
    ///
    pub def encodeCommand(args: List[String]): Vector[Int8] = region rc {
        let chunks = Ref.fresh(rc, Body.utf8Bytes("*${List.length(args)}\r\n") :: Nil);
        List.forEach(arg -> {
            let argBytes = Body.utf8Bytes(arg);
            let hdr = Body.utf8Bytes("$${Vector.length(argBytes)}\r\n");
            let crlf = Body.utf8Bytes("\r\n");
            Ref.transform(xs -> crlf :: argBytes :: hdr :: xs, chunks)
        }, args);
        let ordered = List.reverse(Ref.get(chunks));
        let total = List.foldLeft((acc, v) -> acc + Vector.length(v), 0, ordered);
        let arr = Array.repeat(rc, total, 0i8);
        def copyAll(off: Int32, xs: List[Vector[Int8]]): Unit \ Write[rc] = match xs {
            case Nil => ()
            case v :: rest =>
                let len = Vector.length(v);
                def copyVec(i: Int32): Unit \ Write[rc] =
                    if (i >= len) ()
                    else {
                        Array.put(Vector.get(i, v), off + i, arr);
                        copyVec(i + 1)
                    };
                copyVec(0);
                copyAll(off + len, rest)
        };
        copyAll(0, ordered);
        Array.toVector(arr)
    }

    ///
    /// Reads and decodes one RESP2 value from `inStream`.
    ///
    pub def readResp(inStream: BufferedInputStream): Result[String, RespValue] \ IO =
        match readLineCrlf(inStream) {
            case Err(e) => Err(e)
            case Ok(line) =>
                if (String.isEmpty(line))
                    Err("Empty RESP frame")
                else {
                    let prefix = String.charAt(0, line);
                    let rest = String.sliceRight({start = 1}, line);
                    if (prefix == '+')
                        Ok(RespValue.SimpleString(rest))
                    else if (prefix == '-')
                        Ok(RespValue.Error(rest))
                    else if (prefix == ':')
                        match Int64.fromString(rest) {
                            case Some(n) => Ok(RespValue.Integer(n))
                            case None    => Err("Invalid RESP integer: '${rest}'")
                        }
                    else if (prefix == '$')
                        match Int32.fromString(rest) {
                            case None => Err("Invalid RESP bulk length: '${rest}'")
                            case Some(len) if len < 0 => Ok(RespValue.Null)
                            case Some(len) =>
                                match readExactBytes(inStream, len) {
                                    case Err(e) => Err(e)
                                    case Ok(payload) =>
                                        // Consume trailing \r\n
                                        let _ = readExactBytes(inStream, 2);
                                        Ok(RespValue.BulkString(Body.utf8String(payload)))
                                }
                        }
                    else if (prefix == '*')
                        match Int32.fromString(rest) {
                            case None => Err("Invalid RESP array length: '${rest}'")
                            case Some(count) if count < 0 => Ok(RespValue.Null)
                            case Some(count) =>
                                def loop(rem: Int32, acc: List[RespValue]): Result[String, RespValue] \ IO =
                                    if (rem <= 0)
                                        Ok(RespValue.Array(List.reverse(acc)))
                                    else
                                        match readResp(inStream) {
                                            case Err(e) => Err(e)
                                            case Ok(v)  => loop(rem - 1, v :: acc)
                                        };
                                loop(count, Nil)
                        }
                    else
                        Err("Unexpected RESP prefix '${prefix}'")
                }
        }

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

    // --- Drop-In Weft Effect Handlers ---

    ///
    /// Discharges `Weft.Cache` against Redis/Valkey with native TTL expiration and atomic
    /// distributed locks (`SET key owner PX ttl NX` + owner-checked release).
    ///
    pub def runCache(
        client: RedisClient,
        keyPrefix: String,
        f: Unit -> a \ ef
    ): a \ (ef - Cache) + IO = {
        let pfx = if (String.isEmpty(keyPrefix)) "weft" else keyPrefix;
        let dataKey = k -> "${pfx}:c:${k}";
        let lockKey = k -> "${pfx}:lock:${k}";
        let unlockScript =
            "if redis.call('get', KEYS[1]) == ARGV[1] then return redis.call('del', KEYS[1]) else return 0 end";
        run {
            f()
        } with handler Cache {
            def getRaw(key, _nowMs, k) =
                match get(client, dataKey(key)) {
                    case Ok(vOpt) => k(vOpt)
                    case Err(_)   => k(None)
                }
            def putRaw(key, value, expOpt, k) = {
                let _ = match expOpt {
                    case None => set(client, dataKey(key), value)
                    case Some(expMs) =>
                        let ttl = Int64.max(1i64, expMs - System.currentTimeMillis());
                        setPx(client, dataKey(key), value, ttl)
                };
                k()
            }
            def forget(key, k) = {
                let _ = del(client, dataKey(key));
                k()
            }
            def clear(k) = {
                // Scoped safe no-op (never issues global FLUSHDB unexpectedly)
                k()
            }
            def pruneExpired(_nowMs, k) =
                // Redis evicts TTL-expired keys automatically
                k(0)
            def acquireLock(name, owner, expMs, nowMs, k) = {
                let ttl = Int64.max(1i64, expMs - nowMs);
                let lk = lockKey(name);
                let acquired = match setNxPx(client, lk, owner, ttl) {
                    case Ok(true) => true
                    case Ok(false) =>
                        // Allow lock owner to renew its own active lease
                        match get(client, lk) {
                            case Ok(Some(curOwner)) if curOwner == owner =>
                                let _ = setPx(client, lk, owner, ttl);
                                true
                            case _ => false
                        }
                    case Err(_) => false
                };
                k(acquired)
            }
            def releaseLock(name, owner, k) = {
                let lk = lockKey(name);
                let released = match command(client, "EVAL" :: unlockScript :: "1" :: lk :: owner :: Nil) {
                    case Ok(RespValue.Integer(n)) => n > 0i64
                    case _ =>
                        // Fallback if server disables EVAL
                        match get(client, lk) {
                            case Ok(Some(cur)) if cur == owner =>
                                match del(client, lk) {
                                    case Ok(n) => n > 0i64
                                    case Err(_) => false
                                }
                            case _ => false
                        }
                };
                k(released)
            }
        }
    }

    ///
    /// Discharges `Weft.SessionStore` against Redis/Valkey with native TTL expiration.
    ///
    pub def runSessionStore(
        client: RedisClient,
        keyPrefix: String,
        f: Unit -> a \ ef
    ): a \ (ef - SessionStore) + IO = {
        let pfx = if (String.isEmpty(keyPrefix)) "weft" else keyPrefix;
        let sessKey = sid -> "${pfx}:sess:${sid}";
        run {
            f()
        } with handler SessionStore {
            def loadSession(id, nowMs, k) = {
                let found = match get(client, sessKey(id)) {
                    case Ok(Some(rawJson)) =>
                        match decodeSessionEnvelope(id, rawJson) {
                            case Some(s) if not SessionData.isExpired(nowMs, s) => Some(s)
                            case _ => None
                        }
                    case _ => None
                };
                k(found)
            }
            def saveSession(session, k) = {
                let ttlMs = Int64.max(1000i64, SessionData.expiresAtMs(session) - SessionData.updatedAtMs(session));
                let encoded = encodeSessionEnvelope(session);
                let _ = setPx(client, sessKey(SessionData.id(session)), encoded, ttlMs);
                k()
            }
            def deleteSession(id, k) = {
                let _ = del(client, sessKey(id));
                k()
            }
            def pruneExpired(_nowMs, k) =
                k(0)
        }
    }

    ///
    /// Discharges `Weft.RateLimiter` against Redis/Valkey using atomic `INCR` + `PEXPIRE`
    /// fixed-window counters shared cleanly across all application replicas.
    ///
    pub def runRateLimiter(
        client: RedisClient,
        keyPrefix: String,
        f: Unit -> a \ ef
    ): a \ (ef - RateLimiter) + IO = {
        let pfx = if (String.isEmpty(keyPrefix)) "weft" else keyPrefix;
        let rlKey = k -> "${pfx}:rl:${k}";
        run {
            f()
        } with handler RateLimiter {
            def hit(key, maxReqs, windowMs, nowMs, k) = {
                let safeMax = Int32.max(1, maxReqs);
                let safeWin = Int64.max(1i64, windowMs);
                let rk = rlKey(key);
                let decision = match incr(client, rk) {
                    case Err(_) =>
                        // Fail open on transient Redis outage rather than taking down traffic
                        RateLimitDecision.make(true, safeMax, safeMax - 1, nowMs + safeWin, 0i64)
                    case Ok(hits64) =>
                        let ttlRem = if (hits64 == 1i64) {
                            let _ = pexpire(client, rk, safeWin);
                            safeWin
                        } else {
                            match pttl(client, rk) {
                                case Ok(ms) if ms > 0i64 => ms
                                case _ =>
                                    let _ = pexpire(client, rk, safeWin);
                                    safeWin
                            }
                        };
                        let resetAt = nowMs + ttlRem;
                        let hits = Int64.clampToInt32(min = 0, max = 2147483647, hits64);
                        if (hits <= safeMax)
                            RateLimitDecision.make(true, safeMax, safeMax - hits, resetAt, 0i64)
                        else
                            RateLimitDecision.make(false, safeMax, 0, resetAt, ttlRem)
                };
                k(decision)
            }
            def peek(key, maxReqs, windowMs, nowMs, k) = {
                let safeMax = Int32.max(1, maxReqs);
                let safeWin = Int64.max(1i64, windowMs);
                let rk = rlKey(key);
                let decision = match get(client, rk) {
                    case Ok(Some(raw)) =>
                        let hits = Option.getWithDefault(0, Int32.fromString(raw));
                        let ttlRem = match pttl(client, rk) {
                            case Ok(ms) if ms > 0i64 => ms
                            case _                   => safeWin
                        };
                        let rem = Int32.max(0, safeMax - hits);
                        let allowed = rem > 0;
                        RateLimitDecision.make(allowed, safeMax, rem, nowMs + ttlRem, if (allowed) 0i64 else ttlRem)
                    case _ =>
                        RateLimitDecision.make(true, safeMax, safeMax, nowMs + safeWin, 0i64)
                };
                k(decision)
            }
            def reset(key, k) = {
                let _ = del(client, rlKey(key));
                k()
            }
            def pruneExpired(_nowMs, k) =
                k(0)
        }
    }

    ///
    /// Discharges `Weft.PubSub` by publishing messages to Redis/Valkey channels via `PUBLISH`.
    ///
    pub def runPubSub(client: RedisClient, f: Unit -> a \ ef): a \ (ef - PubSub) + IO =
        run {
            f()
        } with handler PubSub {
            def publish(topic, message, k) =
                match publish(client, topic, message) {
                    case Ok(n)  => k(n)
                    case Err(_) => k(0)
                }
            def subscriberCount(_topic, k) = k(0)
        }

    // --- Internal Socket, Pool & Session Envelope Helpers ---

    def encodeSessionEnvelope(s: SessionData): String =
        Json.encode(Json.obj(
            ("payload",       Json.str(SessionData.encodePayload(s))) ::
            ("expires_at_ms", Json.int64(SessionData.expiresAtMs(s))) ::
            ("created_at_ms", Json.int64(SessionData.createdAtMs(s))) ::
            ("updated_at_ms", Json.int64(SessionData.updatedAtMs(s))) ::
            Nil
        ))

    def decodeSessionEnvelope(id: String, raw: String): Option[SessionData] =
        match Json.parse(raw) {
            case Err(_) => None
            case Ok(j) =>
                match (
                    Option.flatMap(Json.asString, Json.getField("payload", j)),
                    Option.flatMap(Json.asInt64, Json.getField("expires_at_ms", j)),
                    Option.flatMap(Json.asInt64, Json.getField("created_at_ms", j)),
                    Option.flatMap(Json.asInt64, Json.getField("updated_at_ms", j))
                ) {
                    case (Some(payloadStr), Some(exp), Some(created), Some(updated)) =>
                        match SessionData.decodePayload(payloadStr) {
                            case Ok((vals, fls)) => Some(SessionData.make(id, vals, fls, exp, created, updated))
                            case Err(_)          => None
                        }
                    case _ => None
                }
        }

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
            let encoded = encodeCommand(args);
            region rc {
                out.write(Vector.toArray(rc, encoded))
            };
            out.flush();
            readResp(bin)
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

    def readLineCrlf(inStream: BufferedInputStream): Result[String, String] \ IO = {
        let baos = new ByteArrayOutputStream();
        def loop(): Result[String, String] \ IO = {
            let b = inStream.read();
            if (b < 0)
                Err("Unexpected EOF reading RESP line")
            else if (b == 13) {
                let next = inStream.read();
                if (next == 10) {
                    let bytes = baos.toByteArray();
                    Ok(Body.utf8String(unsafe Read[Global] as IO { Array.toVector(bytes) }))
                }
                else if (next < 0)
                    Err("Unexpected EOF after CR in RESP line")
                else {
                    baos.write(13);
                    baos.write(next);
                    loop()
                }
            } else {
                baos.write(b);
                loop()
            }
        };
        loop()
    }

    def readExactBytes(inStream: BufferedInputStream, count: Int32): Result[String, Vector[Int8]] \ IO =
        if (count <= 0)
            Ok(Vector.empty())
        else region rc {
            let buf: Array[Int8, rc] = Array.repeat(rc, count, 0i8);
            def loop(off) =
                if (off >= count)
                    Ok(Array.toVector(buf))
                else {
                    let n = inStream.read(buf, off, count - off);
                    if (n < 0)
                        Err("Unexpected EOF reading RESP bulk payload")
                    else
                        loop(off + n)
                };
            loop(0)
        }

}
