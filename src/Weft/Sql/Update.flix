pub mod Weft.Sql.Update {
    use Weft.Db
    use Weft.DbError
    use Weft.DbError.Kind
    use Weft.Row
    use Weft.Row.FromRow
    use Weft.Sql.Cte
    use Weft.Sql.Dialect
    use Weft.Sql.Expr
    use Weft.Sql.Query
    use Weft.Sql.Update
    use Weft.SqlValue
    use Weft.ToSql

    ///
    /// Immutable parameterized `UPDATE` builder supporting CTEs (`WITH ... UPDATE`),
    /// table aliases, composable `Expr` `SET` assignments, multi-table `UPDATE ... FROM ...`
    /// (PostgreSQL & SQLite 3.33+), subquery `WHERE` predicates, `RETURNING`, and safe
    /// guarded execution (`executeSafe`).
    ///
    pub enum Update {
        case Update({
            ctes        = List[Cte],
            table       = String,
            tableAlias  = Option[String],
            assignments = List[(String, Expr)],
            fromSources = List[(String, List[SqlValue])],
            wheres      = List[Expr],
            returning   = List[Expr]
        })
    }

    pub def table(tableName: String): Update =
        Update.Update({
            ctes        = Nil,
            table       = tableName,
            tableAlias  = None,
            assignments = Nil,
            fromSources = Nil,
            wheres      = Nil,
            returning   = Nil
        })

    pub def tableAs(tableName: String, asName: String): Update = {
        let Update.Update(r) = table(tableName);
        Update.Update({ tableAlias = Some(asName) | r })
    }

    // --- CTEs (`WITH ... UPDATE ...`) ---

    pub def withCteDef(cte: Cte, u: Update): Update = {
        let Update.Update(r) = u;
        Update.Update({ ctes = cte :: r#ctes | r })
    }

    pub def withCte(name: String, subq: Query, u: Update): Update =
        withCteDef(Cte.make(name, subq), u)

    // --- SET Assignments ---

    ///
    /// Sets `col = ?` bound to `ToSql.toSql(v)`.
    ///
    pub def set(col: String, v: a, u: Update): Update with ToSql[a] =
        setExpr(col, Expr.lit(v), u)

    ///
    /// Sets `col = <expr>` using any composable `Weft.Sql.Expr` (arithmetic, `CASE`, `Func`, scalar subquery).
    ///
    pub def setExpr(col: String, expr: Expr, u: Update): Update = {
        let Update.Update(r) = u;
        Update.Update({ assignments = (col, expr) :: r#assignments | r })
    }

    ///
    /// Sets `col = <exprSql>` with explicit bind parameters (e.g. `setRawExpr("stock", "stock - ?", ...)`).
    ///
    pub def setRawExpr(col: String, exprSql: String, params: List[SqlValue], u: Update): Update =
        setExpr(col, Expr.raw(exprSql, params), u)

    ///
    /// Sets `col = <exprSql>` with a single `ToSql` bind parameter (e.g. `setRawExpr1("stock", "stock - ?", qty)`).
    ///
    pub def setRawExpr1(col: String, exprSql: String, v: a, u: Update): Update with ToSql[a] =
        setRawExpr(col, exprSql, ToSql.toSql(v) :: Nil, u)

    ///
    /// Sets `col = <rawSql>` with no bind parameters (e.g. `"CURRENT_TIMESTAMP"`).
    ///
    pub def setRaw(col: String, rawSql: String, u: Update): Update =
        setRawExpr(col, rawSql, Nil, u)

    // --- UPDATE ... FROM ... (SQLite 3.33+ & PostgreSQL) ---

    ///
    /// Appends a table (optionally aliased, e.g. `"pricing p"`) to `UPDATE ... FROM ...`.
    ///
    pub def fromTable(tableSpec: String, u: Update): Update = {
        let Update.Update(r) = u;
        Update.Update({ fromSources = (tableSpec, Nil) :: r#fromSources | r })
    }

    ///
    /// Appends a derived-table subquery `(<subq>) AS <alias>` to `UPDATE ... FROM ...`.
    ///
    pub def fromSubquery(subq: Query, asName: String, u: Update): Update = {
        let (sql, params) = Query.toSql(subq);
        let Update.Update(r) = u;
        Update.Update({ fromSources = ("(${sql}) AS ${asName}", params) :: r#fromSources | r })
    }

    pub def when(cond: Bool, f: Update -> Update \ ef, u: Update): Update \ ef =
        if (cond) f(u) else u

    pub def whenSome(opt: Option[a], f: (a, Update) -> Update \ ef, u: Update): Update \ ef =
        match opt {
            case Some(v) => f(v, u)
            case None    => u
        }

    // --- WHERE Predicates ---

    pub def filter(expr: Expr, u: Update): Update = {
        let Update.Update(r) = u;
        Update.Update({ wheres = expr :: r#wheres | r })
    }

    pub def whereEq(col: String, v: a, u: Update): Update with ToSql[a] =
        filter(Expr.eq(col, v), u)

    pub def whereNeq(col: String, v: a, u: Update): Update with ToSql[a] =
        filter(Expr.neq(col, v), u)

    pub def whereLt(col: String, v: a, u: Update): Update with ToSql[a] =
        filter(Expr.lt(col, v), u)

    pub def whereLte(col: String, v: a, u: Update): Update with ToSql[a] =
        filter(Expr.lte(col, v), u)

    pub def whereGt(col: String, v: a, u: Update): Update with ToSql[a] =
        filter(Expr.gt(col, v), u)

    pub def whereGte(col: String, v: a, u: Update): Update with ToSql[a] =
        filter(Expr.gte(col, v), u)

    pub def whereLike(col: String, pattern: String, u: Update): Update =
        filter(Expr.like(col, pattern), u)

    pub def whereIlike(col: String, pattern: String, u: Update): Update =
        filter(Expr.ilike(col, pattern), u)

    pub def whereBetween(col: String, low: a, high: a, u: Update): Update with ToSql[a] =
        filter(Expr.between(col, low, high), u)

    pub def whereIn(col: String, vals: List[a], u: Update): Update with ToSql[a] =
        filter(Expr.isIn(col, vals), u)

    pub def whereNotIn(col: String, vals: List[a], u: Update): Update with ToSql[a] =
        filter(Expr.notIn(col, vals), u)

    pub def whereInSubquery(col: String, subq: Query, u: Update): Update =
        filter(Expr.inSubquery(col, subq), u)

    pub def whereNotInSubquery(col: String, subq: Query, u: Update): Update =
        filter(Expr.notInSubquery(col, subq), u)

    pub def whereExists(subq: Query, u: Update): Update =
        filter(Expr.exists(subq), u)

    pub def whereNotExists(subq: Query, u: Update): Update =
        filter(Expr.notExists(subq), u)

    pub def whereNull(col: String, u: Update): Update =
        filter(Expr.isNull(col), u)

    pub def whereNotNull(col: String, u: Update): Update =
        filter(Expr.isNotNull(col), u)

    pub def whereRaw(sql: String, params: List[SqlValue], u: Update): Update =
        filter(Expr.raw(sql, params), u)

    // --- RETURNING ---

    pub def returning(cols: List[String], u: Update): Update =
        returningExprs(List.map(Expr.col, cols), u)

    pub def returningExprs(exprs: List[Expr], u: Update): Update = {
        let Update.Update(r) = u;
        Update.Update({ returning = exprs | r })
    }

    // --- Pure SQL Compilation ---

    pub def toSql(u: Update): (String, List[SqlValue]) = {
        let Update.Update(r) = u;
        let (withSql, withParams) = Cte.renderWithClause(List.reverse(r#ctes));
        let targetSql = match r#tableAlias {
            case Some(a) => "${r#table} AS ${a}"
            case None    => r#table
        };
        let (setSql, setParams) = List.reverse(r#assignments)
            |> List.map(match (c, e) -> {
                let (s, p) = Expr.toSql(e);
                Expr.raw("${c} = ${s}", p)
            })
            |> Expr.join(", ");

        let (fromSql, fromParams) = List.reverse(r#fromSources)
            |> List.map(match (s, p) -> Expr.raw(s, p))
            |> Expr.renderClause("FROM", ", ");

        let (whereSql, whereParams) = match List.reverse(r#wheres) {
            case Nil => ("", Nil)
            case ws  =>
                let (s, ps) = Expr.toSql(Expr.allOf(ws));
                (" WHERE ${s}", ps)
        };

        let (returningSql, returningParams) = Expr.renderClause("RETURNING", ", ", r#returning);

        (
            "${withSql}UPDATE ${targetSql} SET ${setSql}${fromSql}${whereSql}${returningSql}",
            List.flatten(withParams :: setParams :: fromParams :: whereParams :: returningParams :: Nil)
        )
    }

    pub def toSqlWith(dialect: Dialect, u: Update): (String, List[SqlValue]) = {
        let (sql, params) = toSql(u);
        (Dialect.formatPlaceholders(dialect, sql), params)
    }

    pub def toDebugSql(u: Update): String = {
        let (sql, params) = toSql(u);
        Dialect.toDebugSql(sql, params)
    }

    // --- Execution Helpers (`Weft.Db`) ---

    pub def execute(u: Update): Int32 \ {Db, DbError} = {
        let Update.Update(r) = u;
        if (List.isEmpty(r#assignments))
            0
        else {
            let (sql, params) = toSql(u);
            Db.execute(sql, params)
        }
    }

    ///
    /// Executes `u`, raising `DbError` if no effective `WHERE` predicate was provided
    /// (also rejecting tautologies such as `Expr.allOf(Nil)` -> `1 = 1`, preventing
    /// accidental full-table updates).
    ///
    pub def executeSafe(u: Update): Int32 \ {Db, DbError} = {
        let Update.Update(r) = u;
        if (List.isEmpty(r#wheres) or List.forAll(Expr.isTautology, r#wheres))
            DbError.raise(Kind.QueryFailed, "Refusing unfiltered UPDATE on '${r#table}': add at least one WHERE predicate or use Update.execute")
        else
            execute(u)
    }

    pub def fetchAllWith(decode: Row -> a \ ef, u: Update): List[a] \ {Db, DbError} + ef = {
        let Update.Update(r) = u;
        if (List.isEmpty(r#assignments))
            Nil
        else {
            let (sql, params) = toSql(u);
            Db.writeQueryMap(sql, params, decode)
        }
    }

    pub def fetchOneWith(decode: Row -> a \ ef, u: Update): Option[a] \ {Db, DbError} + ef = {
        let Update.Update(r) = u;
        if (List.isEmpty(r#assignments))
            None
        else {
            let (sql, params) = toSql(u);
            Db.writeQueryOneMap(sql, params, decode)
        }
    }

    pub def fetchAll(u: Update): List[a] \ {Db, DbError} with FromRow[a] =
        fetchAllWith(FromRow.fromRow, u)

    pub def fetchOne(u: Update): Option[a] \ {Db, DbError} with FromRow[a] =
        fetchOneWith(FromRow.fromRow, u)

}
