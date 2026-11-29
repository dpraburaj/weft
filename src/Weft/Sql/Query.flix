pub mod Weft.Sql.Query {
    use Weft.Db
    use Weft.DbError
    use Weft.FromRow
    use Weft.Page
    use Weft.Row
    use Weft.Sql.Expr
    use Weft.Sql.Query
    use Weft.Sql.SortDir
    use Weft.SqlValue
    use Weft.ToSql

    ///
    /// Immutable, clause-aware parameterized `SELECT` query builder.
    ///
    /// Composes cleanly with `|>`, compiles purely to `(String, List[SqlValue])` via `toSql`
    /// for zero-IO testing, and executes directly against Weft's `Db` effect (`fetchAll`,
    /// `fetchOne`, `count`, `exists`, `paginate`).
    ///
    pub enum Query {
        case Query({
            fromTable  = String,
            fromAlias  = Option[String],
            columns    = List[String],
            isDistinct = Bool,
            joins      = List[(String, String, String)],
            wheres     = List[Expr],
            groupBys   = List[String],
            havings    = List[Expr],
            orderBys   = List[(String, SortDir)],
            limitOpt   = Option[Int32],
            offsetOpt  = Option[Int32],
            lockClause = Option[String]
        })
    }

    // --- Constructors ---

    ///
    /// Starts a `SELECT` query targeting `tableName` (defaults to `SELECT *`).
    ///
    pub def table(tableName: String): Query =
        Query.Query({
            fromTable  = tableName,
            fromAlias  = None,
            columns    = Nil,
            isDistinct = false,
            joins      = Nil,
            wheres     = Nil,
            groupBys   = Nil,
            havings    = Nil,
            orderBys   = Nil,
            limitOpt   = None,
            offsetOpt  = None,
            lockClause = None
        })

    ///
    /// Starts a `SELECT` query targeting `tableName` with SQL alias `asName` (e.g. `FROM orders o`).
    ///
    pub def tableAs(tableName: String, asName: String): Query =
        let Query.Query(r) = table(tableName);
        Query.Query({ fromAlias = Some(asName) | r })

    // --- Projection & Distinct ---

    ///
    /// Replaces the `SELECT` column list with `cols` (e.g. `"id" :: "name" :: Nil`).
    ///
    pub def columns(cols: List[String], q: Query): Query =
        let Query.Query(r) = q;
        Query.Query({ columns = List.reverse(cols) | r })

    ///
    /// Appends a single column or SQL projection expression (e.g. `"u.email AS customer_email"`).
    ///
    pub def addColumn(col: String, q: Query): Query =
        let Query.Query(r) = q;
        Query.Query({ columns = col :: r#columns | r })

    ///
    /// Enables `SELECT DISTINCT`.
    ///
    pub def distinct(q: Query): Query =
        let Query.Query(r) = q;
        Query.Query({ isDistinct = true | r })

    // --- Joins ---

    ///
    /// Appends an `INNER JOIN <table> ON <onExpr>` clause.
    ///
    pub def innerJoin(tableName: String, onExpr: String, q: Query): Query =
        addJoin("INNER JOIN", tableName, onExpr, q)

    ///
    /// Appends a `LEFT JOIN <table> ON <onExpr>` clause.
    ///
    pub def leftJoin(tableName: String, onExpr: String, q: Query): Query =
        addJoin("LEFT JOIN", tableName, onExpr, q)

    ///
    /// Appends a `RIGHT JOIN <table> ON <onExpr>` clause.
    ///
    pub def rightJoin(tableName: String, onExpr: String, q: Query): Query =
        addJoin("RIGHT JOIN", tableName, onExpr, q)

    def addJoin(kind: String, tableName: String, onExpr: String, q: Query): Query =
        let Query.Query(r) = q;
        Query.Query({ joins = (kind, tableName, onExpr) :: r#joins | r })

    // --- WHERE Predicates ---

    ///
    /// Appends a `WHERE` predicate expression (combined with `AND`).
    ///
    pub def filter(expr: Expr, q: Query): Query =
        let Query.Query(r) = q;
        Query.Query({ wheres = expr :: r#wheres | r })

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

    pub def whereIlike(col: String, pattern: String, q: Query): Query =
        filter(Expr.ilike(col, pattern), q)

    pub def whereBetween(col: String, low: a, high: a, q: Query): Query with ToSql[a] =
        filter(Expr.between(col, low, high), q)

    pub def whereIn(col: String, vals: List[a], q: Query): Query with ToSql[a] =
        filter(Expr.isIn(col, vals), q)

    pub def whereNotIn(col: String, vals: List[a], q: Query): Query with ToSql[a] =
        filter(Expr.notIn(col, vals), q)

    pub def whereNull(col: String, q: Query): Query =
        filter(Expr.isNull(col), q)

    pub def whereNotNull(col: String, q: Query): Query =
        filter(Expr.isNotNull(col), q)

    pub def whereRaw(sql: String, params: List[SqlValue], q: Query): Query =
        filter(Expr.raw(sql, params), q)

    // --- Conditional Pipe Combinators ---

    ///
    /// Applies transformation `f` to `q` only when `cond` is `true`.
    ///
    pub def when(cond: Bool, f: Query -> Query \ ef, q: Query): Query \ ef =
        if (cond) f(q) else q

    ///
    /// Applies transformation `f(v, q)` when `opt` is `Some(v)`, leaving `q` unchanged on `None`.
    ///
    pub def whenSome(opt: Option[a], f: (a, Query) -> Query \ ef, q: Query): Query \ ef =
        match opt {
            case Some(v) => f(v, q)
            case None    => q
        }

    ///
    /// Trims `opt` and applies `f(trimmed, q)` only when it is non-empty (ideal for optional
    /// HTTP search/category query params).
    ///
    pub def whenNonBlank(opt: Option[String], f: (String, Query) -> Query \ ef, q: Query): Query \ ef =
        match opt {
            case Some(raw) =>
                let trimmed = String.trim(raw);
                if (String.isEmpty(trimmed)) q else f(trimmed, q)
            case None => q
        }

    // --- GROUP BY, HAVING, ORDER BY, LIMIT/OFFSET, Locking ---

    pub def groupBy(cols: List[String], q: Query): Query =
        let Query.Query(r) = q;
        Query.Query({ groupBys = List.append(List.reverse(cols), r#groupBys) | r })

    pub def having(expr: Expr, q: Query): Query =
        let Query.Query(r) = q;
        Query.Query({ havings = expr :: r#havings | r })

    pub def orderBy(col: String, dir: SortDir, q: Query): Query =
        let Query.Query(r) = q;
        Query.Query({ orderBys = (col, dir) :: r#orderBys | r })

    pub def orderByAsc(col: String, q: Query): Query =
        orderBy(col, SortDir.Asc, q)

    pub def orderByDesc(col: String, q: Query): Query =
        orderBy(col, SortDir.Desc, q)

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

    pub def clearOrderBy(q: Query): Query =
        let Query.Query(r) = q;
        Query.Query({ orderBys = Nil | r })

    pub def limit(n: Int32, q: Query): Query =
        let Query.Query(r) = q;
        Query.Query({ limitOpt = Some(Int32.max(0, n)) | r })

    pub def offset(n: Int32, q: Query): Query =
        let Query.Query(r) = q;
        Query.Query({ offsetOpt = Some(Int32.max(0, n)) | r })

    pub def forUpdate(q: Query): Query =
        let Query.Query(r) = q;
        Query.Query({ lockClause = Some("FOR UPDATE") | r })

    pub def forUpdateSkipLocked(q: Query): Query =
        let Query.Query(r) = q;
        Query.Query({ lockClause = Some("FOR UPDATE SKIP LOCKED") | r })

    // --- Pure SQL Compilation ---

    ///
    /// Compiles `q` into `(sqlString, orderedParams)` ready for `Db.queryRows` / `Db.queryMap`.
    ///
    pub def toSql(q: Query): (String, List[SqlValue]) = {
        let Query.Query(r) = q;
        let distinctKw = if (r#isDistinct) "DISTINCT " else "";
        let colsStr = match List.reverse(r#columns) {
            case Nil  => "*"
            case cols => String.intercalate(", ", cols)
        };
        let (bodySql, bodyParams) = buildFromJoinWhereGroupHaving(r);
        let orderSql = match List.reverse(r#orderBys) {
            case Nil => ""
            case os =>
                let parts = List.map(match (c, d) -> "${c} ${d}", os);
                " ORDER BY " + String.intercalate(", ", parts)
        };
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
        let fullSql = "SELECT ${distinctKw}${colsStr}${bodySql}${orderSql}${limitSql}${offsetSql}${lockSql}";
        let fullParams = List.append(bodyParams, List.append(limitParams, offsetParams));
        (fullSql, fullParams)
    }

    ///
    /// Compiles a matching `COUNT(*)` query from `q` (stripping `ORDER BY`, `LIMIT`, `OFFSET`,
    /// and row locks). Automatically wraps `DISTINCT` or `GROUP BY` queries in a subquery so
    /// row counts remain exact.
    ///
    pub def toCountSql(q: Query): (String, List[SqlValue]) = {
        let Query.Query(r) = q;
        if (r#isDistinct or not List.isEmpty(r#groupBys)) {
            let stripped = Query.Query({
                orderBys   = Nil,
                limitOpt   = None,
                offsetOpt  = None,
                lockClause = None
                | r
            });
            let (innerSql, innerParams) = toSql(stripped);
            ("SELECT COUNT(*) AS _weft_cnt FROM (${innerSql}) AS _weft_sub", innerParams)
        } else {
            let (bodySql, bodyParams) = buildFromJoinWhereGroupHaving(r);
            ("SELECT COUNT(*) AS _weft_cnt${bodySql}", bodyParams)
        }
    }

    ///
    /// Compiles a fast existence probe (`SELECT 1 ... LIMIT 1`) from `q`.
    ///
    pub def toExistsSql(q: Query): (String, List[SqlValue]) = {
        let Query.Query(r) = q;
        let probe = Query.Query({
            columns    = "1" :: Nil,
            isDistinct = false,
            orderBys   = Nil,
            limitOpt   = Some(1),
            offsetOpt  = None,
            lockClause = None
            | r
        });
        toSql(probe)
    }

    def buildFromJoinWhereGroupHaving(
        r: {
            fromTable  = String,
            fromAlias  = Option[String],
            columns    = List[String],
            isDistinct = Bool,
            joins      = List[(String, String, String)],
            wheres     = List[Expr],
            groupBys   = List[String],
            havings    = List[Expr],
            orderBys   = List[(String, SortDir)],
            limitOpt   = Option[Int32],
            offsetOpt  = Option[Int32],
            lockClause = Option[String]
        }
    ): (String, List[SqlValue]) = {
        let fromSql = match r#fromAlias {
            case Some(a) => " FROM ${r#fromTable} ${a}"
            case None    => " FROM ${r#fromTable}"
        };
        let joinsSql = List.reverse(r#joins)
            |> List.map(match (kind, tbl, onExpr) -> " ${kind} ${tbl} ON ${onExpr}")
            |> String.intercalate("");
        let (whereSql, whereParams) = match List.reverse(r#wheres) {
            case Nil => ("", Nil)
            case ws  =>
                let (s, ps) = Expr.toSql(Expr.allOf(ws));
                (" WHERE ${s}", ps)
        };
        let groupSql = match List.reverse(r#groupBys) {
            case Nil => ""
            case gs  => " GROUP BY " + String.intercalate(", ", gs)
        };
        let (havingSql, havingParams) = match List.reverse(r#havings) {
            case Nil => ("", Nil)
            case hs  =>
                let (s, ps) = Expr.toSql(Expr.allOf(hs));
                (" HAVING ${s}", ps)
        };
        (
            "${fromSql}${joinsSql}${whereSql}${groupSql}${havingSql}",
            List.append(whereParams, havingParams)
        )
    }

    // --- Execution Helpers (`Weft.Db`) ---

    pub def fetchRows(q: Query): List[Row] \ {Db, DbError} = {
        let (sql, params) = toSql(q);
        Db.queryRows(sql, params)
    }

    pub def fetchAllWith(decode: Row -> a \ ef, q: Query): List[a] \ {Db, DbError} + ef = {
        let (sql, params) = toSql(q);
        Db.queryMap(sql, params, decode)
    }

    pub def fetchOneWith(decode: Row -> a \ ef, q: Query): Option[a] \ {Db, DbError} + ef = {
        let Query.Query(r) = q;
        let q1 = match r#limitOpt {
            case Some(_) => q
            case None    => limit(1, q)
        };
        let (sql, params) = toSql(q1);
        Db.queryOneMap(sql, params, decode)
    }

    pub def fetchAll(q: Query): List[a] \ {Db, DbError} with FromRow[a] =
        fetchAllWith(FromRow.fromRow, q)

    pub def fetchOne(q: Query): Option[a] \ {Db, DbError} with FromRow[a] =
        fetchOneWith(FromRow.fromRow, q)

    pub def count(q: Query): Int64 \ {Db, DbError} = {
        let (sql, params) = toCountSql(q);
        Db.queryOneMap(sql, params, Row.requireInt64("_weft_cnt"))
            |> Option.getWithDefault(0i64)
    }

    pub def exists(q: Query): Bool \ {Db, DbError} = {
        let (sql, params) = toExistsSql(q);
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

}
