pub mod Weft.JobStore {
    use Util.Json
    use Weft.Db
    use Weft.DbError
    use Weft.DbError.Kind
    use Weft.Internal.SyncCell
    use Weft.Job
    use Weft.Job.Spec
    use Weft.Job.Status
    use Weft.JobStore
    use Weft.JobStore.Memory
    use Weft.Migration
    use Weft.Row
    use Weft.Sql.Dialect
    use Weft.SqlValue

    ///
    /// Pluggable job storage backend effect (`JobStore.runPure`, `JobStore.runInMemory`,
    /// or `JobStore.runWithDb` + `Sqlite.runWith`).
    ///
    pub eff JobStore {
        def insertJob(spec: Spec, nowMs: Int64): Job
        def claimNext(queue: String, nowMs: Int64): Option[Job]
        def markCompleted(id: Int64, nowMs: Int64): Unit
        def markRetry(id: Int64, nextRunAtMs: Int64, error: String, nowMs: Int64): Unit
        def markDead(id: Int64, error: String, nowMs: Int64): Unit
        def markCompletedAttempt(id: Int64, expectedAttempt: Int32, nowMs: Int64): Bool
        def markRetryAttempt(id: Int64, expectedAttempt: Int32, nextRunAtMs: Int64, error: String, nowMs: Int64): Bool
        def markDeadAttempt(id: Int64, expectedAttempt: Int32, error: String, nowMs: Int64): Bool
        def reclaimStale(staleBeforeMs: Int64, nowMs: Int64): Int32
        def findJob(id: Int64): Option[Job]
        def listJobs(queue: Option[String], status: Option[Status]): List[Job]
    }

    ///
    /// Thread-safe in-memory job store handle for `JobBackend.InMemory`.
    ///
    pub enum Memory {
        case Memory(SyncCell[(Int64, Map[Int64, Job])])
    }

    // --- Shared Pure In-Memory State Machine ---

    type alias JobMapState = (Int64, Map[Int64, Job])

    def stepInsertJob(spec: Spec, nowMs: Int64, state: JobMapState): (Job, JobMapState) = {
        let (nextId, jobs) = state;
        match findActiveByUniqueKey(Job.specUniqueKey(spec), Map.valuesOf(jobs)) {
            case Some(existing) => (existing, state)
            case None =>
                let job = buildNewJob(nextId, spec, nowMs);
                (job, (nextId + 1i64, Map.insert(nextId, job, jobs)))
        }
    }

    def stepClaimNext(queue: String, nowMs: Int64, state: JobMapState): (Option[Job], JobMapState) = {
        let (nextId, jobs) = state;
        match pickNextDue(queue, nowMs, Map.valuesOf(jobs)) {
            case None => (None, state)
            case Some(j) =>
                let claimed = transitionRunning(j, nowMs);
                (Some(claimed), (nextId, Map.insert(Job.id(claimed), claimed, jobs)))
        }
    }

    def stepUpdateJob(id: Int64, f: Job -> Job, state: JobMapState): (Unit, JobMapState) = {
        let (nextId, jobs) = state;
        ((), (nextId, updateJobInMap(id, f, jobs)))
    }

    def stepUpdateJobIfAttempt(
        id: Int64,
        expectedAttempt: Int32,
        f: Job -> Job,
        state: JobMapState
    ): (Bool, JobMapState) = {
        let (nextId, jobs) = state;
        match Map.get(id, jobs) {
            case Some(j) if Job.status(j) == Status.Running and Job.attempts(j) == expectedAttempt =>
                (true, (nextId, Map.insert(id, f(j), jobs)))
            case _ =>
                (false, state)
        }
    }

    def stepReclaimStale(staleBeforeMs: Int64, nowMs: Int64, state: JobMapState): (Int32, JobMapState) = {
        let (nextId, jobs) = state;
        let (nextMap, count) = reclaimStaleInMap(staleBeforeMs, nowMs, jobs);
        (count, (nextId, nextMap))
    }

    def stepFindJob(id: Int64, state: JobMapState): Option[Job] = {
        let (_, jobs) = state;
        Map.get(id, jobs)
    }

    def stepListJobs(qOpt: Option[String], stOpt: Option[Status], state: JobMapState): List[Job] = {
        let (_, jobs) = state;
        filterAndSortJobs(qOpt, stOpt, Map.valuesOf(jobs))
    }

    def modifyRef(stateRef: Ref[s, rc], step: s -> (b, s)): b \ {Read[rc], Write[rc]} = {
        let (res, next) = step(Ref.get(stateRef));
        Ref.put(next, stateRef);
        res
    }

    // --- 1. Pure Region-Scoped Backend (Zero IO!) ---

    ///
    /// 100% pure in-memory `JobStore` handler backed by a local `region rc`.
    /// Ideal for deterministic, zero-IO unit tests!
    ///
    pub def runPure(f: Unit -> a \ ef): a \ (ef - JobStore) =
        region rc {
            let stateRef = Ref.fresh(rc, (1i64, Map.empty()));
            run {
                f()
            } with handler JobStore {
                def insertJob(spec, nowMs, k)                 = k(modifyRef(stateRef, s -> stepInsertJob(spec, nowMs, s)))
                def claimNext(queue, nowMs, k)                = k(modifyRef(stateRef, s -> stepClaimNext(queue, nowMs, s)))
                def markCompleted(id, nowMs, k)               = k(modifyRef(stateRef, s -> stepUpdateJob(id, j -> transitionCompleted(j, nowMs), s)))
                def markRetry(id, nextRunAtMs, err, nowMs, k) = k(modifyRef(stateRef, s -> stepUpdateJob(id, j -> transitionRetry(j, nextRunAtMs, err, nowMs), s)))
                def markDead(id, err, nowMs, k)               = k(modifyRef(stateRef, s -> stepUpdateJob(id, j -> transitionDead(j, err, nowMs), s)))
                def markCompletedAttempt(id, att, nowMs, k)               = k(modifyRef(stateRef, s -> stepUpdateJobIfAttempt(id, att, j -> transitionCompleted(j, nowMs), s)))
                def markRetryAttempt(id, att, nextRunAtMs, err, nowMs, k) = k(modifyRef(stateRef, s -> stepUpdateJobIfAttempt(id, att, j -> transitionRetry(j, nextRunAtMs, err, nowMs), s)))
                def markDeadAttempt(id, att, err, nowMs, k)               = k(modifyRef(stateRef, s -> stepUpdateJobIfAttempt(id, att, j -> transitionDead(j, err, nowMs), s)))
                def reclaimStale(staleBeforeMs, nowMs, k)     = k(modifyRef(stateRef, s -> stepReclaimStale(staleBeforeMs, nowMs, s)))
                def findJob(id, k)                            = k(stepFindJob(id, Ref.get(stateRef)))
                def listJobs(qOpt, stOpt, k)                  = k(stepListJobs(qOpt, stOpt, Ref.get(stateRef)))
            }
        }

    // --- 2. Thread-Safe Concurrent In-Memory Backend ---

    ///
    /// Creates a new thread-safe in-memory job store for concurrent virtual-thread servers & workers.
    ///
    pub def makeInMemory(): Memory \ IO =
        Memory.Memory(SyncCell.make((1i64, Map.empty())))

    ///
    /// Handles `JobStore` against a shared thread-safe `JobStore.Memory`.
    ///
    pub def runInMemory(store: Memory, f: Unit -> a \ ef): a \ (ef - JobStore) + IO = {
        let Memory.Memory(cell) = store;
        run {
            f()
        } with handler JobStore {
            def insertJob(spec, nowMs, k)                 = k(SyncCell.modify(cell, s -> stepInsertJob(spec, nowMs, s)))
            def claimNext(queue, nowMs, k)                = k(SyncCell.modify(cell, s -> stepClaimNext(queue, nowMs, s)))
            def markCompleted(id, nowMs, k)               = k(SyncCell.modify(cell, s -> stepUpdateJob(id, j -> transitionCompleted(j, nowMs), s)))
            def markRetry(id, nextRunAtMs, err, nowMs, k) = k(SyncCell.modify(cell, s -> stepUpdateJob(id, j -> transitionRetry(j, nextRunAtMs, err, nowMs), s)))
            def markDead(id, err, nowMs, k)               = k(SyncCell.modify(cell, s -> stepUpdateJob(id, j -> transitionDead(j, err, nowMs), s)))
            def markCompletedAttempt(id, att, nowMs, k)               = k(SyncCell.modify(cell, s -> stepUpdateJobIfAttempt(id, att, j -> transitionCompleted(j, nowMs), s)))
            def markRetryAttempt(id, att, nextRunAtMs, err, nowMs, k) = k(SyncCell.modify(cell, s -> stepUpdateJobIfAttempt(id, att, j -> transitionRetry(j, nextRunAtMs, err, nowMs), s)))
            def markDeadAttempt(id, att, err, nowMs, k)               = k(SyncCell.modify(cell, s -> stepUpdateJobIfAttempt(id, att, j -> transitionDead(j, err, nowMs), s)))
            def reclaimStale(staleBeforeMs, nowMs, k)     = k(SyncCell.modify(cell, s -> stepReclaimStale(staleBeforeMs, nowMs, s)))
            def findJob(id, k)                            = k(SyncCell.read(cell, s -> stepFindJob(id, s)))
            def listJobs(qOpt, stOpt, k)                  = k(SyncCell.read(cell, s -> stepListJobs(qOpt, stOpt, s)))
        }
    }

    // --- 3. Driver-Agnostic SQL Backend (Works with SQLite & Future DBs!) ---

    def jobColumns(): String =
        "id, queue, kind, payload, status, attempts, max_attempts, run_at_ms, last_error, unique_key, traceparent, created_at_ms, updated_at_ms"

    def selectCols(): String =
        "SELECT ${jobColumns()} FROM _weft_jobs"

    ///
    /// Dialect-aware schema migrations creating `_weft_jobs`, due-job index, and `unique_key` index.
    ///
    pub def migrationsFor(dialect: Dialect): List[Migration] = {
        let isPg = dialect == Dialect.Postgres;
        let idCol = if (isPg) "BIGSERIAL PRIMARY KEY" else "INTEGER PRIMARY KEY AUTOINCREMENT";
        let int64Col = if (isPg) "BIGINT" else "INTEGER";
        let addColClause = if (isPg) "ADD COLUMN IF NOT EXISTS unique_key TEXT" else "ADD COLUMN unique_key TEXT";
        let addTraceClause = if (isPg) "ADD COLUMN IF NOT EXISTS traceparent TEXT" else "ADD COLUMN traceparent TEXT";
        Migration.make(
            1001,
            "create_weft_jobs_table",
            "CREATE TABLE IF NOT EXISTS _weft_jobs (" +
            "id ${idCol}, " +
            "queue TEXT NOT NULL, " +
            "kind TEXT NOT NULL, " +
            "payload TEXT NOT NULL, " +
            "status TEXT NOT NULL, " +
            "attempts INTEGER NOT NULL DEFAULT 0, " +
            "max_attempts INTEGER NOT NULL DEFAULT 3, " +
            "run_at_ms ${int64Col} NOT NULL, " +
            "last_error TEXT, " +
            "created_at_ms ${int64Col} NOT NULL, " +
            "updated_at_ms ${int64Col} NOT NULL);" +
            "CREATE INDEX IF NOT EXISTS idx_weft_jobs_due ON _weft_jobs (queue, status, run_at_ms, id)"
        ) ::
        Migration.make(
            1003,
            "add_weft_jobs_unique_key",
            "ALTER TABLE _weft_jobs ${addColClause};" +
            "CREATE INDEX IF NOT EXISTS idx_weft_jobs_unique_key ON _weft_jobs (unique_key, status)"
        ) ::
        Migration.make(
            1007,
            "add_weft_jobs_unique_active_index",
            "CREATE UNIQUE INDEX IF NOT EXISTS idx_weft_jobs_unique_active ON _weft_jobs (unique_key) WHERE unique_key IS NOT NULL AND status IN ('pending', 'running')"
        ) ::
        Migration.make(
            1009,
            "add_weft_jobs_traceparent",
            "ALTER TABLE _weft_jobs ${addTraceClause}"
        ) ::
        Nil
    }

    ///
    /// Default SQLite schema migrations creating `_weft_jobs` (`migrationsFor(Dialect.Sqlite)`).
    ///
    pub def migrations(): List[Migration] =
        migrationsFor(Dialect.Sqlite)

    ///
    /// Applies the `_weft_jobs` schema migrations idempotently for the active `Db.dialect()`.
    ///
    pub def initSchema(): Unit \ {Db, DbError} = {
        let _ = Migration.runAll(migrationsFor(Db.dialect()));
        ()
    }

    ///
    /// Handles `JobStore` using the active `Db` effect:
    /// - On `Dialect.Postgres`: single-statement atomic `FOR UPDATE SKIP LOCKED ... RETURNING *`.
    /// - On `Dialect.Sqlite` / generic SQL: atomic compare-and-swap claim inside `Db.transaction`.
    ///
    pub def runWithDb(f: Unit -> a \ ef): a \ (ef - JobStore) + {Db, DbError} = {
        let useSkipLocked = Db.dialect() == Dialect.Postgres;
        runWithDbClaiming(useSkipLocked, f)
    }

    def runWithDbClaiming(useSkipLocked: Bool, f: Unit -> a \ ef): a \ (ef - JobStore) + {Db, DbError} =
        run {
            f()
        } with handler JobStore {
            def insertJob(spec, nowMs, k) = {
                let inserted = Db.transaction(() -> {
                    let findActive = uKey ->
                        Db.queryOneMap(
                            "${selectCols()} WHERE unique_key = ? AND status IN ('pending', 'running') ORDER BY id ASC LIMIT 1",
                            SqlValue.text(uKey) :: Nil,
                            decodeJobRow
                        );
                    let existingOpt = Option.flatMap(findActive, Job.specUniqueKey(spec));
                    match existingOpt {
                        case Some(existing) => existing
                        case None =>
                            let runAt = saturatingAddInt64(nowMs, Job.specDelayMs(spec));
                            let payloadStr = Json.toCompactString(Job.specPayload(spec));
                            let insertAttempt = DbError.runToResult(() ->
                                Db.transaction(() ->
                                    Db.insertAndGetId(
                                        "INSERT INTO _weft_jobs (queue, kind, payload, status, attempts, max_attempts, run_at_ms, last_error, unique_key, traceparent, created_at_ms, updated_at_ms) " +
                                        "VALUES (?, ?, ?, 'pending', 0, ?, ?, NULL, ?, ?, ?, ?)",
                                        SqlValue.text(Job.specQueue(spec)) ::
                                        SqlValue.text(Job.specKind(spec)) ::
                                        SqlValue.text(payloadStr) ::
                                        SqlValue.int(Job.specMaxAttempts(spec)) ::
                                        SqlValue.int64(runAt) ::
                                        SqlValue.optionalText(Job.specUniqueKey(spec)) ::
                                        SqlValue.optionalText(Job.specTraceparent(spec)) ::
                                        SqlValue.int64(nowMs) ::
                                        SqlValue.int64(nowMs) ::
                                        Nil
                                    )
                                )
                            );
                            match insertAttempt {
                                case Ok(id) =>
                                    buildNewJob(id, spec, nowMs)
                                case Err((Kind.ConstraintViolation, msg)) =>
                                    match Option.flatMap(findActive, Job.specUniqueKey(spec)) {
                                        case Some(winner) => winner
                                        case None         => DbError.raise(Kind.ConstraintViolation, msg)
                                    }
                                case Err((kind, msg)) =>
                                    DbError.raise(kind, msg)
                            }
                    }
                });
                k(inserted)
            }

            def claimNext(queue, nowMs, k) =
                if (useSkipLocked) {
                    // Single-roundtrip contention-free PostgreSQL claim using FOR UPDATE SKIP LOCKED
                    let claimedOpt = Db.writeQueryOneMap(
                        "UPDATE _weft_jobs " +
                        "SET status = 'running', attempts = attempts + 1, updated_at_ms = ? " +
                        "WHERE id = (" +
                        "SELECT id FROM _weft_jobs " +
                        "WHERE queue = ? AND status = 'pending' AND run_at_ms <= ? " +
                        "ORDER BY run_at_ms ASC, id ASC LIMIT 1 FOR UPDATE SKIP LOCKED" +
                        ") RETURNING ${jobColumns()}",
                        SqlValue.int64(nowMs) :: SqlValue.text(queue) :: SqlValue.int64(nowMs) :: Nil,
                        decodeJobRow
                    );
                    k(claimedOpt)
                } else {
                    // Driver-agnostic atomic compare-and-swap claim loop (SQLite & generic SQL)
                    def tryClaim(attemptsLeft: Int32): Option[Job] \ {Db, DbError} =
                        if (attemptsLeft <= 0)
                            None
                        else {
                            let stepRes = Db.transaction(() ->
                                match Db.queryOneMap(
                                    "${selectCols()} WHERE queue = ? AND status = 'pending' AND run_at_ms <= ? " +
                                    "ORDER BY run_at_ms ASC, id ASC LIMIT 1",
                                    SqlValue.text(queue) :: SqlValue.int64(nowMs) :: Nil,
                                    decodeJobRow
                                ) {
                                    case None => None
                                    case Some(j) =>
                                        let nextJob = transitionRunning(j, nowMs);
                                        let affected = Db.execute(
                                            "UPDATE _weft_jobs SET status = 'running', attempts = attempts + 1, updated_at_ms = ? " +
                                            "WHERE id = ? AND status = 'pending'",
                                            SqlValue.int64(nowMs) :: SqlValue.int64(Job.id(nextJob)) :: Nil
                                        );
                                        if (affected == 1) Some(Ok(nextJob)) else Some(Err(()))
                                }
                            );
                            match stepRes {
                                case None          => None
                                case Some(Ok(job)) => Some(job)
                                case Some(Err(())) => tryClaim(attemptsLeft - 1)
                            }
                        };
                    k(tryClaim(16))
                }

            def markCompleted(id, nowMs, k) = {
                let _ = Db.execute(
                    "UPDATE _weft_jobs SET status = 'completed', last_error = NULL, updated_at_ms = ? WHERE id = ?",
                    SqlValue.int64(nowMs) :: SqlValue.int64(id) :: Nil
                );
                k()
            }

            def markRetry(id, nextRunAtMs, err, nowMs, k) = {
                let _ = Db.execute(
                    "UPDATE _weft_jobs SET status = 'pending', run_at_ms = ?, last_error = ?, updated_at_ms = ? WHERE id = ?",
                    SqlValue.int64(nextRunAtMs) :: SqlValue.text(err) :: SqlValue.int64(nowMs) :: SqlValue.int64(id) :: Nil
                );
                k()
            }

            def markDead(id, err, nowMs, k) = {
                let _ = Db.execute(
                    "UPDATE _weft_jobs SET status = 'dead', last_error = ?, updated_at_ms = ? WHERE id = ?",
                    SqlValue.text(err) :: SqlValue.int64(nowMs) :: SqlValue.int64(id) :: Nil
                );
                k()
            }

            def markCompletedAttempt(id, expectedAttempt, nowMs, k) = {
                let affected = Db.execute(
                    "UPDATE _weft_jobs SET status = 'completed', last_error = NULL, updated_at_ms = ? " +
                    "WHERE id = ? AND status = 'running' AND attempts = ?",
                    SqlValue.int64(nowMs) :: SqlValue.int64(id) :: SqlValue.int(expectedAttempt) :: Nil
                );
                k(affected > 0)
            }

            def markRetryAttempt(id, expectedAttempt, nextRunAtMs, err, nowMs, k) = {
                let affected = Db.execute(
                    "UPDATE _weft_jobs SET status = 'pending', run_at_ms = ?, last_error = ?, updated_at_ms = ? " +
                    "WHERE id = ? AND status = 'running' AND attempts = ?",
                    SqlValue.int64(nextRunAtMs) :: SqlValue.text(err) :: SqlValue.int64(nowMs) :: SqlValue.int64(id) :: SqlValue.int(expectedAttempt) :: Nil
                );
                k(affected > 0)
            }

            def markDeadAttempt(id, expectedAttempt, err, nowMs, k) = {
                let affected = Db.execute(
                    "UPDATE _weft_jobs SET status = 'dead', last_error = ?, updated_at_ms = ? " +
                    "WHERE id = ? AND status = 'running' AND attempts = ?",
                    SqlValue.text(err) :: SqlValue.int64(nowMs) :: SqlValue.int64(id) :: SqlValue.int(expectedAttempt) :: Nil
                );
                k(affected > 0)
            }

            def reclaimStale(staleBeforeMs, nowMs, k) = {
                let reclaimed = Db.transaction(() -> {
                    let retryCount = Db.execute(
                        "UPDATE _weft_jobs SET status = 'pending', run_at_ms = ?, last_error = 'Reclaimed stale running job', updated_at_ms = ? " +
                        "WHERE status = 'running' AND updated_at_ms <= ? AND attempts < max_attempts",
                        SqlValue.int64(nowMs) :: SqlValue.int64(nowMs) :: SqlValue.int64(staleBeforeMs) :: Nil
                    );
                    let deadCount = Db.execute(
                        "UPDATE _weft_jobs SET status = 'dead', last_error = 'Reclaimed stale running job after max attempts', updated_at_ms = ? " +
                        "WHERE status = 'running' AND updated_at_ms <= ? AND attempts >= max_attempts",
                        SqlValue.int64(nowMs) :: SqlValue.int64(staleBeforeMs) :: Nil
                    );
                    retryCount + deadCount
                });
                k(reclaimed)
            }

            def findJob(id, k) = {
                let found = Db.queryOneMap(
                    "${selectCols()} WHERE id = ?",
                    SqlValue.int64(id) :: Nil,
                    decodeJobRow
                );
                k(found)
            }

            def listJobs(qOpt, stOpt, k) = {
                let rows = match (qOpt, stOpt) {
                    case (None, None) =>
                        Db.queryMap("${selectCols()} ORDER BY id ASC", Nil, decodeJobRow)
                    case (Some(q), None) =>
                        Db.queryMap("${selectCols()} WHERE queue = ? ORDER BY id ASC", SqlValue.text(q) :: Nil, decodeJobRow)
                    case (None, Some(st)) =>
                        Db.queryMap("${selectCols()} WHERE status = ? ORDER BY id ASC", SqlValue.text("${st}") :: Nil, decodeJobRow)
                    case (Some(q), Some(st)) =>
                        Db.queryMap("${selectCols()} WHERE queue = ? AND status = ? ORDER BY id ASC", SqlValue.text(q) :: SqlValue.text("${st}") :: Nil, decodeJobRow)
                };
                k(rows)
            }
        }

    // --- Shared Pure State Transitions & Row Decoder ---

    def saturatingAddInt64(a: Int64, b: Int64): Int64 =
        if (b > 0i64 and a > Int64.maxValue() - b) Int64.maxValue()
        else if (b < 0i64 and a < Int64.minValue() - b) Int64.minValue()
        else a + b

    def buildNewJob(id: Int64, spec: Spec, nowMs: Int64): Job =
        Job.Job({
            id          = id,
            queue       = Job.specQueue(spec),
            kind        = Job.specKind(spec),
            payload     = Job.specPayload(spec),
            status      = Status.Pending,
            attempts    = 0,
            maxAttempts = Job.specMaxAttempts(spec),
            runAtMs     = saturatingAddInt64(nowMs, Job.specDelayMs(spec)),
            lastError   = None,
            uniqueKey   = Job.specUniqueKey(spec),
            traceparent = Job.specTraceparent(spec),
            createdAtMs = nowMs,
            updatedAtMs = nowMs
        })

    def transitionRunning(j: Job, nowMs: Int64): Job =
        let Job.Job(r) = j;
        Job.Job({ status = Status.Running, attempts = r#attempts + 1, updatedAtMs = nowMs | r })

    def transitionCompleted(j: Job, nowMs: Int64): Job =
        let Job.Job(r) = j;
        Job.Job({ status = Status.Completed, lastError = None, updatedAtMs = nowMs | r })

    def transitionRetry(j: Job, nextRunAtMs: Int64, err: String, nowMs: Int64): Job =
        let Job.Job(r) = j;
        Job.Job({ status = Status.Pending, runAtMs = nextRunAtMs, lastError = Some(err), updatedAtMs = nowMs | r })

    def transitionDead(j: Job, err: String, nowMs: Int64): Job =
        let Job.Job(r) = j;
        Job.Job({ status = Status.Dead, lastError = Some(err), updatedAtMs = nowMs | r })

    def findActiveByUniqueKey(keyOpt: Option[String], jobs: List[Job]): Option[Job] =
        match keyOpt {
            case None => None
            case Some(uKey) =>
                jobs
                    |> List.filter(j ->
                        Job.uniqueKey(j) == Some(uKey) and
                        (Job.status(j) == Status.Pending or Job.status(j) == Status.Running)
                    )
                    |> List.sortBy(Job.id)
                    |> List.head
        }

    def reclaimStaleInMap(staleBeforeMs: Int64, nowMs: Int64, m: Map[Int64, Job]): (Map[Int64, Job], Int32) =
        Map.foldLeftWithKey((acc, id, j) -> {
            let (curMap, count) = acc;
            if (Job.status(j) == Status.Running and Job.updatedAtMs(j) <= staleBeforeMs) {
                let nextJob = if (Job.attempts(j) < Job.maxAttempts(j))
                    transitionRetry(j, nowMs, "Reclaimed stale running job", nowMs)
                else
                    transitionDead(j, "Reclaimed stale running job after max attempts", nowMs);
                (Map.insert(id, nextJob, curMap), count + 1)
            } else {
                (Map.insert(id, j, curMap), count)
            }
        }, (Map.empty(), 0), m)

    def updateJobInMap(id: Int64, f: Job -> Job, m: Map[Int64, Job]): Map[Int64, Job] =
        match Map.get(id, m) {
            case Some(j) => Map.insert(id, f(j), m)
            case None    => m
        }

    def pickNextDue(queue: String, nowMs: Int64, jobs: List[Job]): Option[Job] =
        jobs
            |> List.filter(j -> Job.queue(j) == queue and Job.status(j) == Status.Pending and Job.runAtMs(j) <= nowMs)
            |> List.sortBy(j -> (Job.runAtMs(j), Job.id(j)))
            |> List.head

    def filterAndSortJobs(qOpt: Option[String], stOpt: Option[Status], jobs: List[Job]): List[Job] =
        jobs
            |> List.filter(j -> match qOpt {
                case Some(q) => Job.queue(j) == q
                case None    => true
            })
            |> List.filter(j -> match stOpt {
                case Some(st) => Job.status(j) == st
                case None     => true
            })
            |> List.sortBy(Job.id)

    def decodeJobRow(row: Row): Job \ DbError = {
        let payloadRaw = Row.requireString("payload", row);
        let payloadJson = match Json.parse(payloadRaw) {
            case Ok(j)    => j
            case Err(msg) => DbError.raise(Kind.ColumnDecodeError, "Invalid job payload JSON: ${msg}")
        };
        let statusRaw = Row.requireString("status", row);
        let statusVal = match Job.parseStatus(statusRaw) {
            case Some(st) => st
            case None     => DbError.raise(Kind.ColumnDecodeError, "Unknown job status '${statusRaw}'")
        };
        Job.Job({
            id          = Row.requireInt64("id", row),
            queue       = Row.requireString("queue", row),
            kind        = Row.requireString("kind", row),
            payload     = payloadJson,
            status      = statusVal,
            attempts    = Row.requireInt("attempts", row),
            maxAttempts = Row.requireInt("max_attempts", row),
            runAtMs     = Row.requireInt64("run_at_ms", row),
            lastError   = Row.optionalString("last_error", row),
            uniqueKey   = Row.optionalString("unique_key", row),
            traceparent = Row.optionalString("traceparent", row),
            createdAtMs = Row.requireInt64("created_at_ms", row),
            updatedAtMs = Row.requireInt64("updated_at_ms", row)
        })
    }

}
