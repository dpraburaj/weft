pub mod Weft.Db.Postgres {
    use Weft.Db.ConnectionPool
    use Weft.Db.ConnectionPool.PoolConfig
    use Weft.Db.ConnectionPool.PoolStats
    use Weft.Db.Jdbc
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
        if (String.startsWith({prefix = "jdbc:postgresql://"}, trimmed))
            Ok(fromJdbcUrl(trimmed, "", ""))
        else if (not String.startsWith({prefix = "postgres://"}, trimmed) and
                 not String.startsWith({prefix = "postgresql://"}, trimmed))
            Err("DATABASE_URL must start with postgres://, postgresql://, or jdbc:postgresql://")
        else
            try {
                unsafe IO {
                    let uri = URI.create(trimmed);
                    let hostObj = uri.getHost();
                    if (Objects.isNull(hostObj) or String.isEmpty(hostObj))
                        Err("Missing host in DATABASE_URL")
                    else {
                        let rawPort = uri.getPort();
                        let portNum = if (rawPort > 0) rawPort else 5432;
                        let rawPath = uri.getPath();
                        let dbName = if (Objects.isNull(rawPath)) "" else stripLeadingSlash(rawPath);
                        if (String.isEmpty(dbName))
                            Err("Missing database name in DATABASE_URL")
                        else {
                            let userInfoObj = uri.getRawUserInfo();
                            let (user, pass) = if (Objects.isNull(userInfoObj))
                                ("", "")
                            else
                                parseUserInfo(userInfoObj);
                            let rawQueryObj = uri.getRawQuery();
                            let queryStr = if (Objects.isNull(rawQueryObj)) "" else rawQueryObj;
                            let queryParams = Url.parseQuery(queryStr);
                            let sslOpt = Map.get("sslmode", queryParams);
                            let jdbc = if (String.isEmpty(queryStr))
                                "jdbc:postgresql://${hostObj}:${portNum}/${dbName}"
                            else
                                "jdbc:postgresql://${hostObj}:${portNum}/${dbName}?${queryStr}";
                            let cfg = Config.Config({
                                jdbcUrl           = jdbc,
                                username          = user,
                                password          = pass,
                                sslMode           = sslOpt,
                                applicationName   = "weft",
                                connectTimeoutSec = 10,
                                poolConfig        = ConnectionPool.defaultConfig()
                            });
                            Ok(cfg)
                        }
                    }
                }
            } catch {
                case ex: Exception =>
                    let rawMsg = ex.getMessage();
                    Err("Invalid DATABASE_URL: ${if (Objects.isNull(rawMsg)) "malformed URI" else rawMsg}")
            }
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
        Config.Config({ sslMode = Some(mode) | r })

    pub def withApplicationName(name: String, cfg: Config): Config =
        let Config.Config(r) = cfg;
        Config.Config({ applicationName = name | r })

    pub def withConnectTimeoutSec(secs: Int32, cfg: Config): Config =
        let Config.Config(r) = cfg;
        Config.Config({ connectTimeoutSec = Int32.max(1, secs) | r })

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

    // --- Internal Driver Connection Factory & URL Parsing Helpers ---

    def stripLeadingSlash(s: String): String =
        match String.stripPrefix({substr = "/"}, s) {
            case Some(rest) => rest
            case None       => s
        }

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
