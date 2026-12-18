pub mod Weft.Sql.TableCodec {
    use Assert.fail
    use Weft.Db
    use Weft.DbError
    use Weft.Row
    use Weft.Sql.Col
    use Weft.Sql.Dialect
    use Weft.Sql.Dialect.SqlType
    use Weft.Sql.Expr
    use Weft.Sql.Insert
    use Weft.Sql.Query
    use Weft.Sql.Schema
    use Weft.Sql.Schema.ColumnDef
    use Weft.Sql.Schema.TableDef
    use Weft.Sql.Table
    use Weft.Sql.TableCodec
    use Weft.Sql.TableCodec.TableBuilder
    use Weft.Sql.TableCodec.TableMeta
    use Weft.SqlValue

    ///
    /// Single-definition typed SQL table codec pairing:
    /// 1. Table name & ordered projection columns (`SELECT` list)
    /// 2. Declarative DDL column definitions (`CREATE TABLE` & live schema drift verification)
    /// 3. Row decoder (`Row -> row \ DbError`)
    /// 4. Typed row encoders (`row -> INSERT` / batch `INSERT`, automatically skipping
    ///    `AUTOINCREMENT` / `SERIAL` primary keys on `insertRow` while including them on `insertRowWithPk`)
    ///
    /// Plugs directly into `Weft.Sql.Table` via `TableCodec.toTable(tc)`.
    ///
    pub enum TableCodec[row] {
        case TableCodec({
            name       = String,
            columnDefs = List[ColumnDef],
            columns    = List[String],
            decode     = Row -> row \ DbError,
            encodeAll  = row -> List[(String, SqlValue)],
            encodeNew  = row -> List[(String, SqlValue)]
        })
    }

    ///
    /// Type-erased table schema metadata (`TableCodec.meta(tc)`) so heterogeneous tables
    /// can be verified against a live SQLite or PostgreSQL database in a single call.
    ///
    pub enum TableMeta {
        case TableMeta({
            name       = String,
            columnDefs = List[ColumnDef]
        })
    }

    ///
    /// Applicative curried builder for `TableCodec[whole]`, mirroring `Weft.Codec.obj`.
    ///
    pub enum TableBuilder[whole, cur] {
        case TableBuilder({
            name       = String,
            revColDefs = List[ColumnDef],
            revCols    = List[String],
            decode     = Row -> cur \ DbError,
            encodeRev  = whole -> List[(String, Bool, SqlValue)]
        })
    }

    // =========================================================================
    // Curried TableCodec Builder
    // =========================================================================

    ///
    /// Starts a curried `TableCodec` definition for `tableName` using constructor `ctor`.
    ///
    /// Example:
    /// ```flix
    /// def notesTable(): TableCodec[Note] =
    ///     TableCodec.make("notes", id -> title -> body -> { id = id, title = title, body = body })
    ///         |> TableCodec.id64("id", n -> n#id)
    ///         |> TableCodec.textField("title", n -> n#title)
    ///         |> TableCodec.textField("body", n -> n#body)
    ///         |> TableCodec.finish
    /// ```
    ///
    pub def make(tableName: String, ctor: cur): TableBuilder[whole, cur] =
        TableBuilder.TableBuilder({
            name       = tableName,
            revColDefs = Nil,
            revCols    = Nil,
            decode     = _ -> ctor,
            encodeRev  = _ -> Nil
        })

    ///
    /// Appends a column backed by an explicit typed `Col[f]` and `Schema.ColumnDef`.
    ///
    pub def field(
        col: Col[f],
        colDef: ColumnDef,
        getter: whole -> f,
        b: TableBuilder[whole, f -> next]
    ): TableBuilder[whole, next] = {
        let TableBuilder.TableBuilder(r) = b;
        let ColumnDef.ColumnDef(cd) = colDef;
        let colName = Col.name(col);
        let normalizedDef = ColumnDef.ColumnDef({ name = colName | cd });
        let nextDecode = row -> {
            let fn = (r#decode)(row);
            let fv = Col.read(col, row);
            fn(fv)
        };
        let nextEncodeRev = w ->
            (colName, cd#autoIncrement, Col.write(col, getter(w))) :: (r#encodeRev)(w);
        TableBuilder.TableBuilder({
            name       = r#name,
            revColDefs = normalizedDef :: r#revColDefs,
            revCols    = colName :: r#revCols,
            decode     = nextDecode,
            encodeRev  = nextEncodeRev
        })
    }

    ///
    /// Finalizes a `TableBuilder[row, row]` into an immutable `TableCodec[row]`.
    ///
    pub def finish(b: TableBuilder[row, row]): TableCodec[row] = {
        let TableBuilder.TableBuilder(r) = b;
        let orderedDefs = List.reverse(r#revColDefs);
        let orderedCols = List.reverse(r#revCols);
        let encodeAllFn = w ->
            List.reverse((r#encodeRev)(w))
                |> List.map(match (c, _, v) -> (c, v));
        let encodeNewFn = w ->
            List.reverse((r#encodeRev)(w))
                |> List.filterMap(match (c, isAuto, v) ->
                    if (isAuto) None else Some((c, v))
                );
        TableCodec.TableCodec({
            name       = r#name,
            columnDefs = orderedDefs,
            columns    = orderedCols,
            decode     = r#decode,
            encodeAll  = encodeAllFn,
            encodeNew  = encodeNewFn
        })
    }

    // --- Ergonomic Column Shorthands ---

    /// Auto-incrementing 64-bit integer primary key (`INTEGER PRIMARY KEY AUTOINCREMENT` / `BIGSERIAL PRIMARY KEY`).
    pub def id64(
        colName: String,
        getter: whole -> Int64,
        b: TableBuilder[whole, Int64 -> next]
    ): TableBuilder[whole, next] =
        field(Col.int64(colName), Schema.idCol(colName), getter, b)

    /// Auto-incrementing 32-bit integer primary key.
    pub def id32(
        colName: String,
        getter: whole -> Int32,
        b: TableBuilder[whole, Int32 -> next]
    ): TableBuilder[whole, next] =
        field(
            Col.int(colName),
            Schema.intCol(colName) |> Schema.primaryKey |> Schema.autoIncrement,
            getter,
            b
        )

    /// Explicit (non-autoincrement) `Int64` primary key.
    pub def pkInt64(
        colName: String,
        getter: whole -> Int64,
        b: TableBuilder[whole, Int64 -> next]
    ): TableBuilder[whole, next] =
        field(
            Col.int64(colName),
            Schema.bigIntCol(colName) |> Schema.primaryKey,
            getter,
            b
        )

    /// Explicit `TEXT` primary key (UUIDs, slugs, session tokens).
    pub def pkText(
        colName: String,
        getter: whole -> String,
        b: TableBuilder[whole, String -> next]
    ): TableBuilder[whole, next] =
        field(
            Col.text(colName),
            Schema.textCol(colName) |> Schema.primaryKey,
            getter,
            b
        )

    /// Required (`NOT NULL`) `Int32` column.
    pub def intField(
        colName: String,
        getter: whole -> Int32,
        b: TableBuilder[whole, Int32 -> next]
    ): TableBuilder[whole, next] =
        field(Col.int(colName), Schema.intCol(colName) |> Schema.notNull, getter, b)

    /// Required (`NOT NULL`) `Int64` column.
    pub def int64Field(
        colName: String,
        getter: whole -> Int64,
        b: TableBuilder[whole, Int64 -> next]
    ): TableBuilder[whole, next] =
        field(Col.int64(colName), Schema.bigIntCol(colName) |> Schema.notNull, getter, b)

    /// Required (`NOT NULL`) `Float64` column.
    pub def floatField(
        colName: String,
        getter: whole -> Float64,
        b: TableBuilder[whole, Float64 -> next]
    ): TableBuilder[whole, next] =
        field(Col.float(colName), Schema.floatCol(colName) |> Schema.notNull, getter, b)

    /// Required (`NOT NULL`) `TEXT` column.
    pub def textField(
        colName: String,
        getter: whole -> String,
        b: TableBuilder[whole, String -> next]
    ): TableBuilder[whole, next] =
        field(Col.text(colName), Schema.textCol(colName) |> Schema.notNull, getter, b)

    /// Required (`NOT NULL`) `BOOLEAN` column.
    pub def boolField(
        colName: String,
        getter: whole -> Bool,
        b: TableBuilder[whole, Bool -> next]
    ): TableBuilder[whole, next] =
        field(Col.bool(colName), Schema.boolCol(colName) |> Schema.notNull, getter, b)

    /// Required (`NOT NULL`) `BLOB` / `BYTEA` column.
    pub def blobField(
        colName: String,
        getter: whole -> Vector[Int8],
        b: TableBuilder[whole, Vector[Int8] -> next]
    ): TableBuilder[whole, next] =
        field(Col.blob(colName), Schema.blobCol(colName) |> Schema.notNull, getter, b)

    /// Nullable `Int32` column (`Option[Int32]`).
    pub def nullableIntField(
        colName: String,
        getter: whole -> Option[Int32],
        b: TableBuilder[whole, Option[Int32] -> next]
    ): TableBuilder[whole, next] =
        field(Col.nullableInt(colName), Schema.intCol(colName), getter, b)

    /// Nullable `Int64` column (`Option[Int64]`).
    pub def nullableInt64Field(
        colName: String,
        getter: whole -> Option[Int64],
        b: TableBuilder[whole, Option[Int64] -> next]
    ): TableBuilder[whole, next] =
        field(Col.nullableInt64(colName), Schema.bigIntCol(colName), getter, b)

    /// Nullable `Float64` column (`Option[Float64]`).
    pub def nullableFloatField(
        colName: String,
        getter: whole -> Option[Float64],
        b: TableBuilder[whole, Option[Float64] -> next]
    ): TableBuilder[whole, next] =
        field(Col.nullableFloat(colName), Schema.floatCol(colName), getter, b)

    /// Nullable `TEXT` column (`Option[String]`).
    pub def nullableTextField(
        colName: String,
        getter: whole -> Option[String],
        b: TableBuilder[whole, Option[String] -> next]
    ): TableBuilder[whole, next] =
        field(Col.nullableText(colName), Schema.textCol(colName), getter, b)

    /// Nullable `BOOLEAN` column (`Option[Bool]`).
    pub def nullableBoolField(
        colName: String,
        getter: whole -> Option[Bool],
        b: TableBuilder[whole, Option[Bool] -> next]
    ): TableBuilder[whole, next] =
        field(Col.nullableBool(colName), Schema.boolCol(colName), getter, b)

    // =========================================================================
    // Introspection, Table[row] Projection, DDL & Typed INSERT Builders
    // =========================================================================

    pub def name(tc: TableCodec[row]): String = {
        let TableCodec.TableCodec(r) = tc;
        r#name
    }

    pub def columns(tc: TableCodec[row]): List[String] = {
        let TableCodec.TableCodec(r) = tc;
        r#columns
    }

    pub def columnDefs(tc: TableCodec[row]): List[ColumnDef] = {
        let TableCodec.TableCodec(r) = tc;
        r#columnDefs
    }

    pub def decode(tc: TableCodec[row], row: Row): row \ DbError = {
        let TableCodec.TableCodec(r) = tc;
        (r#decode)(row)
    }

    ///
    /// Projects `tc` into a `Weft.Sql.Table[row]` for use with `Table.read`, `Table.all`,
    /// `Table.findBy`, `Table.paginate`, `Table.fetchAll`, `Table.updateBy`, and `Table.deleteBy`.
    ///
    pub def toTable(tc: TableCodec[row]): Table[row] = {
        let TableCodec.TableCodec(r) = tc;
        Table.make(r#name, r#columns, r#decode)
    }

    ///
    /// Extracts type-erased `TableMeta` so multiple heterogeneous `TableCodec`s can be
    /// verified together in `verifyAllSqlite` / `assertAllSqlite` / `verifyAllPostgres`.
    ///
    pub def meta(tc: TableCodec[row]): TableMeta = {
        let TableCodec.TableCodec(r) = tc;
        TableMeta.TableMeta({
            name       = r#name,
            columnDefs = r#columnDefs
        })
    }

    ///
    /// Derives a declarative `Schema.TableDef` (`CREATE TABLE IF NOT EXISTS ...`) from `tc`.
    ///
    pub def toTableDef(tc: TableCodec[row]): TableDef = {
        let TableCodec.TableCodec(r) = tc;
        List.foldLeft(
            (acc, c) -> Schema.column(c, acc),
            Schema.createTable(r#name) |> Schema.ifNotExists,
            r#columnDefs
        )
    }

    ///
    /// Renders `CREATE TABLE IF NOT EXISTS ...` SQL for `dialect`.
    ///
    pub def createTableSql(dialect: Dialect, tc: TableCodec[row]): String =
        Schema.renderCreateTable(dialect, toTableDef(tc))

    ///
    /// Returns a `SELECT <cols> FROM <table>` query builder.
    ///
    pub def read(tc: TableCodec[row]): Query =
        Table.read(toTable(tc))

    ///
    /// Encodes `value` into `(columnName, SqlValue)` pairs for all non-autoincrement columns.
    ///
    pub def encodeNewPairs(tc: TableCodec[row], value: row): List[(String, SqlValue)] = {
        let TableCodec.TableCodec(r) = tc;
        (r#encodeNew)(value)
    }

    ///
    /// Encodes `value` into `(columnName, SqlValue)` pairs for all columns (including primary keys).
    ///
    pub def encodeAllPairs(tc: TableCodec[row], value: row): List[(String, SqlValue)] = {
        let TableCodec.TableCodec(r) = tc;
        (r#encodeAll)(value)
    }

    ///
    /// Builds a parameterized `Insert` for `value`, automatically omitting `autoIncrement`
    /// primary key columns so the database generates the primary key.
    ///
    pub def insertRow(tc: TableCodec[row], value: row): Insert = {
        let TableCodec.TableCodec(r) = tc;
        List.foldLeft(
            (ins, pair) -> {
                let (colName, sqlVal) = pair;
                Insert.setExpr(colName, Expr.raw("?", sqlVal :: Nil), ins)
            },
            Insert.table(r#name),
            (r#encodeNew)(value)
        )
    }

    ///
    /// Builds a parameterized `Insert` for `value` including ALL columns (even `autoIncrement` PKs).
    ///
    pub def insertRowWithPk(tc: TableCodec[row], value: row): Insert = {
        let TableCodec.TableCodec(r) = tc;
        List.foldLeft(
            (ins, pair) -> {
                let (colName, sqlVal) = pair;
                Insert.setExpr(colName, Expr.raw("?", sqlVal :: Nil), ins)
            },
            Insert.table(r#name),
            (r#encodeAll)(value)
        )
    }

    ///
    /// Builds a multi-row batch `Insert` for `values` (omitting `autoIncrement` columns).
    ///
    pub def insertBatch(tc: TableCodec[row], values: List[row]): Insert = {
        let TableCodec.TableCodec(r) = tc;
        let nonAutoCols = r#columnDefs |> List.filterMap(cd -> {
            let ColumnDef.ColumnDef(c) = cd;
            if (c#autoIncrement) None else Some(c#name)
        });
        let base = Insert.batch(r#name, nonAutoCols);
        List.foldLeft(
            (ins, v) -> {
                let rowVals = (r#encodeNew)(v) |> List.map(snd);
                Insert.addRow(rowVals, ins)
            },
            base,
            values
        )
    }

    // =========================================================================
    // Live Database Schema Drift Verification (SQLite & PostgreSQL)
    // =========================================================================

    ///
    /// Verifies `tc` against the live SQLite database via `PRAGMA table_info(...)`.
    ///
    /// Checks:
    /// 1. The table exists in SQLite.
    /// 2. Every column declared on `tc` exists in the live table.
    /// 3. Each column's SQLite type affinity is compatible with `tc`'s `SqlType`.
    /// 4. Each column's nullability (`NOT NULL` / primary key vs nullable `Option[t]`) matches.
    ///
    /// Returns `Ok(())` when the live table matches `tc`, or `Err(drifts)` listing every mismatch.
    ///
    pub def verifySqlite(tc: TableCodec[row]): Result[List[String], Unit] \ {Db, DbError} =
        verifyMetaSqlite(meta(tc))

    ///
    /// Verifies a list of type-erased `TableMeta` definitions against the live SQLite database.
    ///
    pub def verifyAllSqlite(tables: List[TableMeta]): Result[List[String], Unit] \ {Db, DbError} = {
        let errors = tables |> List.flatMap(tm -> match verifyMetaSqlite(tm) {
            case Ok(())     => Nil
            case Err(errs)  => errs
        });
        if (List.isEmpty(errors)) Ok(()) else Err(errors)
    }

    ///
    /// Test assertion helper: verifies all `tables` against the live SQLite database and fails
    /// the test with a clear drift report if any table or column mismatches its `TableCodec`.
    ///
    pub def assertAllSqlite(tables: List[TableMeta]): Unit \ {Db, DbError, Assert} =
        match verifyAllSqlite(tables) {
            case Ok(())    => ()
            case Err(errs) =>
                let bulletList = errs |> List.map(e -> "  - ${e}") |> String.intercalate("\n");
                fail("SQLite schema drift detected (${List.length(errs)} mismatch(es)):\n${bulletList}")
        }

    ///
    /// Strict two-way SQLite schema verification:
    /// 1. Verifies every declared `TableMeta` in `tables` against live SQLite columns.
    /// 2. Verifies every non-internal SQLite table (ignoring `sqlite_*`, `_weft_*`, and `ignoreTables`)
    ///    has a corresponding `TableMeta` in `tables`, catching newly migrated tables missing a codec!
    ///
    pub def verifyAllSqliteStrict(tables: List[TableMeta], ignoreTables: List[String]): Result[List[String], Unit] \ {Db, DbError} = {
        let codecErrs = match verifyAllSqlite(tables) {
            case Ok(())    => Nil
            case Err(errs) => errs
        };
        let declaredNames = tables |> List.map(tm -> {
            let TableMeta.TableMeta(r) = tm;
            String.toLowerCase(r#name)
        });
        let ignoredLower = List.map(String.toLowerCase, ignoreTables);
        let liveTables = Db.queryRows(
            "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%' AND name NOT LIKE '_weft_%' ORDER BY name",
            Nil
        ) |> List.map(Row.requireString("name"));
        let uncoveredErrs = liveTables
            |> List.filter(t -> {
                let low = String.toLowerCase(t);
                not List.memberOf(low, declaredNames) and not List.memberOf(low, ignoredLower)
            })
            |> List.map(t -> "Table '${t}' exists in SQLite but has no declared TableCodec");
        let allErrs = List.append(codecErrs, uncoveredErrs);
        if (List.isEmpty(allErrs)) Ok(()) else Err(allErrs)
    }

    ///
    /// Strict two-way SQLite schema assertion (automatically ignores `sqlite_*` and `_weft_*` internal tables).
    ///
    pub def assertAllSqliteStrict(tables: List[TableMeta]): Unit \ {Db, DbError, Assert} =
        assertAllSqliteStrictIgnoring(tables, Nil)

    ///
    /// Strict two-way SQLite schema assertion with an additional list of ignored table names.
    ///
    pub def assertAllSqliteStrictIgnoring(tables: List[TableMeta], ignoreTables: List[String]): Unit \ {Db, DbError, Assert} =
        match verifyAllSqliteStrict(tables, ignoreTables) {
            case Ok(())    => ()
            case Err(errs) =>
                let bulletList = errs |> List.map(e -> "  - ${e}") |> String.intercalate("\n");
                fail("Strict SQLite schema drift detected (${List.length(errs)} mismatch(es)):\n${bulletList}")
        }

    ///
    /// Verifies `tc` against a live PostgreSQL database via `information_schema.columns`.
    ///
    pub def verifyPostgres(tc: TableCodec[row]): Result[List[String], Unit] \ {Db, DbError} =
        verifyMetaPostgres(meta(tc))

    ///
    /// Verifies a list of type-erased `TableMeta` definitions against a live PostgreSQL database.
    ///
    pub def verifyAllPostgres(tables: List[TableMeta]): Result[List[String], Unit] \ {Db, DbError} = {
        let errors = tables |> List.flatMap(tm -> match verifyMetaPostgres(tm) {
            case Ok(())     => Nil
            case Err(errs)  => errs
        });
        if (List.isEmpty(errors)) Ok(()) else Err(errors)
    }

    ///
    /// Test assertion helper for PostgreSQL live schema verification.
    ///
    pub def assertAllPostgres(tables: List[TableMeta]): Unit \ {Db, DbError, Assert} =
        match verifyAllPostgres(tables) {
            case Ok(())    => ()
            case Err(errs) =>
                let bulletList = errs |> List.map(e -> "  - ${e}") |> String.intercalate("\n");
                fail("PostgreSQL schema drift detected (${List.length(errs)} mismatch(es)):\n${bulletList}")
        }

    // --- Internal Schema Verification Logic ---

    def verifyMetaSqlite(tm: TableMeta): Result[List[String], Unit] \ {Db, DbError} = {
        let TableMeta.TableMeta(r) = tm;
        let quoted = Dialect.quoteIdent(r#name);
        let pragmaRows = Db.querySql("PRAGMA table_info(${quoted})");
        if (List.isEmpty(pragmaRows)) {
            Err("Table '${r#name}': missing in SQLite database" :: Nil)
        } else {
            let liveMap = List.foldLeft((acc, row) -> {
                let colName = Option.getWithDefault("", Row.getString("name", row));
                let rawType = Option.getWithDefault("", Row.getString("type", row));
                let notNullInt = Option.getWithDefault(0, Row.getInt("notnull", row));
                let pkInt = Option.getWithDefault(0, Row.getInt("pk", row));
                if (String.isEmpty(colName))
                    acc
                else
                    Map.insert(String.toLowerCase(colName), (rawType, notNullInt != 0, pkInt > 0), acc)
            }, Map.empty(), pragmaRows);
            let drifts = r#columnDefs |> List.flatMap(cd -> {
                let ColumnDef.ColumnDef(c) = cd;
                match Map.get(String.toLowerCase(c#name), liveMap) {
                    case None =>
                        "Table '${r#name}' column '${c#name}': missing in live SQLite table" :: Nil
                    case Some((liveType, liveNotNull, livePk)) =>
                        let typeErrs =
                            if (sqliteTypeCompatible(c#sqlType, liveType))
                                Nil
                            else
                                "Table '${r#name}' column '${c#name}': expected type compatible with ${Dialect.renderType(Dialect.Sqlite, c#sqlType)}, found '${liveType}'" :: Nil;
                        let expectedNonNull = c#isNotNull or c#isPrimaryKey;
                        let actualNonNull = liveNotNull or livePk;
                        let nullErrs =
                            if (expectedNonNull == actualNonNull)
                                Nil
                            else if (expectedNonNull)
                                "Table '${r#name}' column '${c#name}': expected NOT NULL in Flix codec, but live column is nullable" :: Nil
                            else
                                "Table '${r#name}' column '${c#name}': declared nullable (Option) in Flix codec, but live column is NOT NULL" :: Nil;
                        List.append(typeErrs, nullErrs)
                }
            });
            if (List.isEmpty(drifts)) Ok(()) else Err(drifts)
        }
    }

    def sqliteTypeCompatible(expected: SqlType, actualRaw: String): Bool = {
        let upper = String.toUpperCase(String.trim(actualRaw));
        match expected {
            case SqlType.Custom(_) => true
            case SqlType.Int =>
                String.contains({substr = "INT"}, upper)
            case SqlType.BigInt =>
                String.contains({substr = "INT"}, upper)
            case SqlType.Boolean =>
                String.contains({substr = "INT"}, upper) or String.contains({substr = "BOOL"}, upper)
            case SqlType.Float =>
                String.contains({substr = "REAL"}, upper) or
                String.contains({substr = "FLOA"}, upper) or
                String.contains({substr = "DOUB"}, upper) or
                String.contains({substr = "NUM"}, upper) or
                String.contains({substr = "DEC"}, upper)
            case SqlType.Numeric(_, _) =>
                String.contains({substr = "REAL"}, upper) or
                String.contains({substr = "NUM"}, upper) or
                String.contains({substr = "DEC"}, upper) or
                String.contains({substr = "INT"}, upper)
            case SqlType.Blob =>
                String.contains({substr = "BLOB"}, upper) or String.isEmpty(upper)
            case SqlType.Text =>
                sqliteTextLike(upper)
            case SqlType.Varchar(_) =>
                sqliteTextLike(upper)
            case SqlType.Timestamp =>
                sqliteTextLike(upper) or String.contains({substr = "DATE"}, upper) or String.contains({substr = "TIME"}, upper) or String.contains({substr = "INT"}, upper)
            case SqlType.TimestampTz =>
                sqliteTextLike(upper) or String.contains({substr = "DATE"}, upper) or String.contains({substr = "TIME"}, upper) or String.contains({substr = "INT"}, upper)
            case SqlType.Date =>
                sqliteTextLike(upper) or String.contains({substr = "DATE"}, upper)
            case SqlType.Uuid =>
                sqliteTextLike(upper) or String.contains({substr = "UUID"}, upper)
            case SqlType.Json =>
                sqliteTextLike(upper) or String.contains({substr = "JSON"}, upper)
            case SqlType.Jsonb =>
                sqliteTextLike(upper) or String.contains({substr = "JSON"}, upper)
        }
    }

    def sqliteTextLike(upper: String): Bool =
        String.contains({substr = "TEXT"}, upper) or
        String.contains({substr = "CHAR"}, upper) or
        String.contains({substr = "CLOB"}, upper)

    def verifyMetaPostgres(tm: TableMeta): Result[List[String], Unit] \ {Db, DbError} = {
        let TableMeta.TableMeta(r) = tm;
        let sql =
            "SELECT column_name, data_type, udt_name, is_nullable " +
            "FROM information_schema.columns " +
            "WHERE table_schema = current_schema() AND table_name = ?";
        let rows = Db.queryRows(sql, SqlValue.text(r#name) :: Nil);
        if (List.isEmpty(rows)) {
            Err("Table '${r#name}': missing in PostgreSQL schema" :: Nil)
        } else {
            let liveMap = List.foldLeft((acc, row) -> {
                let colName = Option.getWithDefault("", Row.getString("column_name", row));
                let dataType = Option.getWithDefault("", Row.getString("data_type", row));
                let udtName = Option.getWithDefault("", Row.getString("udt_name", row));
                let isNullableStr = Option.getWithDefault("YES", Row.getString("is_nullable", row));
                if (String.isEmpty(colName))
                    acc
                else
                    Map.insert(String.toLowerCase(colName), (dataType, udtName, String.toUpperCase(isNullableStr) == "NO"), acc)
            }, Map.empty(), rows);
            let drifts = r#columnDefs |> List.flatMap(cd -> {
                let ColumnDef.ColumnDef(c) = cd;
                match Map.get(String.toLowerCase(c#name), liveMap) {
                    case None =>
                        "Table '${r#name}' column '${c#name}': missing in live PostgreSQL table" :: Nil
                    case Some((dataType, udtName, liveNotNull)) =>
                        let combined = "${String.toUpperCase(dataType)} (${String.toUpperCase(udtName)})";
                        let typeErrs =
                            if (postgresTypeCompatible(c#sqlType, combined))
                                Nil
                            else
                                "Table '${r#name}' column '${c#name}': expected ${Dialect.renderType(Dialect.Postgres, c#sqlType)}, found '${dataType}'" :: Nil;
                        let expectedNonNull = c#isNotNull or c#isPrimaryKey;
                        let nullErrs =
                            if (expectedNonNull == liveNotNull)
                                Nil
                            else if (expectedNonNull)
                                "Table '${r#name}' column '${c#name}': expected NOT NULL in Flix codec, but live column is nullable" :: Nil
                            else
                                "Table '${r#name}' column '${c#name}': declared nullable (Option) in Flix codec, but live column is NOT NULL" :: Nil;
                        List.append(typeErrs, nullErrs)
                }
            });
            if (List.isEmpty(drifts)) Ok(()) else Err(drifts)
        }
    }

    def postgresTypeCompatible(expected: SqlType, upperCombined: String): Bool = match expected {
        case SqlType.Custom(_)     => true
        case SqlType.Int           => String.contains({substr = "INT4"}, upperCombined) or String.contains({substr = "INTEGER"}, upperCombined) or String.contains({substr = "INT2"}, upperCombined)
        case SqlType.BigInt        => String.contains({substr = "INT8"}, upperCombined) or String.contains({substr = "BIGINT"}, upperCombined)
        case SqlType.Float         => String.contains({substr = "FLOAT"}, upperCombined) or String.contains({substr = "DOUBLE"}, upperCombined) or String.contains({substr = "REAL"}, upperCombined) or String.contains({substr = "NUMERIC"}, upperCombined)
        case SqlType.Numeric(_, _) => String.contains({substr = "NUMERIC"}, upperCombined) or String.contains({substr = "DECIMAL"}, upperCombined)
        case SqlType.Text          => String.contains({substr = "TEXT"}, upperCombined) or String.contains({substr = "CHAR"}, upperCombined)
        case SqlType.Varchar(_)    => String.contains({substr = "CHAR"}, upperCombined) or String.contains({substr = "TEXT"}, upperCombined)
        case SqlType.Boolean       => String.contains({substr = "BOOL"}, upperCombined)
        case SqlType.Blob          => String.contains({substr = "BYTEA"}, upperCombined)
        case SqlType.Timestamp     => String.contains({substr = "TIMESTAMP"}, upperCombined)
        case SqlType.TimestampTz   => String.contains({substr = "TIMESTAMPTZ"}, upperCombined) or String.contains({substr = "WITH TIME ZONE"}, upperCombined)
        case SqlType.Date          => String.contains({substr = "DATE"}, upperCombined)
        case SqlType.Uuid          => String.contains({substr = "UUID"}, upperCombined) or String.contains({substr = "TEXT"}, upperCombined)
        case SqlType.Json          => String.contains({substr = "JSON"}, upperCombined)
        case SqlType.Jsonb         => String.contains({substr = "JSONB"}, upperCombined)
    }

}
