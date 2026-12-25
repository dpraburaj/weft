pub mod Weft.RateLimiter {
    use Time.Clock
    use Util.Json.Json.{JObject, JString}
    use Util.Json.ToJson
    use Weft.Accept
    use Weft.App
    use Weft.Db
    use Weft.DbError
    use Weft.Handler
    use Weft.HttpError
    use Weft.Migration
    use Weft.RateLimiter
    use Weft.RateLimiter.Config
    use Weft.RateLimiter.Decision
    use Weft.RateLimiter.Memory
    use Weft.Req
    use Weft.Request
    use Weft.Response
    use Weft.Row
    use Weft.SqlValue
    use Weft.Status

    import java.lang.{Long => JLong}
    import java.lang.{Object => JObject}
    import java.lang.Throwable
    import java.util.Comparator
    import java.util.Objects
    import java.util.PriorityQueue
    import java.util.concurrent.ConcurrentHashMap
    import java.util.concurrent.locks.ReentrantLock

    ///
    /// Algebraic effect for fixed-window rate limiting and throttling.
    ///
    /// Handles per-IP, per-user, or per-action throttling across:
    /// - `RateLimiter.runPure` (100% pure region-scoped handler for zero-IO tests)
    /// - `RateLimiter.runInMemory` (thread-safe concurrent store for virtual-thread servers)
    /// - `RateLimiter.runWithDb` (persistent SQL backend via `Weft.Db`)
    ///
    pub eff RateLimiter {
        def hit(key: String, maxRequests: Int32, windowMs: Int64, nowMs: Int64): Decision
        def peek(key: String, maxRequests: Int32, windowMs: Int64, nowMs: Int64): Decision
        def reset(key: String): Unit
        def pruneExpired(nowMs: Int64): Int32
    }

    // --- Store, Config & Decision Types ---

    ///
    /// Thread-safe concurrent in-memory rate limiter store for virtual-thread servers.
    /// Backed by a `ConcurrentHashMap` for O(1) lookups and a lazy min-heap (`PriorityQueue`)
    /// for O(log N) expiry eviction without O(N) full-map scans under the write lock.
    ///
    pub enum Memory {
        case Memory({
            maxEntries = Int32,
            buckets    = ConcurrentHashMap[String, JObject],
            expiryHeap = PriorityQueue[JObject],
            writeLock  = ReentrantLock
        })
    }

    ///
    /// Fixed-window rate limit policy (`maxRequests` per `windowMs` milliseconds).
    ///
    pub enum Config {
        case Config({
            maxRequests = Int32,
            windowMs    = Int64,
            keyPrefix   = String
        })
    }

    instance Eq[Config] {
        pub def eq(a: Config, b: Config): Bool =
            let Config.Config(x) = a;
            let Config.Config(y) = b;
            x#maxRequests == y#maxRequests and
            x#windowMs == y#windowMs and
            x#keyPrefix == y#keyPrefix
    }

    pub def config(maxRequests: Int32, windowMs: Int64): Config =
        Config.Config({
            maxRequests = Int32.max(1, maxRequests),
            windowMs    = Int64.max(1i64, windowMs),
            keyPrefix   = "rl"
        })

    pub def perSecond(maxRequests: Int32): Config =
        config(maxRequests, 1000i64)

    pub def perMinute(maxRequests: Int32): Config =
        config(maxRequests, 60000i64)

    pub def perHour(maxRequests: Int32): Config =
        config(maxRequests, 3600000i64)

    pub def maxRequests(cfg: Config): Int32 = let Config.Config(r) = cfg; r#maxRequests
    pub def windowMs(cfg: Config): Int64    = let Config.Config(r) = cfg; r#windowMs
    pub def keyPrefix(cfg: Config): String  = let Config.Config(r) = cfg; r#keyPrefix

    pub def withPrefix(prefix: String, cfg: Config): Config =
        let Config.Config(r) = cfg;
        Config.Config({ keyPrefix = prefix | r })

    ///
    /// Builds the namespaced bucket key (`"<prefix>:<key>"`).
    ///
    pub def scopedKey(key: String, cfg: Config): String =
        let p = keyPrefix(cfg);
        if (String.isEmpty(p)) key else "${p}:${key}"

    ///
    /// Immutable outcome of a rate-limit check for a single key and window.
    ///
    pub enum Decision {
        case Decision({
            allowed      = Bool,
            limit        = Int32,
            remaining    = Int32,
            resetAtMs    = Int64,
            retryAfterMs = Int64
        })
    }

    instance Eq[Decision] {
        pub def eq(a: Decision, b: Decision): Bool =
            let Decision.Decision(x) = a;
            let Decision.Decision(y) = b;
            x#allowed == y#allowed and
            x#limit == y#limit and
            x#remaining == y#remaining and
            x#resetAtMs == y#resetAtMs and
            x#retryAfterMs == y#retryAfterMs
    }

    pub def makeDecision(
        allowed: Bool,
        limit: Int32,
        remaining: Int32,
        resetAtMs: Int64,
        retryAfterMs: Int64
    ): Decision =
        Decision.Decision({
            allowed      = allowed,
            limit        = Int32.max(0, limit),
            remaining    = Int32.max(0, remaining),
            resetAtMs    = resetAtMs,
            retryAfterMs = Int64.max(0i64, retryAfterMs)
        })

    pub def isAllowed(d: Decision): Bool          = let Decision.Decision(r) = d; r#allowed
    pub def isBlocked(d: Decision): Bool          = not isAllowed(d)
    pub def limit(d: Decision): Int32             = let Decision.Decision(r) = d; r#limit
    pub def decisionRemaining(d: Decision): Int32 = let Decision.Decision(r) = d; r#remaining
    pub def resetAtMs(d: Decision): Int64         = let Decision.Decision(r) = d; r#resetAtMs
    pub def retryAfterMs(d: Decision): Int64      = let Decision.Decision(r) = d; r#retryAfterMs

    ///
    /// Window reset timestamp in whole Unix seconds (suitable for `X-RateLimit-Reset`).
    ///
    pub def resetAtSeconds(d: Decision): Int64 =
        (resetAtMs(d) + 999i64) / 1000i64

    ///
    /// Ceiling retry delay in seconds (`0` when allowed, at least `1` when blocked).
    /// Suitable for the HTTP `Retry-After` header.
    ///
    pub def retryAfterSeconds(d: Decision): Int64 =
        if (isAllowed(d))
            0i64
        else
            Int64.max(1i64, (retryAfterMs(d) + 999i64) / 1000i64)

    ///
    /// Attaches standard `X-RateLimit-Limit`, `X-RateLimit-Remaining`, `X-RateLimit-Reset`
    /// headers (and `Retry-After` when blocked) to `res`.
    ///
    pub def applyHeaders(d: Decision, res: Response): Response = {
        let r1 = res
            |> Response.withHeader("X-RateLimit-Limit", "${limit(d)}")
            |> Response.withHeader("X-RateLimit-Remaining", "${decisionRemaining(d)}")
            |> Response.withHeader("X-RateLimit-Reset", "${resetAtSeconds(d)}");
        if (isBlocked(d))
            Response.withHeader("Retry-After", "${retryAfterSeconds(d)}", r1)
        else
            r1
    }

    // --- Ergonomic Helpers ---

    ///
    /// Records one attempt against `key` using `cfg` and `Clock.now()`, returning the
    /// resulting `RateLimiter.Decision`.
    ///
    pub def check(cfg: Config, key: String): Decision \ {RateLimiter, Clock} =
        RateLimiter.hit(
            scopedKey(key, cfg),
            maxRequests(cfg),
            windowMs(cfg),
            Clock.now()
        )

    ///
    /// Records one attempt and returns `true` if allowed or `false` if throttled.
    ///
    pub def attempt(cfg: Config, key: String): Bool \ {RateLimiter, Clock} =
        isAllowed(check(cfg, key))

    ///
    /// Inspects the remaining allowance for `key` without consuming a hit.
    ///
    pub def inspect(cfg: Config, key: String): Decision \ {RateLimiter, Clock} =
        RateLimiter.peek(
            scopedKey(key, cfg),
            maxRequests(cfg),
            windowMs(cfg),
            Clock.now()
        )

    ///
    /// Returns the number of remaining requests allowed in the current window for `key`.
    ///
    pub def remaining(cfg: Config, key: String): Int32 \ {RateLimiter, Clock} =
        decisionRemaining(inspect(cfg, key))

    ///
    /// Resets the rate-limit bucket for `key` under `cfg`.
    ///
    pub def clear(cfg: Config, key: String): Unit \ RateLimiter =
        RateLimiter.reset(scopedKey(key, cfg))

    ///
    /// Enforces `cfg` for `key`, raising `429 Too Many Requests` via `HttpError` when exceeded.
    /// Ideal inside login, OTP, or password-reset handlers.
    ///
    pub def enforce(cfg: Config, key: String): Decision \ {RateLimiter, Clock, HttpError} = {
        let d = check(cfg, key);
        if (isAllowed(d))
            d
        else {
            let secs = retryAfterSeconds(d);
            HttpError.tooManyRequests("Too many requests. Please retry after ${secs}s.")
        }
    }

    // --- Pure Window Evaluation Helper ---

    def evalHit(
        existing: Option[(Int32, Int64)],
        maxRequests: Int32,
        windowMs: Int64,
        nowMs: Int64
    ): (Decision, (Int32, Int64)) = {
        let safeMax = Int32.max(1, maxRequests);
        let safeWin = Int64.max(1i64, windowMs);
        let (curHits, resetAt) = match existing {
            case Some((hits, resetMs)) if nowMs < resetMs => (hits, resetMs)
            case _                                        => (0, nowMs + safeWin)
        };
        if (curHits < safeMax) {
            let nextHits = curHits + 1;
            let rem = safeMax - nextHits;
            (makeDecision(true, safeMax, rem, resetAt, 0i64), (nextHits, resetAt))
        } else {
            let retryMs = Int64.max(0i64, resetAt - nowMs);
            (makeDecision(false, safeMax, 0, resetAt, retryMs), (curHits, resetAt))
        }
    }

    def evalPeek(
        existing: Option[(Int32, Int64)],
        maxRequests: Int32,
        windowMs: Int64,
        nowMs: Int64
    ): Decision = {
        let safeMax = Int32.max(1, maxRequests);
        let safeWin = Int64.max(1i64, windowMs);
        match existing {
            case Some((hits, resetMs)) if nowMs < resetMs =>
                let rem = Int32.max(0, safeMax - hits);
                let allowed = rem > 0;
                let retryMs = if (allowed) 0i64 else Int64.max(0i64, resetMs - nowMs);
                makeDecision(allowed, safeMax, rem, resetMs, retryMs)
            case _ =>
                makeDecision(true, safeMax, safeMax, nowMs + safeWin, 0i64)
        }
    }

    // --- Shared Pure In-Memory State Machine ---

    type alias BucketMap = Map[String, (Int32, Int64)]

    def evictOldestBucket(m: BucketMap): BucketMap = {
        let victimOpt = Map.foldLeftWithKey((acc, k, v) -> {
            let (_, resetMs) = v;
            match acc {
                case None => Some((k, resetMs))
                case Some((_, bestReset)) if resetMs < bestReset => Some((k, resetMs))
                case _ => acc
            }
        }, None, m);
        match victimOpt {
            case Some((k, _)) => Map.remove(k, m)
            case None         => m
        }
    }

    def stepHit(
        maxEntriesOpt: Option[Int32],
        key: String,
        maxReqs: Int32,
        winMs: Int64,
        nowMs: Int64,
        m: BucketMap
    ): (Decision, BucketMap) = {
        let existing = Map.get(key, m);
        let (decision, nextState) = evalHit(existing, maxReqs, winMs, nowMs);
        let prepared = match maxEntriesOpt {
            case Some(maxEntries) if Option.isEmpty(existing) and Map.size(m) >= maxEntries =>
                let pruned = Map.filter(match (_, resetMs) -> nowMs < resetMs, m);
                if (Map.size(pruned) < maxEntries) pruned else evictOldestBucket(pruned)
            case _ =>
                m
        };
        (decision, Map.insert(key, nextState, prepared))
    }

    def stepPeek(key: String, maxReqs: Int32, winMs: Int64, nowMs: Int64, m: BucketMap): Decision =
        evalPeek(Map.get(key, m), maxReqs, winMs, nowMs)

    def stepReset(key: String, m: BucketMap): (Unit, BucketMap) =
        ((), Map.remove(key, m))

    def stepPruneExpired(nowMs: Int64, m: BucketMap): (Int32, BucketMap) = {
        let remaining = Map.filter(match (_, resetMs) -> nowMs < resetMs, m);
        (Map.size(m) - Map.size(remaining), remaining)
    }

    def modifyRef(stateRef: Ref[s, rc], step: s -> (b, s)): b \ {Read[rc], Write[rc]} = {
        let (res, next) = step(Ref.get(stateRef));
        Ref.put(next, stateRef);
        res
    }

    // --- 1. Pure Region-Scoped Backend (Zero IO!) ---

    ///
    /// 100% pure in-memory `RateLimiter` handler backed by a local `region rc`.
    /// Pairs with `TestEffects.runFixedClock` / `runSteppingClock` for deterministic tests.
    ///
    pub def runPure(f: Unit -> a \ ef): a \ (ef - RateLimiter) =
        region rc {
            let buckets = Ref.fresh(rc, Map.empty());
            run {
                f()
            } with handler RateLimiter {
                def hit(key, maxReqs, winMs, nowMs, k)  = k(modifyRef(buckets, m -> stepHit(None, key, maxReqs, winMs, nowMs, m)))
                def peek(key, maxReqs, winMs, nowMs, k) = k(stepPeek(key, maxReqs, winMs, nowMs, Ref.get(buckets)))
                def reset(key, k)                       = k(modifyRef(buckets, m -> stepReset(key, m)))
                def pruneExpired(nowMs, k)              = k(modifyRef(buckets, m -> stepPruneExpired(nowMs, m)))
            }
        }

    // --- 2. Thread-Safe O(1)/O(log N) Concurrent In-Memory Backend ---

    def makeResetComparator(): Comparator[JObject] \ IO =
        new Comparator[JObject] {
            def compare(_this: Comparator[JObject], a: JObject, b: JObject): Int32 = {
                let (resetA, _): (Int64, String) = unchecked_cast(a as (Int64, String));
                let (resetB, _): (Int64, String) = unchecked_cast(b as (Int64, String));
                JLong.compare(resetA, resetB)
            }
        }

    ///
    /// Creates a thread-safe bounded in-memory rate limiter store (default capacity: 100,000 buckets)
    /// for concurrent virtual-thread servers.
    ///
    pub def makeInMemory(): Memory \ IO =
        makeInMemoryWithCapacity(100000)

    ///
    /// Creates a thread-safe in-memory rate limiter store bounded to at most `maxEntries` buckets,
    /// pruning expired windows and evicting in O(log N) while preferring unblocked buckets over
    /// active lockouts.
    ///
    pub def makeInMemoryWithCapacity(maxEntries: Int32): Memory \ IO =
        Memory.Memory({
            maxEntries = Int32.max(1, maxEntries),
            buckets    = new ConcurrentHashMap(),
            expiryHeap = new PriorityQueue(64, makeResetComparator()),
            writeLock  = new ReentrantLock()
        })

    def evictRateBucketLocked(
        nowMs: Int64,
        maxEntries: Int32,
        buckets: ConcurrentHashMap[String, JObject],
        heap: PriorityQueue[JObject]
    ): Unit \ IO = {
        // 1. Drain expired entries from the top of the min-heap in O(log N) each
        def popExpired(): Unit \ IO = {
            let head = heap.peek();
            if (Objects.isNull(head)) ()
            else {
                let (resetMs, key): (Int64, String) = unchecked_cast(head as (Int64, String));
                let curRaw = buckets.get(key);
                if (Objects.isNull(curRaw)) {
                    let _ = heap.poll();
                    popExpired()
                } else {
                    let (_, curReset, _): (Int32, Int64, Bool) = unchecked_cast(curRaw as (Int32, Int64, Bool));
                    if (curReset != resetMs) {
                        let _ = heap.poll();
                        popExpired()
                    } else if (nowMs >= resetMs) {
                        let _ = heap.poll();
                        let _ = buckets.remove(key, curRaw);
                        popExpired()
                    } else ()
                }
            }
        };
        popExpired();

        // 2. If still at capacity, scan the expiry heap to evict the earliest-expiring
        //    UNBLOCKED bucket before ever evicting an active lockout bucket, preventing
        //    dummy-lockout heap-prefix attacks from evicting a locked-out target account.
        if (buckets.size() >= maxEntries) {
            def probe(rem: Int32, deferredBlocked: List[JObject]): Unit \ IO = {
                let top = if (rem <= 0) unchecked_cast(null as JObject) else heap.poll();
                if (Objects.isNull(top)) {
                    // Fallback: evict the earliest blocked entry only if NO unblocked entries were found
                    match List.reverse(deferredBlocked) {
                        case firstBlocked :: restBlocked =>
                            let (_, bKey): (Int64, String) = unchecked_cast(firstBlocked as (Int64, String));
                            let _ = buckets.remove(bKey);
                            List.forEach(item -> { let _ = heap.offer(item); () }, restBlocked)
                        case Nil => ()
                    }
                } else {
                    let (resetMs, key): (Int64, String) = unchecked_cast(top as (Int64, String));
                    let curRaw = buckets.get(key);
                    if (Objects.isNull(curRaw)) {
                        probe(rem - 1, deferredBlocked)
                    } else {
                        let (_, curReset, isBlocked): (Int32, Int64, Bool) = unchecked_cast(curRaw as (Int32, Int64, Bool));
                        if (curReset != resetMs) {
                            probe(rem - 1, deferredBlocked)
                        } else if (not isBlocked) {
                            let _ = buckets.remove(key, curRaw);
                            List.forEach(item -> { let _ = heap.offer(item); () }, deferredBlocked)
                        } else {
                            probe(rem - 1, top :: deferredBlocked)
                        }
                    }
                }
            };
            probe(heap.size() + 1, Nil)
        } else ()
    }

    def maybeCompactRateHeapLocked(
        maxEntries: Int32,
        buckets: ConcurrentHashMap[String, JObject],
        heap: PriorityQueue[JObject]
    ): Unit \ IO = {
        let limit = Int32.max(128, maxEntries * 2 + 64);
        if (heap.size() > limit) {
            heap.clear();
            let iter = buckets.entrySet().iterator();
            def loop(): Unit \ IO =
                if (iter.hasNext()) {
                    let e = iter.next();
                    let k = e.getKey();
                    let (_, curReset, _): (Int32, Int64, Bool) = unchecked_cast(e.getValue() as (Int32, Int64, Bool));
                    let pair: (Int64, String) = (curReset, k);
                    let _ = heap.offer(unchecked_cast(pair as JObject));
                    loop()
                } else ();
            loop()
        } else ()
    }

    ///
    /// Handles `RateLimiter` against a shared thread-safe `RateLimiter.Memory`.
    ///
    pub def runInMemory(store: Memory, f: Unit -> a \ ef): a \ (ef - RateLimiter) + IO = {
        let Memory.Memory(m) = store;
        let maxEntries = m#maxEntries;
        let buckets = m#buckets;
        let heap = m#expiryHeap;
        let lock = m#writeLock;
        run {
            f()
        } with handler RateLimiter {
            def hit(key, maxReqs, winMs, nowMs, k) = {
                lock.lock();
                let decision = try {
                    let existingRaw = buckets.get(key);
                    let existingOpt = if (Objects.isNull(existingRaw)) {
                        None
                    } else {
                        let (h, r, _): (Int32, Int64, Bool) = unchecked_cast(existingRaw as (Int32, Int64, Bool));
                        Some((h, r))
                    };
                    let (dec, (nextHits, nextReset)) = evalHit(existingOpt, maxReqs, winMs, nowMs);
                    if (Option.isEmpty(existingOpt) and buckets.size() >= maxEntries)
                        evictRateBucketLocked(nowMs, maxEntries, buckets, heap)
                    else ();
                    let isBlockedNow = nextHits >= Int32.max(1, maxReqs);
                    let stored: (Int32, Int64, Bool) = (nextHits, nextReset, isBlockedNow);
                    let _ = buckets.put(key, unchecked_cast(stored as JObject));
                    let heapChanged = match existingOpt {
                        case Some((_, oldReset)) => oldReset != nextReset
                        case None                => true
                    };
                    if (heapChanged) {
                        let pair: (Int64, String) = (nextReset, key);
                        let _ = heap.offer(unchecked_cast(pair as JObject));
                        maybeCompactRateHeapLocked(maxEntries, buckets, heap)
                    } else ();
                    dec
                } catch {
                    case ex: Throwable =>
                        lock.unlock();
                        throw ex
                };
                lock.unlock();
                k(decision)
            }
            def peek(key, maxReqs, winMs, nowMs, k) = {
                let raw = buckets.get(key);
                let existingOpt = if (Objects.isNull(raw)) {
                    None
                } else {
                    let (h, r, _): (Int32, Int64, Bool) = unchecked_cast(raw as (Int32, Int64, Bool));
                    Some((h, r))
                };
                k(evalPeek(existingOpt, maxReqs, winMs, nowMs))
            }
            def reset(key, k) = {
                lock.lock();
                try {
                    let _ = buckets.remove(key);
                    lock.unlock()
                } catch {
                    case ex: Throwable =>
                        lock.unlock();
                        throw ex
                };
                k()
            }
            def pruneExpired(nowMs, k) = {
                lock.lock();
                let pruned = try {
                    def loop(count: Int32): Int32 \ IO = {
                        let head = heap.peek();
                        if (Objects.isNull(head)) count
                        else {
                            let (resetMs, key): (Int64, String) = unchecked_cast(head as (Int64, String));
                            let curRaw = buckets.get(key);
                            if (Objects.isNull(curRaw)) {
                                let _ = heap.poll();
                                loop(count)
                            } else {
                                let (_, curReset, _): (Int32, Int64, Bool) = unchecked_cast(curRaw as (Int32, Int64, Bool));
                                if (curReset != resetMs) {
                                    let _ = heap.poll();
                                    loop(count)
                                } else if (nowMs >= resetMs) {
                                    let _ = heap.poll();
                                    let removed = buckets.remove(key, curRaw);
                                    loop(if (removed) count + 1 else count)
                                } else {
                                    count
                                }
                            }
                        }
                    };
                    loop(0)
                } catch {
                    case ex: Throwable =>
                        lock.unlock();
                        throw ex
                };
                lock.unlock();
                k(pruned)
            }
        }
    }

    // --- 3. Driver-Agnostic SQL Backend (SQLite & Future DBs) ---

    ///
    /// Schema migration creating `_weft_rate_limits` (version `1006`).
    ///
    pub def migrations(): List[Migration] =
        Migration.make(
            1006,
            "create_weft_rate_limits_table",
            "CREATE TABLE IF NOT EXISTS _weft_rate_limits (" +
            "key TEXT PRIMARY KEY, " +
            "hits INTEGER NOT NULL, " +
            "reset_at_ms BIGINT NOT NULL);" +
            "CREATE INDEX IF NOT EXISTS idx_weft_rate_limits_reset ON _weft_rate_limits (reset_at_ms)"
        ) :: Nil

    ///
    /// Applies the `_weft_rate_limits` schema migration idempotently.
    ///
    pub def initSchema(): Unit \ {Db, DbError} = {
        let _ = Migration.runAll(migrations());
        ()
    }

    ///
    /// Handles `RateLimiter` using the driver-agnostic `Db` effect (e.g. `Sqlite.runWith(db)`).
    ///
    pub def runWithDb(f: Unit -> a \ ef): a \ (ef - RateLimiter) + {Db, DbError} =
        run {
            f()
        } with handler RateLimiter {
            def hit(key, maxReqs, winMs, nowMs, k) = {
                let safeMax = Int32.max(1, maxReqs);
                let safeWin = Int64.max(1i64, winMs);
                let freshReset = nowMs + safeWin;
                // Single atomic conditional upsert + RETURNING inside a transaction (writer-pinned on SQLite,
                // row-locked atomic increment on PostgreSQL) eliminating read-modify-write race windows.
                let decision = Db.transaction(() -> {
                    let rowOpt = Db.queryOneMap(
                        "INSERT INTO _weft_rate_limits (key, hits, reset_at_ms) VALUES (?, 1, ?) " +
                        "ON CONFLICT(key) DO UPDATE SET " +
                        "hits = CASE " +
                        "  WHEN _weft_rate_limits.reset_at_ms <= ? THEN 1 " +
                        "  WHEN _weft_rate_limits.hits <= ? THEN _weft_rate_limits.hits + 1 " +
                        "  ELSE _weft_rate_limits.hits " +
                        "END, " +
                        "reset_at_ms = CASE " +
                        "  WHEN _weft_rate_limits.reset_at_ms <= ? THEN ? " +
                        "  ELSE _weft_rate_limits.reset_at_ms " +
                        "END " +
                        "RETURNING hits, reset_at_ms",
                        SqlValue.text(key) ::
                        SqlValue.int64(freshReset) ::
                        SqlValue.int64(nowMs) ::
                        SqlValue.int(safeMax) ::
                        SqlValue.int64(nowMs) ::
                        SqlValue.int64(freshReset) ::
                        Nil,
                        row -> (Row.requireInt("hits", row), Row.requireInt64("reset_at_ms", row))
                    );
                    match rowOpt {
                        case Some((hits, resetAt)) =>
                            if (hits <= safeMax)
                                makeDecision(true, safeMax, safeMax - hits, resetAt, 0i64)
                            else
                                makeDecision(false, safeMax, 0, resetAt, Int64.max(0i64, resetAt - nowMs))
                        case None =>
                            makeDecision(true, safeMax, safeMax - 1, freshReset, 0i64)
                    }
                });
                k(decision)
            }
            def peek(key, maxReqs, winMs, nowMs, k) = {
                let existing = Db.queryOneMap(
                    "SELECT hits, reset_at_ms FROM _weft_rate_limits WHERE key = ?",
                    SqlValue.text(key) :: Nil,
                    row -> (Row.requireInt("hits", row), Row.requireInt64("reset_at_ms", row))
                );
                k(evalPeek(existing, maxReqs, winMs, nowMs))
            }
            def reset(key, k) = {
                let _ = Db.execute("DELETE FROM _weft_rate_limits WHERE key = ?", SqlValue.text(key) :: Nil);
                k()
            }
            def pruneExpired(nowMs, k) = {
                let count = Db.execute(
                    "DELETE FROM _weft_rate_limits WHERE reset_at_ms <= ?",
                    SqlValue.int64(nowMs) :: Nil
                );
                k(count)
            }
        }

    // --- HTTP Throttling Middleware ---

    ///
    /// App-level rate-limiting middleware keyed safely by the direct peer socket IP
    /// (`Request.remoteAddr`, falling back to `"unknown"`).
    ///
    /// Does NOT blindly trust spoofable `X-Forwarded-For` / `X-Real-IP` headers.
    /// If running behind a reverse proxy (Nginx/Caddy/ALB), use `RateLimiter.middlewareTrustedProxy`.
    ///
    pub def middleware(cfg: Config, app: App[ef]): App[ef + {RateLimiter, Clock}] =
        middlewareBy(cfg, req -> Option.getWithDefault("unknown", Request.remoteAddr(req)), app)

    ///
    /// App-level rate-limiting middleware for deployments behind known reverse proxies.
    /// Only inspects `X-Forwarded-For` / `X-Real-IP` when `Request.remoteAddr` matches an
    /// entry in `trustedProxies`.
    ///
    pub def middlewareTrustedProxy(
        trustedProxies: List[String],
        cfg: Config,
        app: App[ef]
    ): App[ef + {RateLimiter, Clock}] =
        middlewareBy(cfg, req -> Option.getWithDefault("unknown", Request.clientIp(trustedProxies, req)), app)

    ///
    /// App-level rate-limiting middleware using a custom key extractor `keyFn`.
    ///
    pub def middlewareBy(
        cfg: Config,
        keyFn: Request -> String \ ef2,
        app: App[ef1]
    ): App[ef1 + ef2 + {RateLimiter, Clock}] = req -> {
        let decision = check(cfg, keyFn(req));
        if (isAllowed(decision))
            applyHeaders(decision, app(req))
        else
            tooManyRequestsResponse(req, decision)
    }

    ///
    /// Route-level rate-limiting middleware for `Router.withMiddleware`.
    /// `keyFn` may use any active effects (such as `Req` or `Auth.userId()`).
    ///
    pub def routeMiddleware(
        cfg: Config,
        keyFn: Unit -> String \ ef2,
        h: Handler[ef1]
    ): Handler[ef1 + ef2 + {Req, RateLimiter, Clock}] = () -> {
        let decision = check(cfg, keyFn());
        if (isAllowed(decision))
            applyHeaders(decision, checked_ecast(h()))
        else
            tooManyRequestsResponse(Req.request(), decision)
    }

    def tooManyRequestsResponse(req: Request, decision: Decision): Response = {
        let secs = retryAfterSeconds(decision);
        let msg = "Too many requests. Please retry after ${secs}s.";
        let base = if (Accept.prefersHtml(req)) {
            HttpError.renderHtml(Status.tooManyRequests(), msg)
        } else {
            let payload = JObject(Map#{
                "status"       => ToJson.toJson(429),
                "reason"       => JString("Too Many Requests"),
                "error"        => JString(msg),
                "retryAfterMs" => ToJson.toJson(retryAfterMs(decision))
            });
            Response.encodeJsonWithStatus(Status.tooManyRequests(), payload)
        };
        applyHeaders(decision, base)
    }

}
