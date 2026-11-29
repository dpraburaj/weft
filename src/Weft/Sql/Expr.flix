pub mod Weft.Sql.Expr {
    use Weft.Sql.Expr
    use Weft.SqlValue
    use Weft.ToSql

    ///
    /// Immutable, composable parameterized SQL boolean expression (`WHERE` / `HAVING` / `ON` predicate).
    /// Always pairs its SQL fragment with its exact ordered bind parameters so SQL and params never drift.
    ///
    pub enum Expr with Eq {
        case Expr(String, List[SqlValue])
    }

    ///
    /// Returns the rendered `(sqlFragment, orderedBindParams)` pair.
    ///
    pub def toSql(e: Expr): (String, List[SqlValue]) =
        let Expr.Expr(sql, params) = e;
        (sql, params)

    ///
    /// Raw SQL expression escape hatch with explicit bind parameters.
    ///
    pub def raw(sql: String, params: List[SqlValue]): Expr =
        Expr.Expr(sql, params)

    ///
    /// Raw SQL expression with a single `ToSql` bind parameter.
    ///
    pub def raw1(sql: String, v: a): Expr with ToSql[a] =
        Expr.Expr(sql, ToSql.toSql(v) :: Nil)

    // --- Comparison Predicates ---

    pub def eq(col: String, v: a): Expr with ToSql[a] =
        Expr.Expr("${col} = ?", ToSql.toSql(v) :: Nil)

    pub def neq(col: String, v: a): Expr with ToSql[a] =
        Expr.Expr("${col} <> ?", ToSql.toSql(v) :: Nil)

    pub def lt(col: String, v: a): Expr with ToSql[a] =
        Expr.Expr("${col} < ?", ToSql.toSql(v) :: Nil)

    pub def lte(col: String, v: a): Expr with ToSql[a] =
        Expr.Expr("${col} <= ?", ToSql.toSql(v) :: Nil)

    pub def gt(col: String, v: a): Expr with ToSql[a] =
        Expr.Expr("${col} > ?", ToSql.toSql(v) :: Nil)

    pub def gte(col: String, v: a): Expr with ToSql[a] =
        Expr.Expr("${col} >= ?", ToSql.toSql(v) :: Nil)

    pub def like(col: String, pattern: String): Expr =
        Expr.Expr("${col} LIKE ?", SqlValue.text(pattern) :: Nil)

    ///
    /// Portable case-insensitive `LIKE` (`LOWER(col) LIKE LOWER(?)`) working identically
    /// across SQLite and PostgreSQL.
    ///
    pub def ilike(col: String, pattern: String): Expr =
        Expr.Expr("LOWER(${col}) LIKE LOWER(?)", SqlValue.text(pattern) :: Nil)

    pub def between(col: String, low: a, high: a): Expr with ToSql[a] =
        Expr.Expr("${col} BETWEEN ? AND ?", ToSql.toSql(low) :: ToSql.toSql(high) :: Nil)

    ///
    /// Builds `col IN (?, ?, ...)` for non-empty `vals`, or `1 = 0` when `vals` is empty
    /// (preventing invalid SQL `IN ()`).
    ///
    pub def isIn(col: String, vals: List[a]): Expr with ToSql[a] =
        if (List.isEmpty(vals))
            Expr.Expr("1 = 0", Nil)
        else {
            let placeholders = List.repeat(List.length(vals), "?") |> String.intercalate(", ");
            Expr.Expr("${col} IN (${placeholders})", List.map(ToSql.toSql, vals))
        }

    ///
    /// Builds `col NOT IN (?, ?, ...)` for non-empty `vals`, or `1 = 1` when `vals` is empty.
    ///
    pub def notIn(col: String, vals: List[a]): Expr with ToSql[a] =
        if (List.isEmpty(vals))
            Expr.Expr("1 = 1", Nil)
        else {
            let placeholders = List.repeat(List.length(vals), "?") |> String.intercalate(", ");
            Expr.Expr("${col} NOT IN (${placeholders})", List.map(ToSql.toSql, vals))
        }

    pub def isNull(col: String): Expr =
        Expr.Expr("${col} IS NULL", Nil)

    pub def isNotNull(col: String): Expr =
        Expr.Expr("${col} IS NOT NULL", Nil)

    ///
    /// Column-to-column equality predicate (`leftCol = rightCol`).
    ///
    pub def colEq(leftCol: String, rightCol: String): Expr =
        Expr.Expr("${leftCol} = ${rightCol}", Nil)

    // --- Logical Combinators ---

    pub def and_(a: Expr, b: Expr): Expr = {
        let Expr.Expr(s1, p1) = a;
        let Expr.Expr(s2, p2) = b;
        Expr.Expr("(${s1}) AND (${s2})", List.append(p1, p2))
    }

    pub def or_(a: Expr, b: Expr): Expr = {
        let Expr.Expr(s1, p1) = a;
        let Expr.Expr(s2, p2) = b;
        Expr.Expr("(${s1}) OR (${s2})", List.append(p1, p2))
    }

    pub def not_(e: Expr): Expr = {
        let Expr.Expr(s, p) = e;
        Expr.Expr("NOT (${s})", p)
    }

    ///
    /// Conjunction (`AND`) of all expressions in `es` (`1 = 1` if empty).
    ///
    pub def allOf(es: List[Expr]): Expr = match es {
        case Nil       => Expr.Expr("1 = 1", Nil)
        case e :: Nil  => e
        case many      =>
            let sql = many |> List.map(e -> {
                let Expr.Expr(s, _) = e;
                "(${s})"
            }) |> String.intercalate(" AND ");
            let params = many |> List.flatMap(e -> {
                let Expr.Expr(_, ps) = e;
                ps
            });
            Expr.Expr(sql, params)
    }

    ///
    /// Disjunction (`OR`) of all expressions in `es` (`1 = 0` if empty).
    ///
    pub def anyOf(es: List[Expr]): Expr = match es {
        case Nil       => Expr.Expr("1 = 0", Nil)
        case e :: Nil  => e
        case many      =>
            let sql = many |> List.map(e -> {
                let Expr.Expr(s, _) = e;
                "(${s})"
            }) |> String.intercalate(" OR ");
            let params = many |> List.flatMap(e -> {
                let Expr.Expr(_, ps) = e;
                ps
            });
            Expr.Expr(sql, params)
    }

}
