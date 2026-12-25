pub mod Weft.Sql.Query {
    use Weft.Db
    use Weft.DbError
    use Weft.DbError.Kind
    use Weft.Page
    use Weft.Page.KeysetPage
    use Weft.Row
    use Weft.Row.FromRow
    use Weft.Sql.Cte
    use Weft.Sql.Dialect
    use Weft.Sql.Expr
    use Weft.Sql.Expr.NullsOrder
    use Weft.Sql.Expr.SortDir
    use Weft.Sql.Query
    use Weft.Sql.Window
    use Weft.Sql.Window.WindowSpec
    use Weft.SqlValue
    use Weft.ToSql

    ///
    /// Immutable, SQLAlchemy-Core-grade `SELECT` query builder.
    ///
    /// Supports CTEs (`WITH` / `WITH RECURSIVE`), expression projections, `DISTINCT ON`,
    /// derived tables & subquery/LATERAL joins, parameterized `JOIN ... ON <Expr>`,
    /// composable `WHERE`/`HAVING` predicates, `GROUP BY` expressions/`ROLLUP`/`CUBE`,
    /// named `WINDOW` clauses, set operations (`UNION`/`INTERSECT`/`EXCEPT`),
    /// `ORDER BY` expressions with `NULLS FIRST`/`LAST`, row locking, offset & keyset
    /// pagination, scalar fetch helpers, dialect compilation, and debug literal rendering.
    ///
    pub enum Query {
        case Query(QueryRec)
    }

    type alias QueryRec = {
        ctes       = List[Cte],
        fromSource = FromSource,
        columns    = List[Expr],
        isDistinct = Bool,
        distinctOn = List[String],
        joins      = List[JoinClause],
        wheres     = List[Expr],
        groupBys   = List[Expr],
        havings    = List[Expr],
        windows    = List[(String, WindowSpec)],
        compounds  = List[(SetOp, String, List[SqlValue])],
        orderBys   = List[(Expr, SortDir, Option[NullsOrder])],
        limitOpt   = Option[Int32],
        offsetOpt  = Option[Int32],
        lockClause = Option[String]
    }

    enum FromSource {
        case Table(String, Option[String])
        case Subquery(String, List[SqlValue], String)
        case NoFrom
    }

    enum JoinClause {
        case OnJoin(String, String, Expr)
        case SubqueryJoin(String, Bool, String, List[SqlValue], String, Option[Expr])
        case UsingJoin(String, String, List[String])
        case BareJoin(String, String)
    }

    enum SetOp {
        case Union
        case UnionAll
        case Intersect
        case IntersectAll
        case Except
        case ExceptAll
    }

    def renderSetOp(op: SetOp): String = match op {
        case SetOp.Union        => "UNION"
        case SetOp.UnionAll     => "UNION ALL"
        case SetOp.Intersect    => "INTERSECT"
        case SetOp.IntersectAll => "INTERSECT ALL"
        case SetOp.Except       => "EXCEPT"
        case SetOp.ExceptAll    => "EXCEPT ALL"
    }

    def emptyWithSource(src: FromSource): Query =
        Query.Query({
            ctes       = Nil,
            fromSource = src,
            columns    = Nil,
            isDistinct = false,
            distinctOn = Nil,
            joins      = Nil,
            wheres     = Nil,
            groupBys   = Nil,
            havings    = Nil,
            windows    = Nil,
            compounds  = Nil,
            orderBys   = Nil,
            limitOpt   = None,
            offsetOpt  = None,
            lockClause = None
        })

    // --- Constructors ---

    ///
    /// Starts a `SELECT` query targeting `tableName` (defaults to `SELECT *`).
    ///
    pub def table(tableName: String): Query =
        emptyWithSource(FromSource.Table(tableName, None))

    ///
    /// Starts a `SELECT` query targeting `tableName` with SQL alias `asName` (e.g. `FROM orders o`).
    ///
    pub def tableAs(tableName: String, asName: String): Query =
        emptyWithSource(FromSource.Table(tableName, Some(asName)))

    ///
    /// Starts a `SELECT` query reading from a derived-table subquery:
    /// `SELECT ... FROM (<subquery>) AS <alias>`.
    ///
    pub def fromSubquery(subq: Query, asName: String): Query = {
        let (sql, params) = toSql(subq);
        emptyWithSource(FromSource.Subquery(sql, params, asName))
    }

    ///
    /// Starts a tableless `SELECT <expr1>, <expr2>, ...` query (e.g. `SELECT 1`, `SELECT CURRENT_TIMESTAMP`,
    /// or anchor rows inside a `WITH RECURSIVE` CTE).
    ///
    pub def selectExprs(exprs: List[Expr]): Query =
        emptyWithSource(FromSource.NoFrom) |> selectCols(exprs)

    // --- CTEs (`WITH` / `WITH RECURSIVE`) ---

    ///
    /// Attaches a `Cte` definition to the query's `WITH` clause (preserving insertion order).
    ///
    pub def withCteDef(cte: Cte, q: Query): Query = {
        let Query.Query(r) = q;
        Query.Query({ ctes = cte :: r#ctes | r })
    }

    ///
    /// Attaches a non-recursive CTE (`WITH <name> AS (<subq>)`).
    ///
    pub def withCte(name: String, subq: Query, q: Query): Query =
        withCteDef(Cte.make(name, subq), q)

    ///
    /// Attaches a non-recursive CTE with explicit output columns (`WITH <name> (<cols>) AS (<subq>)`).
    ///
    pub def withCteCols(name: String, cols: List[String], subq: Query, q: Query): Query =
        withCteDef(Cte.withColumns(name, cols, subq), q)

    ///
    /// Attaches a `WITH RECURSIVE` CTE (`baseQuery UNION ALL recursiveQuery`).
    ///
    pub def withRecursiveCte(
        name: String,
        cols: List[String],
        baseQuery: Query,
        recursiveQuery: Query,
        q: Query
    ): Query =
        withCteDef(Cte.recursive(name, cols, baseQuery, recursiveQuery), q)

    // --- Projection & Distinct ---

    ///
    /// Replaces the `SELECT` projection list with string column expressions (e.g. `"id" :: "name" :: Nil`).
    ///
    pub def columns(cols: List[String], q: Query): Query =
        selectCols(List.map(Expr.col, cols), q)

    ///
    /// Appends a single string column or SQL projection expression (e.g. `"u.email AS customer_email"`).
    ///
    pub def addColumn(col: String, q: Query): Query =
        addSelect(Expr.col(col), q)

    ///
    /// Replaces the `SELECT` projection list with composable `Expr`s (aggregates, `CASE`,
    /// window functions, scalar subqueries, labeled columns, etc.).
    ///
    pub def selectCols(exprs: List[Expr], q: Query): Query = {
        let Query.Query(r) = q;
        Query.Query({ columns = List.reverse(exprs) | r })
    }

    ///
    /// Appends a single composable `Expr` to the `SELECT` projection list.
    ///
    pub def addSelect(expr: Expr, q: Query): Query = {
        let Query.Query(r) = q;
        Query.Query({ columns = expr :: r#columns | r })
    }

    ///
    /// Enables `SELECT DISTINCT`.
    ///
    pub def distinct(q: Query): Query = {
        let Query.Query(r) = q;
        Query.Query({ isDistinct = true | r })
    }

    ///
    /// Enables PostgreSQL `SELECT DISTINCT ON (<cols>)`.
    ///
    pub def distinctOn(cols: List[String], q: Query): Query = {
        let Query.Query(r) = q;
        Query.Query({ distinctOn = cols, isDistinct = false | r })
    }

    // --- Joins (Raw ON, Parameterized Expr ON, USING, CROSS, NATURAL, Subquery & LATERAL) ---

    pub def innerJoin(tableName: String, onExpr: String, q: Query): Query =
        innerJoinOn(tableName, Expr.raw(onExpr, Nil), q)

    pub def leftJoin(tableName: String, onExpr: String, q: Query): Query =
        leftJoinOn(tableName, Expr.raw(onExpr, Nil), q)

    pub def rightJoin(tableName: String, onExpr: String, q: Query): Query =
        rightJoinOn(tableName, Expr.raw(onExpr, Nil), q)

    pub def fullJoin(tableName: String, onExpr: String, q: Query): Query =
        fullJoinOn(tableName, Expr.raw(onExpr, Nil), q)

    ///
    /// Appends `INNER JOIN <tableName> ON <expr>` with full parameter binding inside `ON`.
    ///
    pub def innerJoinOn(tableName: String, onExpr: Expr, q: Query): Query =
        addJoin(JoinClause.OnJoin("INNER JOIN", tableName, onExpr), q)

    ///
    /// Appends `LEFT JOIN <tableName> ON <expr>` with full parameter binding inside `ON`.
    ///
    pub def leftJoinOn(tableName: String, onExpr: Expr, q: Query): Query =
        addJoin(JoinClause.OnJoin("LEFT JOIN", tableName, onExpr), q)

    ///
    /// Appends `RIGHT JOIN <tableName> ON <expr>` with full parameter binding inside `ON`.
    ///
    pub def rightJoinOn(tableName: String, onExpr: Expr, q: Query): Query =
        addJoin(JoinClause.OnJoin("RIGHT JOIN", tableName, onExpr), q)

    ///
    /// Appends `FULL OUTER JOIN <tableName> ON <expr>` with full parameter binding inside `ON`.
    ///
    pub def fullJoinOn(tableName: String, onExpr: Expr, q: Query): Query =
        addJoin(JoinClause.OnJoin("FULL OUTER JOIN", tableName, onExpr), q)

    pub def crossJoin(tableName: String, q: Query): Query =
        addJoin(JoinClause.BareJoin("CROSS JOIN", tableName), q)

    pub def naturalJoin(tableName: String, q: Query): Query =
        addJoin(JoinClause.BareJoin("NATURAL JOIN", tableName), q)

    pub def innerJoinUsing(tableName: String, cols: List[String], q: Query): Query =
        addJoin(JoinClause.UsingJoin("INNER JOIN", tableName, cols), q)

    pub def leftJoinUsing(tableName: String, cols: List[String], q: Query): Query =
        addJoin(JoinClause.UsingJoin("LEFT JOIN", tableName, cols), q)

    ///
    /// Joins a derived-table subquery: `INNER JOIN (<subq>) AS <alias> ON <onExpr>`.
    ///
    pub def innerJoinSubquery(subq: Query, asName: String, onExpr: Expr, q: Query): Query = {
        let (sql, params) = toSql(subq);
        addJoin(JoinClause.SubqueryJoin("INNER JOIN", false, sql, params, asName, Some(onExpr)), q)
    }

    ///
    /// Joins a derived-table subquery: `LEFT JOIN (<subq>) AS <asName> ON <onExpr>`.
    ///
    pub def leftJoinSubquery(subq: Query, asName: String, onExpr: Expr, q: Query): Query = {
        let (sql, params) = toSql(subq);
        addJoin(JoinClause.SubqueryJoin("LEFT JOIN", false, sql, params, asName, Some(onExpr)), q)
    }

    ///
    /// Joins a derived-table subquery: `RIGHT JOIN (<subq>) AS <asName> ON <onExpr>`.
    ///
    pub def rightJoinSubquery(subq: Query, asName: String, onExpr: Expr, q: Query): Query = {
        let (sql, params) = toSql(subq);
        addJoin(JoinClause.SubqueryJoin("RIGHT JOIN", false, sql, params, asName, Some(onExpr)), q)
    }

    ///
    /// Cross-joins a derived-table subquery: `CROSS JOIN (<subq>) AS <asName>`.
    ///
    pub def crossJoinSubquery(subq: Query, asName: String, q: Query): Query = {
        let (sql, params) = toSql(subq);
        addJoin(JoinClause.SubqueryJoin("CROSS JOIN", false, sql, params, asName, None), q)
    }

    ///
    /// PostgreSQL `INNER JOIN LATERAL (<subq>) AS <asName> ON <onExpr>`.
    ///
    pub def lateralInnerJoinSubquery(subq: Query, asName: String, onExpr: Expr, q: Query): Query = {
        let (sql, params) = toSql(subq);
        addJoin(JoinClause.SubqueryJoin("INNER JOIN", true, sql, params, asName, Some(onExpr)), q)
    }

    ///
    /// PostgreSQL `LEFT JOIN LATERAL (<subq>) AS <asName> ON <onExpr>`.
    ///
    pub def lateralLeftJoinSubquery(subq: Query, asName: String, onExpr: Expr, q: Query): Query = {
        let (sql, params) = toSql(subq);
        addJoin(JoinClause.SubqueryJoin("LEFT JOIN", true, sql, params, asName, Some(onExpr)), q)
    }

    def addJoin(jc: JoinClause, q: Query): Query = {
        let Query.Query(r) = q;
        Query.Query({ joins = jc :: r#joins | r })
    }

    // --- WHERE Predicates ---

    ///
    /// Appends a `WHERE` predicate expression (combined with `AND`).
    ///
    pub def filter(expr: Expr, q: Query): Query = {
        let Query.Query(r) = q;
        Query.Query({ wheres = expr :: r#wheres | r })
    }

    pub def whereEq(col: String, v: a, q: Query): Query with ToSql[a] =
        filter(Expr.eq(col, v), q)

    pub def whereNeq(col: String, v: a, q: Query): Query with ToSql[a] =
        filter(Expr.neq(col, v), q)

    pub def whereLt(col: String, v: a, q: Query): Query with ToSql[a] =
        filter(Expr.lt(col, v), q)

    pub def whereLte(col: String, v: a, q: Query): Query with ToSql[a] =
        filter(Expr.lte(col, v), q)

    pub def whereGt(col: String, v: a, q: Query): Query with ToSql[a] =
        filter(Expr.gt(col, v), q)

    pub def whereGte(col: String, v: a, q: Query): Query with ToSql[a] =
        filter(Expr.gte(col, v), q)

    pub def whereLike(col: String, pattern: String, q: Query): Query =
        filter(Expr.like(col, pattern), q)

    pub def whereNotLike(col: String, pattern: String, q: Query): Query =
        filter(Expr.notLike(col, pattern), q)

    pub def whereIlike(col: String, pattern: String, q: Query): Query =
        filter(Expr.ilike(col, pattern), q)

    pub def whereNotIlike(col: String, pattern: String, q: Query): Query =
        filter(Expr.notIlike(col, pattern), q)

    pub def whereStartsWith(col: String, prefix: String, q: Query): Query =
        filter(Expr.startsWith(col, prefix), q)

    pub def whereEndsWith(col: String, suffix: String, q: Query): Query =
        filter(Expr.endsWith(col, suffix), q)

    pub def whereContains(col: String, substr: String, q: Query): Query =
        filter(Expr.contains(col, substr), q)

    pub def whereIcontains(col: String, substr: String, q: Query): Query =
        filter(Expr.icontains(col, substr), q)

    pub def whereBetween(col: String, low: a, high: a, q: Query): Query with ToSql[a] =
        filter(Expr.between(col, low, high), q)

    pub def whereNotBetween(col: String, low: a, high: a, q: Query): Query with ToSql[a] =
        filter(Expr.notBetween(col, low, high), q)

    pub def whereIn(col: String, vals: List[a], q: Query): Query with ToSql[a] =
        filter(Expr.isIn(col, vals), q)

    pub def whereNotIn(col: String, vals: List[a], q: Query): Query with ToSql[a] =
        filter(Expr.notIn(col, vals), q)

    pub def whereInSubquery(col: String, subq: Query, q: Query): Query =
        filter(Expr.inSubquery(col, subq), q)

    pub def whereNotInSubquery(col: String, subq: Query, q: Query): Query =
        filter(Expr.notInSubquery(col, subq), q)

    pub def whereExists(subq: Query, q: Query): Query =
        filter(Expr.exists(subq), q)

    pub def whereNotExists(subq: Query, q: Query): Query =
        filter(Expr.notExists(subq), q)

    pub def whereNull(col: String, q: Query): Query =
        filter(Expr.isNull(col), q)

    pub def whereNotNull(col: String, q: Query): Query =
        filter(Expr.isNotNull(col), q)

    pub def whereRaw(sql: String, params: List[SqlValue], q: Query): Query =
        filter(Expr.raw(sql, params), q)

    // --- Conditional Pipe Combinators ---

    pub def when(cond: Bool, f: Query -> Query \ ef, q: Query): Query \ ef =
        if (cond) f(q) else q

    pub def whenSome(opt: Option[a], f: (a, Query) -> Query \ ef, q: Query): Query \ ef =
        match opt {
            case Some(v) => f(v, q)
            case None    => q
        }

    pub def whenNonBlank(opt: Option[String], f: (String, Query) -> Query \ ef, q: Query): Query \ ef =
        match opt {
            case Some(raw) =>
                let trimmed = String.trim(raw);
                if (String.isEmpty(trimmed)) q else f(trimmed, q)
            case None => q
        }

    // --- GROUP BY, HAVING, Named WINDOW ---

    pub def groupBy(cols: List[String], q: Query): Query = {
        let Query.Query(r) = q;
        let exprs = List.map(Expr.col, cols);
        Query.Query({ groupBys = List.append(List.reverse(exprs), r#groupBys) | r })
    }

    pub def groupByExpr(e: Expr, q: Query): Query = {
        let Query.Query(r) = q;
        Query.Query({ groupBys = e :: r#groupBys | r })
    }

    ///
    /// PostgreSQL `GROUP BY ROLLUP (col1, col2, ...)`.
    ///
    pub def groupByRollup(cols: List[String], q: Query): Query =
        groupByExpr(Expr.raw("ROLLUP (${String.intercalate(", ", cols)})", Nil), q)

    ///
    /// PostgreSQL `GROUP BY CUBE (col1, col2, ...)`.
    ///
    pub def groupByCube(cols: List[String], q: Query): Query =
        groupByExpr(Expr.raw("CUBE (${String.intercalate(", ", cols)})", Nil), q)

    pub def having(expr: Expr, q: Query): Query = {
        let Query.Query(r) = q;
        Query.Query({ havings = expr :: r#havings | r })
    }

    ///
    /// Registers a named `WINDOW <name> AS (<spec>)` clause referenced via `Window.overNamed`.
    ///
    pub def window(name: String, spec: WindowSpec, q: Query): Query = {
        let Query.Query(r) = q;
        Query.Query({ windows = (name, spec) :: r#windows | r })
    }

    // --- Compound Set Operations (`UNION`, `INTERSECT`, `EXCEPT`) ---

    def hasBranchModifiers(r: QueryRec): Bool =
        not List.isEmpty(r#ctes) or
        not List.isEmpty(r#orderBys) or
        Option.nonEmpty(r#limitOpt) or
        Option.nonEmpty(r#offsetOpt) or
        Option.nonEmpty(r#lockClause)

    def addCompound(op: SetOp, other: Query, q: Query): Query = {
        let Query.Query(rOther) = other;
        let (rawOtherSql, otherParams) = toSql(other);
        let otherSql = if (hasBranchModifiers(rOther))
            "SELECT * FROM (${rawOtherSql}) AS _weft_u"
        else
            rawOtherSql;
        let Query.Query(r) = q;
        if (hasBranchModifiers(r)) {
            let (rawLeftSql, leftParams) = toSql(q);
            let wrappedLeft = emptyWithSource(FromSource.Subquery(rawLeftSql, leftParams, "_weft_ul"));
            let Query.Query(rw) = wrappedLeft;
            Query.Query({ compounds = (op, otherSql, otherParams) :: rw#compounds | rw })
        } else {
            Query.Query({ compounds = (op, otherSql, otherParams) :: r#compounds | r })
        }
    }

    pub def union(other: Query, q: Query): Query        = addCompound(SetOp.Union, other, q)
    pub def unionAll(other: Query, q: Query): Query     = addCompound(SetOp.UnionAll, other, q)
    pub def intersect(other: Query, q: Query): Query    = addCompound(SetOp.Intersect, other, q)
    pub def intersectAll(other: Query, q: Query): Query = addCompound(SetOp.IntersectAll, other, q)
    pub def except_(other: Query, q: Query): Query      = addCompound(SetOp.Except, other, q)
    pub def exceptAll(other: Query, q: Query): Query    = addCompound(SetOp.ExceptAll, other, q)

    // --- ORDER BY, LIMIT/OFFSET, Row Locking ---

    pub def orderBy(col: String, dir: SortDir, q: Query): Query =
        orderByExprNulls(Expr.col(col), dir, None, q)

    pub def orderByAsc(col: String, q: Query): Query =
        orderBy(col, SortDir.Asc, q)

    pub def orderByDesc(col: String, q: Query): Query =
        orderBy(col, SortDir.Desc, q)

    pub def orderByNulls(col: String, dir: SortDir, nulls: NullsOrder, q: Query): Query =
        orderByExprNulls(Expr.col(col), dir, Some(nulls), q)

    pub def orderByAscNulls(col: String, nulls: NullsOrder, q: Query): Query =
        orderByNulls(col, SortDir.Asc, nulls, q)

    pub def orderByDescNulls(col: String, nulls: NullsOrder, q: Query): Query =
        orderByNulls(col, SortDir.Desc, nulls, q)

    pub def orderByExpr(e: Expr, dir: SortDir, q: Query): Query =
        orderByExprNulls(e, dir, None, q)

    pub def orderByExprNulls(e: Expr, dir: SortDir, nullsOpt: Option[NullsOrder], q: Query): Query = {
        let Query.Query(r) = q;
        Query.Query({ orderBys = (e, dir, nullsOpt) :: r#orderBys | r })
    }

    ///
    /// Safe dynamic `ORDER BY` against an explicit `(userKey, sqlColumn)` whitelist,
    /// falling back to `defaultCol` when `requestedKey` is not in `allowed`.
    ///
    pub def orderByWhitelisted(
        allowed: List[(String, String)],
        requestedKey: String,
        defaultCol: String,
        dir: SortDir,
        q: Query
    ): Query = {
        let resolved = allowed
            |> List.find(match (k, _) -> k == requestedKey)
            |> Option.map(snd)
            |> Option.getWithDefault(defaultCol);
        orderBy(resolved, dir, q)
    }

    pub def clearOrderBy(q: Query): Query = {
        let Query.Query(r) = q;
        Query.Query({ orderBys = Nil | r })
    }

    pub def limit(n: Int32, q: Query): Query = {
        let Query.Query(r) = q;
        Query.Query({ limitOpt = Some(Int32.max(0, n)) | r })
    }

    pub def offset(n: Int32, q: Query): Query = {
        let Query.Query(r) = q;
        Query.Query({ offsetOpt = Some(Int32.max(0, n)) | r })
    }

    pub def forUpdate(q: Query): Query = {
        let Query.Query(r) = q;
        Query.Query({ lockClause = Some("FOR UPDATE") | r })
    }

    pub def forUpdateNowait(q: Query): Query = {
        let Query.Query(r) = q;
        Query.Query({ lockClause = Some("FOR UPDATE NOWAIT") | r })
    }

    pub def forUpdateSkipLocked(q: Query): Query = {
        let Query.Query(r) = q;
        Query.Query({ lockClause = Some("FOR UPDATE SKIP LOCKED") | r })
    }

    pub def forShare(q: Query): Query = {
        let Query.Query(r) = q;
        Query.Query({ lockClause = Some("FOR SHARE") | r })
    }

    pub def forNoKeyUpdate(q: Query): Query = {
        let Query.Query(r) = q;
        Query.Query({ lockClause = Some("FOR NO KEY UPDATE") | r })
    }

    pub def forKeyShare(q: Query): Query = {
        let Query.Query(r) = q;
        Query.Query({ lockClause = Some("FOR KEY SHARE") | r })
    }

    // --- Pure SQL Compilation ---

    ///
    /// Compiles `q` into `(sqlString, orderedParams)` using positional `?` placeholders.
    ///
    pub def toSql(q: Query): (String, List[SqlValue]) = {
        let Query.Query(r) = q;
        let (withSql, withParams) = Cte.renderWithClause(List.reverse(r#ctes));
        let (coreSql, coreParams) = compileCoreSelect(r);
        let (compSql, compParams) = List.reverse(r#compounds)
            |> List.map(match (op, s, p) -> Expr.raw(" ${renderSetOp(op)} ${s}", p))
            |> Expr.join("");
        let (orderSql, orderParams) = List.reverse(r#orderBys)
            |> List.map(match (e, d, nullsOpt) -> {
                let (es, ep) = Expr.toSql(e);
                let rendered = match nullsOpt {
                    case Some(n) => "${es} ${d} ${n}"
                    case None    => "${es} ${d}"
                };
                Expr.raw(rendered, ep)
            })
            |> Expr.renderClause("ORDER BY", ", ");
        let (limitSql, limitParams) = match r#limitOpt {
            case Some(n) => (" LIMIT ?", SqlValue.int(n) :: Nil)
            case None    => ("", Nil)
        };
        let (offsetSql, offsetParams) = match r#offsetOpt {
            case Some(n) => (" OFFSET ?", SqlValue.int(n) :: Nil)
            case None    => ("", Nil)
        };
        let lockSql = match r#lockClause {
            case Some(lc) => " ${lc}"
            case None     => ""
        };
        let fullSql = "${withSql}${coreSql}${compSql}${orderSql}${limitSql}${offsetSql}${lockSql}";
        let fullParams = List.flatten(
            withParams :: coreParams :: compParams :: orderParams :: limitParams :: offsetParams :: Nil
        );
        (fullSql, fullParams)
    }

    ///
    /// Compiles `q` for JDBC execution against `dialect` (keeps `?` bind placeholders
    /// required by JDBC `PreparedStatement`, while adapting dialect syntax such as
    /// SQLite's `LIMIT -1 OFFSET ?` for bare `OFFSET`).
    ///
    pub def toJdbcSql(dialect: Dialect, q: Query): (String, List[SqlValue]) = {
        let Query.Query(r) = q;
        match (dialect, r#limitOpt, r#offsetOpt) {
            case (Dialect.Sqlite, None, Some(_)) =>
                let (withSql, withParams) = Cte.renderWithClause(List.reverse(r#ctes));
                let (coreSql, coreParams) = compileCoreSelect(r);
                let (compSql, compParams) = List.reverse(r#compounds)
                    |> List.map(match (op, s, p) -> Expr.raw(" ${renderSetOp(op)} ${s}", p))
                    |> Expr.join("");
                let (orderSql, orderParams) = List.reverse(r#orderBys)
                    |> List.map(match (e, d, nullsOpt) -> {
                        let (es, ep) = Expr.toSql(e);
                        let rendered = match nullsOpt {
                            case Some(n) => "${es} ${d} ${n}"
                            case None    => "${es} ${d}"
                        };
                        Expr.raw(rendered, ep)
                    })
                    |> Expr.renderClause("ORDER BY", ", ");
                let offsetParam = match r#offsetOpt {
                    case Some(n) => SqlValue.int(n) :: Nil
                    case None    => Nil
                };
                let lockSql = match r#lockClause {
                    case Some(lc) => " ${lc}"
                    case None     => ""
                };
                let fullSql = "${withSql}${coreSql}${compSql}${orderSql} LIMIT -1 OFFSET ?${lockSql}";
                let fullParams = List.flatten(
                    withParams :: coreParams :: compParams :: orderParams :: offsetParam :: Nil
                );
                (fullSql, fullParams)
            case _ =>
                toSql(q)
        }
    }

    ///
    /// Compiles `q` formatted for `dialect` (e.g. `$1, $2, ...` for `Dialect.Postgres`;
    /// injects `LIMIT -1` before bare `OFFSET` for `Dialect.Sqlite`).
    ///
    pub def toSqlWith(dialect: Dialect, q: Query): (String, List[SqlValue]) = {
        let (sql, params) = toJdbcSql(dialect, q);
        (Dialect.formatPlaceholders(dialect, sql), params)
    }

    ///
    /// Renders a human-readable SQL string with literal values inlined for logging/debugging only.
    ///
    pub def toDebugSql(q: Query): String = {
        let (sql, params) = toSql(q);
        Dialect.toDebugSql(sql, params)
    }

    def stripOuterModifiers(r: QueryRec): Query =
        Query.Query({
            ctes       = Nil,
            orderBys   = Nil,
            limitOpt   = None,
            offsetOpt  = None,
            lockClause = None
            | r
        })

    def hasAggregateExpr(e: Expr): Bool = {
        let (rawSql, _) = Expr.toSql(e);
        let upper = String.toUpperCase(rawSql);
        let aggs =
            "COUNT(" :: "SUM(" :: "AVG(" :: "MIN(" :: "MAX(" ::
            "GROUP_CONCAT(" :: "STRING_AGG(" :: "ARRAY_AGG(" ::
            "JSON_AGG(" :: "JSONB_AGG(" :: "BOOL_AND(" :: "BOOL_OR(" ::
            "EVERY(" :: "TOTAL(" :: Nil;
        List.exists(fn -> String.contains({substr = fn}, upper), aggs)
    }

    def hasAggregateColumns(cols: List[Expr]): Bool =
        List.exists(hasAggregateExpr, cols)

    ///
    /// Compiles a matching `COUNT(*)` query from `q` (stripping `ORDER BY`, `LIMIT`, `OFFSET`,
    /// and row locks). Automatically wraps `DISTINCT`, `DISTINCT ON`, `GROUP BY`, `HAVING`,
    /// `WINDOW`, aggregate column projections, or compound queries in a subquery so row counts
    /// remain exact, lifting any `WITH` CTEs to the outer query.
    ///
    pub def toCountSql(q: Query): (String, List[SqlValue]) = {
        let Query.Query(r) = q;
        let (withSql, withParams) = Cte.renderWithClause(List.reverse(r#ctes));
        let needsWrap =
            r#isDistinct or
            not List.isEmpty(r#distinctOn) or
            not List.isEmpty(r#groupBys) or
            not List.isEmpty(r#havings) or
            not List.isEmpty(r#windows) or
            not List.isEmpty(r#compounds) or
            hasAggregateColumns(r#columns);
        if (needsWrap) {
            let (innerSql, innerParams) = toSql(stripOuterModifiers(r));
            ("${withSql}SELECT COUNT(*) AS _weft_cnt FROM (${innerSql}) AS _weft_sub", List.append(withParams, innerParams))
        } else {
            let (bodySql, bodyParams) = buildFromJoinWhereGroupHavingWindow(r);
            ("${withSql}SELECT COUNT(*) AS _weft_cnt${bodySql}", List.append(withParams, bodyParams))
        }
    }

    ///
    /// Compiles a fast existence probe (`SELECT 1 ... LIMIT 1`) from `q`.
    /// Wraps in a subquery when `q` contains compound set operations, `HAVING`, `WINDOW`,
    /// aggregate projections, `LIMIT 0`, or non-zero `OFFSET` so existence results remain exact.
    ///
    pub def toExistsSql(q: Query): (String, List[SqlValue]) =
        toExistsSqlFor(Dialect.Postgres, q)

    def toExistsSqlFor(dialect: Dialect, q: Query): (String, List[SqlValue]) = {
        let Query.Query(r) = q;
        let hasPositiveOffset = match r#offsetOpt {
            case Some(n) => n > 0
            case None    => false
        };
        let hasZeroLimit = r#limitOpt == Some(0);
        let needsWrap =
            not List.isEmpty(r#compounds) or
            not List.isEmpty(r#havings) or
            not List.isEmpty(r#windows) or
            hasAggregateColumns(r#columns) or
            hasPositiveOffset or
            hasZeroLimit;
        if (needsWrap) {
            let (withSql, withParams) = Cte.renderWithClause(List.reverse(r#ctes));
            let innerQuery =
                if (hasPositiveOffset or hasZeroLimit)
                    Query.Query({ ctes = Nil, lockClause = None | r })
                else
                    stripOuterModifiers(r);
            let (innerSql, innerParams) = toJdbcSql(dialect, innerQuery);
            (
                "${withSql}SELECT 1 FROM (${innerSql}) AS _weft_exists LIMIT ?",
                List.append(withParams, List.append(innerParams, SqlValue.int(1) :: Nil))
            )
        } else {
            let probe = Query.Query({
                columns    = Expr.raw("1", Nil) :: Nil,
                isDistinct = false,
                distinctOn = Nil,
                orderBys   = Nil,
                limitOpt   = Some(1),
                offsetOpt  = None,
                lockClause = None
                | r
            });
            toJdbcSql(dialect, probe)
        }
    }

    def compileCoreSelect(r: QueryRec): (String, List[SqlValue]) = {
        let distinctKw = if (not List.isEmpty(r#distinctOn))
            "DISTINCT ON (" + String.intercalate(", ", r#distinctOn) + ") "
        else if (r#isDistinct)
            "DISTINCT "
        else
            "";
        let (colsStr, colParams) = match List.reverse(r#columns) {
            case Nil   => ("*", Nil)
            case exprs => Expr.join(", ", exprs)
        };
        let (bodySql, bodyParams) = buildFromJoinWhereGroupHavingWindow(r);
        ("SELECT ${distinctKw}${colsStr}${bodySql}", List.append(colParams, bodyParams))
    }

    def renderPredicates(keyword: String, revExprs: List[Expr]): (String, List[SqlValue]) =
        match List.reverse(revExprs) {
            case Nil => ("", Nil)
            case es  =>
                let (s, ps) = Expr.toSql(Expr.allOf(es));
                (" ${keyword} ${s}", ps)
        }

    def buildFromJoinWhereGroupHavingWindow(r: QueryRec): (String, List[SqlValue]) = {
        let (fromSql, fromParams) = match r#fromSource {
            case FromSource.Table(tbl, Some(a))       => (" FROM ${tbl} ${a}", Nil)
            case FromSource.Table(tbl, None)          => (" FROM ${tbl}", Nil)
            case FromSource.Subquery(s, ps, asName)   => (" FROM (${s}) AS ${asName}", ps)
            case FromSource.NoFrom                    => ("", Nil)
        };
        let (joinsSql, joinsParams) = List.reverse(r#joins)
            |> List.map(compileJoin)
            |> Expr.join("");
        let (whereSql, whereParams) = renderPredicates("WHERE", r#wheres);
        let (groupSql, groupParams) = Expr.renderClause("GROUP BY", ", ", List.reverse(r#groupBys));
        let (havingSql, havingParams) = renderPredicates("HAVING", r#havings);
        let (winSql, winParams) = List.reverse(r#windows)
            |> List.map(match (name, spec) -> {
                let (ss, sp) = Window.toSpecSql(spec);
                Expr.raw("${name} AS (${ss})", sp)
            })
            |> Expr.renderClause("WINDOW", ", ");
        (
            "${fromSql}${joinsSql}${whereSql}${groupSql}${havingSql}${winSql}",
            List.flatten(fromParams :: joinsParams :: whereParams :: groupParams :: havingParams :: winParams :: Nil)
        )
    }

    def compileJoin(jc: JoinClause): Expr = match jc {
        case JoinClause.OnJoin(kind, tbl, onExpr) =>
            let (onSql, onParams) = Expr.toSql(onExpr);
            Expr.raw(" ${kind} ${tbl} ON ${onSql}", onParams)
        case JoinClause.SubqueryJoin(kind, isLat, subSql, subParams, asName, onOpt) =>
            let latKw = if (isLat) " LATERAL" else "";
            match onOpt {
                case Some(onExpr) =>
                    let (onSql, onParams) = Expr.toSql(onExpr);
                    Expr.raw(" ${kind}${latKw} (${subSql}) AS ${asName} ON ${onSql}", List.append(subParams, onParams))
                case None =>
                    Expr.raw(" ${kind}${latKw} (${subSql}) AS ${asName}", subParams)
            }
        case JoinClause.UsingJoin(kind, tbl, cols) =>
            Expr.raw(" ${kind} ${tbl} USING (${String.intercalate(", ", cols)})", Nil)
        case JoinClause.BareJoin(kind, tbl) =>
            Expr.raw(" ${kind} ${tbl}", Nil)
    }

    // --- Execution Helpers (`Weft.Db`) ---

    pub def fetchRows(q: Query): List[Row] \ {Db, DbError} = {
        let (sql, params) = toJdbcSql(Db.dialect(), q);
        Db.queryRows(sql, params)
    }

    pub def fetchAllWith(decode: Row -> a \ ef, q: Query): List[a] \ {Db, DbError} + ef = {
        let (sql, params) = toJdbcSql(Db.dialect(), q);
        Db.queryMap(sql, params, decode)
    }

    pub def fetchOneWith(decode: Row -> a \ ef, q: Query): Option[a] \ {Db, DbError} + ef = {
        let Query.Query(r) = q;
        let q1 = match r#limitOpt {
            case Some(_) => q
            case None    => limit(1, q)
        };
        let (sql, params) = toJdbcSql(Db.dialect(), q1);
        Db.queryOneMap(sql, params, decode)
    }

    pub def fetchOneOrFail(decode: Row -> a \ ef, notFoundMsg: String, q: Query): a \ {Db, DbError} + ef =
        match fetchOneWith(decode, q) {
            case Some(v) => v
            case None    => DbError.raise(Kind.QueryFailed, notFoundMsg)
        }

    pub def fetchAll(q: Query): List[a] \ {Db, DbError} with FromRow[a] =
        fetchAllWith(FromRow.fromRow, q)

    pub def fetchOne(q: Query): Option[a] \ {Db, DbError} with FromRow[a] =
        fetchOneWith(FromRow.fromRow, q)

    // --- Scalar / Single-Column Fetch Shortcuts ---

    pub def fetchScalarInt(colName: String, q: Query): Option[Int32] \ {Db, DbError} =
        fetchOneWith(Row.requireInt(colName), q)

    pub def fetchScalarInt64(colName: String, q: Query): Option[Int64] \ {Db, DbError} =
        fetchOneWith(Row.requireInt64(colName), q)

    pub def fetchScalarFloat(colName: String, q: Query): Option[Float64] \ {Db, DbError} =
        fetchOneWith(Row.requireFloat(colName), q)

    pub def fetchScalarString(colName: String, q: Query): Option[String] \ {Db, DbError} =
        fetchOneWith(Row.requireString(colName), q)

    pub def fetchScalarBool(colName: String, q: Query): Option[Bool] \ {Db, DbError} =
        fetchOneWith(Row.requireBool(colName), q)

    pub def count(q: Query): Int64 \ {Db, DbError} = {
        let (sql, params) = toCountSql(q);
        Db.queryOneMap(sql, params, Row.requireInt64("_weft_cnt"))
            |> Option.getWithDefault(0i64)
    }

    pub def exists(q: Query): Bool \ {Db, DbError} = {
        let (sql, params) = toExistsSqlFor(Db.dialect(), q);
        Option.nonEmpty(Db.queryOne(sql, params))
    }

    ///
    /// Executes both a matching `COUNT(*)` and a `LIMIT/OFFSET` page fetch from `q`,
    /// returning a normalized `Weft.Page[a]`.
    ///
    pub def paginateWith(
        page: Int32,
        perPage: Int32,
        decode: Row -> a \ ef,
        q: Query
    ): Page[a] \ {Db, DbError} + ef = {
        let pg = Page.normalizePage(page);
        let pp = Int32.max(1, perPage);
        let total = count(q);
        let items = q
            |> limit(pp)
            |> offset(Page.offset(pg, pp))
            |> fetchAllWith(decode);
        Page.make(items, pg, pp, total)
    }

    pub def paginate(page: Int32, perPage: Int32, q: Query): Page[a] \ {Db, DbError} with FromRow[a] =
        paginateWith(page, perPage, FromRow.fromRow, q)

    ///
    /// Executes O(1) cursor / keyset pagination over `orderCol` (fetches `perPage + 1` rows
    /// to detect `hasMore` without a separate `COUNT(*)` query!).
    ///
    /// - When `afterCursor` is `Some(cursorVal)`, filters `orderCol > cursorVal` for `SortDir.Asc`
    ///   or `orderCol < cursorVal` for `SortDir.Desc`.
    /// - `cursorOf` extracts the opaque cursor string from the last item on the page.
    ///
    pub def keysetPaginateWith(
        orderCol: String,
        dir: SortDir,
        perPage: Int32,
        afterCursor: Option[c],
        cursorOf: a -> String \ ef1,
        decode: Row -> a \ ef2,
        q: Query
    ): KeysetPage[a] \ {Db, DbError} + ef1 + ef2 with ToSql[c] = {
        let pp = Int32.max(1, Int32.min(perPage, 2147483646));
        let filtered = match afterCursor {
            case None => q
            case Some(cVal) => match dir {
                case SortDir.Asc  => whereGt(orderCol, cVal, q)
                case SortDir.Desc => whereLt(orderCol, cVal, q)
            }
        };
        let Query.Query(rf) = filtered;
        let cleanQ = Query.Query({ orderBys = Nil, offsetOpt = None | rf });
        let fetched = cleanQ
            |> orderBy(orderCol, dir)
            |> limit(pp + 1)
            |> fetchAllWith(decode);
        let hasMore = List.length(fetched) > pp;
        let pageItems = if (hasMore) List.take(pp, fetched) else fetched;
        let nextCur = if (hasMore) Option.map(cursorOf, List.last(pageItems)) else None;
        Page.keyset(pageItems, pp, hasMore, nextCur)
    }

    ///
    /// Composite keyset pagination over `(orderCol, tieCol)` using tuple comparison
    /// `((orderCol > ?) OR (orderCol = ? AND tieCol > ?))` so rows sharing duplicate
    /// `orderCol` values (e.g., identical timestamps) are never skipped across page boundaries.
    ///
    pub def keysetPaginateTieBreakWith(
        orderCol: String,
        tieCol: String,
        dir: SortDir,
        perPage: Int32,
        afterCursor: Option[(c1, c2)],
        cursorOf: a -> String \ ef1,
        decode: Row -> a \ ef2,
        q: Query
    ): KeysetPage[a] \ {Db, DbError} + ef1 + ef2 with ToSql[c1], ToSql[c2] = {
        let pp = Int32.max(1, Int32.min(perPage, 2147483646));
        let filtered = match afterCursor {
            case None => q
            case Some((v1, v2)) =>
                let pred = match dir {
                    case SortDir.Asc =>
                        Expr.or_(
                            Expr.gt(orderCol, v1),
                            Expr.and_(Expr.eq(orderCol, v1), Expr.gt(tieCol, v2))
                        )
                    case SortDir.Desc =>
                        Expr.or_(
                            Expr.lt(orderCol, v1),
                            Expr.and_(Expr.eq(orderCol, v1), Expr.lt(tieCol, v2))
                        )
                };
                filter(pred, q)
        };
        let Query.Query(rf) = filtered;
        let cleanQ = Query.Query({ orderBys = Nil, offsetOpt = None | rf });
        let fetched = cleanQ
            |> orderBy(orderCol, dir)
            |> orderBy(tieCol, dir)
            |> limit(pp + 1)
            |> fetchAllWith(decode);
        let hasMore = List.length(fetched) > pp;
        let pageItems = if (hasMore) List.take(pp, fetched) else fetched;
        let nextCur = if (hasMore) Option.map(cursorOf, List.last(pageItems)) else None;
        Page.keyset(pageItems, pp, hasMore, nextCur)
    }

}
