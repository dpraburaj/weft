pub mod Weft.Sql.Expr {
    use Weft.Sql.Dialect
    use Weft.Sql.Dialect.SqlType
    use Weft.Sql.Expr
    use Weft.Sql.Expr.CompOp
    use Weft.Sql.Expr.NullsOrder
    use Weft.Sql.Expr.SortDir
    use Weft.Sql.Query
    use Weft.SqlValue
    use Weft.ToSql

    ///
    /// Immutable, composable parameterized SQL expression — covering scalar values, column
    /// references, arithmetic, string ops, `CAST`, JSON operators, subqueries, `EXISTS`,
    /// tuple comparisons, `CASE`, aggregates, window expressions, and boolean predicates.
    ///
    /// Always pairs its SQL fragment with its exact ordered bind parameters so SQL and params
    /// can never drift, whether used in `SELECT`, `JOIN ON`, `WHERE`, `GROUP BY`, `HAVING`,
    /// `ORDER BY`, `SET`, `ON CONFLICT`, or `RETURNING`.
    ///
    pub enum Expr with Eq {
        case Expr(String, List[SqlValue])
    }

    ///
    /// SQL `ORDER BY` direction.
    ///
    pub enum SortDir with Eq {
        case Asc
        case Desc
    }

    instance ToString[SortDir] {
        pub def toString(d: SortDir): String = match d {
            case SortDir.Asc  => "ASC"
            case SortDir.Desc => "DESC"
        }
    }

    pub def asc(): SortDir                  = SortDir.Asc
    pub def desc(): SortDir                 = SortDir.Desc
    pub def sortDirToSql(d: SortDir): String = "${d}"

    ///
    /// SQL `ORDER BY ... NULLS FIRST | NULLS LAST` modifier (supported by SQLite 3.30+ and PostgreSQL).
    ///
    pub enum NullsOrder with Eq {
        case NullsFirst
        case NullsLast
    }

    instance ToString[NullsOrder] {
        pub def toString(n: NullsOrder): String = match n {
            case NullsOrder.NullsFirst => "NULLS FIRST"
            case NullsOrder.NullsLast  => "NULLS LAST"
        }
    }

    pub def nullsFirst(): NullsOrder                  = NullsOrder.NullsFirst
    pub def nullsLast(): NullsOrder                   = NullsOrder.NullsLast
    pub def nullsOrderToSql(n: NullsOrder): String    = "${n}"

    ///
    /// Typed SQL comparison operator for quantified subquery predicates (`ANY` / `ALL`).
    /// Using a closed enum prevents SQL injection through dynamic operator strings.
    ///
    pub enum CompOp with Eq {
        case Eq
        case Neq
        case Lt
        case Lte
        case Gt
        case Gte
        case Like
        case Ilike
    }

    instance ToString[CompOp] {
        pub def toString(op: CompOp): String = match op {
            case CompOp.Eq    => "="
            case CompOp.Neq   => "<>"
            case CompOp.Lt    => "<"
            case CompOp.Lte   => "<="
            case CompOp.Gt    => ">"
            case CompOp.Gte   => ">="
            case CompOp.Like  => "LIKE"
            case CompOp.Ilike => "ILIKE"
        }
    }

    pub def compOpToSql(op: CompOp): String = "${op}"

    ///
    /// Returns the rendered `(sqlFragment, orderedBindParams)` pair.
    ///
    pub def toSql(e: Expr): (String, List[SqlValue]) =
        let Expr.Expr(sql, params) = e;
        (sql, params)

    ///
    /// Returns the rendered `(sqlFragment, orderedBindParams)` formatted for `dialect`.
    ///
    pub def toSqlWith(dialect: Dialect, e: Expr): (String, List[SqlValue]) = {
        let (sql, params) = toSql(e);
        (Dialect.formatPlaceholders(dialect, sql), params)
    }

    ///
    /// Returns a human-readable debug SQL string with literal values inlined (for logging/tests only).
    ///
    pub def toDebugSql(e: Expr): String = {
        let (sql, params) = toSql(e);
        Dialect.toDebugSql(sql, params)
    }

    // --- Raw Escape Hatches ---

    pub def raw(sql: String, params: List[SqlValue]): Expr =
        Expr.Expr(sql, params)

    pub def raw1(sql: String, v: a): Expr with ToSql[a] =
        Expr.Expr(sql, ToSql.toSql(v) :: Nil)

    pub def raw2(sql: String, v1: a, v2: b): Expr with ToSql[a], ToSql[b] =
        Expr.Expr(sql, ToSql.toSql(v1) :: ToSql.toSql(v2) :: Nil)

    pub def raw3(sql: String, v1: a, v2: b, v3: c): Expr with ToSql[a], ToSql[b], ToSql[c] =
        Expr.Expr(sql, ToSql.toSql(v1) :: ToSql.toSql(v2) :: ToSql.toSql(v3) :: Nil)

    // --- Scalar / Column / Reference Constructors ---

    ///
    /// Bound literal parameter (`?` paired with `ToSql.toSql(v)`).
    ///
    pub def lit(v: a): Expr with ToSql[a] =
        Expr.Expr("?", ToSql.toSql(v) :: Nil)

    ///
    /// Column or qualified identifier reference (e.g. `Expr.col("u.email")`).
    ///
    pub def col(name: String): Expr =
        Expr.Expr(name, Nil)

    ///
    /// Quoted identifier reference (`"u"."email"`), safe for reserved keywords or mixed-case names.
    ///
    pub def quotedCol(name: String): Expr =
        Expr.Expr(Dialect.quoteIdent(name), Nil)

    ///
    /// References `excluded.<colName>` inside `ON CONFLICT ... DO UPDATE SET ...`.
    ///
    pub def excluded(colName: String): Expr =
        Expr.Expr("excluded.${colName}", Nil)

    pub def null_(): Expr  = Expr.Expr("NULL", Nil)
    pub def true_(): Expr  = Expr.Expr("TRUE", Nil)
    pub def false_(): Expr = Expr.Expr("FALSE", Nil)

    ///
    /// Wraps an expression in parentheses: `(<expr>)`.
    ///
    pub def paren(e: Expr): Expr = {
        let Expr.Expr(s, ps) = e;
        Expr.Expr("(${s})", ps)
    }

    ///
    /// Labels / aliases an expression for `SELECT` / `RETURNING` projections: `<expr> AS <alias>`.
    ///
    pub def as_(asName: String, e: Expr): Expr = {
        let Expr.Expr(s, ps) = e;
        Expr.Expr("${s} AS ${asName}", ps)
    }

    ///
    /// Alias for `as_` (matching SQLAlchemy's `.label("...")`).
    ///
    pub def label(asName: String, e: Expr): Expr =
        as_(asName, e)

    ///
    /// Renders `CAST(<expr> AS <typeName>)`.
    ///
    pub def cast(typeName: String, e: Expr): Expr = {
        let Expr.Expr(s, ps) = e;
        Expr.Expr("CAST(${s} AS ${typeName})", ps)
    }

    ///
    /// Renders dialect-aware `CAST(<expr> AS <SqlType>)`.
    ///
    pub def castAs(dialect: Dialect, sqlType: SqlType, e: Expr): Expr =
        cast(Dialect.renderType(dialect, sqlType), e)

    // --- Arithmetic, String & Bitwise Operators ---

    def binOp(op: String, a: Expr, b: Expr): Expr = {
        let Expr.Expr(s1, p1) = a;
        let Expr.Expr(s2, p2) = b;
        Expr.Expr("(${s1} ${op} ${s2})", List.append(p1, p2))
    }

    pub def add(a: Expr, b: Expr): Expr        = binOp("+", a, b)
    pub def sub(a: Expr, b: Expr): Expr        = binOp("-", a, b)
    pub def mul(a: Expr, b: Expr): Expr        = binOp("*", a, b)
    pub def div(a: Expr, b: Expr): Expr        = binOp("/", a, b)
    pub def modulo(a: Expr, b: Expr): Expr     = binOp("%", a, b)
    pub def concat(a: Expr, b: Expr): Expr     = binOp("||", a, b)
    pub def bitwiseAnd(a: Expr, b: Expr): Expr = binOp("&", a, b)
    pub def bitwiseOr(a: Expr, b: Expr): Expr  = binOp("|", a, b)

    pub def neg(e: Expr): Expr = {
        let Expr.Expr(s, ps) = e;
        Expr.Expr("(-(${s}))", ps)
    }

    // --- Column vs Value Comparison Predicates ---

    pub def eq(colName: String, v: a): Expr with ToSql[a] =
        Expr.Expr("${colName} = ?", ToSql.toSql(v) :: Nil)

    pub def neq(colName: String, v: a): Expr with ToSql[a] =
        Expr.Expr("${colName} <> ?", ToSql.toSql(v) :: Nil)

    pub def lt(colName: String, v: a): Expr with ToSql[a] =
        Expr.Expr("${colName} < ?", ToSql.toSql(v) :: Nil)

    pub def lte(colName: String, v: a): Expr with ToSql[a] =
        Expr.Expr("${colName} <= ?", ToSql.toSql(v) :: Nil)

    pub def gt(colName: String, v: a): Expr with ToSql[a] =
        Expr.Expr("${colName} > ?", ToSql.toSql(v) :: Nil)

    pub def gte(colName: String, v: a): Expr with ToSql[a] =
        Expr.Expr("${colName} >= ?", ToSql.toSql(v) :: Nil)

    // --- Expression vs Expression Comparison Predicates ---

    def cmpExpr(op: String, a: Expr, b: Expr): Expr = {
        let Expr.Expr(s1, p1) = a;
        let Expr.Expr(s2, p2) = b;
        Expr.Expr("${s1} ${op} ${s2}", List.append(p1, p2))
    }

    pub def eqExpr(a: Expr, b: Expr): Expr            = cmpExpr("=", a, b)
    pub def neqExpr(a: Expr, b: Expr): Expr           = cmpExpr("<>", a, b)
    pub def ltExpr(a: Expr, b: Expr): Expr            = cmpExpr("<", a, b)
    pub def lteExpr(a: Expr, b: Expr): Expr           = cmpExpr("<=", a, b)
    pub def gtExpr(a: Expr, b: Expr): Expr            = cmpExpr(">", a, b)
    pub def gteExpr(a: Expr, b: Expr): Expr           = cmpExpr(">=", a, b)
    pub def isDistinctFrom(a: Expr, b: Expr): Expr    = cmpExpr("IS DISTINCT FROM", a, b)
    pub def isNotDistinctFrom(a: Expr, b: Expr): Expr = cmpExpr("IS NOT DISTINCT FROM", a, b)

    // --- Pattern Matching (`LIKE`, `ILIKE`, Safe Escaped Helpers) ---

    ///
    /// Escapes SQL `LIKE` wildcards (`\`, `%`, `_`) using `\` as the escape character.
    ///
    pub def escapeLike(rawText: String): String =
        rawText
            |> String.replace({src = "\\"}, {dst = "\\\\"})
            |> String.replace({src = "%"}, {dst = "\\%"})
            |> String.replace({src = "_"}, {dst = "\\_"})

    pub def like(colName: String, pattern: String): Expr =
        Expr.Expr("${colName} LIKE ?", SqlValue.text(pattern) :: Nil)

    pub def notLike(colName: String, pattern: String): Expr =
        Expr.Expr("${colName} NOT LIKE ?", SqlValue.text(pattern) :: Nil)

    pub def likeEscape(colName: String, pattern: String, escChar: String): Expr =
        Expr.Expr("${colName} LIKE ? ESCAPE ?", SqlValue.text(pattern) :: SqlValue.text(escChar) :: Nil)

    ///
    /// Portable case-insensitive `LIKE` (`LOWER(col) LIKE LOWER(?)`) working identically
    /// across SQLite and PostgreSQL.
    ///
    pub def ilike(colName: String, pattern: String): Expr =
        Expr.Expr("LOWER(${colName}) LIKE LOWER(?)", SqlValue.text(pattern) :: Nil)

    pub def notIlike(colName: String, pattern: String): Expr =
        Expr.Expr("LOWER(${colName}) NOT LIKE LOWER(?)", SqlValue.text(pattern) :: Nil)

    ///
    /// Safe escaped prefix match (`col LIKE '<escaped>%' ESCAPE '\'`).
    ///
    pub def startsWith(colName: String, prefix: String): Expr =
        likeEscape(colName, "${escapeLike(prefix)}%", "\\")

    ///
    /// Safe escaped suffix match (`col LIKE '%<escaped>' ESCAPE '\'`).
    ///
    pub def endsWith(colName: String, suffix: String): Expr =
        likeEscape(colName, "%${escapeLike(suffix)}", "\\")

    ///
    /// Safe escaped substring match (`col LIKE '%<escaped>%' ESCAPE '\'`).
    ///
    pub def contains(colName: String, substr: String): Expr =
        likeEscape(colName, "%${escapeLike(substr)}%", "\\")

    ///
    /// Case-insensitive safe escaped prefix/suffix/substring matches.
    ///
    def ilikeEscape(colName: String, pattern: String): Expr =
        Expr.Expr("LOWER(${colName}) LIKE LOWER(?) ESCAPE ?", SqlValue.text(pattern) :: SqlValue.text("\\") :: Nil)

    pub def istartsWith(colName: String, prefix: String): Expr =
        ilikeEscape(colName, "${escapeLike(prefix)}%")

    pub def iendsWith(colName: String, suffix: String): Expr =
        ilikeEscape(colName, "%${escapeLike(suffix)}")

    pub def icontains(colName: String, substr: String): Expr =
        ilikeEscape(colName, "%${escapeLike(substr)}%")

    // --- Ranges & Membership (`BETWEEN`, `IN`, Tuple `IN`) ---

    pub def between(colName: String, low: a, high: a): Expr with ToSql[a] =
        Expr.Expr("${colName} BETWEEN ? AND ?", ToSql.toSql(low) :: ToSql.toSql(high) :: Nil)

    pub def notBetween(colName: String, low: a, high: a): Expr with ToSql[a] =
        Expr.Expr("${colName} NOT BETWEEN ? AND ?", ToSql.toSql(low) :: ToSql.toSql(high) :: Nil)

    pub def betweenExpr(target: Expr, low: Expr, high: Expr): Expr = {
        let Expr.Expr(ts, tp) = target;
        let Expr.Expr(ls, lp) = low;
        let Expr.Expr(hs, hp) = high;
        Expr.Expr("${ts} BETWEEN ${ls} AND ${hs}", List.append(tp, List.append(lp, hp)))
    }

    pub def notBetweenExpr(target: Expr, low: Expr, high: Expr): Expr = {
        let Expr.Expr(ts, tp) = target;
        let Expr.Expr(ls, lp) = low;
        let Expr.Expr(hs, hp) = high;
        Expr.Expr("${ts} NOT BETWEEN ${ls} AND ${hs}", List.append(tp, List.append(lp, hp)))
    }

    ///
    /// Builds `col IN (?, ?, ...)` for non-empty `vals`, or `1 = 0` when `vals` is empty
    /// (preventing invalid SQL `IN ()`).
    ///
    pub def isIn(colName: String, vals: List[a]): Expr with ToSql[a] =
        if (List.isEmpty(vals))
            Expr.Expr("1 = 0", Nil)
        else {
            let placeholders = List.repeat(List.length(vals), "?") |> String.intercalate(", ");
            Expr.Expr("${colName} IN (${placeholders})", List.map(ToSql.toSql, vals))
        }

    ///
    /// Builds `col NOT IN (?, ?, ...)` for non-empty `vals`, or `1 = 1` when `vals` is empty.
    ///
    pub def notIn(colName: String, vals: List[a]): Expr with ToSql[a] =
        if (List.isEmpty(vals))
            Expr.Expr("1 = 1", Nil)
        else {
            let placeholders = List.repeat(List.length(vals), "?") |> String.intercalate(", ");
            Expr.Expr("${colName} NOT IN (${placeholders})", List.map(ToSql.toSql, vals))
        }

    pub def inExpr(target: Expr, vals: List[a]): Expr with ToSql[a] =
        if (List.isEmpty(vals))
            Expr.Expr("1 = 0", Nil)
        else {
            let Expr.Expr(ts, tp) = target;
            let placeholders = List.repeat(List.length(vals), "?") |> String.intercalate(", ");
            Expr.Expr("${ts} IN (${placeholders})", List.append(tp, List.map(ToSql.toSql, vals)))
        }

    pub def notInExpr(target: Expr, vals: List[a]): Expr with ToSql[a] =
        if (List.isEmpty(vals))
            Expr.Expr("1 = 1", Nil)
        else {
            let Expr.Expr(ts, tp) = target;
            let placeholders = List.repeat(List.length(vals), "?") |> String.intercalate(", ");
            Expr.Expr("${ts} NOT IN (${placeholders})", List.append(tp, List.map(ToSql.toSql, vals)))
        }

    def normalizeTupleRow(arity: Int32, row: List[SqlValue]): List[SqlValue] = {
        let len = List.length(row);
        if (len == arity) row
        else if (len > arity) List.take(arity, row)
        else List.append(row, List.repeat(arity - len, SqlValue.SqlNull))
    }

    def tupleMembership(emptySql: String, kw: String, cols: List[String], rows: List[List[SqlValue]]): Expr =
        if (List.isEmpty(cols) or List.isEmpty(rows))
            Expr.Expr(emptySql, Nil)
        else {
            let arity = List.length(cols);
            let safeRows = List.map(normalizeTupleRow(arity), rows);
            let lhs = "(" + String.intercalate(", ", cols) + ")";
            let rowPh = "(" + (List.repeat(arity, "?") |> String.intercalate(", ")) + ")";
            let rhs = List.repeat(List.length(safeRows), rowPh) |> String.intercalate(", ");
            Expr.Expr("${lhs} ${kw} (${rhs})", List.flatten(safeRows))
        }

    pub def tupleIn(cols: List[String], rows: List[List[SqlValue]]): Expr =
        tupleMembership("1 = 0", "IN", cols, rows)

    pub def tupleNotIn(cols: List[String], rows: List[List[SqlValue]]): Expr =
        tupleMembership("1 = 1", "NOT IN", cols, rows)

    // --- NULL Checks ---

    pub def isNull(colName: String): Expr =
        Expr.Expr("${colName} IS NULL", Nil)

    pub def isNotNull(colName: String): Expr =
        Expr.Expr("${colName} IS NOT NULL", Nil)

    pub def isNullExpr(e: Expr): Expr = {
        let Expr.Expr(s, ps) = e;
        Expr.Expr("${s} IS NULL", ps)
    }

    pub def isNotNullExpr(e: Expr): Expr = {
        let Expr.Expr(s, ps) = e;
        Expr.Expr("${s} IS NOT NULL", ps)
    }

    // --- Column-to-Column Predicates ---

    pub def colEq(leftCol: String, rightCol: String): Expr  = Expr.Expr("${leftCol} = ${rightCol}", Nil)
    pub def colNeq(leftCol: String, rightCol: String): Expr = Expr.Expr("${leftCol} <> ${rightCol}", Nil)
    pub def colLt(leftCol: String, rightCol: String): Expr  = Expr.Expr("${leftCol} < ${rightCol}", Nil)
    pub def colLte(leftCol: String, rightCol: String): Expr = Expr.Expr("${leftCol} <= ${rightCol}", Nil)
    pub def colGt(leftCol: String, rightCol: String): Expr  = Expr.Expr("${leftCol} > ${rightCol}", Nil)
    pub def colGte(leftCol: String, rightCol: String): Expr = Expr.Expr("${leftCol} >= ${rightCol}", Nil)

    // --- JSON Expressions ---

    ///
    /// SQLite JSON1 `json_extract(col, ?)`.
    ///
    pub def jsonExtract(colName: String, path: String): Expr =
        Expr.Expr("json_extract(${colName}, ?)", SqlValue.text(path) :: Nil)

    ///
    /// JSON object/array navigation returning JSON (`col -> ?`, supported by Postgres & SQLite 3.38+).
    ///
    pub def jsonGet(colName: String, key: String): Expr =
        Expr.Expr("(${colName} -> ?)", SqlValue.text(key) :: Nil)

    ///
    /// JSON object/array navigation returning text (`col ->> ?`, supported by Postgres & SQLite 3.38+).
    ///
    pub def jsonGetText(colName: String, key: String): Expr =
        Expr.Expr("(${colName} ->> ?)", SqlValue.text(key) :: Nil)

    ///
    /// PostgreSQL JSONB containment predicate (`col @> CAST(? AS jsonb)`).
    ///
    pub def jsonContains(colName: String, jsonLiteral: String): Expr =
        Expr.Expr("${colName} @> CAST(? AS jsonb)", SqlValue.text(jsonLiteral) :: Nil)

    ///
    /// PostgreSQL JSONB key-existence predicate (`jsonb_exists(col, ?)` — safe with JDBC `?` placeholders).
    ///
    pub def jsonHasKey(colName: String, key: String): Expr =
        Expr.Expr("jsonb_exists(${colName}, ?)", SqlValue.text(key) :: Nil)

    // --- Subquery Expressions (SQLAlchemy `scalar_subquery`, `exists`, `in_(subq)`, `any_`, `all_`) ---

    ///
    /// Wraps a `Query` as a parenthesized scalar subquery expression `(SELECT ...)`.
    ///
    pub def scalarSubquery(q: Query): Expr = {
        let (sql, params) = Query.toSql(q);
        Expr.Expr("(${sql})", params)
    }

    ///
    /// `EXISTS (SELECT ...)` predicate preserving all inner query bind parameters.
    ///
    pub def exists(q: Query): Expr = {
        let (sql, params) = Query.toSql(q);
        Expr.Expr("EXISTS (${sql})", params)
    }

    ///
    /// `NOT EXISTS (SELECT ...)` predicate preserving all inner query bind parameters.
    ///
    pub def notExists(q: Query): Expr = {
        let (sql, params) = Query.toSql(q);
        Expr.Expr("NOT EXISTS (${sql})", params)
    }

    ///
    /// `col IN (SELECT ...)` subquery membership predicate.
    ///
    pub def inSubquery(colName: String, q: Query): Expr = {
        let (sql, params) = Query.toSql(q);
        Expr.Expr("${colName} IN (${sql})", params)
    }

    ///
    /// `col NOT IN (SELECT ...)` subquery exclusion predicate.
    ///
    pub def notInSubquery(colName: String, q: Query): Expr = {
        let (sql, params) = Query.toSql(q);
        Expr.Expr("${colName} NOT IN (${sql})", params)
    }

    pub def inSubqueryExpr(target: Expr, q: Query): Expr = {
        let Expr.Expr(ts, tp) = target;
        let (sql, qParams) = Query.toSql(q);
        Expr.Expr("${ts} IN (${sql})", List.append(tp, qParams))
    }

    pub def notInSubqueryExpr(target: Expr, q: Query): Expr = {
        let Expr.Expr(ts, tp) = target;
        let (sql, qParams) = Query.toSql(q);
        Expr.Expr("${ts} NOT IN (${sql})", List.append(tp, qParams))
    }

    ///
    /// Quantified subquery comparison (`col <op> ANY (SELECT ...)` — PostgreSQL).
    ///
    pub def anySubquery(colName: String, op: CompOp, q: Query): Expr = {
        let (sql, params) = Query.toSql(q);
        Expr.Expr("${colName} ${op} ANY (${sql})", params)
    }

    ///
    /// Quantified subquery comparison (`col <op> ALL (SELECT ...)` — PostgreSQL).
    ///
    pub def allSubquery(colName: String, op: CompOp, q: Query): Expr = {
        let (sql, params) = Query.toSql(q);
        Expr.Expr("${colName} ${op} ALL (${sql})", params)
    }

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
    /// Joins a list of `Expr`s in a single pass, returning `(joinedSql, flatParams)`.
    ///
    pub def join(sep: String, exprs: List[Expr]): (String, List[SqlValue]) = {
        let (revSqls, revParamChunks) = List.foldLeft((acc, e) -> {
            let (ss, ps) = acc;
            let Expr.Expr(s, p) = e;
            (s :: ss, p :: ps)
        }, (Nil, Nil), exprs);
        (String.intercalate(sep, List.reverse(revSqls)), List.flatten(List.reverse(revParamChunks)))
    }

    ///
    /// Renders an optional SQL clause (`" <keyword> <e1><sep><e2>..."`), returning `("", Nil)` if empty.
    ///
    pub def renderClause(keyword: String, sep: String, exprs: List[Expr]): (String, List[SqlValue]) =
        if (List.isEmpty(exprs)) ("", Nil)
        else {
            let (s, ps) = join(sep, exprs);
            (" ${keyword} ${s}", ps)
        }

    def combineWith(emptySql: String, op: String, es: List[Expr]): Expr = match es {
        case Nil      => Expr.Expr(emptySql, Nil)
        case e :: Nil => e
        case many     =>
            let wrapped = List.map(e -> { let Expr.Expr(s, p) = e; Expr.Expr("(${s})", p) }, many);
            let (sql, params) = join(" ${op} ", wrapped);
            Expr.Expr(sql, params)
    }

    ///
    /// Returns `true` when `e` is a trivial unfiltered tautology (such as `Expr.allOf(Nil)` ->
    /// `1 = 1`, `TRUE`, `1=1`, or empty SQL with no bind parameters) that would match every row.
    /// Used by `Update.executeSafe` and `Delete.executeSafe`.
    ///
    pub def isTautology(e: Expr): Bool = {
        let Expr.Expr(sql, params) = e;
        if (not List.isEmpty(params)) false
        else {
            def stripOuterParens(s: String): String = {
                let t = String.trim(s);
                let n = String.length(t);
                if (n >= 2 and String.charAt(0, t) == '(' and String.charAt(n - 1, t) == ')') {
                    // Only strip matching outer parens (depth stays > 0 until the last char)
                    def balanced(i: Int32, depth: Int32): Bool =
                        if (i >= n - 1) depth == 1
                        else {
                            let c = String.charAt(i, t);
                            let nextD = if (c == '(') depth + 1 else if (c == ')') depth - 1 else depth;
                            if (nextD <= 0) false else balanced(i + 1, nextD)
                        };
                    if (balanced(1, 1)) stripOuterParens(String.slice({start = 1}, {end = n - 1}, t))
                    else t
                } else t
            };
            def collapseSpaces(s: String): String =
                String.words(s) |> String.intercalate(" ");
            def checkTaut(raw: String): Bool = {
                let inner = stripOuterParens(raw) |> collapseSpaces |> String.toUpperCase;
                let noSpaces = String.replace({src = " "}, {dst = ""}, inner);
                if (String.isEmpty(noSpaces) or noSpaces == "1=1" or noSpaces == "TRUE")
                    true
                else if (String.contains({substr = " AND "}, inner)) {
                    let parts = String.splitOn({substr = " AND "}, inner);
                    not List.isEmpty(parts) and List.forAll(checkTaut, parts)
                } else {
                    false
                }
            };
            checkTaut(sql)
        }
    }

    ///
    /// Conjunction (`AND`) of all expressions in `es` (`1 = 1` if empty).
    ///
    pub def allOf(es: List[Expr]): Expr = combineWith("1 = 1", "AND", es)

    ///
    /// Disjunction (`OR`) of all expressions in `es` (`1 = 0` if empty).
    ///
    pub def anyOf(es: List[Expr]): Expr = combineWith("1 = 0", "OR", es)

    ///
    /// Conjunction of all `Some(expr)` elements in `opts` (`1 = 1` if none are present).
    ///
    pub def whenAll(opts: List[Option[Expr]]): Expr =
        allOf(List.filterMap(identity, opts))

    ///
    /// Disjunction of all `Some(expr)` elements in `opts` (`1 = 0` if none are present).
    ///
    pub def whenAny(opts: List[Option[Expr]]): Expr =
        anyOf(List.filterMap(identity, opts))

}
