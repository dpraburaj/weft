pub mod Weft.Session {
    use Time.Clock
    use Util.Json
    use Util.Json.FromJson
    use Util.Json.Json.{JObject, JString}
    use Weft.App
    use Weft.Cookie
    use Weft.Cookie.SameSite
    use Weft.Random
    use Weft.Request
    use Weft.Response
    use Weft.Session
    use Weft.Session.Config
    use Weft.Session.Data
    use Weft.SessionStore

    ///
    /// Ambient algebraic effect for cookie-backed HTTP sessions with flash messages
    /// and session-ID rotation (to prevent session fixation on login).
    ///
    /// Sessions are created lazily: anonymous visitors who never mutate the session
    /// do not trigger `SessionStore.saveSession` or emit a `Set-Cookie` header.
    ///
    pub eff Session {
        def sessionId(): String
        def get(key: String): Option[String]
        def put(key: String, value: String): Unit
        def remove(key: String): Unit
        def clear(): Unit
        def regenerate(): String
        def putFlash(key: String, message: String): Unit
        def takeFlash(key: String): Option[String]
        def peekFlashes(): Map[String, String]
        def destroy(): Unit
    }

    // --- Session Configuration ---

    ///
    /// Configuration for signed cookie-backed sessions (`Middleware.session` / `Session.middleware`).
    ///
    pub enum Config {
        case Config({
            cookieName            = String,
            secret                = String,
            previousSecrets       = List[String],
            ttlSeconds            = Int32,
            maxLifetimeSeconds    = Option[Int32],
            slidingExpiration     = Bool,
            slidingRefreshSeconds = Option[Int32],
            path                  = String,
            domain                = Option[String],
            httpOnly              = Bool,
            secure                = Bool,
            sameSite              = SameSite
        })
    }

    ///
    /// Creates a `Session.Config` signed with `secret` and sensible defaults:
    /// - cookie `"weft_session"`, `Path=/`, `HttpOnly=true`, `SameSite=Lax`
    /// - 7-day TTL (`604800` seconds)
    /// - `Secure=false` by default for local HTTP dev (call `withSecure(true)` in HTTPS prod!)
    /// - Zero-downtime key rotation via `withPreviousSecret` / `withPreviousSecrets`
    /// - Optional sliding expiration via `withSlidingExpiration` / `withSlidingRefreshSeconds`
    ///
    pub def config(secret: String): Config =
        Config.Config({
            cookieName            = "weft_session",
            secret                = secret,
            previousSecrets       = Nil,
            ttlSeconds            = 604800,
            maxLifetimeSeconds    = None,
            slidingExpiration     = false,
            slidingRefreshSeconds = None,
            path                  = "/",
            domain                = None,
            httpOnly              = true,
            secure                = false,
            sameSite              = SameSite.Lax
        })

    pub def cookieName(cfg: Config): String            = let Config.Config(r) = cfg; r#cookieName
    pub def secret(cfg: Config): String                = let Config.Config(r) = cfg; r#secret
    pub def previousSecrets(cfg: Config): List[String] = let Config.Config(r) = cfg; r#previousSecrets
    pub def ttlSeconds(cfg: Config): Int32             = let Config.Config(r) = cfg; r#ttlSeconds
    pub def maxLifetimeSeconds(cfg: Config): Option[Int32] = let Config.Config(r) = cfg; r#maxLifetimeSeconds
    pub def slidingExpiration(cfg: Config): Bool       = let Config.Config(r) = cfg; r#slidingExpiration
    pub def slidingRefreshSeconds(cfg: Config): Int32 =
        let Config.Config(r) = cfg;
        match r#slidingRefreshSeconds {
            case Some(secs) => Int32.max(0, secs)
            case None       => Int32.max(1, r#ttlSeconds / 2)
        }
    pub def path(cfg: Config): String                  = let Config.Config(r) = cfg; r#path
    pub def domain(cfg: Config): Option[String]        = let Config.Config(r) = cfg; r#domain
    pub def httpOnly(cfg: Config): Bool                = let Config.Config(r) = cfg; r#httpOnly
    pub def secure(cfg: Config): Bool                  = let Config.Config(r) = cfg; r#secure
    pub def sameSite(cfg: Config): SameSite            = let Config.Config(r) = cfg; r#sameSite

    pub def withCookieName(name: String, cfg: Config): Config =
        let Config.Config(r) = cfg;
        Config.Config({ cookieName = name | r })

    ///
    /// Appends a retired signing secret so existing session cookies remain valid and are
    /// transparently re-signed with the primary `secret` on the user's next request.
    ///
    pub def withPreviousSecret(oldSecret: String, cfg: Config): Config =
        let Config.Config(r) = cfg;
        if (String.isEmpty(oldSecret))
            cfg
        else
            Config.Config({ previousSecrets = List.append(r#previousSecrets, oldSecret :: Nil) | r })

    ///
    /// Sets the ordered list of retired signing secrets accepted during key rotation.
    ///
    pub def withPreviousSecrets(oldSecrets: List[String], cfg: Config): Config =
        let Config.Config(r) = cfg;
        let nonEmpty = List.filter(s -> not String.isEmpty(s), oldSecrets);
        Config.Config({ previousSecrets = nonEmpty | r })

    pub def withTtlSeconds(secs: Int32, cfg: Config): Config =
        let Config.Config(r) = cfg;
        Config.Config({ ttlSeconds = Int32.max(1, secs) | r })

    ///
    /// Sets an absolute maximum session lifetime (in seconds from `createdAtMs`), even when
    /// `slidingExpiration` is enabled, so a stolen session cannot be renewed indefinitely.
    ///
    pub def withMaxLifetimeSeconds(secs: Int32, cfg: Config): Config =
        let Config.Config(r) = cfg;
        Config.Config({ maxLifetimeSeconds = Some(Int32.max(1, secs)) | r })

    ///
    /// Enables or disables sliding session expiration. When enabled, active sessions have
    /// their TTL and cookie `Max-Age` automatically extended once `slidingRefreshSeconds`
    /// (default: half of `ttlSeconds`) have elapsed since the last save.
    ///
    pub def withSlidingExpiration(flag: Bool, cfg: Config): Config =
        let Config.Config(r) = cfg;
        Config.Config({ slidingExpiration = flag | r })

    ///
    /// Enables sliding session expiration and sets the minimum interval (in seconds) between
    /// automatic TTL extensions (use `0` to extend on every authenticated request).
    ///
    pub def withSlidingRefreshSeconds(secs: Int32, cfg: Config): Config =
        let Config.Config(r) = cfg;
        Config.Config({
            slidingExpiration     = true,
            slidingRefreshSeconds = Some(Int32.max(0, secs))
            | r
        })

    pub def withPath(p: String, cfg: Config): Config =
        let Config.Config(r) = cfg;
        Config.Config({ path = p | r })

    pub def withDomain(d: String, cfg: Config): Config =
        let Config.Config(r) = cfg;
        Config.Config({ domain = Some(d) | r })

    pub def withHttpOnly(flag: Bool, cfg: Config): Config =
        let Config.Config(r) = cfg;
        Config.Config({ httpOnly = flag | r })

    pub def withSecure(flag: Bool, cfg: Config): Config =
        let Config.Config(r) = cfg;
        Config.Config({ secure = flag | r })

    pub def withSameSite(ss: SameSite, cfg: Config): Config =
        let Config.Config(r) = cfg;
        Config.Config({ sameSite = ss | r })

    // --- Session Snapshot Data ---

    ///
    /// Immutable snapshot of a persisted HTTP session.
    ///
    pub enum Data {
        case Data({
            id          = String,
            values      = Map[String, String],
            flashes     = Map[String, String],
            expiresAtMs = Int64,
            createdAtMs = Int64,
            updatedAtMs = Int64
        })
    }

    instance Eq[Data] {
        pub def eq(a: Data, b: Data): Bool =
            let Data.Data(x) = a;
            let Data.Data(y) = b;
            x#id == y#id and
            x#values == y#values and
            x#flashes == y#flashes and
            x#expiresAtMs == y#expiresAtMs and
            x#createdAtMs == y#createdAtMs and
            x#updatedAtMs == y#updatedAtMs
    }

    instance ToString[Data] {
        pub def toString(s: Data): String =
            "SessionData(id=<redacted>, expiresAtMs=${dataExpiresAtMs(s)}, values=${Map.size(dataValues(s))}, flashes=${Map.size(dataFlashes(s))})"
    }

    pub def makeData(
        id: String,
        values: Map[String, String],
        flashes: Map[String, String],
        expiresAtMs: Int64,
        createdAtMs: Int64,
        updatedAtMs: Int64
    ): Data =
        Data.Data({
            id          = id,
            values      = values,
            flashes     = flashes,
            expiresAtMs = expiresAtMs,
            createdAtMs = createdAtMs,
            updatedAtMs = updatedAtMs
        })

    pub def dataId(s: Data): String                  = let Data.Data(r) = s; r#id
    pub def dataValues(s: Data): Map[String, String] = let Data.Data(r) = s; r#values
    pub def dataFlashes(s: Data): Map[String, String]= let Data.Data(r) = s; r#flashes
    pub def dataExpiresAtMs(s: Data): Int64          = let Data.Data(r) = s; r#expiresAtMs
    pub def dataCreatedAtMs(s: Data): Int64          = let Data.Data(r) = s; r#createdAtMs
    pub def dataUpdatedAtMs(s: Data): Int64          = let Data.Data(r) = s; r#updatedAtMs

    pub def dataIsExpired(nowMs: Int64, s: Data): Bool =
        dataExpiresAtMs(s) <= nowMs

    ///
    /// Serializes `values` and `flashes` as a JSON string for SQL/external storage.
    ///
    pub def encodePayload(s: Data): String = {
        let valsObj = JObject(Map.map(JString, dataValues(s)));
        let flashObj = JObject(Map.map(JString, dataFlashes(s)));
        Json.toCompactString(
            JObject(Map#{
                "values"  => valsObj,
                "flashes" => flashObj
            })
        )
    }

    ///
    /// Decodes a JSON payload produced by `encodePayload` into `(values, flashes)`.
    ///
    pub def decodePayload(raw: String): Result[String, (Map[String, String], Map[String, String])] =
        match Json.parse(raw) {
            case Err(err) => Err("${err}")
            case Ok(j) =>
                let vals = decodeStringMap(Result.toOption(FromJson.getAtKey("values", j)));
                let fls = decodeStringMap(Result.toOption(FromJson.getAtKey("flashes", j)));
                Ok((vals, fls))
        }

    def decodeStringMap(opt: Option[Json]): Map[String, String] =
        match opt {
            case Some(JObject(m)) =>
                Map.foldLeftWithKey((acc, k, v) -> match v {
                    case JString(s) => Map.insert(k, s, acc)
                    case _          => acc
                }, Map.empty(), m)
            case _ => Map.empty()
        }

    ///
    /// Convenience helper: checks whether `key` exists in the current session.
    ///
    pub def contains(key: String): Bool \ Session =
        Option.nonEmpty(Session.get(key))

    ///
    /// Convenience helper: gets `key` from the session or returns `defaultVal`.
    ///
    pub def getOrDefault(key: String, defaultVal: String): String \ Session =
        Option.getWithDefault(defaultVal, Session.get(key))

    ///
    /// App-level middleware that discharges the `Session` effect using signed cookies
    /// and the configured `SessionStore`.
    ///
    /// Place AFTER `Middleware.errorJson` / `Middleware.errorHtml` so error responses
    /// and redirects still persist flash messages and session updates cleanly.
    ///
    pub def middleware(
        cfg: Config,
        app: App[ef]
    ): App[(ef - Session) + {SessionStore, Random, Clock}] = req ->
        runWithRequest(cfg, req, () -> app(req))

    ///
    /// Runs `f` with the `Session` effect populated from `req`'s signed session cookie,
    /// persisting any mutations to `SessionStore` and attaching the `Set-Cookie` header
    /// to the returned `Response`.
    ///
    pub def runWithRequest(
        cfg: Config,
        req: Request,
        f: Unit -> Response \ ef
    ): Response \ (ef - Session) + {SessionStore, Random, Clock} = {
        let nowMs = Clock.now();
        let incomingCookieOpt = Request.cookie(cookieName(cfg), req)
            |> Option.flatMap(Cookie.verifySignedRotating(
                secret(cfg),
                previousSecrets(cfg)
            ));
        let (loadedOpt, rotatedFromOldKey) = match incomingCookieOpt {
            case Some((sid, needsResign)) =>
                match SessionStore.loadSession(sid, nowMs) {
                    case None => (None, false)
                    case Some(s) =>
                        let exceedsAbsolute = match maxLifetimeSeconds(cfg) {
                            case None => false
                            case Some(maxSec) =>
                                let maxMs = Int32.toInt64(maxSec) * 1000i64;
                                (nowMs - dataCreatedAtMs(s)) >= maxMs
                        };
                        if (exceedsAbsolute) {
                            SessionStore.deleteSession(sid);
                            (None, false)
                        } else {
                            (Some(s), needsResign)
                        }
                }
            case None => (None, false)
        };

        region rc {
            let initId = Option.map(dataId, loadedOpt);
            let initValues = match loadedOpt {
                case Some(s) => dataValues(s)
                case None    => Map.empty()
            };
            let initFlashes = match loadedOpt {
                case Some(s) => dataFlashes(s)
                case None    => Map.empty()
            };
            let initCreatedAt = match loadedOpt {
                case Some(s) => dataCreatedAtMs(s)
                case None    => nowMs
            };

            let idRef = Ref.fresh(rc, initId);
            let valuesRef = Ref.fresh(rc, initValues);
            let flashesRef = Ref.fresh(rc, initFlashes);
            let createdAtRef = Ref.fresh(rc, initCreatedAt);
            let dirtyRef = Ref.fresh(rc, false);
            let destroyedRef = Ref.fresh(rc, false);
            let staleIdsRef = Ref.fresh(rc, Nil);

            let res = run {
                f()
            } with handler Session {
                def sessionId(k) = {
                    let sid = match Ref.get(idRef) {
                        case Some(existing) => existing
                        case None =>
                            let fresh = Random.tokenBase64Url(32);
                            Ref.put(Some(fresh), idRef);
                            Ref.put(true, dirtyRef);
                            Ref.put(false, destroyedRef);
                            fresh
                    };
                    k(sid)
                }
                def get(key, k) =
                    k(Map.get(key, Ref.get(valuesRef)))
                def put(key, value, k) = {
                    Ref.transform(m -> Map.insert(key, value, m), valuesRef);
                    Ref.put(true, dirtyRef);
                    Ref.put(false, destroyedRef);
                    k()
                }
                def remove(key, k) = {
                    if (Map.memberOf(key, Ref.get(valuesRef))) {
                        Ref.transform(m -> Map.remove(key, m), valuesRef);
                        Ref.put(true, dirtyRef)
                    } else ();
                    k()
                }
                def clear(k) = {
                    Ref.put(Map.empty(), valuesRef);
                    Ref.put(Map.empty(), flashesRef);
                    Ref.put(true, dirtyRef);
                    k()
                }
                def regenerate(k) = {
                    match Ref.get(idRef) {
                        case Some(oldId) =>
                            SessionStore.deleteSession(oldId);
                            Ref.transform(xs -> oldId :: xs, staleIdsRef)
                        case None => ()
                    };
                    let newId = Random.tokenBase64Url(32);
                    Ref.put(Some(newId), idRef);
                    Ref.put(true, dirtyRef);
                    Ref.put(false, destroyedRef);
                    k(newId)
                }
                def putFlash(key, message, k) = {
                    Ref.transform(m -> Map.insert(key, message, m), flashesRef);
                    Ref.put(true, dirtyRef);
                    Ref.put(false, destroyedRef);
                    k()
                }
                def takeFlash(key, k) = {
                    let fls = Ref.get(flashesRef);
                    match Map.get(key, fls) {
                        case None => k(None)
                        case Some(msg) =>
                            Ref.put(Map.remove(key, fls), flashesRef);
                            Ref.put(true, dirtyRef);
                            k(Some(msg))
                    }
                }
                def peekFlashes(k) =
                    k(Ref.get(flashesRef))
                def destroy(k) = {
                    match Ref.get(idRef) {
                        case Some(oldId) =>
                            SessionStore.deleteSession(oldId);
                            Ref.transform(xs -> oldId :: xs, staleIdsRef)
                        case None => ()
                    };
                    Ref.put(None, idRef);
                    Ref.put(Map.empty(), valuesRef);
                    Ref.put(Map.empty(), flashesRef);
                    Ref.put(false, dirtyRef);
                    Ref.put(true, destroyedRef);
                    k()
                }
            };

            // Delete any rotated or destroyed session IDs from the store
            List.forEach(oldId -> SessionStore.deleteSession(oldId), Ref.get(staleIdsRef));

            if (Ref.get(destroyedRef)) {
                let expired = buildExpiredCookie(cfg);
                Response.withCookie(expired, res)
            } else {
                let isDirty = Ref.get(dirtyRef);
                let slidingDue = if (slidingExpiration(cfg)) {
                    match loadedOpt {
                        case Some(existing) =>
                            let refreshIntervalMs = Int32.toInt64(slidingRefreshSeconds(cfg)) * 1000i64;
                            (Clock.now() - dataUpdatedAtMs(existing)) >= refreshIntervalMs
                        case None =>
                            false
                    }
                } else {
                    false
                };
                if (isDirty or slidingDue) {
                    let finalId = match Ref.get(idRef) {
                        case Some(sid) => sid
                        case None      => Random.tokenBase64Url(32)
                    };
                    let saveNow = Clock.now();
                    let createdAt = Ref.get(createdAtRef);
                    let ttlMs = Int32.toInt64(ttlSeconds(cfg)) * 1000i64;
                    let rawExpiresAt = saveNow + ttlMs;
                    let clampedExpiresAt = match maxLifetimeSeconds(cfg) {
                        case None         => rawExpiresAt
                        case Some(maxSec) =>
                            let absCap = createdAt + Int32.toInt64(maxSec) * 1000i64;
                            Int64.min(rawExpiresAt, absCap)
                    };
                    if (clampedExpiresAt <= saveNow) {
                        SessionStore.deleteSession(finalId);
                        let expired = buildExpiredCookie(cfg);
                        Response.withCookie(expired, res)
                    } else {
                        let data = makeData(
                            finalId,
                            Ref.get(valuesRef),
                            Ref.get(flashesRef),
                            clampedExpiresAt,
                            createdAt,
                            saveNow
                        );
                        let isUpdatingExisting = match loadedOpt {
                            case Some(orig) => dataId(orig) == finalId
                            case None       => false
                        };
                        let persisted = if (isUpdatingExisting) {
                            // Update in-place only if still present; prevents resurrecting a concurrently destroyed/rotated session
                            SessionStore.updateSession(data)
                        } else {
                            SessionStore.saveSession(data);
                            true
                        };
                        if (persisted) {
                            let remSecs = Int64.clampToInt32(min = 1, max = ttlSeconds(cfg), (clampedExpiresAt - saveNow + 999i64) / 1000i64);
                            let cookie = buildSessionCookieWithMaxAge(cfg, finalId, remSecs);
                            Response.withCookie(cookie, res)
                        } else {
                            res
                        }
                    }
                } else if (rotatedFromOldKey) {
                    // Transparently re-sign cookie with primary secret without rewriting the store
                    match Ref.get(idRef) {
                        case Some(sid) =>
                            let cookie = buildSessionCookie(cfg, sid);
                            Response.withCookie(cookie, res)
                        case None =>
                            res
                    }
                } else {
                    res
                }
            }
        }
    }

    ///
    /// 100% pure region-scoped `Session` handler for unit-testing handlers without
    /// `SessionStore`, `Random`, or `Clock`. Returns `(result, finalSessionValues)`.
    ///
    pub def runPure(
        initialValues: Map[String, String],
        f: Unit -> a \ ef
    ): (a, Map[String, String]) \ (ef - Session) =
        region rc {
            let sidRef = Ref.fresh(rc, "pure-session-1");
            let genRef = Ref.fresh(rc, 1);
            let valuesRef = Ref.fresh(rc, initialValues);
            let flashesRef = Ref.fresh(rc, Map.empty());
            let res = run {
                f()
            } with handler Session {
                def sessionId(k) = k(Ref.get(sidRef))
                def get(key, k)  = k(Map.get(key, Ref.get(valuesRef)))
                def put(key, value, k) = {
                    Ref.transform(m -> Map.insert(key, value, m), valuesRef);
                    k()
                }
                def remove(key, k) = {
                    Ref.transform(m -> Map.remove(key, m), valuesRef);
                    k()
                }
                def clear(k) = {
                    Ref.put(Map.empty(), valuesRef);
                    Ref.put(Map.empty(), flashesRef);
                    k()
                }
                def regenerate(k) = {
                    let n = Ref.get(genRef) + 1;
                    Ref.put(n, genRef);
                    let nextId = "pure-session-${n}";
                    Ref.put(nextId, sidRef);
                    k(nextId)
                }
                def putFlash(key, message, k) = {
                    Ref.transform(m -> Map.insert(key, message, m), flashesRef);
                    k()
                }
                def takeFlash(key, k) = {
                    let fls = Ref.get(flashesRef);
                    match Map.get(key, fls) {
                        case None => k(None)
                        case Some(msg) =>
                            Ref.put(Map.remove(key, fls), flashesRef);
                            k(Some(msg))
                    }
                }
                def peekFlashes(k) = k(Ref.get(flashesRef))
                def destroy(k) = {
                    Ref.put(Map.empty(), valuesRef);
                    Ref.put(Map.empty(), flashesRef);
                    k()
                }
            };
            (res, Ref.get(valuesRef))
        }

    // --- Internal Cookie Builders ---

    def buildSessionCookie(cfg: Config, sessionId: String): Cookie =
        buildSessionCookieWithMaxAge(cfg, sessionId, ttlSeconds(cfg))

    def buildSessionCookieWithMaxAge(cfg: Config, sessionId: String, maxAgeSecs: Int32): Cookie = {
        let c0 = Cookie.makeSigned(secret(cfg), cookieName(cfg), sessionId)
            |> Cookie.withPath(path(cfg))
            |> Cookie.withMaxAge(Int32.max(1, maxAgeSecs))
            |> Cookie.withHttpOnly(httpOnly(cfg))
            |> Cookie.withSecure(secure(cfg))
            |> Cookie.withSameSite(sameSite(cfg));
        match domain(cfg) {
            case Some(d) => Cookie.withDomain(d, c0)
            case None    => c0
        }
    }

    def buildExpiredCookie(cfg: Config): Cookie = {
        let c0 = Cookie.expired(cookieName(cfg))
            |> Cookie.withPath(path(cfg))
            |> Cookie.withHttpOnly(httpOnly(cfg))
            |> Cookie.withSecure(secure(cfg))
            |> Cookie.withSameSite(sameSite(cfg));
        match domain(cfg) {
            case Some(d) => Cookie.withDomain(d, c0)
            case None    => c0
        }
    }

}
