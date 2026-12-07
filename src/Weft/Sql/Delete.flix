pub mod Weft.Sql.Delete {
    use Weft.Db
    use Weft.DbError
    use Weft.DbErrorKind
    use Weft.FromRow
    use Weft.Row
    use Weft.Sql.Cte
    use Weft.Sql.Dialect
    use Weft.Sql.Delete
    use Weft.Sql.Expr
    use Weft.Sql.Query
    use Weft.SqlValue
    use Weft.ToSql

    ///
    /// Immutable parameterized `DELETE` builder supporting CTEs (`WITH ... DELETE`),
    /// table aliases, `USING` multi-table deletes (PostgreSQL), subquery `WHERE` predicates,
    /// `RETURNING`, and safe guarded execution (`executeSafe`).
    ///
    pub enum Delete {
        case Delete({
            ctes         = List[Cte],
            table        = String,
            tableAlias   = Option[String],
            usingSources = List[(String, List[SqlValue])],
            wheres       = List[Expr],
            returning    = List[Expr]
        })
    }

    pub def table(tableName: String): Delete =
        Delete.Delete({
            ctes         = Nil,
            table        = tableName,
            tableAlias   = None,
            usingSources = Nil,
            wheres       = Nil,
            returning    = Nil
        })

    pub def tableAs(tableName: String, asName: String): Delete = {
        let Delete.Delete(r) = table(tableName);
        Delete.Delete({ tableAlias = Some(asName) | r })
    }

    // --- CTEs (`WITH ... DELETE ...`) ---

    pub def withCteDef(cte: Cte, d: Delete): Delete = {
        let Delete.Delete(r) = d;
        Delete.Delete({ ctes = cte :: r#ctes | r })
    }

    pub def withCte(name: String, subq: Query, d: Delete): Delete =
        withCteDef(Cte.make(name, subq), d)

    // --- DELETE FROM ... USING ... (PostgreSQL) ---

    pub def usingTable(tableSpec: String, d: Delete): Delete = {
        let Delete.Delete(r) = d;
        Delete.Delete({ usingSources = (tableSpec, Nil) :: r#usingSources | r })
    }

    pub def usingSubquery(subq: Query, asName: String, d: Delete): Delete = {
        let (sql, params) = Query.toSql(subq);
        let Delete.Delete(r) = d;
        Delete.Delete({ usingSources = ("(${sql}) AS ${asName}", params) :: r#usingSources | r })
    }

    // --- WHERE Predicates ---

    pub def filter(expr: Expr, d: Delete): Delete = {
        let Delete.Delete(r) = d;
        Delete.Delete({ wheres = expr :: r#wheres | r })
    }

    pub def whereEq(col: String, v: a, d: Delete): Delete with ToSql[a] =
        filter(Expr.eq(col, v), d)

    pub def whereNeq(col: String, v: a, d: Delete): Delete with ToSql[a] =
        filter(Expr.neq(col, v), d)

    pub def whereLt(col: String, v: a, d: Delete): Delete with ToSql[a] =
        filter(Expr.lt(col, v), d)

    pub def whereLte(col: String, v: a, d: Delete): Delete with ToSql[a] =
        filter(Expr.lte(col, v), d)

    pub def whereGt(col: String, v: a, d: Delete): Delete with ToSql[a] =
        filter(Expr.gt(col, v), d)

    pub def whereGte(col: String, v: a, d: Delete): Delete with ToSql[a] =
        filter(Expr.gte(col, v), d)

    pub def whereLike(col: String, pattern: String, d: Delete): Delete =
        filter(Expr.like(col, pattern), d)

    pub def whereIlike(col: String, pattern: String, d: Delete): Delete =
        filter(Expr.ilike(col, pattern), d)

    pub def whereBetween(col: String, low: a, high: a, d: Delete): Delete with ToSql[a] =
        filter(Expr.between(col, low, high), d)

    pub def whereIn(col: String, vals: List[a], d: Delete): Delete with ToSql[a] =
        filter(Expr.isIn(col, vals), d)

    pub def whereNotIn(col: String, vals: List[a], d: Delete): Delete with ToSql[a] =
        filter(Expr.notIn(col, vals), d)

    pub def whereInSubquery(col: String, subq: Query, d: Delete): Delete =
        filter(Expr.inSubquery(col, subq), d)

    pub def whereNotInSubquery(col: String, subq: Query, d: Delete): Delete =
        filter(Expr.notInSubquery(col, subq), d)

    pub def whereExists(subq: Query, d: Delete): Delete =
        filter(Expr.exists(subq), d)

    pub def whereNotExists(subq: Query, d: Delete): Delete =
        filter(Expr.notExists(subq), d)

    pub def whereNull(col: String, d: Delete): Delete =
        filter(Expr.isNull(col), d)

    pub def whereNotNull(col: String, d: Delete): Delete =
        filter(Expr.isNotNull(col), d)

    pub def whereRaw(sql: String, params: List[SqlValue], d: Delete): Delete =
        filter(Expr.raw(sql, params), d)

    pub def when(cond: Bool, f: Delete -> Delete \ ef, d: Delete): Delete \ ef =
        if (cond) f(d) else d

    pub def whenSome(opt: Option[a], f: (a, Delete) -> Delete \ ef, d: Delete): Delete \ ef =
        match opt {
            case Some(v) => f(v, d)
            case None    => d
        }

    // --- RETURNING ---

    pub def returning(cols: List[String], d: Delete): Delete =
        returningExprs(List.map(Expr.col, cols), d)

    pub def returningExprs(exprs: List[Expr], d: Delete): Delete = {
        let Delete.Delete(r) = d;
        Delete.Delete({ returning = exprs | r })
    }

    // --- Pure SQL Compilation ---

    pub def toSql(d: Delete): (String, List[SqlValue]) = {
        let Delete.Delete(r) = d;
        let (withSql, withParams) = Cte.renderWithClause(List.reverse(r#ctes));
        let targetSql = match r#tableAlias {
            case Some(a) => "${r#table} AS ${a}"
            case None    => r#table
        };
        let (usingSql, usingParams) = match List.reverse(r#usingSources) {
            case Nil => ("", Nil)
            case us =>
                let s = us |> List.map(fst) |> String.intercalate(", ");
                let ps = List.flatMap(snd, us);
                (" USING ${s}", ps)
        };
        let (whereSql, whereParams) = match List.reverse(r#wheres) {
            case Nil => ("", Nil)
            case ws  =>
                let (s, ps) = Expr.toSql(Expr.allOf(ws));
                (" WHERE ${s}", ps)
        };
        let (returningSql, returningParams) = if (List.isEmpty(r#returning)) {
            ("", Nil)
        } else {
            let s = r#returning |> List.map(e -> fst(Expr.toSql(e))) |> String.intercalate(", ");
            let ps = List.flatMap(e -> snd(Expr.toSql(e)), r#returning);
            (" RETURNING ${s}", ps)
        };
        (
            "${withSql}DELETE FROM ${targetSql}${usingSql}${whereSql}${returningSql}",
            List.flatten(withParams :: usingParams :: whereParams :: returningParams :: Nil)
        )
    }

    pub def toSqlWith(dialect: Dialect, d: Delete): (String, List[SqlValue]) = {
        let (sql, params) = toSql(d);
        (Dialect.formatPlaceholders(dialect, sql), params)
    }

    pub def toDebugSql(d: Delete): String = {
        let (sql, params) = toSql(d);
        Dialect.toDebugSql(sql, params)
    }

    // --- Execution Helpers (`Weft.Db`) ---

    pub def execute(d: Delete): Int32 \ {Db, DbError} = {
        let (sql, params) = toSql(d);
        Db.execute(sql, params)
    }

    ///
    /// Executes `d`, raising `DbError` if no `WHERE` predicate was provided (preventing
    /// accidental full-table deletes).
    ///
    pub def executeSafe(d: Delete): Int32 \ {Db, DbError} = {
        let Delete.Delete(r) = d;
        if (List.isEmpty(r#wheres))
            DbError.raise(DbErrorKind.QueryFailed, "Refusing unfiltered DELETE on '${r#table}': add at least one WHERE predicate or use Delete.execute")
        else
            execute(d)
    }

    pub def fetchAllWith(decode: Row -> a \ ef, d: Delete): List[a] \ {Db, DbError} + ef = {
        let (sql, params) = toSql(d);
        Db.queryMap(sql, params, decode)
    }

    pub def fetchOneWith(decode: Row -> a \ ef, d: Delete): Option[a] \ {Db, DbError} + ef = {
        let (sql, params) = toSql(d);
        Db.queryOneMap(sql, params, decode)
    }

    pub def fetchAll(d: Delete): List[a] \ {Db, DbError} with FromRow[a] =
        fetchAllWith(FromRow.fromRow, d)

    pub def fetchOne(d: Delete): Option[a] \ {Db, DbError} with FromRow[a] =
        fetchOneWith(FromRow.fromRow, d)

}
