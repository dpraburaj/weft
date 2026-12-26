pub mod Weft.Sql.TableCodec {
    use Weft.Db
    use Weft.DbError
    use Weft.Page
    use Weft.Row
    use Weft.Sql.Col
    use Weft.Sql.Dialect
    use Weft.Sql.Expr
    use Weft.Sql.Insert
    use Weft.Sql.Query
    use Weft.Sql.Schema
    use Weft.Sql.Schema.ColumnDef
    use Weft.Sql.Schema.ForeignKeyAction
    use Weft.Sql.Schema.IndexDef
    use Weft.Sql.Schema.TableDef
    use Weft.Sql.Table
    use Weft.Sql.TableCodec
    use Weft.Sql.TableCodec.TableBuilder
    use Weft.SqlValue
    use Weft.ToSql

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
            name            = String,
            columnDefs      = List[ColumnDef],
            columns         = List[String],
            decode          = Row -> row \ DbError,
            encodeAll       = row -> List[(String, SqlValue)],
            encodeNew       = row -> List[(String, SqlValue)],
            tableTransforms = List[TableDef -> TableDef],
            indexes         = List[IndexDef]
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
            name            = r#name,
            columnDefs      = orderedDefs,
            columns         = orderedCols,
            decode          = r#decode,
            encodeAll       = encodeAllFn,
            encodeNew       = encodeNewFn,
            tableTransforms = Nil,
            indexes         = Nil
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
    /// Appends a nullable BLOB column (`Option[Vector[Int8]]`).
    ///
    pub def nullableBlobField(
        colName: String,
        getter: whole -> Option[Vector[Int8]],
        b: TableBuilder[whole, Option[Vector[Int8]] -> next]
    ): TableBuilder[whole, next] =
        field(Col.nullableBlob(colName), Schema.blobCol(colName), getter, b)

    ///
    /// Projects `tc` into a `Weft.Sql.Table[row]`.
    ///
    pub def toTable(tc: TableCodec[row]): Table[row] = {
        let TableCodec.TableCodec(r) = tc;
        Table.make(r#name, r#columns, r#decode)
    }

    pub def indexes(tc: TableCodec[row]): List[IndexDef] = {
        let TableCodec.TableCodec(r) = tc;
        List.reverse(r#indexes)
    }

    ///
    /// Attaches a table-level composite `PRIMARY KEY (cols...)` constraint to `tc`.
    ///
    pub def withPrimaryKey(cols: List[String], tc: TableCodec[row]): TableCodec[row] = {
        let TableCodec.TableCodec(r) = tc;
        TableCodec.TableCodec({ tableTransforms = (td -> Schema.primaryKeyCols(cols, td)) :: r#tableTransforms | r })
    }

    ///
    /// Attaches a table-level composite `UNIQUE` constraint to `tc`.
    ///
    pub def withUnique(constraintName: Option[String], cols: List[String], tc: TableCodec[row]): TableCodec[row] = {
        let TableCodec.TableCodec(r) = tc;
        TableCodec.TableCodec({ tableTransforms = (td -> Schema.uniqueCols(constraintName, cols, td)) :: r#tableTransforms | r })
    }

    ///
    /// Attaches a table-level `CHECK (...)` constraint to `tc`.
    ///
    pub def withCheck(constraintName: Option[String], condExpr: Expr, tc: TableCodec[row]): TableCodec[row] = {
        let TableCodec.TableCodec(r) = tc;
        TableCodec.TableCodec({ tableTransforms = (td -> Schema.checkConstraint(constraintName, condExpr, td)) :: r#tableTransforms | r })
    }

    ///
    /// Attaches a table-level `FOREIGN KEY (...) REFERENCES ...` constraint to `tc`.
    ///
    pub def withForeignKey(
        constraintName: Option[String],
        cols: List[String],
        refTable: String,
        refCols: List[String],
        onDelete: Option[ForeignKeyAction],
        onUpdate: Option[ForeignKeyAction],
        tc: TableCodec[row]
    ): TableCodec[row] = {
        let TableCodec.TableCodec(r) = tc;
        TableCodec.TableCodec({
            tableTransforms = (td -> Schema.foreignKey(constraintName, cols, refTable, refCols, onDelete, onUpdate, td)) :: r#tableTransforms
            | r
        })
    }

    ///
    /// Attaches a non-unique `CREATE INDEX IF NOT EXISTS` definition owned by `tc`.
    ///
    pub def withIndex(idxName: String, cols: List[String], tc: TableCodec[row]): TableCodec[row] = {
        let TableCodec.TableCodec(r) = tc;
        let idx = Schema.createIndex(idxName, r#name, cols) |> Schema.indexIfNotExists;
        TableCodec.TableCodec({ indexes = idx :: r#indexes | r })
    }

    ///
    /// Attaches a `CREATE UNIQUE INDEX IF NOT EXISTS` definition owned by `tc`.
    ///
    pub def withUniqueIndex(idxName: String, cols: List[String], tc: TableCodec[row]): TableCodec[row] = {
        let TableCodec.TableCodec(r) = tc;
        let idx = Schema.createIndex(idxName, r#name, cols) |> Schema.uniqueIndex |> Schema.indexIfNotExists;
        TableCodec.TableCodec({ indexes = idx :: r#indexes | r })
    }

    ///
    /// Attaches a custom `Schema.IndexDef` (e.g. partial `WHERE` index) owned by `tc`.
    ///
    pub def withIndexDef(idx: IndexDef, tc: TableCodec[row]): TableCodec[row] = {
        let TableCodec.TableCodec(r) = tc;
        TableCodec.TableCodec({ indexes = idx :: r#indexes | r })
    }

    ///
    /// Derives a declarative `Schema.TableDef` (`CREATE TABLE IF NOT EXISTS ...`) from `tc`
    /// including all attached table-level constraints (`withPrimaryKey`, `withUnique`, `withCheck`,
    /// `withForeignKey`), for DDL generation, diffing, and live schema verification.
    ///
    pub def toTableDef(tc: TableCodec[row]): TableDef = {
        let TableCodec.TableCodec(r) = tc;
        let withCols = List.foldLeft(
            (acc, c) -> Schema.column(c, acc),
            Schema.createTable(r#name) |> Schema.ifNotExists,
            r#columnDefs
        );
        List.foldLeft((acc, fn) -> fn(acc), withCols, List.reverse(r#tableTransforms))
    }

    ///
    /// Returns `(TableDef, List[IndexDef])` pairing the table definition with every index declared
    /// on `tc`—ready to pass directly to `Schema.diffSpecs` or `DbTest.assertNoSpecDiff`.
    ///
    pub def toTableSpec(tc: TableCodec[row]): (TableDef, List[IndexDef]) =
        (toTableDef(tc), indexes(tc))

    ///
    /// Renders `CREATE TABLE IF NOT EXISTS ...` followed by all attached `CREATE INDEX` statements
    /// for `dialect`.
    ///
    pub def createSqls(dialect: Dialect, tc: TableCodec[row]): List[String] =
        Schema.renderCreateTable(dialect, toTableDef(tc)) ::
        (indexes(tc) |> List.map(Schema.renderCreateIndex(dialect)))

    ///
    /// Creates the table and all attached indexes on the active `Db` using `Db.dialect()`.
    ///
    pub def execCreate(tc: TableCodec[row]): Unit \ {Db, DbError} = {
        Schema.execCreateTable(toTableDef(tc));
        List.forEach(Schema.execCreateIndex, indexes(tc))
    }

    ///
    /// Verifies `tc` against the active live database (`Db.dialect()`).
    ///
    pub def verify(tc: TableCodec[row]): Result[List[String], Unit] \ {Db, DbError} =
        Schema.verify(toTableDef(tc))

    ///
    /// Direct query & CRUD helpers delegating to `Weft.Sql.Table` without requiring `TableCodec.toTable`.
    ///
    pub def all(tc: TableCodec[row]): List[row] \ {Db, DbError} =
        Table.all(toTable(tc))

    pub def findBy(tc: TableCodec[row], col: Col[v], value: v): Option[row] \ {Db, DbError} =
        Table.findBy(toTable(tc), col, value)

    pub def fetchAll(tc: TableCodec[row], q: Query): List[row] \ {Db, DbError} =
        Table.fetchAll(toTable(tc), q)

    pub def fetchOne(tc: TableCodec[row], q: Query): Option[row] \ {Db, DbError} =
        Table.fetchOne(toTable(tc), q)

    pub def paginate(tc: TableCodec[row], page: Int32, perPage: Int32, q: Query): Page[row] \ {Db, DbError} =
        Table.paginate(toTable(tc), page, perPage, q)

    pub def deleteBy(tc: TableCodec[row], col: Col[v], value: v): Int32 \ {Db, DbError} =
        Table.deleteBy(toTable(tc), col, value)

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

    def insertPairs(tableName: String, pairs: List[(String, SqlValue)]): Insert =
        List.foldLeft(
            (ins, pair) -> {
                let (colName, sqlVal) = pair;
                Insert.setExpr(colName, Expr.raw("?", sqlVal :: Nil), ins)
            },
            Insert.table(tableName),
            pairs
        )

    pub def insertRow(tc: TableCodec[row], value: row): Insert = {
        let TableCodec.TableCodec(r) = tc;
        insertPairs(r#name, (r#encodeNew)(value))
    }

    pub def insertRowWithPk(tc: TableCodec[row], value: row): Insert = {
        let TableCodec.TableCodec(r) = tc;
        insertPairs(r#name, (r#encodeAll)(value))
    }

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

}
