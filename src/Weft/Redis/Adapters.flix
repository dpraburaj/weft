pub mod Weft.Redis.Adapters {
    use Util.Json
    use Util.Json.FromJson
    use Util.Json.Json.{JObject, JString}
    use Util.Json.ToJson
    use Weft.Cache
    use Weft.PubSub
    use Weft.RateLimiter
    use Weft.Redis
    use Weft.Redis.RedisClient
    use Weft.Redis.RespValue
    use Weft.Session
    use Weft.Session.Data
    use Weft.SessionStore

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
        let renewScript =
            "if redis.call('get', KEYS[1]) == ARGV[1] then return redis.call('pexpire', KEYS[1], ARGV[2]) else return 0 end";
        let pullScript =
            "local v = redis.call('get', KEYS[1]); if v then redis.call('del', KEYS[1]) end; return v";
        run {
            f()
        } with handler Cache {
            def getRaw(key, _nowMs, k) =
                match Redis.get(client, dataKey(key)) {
                    case Ok(vOpt) => k(vOpt)
                    case Err(_)   => k(None)
                }
            def putRaw(key, value, expOpt, nowMs, k) = {
                let _ = match expOpt {
                    case None        => Redis.set(client, dataKey(key), value)
                    case Some(expMs) =>
                        let ttlMs = Int64.max(1i64, expMs - nowMs);
                        Redis.setPx(client, dataKey(key), value, ttlMs)
                };
                k()
            }
            def pullRaw(key, _nowMs, k) = {
                let dk = dataKey(key);
                let out = match Redis.command(client, "EVAL" :: pullScript :: "1" :: dk :: Nil) {
                    case Ok(RespValue.BulkString(s))   => Some(s)
                    case Ok(RespValue.SimpleString(s)) => Some(s)
                    case Ok(RespValue.Null)            => None
                    case Ok(RespValue.Error(msg)) if isEvalUnsupported(msg) =>
                        match Redis.get(client, dk) {
                            case Ok(Some(v)) =>
                                let _ = Redis.del(client, dk);
                                Some(v)
                            case _ => None
                        }
                    case _ => None
                };
                k(out)
            }
            def forget(key, k) = {
                let _ = Redis.del(client, dataKey(key));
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
                let acquired = match Redis.setNxPx(client, lk, owner, ttl) {
                    case Ok(true) => true
                    case Ok(false) =>
                        // Atomically renew own active lease via Lua (never GET+SET race!)
                        match Redis.command(client, "EVAL" :: renewScript :: "1" :: lk :: owner :: "${ttl}" :: Nil) {
                            case Ok(RespValue.Integer(n)) => n > 0i64
                            case _                        => false
                        }
                    case Err(_) => false
                };
                k(acquired)
            }
            def releaseLock(name, owner, k) = {
                let lk = lockKey(name);
                let released = match Redis.command(client, "EVAL" :: unlockScript :: "1" :: lk :: owner :: Nil) {
                    case Ok(RespValue.Integer(n)) => n > 0i64
                    case Ok(RespValue.Error(msg)) if isEvalUnsupported(msg) =>
                        // Only fall back when Redis explicitly disables EVAL (never on timeout/IO error!)
                        match Redis.get(client, lk) {
                            case Ok(Some(cur)) if cur == owner =>
                                match Redis.del(client, lk) {
                                    case Ok(n) => n > 0i64
                                    case Err(_) => false
                                }
                            case _ => false
                        }
                    case _ => false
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
                let found = match Redis.get(client, sessKey(id)) {
                    case Ok(Some(rawJson)) =>
                        match decodeSessionEnvelope(id, rawJson) {
                            case Some(s) if not Session.dataIsExpired(nowMs, s) => Some(s)
                            case _ => None
                        }
                    case _ => None
                };
                k(found)
            }
            def saveSession(session, k) = {
                let ttlMs = Int64.max(1000i64, Session.dataExpiresAtMs(session) - Session.dataUpdatedAtMs(session));
                let encoded = encodeSessionEnvelope(session);
                let _ = Redis.setPx(client, sessKey(Session.dataId(session)), encoded, ttlMs);
                k()
            }
            def updateSession(session, k) = {
                let ttlMs = Int64.max(1000i64, Session.dataExpiresAtMs(session) - Session.dataUpdatedAtMs(session));
                let encoded = encodeSessionEnvelope(session);
                let updated = match Redis.setPxXx(client, sessKey(Session.dataId(session)), encoded, ttlMs) {
                    case Ok(flag) => flag
                    case Err(_)   => false
                };
                k(updated)
            }
            def deleteSession(id, k) = {
                let _ = Redis.del(client, sessKey(id));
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
        let hitScript =
            "local c = redis.call('incr', KEYS[1]); " +
            "if c == 1 then redis.call('pexpire', KEYS[1], ARGV[1]) end; " +
            "local t = redis.call('pttl', KEYS[1]); " +
            "if t < 0 then redis.call('pexpire', KEYS[1], ARGV[1]); t = tonumber(ARGV[1]) end; " +
            "return {c, t}";
        run {
            f()
        } with handler RateLimiter {
            def hit(key, maxReqs, windowMs, nowMs, k) = {
                let safeMax = Int32.max(1, maxReqs);
                let safeWin = Int64.max(1i64, windowMs);
                let rk = rlKey(key);
                let mkDecision = (hits64, ttlRem) -> {
                    let safeTtl = Int64.max(1i64, ttlRem);
                    let resetAt = nowMs + safeTtl;
                    let hits = Int64.clampToInt32(min = 0, max = 2147483647, hits64);
                    if (hits <= safeMax)
                        RateLimiter.makeDecision(true, safeMax, safeMax - hits, resetAt, 0i64)
                    else
                        RateLimiter.makeDecision(false, safeMax, 0, resetAt, safeTtl)
                };
                let fallbackIncr = () -> match Redis.incr(client, rk) {
                    case Err(_) =>
                        RateLimiter.makeDecision(true, safeMax, safeMax - 1, nowMs + safeWin, 0i64)
                    case Ok(hits64) =>
                        let ttlRem = if (hits64 == 1i64) {
                            let _ = Redis.pexpire(client, rk, safeWin);
                            safeWin
                        } else {
                            match Redis.pttl(client, rk) {
                                case Ok(ms) if ms > 0i64 => ms
                                case _ =>
                                    let _ = Redis.pexpire(client, rk, safeWin);
                                    safeWin
                            }
                        };
                        mkDecision(hits64, ttlRem)
                };
                let decision = match Redis.command(client, "EVAL" :: hitScript :: "1" :: rk :: "${safeWin}" :: Nil) {
                    case Ok(RespValue.Array(RespValue.Integer(hits64) :: RespValue.Integer(ttlRem) :: Nil)) =>
                        mkDecision(hits64, ttlRem)
                    case Ok(RespValue.Error(msg)) if isEvalUnsupported(msg) =>
                        fallbackIncr()
                    case Ok(RespValue.Integer(0i64)) =>
                        // Lightweight mock servers that stub unrecognized EVAL with :0
                        fallbackIncr()
                    case _ =>
                        // Fail open on transient Redis outage rather than taking down traffic
                        RateLimiter.makeDecision(true, safeMax, safeMax - 1, nowMs + safeWin, 0i64)
                };
                k(decision)
            }
            def peek(key, maxReqs, windowMs, nowMs, k) = {
                let safeMax = Int32.max(1, maxReqs);
                let safeWin = Int64.max(1i64, windowMs);
                let rk = rlKey(key);
                let decision = match Redis.get(client, rk) {
                    case Ok(Some(raw)) =>
                        let hits = Option.getWithDefault(0, Int32.fromString(raw));
                        let ttlRem = match Redis.pttl(client, rk) {
                            case Ok(ms) if ms > 0i64 => ms
                            case _                   => safeWin
                        };
                        let rem = Int32.max(0, safeMax - hits);
                        let allowed = rem > 0;
                        RateLimiter.makeDecision(allowed, safeMax, rem, nowMs + ttlRem, if (allowed) 0i64 else ttlRem)
                    case _ =>
                        RateLimiter.makeDecision(true, safeMax, safeMax, nowMs + safeWin, 0i64)
                };
                k(decision)
            }
            def reset(key, k) = {
                let _ = Redis.del(client, rlKey(key));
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
                match Redis.publish(client, topic, message) {
                    case Ok(n)  => k(n)
                    case Err(_) => k(0)
                }
            def subscriberCount(_topic, k) = k(0)
        }

    // --- Internal Helpers ---

    def isEvalUnsupported(errMsg: String): Bool = {
        let low = String.toLowerCase(errMsg);
        String.contains({substr = "unknown command"}, low) or
        String.contains({substr = "not allowed"}, low) or
        String.contains({substr = "noscript"}, low)
    }

    // --- Internal Session Envelope Codec ---

    def encodeSessionEnvelope(s: Data): String =
        Json.toCompactString(JObject(Map#{
            "payload"       => JString(Session.encodePayload(s)),
            "expires_at_ms" => ToJson.toJson(Session.dataExpiresAtMs(s)),
            "created_at_ms" => ToJson.toJson(Session.dataCreatedAtMs(s)),
            "updated_at_ms" => ToJson.toJson(Session.dataUpdatedAtMs(s))
        }))

    def decodeSessionEnvelope(id: String, raw: String): Option[Data] =
        match Json.parse(raw) {
            case Err(_) => None
            case Ok(j) =>
                match (
                    (Result.toOption(FromJson.decodeAtKey("payload", j)): Option[String]),
                    (Result.toOption(FromJson.decodeAtKey("expires_at_ms", j)): Option[Int64]),
                    (Result.toOption(FromJson.decodeAtKey("created_at_ms", j)): Option[Int64]),
                    (Result.toOption(FromJson.decodeAtKey("updated_at_ms", j)): Option[Int64])
                ) {
                    case (Some(payloadStr), Some(exp), Some(created), Some(updated)) =>
                        match Session.decodePayload(payloadStr) {
                            case Ok((vals, fls)) => Some(Session.makeData(id, vals, fls, exp, created, updated))
                            case Err(_)          => None
                        }
                    case _ => None
                }
        }

}
