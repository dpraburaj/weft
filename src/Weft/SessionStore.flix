pub mod Weft.SessionStore {
    use Weft.Db
    use Weft.DbError
    use Weft.DbError.Kind
    use Weft.Migration
    use Weft.Row
    use Weft.Session
    use Weft.Session.Data
    use Weft.SessionStore
    use Weft.SessionStore.Memory
    use Weft.SqlValue

    import java.lang.{Long => JLong}
    import java.lang.{Object => JObject}
    import java.lang.Throwable
    import java.util.Comparator
    import java.util.Objects
    import java.util.PriorityQueue
    import java.util.concurrent.ConcurrentHashMap
    import java.util.concurrent.locks.ReentrantLock

    ///
    /// Pluggable session storage backend effect (`SessionStore.runPure`,
    /// `SessionStore.runInMemory`, or `SessionStore.runWithDb` + `Sqlite.runWith`).
    ///
    pub eff SessionStore {
        def loadSession(id: String, nowMs: Int64): Option[Data]
        def saveSession(session: Data): Unit
        def updateSession(session: Data): Bool
        def deleteSession(id: String): Unit
        def pruneExpired(nowMs: Int64): Int32
    }

    ///
    /// Thread-safe concurrent in-memory session store handle for virtual-thread servers.
    /// Uses a `ConcurrentHashMap` for O(1) lookups paired with a lazy min-heap (`PriorityQueue`)
    /// for O(log N) expiry eviction without O(N) full-map scans under the lock.
    ///
    pub enum Memory {
        case Memory({
            maxEntries = Int32,
            entries    = ConcurrentHashMap[String, JObject],
            expiryHeap = PriorityQueue[JObject],
            writeLock  = ReentrantLock
        })
    }

    // --- Shared Pure In-Memory State Machine (for `runPure`) ---

    type alias SessionMap = Map[String, Data]

    def evictOldestSession(m: SessionMap): SessionMap = {
        let victimOpt = Map.foldLeftWithKey((acc, sid, s) -> match acc {
            case None => Some((sid, Session.dataExpiresAtMs(s)))
            case Some((_, bestExp)) =>
                let exp = Session.dataExpiresAtMs(s);
                if (exp < bestExp) Some((sid, exp)) else acc
        }, None, m);
        match victimOpt {
            case Some((sid, _)) => Map.remove(sid, m)
            case None           => m
        }
    }

    def stepLoadSession(id: String, nowMs: Int64, m: SessionMap): (Option[Data], SessionMap) =
        match Map.get(id, m) {
            case None => (None, m)
            case Some(s) =>
                if (Session.dataIsExpired(nowMs, s)) (None, Map.remove(id, m))
                else (Some(s), m)
        }

    def stepSaveSession(maxEntriesOpt: Option[Int32], session: Data, m: SessionMap): (Unit, SessionMap) = {
        let sid = Session.dataId(session);
        let prepared = match maxEntriesOpt {
            case Some(maxEntries) if not Map.memberOf(sid, m) and Map.size(m) >= maxEntries =>
                let pruned = Map.filter(s -> not Session.dataIsExpired(Session.dataUpdatedAtMs(session), s), m);
                if (Map.size(pruned) < maxEntries) pruned else evictOldestSession(pruned)
            case _ =>
                m
        };
        ((), Map.insert(sid, session, prepared))
    }

    def stepUpdateSession(session: Data, m: SessionMap): (Bool, SessionMap) = {
        let sid = Session.dataId(session);
        if (Map.memberOf(sid, m))
            (true, Map.insert(sid, session, m))
        else
            (false, m)
    }

    def stepDeleteSession(id: String, m: SessionMap): (Unit, SessionMap) =
        ((), Map.remove(id, m))

    def stepPruneExpired(nowMs: Int64, m: SessionMap): (Int32, SessionMap) = {
        let remaining = Map.filter(s -> not Session.dataIsExpired(nowMs, s), m);
        (Map.size(m) - Map.size(remaining), remaining)
    }

    def modifyRef(stateRef: Ref[s, rc], step: s -> (b, s)): b \ {Read[rc], Write[rc]} = {
        let (res, next) = step(Ref.get(stateRef));
        Ref.put(next, stateRef);
        res
    }

    // --- 1. Pure Region-Scoped Backend (Zero IO!) ---

    ///
    /// 100% pure in-memory `SessionStore` handler backed by a local `region rc`.
    /// Ideal for deterministic, zero-IO multi-request tests!
    ///
    pub def runPure(f: Unit -> a \ ef): a \ (ef - SessionStore) =
        region rc {
            let store = Ref.fresh(rc, Map.empty());
            run {
                f()
            } with handler SessionStore {
                def loadSession(id, nowMs, k) = k(modifyRef(store, m -> stepLoadSession(id, nowMs, m)))
                def saveSession(session, k)   = k(modifyRef(store, m -> stepSaveSession(None, session, m)))
                def updateSession(session, k) = k(modifyRef(store, m -> stepUpdateSession(session, m)))
                def deleteSession(id, k)      = k(modifyRef(store, m -> stepDeleteSession(id, m)))
                def pruneExpired(nowMs, k)    = k(modifyRef(store, m -> stepPruneExpired(nowMs, m)))
            }
        }

    // --- 2. Thread-Safe O(1)/O(log N) Concurrent In-Memory Backend ---

    def makeExpiryComparator(): Comparator[JObject] \ IO =
        new Comparator[JObject] {
            def compare(_this: Comparator[JObject], a: JObject, b: JObject): Int32 = {
                let (expA, _): (Int64, String) = unchecked_cast(a as (Int64, String));
                let (expB, _): (Int64, String) = unchecked_cast(b as (Int64, String));
                JLong.compare(expA, expB)
            }
        }

    ///
    /// Creates a new thread-safe bounded in-memory session store (default capacity: 100,000 sessions)
    /// for concurrent virtual-thread servers.
    ///
    pub def makeInMemory(): Memory \ IO =
        makeInMemoryWithCapacity(100000)

    ///
    /// Creates a thread-safe in-memory session store bounded to at most `maxEntries` sessions,
    /// pruning expired entries and evicting the earliest-expiring session in O(log N) when full.
    ///
    pub def makeInMemoryWithCapacity(maxEntries: Int32): Memory \ IO =
        Memory.Memory({
            maxEntries = Int32.max(1, maxEntries),
            entries    = new ConcurrentHashMap(),
            expiryHeap = new PriorityQueue(64, makeExpiryComparator()),
            writeLock  = new ReentrantLock()
        })

    def evictOneExpiredOrOldestLocked(
        nowMs: Int64,
        maxEntries: Int32,
        entries: ConcurrentHashMap[String, JObject],
        heap: PriorityQueue[JObject]
    ): Unit \ IO = {
        // First drop expired entries from the top of the min-heap in O(log N) each
        def popExpired(): Unit \ IO = {
            let head = heap.peek();
            if (Objects.isNull(head)) ()
            else {
                let (exp, sid): (Int64, String) = unchecked_cast(head as (Int64, String));
                let curRaw = entries.get(sid);
                if (Objects.isNull(curRaw)) {
                    let _ = heap.poll();
                    popExpired()
                } else {
                    let cur: Data = unchecked_cast(curRaw as Data);
                    if (Session.dataExpiresAtMs(cur) != exp) {
                        // Stale heap entry from an earlier update
                        let _ = heap.poll();
                        popExpired()
                    } else if (exp <= nowMs) {
                        let _ = heap.poll();
                        let _ = entries.remove(sid, curRaw);
                        popExpired()
                    } else ()
                }
            }
        };
        popExpired();

        // If still at/over capacity, evict the single earliest-expiring live entry in O(log N)
        def evictEarliest(): Unit \ IO =
            if (entries.size() < maxEntries) ()
            else {
                let top = heap.poll();
                if (Objects.isNull(top)) ()
                else {
                    let (exp, sid): (Int64, String) = unchecked_cast(top as (Int64, String));
                    let curRaw = entries.get(sid);
                    if (Objects.isNull(curRaw)) {
                        evictEarliest()
                    } else {
                        let cur: Data = unchecked_cast(curRaw as Data);
                        if (Session.dataExpiresAtMs(cur) != exp) {
                            evictEarliest()
                        } else {
                            let _ = entries.remove(sid, curRaw);
                            evictEarliest()
                        }
                    }
                }
            };
        evictEarliest()
    }

    def maybeCompactHeapLocked(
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
                    let sid = e.getKey();
                    let cur: Data = unchecked_cast(e.getValue() as Data);
                    let pair: (Int64, String) = (Session.dataExpiresAtMs(cur), sid);
                    let _ = heap.offer(unchecked_cast(pair as JObject));
                    loop()
                } else ();
            loop()
        } else ()
    }

    ///
    /// Handles `SessionStore` against a shared thread-safe `SessionStore.Memory`.
    ///
    pub def runInMemory(store: Memory, f: Unit -> a \ ef): a \ (ef - SessionStore) + IO = {
        let Memory.Memory(m) = store;
        let maxEntries = m#maxEntries;
        let entries = m#entries;
        let heap = m#expiryHeap;
        let lock = m#writeLock;
        run {
            f()
        } with handler SessionStore {
            def loadSession(id, nowMs, k) = {
                let raw = entries.get(id);
                let out = if (Objects.isNull(raw)) {
                    None
                } else {
                    let s: Data = unchecked_cast(raw as Data);
                    if (Session.dataIsExpired(nowMs, s)) {
                        let _ = entries.remove(id, raw);
                        None
                    } else {
                        Some(s)
                    }
                };
                k(out)
            }
            def saveSession(session, k) = {
                let sid = Session.dataId(session);
                lock.lock();
                try {
                    if (not entries.containsKey(sid) and entries.size() >= maxEntries)
                        evictOneExpiredOrOldestLocked(Session.dataUpdatedAtMs(session), maxEntries, entries, heap)
                    else ();
                    let _ = entries.put(sid, unchecked_cast(session as JObject));
                    let pair: (Int64, String) = (Session.dataExpiresAtMs(session), sid);
                    let _ = heap.offer(unchecked_cast(pair as JObject));
                    maybeCompactHeapLocked(maxEntries, entries, heap);
                    lock.unlock()
                } catch {
                    case ex: Throwable =>
                        lock.unlock();
                        throw ex
                };
                k()
            }
            def updateSession(session, k) = {
                let sid = Session.dataId(session);
                lock.lock();
                let updated = try {
                    if (entries.containsKey(sid)) {
                        let _ = entries.put(sid, unchecked_cast(session as JObject));
                        let pair: (Int64, String) = (Session.dataExpiresAtMs(session), sid);
                        let _ = heap.offer(unchecked_cast(pair as JObject));
                        maybeCompactHeapLocked(maxEntries, entries, heap);
                        true
                    } else {
                        false
                    }
                } catch {
                    case ex: Throwable =>
                        lock.unlock();
                        throw ex
                };
                lock.unlock();
                k(updated)
            }
            def deleteSession(id, k) = {
                lock.lock();
                try {
                    let _ = entries.remove(id);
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
                            let (exp, sid): (Int64, String) = unchecked_cast(head as (Int64, String));
                            let curRaw = entries.get(sid);
                            if (Objects.isNull(curRaw)) {
                                let _ = heap.poll();
                                loop(count)
                            } else {
                                let cur: Data = unchecked_cast(curRaw as Data);
                                if (Session.dataExpiresAtMs(cur) != exp) {
                                    let _ = heap.poll();
                                    loop(count)
                                } else if (exp <= nowMs) {
                                    let _ = heap.poll();
                                    let removed = entries.remove(sid, curRaw);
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

    // --- 3. Driver-Agnostic SQL Backend (SQLite & PostgreSQL) ---

    ///
    /// Schema migration creating the `_weft_sessions` table and expiration index.
    /// Uses version `1002` so it never collides with application migrations (`1..999`)
    /// or `_weft_jobs` (`1001`).
    ///
    pub def migrations(): List[Migration] =
        Migration.make(
            1002,
            "create_weft_sessions_table",
            "CREATE TABLE IF NOT EXISTS _weft_sessions (" +
            "id TEXT PRIMARY KEY, " +
            "payload TEXT NOT NULL, " +
            "expires_at_ms BIGINT NOT NULL, " +
            "created_at_ms BIGINT NOT NULL, " +
            "updated_at_ms BIGINT NOT NULL);" +
            "CREATE INDEX IF NOT EXISTS idx_weft_sessions_expires ON _weft_sessions (expires_at_ms)"
        ) :: Nil

    ///
    /// Applies the `_weft_sessions` schema migration idempotently.
    ///
    pub def initSchema(): Unit \ {Db, DbError} = {
        let _ = Migration.runAll(migrations());
        ()
    }

    ///
    /// Handles `SessionStore` using the driver-agnostic `Db` effect (e.g. `Sqlite.runWith(db)`).
    ///
    pub def runWithDb(f: Unit -> a \ ef): a \ (ef - SessionStore) + {Db, DbError} =
        run {
            f()
        } with handler SessionStore {
            def loadSession(id, nowMs, k) = {
                let rowOpt = Db.queryOneMap(
                    "SELECT id, payload, expires_at_ms, created_at_ms, updated_at_ms FROM _weft_sessions WHERE id = ?",
                    SqlValue.text(id) :: Nil,
                    decodeSessionRow
                );
                match rowOpt {
                    case None => k(None)
                    case Some(s) =>
                        if (Session.dataIsExpired(nowMs, s)) {
                            let _ = Db.execute("DELETE FROM _weft_sessions WHERE id = ?", SqlValue.text(id) :: Nil);
                            k(None)
                        } else {
                            k(Some(s))
                        }
                }
            }
            def saveSession(session, k) = {
                let payload = Session.encodePayload(session);
                let _ = Db.execute(
                    "INSERT INTO _weft_sessions (id, payload, expires_at_ms, created_at_ms, updated_at_ms) " +
                    "VALUES (?, ?, ?, ?, ?) " +
                    "ON CONFLICT(id) DO UPDATE SET " +
                    "payload = excluded.payload, " +
                    "expires_at_ms = excluded.expires_at_ms, " +
                    "updated_at_ms = excluded.updated_at_ms",
                    SqlValue.text(Session.dataId(session)) ::
                    SqlValue.text(payload) ::
                    SqlValue.int64(Session.dataExpiresAtMs(session)) ::
                    SqlValue.int64(Session.dataCreatedAtMs(session)) ::
                    SqlValue.int64(Session.dataUpdatedAtMs(session)) ::
                    Nil
                );
                k()
            }
            def updateSession(session, k) = {
                let payload = Session.encodePayload(session);
                let affected = Db.execute(
                    "UPDATE _weft_sessions SET payload = ?, expires_at_ms = ?, updated_at_ms = ? WHERE id = ?",
                    SqlValue.text(payload) ::
                    SqlValue.int64(Session.dataExpiresAtMs(session)) ::
                    SqlValue.int64(Session.dataUpdatedAtMs(session)) ::
                    SqlValue.text(Session.dataId(session)) ::
                    Nil
                );
                k(affected > 0)
            }
            def deleteSession(id, k) = {
                let _ = Db.execute("DELETE FROM _weft_sessions WHERE id = ?", SqlValue.text(id) :: Nil);
                k()
            }
            def pruneExpired(nowMs, k) = {
                let count = Db.execute(
                    "DELETE FROM _weft_sessions WHERE expires_at_ms <= ?",
                    SqlValue.int64(nowMs) :: Nil
                );
                k(count)
            }
        }

    def decodeSessionRow(row: Row): Data \ DbError = {
        let rawPayload = Row.requireString("payload", row);
        let (vals, fls) = match Session.decodePayload(rawPayload) {
            case Ok(pair) => pair
            case Err(msg) => DbError.raise(Kind.ColumnDecodeError, "Invalid session payload JSON: ${msg}")
        };
        Session.makeData(
            Row.requireString("id", row),
            vals,
            fls,
            Row.requireInt64("expires_at_ms", row),
            Row.requireInt64("created_at_ms", row),
            Row.requireInt64("updated_at_ms", row)
        )
    }

}
