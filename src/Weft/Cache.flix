pub mod Weft.Cache {
    use Time.Clock
    use Util.Json
    use Weft.Cache
    use Weft.Cache.Memory
    use Weft.Db
    use Weft.DbError
    use Weft.Migration
    use Weft.Random
    use Weft.Row
    use Weft.SqlValue

    import java.lang.{Object => JObject}
    import java.lang.Throwable
    import java.util.Comparator
    import java.util.Objects
    import java.util.PriorityQueue
    import java.util.concurrent.ConcurrentHashMap
    import java.util.concurrent.locks.ReentrantLock

    ///
    /// Algebraic effect for key-value caching with TTLs, `remember` compute-on-miss,
    /// and atomic distributed locks (`tryLock` / `withLock`).
    ///
    /// Backends:
    /// - `Cache.runPure` (100% pure region-scoped backend for zero-IO tests)
    /// - `Cache.runInMemory` (thread-safe concurrent store for virtual-thread servers)
    /// - `Cache.runWithDb` (persistent SQL backend via `Weft.Db`)
    ///
    pub eff Cache {
        def getRaw(key: String, nowMs: Int64): Option[String]
        def putRaw(key: String, value: String, expiresAtMs: Option[Int64]): Unit
        def pullRaw(key: String, nowMs: Int64): Option[String]
        def forget(key: String): Unit
        def clear(): Unit
        def pruneExpired(nowMs: Int64): Int32
        def acquireLock(name: String, owner: String, expiresAtMs: Int64, nowMs: Int64): Bool
        def releaseLock(name: String, owner: String): Bool
    }

    ///
    /// Thread-safe concurrent in-memory cache and lock store for virtual-thread servers.
    /// Backed by `ConcurrentHashMap` (O(1) lock-free reads) + lazy min-heaps for O(log N)
    /// earliest-expiry eviction across both cache entries and distributed locks.
    ///
    pub enum Memory {
        case Memory({
            maxEntries = Int32,
            entries    = ConcurrentHashMap[String, JObject],
            entryHeap  = PriorityQueue[JObject],
            locks      = ConcurrentHashMap[String, JObject],
            lockHeap   = PriorityQueue[JObject],
            writeLock  = ReentrantLock
        })
    }

    def saturatingAddInt64(a: Int64, b: Int64): Int64 =
        if (b > 0i64 and a > Int64.maxValue() - b) Int64.maxValue()
        else if (b < 0i64 and a < Int64.minValue() - b) Int64.minValue()
        else a + b

    // --- Ergonomic String / JSON Helpers ---

    ///
    /// Retrieves a non-expired cached value for `key`.
    ///
    pub def get(key: String): Option[String] \ {Cache, Clock} =
        Cache.getRaw(key, Clock.now())

    ///
    /// Returns `true` if a non-expired entry exists for `key`.
    ///
    pub def has(key: String): Bool \ {Cache, Clock} =
        Option.nonEmpty(get(key))

    ///
    /// Stores `value` under `key` for `ttlMs` milliseconds.
    ///
    pub def put(key: String, value: String, ttlMs: Int64): Unit \ {Cache, Clock} = {
        let expiresAt = saturatingAddInt64(Clock.now(), Int64.max(1i64, ttlMs));
        Cache.putRaw(key, value, Some(expiresAt))
    }

    ///
    /// Stores `value` under `key` without expiration.
    ///
    pub def putForever(key: String, value: String): Unit \ Cache =
        Cache.putRaw(key, value, None)

    ///
    /// Atomically retrieves and immediately removes `key` from the cache (like Laravel's `Cache::pull`).
    /// Safe for single-use tokens, OTPs, and magic links under concurrency.
    ///
    pub def pull(key: String): Option[String] \ {Cache, Clock} =
        Cache.pullRaw(key, Clock.now())

    ///
    /// Returns the cached value for `key` if present, otherwise computes it via `compute`,
    /// stores it for `ttlMs` milliseconds, and returns it (like Laravel's `Cache::remember`).
    ///
    pub def remember(key: String, ttlMs: Int64, compute: Unit -> String \ ef): String \ ef + {Cache, Clock} =
        match get(key) {
            case Some(hit) => hit
            case None =>
                let v = compute();
                put(key, v, ttlMs);
                v
        }

    ///
    /// Like `remember`, storing the computed value without expiration.
    ///
    pub def rememberForever(key: String, compute: Unit -> String \ ef): String \ ef + {Cache, Clock} =
        match get(key) {
            case Some(hit) => hit
            case None =>
                let v = compute();
                putForever(key, v);
                v
        }

    ///
    /// Retrieves and parses a cached `Json` value for `key` (returns `None` on miss or invalid JSON).
    ///
    pub def getJson(key: String): Option[Json] \ {Cache, Clock} =
        match get(key) {
            case None => None
            case Some(raw) =>
                match Json.parse(raw) {
                    case Ok(j)  => Some(j)
                    case Err(_) => None
                }
        }

    ///
    /// Encodes and stores `value` as JSON under `key` for `ttlMs` milliseconds.
    ///
    pub def putJson(key: String, value: Json, ttlMs: Int64): Unit \ {Cache, Clock} =
        put(key, Json.toCompactString(value), ttlMs)

    ///
    /// Returns cached `Json` for `key`, or computes, caches for `ttlMs`, and returns it.
    ///
    pub def rememberJson(key: String, ttlMs: Int64, compute: Unit -> Json \ ef): Json \ ef + {Cache, Clock} =
        match getJson(key) {
            case Some(hit) => hit
            case None =>
                let v = compute();
                putJson(key, v, ttlMs);
                v
        }

    // --- Atomic Lock Helpers ---

    ///
    /// Attempts to acquire an atomic lock named `name` owned by `owner` for `ttlMs` ms.
    /// Returns `true` if acquired, `false` if already held by another unexpired owner.
    ///
    pub def tryLock(name: String, owner: String, ttlMs: Int64): Bool \ {Cache, Clock} = {
        let now = Clock.now();
        Cache.acquireLock(name, owner, saturatingAddInt64(now, Int64.max(1i64, ttlMs)), now)
    }

    ///
    /// Releases lock `name` if it is currently owned by `owner`.
    ///
    pub def unlock(name: String, owner: String): Bool \ Cache =
        Cache.releaseLock(name, owner)

    def rethrow(ex: Throwable): a =
        unsafe IO { throw ex }

    def withLockResult(
        name: String,
        owner: String,
        ttlMs: Int64,
        f: Unit -> Result[e, a] \ ef
    ): Option[Result[e, a]] \ ef + {Cache, Clock} =
        if (tryLock(name, owner, ttlMs)) {
            let outcome = try {
                f()
            } catch {
                case ex: Throwable =>
                    let _ = unlock(name, owner);
                    rethrow(ex)
            };
            let _ = unlock(name, owner);
            Some(outcome)
        } else {
            None
        }

    ///
    /// Runs `f` while holding an atomic lock `name` (with explicit `owner` token) for up to `ttlMs`.
    /// Returns `Some(result)` if the lock was acquired, or `None` if already locked.
    /// Guarantees the lock is released on normal return or JVM `Throwable`.
    ///
    pub def withLockOwner(name: String, owner: String, ttlMs: Int64, f: Unit -> a \ ef): Option[a] \ ef + {Cache, Clock} =
        match withLockResult(name, owner, ttlMs, () -> Ok(f())) {
            case None         => None
            case Some(Ok(v))  => Some(v)
            case Some(Err(_)) => unreachable!()
        }

    ///
    /// Like `withLockOwner`, additionally releasing the lock if `f` aborts via `Abort`
    /// (before re-aborting) or throws a JVM `Throwable`.
    ///
    pub def withLockOwnerAbort(name: String, owner: String, ttlMs: Int64, f: Unit -> a \ ef): Option[a] \ ef + {Cache, Clock, Abort} =
        match withLockResult(name, owner, ttlMs, () ->
            run {
                Ok(f())
            } with handler Abort {
                def abort(reason, _k) = Err(reason)
            }
        ) {
            case None              => None
            case Some(Ok(v))       => Some(v)
            case Some(Err(reason)) => Abort.abort(reason)
        }

    ///
    /// Runs `f` while holding an atomic lock `name` using a freshly generated `Random` owner token.
    /// Returns `Some(result)` if the lock was acquired, or `None` if another worker holds it.
    ///
    pub def withLock(name: String, ttlMs: Int64, f: Unit -> a \ ef): Option[a] \ ef + {Cache, Clock, Random} =
        withLockOwner(name, Random.tokenBase64Url(16), ttlMs, f)

    ///
    /// Like `withLock`, additionally releasing the lock if `f` aborts via `Abort` or throws a JVM `Throwable`.
    ///
    pub def withLockAbort(name: String, ttlMs: Int64, f: Unit -> a \ ef): Option[a] \ ef + {Cache, Clock, Random, Abort} =
        withLockOwnerAbort(name, Random.tokenBase64Url(16), ttlMs, f)

    // --- Shared Pure In-Memory State Machine ---

    type alias CacheEntries = Map[String, (String, Option[Int64])]
    type alias CacheLocks   = Map[String, (String, Int64)]
    type alias CacheState   = (CacheEntries, CacheLocks)

    def isExpiredOpt(nowMs: Int64, expiresOpt: Option[Int64]): Bool = match expiresOpt {
        case None        => false
        case Some(expMs) => nowMs >= expMs
    }

    def evictOneCacheEntry(m: CacheEntries): CacheEntries = {
        // Prefer evicting the earliest-expiring TTL entry; otherwise evict the first key.
        let bestTtl = Map.foldLeftWithKey((acc, k, entry) -> {
            let (_, expOpt) = entry;
            match (expOpt, acc) {
                case (Some(exp), None) => Some((k, exp))
                case (Some(exp), Some((_, curExp))) if exp < curExp => Some((k, exp))
                case _ => acc
            }
        }, None, m);
        match bestTtl {
            case Some((k, _)) => Map.remove(k, m)
            case None =>
                match Map.minimumKey(m) {
                    case Some((k, _)) => Map.remove(k, m)
                    case None         => m
                }
        }
    }

    def stepGetRaw(key: String, nowMs: Int64, state: CacheState): (Option[String], CacheState) = {
        let (entries, locks) = state;
        match Map.get(key, entries) {
            case None => (None, state)
            case Some((v, expOpt)) =>
                if (isExpiredOpt(nowMs, expOpt)) (None, (Map.remove(key, entries), locks))
                else (Some(v), state)
        }
    }

    def stepPullRaw(key: String, nowMs: Int64, state: CacheState): (Option[String], CacheState) = {
        let (entries, locks) = state;
        match Map.get(key, entries) {
            case None => (None, state)
            case Some((v, expOpt)) =>
                let nextState = (Map.remove(key, entries), locks);
                if (isExpiredOpt(nowMs, expOpt)) (None, nextState)
                else (Some(v), nextState)
        }
    }

    def stepPutRaw(
        maxEntriesOpt: Option[Int32],
        key: String,
        value: String,
        expOpt: Option[Int64],
        state: CacheState
    ): (Unit, CacheState) = {
        let (entries, locks) = state;
        let prepared = match maxEntriesOpt {
            case Some(maxEntries) if not Map.memberOf(key, entries) and Map.size(entries) >= maxEntries =>
                evictOneCacheEntry(entries)
            case _ =>
                entries
        };
        ((), (Map.insert(key, (value, expOpt), prepared), locks))
    }

    def stepForget(key: String, state: CacheState): (Unit, CacheState) = {
        let (entries, locks) = state;
        ((), (Map.remove(key, entries), locks))
    }

    def stepClear(_state: CacheState): (Unit, CacheState) =
        ((), (Map.empty(), Map.empty()))

    def stepPruneExpired(nowMs: Int64, state: CacheState): (Int32, CacheState) = {
        let (entries, locks) = state;
        let remE = Map.filter(match (_, expOpt) -> not isExpiredOpt(nowMs, expOpt), entries);
        let remL = Map.filter(match (_, expMs) -> nowMs < expMs, locks);
        let removed = (Map.size(entries) - Map.size(remE)) + (Map.size(locks) - Map.size(remL));
        (removed, (remE, remL))
    }

    def stepAcquireLock(name: String, owner: String, expMs: Int64, nowMs: Int64, state: CacheState): (Bool, CacheState) = {
        let (entries, locks) = state;
        match Map.get(name, locks) {
            case Some((curOwner, curExp)) if nowMs < curExp and curOwner != owner =>
                (false, state)
            case _ =>
                (true, (entries, Map.insert(name, (owner, expMs), locks)))
        }
    }

    def stepReleaseLock(name: String, owner: String, state: CacheState): (Bool, CacheState) = {
        let (entries, locks) = state;
        match Map.get(name, locks) {
            case Some((curOwner, _)) if curOwner == owner =>
                (true, (entries, Map.remove(name, locks)))
            case _ =>
                (false, state)
        }
    }

    def modifyRef(stateRef: Ref[s, rc], step: s -> (b, s)): b \ {Read[rc], Write[rc]} = {
        let (res, next) = step(Ref.get(stateRef));
        Ref.put(next, stateRef);
        res
    }

    // --- 1. Pure Region-Scoped Backend (Zero IO!) ---

    ///
    /// 100% pure in-memory `Cache` handler backed by a local `region rc`.
    /// Ideal for zero-IO deterministic tests!
    ///
    pub def runPure(f: Unit -> a \ ef): a \ (ef - Cache) =
        region rc {
            let stateRef = Ref.fresh(rc, (Map.empty(), Map.empty()));
            run {
                f()
            } with handler Cache {
                def getRaw(key, nowMs, k)                 = k(modifyRef(stateRef, s -> stepGetRaw(key, nowMs, s)))
                def putRaw(key, value, expOpt, k)         = k(modifyRef(stateRef, s -> stepPutRaw(None, key, value, expOpt, s)))
                def pullRaw(key, nowMs, k)                = k(modifyRef(stateRef, s -> stepPullRaw(key, nowMs, s)))
                def forget(key, k)                        = k(modifyRef(stateRef, s -> stepForget(key, s)))
                def clear(k)                              = k(modifyRef(stateRef, stepClear))
                def pruneExpired(nowMs, k)                = k(modifyRef(stateRef, s -> stepPruneExpired(nowMs, s)))
                def acquireLock(name, owner, exp, now, k) = k(modifyRef(stateRef, s -> stepAcquireLock(name, owner, exp, now, s)))
                def releaseLock(name, owner, k)           = k(modifyRef(stateRef, s -> stepReleaseLock(name, owner, s)))
            }
        }

    // --- 2. Thread-Safe Concurrent In-Memory Backend ---

    def makeExpiryHeap(): PriorityQueue[JObject] \ IO = {
        let cmp = new Comparator[JObject] {
            def compare(_this: Comparator[JObject], a: JObject, b: JObject): Int32 = {
                let (expA, _): (Int64, String) = unchecked_cast(a as (Int64, String));
                let (expB, _): (Int64, String) = unchecked_cast(b as (Int64, String));
                if (expA < expB) -1 else if (expA > expB) 1 else 0
            }
        };
        new PriorityQueue(16, cmp)
    }

    def expirySortKey(expOpt: Option[Int64]): Int64 = match expOpt {
        case Some(exp) => exp
        case None      => Int64.maxValue()
    }

    def evictEntriesLocked(
        maxEntries: Int32,
        entries: ConcurrentHashMap[String, JObject],
        heap: PriorityQueue[JObject]
    ): Unit \ IO = {
        def loop(): Unit \ IO =
            if (entries.size() < maxEntries) ()
            else {
                let top = heap.poll();
                if (Objects.isNull(top)) ()
                else {
                    let (expKey, k): (Int64, String) = unchecked_cast(top as (Int64, String));
                    let curRaw = entries.get(k);
                    if (Objects.isNull(curRaw)) {
                        loop()
                    } else {
                        let (_, curExpOpt): (String, Option[Int64]) = unchecked_cast(curRaw as (String, Option[Int64]));
                        if (expirySortKey(curExpOpt) != expKey) {
                            loop()
                        } else {
                            let _ = entries.remove(k, curRaw);
                            loop()
                        }
                    }
                }
            };
        loop()
    }

    def compactEntryHeapLocked(
        maxEntries: Int32,
        entries: ConcurrentHashMap[String, JObject],
        heap: PriorityQueue[JObject]
    ): Unit \ IO = {
        let limit = Int32.max(128, maxEntries * 2 + 64);
        if (heap.size() > limit) {
            heap.clear();
            let iter = entries.entrySet().iterator();
            def loop(): Unit \ IO =
                if (iter.hasNext()) {
                    let e = iter.next();
                    let k = e.getKey();
                    let (_, expOpt): (String, Option[Int64]) = unchecked_cast(e.getValue() as (String, Option[Int64]));
                    let pair: (Int64, String) = (expirySortKey(expOpt), k);
                    let _ = heap.offer(unchecked_cast(pair as JObject));
                    loop()
                } else ();
            loop()
        } else ()
    }

    def evictLocksLocked(
        maxLocks: Int32,
        nowMs: Int64,
        locks: ConcurrentHashMap[String, JObject],
        heap: PriorityQueue[JObject]
    ): Unit \ IO = {
        def popExpired(): Unit \ IO = {
            let top = heap.peek();
            if (Objects.isNull(top)) ()
            else {
                let (exp, name): (Int64, String) = unchecked_cast(top as (Int64, String));
                let curRaw = locks.get(name);
                if (Objects.isNull(curRaw)) {
                    let _ = heap.poll();
                    popExpired()
                } else {
                    let (_, curExp): (String, Int64) = unchecked_cast(curRaw as (String, Int64));
                    if (curExp != exp) {
                        let _ = heap.poll();
                        popExpired()
                    } else if (exp <= nowMs) {
                        let _ = heap.poll();
                        let _ = locks.remove(name, curRaw);
                        popExpired()
                    } else ()
                }
            }
        };
        popExpired();
        def evictOldest(): Unit \ IO =
            if (locks.size() < maxLocks) ()
            else {
                let top = heap.poll();
                if (Objects.isNull(top)) ()
                else {
                    let (exp, name): (Int64, String) = unchecked_cast(top as (Int64, String));
                    let curRaw = locks.get(name);
                    if (Objects.isNull(curRaw)) {
                        evictOldest()
                    } else {
                        let (_, curExp): (String, Int64) = unchecked_cast(curRaw as (String, Int64));
                        if (curExp != exp) evictOldest()
                        else {
                            let _ = locks.remove(name, curRaw);
                            evictOldest()
                        }
                    }
                }
            };
        evictOldest()
    }

    def compactLockHeapLocked(
        maxLocks: Int32,
        locks: ConcurrentHashMap[String, JObject],
        heap: PriorityQueue[JObject]
    ): Unit \ IO = {
        let limit = Int32.max(128, maxLocks * 2 + 64);
        if (heap.size() > limit) {
            heap.clear();
            let iter = locks.entrySet().iterator();
            def loop(): Unit \ IO =
                if (iter.hasNext()) {
                    let e = iter.next();
                    let name = e.getKey();
                    let (_, exp): (String, Int64) = unchecked_cast(e.getValue() as (String, Int64));
                    let pair: (Int64, String) = (exp, name);
                    let _ = heap.offer(unchecked_cast(pair as JObject));
                    loop()
                } else ();
            loop()
        } else ()
    }

    ///
    /// Creates a new thread-safe bounded `Cache.Memory` (default capacity: 100,000 entries)
    /// for virtual-thread servers.
    ///
    pub def makeInMemory(): Memory \ IO =
        makeInMemoryWithCapacity(100000)

    ///
    /// Creates a thread-safe `Cache.Memory` bounded to at most `maxEntries` cached keys
    /// (and `maxEntries` lock entries), evicting earliest-expiring keys in O(log N) when full.
    ///
    pub def makeInMemoryWithCapacity(maxEntries: Int32): Memory \ IO =
        Memory.Memory({
            maxEntries = Int32.max(1, maxEntries),
            entries    = new ConcurrentHashMap(),
            entryHeap  = makeExpiryHeap(),
            locks      = new ConcurrentHashMap(),
            lockHeap   = makeExpiryHeap(),
            writeLock  = new ReentrantLock()
        })

    ///
    /// Handles `Cache` against a shared thread-safe `Cache.Memory`.
    ///
    pub def runInMemory(store: Memory, f: Unit -> a \ ef): a \ (ef - Cache) + IO = {
        let Memory.Memory(m) = store;
        let maxEntries = m#maxEntries;
        let entries = m#entries;
        let entryHeap = m#entryHeap;
        let locks = m#locks;
        let lockHeap = m#lockHeap;
        let writeLock = m#writeLock;
        run {
            f()
        } with handler Cache {
            def getRaw(key, nowMs, k) = {
                let raw = entries.get(key);
                let res = if (Objects.isNull(raw)) {
                    None
                } else {
                    let (v, expOpt): (String, Option[Int64]) = unchecked_cast(raw as (String, Option[Int64]));
                    if (isExpiredOpt(nowMs, expOpt)) {
                        let _ = entries.remove(key, raw);
                        None
                    } else {
                        Some(v)
                    }
                };
                k(res)
            }
            def putRaw(key, value, expOpt, k) = {
                writeLock.lock();
                try {
                    if (not entries.containsKey(key) and entries.size() >= maxEntries)
                        evictEntriesLocked(maxEntries, entries, entryHeap)
                    else ();
                    let entry: (String, Option[Int64]) = (value, expOpt);
                    let _ = entries.put(key, unchecked_cast(entry as JObject));
                    let pair: (Int64, String) = (expirySortKey(expOpt), key);
                    let _ = entryHeap.offer(unchecked_cast(pair as JObject));
                    compactEntryHeapLocked(maxEntries, entries, entryHeap)
                } catch {
                    case ex: Throwable =>
                        writeLock.unlock();
                        throw ex
                };
                writeLock.unlock();
                k()
            }
            def pullRaw(key, nowMs, k) = {
                // Atomic single-step remove on ConcurrentHashMap!
                let raw = entries.remove(key);
                let res = if (Objects.isNull(raw)) {
                    None
                } else {
                    let (v, expOpt): (String, Option[Int64]) = unchecked_cast(raw as (String, Option[Int64]));
                    if (isExpiredOpt(nowMs, expOpt)) None else Some(v)
                };
                k(res)
            }
            def forget(key, k) = {
                let _ = entries.remove(key);
                k()
            }
            def clear(k) = {
                writeLock.lock();
                try {
                    entries.clear();
                    entryHeap.clear();
                    locks.clear();
                    lockHeap.clear()
                } catch {
                    case ex: Throwable =>
                        writeLock.unlock();
                        throw ex
                };
                writeLock.unlock();
                k()
            }
            def pruneExpired(nowMs, k) = {
                writeLock.lock();
                let removed = try {
                    def pruneMap(
                        map: ConcurrentHashMap[String, JObject],
                        heap: PriorityQueue[JObject],
                        checkExp: JObject -> Bool
                    ): Int32 \ IO = {
                        def popLoop(acc: Int32): Int32 \ IO = {
                            let top = heap.peek();
                            if (Objects.isNull(top)) acc
                            else {
                                let (exp, keyStr): (Int64, String) = unchecked_cast(top as (Int64, String));
                                if (exp > nowMs) acc
                                else {
                                    let _ = heap.poll();
                                    let curRaw = map.get(keyStr);
                                    if (not Objects.isNull(curRaw) and checkExp(curRaw)) {
                                        let removedNow = map.remove(keyStr, curRaw);
                                        popLoop(if (removedNow) acc + 1 else acc)
                                    } else {
                                        popLoop(acc)
                                    }
                                }
                            }
                        };
                        popLoop(0)
                    };
                    let r1 = pruneMap(entries, entryHeap, raw -> {
                        let (_, expOpt): (String, Option[Int64]) = unchecked_cast(raw as (String, Option[Int64]));
                        isExpiredOpt(nowMs, expOpt)
                    });
                    let r2 = pruneMap(locks, lockHeap, raw -> {
                        let (_, exp): (String, Int64) = unchecked_cast(raw as (String, Int64));
                        nowMs >= exp
                    });
                    r1 + r2
                } catch {
                    case ex: Throwable =>
                        writeLock.unlock();
                        throw ex
                };
                writeLock.unlock();
                k(removed)
            }
            def acquireLock(name, owner, exp, now, k) = {
                writeLock.lock();
                let acquired = try {
                    let curRaw = locks.get(name);
                    let blocked = if (Objects.isNull(curRaw)) false else {
                        let (curOwner, curExp): (String, Int64) = unchecked_cast(curRaw as (String, Int64));
                        now < curExp and curOwner != owner
                    };
                    if (blocked) {
                        false
                    } else {
                        if (Objects.isNull(curRaw) and locks.size() >= maxEntries)
                            evictLocksLocked(maxEntries, now, locks, lockHeap)
                        else ();
                        let rec: (String, Int64) = (owner, exp);
                        let _ = locks.put(name, unchecked_cast(rec as JObject));
                        let pair: (Int64, String) = (exp, name);
                        let _ = lockHeap.offer(unchecked_cast(pair as JObject));
                        compactLockHeapLocked(maxEntries, locks, lockHeap);
                        true
                    }
                } catch {
                    case ex: Throwable =>
                        writeLock.unlock();
                        throw ex
                };
                writeLock.unlock();
                k(acquired)
            }
            def releaseLock(name, owner, k) = {
                writeLock.lock();
                let released = try {
                    let curRaw = locks.get(name);
                    if (Objects.isNull(curRaw)) false
                    else {
                        let (curOwner, _): (String, Int64) = unchecked_cast(curRaw as (String, Int64));
                        if (curOwner == owner) {
                            let _ = locks.remove(name, curRaw);
                            true
                        } else false
                    }
                } catch {
                    case ex: Throwable =>
                        writeLock.unlock();
                        throw ex
                };
                writeLock.unlock();
                k(released)
            }
        }
    }

    // --- 3. Driver-Agnostic SQL Backend (SQLite & Future DBs) ---

    ///
    /// Schema migration creating `_weft_cache` and `_weft_cache_locks` (version `1004`).
    ///
    pub def migrations(): List[Migration] =
        Migration.make(
            1004,
            "create_weft_cache_tables",
            "CREATE TABLE IF NOT EXISTS _weft_cache (" +
            "key TEXT PRIMARY KEY, " +
            "value TEXT NOT NULL, " +
            "expires_at_ms BIGINT);" +
            "CREATE INDEX IF NOT EXISTS idx_weft_cache_expires ON _weft_cache (expires_at_ms);" +
            "CREATE TABLE IF NOT EXISTS _weft_cache_locks (" +
            "name TEXT PRIMARY KEY, " +
            "owner TEXT NOT NULL, " +
            "expires_at_ms BIGINT NOT NULL);" +
            "CREATE INDEX IF NOT EXISTS idx_weft_cache_locks_expires ON _weft_cache_locks (expires_at_ms)"
        ) :: Nil

    ///
    /// Applies the `_weft_cache` and `_weft_cache_locks` schema migrations idempotently.
    ///
    pub def initSchema(): Unit \ {Db, DbError} = {
        let _ = Migration.runAll(migrations());
        ()
    }

    ///
    /// Handles `Cache` using the driver-agnostic `Db` effect (e.g. `Sqlite.runWith(db)`).
    ///
    pub def runWithDb(f: Unit -> a \ ef): a \ (ef - Cache) + {Db, DbError} =
        run {
            f()
        } with handler Cache {
            def getRaw(key, nowMs, k) = {
                let rowOpt = Db.queryOneMap(
                    "SELECT value, expires_at_ms FROM _weft_cache WHERE key = ?",
                    SqlValue.text(key) :: Nil,
                    row -> (Row.requireString("value", row), Row.optionalInt64("expires_at_ms", row))
                );
                match rowOpt {
                    case None => k(None)
                    case Some((v, expOpt)) =>
                        if (isExpiredOpt(nowMs, expOpt)) {
                            let _ = Db.execute(
                                "DELETE FROM _weft_cache WHERE key = ? AND expires_at_ms IS NOT NULL AND expires_at_ms <= ?",
                                SqlValue.text(key) :: SqlValue.int64(nowMs) :: Nil
                            );
                            k(None)
                        } else {
                            k(Some(v))
                        }
                }
            }
            def putRaw(key, value, expOpt, k) = {
                let _ = Db.execute(
                    "INSERT INTO _weft_cache (key, value, expires_at_ms) VALUES (?, ?, ?) " +
                    "ON CONFLICT(key) DO UPDATE SET value = excluded.value, expires_at_ms = excluded.expires_at_ms",
                    SqlValue.text(key) :: SqlValue.text(value) :: SqlValue.optionalInt64(expOpt) :: Nil
                );
                k()
            }
            def pullRaw(key, nowMs, k) = {
                // Single atomic DELETE ... RETURNING supported by SQLite 3.35+ and PostgreSQL
                let rowOpt = Db.writeQueryOneMap(
                    "DELETE FROM _weft_cache WHERE key = ? RETURNING value, expires_at_ms",
                    SqlValue.text(key) :: Nil,
                    row -> (Row.requireString("value", row), Row.optionalInt64("expires_at_ms", row))
                );
                let out = match rowOpt {
                    case None => None
                    case Some((v, expOpt)) =>
                        if (isExpiredOpt(nowMs, expOpt)) None else Some(v)
                };
                k(out)
            }
            def forget(key, k) = {
                let _ = Db.execute("DELETE FROM _weft_cache WHERE key = ?", SqlValue.text(key) :: Nil);
                k()
            }
            def clear(k) = {
                let _ = Db.executeSql("DELETE FROM _weft_cache");
                let _ = Db.executeSql("DELETE FROM _weft_cache_locks");
                k()
            }
            def pruneExpired(nowMs, k) = {
                let c1 = Db.execute(
                    "DELETE FROM _weft_cache WHERE expires_at_ms IS NOT NULL AND expires_at_ms <= ?",
                    SqlValue.int64(nowMs) :: Nil
                );
                let c2 = Db.execute(
                    "DELETE FROM _weft_cache_locks WHERE expires_at_ms <= ?",
                    SqlValue.int64(nowMs) :: Nil
                );
                k(c1 + c2)
            }
            def acquireLock(name, owner, expMs, nowMs, k) = {
                // Single atomic conditional upsert supported by both SQLite (3.24+) and PostgreSQL (9.5+):
                // inserts if absent, or steals/renews only if expired or already owned by `owner`.
                let affected = Db.execute(
                    "INSERT INTO _weft_cache_locks (name, owner, expires_at_ms) VALUES (?, ?, ?) " +
                    "ON CONFLICT(name) DO UPDATE SET owner = excluded.owner, expires_at_ms = excluded.expires_at_ms " +
                    "WHERE _weft_cache_locks.expires_at_ms <= ? OR _weft_cache_locks.owner = ?",
                    SqlValue.text(name) ::
                    SqlValue.text(owner) ::
                    SqlValue.int64(expMs) ::
                    SqlValue.int64(nowMs) ::
                    SqlValue.text(owner) ::
                    Nil
                );
                k(affected > 0)
            }
            def releaseLock(name, owner, k) = {
                let affected = Db.execute(
                    "DELETE FROM _weft_cache_locks WHERE name = ? AND owner = ?",
                    SqlValue.text(name) :: SqlValue.text(owner) :: Nil
                );
                k(affected > 0)
            }
        }

}
