pub mod Weft.Sql.Col {
    use Weft.DbError
    use Weft.Row
    use Weft.Sql.Col
    use Weft.Sql.Expr
    use Weft.Sql.Insert
    use Weft.Sql.Query
    use Weft.Sql.SortDir
    use Weft.Sql.Update
    use Weft.SqlValue

    ///
    /// Typed SQL column descriptor pairing a column name with its Flix type `t`,
    /// row decoder (`Row -> t \ DbError`), and bind-parameter encoder (`t -> SqlValue`).
    ///
    /// Gives Drizzle/jOOQ-style compile-time type safety on `WHERE`, `INSERT`, `UPDATE`,
    /// `JOIN`, `ORDER BY`, and `Row` decoding — with zero macros or ORM magic.
    ///
    pub enum Col[t] {
        case Col({
            table = Option[String],
            name  = String,
            read  = Row -> t \ DbError,
            write = t -> SqlValue
        })
    }

    // --- Typed Column Constructors ---

    pub def custom(
        colName: String,
        readFn: Row -> t \ DbError,
        writeFn: t -> SqlValue
    ): Col[t] =
        Col.Col({
            table = None,
            name  = colName,
            read  = readFn,
            write = writeFn
        })

    pub def int(colName: String): Col[Int32] =
        custom(colName, Row.requireInt(colName), SqlValue.int)

    pub def int64(colName: String): Col[Int64] =
        custom(colName, Row.requireInt64(colName), SqlValue.int64)

    pub def float(colName: String): Col[Float64] =
        custom(colName, Row.requireFloat(colName), SqlValue.float)

    pub def text(colName: String): Col[String] =
        custom(colName, Row.requireString(colName), SqlValue.text)

    pub def bool(colName: String): Col[Bool] =
        custom(colName, Row.requireBool(colName), SqlValue.bool)

    pub def blob(colName: String): Col[Vector[Int8]] =
        custom(colName, Row.requireBlob(colName), SqlValue.blob)

    pub def nullableInt(colName: String): Col[Option[Int32]] =
        custom(colName, Row.optionalInt(colName), SqlValue.optionalInt)

    pub def nullableInt64(colName: String): Col[Option[Int64]] =
        custom(colName, Row.optionalInt64(colName), SqlValue.optionalInt64)

    pub def nullableFloat(colName: String): Col[Option[Float64]] =
        custom(colName, Row.optionalFloat(colName), SqlValue.optionalFloat)

    pub def nullableText(colName: String): Col[Option[String]] =
        custom(colName, Row.optionalString(colName), SqlValue.optionalText)

    pub def nullableBool(colName: String): Col[Option[Bool]] =
        custom(colName, Row.optionalBool(colName), SqlValue.optionalBool)

    pub def nullableBlob(colName: String): Col[Option[Vector[Int8]]] =
        custom(colName, Row.optionalBlob(colName), SqlValue.optionalBlob)

    ///
    /// Qualifies `col` with a table name or alias (e.g. `Col.of("o", id)` -> `"o.id"`).
    ///
    pub def of(tableOrAlias: String, col: Col[t]): Col[t] =
        let Col.Col(r) = col;
        Col.Col({ table = Some(tableOrAlias) | r })

    // --- Metadata & Row Codec ---

    ///
    /// Returns the unqualified column name (e.g. `"price_cents"`).
    ///
    pub def name(col: Col[t]): String =
        let Col.Col(r) = col;
        r#name

    ///
    /// Returns the qualified SQL reference if a table/alias is set (`"o.id"`),
    /// otherwise the bare column name (`"id"`).
    ///
    pub def sqlRef(col: Col[t]): String =
        let Col.Col(r) = col;
        match r#table {
            case Some(t) => "${t}.${r#name}"
            case None    => r#name
        }

    ///
    /// Decodes this column's typed value from `row`.
    ///
    pub def read(col: Col[t], row: Row): t \ DbError =
        let Col.Col(r) = col;
        (r#read)(row)

    ///
    /// Encodes a typed value into `SqlValue` using this column's encoder.
    ///
    pub def write(col: Col[t], v: t): SqlValue =
        let Col.Col(r) = col;
        (r#write)(v)

    // --- Compile-Time Type-Checked Predicates (`Expr`) ---

    pub def eq(col: Col[t], v: t): Expr =
        Expr.raw("${sqlRef(col)} = ?", write(col, v) :: Nil)

    pub def neq(col: Col[t], v: t): Expr =
        Expr.raw("${sqlRef(col)} <> ?", write(col, v) :: Nil)

    pub def lt(col: Col[t], v: t): Expr =
        Expr.raw("${sqlRef(col)} < ?", write(col, v) :: Nil)

    pub def lte(col: Col[t], v: t): Expr =
        Expr.raw("${sqlRef(col)} <= ?", write(col, v) :: Nil)

    pub def gt(col: Col[t], v: t): Expr =
        Expr.raw("${sqlRef(col)} > ?", write(col, v) :: Nil)

    pub def gte(col: Col[t], v: t): Expr =
        Expr.raw("${sqlRef(col)} >= ?", write(col, v) :: Nil)

    pub def between(col: Col[t], low: t, high: t): Expr =
        Expr.raw("${sqlRef(col)} BETWEEN ? AND ?", write(col, low) :: write(col, high) :: Nil)

    pub def isIn(col: Col[t], vals: List[t]): Expr =
        if (List.isEmpty(vals))
            Expr.raw("1 = 0", Nil)
        else {
            let placeholders = List.repeat(List.length(vals), "?") |> String.intercalate(", ");
            Expr.raw("${sqlRef(col)} IN (${placeholders})", List.map(write(col), vals))
        }

    pub def notIn(col: Col[t], vals: List[t]): Expr =
        if (List.isEmpty(vals))
            Expr.raw("1 = 1", Nil)
        else {
            let placeholders = List.repeat(List.length(vals), "?") |> String.intercalate(", ");
            Expr.raw("${sqlRef(col)} NOT IN (${placeholders})", List.map(write(col), vals))
        }

    pub def like(col: Col[String], pattern: String): Expr =
        Expr.like(sqlRef(col), pattern)

    pub def ilike(col: Col[String], pattern: String): Expr =
        Expr.ilike(sqlRef(col), pattern)

    pub def isNull(col: Col[t]): Expr =
        Expr.isNull(sqlRef(col))

    pub def isNotNull(col: Col[t]): Expr =
        Expr.isNotNull(sqlRef(col))

    ///
    /// Type-checked join equality expression (`leftCol = rightCol`) ensuring both sides
    /// share the exact same Flix type `t`!
    ///
    pub def joinEq(left: Col[t], right: Col[t]): String =
        "${sqlRef(left)} = ${sqlRef(right)}"

    // --- Typed Builder Adapters ---

    ///
    /// Type-checked `Insert.set` using `col`'s name and encoder.
    ///
    pub def setInsert(col: Col[t], v: t, ins: Insert): Insert =
        Insert.set(name(col), write(col, v), ins)

    ///
    /// Type-checked `Update.set` using `col`'s name and encoder.
    ///
    pub def setUpdate(col: Col[t], v: t, u: Update): Update =
        Update.set(name(col), write(col, v), u)

    ///
    /// Type-checked `Query.orderBy` using `col`'s SQL reference.
    ///
    pub def orderBy(col: Col[t], dir: SortDir, q: Query): Query =
        Query.orderBy(sqlRef(col), dir, q)

    pub def orderAsc(col: Col[t], q: Query): Query =
        Query.orderByAsc(sqlRef(col), q)

    pub def orderDesc(col: Col[t], q: Query): Query =
        Query.orderByDesc(sqlRef(col), q)

}
