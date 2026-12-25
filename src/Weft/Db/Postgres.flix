pub mod Weft.Db.Postgres {
    use Weft.Db.ConnectionPool
    use Weft.Db.ConnectionPool.PoolConfig
    use Weft.Db.ConnectionPool.PoolStats
    use Weft.Db.Jdbc
    use Weft.Db.Jdbc.RollbackSession
    use Weft.Db.Postgres.Config
    use Weft.Db.Postgres.Db
    use Weft.DbError
    use Weft.Sql.Dialect
    use Weft.Url

    import java.util.Objects
    import java.lang.Exception
    import java.lang.Throwable
    import java.net.URI
    import java.sql.Connection
    import java.sql.SQLException
    import java.util.Properties
    import org.postgresql.Driver

    ///
    /// Thread-safe handle to a pooled PostgreSQL database backed by `Weft.Db.ConnectionPool`.
    ///
    pub enum Db {
        case Db(ConnectionPool, String)
    }

    ///
    /// Configuration for opening a pooled PostgreSQL JDBC connection pool (`Weft.Db.Postgres`).
    ///
    pub enum Config {
        case Config({
            jdbcUrl           = String,
            username          = String,
            password          = String,
            sslMode           = Option[String],
            applicationName   = String,
            connectTimeoutSec = Int32,
            poolConfig        = PoolConfig
        })
    }

    instance Eq[Config] {
        pub def eq(a: Config, b: Config): Bool =
            let Config.Config(x) = a;
            let Config.Config(y) = b;
            x#jdbcUrl == y#jdbcUrl and
            x#username == y#username and
            x#password == y#password and
            x#sslMode == y#sslMode and
            x#applicationName == y#applicationName and
            x#connectTimeoutSec == y#connectTimeoutSec and
            x#poolConfig == y#poolConfig
    }

    // --- Configuration Constructors, Accessors & Builders ---

    ///
    /// Creates a PostgreSQL configuration targeting `host:port/database`.
    ///
    pub def config(host: String, port: Int32, database: String, username: String, password: String): Config =
        Config.Config({
            jdbcUrl           = "jdbc:postgresql://${host}:${port}/${database}",
            username          = username,
            password          = password,
            sslMode           = None,
            applicationName   = "weft",
            connectTimeoutSec = 10,
            poolConfig        = ConnectionPool.defaultConfig()
        })

    ///
    /// Creates a local PostgreSQL configuration targeting `127.0.0.1:5432/database`.
    ///
    pub def local(database: String, username: String, password: String): Config =
        config("127.0.0.1", 5432, database, username, password)

    ///
    /// Creates a PostgreSQL configuration directly from a JDBC URL
    /// (e.g. `"jdbc:postgresql://db.internal:5432/app?sslmode=require"`).
    ///
    pub def fromJdbcUrl(jdbcUrl: String, username: String, password: String): Config =
        Config.Config({
            jdbcUrl           = jdbcUrl,
            username          = username,
            password          = password,
            sslMode           = None,
            applicationName   = "weft",
            connectTimeoutSec = 10,
            poolConfig        = ConnectionPool.defaultConfig()
        })

    ///
    /// Parses a standard `DATABASE_URL` URI:
    /// `"postgres://user:pass@host:5432/mydb?sslmode=require"` or `"postgresql://..."`.
    ///
    pub def fromDatabaseUrl(rawUrl: String): Result[String, Config] = {
        let trimmed = String.trim(rawUrl);
        let low = String.toLowerCase(trimmed);
        if (String.startsWith({prefix = "jdbc:postgresql://"}, low))
            Ok(fromJdbcUrl(trimmed, "", ""))
        else {
            let afterSchemeOpt =
                if (String.startsWith({prefix = "postgres://"}, low))
                    Some(String.sliceRight({start = 11}, trimmed))
                else if (String.startsWith({prefix = "postgresql://"}, low))
                    Some(String.sliceRight({start = 13}, trimmed))
                else
                    None;
            match afterSchemeOpt {
                case None =>
                    Err("DATABASE_URL must start with postgres://, postgresql://, or jdbc:postgresql://")
                case Some(rest0) =>
                    // Strip any #fragment first
                    let rest = match String.indexOfLeft({substr = "#"}, rest0) {
                        case Some(idx) => String.sliceLeft({end = idx}, rest0)
                        case None      => rest0
                    };
                    // Split authority from /path[?query]
                    let (authority, pathAndQuery) = match String.indexOfLeft({substr = "/"}, rest) {
                        case Some(idx) => (String.sliceLeft({end = idx}, rest), String.sliceRight({start = idx + 1}, rest))
                        case None      => (rest, "")
                    };
                    let (rawDbName, queryStr) = match String.indexOfLeft({substr = "?"}, pathAndQuery) {
                        case Some(idx) => (String.sliceLeft({end = idx}, pathAndQuery), String.sliceRight({start = idx + 1}, pathAndQuery))
                        case None      => (pathAndQuery, "")
                    };
                    // Split optional userInfo@hostPort (last '@' handles unencoded '@' in edge cases, standard is single '@')
                    let (userInfoOpt, hostPortRaw) = match String.indexOfRight({substr = "@"}, authority) {
                        case Some(idx) => (Some(String.sliceLeft({end = idx}, authority)), String.sliceRight({start = idx + 1}, authority))
                        case None      => (None, authority)
                    };
                    let (user, pass) = match userInfoOpt {
                        case Some(ui) => parseUserInfo(ui)
                        case None     => ("", "")
                    };
                    if (String.isEmpty(rawDbName))
                        Err("Missing database name in DATABASE_URL")
                    else if (String.isEmpty(hostPortRaw) and not String.contains({substr = "host="}, queryStr))
                        Err("Missing host in DATABASE_URL")
                    else {
                        match normalizeHostPort(hostPortRaw) {
                            case Err(e) => Err(e)
                            case Ok(normHostPort) =>
                                // Keep rawDbName percent-encoded in JDBC URL (never decode %3F into '?' -> prevents JDBC param injection!)
                                let queryParams = Url.parseQuery(queryStr);
                                let sslOpt = Map.get("sslmode", queryParams);
                                let jdbc = if (String.isEmpty(queryStr))
                                    "jdbc:postgresql://${normHostPort}/${rawDbName}"
                                else
                                    "jdbc:postgresql://${normHostPort}/${rawDbName}?${queryStr}";
                                Ok(Config.Config({
                                    jdbcUrl           = jdbc,
                                    username          = user,
                                    password          = pass,
                                    sslMode           = sslOpt,
                                    applicationName   = "weft",
                                    connectTimeoutSec = 10,
                                    poolConfig        = ConnectionPool.defaultConfig()
                                }))
                        }
                    }
            }
        }
    }

    def normalizeHostPort(raw: String): Result[String, String] =
        if (String.isEmpty(raw))
            Ok("")
        else if (String.contains({substr = ","}, raw)) {
            // Multi-host PostgreSQL HA URL (host1:5432,host2:5432) — preserve verbatim if no whitespace/injection
            if (String.contains({substr = " "}, raw) or String.contains({substr = "?"}, raw))
                Err("Invalid host list in DATABASE_URL")
            else
                Ok(raw)
        } else if (String.startsWith({prefix = "["}, raw)) {
            // Bracketed IPv6 literal ([::1] or [::1]:5433)
            match String.indexOfLeft({substr = "]"}, raw) {
                case None => Err("Malformed IPv6 host in DATABASE_URL")
                case Some(endIdx) =>
                    let hostPart = String.slice({start = 0}, {end = endIdx + 1}, raw);
                    let tail = String.sliceRight({start = endIdx + 1}, raw);
                    if (String.isEmpty(tail)) Ok("${hostPart}:5432")
                    else if (String.startsWith({prefix = ":"}, tail)) {
                        match Int32.fromString(String.sliceRight({start = 1}, tail)) {
                            case Some(p) if p > 0 and p <= 65535 => Ok("${hostPart}:${p}")
                            case _ => Err("Invalid port in DATABASE_URL")
                        }
                    } else Err("Malformed IPv6 host:port in DATABASE_URL")
            }
        } else {
            match String.indexOfRight({substr = ":"}, raw) {
                case None =>
                    Ok("${raw}:5432")
                case Some(idx) =>
                    let h = String.sliceLeft({end = idx}, raw);
                    let pStr = String.sliceRight({start = idx + 1}, raw);
                    if (String.isEmpty(h))
                        Err("Missing host in DATABASE_URL")
                    else match Int32.fromString(pStr) {
                        case Some(p) if p > 0 and p <= 65535 => Ok("${h}:${p}")
                        case _ => Err("Invalid port '${pStr}' in DATABASE_URL")
                    }
            }
        }

    ///
    /// Replaces or removes any query parameter matching `paramName` (case-insensitive) in `jdbcUrl`
    /// so explicit builder calls (`withSslMode`, `withApplicationName`, `withConnectTimeoutSec`)
    /// are never silently overridden by URL query parameters in `org.postgresql.Driver`.
    ///
    def stripJdbcQueryParam(paramName: String, url: String): String =
        match String.indexOfLeft({substr = "?"}, url) {
            case None => url
            case Some(qIdx) =>
                let base = String.sliceLeft({end = qIdx}, url);
                let qs = String.sliceRight({start = qIdx + 1}, url);
                let targetLow = String.toLowerCase(paramName);
                let kept = String.splitOn({substr = "&"}, qs)
                    |> List.filter(part -> {
                        let k = match String.indexOfLeft({substr = "="}, part) {
                            case Some(eqIdx) => String.sliceLeft({end = eqIdx}, part)
                            case None        => part
                        };
                        not String.isEmpty(part) and String.toLowerCase(k) != targetLow
                    });
                if (List.isEmpty(kept)) base
                else "${base}?" + String.intercalate("&", kept)
        }

    pub def jdbcUrl(cfg: Config): String          = let Config.Config(r) = cfg; r#jdbcUrl
    pub def username(cfg: Config): String         = let Config.Config(r) = cfg; r#username
    pub def password(cfg: Config): String         = let Config.Config(r) = cfg; r#password
    pub def sslMode(cfg: Config): Option[String]  = let Config.Config(r) = cfg; r#sslMode
    pub def applicationName(cfg: Config): String  = let Config.Config(r) = cfg; r#applicationName
    pub def connectTimeoutSec(cfg: Config): Int32 = let Config.Config(r) = cfg; r#connectTimeoutSec
    pub def poolConfig(cfg: Config): PoolConfig   = let Config.Config(r) = cfg; r#poolConfig

    pub def withPoolConfig(pc: PoolConfig, cfg: Config): Config =
        let Config.Config(r) = cfg;
        Config.Config({ poolConfig = pc | r })

    pub def withMaxConnections(n: Int32, cfg: Config): Config =
        withPoolConfig(ConnectionPool.withMaxConnections(n, poolConfig(cfg)), cfg)

    pub def withMinIdle(n: Int32, cfg: Config): Config =
        withPoolConfig(ConnectionPool.withMinIdle(n, poolConfig(cfg)), cfg)

    pub def withAcquireTimeoutMs(ms: Int64, cfg: Config): Config =
        withPoolConfig(ConnectionPool.withAcquireTimeoutMs(ms, poolConfig(cfg)), cfg)

    pub def withSslMode(mode: String, cfg: Config): Config =
        let Config.Config(r) = cfg;
        let cleanUrl = stripJdbcQueryParam("sslmode", r#jdbcUrl);
        Config.Config({ jdbcUrl = cleanUrl, sslMode = Some(mode) | r })

    pub def withApplicationName(name: String, cfg: Config): Config =
        let Config.Config(r) = cfg;
        let cleanUrl = stripJdbcQueryParam("ApplicationName", r#jdbcUrl);
        Config.Config({ jdbcUrl = cleanUrl, applicationName = name | r })

    pub def withConnectTimeoutSec(secs: Int32, cfg: Config): Config =
        let Config.Config(r) = cfg;
        let cleanUrl = stripJdbcQueryParam("connectTimeout", r#jdbcUrl);
        Config.Config({ jdbcUrl = cleanUrl, connectTimeoutSec = Int32.max(1, secs) | r })

    ///
    /// Opens a pooled PostgreSQL database using `org.postgresql.Driver` and
    /// `Weft.Db.ConnectionPool` (pre-warming `ConnectionPool.minIdle` connections).
    ///
    pub def open(cfg: Config): Result[String, Db] \ IO = {
        let Config.Config(c) = cfg;
        match ConnectionPool.open(c#poolConfig, () -> openRawConnection(cfg)) {
            case Err(msg) => Err(msg)
            case Ok(pool) => Ok(Db.Db(pool, c#jdbcUrl))
        }
    }

    ///
    /// Closes the PostgreSQL connection pool and all idle connections.
    ///
    pub def close(db: Db): Unit \ IO = {
        let Db.Db(pool, _) = db;
        ConnectionPool.close(pool)
    }

    ///
    /// Returns live pool utilization statistics (`active`, `idle`, `max`, `totalCreated`).
    ///
    pub def stats(db: Db): PoolStats \ IO = {
        let Db.Db(pool, _) = db;
        ConnectionPool.stats(pool)
    }

    ///
    /// Executes a lightweight `SELECT 1` liveness check against the PostgreSQL pool
    /// (ideal for `/readyz` health endpoints).
    ///
    pub def ping(db: Db): Result[String, Unit] \ IO = {
        let res = run {
            Weft.Db.ping()
        } with runWith(db)
          with DbError.runToResult;
        Result.mapErr(snd, res)
    }

    ///
    /// Opens a pooled PostgreSQL connection, executes `f` with the `Weft.Db` effect handled by
    /// PostgreSQL, and guarantees the pool is closed afterward (even on `DbError`).
    ///
    pub def withDb(cfg: Config, f: Unit -> a \ ef): Result[String, a] \ (ef - Weft.Db) + {DbError, IO} =
        match open(cfg) {
            case Err(msg) => Err(msg)
            case Ok(db) =>
                let res = try {
                    run {
                        Ok(runWith(db, f))
                    } with handler DbError {
                        def raise(kind, msg, _k) = {
                            close(db);
                            DbError.raise(kind, msg)
                        }
                    }
                } catch {
                    case ex: Throwable =>
                        close(db);
                        throw ex
                };
                close(db);
                res
        }

    ///
    /// Handles the driver-agnostic `Weft.Db` effect against a pooled `Postgres.Db`.
    ///
    /// - Queries and writes outside transactions run concurrently across pooled connections.
    /// - `Db.transaction` / `Db.transactionHttp` pin a single connection for the duration of
    ///   the transaction, support nested `SAVEPOINT`s, and automatically roll back and return
    ///   the connection on error or abnormal exit.
    /// - `Db.insertAndGetId` supports both `INSERT ... RETURNING id` and `RETURN_GENERATED_KEYS`.
    /// - PostgreSQL SQLSTATE `23***` constraint violations map cleanly to
    ///   `DbError.Kind.ConstraintViolation` (`409 Conflict` via `Middleware.dbErrorToHttp`).
    ///
    pub def runWith(db: Db, f: Unit -> a \ ef): a \ (ef - Weft.Db) + IO = {
        let Db.Db(pool, _) = db;
        Jdbc.runPooledDb(Dialect.Postgres, false, Jdbc.doInsertAndGetIdPostgres, pool, f)
    }

    ///
    /// Runs `f` with `Weft.Db` pinned to a single outer transaction on `db` that converts
    /// every `Db.transaction` / `Db.transactionHttp` into a nested `SAVEPOINT` and
    /// unconditionally rolls back all writes when `f` exits.
    ///
    pub def runInRollbackTx(db: Db, f: Unit -> a \ ef): a \ (ef - Weft.Db) + IO = {
        let Db.Db(pool, _) = db;
        Jdbc.runSingleConnRollbackTx(Dialect.Postgres, false, Jdbc.doInsertAndGetIdPostgres, pool, f)
    }

    ///
    /// Opens a pinned outer-transaction `RollbackSession` on `db` usable across multiple
    /// HTTP requests in a test (via `Postgres.runOnRollbackSession(session)`).
    /// Always close with `Postgres.closeRollbackSession` (or prefer `DbTest.withPostgresRollbackSession`).
    ///
    pub def openRollbackSession(db: Db): Result[(DbError.Kind, String), RollbackSession] \ IO = {
        let Db.Db(pool, _) = db;
        Jdbc.openRollbackSession(pool)
    }

    ///
    /// Rolls back the outer transaction on `session`, invokes `afterRollback` on the clean
    /// connection, and returns the connection to `db`'s pool.
    ///
    pub def closeRollbackSession(session: RollbackSession, afterRollback: Connection -> Unit \ IO): Unit \ IO =
        Jdbc.closeRollbackSession(session, afterRollback)

    ///
    /// Handles `Weft.Db` on an open `RollbackSession` (converting nested `Db.transaction` calls
    /// into `SAVEPOINT`s and guarding standalone statements against PostgreSQL `25P02` aborts).
    ///
    pub def runOnRollbackSession(session: RollbackSession, f: Unit -> a \ ef): a \ (ef - Weft.Db) + IO =
        Jdbc.runOnRollbackSession(Dialect.Postgres, false, Jdbc.doInsertAndGetIdPostgres, session, f)

    // --- Internal Driver Connection Factory & URL Parsing Helpers ---

    def parseUserInfo(raw: String): (String, String) =
        match String.indexOfLeft({substr = ":"}, raw) {
            case None =>
                (Url.decodePathSegment(raw), "")
            case Some(idx) =>
                let u = String.sliceLeft({end = idx}, raw);
                let p = String.sliceRight({start = idx + 1}, raw);
                (Url.decodePathSegment(u), Url.decodePathSegment(p))
        }

    def openRawConnection(cfg: Config): Result[String, Connection] \ IO = {
        let Config.Config(c) = cfg;
        try {
            let props = new Properties();
            if (not String.isEmpty(c#username)) {
                let _ = props.setProperty("user", c#username);
                ()
            } else ();
            if (not String.isEmpty(c#password)) {
                let _ = props.setProperty("password", c#password);
                ()
            } else ();
            if (not String.isEmpty(c#applicationName)) {
                let _ = props.setProperty("ApplicationName", c#applicationName);
                ()
            } else ();
            let _ = props.setProperty("connectTimeout", "${c#connectTimeoutSec}");
            if (not String.contains({substr = "stringtype="}, String.toLowerCase(c#jdbcUrl))) {
                let _ = props.setProperty("stringtype", "unspecified");
                ()
            } else ();
            match c#sslMode {
                case Some(mode) =>
                    let _ = props.setProperty("sslmode", mode);
                    ()
                case None => ()
            };
            let driver = new Driver();
            let conn = driver.connect(c#jdbcUrl, props);
            if (Objects.isNull(conn))
                Err("Invalid PostgreSQL JDBC URL: ${c#jdbcUrl}")
            else
                Ok(conn)
        } catch {
            case ex: SQLException =>
                let rawMsg = ex.getMessage();
                let msg = if (Objects.isNull(rawMsg)) "PostgreSQL connection failed" else rawMsg;
                Err("Failed to connect to PostgreSQL (${c#jdbcUrl}): ${msg}")
        }
    }

}
