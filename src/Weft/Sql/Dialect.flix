pub mod Weft.Sql.Dialect {
    use Weft.Sql.Dialect
    use Weft.Sql.Dialect.SqlType
    use Weft.SqlValue

    ///
    /// Target SQL dialect used when compiling queries, DML, `CAST`, and DDL statements.
    ///
    /// - `Standard`: ANSI/JDBC-compatible SQL using positional `?` bind placeholders (default).
    /// - `Sqlite`: SQLite 3.35+ SQL (`?` placeholders, `INTEGER PRIMARY KEY AUTOINCREMENT`, `GROUP_CONCAT`, etc.).
    /// - `Postgres`: PostgreSQL SQL (`$1, $2, ...` numbered placeholders, native `ILIKE`, `BIGSERIAL`, `JSONB`, etc.).
    ///
    pub enum Dialect with Eq, ToString {
        case Standard
        case Sqlite
        case Postgres
    }

    ///
    /// Portable SQL column & `CAST` data types compiled idiomatically per `Dialect`.
    ///
    pub enum SqlType with Eq {
        case Int
        case BigInt
        case Float
        case Numeric(Int32, Int32)
        case Text
        case Varchar(Int32)
        case Boolean
        case Blob
        case Timestamp
        case TimestampTz
        case Date
        case Uuid
        case Json
        case Jsonb
        case Custom(String)
    }

    pub def standard(): Dialect = Dialect.Standard
    pub def sqlite(): Dialect   = Dialect.Sqlite
    pub def postgres(): Dialect = Dialect.Postgres

    ///
    /// Safely quotes a SQL identifier using ANSI double quotes, escaping embedded `"` as `""`.
    /// Qualified identifiers like `"u.email"` are quoted per segment (`"u"."email"`).
    ///
    pub def quoteIdent(ident: String): String =
        String.splitOn({substr = "."}, ident)
            |> List.map(seg -> {
                let escaped = String.replace({src = "\""}, {dst = "\"\""}, seg);
                "\"${escaped}\""
            })
            |> String.intercalate(".")

    ///
    /// Renders a portable `SqlType` into the appropriate type name for `dialect`.
    ///
    pub def renderType(dialect: Dialect, t: SqlType): String = match (dialect, t) {
        case (_, SqlType.Custom(raw))         => raw
        case (Dialect.Sqlite, SqlType.Int)    => "INTEGER"
        case (Dialect.Sqlite, SqlType.BigInt) => "INTEGER"
        case (Dialect.Sqlite, SqlType.Float)  => "REAL"
        case (Dialect.Sqlite, SqlType.Numeric(_, _)) => "REAL"
        case (Dialect.Sqlite, SqlType.Text)   => "TEXT"
        case (Dialect.Sqlite, SqlType.Varchar(_)) => "TEXT"
        case (Dialect.Sqlite, SqlType.Boolean) => "INTEGER"
        case (Dialect.Sqlite, SqlType.Blob)   => "BLOB"
        case (Dialect.Sqlite, SqlType.Timestamp) => "TEXT"
        case (Dialect.Sqlite, SqlType.TimestampTz) => "TEXT"
        case (Dialect.Sqlite, SqlType.Date)   => "TEXT"
        case (Dialect.Sqlite, SqlType.Uuid)   => "TEXT"
        case (Dialect.Sqlite, SqlType.Json)   => "TEXT"
        case (Dialect.Sqlite, SqlType.Jsonb)  => "TEXT"
        case (Dialect.Postgres, SqlType.Int)  => "INTEGER"
        case (Dialect.Postgres, SqlType.BigInt) => "BIGINT"
        case (Dialect.Postgres, SqlType.Float) => "DOUBLE PRECISION"
        case (Dialect.Postgres, SqlType.Numeric(p, s)) => "NUMERIC(${p}, ${s})"
        case (Dialect.Postgres, SqlType.Text) => "TEXT"
        case (Dialect.Postgres, SqlType.Varchar(n)) => "VARCHAR(${n})"
        case (Dialect.Postgres, SqlType.Boolean) => "BOOLEAN"
        case (Dialect.Postgres, SqlType.Blob) => "BYTEA"
        case (Dialect.Postgres, SqlType.Timestamp) => "TIMESTAMP"
        case (Dialect.Postgres, SqlType.TimestampTz) => "TIMESTAMPTZ"
        case (Dialect.Postgres, SqlType.Date) => "DATE"
        case (Dialect.Postgres, SqlType.Uuid) => "UUID"
        case (Dialect.Postgres, SqlType.Json) => "JSON"
        case (Dialect.Postgres, SqlType.Jsonb) => "JSONB"
        case (Dialect.Standard, SqlType.Int)  => "INTEGER"
        case (Dialect.Standard, SqlType.BigInt) => "BIGINT"
        case (Dialect.Standard, SqlType.Float) => "DOUBLE PRECISION"
        case (Dialect.Standard, SqlType.Numeric(p, s)) => "NUMERIC(${p}, ${s})"
        case (Dialect.Standard, SqlType.Text) => "TEXT"
        case (Dialect.Standard, SqlType.Varchar(n)) => "VARCHAR(${n})"
        case (Dialect.Standard, SqlType.Boolean) => "BOOLEAN"
        case (Dialect.Standard, SqlType.Blob) => "BLOB"
        case (Dialect.Standard, SqlType.Timestamp) => "TIMESTAMP"
        case (Dialect.Standard, SqlType.TimestampTz) => "TIMESTAMP WITH TIME ZONE"
        case (Dialect.Standard, SqlType.Date) => "DATE"
        case (Dialect.Standard, SqlType.Uuid) => "UUID"
        case (Dialect.Standard, SqlType.Json) => "JSON"
        case (Dialect.Standard, SqlType.Jsonb) => "JSONB"
    }

    ///
    /// Rewrites positional `?` bind placeholders into `$1, $2, ...` when `dialect == Dialect.Postgres`,
    /// preserving `?` characters inside single-quoted string literals (`'what?'`) and double-quoted
    /// identifiers (`"col?"`). For `Standard` and `Sqlite`, returns `sql` unchanged.
    ///
    pub def formatPlaceholders(dialect: Dialect, sql: String): String = match dialect {
        case Dialect.Standard => sql
        case Dialect.Sqlite   => sql
        case Dialect.Postgres => rewriteNumberedPlaceholders(sql)
    }

    ///
    /// Renders a SQL statement with bound `params` formatted as readable SQL literals
    /// (inspired by SQLAlchemy's `compile(compile_kwargs={"literal_binds": True})`).
    ///
    /// Intended strictly for logging, debugging, and snapshot tests — NEVER execute the
    /// resulting string directly against a database!
    ///
    pub def toDebugSql(sql: String, params: List[SqlValue]): String = region rc {
        let remParams = Ref.fresh(rc, params);
        replacePlaceholders(sql, () -> match Ref.get(remParams) {
            case v :: rest =>
                Ref.put(rest, remParams);
                formatLiteral(v)
            case Nil => "?"
        })
    }

    ///
    /// Formats a `SqlValue` as a SQL literal string (used by `toDebugSql` and `Schema` defaults).
    ///
    pub def formatLiteral(v: SqlValue): String = match v {
        case SqlValue.SqlNull     => "NULL"
        case SqlValue.SqlInt(i)   => "${i}"
        case SqlValue.SqlInt64(i) => "${i}"
        case SqlValue.SqlFloat(f) => "${f}"
        case SqlValue.SqlBool(b)  => if (b) "TRUE" else "FALSE"
        case SqlValue.SqlText(s)  =>
            let escaped = String.replace({src = "'"}, {dst = "''"}, s);
            "'${escaped}'"
        case SqlValue.SqlBlob(bs) =>
            "X'${Weft.Crypto.hexEncode(bs)}'"
    }

    def rewriteNumberedPlaceholders(sql: String): String = region rc {
        let idx = Ref.fresh(rc, 1);
        replacePlaceholders(sql, () -> {
            let n = Ref.get(idx);
            Ref.put(n + 1, idx);
            "\$${n}"
        })
    }

    ///
    /// Single comment- and quote-aware scanner replacing unquoted `?` placeholders
    /// (skips `'...'`, `"..."`, `-- ...`, and `/* ... */`).
    ///
    def replacePlaceholders(sql: String, onPlaceholder: Unit -> String \ ef): String \ ef = region rc {
        let sb = StringBuilder.empty(rc);
        let len = String.length(sql);
        def loop(i: Int32, mode: Int32): Unit \ ef + Write[rc] =
            if (i >= len) ()
            else {
                let ch = String.charAt(i, sql);
                let nextCh = if (i + 1 < len) Some(String.charAt(i + 1, sql)) else None;
                match mode {
                    case 1 => // inside '...'
                        StringBuilder.append(ch, sb);
                        if (ch == '\'' and nextCh == Some('\'')) { StringBuilder.append('\'', sb); loop(i + 2, 1) }
                        else if (ch == '\'') loop(i + 1, 0)
                        else loop(i + 1, 1)
                    case 2 => // inside "..."
                        StringBuilder.append(ch, sb);
                        if (ch == '"' and nextCh == Some('"')) { StringBuilder.append('"', sb); loop(i + 2, 2) }
                        else if (ch == '"') loop(i + 1, 0)
                        else loop(i + 1, 2)
                    case 3 => // inside -- line comment
                        StringBuilder.append(ch, sb);
                        if (ch == '\n') loop(i + 1, 0) else loop(i + 1, 3)
                    case 4 => // inside /* block comment */
                        StringBuilder.append(ch, sb);
                        if (ch == '*' and nextCh == Some('/')) { StringBuilder.append('/', sb); loop(i + 2, 0) }
                        else loop(i + 1, 4)
                    case _ =>
                        if (ch == '\'') { StringBuilder.append(ch, sb); loop(i + 1, 1) }
                        else if (ch == '"') { StringBuilder.append(ch, sb); loop(i + 1, 2) }
                        else if (ch == '-' and nextCh == Some('-')) { StringBuilder.appendString("--", sb); loop(i + 2, 3) }
                        else if (ch == '/' and nextCh == Some('*')) { StringBuilder.appendString("/*", sb); loop(i + 2, 4) }
                        else if (ch == '?') { StringBuilder.appendString(onPlaceholder(), sb); loop(i + 1, 0) }
                        else { StringBuilder.append(ch, sb); loop(i + 1, 0) }
                }
            };
        loop(0, 0);
        StringBuilder.toString(sb)
    }

}
