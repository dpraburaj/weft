pub mod Weft.Internal.PgTestServer {
    use Weft.Crypto
    use Weft.Db
    use Weft.Db.Jdbc.RollbackSession
    use Weft.Db.Postgres
    use Weft.Db.Postgres.{Config => PgConfig, Db => PostgresDb}
    use Weft.DbError
    use Weft.Row

    import java.io.BufferedReader
    import java.io.{File => JFile}
    import java.io.InputStreamReader
    import java.lang.Exception
    import java.lang.{Object => JObject}
    import java.lang.ProcessBuilder
    import java.lang.ProcessHandle
    import java.lang.Runnable
    import java.lang.Runtime
    import java.lang.System
    import java.lang.Thread
    import java.lang.Throwable
    import java.net.InetAddress
    import java.net.ServerSocket
    import java.nio.charset.StandardCharsets
    import java.nio.file.Files
    import java.sql.Connection
    import java.sql.SQLException
    import java.util.Objects
    import java.util.Properties
    import java.util.concurrent.ConcurrentHashMap
    import java.util.concurrent.ConcurrentLinkedQueue
    import java.util.concurrent.atomic.AtomicLong
    import java.util.concurrent.locks.ReentrantLock
    import org.postgresql.Driver

    ///
    /// Coordinates a shared per-JVM PostgreSQL test server (either connecting to
    /// `TEST_DATABASE_URL` with 0ms startup or auto-launching an ephemeral local
    /// PostgreSQL server tuned with `fsync=off`), cached template databases, and
    /// fast isolated per-test database cloning (`CREATE DATABASE ... TEMPLATE ...`).
    ///

    pub enum PgServerInfo {
        case PgServerInfo({
            baseJdbcPrefix = String,
            adminDb        = String,
            querySuffix    = String,
            username       = String,
            password       = String,
            sslMode        = Option[String],
            isManaged      = Bool,
            rootDir        = String,
            dataDir        = String,
            pgCtlPath      = String
        })
    }

    def stateRegistryKey(): String = "weft.internal.pg_test_server.v1"

    def getRegistry(): ConcurrentHashMap[String, JObject] \ IO = {
        let props = System.getProperties();
        let keyObj: JObject = unchecked_cast(stateRegistryKey() as JObject);
        let existing = props.get(keyObj);
        if (not Objects.isNull(existing)) {
            unchecked_cast(existing as ConcurrentHashMap[String, JObject])
        } else {
            let fresh: ConcurrentHashMap[String, JObject] = new ConcurrentHashMap();
            let _ = fresh.put("lock", unchecked_cast(new ReentrantLock() as JObject));
            let _ = fresh.put("cloneLock", unchecked_cast(new ReentrantLock() as JObject));
            let _ = fresh.put("templates", unchecked_cast(new ConcurrentHashMap() as JObject));
            let _ = fresh.put("sharedDbs", unchecked_cast(new ConcurrentHashMap() as JObject));
            let _ = fresh.put("rollbackPools", unchecked_cast(new ConcurrentHashMap() as JObject));
            let _ = fresh.put("seqResets", unchecked_cast(new ConcurrentHashMap() as JObject));
            let _ = fresh.put("seq", unchecked_cast(new AtomicLong(0i64) as JObject));
            let prev = props.putIfAbsent(keyObj, unchecked_cast(fresh as JObject));
            if (Objects.isNull(prev)) fresh
            else unchecked_cast(prev as ConcurrentHashMap[String, JObject])
        }
    }

    def getLock(reg: ConcurrentHashMap[String, JObject], name: String): ReentrantLock \ IO =
        unchecked_cast(reg.get(name) as ReentrantLock)

    def getTemplatesMap(reg: ConcurrentHashMap[String, JObject]): ConcurrentHashMap[String, String] \ IO =
        unchecked_cast(reg.get("templates") as ConcurrentHashMap[String, String])

    def getSharedDbsMap(reg: ConcurrentHashMap[String, JObject]): ConcurrentHashMap[String, PostgresDb] \ IO =
        unchecked_cast(reg.get("sharedDbs") as ConcurrentHashMap[String, PostgresDb])

    def getRollbackPoolsMap(reg: ConcurrentHashMap[String, JObject]): ConcurrentHashMap[String, ConcurrentLinkedQueue[PostgresDb]] \ IO =
        unchecked_cast(reg.get("rollbackPools") as ConcurrentHashMap[String, ConcurrentLinkedQueue[PostgresDb]])

    def getSeqResetsMap(reg: ConcurrentHashMap[String, JObject]): ConcurrentHashMap[String, String] \ IO =
        unchecked_cast(reg.get("seqResets") as ConcurrentHashMap[String, String])

    def nextSeq(reg: ConcurrentHashMap[String, JObject]): Int64 \ IO = {
        let counter: AtomicLong = unchecked_cast(reg.get("seq") as AtomicLong);
        counter.incrementAndGet()
    }

    def currentPid(): Int64 \ IO =
        try {
            ProcessHandle.current().pid()
        } catch {
            case _: Exception => Int64.modulo(System.nanoTime(), 100000i64)
        }

    def readEnvOpt(name: String): Option[String] \ IO = {
        let raw = System.getenv(name);
        if (Objects.isNull(raw)) None
        else {
            let trimmed = String.trim(raw);
            if (String.isEmpty(trimmed)) None else Some(trimmed)
        }
    }

    def candidateBinDirs(): List[String] \ IO = {
        let overrideDir = match readEnvOpt("WEFT_PG_BIN") {
            case Some(d) => d :: Nil
            case None    => Nil
        };
        let pathDirs = match readEnvOpt("PATH") {
            case Some(p) =>
                let sep = JFile.pathSeparator;
                String.splitOn({substr = sep}, p) |> List.filter(s -> not String.isEmpty(s))
            case None => Nil
        };
        let wellKnown =
            "/opt/homebrew/opt/postgresql@18/bin" ::
            "/opt/homebrew/opt/postgresql@17/bin" ::
            "/opt/homebrew/opt/postgresql@16/bin" ::
            "/opt/homebrew/opt/postgresql@15/bin" ::
            "/opt/homebrew/opt/postgresql@14/bin" ::
            "/opt/homebrew/bin" ::
            "/usr/local/opt/postgresql@18/bin" ::
            "/usr/local/opt/postgresql@17/bin" ::
            "/usr/local/opt/postgresql@16/bin" ::
            "/usr/local/opt/postgresql@15/bin" ::
            "/usr/local/opt/postgresql@14/bin" ::
            "/usr/local/bin" ::
            "/usr/lib/postgresql/18/bin" ::
            "/usr/lib/postgresql/17/bin" ::
            "/usr/lib/postgresql/16/bin" ::
            "/usr/lib/postgresql/15/bin" ::
            "/usr/lib/postgresql/14/bin" ::
            "/Applications/Postgres.app/Contents/Versions/latest/bin" ::
            "/usr/bin" ::
            Nil;
        List.flatten(overrideDir :: pathDirs :: wellKnown :: Nil)
    }

    def findPgBinDir(): Option[String] \ IO = {
        let dirs = candidateBinDirs();
        List.find(dir -> {
            let initdb = new JFile(dir, "initdb");
            let pgCtl = new JFile(dir, "pg_ctl");
            let pgBin = new JFile(dir, "postgres");
            initdb.isFile() and initdb.canExecute() and
            pgCtl.isFile() and pgCtl.canExecute() and
            pgBin.isFile() and pgBin.canExecute()
        }, dirs)
    }

    ///
    /// Returns `true` when either `TEST_DATABASE_URL` is configured or local PostgreSQL
    /// binaries (`initdb`, `pg_ctl`, `postgres`) are available on this machine.
    ///
    pub def hasPostgresSupport(): Bool \ IO =
        Option.nonEmpty(readEnvOpt("TEST_DATABASE_URL")) or Option.nonEmpty(findPgBinDir())

    def splitJdbcParts(jdbcUrl: String): Result[String, (String, String, String)] = {
        let (withoutQuery, querySuffix) = match String.indexOfLeft({substr = "?"}, jdbcUrl) {
            case Some(qIdx) => (String.sliceLeft({end = qIdx}, jdbcUrl), String.sliceRight({start = qIdx}, jdbcUrl))
            case None       => (jdbcUrl, "")
        };
        match String.indexOfRight({substr = "/"}, withoutQuery) {
            case None => Err("Malformed PostgreSQL JDBC URL (missing /database): ${jdbcUrl}")
            case Some(slashIdx) =>
                let prefix = String.sliceLeft({end = slashIdx}, withoutQuery);
                let dbName = String.sliceRight({start = slashIdx + 1}, withoutQuery);
                if (String.isEmpty(dbName)) Err("Missing database name in PostgreSQL JDBC URL: ${jdbcUrl}")
                else Ok((prefix, dbName, querySuffix))
        }
    }

    def runProcess(cmd: List[String]): Result[String, String] \ IO = region rc {
        try {
            let arr = List.toArray(rc, cmd);
            let pb = new ProcessBuilder(arr);
            let _ = pb.redirectErrorStream(true);
            let proc = pb.start();
            let reader = new BufferedReader(new InputStreamReader(proc.getInputStream()));
            let sb = StringBuilder.empty(rc);
            def drain(): Unit \ {IO, Write[rc]} = {
                let line = reader.readLine();
                if (Objects.isNull(line)) ()
                else {
                    StringBuilder.appendLine(line, sb);
                    drain()
                }
            };
            drain();
            try { reader.close() } catch { case _: Throwable => () };
            let code = proc.waitFor();
            let out = StringBuilder.toString(sb);
            if (code == 0) Ok(out)
            else Err("Command failed (exit ${code}): ${String.intercalate(" ", cmd)}\n${out}")
        } catch {
            case ex: Exception =>
                let m = ex.getMessage();
                Err("Failed to execute '${String.intercalate(" ", cmd)}': ${if (Objects.isNull(m)) "process error" else m}")
        }
    }

    def allocateFreeLocalPort(): Result[String, Int32] \ IO =
        try {
            let sock = new ServerSocket(0, 1, InetAddress.getByName("127.0.0.1"));
            let port = sock.getLocalPort();
            sock.close();
            Ok(port)
        } catch {
            case ex: Exception =>
                let m = ex.getMessage();
                Err("Failed to allocate local port for test PostgreSQL: ${if (Objects.isNull(m)) "socket error" else m}")
        }

    def deleteTree(f: JFile): Unit \ IO =
        if (not f.exists()) ()
        else {
            if (f.isDirectory()) {
                let kids = f.listFiles();
                if (not Objects.isNull(kids)) {
                    let kidList = unsafe Read[Global] as IO { Array.toList(kids) };
                    List.forEach(deleteTree, kidList)
                } else ()
            } else ();
            let _ = f.delete();
            ()
        }

    def buildPgConfig(info: PgServerInfo, dbName: String, poolSize: Int32): PgConfig = {
        let PgServerInfo.PgServerInfo(s) = info;
        let url = "${s#baseJdbcPrefix}/${dbName}${s#querySuffix}";
        let base = Postgres.fromJdbcUrl(url, s#username, s#password)
            |> Postgres.withMaxConnections(Int32.max(1, poolSize))
            |> Postgres.withMinIdle(1)
            |> Postgres.withApplicationName("weft-test");
        match s#sslMode {
            case Some(m) => Postgres.withSslMode(m, base)
            case None    => base
        }
    }

    def openAdminConn(info: PgServerInfo): Result[String, Connection] \ IO = {
        let PgServerInfo.PgServerInfo(s) = info;
        let url = "${s#baseJdbcPrefix}/${s#adminDb}${s#querySuffix}";
        try {
            let props = new Properties();
            if (not String.isEmpty(s#username)) { let _ = props.setProperty("user", s#username); () } else ();
            if (not String.isEmpty(s#password)) { let _ = props.setProperty("password", s#password); () } else ();
            let _ = props.setProperty("connectTimeout", "10");
            match s#sslMode {
                case Some(m) => let _ = props.setProperty("sslmode", m); ()
                case None    => ()
            };
            let drv = new Driver();
            let conn = drv.connect(url, props);
            if (Objects.isNull(conn)) Err("Failed to connect to PostgreSQL admin URL: ${url}")
            else {
                conn.setAutoCommit(true);
                Ok(conn)
            }
        } catch {
            case ex: SQLException =>
                let m = ex.getMessage();
                Err("PostgreSQL admin connection failed (${url}): ${if (Objects.isNull(m)) "SQL error" else m}")
        }
    }

    def getOrOpenAdminConn(reg: ConcurrentHashMap[String, JObject], info: PgServerInfo): Result[String, Connection] \ IO = {
        let existing = reg.get("adminConn");
        let reusable = if (Objects.isNull(existing)) None else {
            let c: Connection = unchecked_cast(existing as Connection);
            let alive = try { not c.isClosed() } catch { case _: Throwable => false };
            if (alive) Some(c) else {
                let _ = reg.remove("adminConn");
                try { c.close() } catch { case _: Throwable => () };
                None
            }
        };
        match reusable {
            case Some(c) => Ok(c)
            case None =>
                match openAdminConn(info) {
                    case Err(e) => Err(e)
                    case Ok(c)  =>
                        let _ = reg.put("adminConn", unchecked_cast(c as JObject));
                        Ok(c)
                }
        }
    }

    def closeCachedAdminConn(reg: ConcurrentHashMap[String, JObject]): Unit \ IO = {
        let prev = reg.remove("adminConn");
        if (not Objects.isNull(prev)) {
            let c: Connection = unchecked_cast(prev as Connection);
            try { c.close() } catch { case _: Throwable => () }
        } else ()
    }

    def execAdminSqlWithConn(conn: Connection, sql: String): Result[String, Unit] \ IO =
        try {
            let stmt = conn.createStatement();
            let innerRes = try {
                let _ = stmt.execute(sql);
                Ok(())
            } catch {
                case ex: SQLException =>
                    let m = ex.getMessage();
                    Err(if (Objects.isNull(m)) "SQL error executing '${sql}'" else m)
            };
            try { stmt.close() } catch { case _: Throwable => () };
            innerRes
        } catch {
            case ex: SQLException =>
                let m = ex.getMessage();
                Err(if (Objects.isNull(m)) "SQL error" else m)
        }

    def execAdminSql(info: PgServerInfo, sql: String): Result[String, Unit] \ IO = {
        let reg = getRegistry();
        let adminLock = getLock(reg, "cloneLock");
        adminLock.lock();
        let res = try {
            match getOrOpenAdminConn(reg, info) {
                case Err(e) => Err(e)
                case Ok(conn) =>
                    match execAdminSqlWithConn(conn, sql) {
                        case Ok(()) => Ok(())
                        case Err(firstErr) =>
                            let stillOpen = try { not conn.isClosed() } catch { case _: Throwable => false };
                            if (stillOpen) Err(firstErr)
                            else {
                                closeCachedAdminConn(reg);
                                match getOrOpenAdminConn(reg, info) {
                                    case Err(e2)   => Err(e2)
                                    case Ok(conn2) => execAdminSqlWithConn(conn2, sql)
                                }
                            }
                    }
            }
        } catch {
            case ex: Throwable =>
                adminLock.unlock();
                throw ex
        };
        adminLock.unlock();
        res
    }

    def createDbFromTemplate(info: PgServerInfo, dbName: String, tplName: String): Result[String, Unit] \ IO =
        match execAdminSql(info, "CREATE DATABASE \"${dbName}\" WITH (TEMPLATE \"${tplName}\", STRATEGY = FILE_COPY)") {
            case Ok(()) => Ok(())
            case Err(_) => execAdminSql(info, "CREATE DATABASE \"${dbName}\" TEMPLATE \"${tplName}\"")
        }

    def execAdminSqlBestEffort(info: PgServerInfo, sql: String): Unit \ IO = {
        let _ = execAdminSql(info, sql);
        ()
    }

    def terminateDbSessions(info: PgServerInfo, dbName: String): Unit \ IO = {
        let escaped = String.replace({src = "'"}, {dst = "''"}, dbName);
        execAdminSqlBestEffort(
            info,
            "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = '${escaped}' AND pid <> pg_backend_pid()"
        )
    }

    def dropDatabaseForce(info: PgServerInfo, dbName: String): Unit \ IO =
        match execAdminSql(info, "DROP DATABASE IF EXISTS \"${dbName}\" WITH (FORCE)") {
            case Ok(()) => ()
            case Err(_) =>
                terminateDbSessions(info, dbName);
                execAdminSqlBestEffort(info, "DROP DATABASE IF EXISTS \"${dbName}\"")
        }

    def registerShutdownCleanup(reg: ConcurrentHashMap[String, JObject], info: PgServerInfo): Unit \ IO = {
        let hook = new Thread(new Runnable {
            def $run(_this: Runnable): Unit \ IO = {
                try {
                    let sharedMap = getSharedDbsMap(reg);
                    let sharedIter = sharedMap.values().iterator();
                    def closeShared(): Unit \ IO =
                        if (sharedIter.hasNext()) {
                            let db = sharedIter.next();
                            try { Postgres.close(db) } catch { case _: Throwable => () };
                            closeShared()
                        } else ();
                    closeShared();

                    let PgServerInfo.PgServerInfo(s) = info;
                    if (s#isManaged) {
                        closeCachedAdminConn(reg);
                        let _ = runProcess(s#pgCtlPath :: "-D" :: s#dataDir :: "-m" :: "immediate" :: "-w" :: "-t" :: "10" :: "stop" :: Nil);
                        deleteTree(new JFile(s#rootDir))
                    } else {
                        let tplMap = getTemplatesMap(reg);
                        let tplIter = tplMap.values().iterator();
                        def dropTpls(): Unit \ IO =
                            if (tplIter.hasNext()) {
                                let tName = tplIter.next();
                                dropDatabaseForce(info, tName);
                                dropTpls()
                            } else ();
                        dropTpls();
                        closeCachedAdminConn(reg)
                    }
                } catch {
                    case _: Throwable => ()
                }
            }
        });
        Runtime.getRuntime().addShutdownHook(hook)
    }

    def readFileBestEffort(path: String): String \ IO =
        try {
            let f = new JFile(path);
            if (not f.isFile()) ""
            else Files.readString(f.toPath(), StandardCharsets.UTF_8)
        } catch {
            case _: Throwable => ""
        }

    def shortTempRoot(): String \ IO = {
        let unixTmp = new JFile("/tmp");
        if (unixTmp.isDirectory() and unixTmp.canWrite()) "/tmp"
        else System.getProperty("java.io.tmpdir")
    }

    def startManagedPostgres(): Result[String, PgServerInfo] \ IO =
        match findPgBinDir() {
            case None =>
                Err("PostgreSQL test binaries (initdb/pg_ctl/postgres) not found. Set TEST_DATABASE_URL or install PostgreSQL (e.g. 'brew install postgresql@16').")
            case Some(binDir) =>
                match allocateFreeLocalPort() {
                    case Err(e) => Err(e)
                    case Ok(port) =>
                        let tmpDir = shortTempRoot();
                        let shortTag = Int64.modulo(Int64.abs(System.nanoTime()), 999999i64);
                        let rootPath = "${tmpDir}/wpg-${currentPid()}-${shortTag}";
                        let dataPath = "${rootPath}/d";
                        let sockPath = "${rootPath}/s";
                        let logPath = "${rootPath}/pg.log";
                        let _ = (new JFile(sockPath)).mkdirs();
                        let initdbPath = "${binDir}/initdb";
                        let pgCtlPath = "${binDir}/pg_ctl";
                        match runProcess(
                            initdbPath :: "-D" :: dataPath :: "-U" :: "postgres" ::
                            "--auth=trust" :: "--encoding=UTF8" :: "--locale=C" :: "--no-sync" :: Nil
                        ) {
                            case Err(e) =>
                                deleteTree(new JFile(rootPath));
                                Err(e)
                            case Ok(_) =>
                                let pgOpts =
                                    "-p ${port} -h 127.0.0.1 -k ${sockPath} " +
                                    "-c fsync=off -c synchronous_commit=off -c full_page_writes=off " +
                                    "-c wal_level=minimal -c max_wal_senders=0 " +
                                    "-c max_connections=100 -c shared_buffers=32MB -c log_min_messages=warning";
                                match runProcess(
                                    pgCtlPath :: "-D" :: dataPath :: "-l" :: logPath ::
                                    "-o" :: pgOpts :: "-w" :: "-t" :: "30" :: "start" :: Nil
                                ) {
                                    case Err(e) =>
                                        let logText = readFileBestEffort(logPath);
                                        deleteTree(new JFile(rootPath));
                                        if (String.isEmpty(logText)) Err(e)
                                        else Err("${e}\n--- pg.log ---\n${logText}")
                                    case Ok(_) =>
                                        Ok(PgServerInfo.PgServerInfo({
                                            baseJdbcPrefix = "jdbc:postgresql://127.0.0.1:${port}",
                                            adminDb        = "postgres",
                                            querySuffix    = "",
                                            username       = "postgres",
                                            password       = "",
                                            sslMode        = Some("disable"),
                                            isManaged      = true,
                                            rootDir        = rootPath,
                                            dataDir        = dataPath,
                                            pgCtlPath      = pgCtlPath
                                        }))
                                }
                        }
                }
        }

    def startFromTestDatabaseUrl(rawUrl: String): Result[String, PgServerInfo] =
        match Postgres.fromDatabaseUrl(rawUrl) {
            case Err(e) => Err("Invalid TEST_DATABASE_URL: ${e}")
            case Ok(cfg) =>
                match splitJdbcParts(Postgres.jdbcUrl(cfg)) {
                    case Err(e) => Err(e)
                    case Ok((prefix, dbName, qSuffix)) =>
                        Ok(PgServerInfo.PgServerInfo({
                            baseJdbcPrefix = prefix,
                            adminDb        = dbName,
                            querySuffix    = qSuffix,
                            username       = Postgres.username(cfg),
                            password       = Postgres.password(cfg),
                            sslMode        = Postgres.sslMode(cfg),
                            isManaged      = false,
                            rootDir        = "",
                            dataDir        = "",
                            pgCtlPath      = ""
                        }))
                }
        }

    def ensureServer(): Result[String, PgServerInfo] \ IO = {
        let reg = getRegistry();
        let existing = reg.get("server");
        if (not Objects.isNull(existing)) {
            Ok(unchecked_cast(existing as PgServerInfo))
        } else {
            let existingErr = reg.get("serverError");
            if (not Objects.isNull(existingErr)) {
                Err(unchecked_cast(existingErr as String))
            } else {
                let lock = getLock(reg, "lock");
                lock.lock();
                try {
                    let recheck = reg.get("server");
                    if (not Objects.isNull(recheck)) {
                        lock.unlock();
                        Ok(unchecked_cast(recheck as PgServerInfo))
                    } else {
                        let recheckErr = reg.get("serverError");
                        if (not Objects.isNull(recheckErr)) {
                            lock.unlock();
                            Err(unchecked_cast(recheckErr as String))
                        } else {
                            let res = match readEnvOpt("TEST_DATABASE_URL") {
                                case Some(url) => startFromTestDatabaseUrl(url)
                                case None      => startManagedPostgres()
                            };
                            match res {
                                case Ok(info) =>
                                    let _ = reg.put("server", unchecked_cast(info as JObject));
                                    registerShutdownCleanup(reg, info);
                                    lock.unlock();
                                    Ok(info)
                                case Err(e) =>
                                    let _ = reg.put("serverError", unchecked_cast(e as JObject));
                                    lock.unlock();
                                    Err(e)
                            }
                        }
                    }
                } catch {
                    case ex: Throwable =>
                        lock.unlock();
                        throw ex
                }
            }
        }
    }

    def sanitizeKey(raw: String): String \ IO = {
        let hash8 = String.sliceLeft({end = 8}, Crypto.sha256Hex(raw));
        let cleaned = raw
            |> String.toLowerCase
            |> String.toList
            |> List.map(c -> if ((c >= 'a' and c <= 'z') or (c >= '0' and c <= '9')) c else '_')
            |> List.take(18)
            |> List.toString;
        let alpha = String.replace({src = "["}, {dst = ""}, cleaned)
            |> String.replace({src = "]"}, {dst = ""})
            |> String.replace({src = ", "}, {dst = ""});
        let prefix = if (String.isEmpty(alpha)) "tpl" else alpha;
        "weft_tpl_${prefix}_${hash8}_${currentPid()}"
    }

    def captureAssert(f: Unit -> a \ ef): Result[RichString, a] \ (ef - Assert) =
        run {
            Ok(f())
        } with handler Assert {
            def assert(cond, msg, k) =
                if (cond) {
                    k()
                } else {
                    Err(msg)
                }
        }

    def ensureTemplate(
        reg: ConcurrentHashMap[String, JObject],
        info: PgServerInfo,
        templateKey: String,
        setup: PostgresDb -> Unit \ ef1
    ): Result[String, String] \ ef1 + {IO, Assert} = {
        let tplMap = getTemplatesMap(reg);
        let existing = tplMap.get(templateKey);
        if (not Objects.isNull(existing)) {
            Ok(existing)
        } else {
            let lock = getLock(reg, "lock");
            lock.lock();
            try {
                let recheck = tplMap.get(templateKey);
                if (not Objects.isNull(recheck)) {
                    lock.unlock();
                    Ok(recheck)
                } else {
                    let tplName = sanitizeKey(templateKey);
                    dropDatabaseForce(info, tplName);
                    match execAdminSql(info, "CREATE DATABASE \"${tplName}\"") {
                        case Err(e) =>
                            lock.unlock();
                            Err("Failed to create template database '${tplName}': ${e}")
                        case Ok(()) =>
                            let cfg = buildPgConfig(info, tplName, 2);
                            match Postgres.open(cfg) {
                                case Err(e) =>
                                    dropDatabaseForce(info, tplName);
                                    lock.unlock();
                                    Err("Failed to connect to template database '${tplName}': ${e}")
                                case Ok(tplDb) =>
                                    let setupOutcome: Result[Throwable, Result[RichString, Unit]] = try {
                                        Ok(captureAssert(() -> setup(tplDb)))
                                    } catch {
                                        case ex: Throwable => Err(ex)
                                    };
                                    Postgres.close(tplDb);
                                    terminateDbSessions(info, tplName);
                                    match setupOutcome {
                                        case Err(ex) =>
                                            dropDatabaseForce(info, tplName);
                                            lock.unlock();
                                            throw ex
                                        case Ok(Err(assertMsg)) =>
                                            dropDatabaseForce(info, tplName);
                                            lock.unlock();
                                            Assert.assert(false, assertMsg);
                                            Err("Template setup assertion failed")
                                        case Ok(Ok(())) =>
                                            let _ = tplMap.put(templateKey, tplName);
                                            lock.unlock();
                                            Ok(tplName)
                                    }
                            }
                    }
                }
            } catch {
                case ex: Throwable =>
                    lock.unlock();
                    throw ex
            }
        }
    }

    ///
    /// Runs `f(db)` against a freshly cloned PostgreSQL database from the cached template
    /// `templateKey`, guaranteeing pool closure and `DROP DATABASE` cleanup on exit.
    ///
    pub def withClonedTemplateDb(
        templateKey: String,
        poolSize: Int32,
        setup: PostgresDb -> Unit \ ef1,
        f: PostgresDb -> a \ ef2
    ): a \ ef1 + ef2 + {IO, Assert} = {
        let reg = getRegistry();
        match ensureServer() {
            case Err(msg) =>
                Assert.fail(msg);
                unreachable!()
            case Ok(info) =>
                match ensureTemplate(reg, info, templateKey, setup) {
                    case Err(msg) =>
                        Assert.fail(msg);
                        unreachable!()
                    case Ok(tplName) =>
                        let testDbName = "weft_t_${currentPid()}_${nextSeq(reg)}";
                        let cloneRes = createDbFromTemplate(info, testDbName, tplName);
                        match cloneRes {
                            case Err(msg) =>
                                Assert.fail("Failed to clone test PostgreSQL database '${testDbName}' from '${tplName}': ${msg}");
                                unreachable!()
                            case Ok(()) =>
                                let cfg = buildPgConfig(info, testDbName, poolSize);
                                match Postgres.open(cfg) {
                                    case Err(msg) =>
                                        dropDatabaseForce(info, testDbName);
                                        Assert.fail("Failed to open cloned test PostgreSQL database '${testDbName}': ${msg}");
                                        unreachable!()
                                    case Ok(db) =>
                                        let outcome: Result[Throwable, Result[RichString, a]] = try {
                                            Ok(captureAssert(() -> f(db)))
                                        } catch {
                                            case ex: Throwable => Err(ex)
                                        };
                                        Postgres.close(db);
                                        dropDatabaseForce(info, testDbName);
                                        match outcome {
                                            case Err(ex)         => throw ex
                                            case Ok(Ok(v))       => v
                                            case Ok(Err(msg))    =>
                                                Assert.assert(false, msg);
                                                unreachable!()
                                        }
                                }
                        }
                }
        }
    }

    ///
    /// Returns (or initializes once per JVM) a shared pooled `PostgresDb` cloned from `templateKey`,
    /// intended for outer-transaction rollback tests (`Postgres.runInRollbackTx`).
    ///
    pub def withSharedRollbackDb(
        templateKey: String,
        poolSize: Int32,
        setup: PostgresDb -> Unit \ ef1,
        f: PostgresDb -> a \ ef2
    ): a \ ef1 + ef2 + {IO, Assert} = {
        let reg = getRegistry();
        match ensureServer() {
            case Err(msg) =>
                Assert.fail(msg);
                unreachable!()
            case Ok(info) =>
                let sharedMap = getSharedDbsMap(reg);
                let existing = sharedMap.get(templateKey);
                let db = if (not Objects.isNull(existing)) {
                    existing
                } else {
                    match ensureTemplate(reg, info, templateKey, setup) {
                        case Err(msg) =>
                            Assert.fail(msg);
                            unreachable!()
                        case Ok(tplName) =>
                            let lock = getLock(reg, "lock");
                            lock.lock();
                            try {
                                let recheck = sharedMap.get(templateKey);
                                if (not Objects.isNull(recheck)) {
                                    lock.unlock();
                                    recheck
                                } else {
                                    let sharedName = "weft_s_${currentPid()}_${nextSeq(reg)}";
                                    match createDbFromTemplate(info, sharedName, tplName) {
                                        case Err(msg) =>
                                            lock.unlock();
                                            Assert.fail("Failed to clone shared PostgreSQL database '${sharedName}': ${msg}");
                                            unreachable!()
                                        case Ok(()) =>
                                            let cfg = buildPgConfig(info, sharedName, Int32.max(4, poolSize));
                                            match Postgres.open(cfg) {
                                                case Err(msg) =>
                                                    dropDatabaseForce(info, sharedName);
                                                    lock.unlock();
                                                    Assert.fail("Failed to open shared PostgreSQL database '${sharedName}': ${msg}");
                                                    unreachable!()
                                                case Ok(opened) =>
                                                    let _ = sharedMap.put(templateKey, opened);
                                                    let tplMap = getTemplatesMap(reg);
                                                    let _ = tplMap.put("__shared_${sharedName}", sharedName);
                                                    lock.unlock();
                                                    opened
                                            }
                                    }
                                }
                            } catch {
                                case ex: Throwable =>
                                    lock.unlock();
                                    throw ex
                            }
                    }
                };
                f(db)
        }
    }

    def escapeSqlLit(s: String): String =
        String.replace({src = "'"}, {dst = "''"}, s)

    def quotePgIdent(s: String): String = {
        let escaped = String.replace({src = "\""}, {dst = "\"\""}, s);
        "\"${escaped}\""
    }

    def buildSequenceResetSql(db: PostgresDb): String \ IO = {
        let rowsRes = run {
            Db.querySql(
                "SELECT schemaname, sequencename, last_value " +
                "FROM pg_sequences WHERE schemaname = current_schema() ORDER BY sequencename"
            )
        } with Postgres.runWith(db)
          with DbError.runToResult;
        match rowsRes {
            case Err(_) => ""
            case Ok(rows) =>
                let tuples = List.filterMap(r -> {
                    match (Row.getString("schemaname", r), Row.getString("sequencename", r)) {
                        case (Some(sch), Some(seq)) =>
                            let qname = "${quotePgIdent(sch)}.${quotePgIdent(seq)}";
                            let (baseVal, baseCalled) = match Row.getInt64("last_value", r) {
                                case Some(v) => (v, "true")
                                case None    => (1i64, "false")
                            };
                            Some("('${escapeSqlLit(qname)}', ${baseVal}::bigint, ${baseCalled})")
                        case _ => None
                    }
                }, rows);
                if (List.isEmpty(tuples)) ""
                else {
                    let valsList = String.intercalate(", ", tuples);
                    "SELECT setval(v.qname::regclass, v.base_val, v.base_called) " +
                    "FROM (VALUES ${valsList}) AS v(qname, base_val, base_called) " +
                    "JOIN pg_sequences s " +
                    "  ON ('\"' || replace(s.schemaname, '\"', '\"\"') || '\".\"' || replace(s.sequencename, '\"', '\"\"') || '\"') = v.qname " +
                    "WHERE (s.last_value IS NOT NULL) <> v.base_called " +
                    "   OR (s.last_value IS NOT NULL AND s.last_value <> v.base_val)"
                }
        }
    }

    def runSequenceResetOnConn(resetSql: String, conn: Connection): Unit \ IO =
        if (String.isEmpty(resetSql)) ()
        else {
            let stmt = conn.createStatement();
            try {
                let rs = stmt.executeQuery(resetSql);
                try { rs.close() } catch { case _: Throwable => () }
            } catch {
                case _: Throwable => ()
            };
            try { stmt.close() } catch { case _: Throwable => () }
        }

    ///
    /// Runs `f(db, session)` against an exclusively checked-out warm PostgreSQL database cloned
    /// from `templateKey`, inside a pinned outer transaction (`RollbackSession`) that rolls back
    /// all writes and resets any modified PostgreSQL sequences to their exact post-setup state in <1ms!
    ///
    /// Warm databases are pooled in a lock-free `ConcurrentLinkedQueue` per `templateKey`:
    /// sequential runs reuse a single warm database, while concurrent test workers automatically
    /// check out independent warm clones so parallel `setval` sequence resets and row locks never collide.
    ///
    pub def withRollbackSession(
        templateKey: String,
        poolSize: Int32,
        setup: PostgresDb -> Unit \ ef1,
        f: (PostgresDb, RollbackSession) -> a \ ef2
    ): a \ ef1 + ef2 + {IO, Assert} = {
        let reg = getRegistry();
        match ensureServer() {
            case Err(msg) =>
                Assert.fail(msg);
                unreachable!()
            case Ok(info) =>
                match ensureTemplate(reg, info, templateKey, setup) {
                    case Err(msg) =>
                        Assert.fail(msg);
                        unreachable!()
                    case Ok(tplName) =>
                        let poolsMap = getRollbackPoolsMap(reg);
                        let existingQ = poolsMap.get(templateKey);
                        let queue: ConcurrentLinkedQueue[PostgresDb] = if (not Objects.isNull(existingQ)) {
                            existingQ
                        } else {
                            let freshQ: ConcurrentLinkedQueue[PostgresDb] = new ConcurrentLinkedQueue();
                            let prevQ = poolsMap.putIfAbsent(templateKey, freshQ);
                            if (Objects.isNull(prevQ)) freshQ else prevQ
                        };
                        let polled = queue.poll();
                        let db = if (not Objects.isNull(polled)) {
                            polled
                        } else {
                            let warmName = "weft_w_${currentPid()}_${nextSeq(reg)}";
                            match createDbFromTemplate(info, warmName, tplName) {
                                case Err(msg) =>
                                    Assert.fail("Failed to clone warm PostgreSQL rollback database '${warmName}': ${msg}");
                                    unreachable!()
                                case Ok(()) =>
                                    let cfg = buildPgConfig(info, warmName, Int32.max(2, Int32.min(8, poolSize)));
                                    match Postgres.open(cfg) {
                                        case Err(msg) =>
                                            dropDatabaseForce(info, warmName);
                                            Assert.fail("Failed to open warm PostgreSQL rollback database '${warmName}': ${msg}");
                                            unreachable!()
                                        case Ok(opened) =>
                                            let sharedMap = getSharedDbsMap(reg);
                                            let _ = sharedMap.put("__warm_${warmName}", opened);
                                            let tplMap = getTemplatesMap(reg);
                                            let _ = tplMap.put("__warm_${warmName}", warmName);
                                            opened
                                    }
                            }
                        };
                        let seqMap = getSeqResetsMap(reg);
                        let existingSql = seqMap.get(templateKey);
                        let resetSql = if (not Objects.isNull(existingSql)) {
                            existingSql
                        } else {
                            let built = buildSequenceResetSql(db);
                            let _ = seqMap.putIfAbsent(templateKey, built);
                            built
                        };
                        match Postgres.openRollbackSession(db) {
                            case Err((_, msg)) =>
                                let _ = queue.offer(db);
                                Assert.fail("Failed to open PostgreSQL RollbackSession for '${templateKey}': ${msg}");
                                unreachable!()
                            case Ok(session) =>
                                let outcome: Result[Throwable, Result[RichString, a]] = try {
                                    Ok(captureAssert(() -> f(db, session)))
                                } catch {
                                    case ex: Throwable => Err(ex)
                                };
                                Postgres.closeRollbackSession(session, conn -> runSequenceResetOnConn(resetSql, conn));
                                let _ = queue.offer(db);
                                match outcome {
                                    case Err(ex)      => throw ex
                                    case Ok(Ok(v))    => v
                                    case Ok(Err(msg)) =>
                                        Assert.assert(false, msg);
                                        unreachable!()
                                }
                        }
                }
        }
    }

}
