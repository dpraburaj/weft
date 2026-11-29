pub mod Weft.Sql.Update {
    use Weft.Db
    use Weft.DbError
    use Weft.FromRow
    use Weft.Row
    use Weft.Sql.Expr
    use Weft.Sql.Update
    use Weft.SqlValue
    use Weft.ToSql

    ///
    /// Immutable parameterized `UPDATE` builder supporting typed `SET` assignments,
    /// expression updates (e.g. `stock = stock - ?`), composable `WHERE` predicates,
    /// and `RETURNING` projections.
    ///
    pub enum Update {
        case Update({
            table       = String,
            assignments = List[(String, String, List[SqlValue])],
            wheres      = List[Expr],
            returning   = List[String]
        })
    }

    pub def table(tableName: String): Update =
        Update.Update({
            table       = tableName,
            assignments = Nil,
            wheres      = Nil,
            returning   = Nil
        })

    ///
    /// Sets `col = ?` bound to `ToSql.toSql(v)`.
    ///
    pub def set(col: String, v: a, u: Update): Update with ToSql[a] =
        let Update.Update(r) = u;
        Update.Update({ assignments = (col, "?", ToSql.toSql(v) :: Nil) :: r#assignments | r })

    ///
    /// Sets `col = <exprSql>` with explicit bind parameters (e.g. `setExpr("stock", "stock - ?", ...)`).
    ///
    pub def setExpr(col: String, exprSql: String, params: List[SqlValue], u: Update): Update =
        let Update.Update(r) = u;
        Update.Update({ assignments = (col, exprSql, params) :: r#assignments | r })

    ///
    /// Sets `col = <exprSql>` with a single `ToSql` bind parameter (e.g. `setExpr1("stock", "stock - ?", qty)`).
    ///
    pub def setExpr1(col: String, exprSql: String, v: a, u: Update): Update with ToSql[a] =
        setExpr(col, exprSql, ToSql.toSql(v) :: Nil, u)

    ///
    /// Sets `col = <rawSql>` with no bind parameters (e.g. `"CURRENT_TIMESTAMP"`).
    ///
    pub def setRaw(col: String, rawSql: String, u: Update): Update =
        setExpr(col, rawSql, Nil, u)

    pub def when(cond: Bool, f: Update -> Update \ ef, u: Update): Update \ ef =
        if (cond) f(u) else u

    pub def whenSome(opt: Option[a], f: (a, Update) -> Update \ ef, u: Update): Update \ ef =
        match opt {
            case Some(v) => f(v, u)
            case None    => u
        }

    // --- WHERE Predicates ---

    pub def filter(expr: Expr, u: Update): Update =
        let Update.Update(r) = u;
        Update.Update({ wheres = expr :: r#wheres | r })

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

    pub def whereIn(col: String, vals: List[a], u: Update): Update with ToSql[a] =
        filter(Expr.isIn(col, vals), u)

    pub def whereNull(col: String, u: Update): Update =
        filter(Expr.isNull(col), u)

    pub def whereNotNull(col: String, u: Update): Update =
        filter(Expr.isNotNull(col), u)

    pub def whereRaw(sql: String, params: List[SqlValue], u: Update): Update =
        filter(Expr.raw(sql, params), u)

    pub def returning(cols: List[String], u: Update): Update =
        let Update.Update(r) = u;
        Update.Update({ returning = cols | r })

    // --- Pure SQL Compilation ---

    pub def toSql(u: Update): (String, List[SqlValue]) = {
        let Update.Update(r) = u;
        let orderedSets = List.reverse(r#assignments);
        let setSql = orderedSets
            |> List.map(match (c, exprSql, _) -> "${c} = ${exprSql}")
            |> String.intercalate(", ");
        let setParams = orderedSets |> List.flatMap(match (_, _, ps) -> ps);
        let (whereSql, whereParams) = match List.reverse(r#wheres) {
            case Nil => ("", Nil)
            case ws  =>
                let (s, ps) = Expr.toSql(Expr.allOf(ws));
                (" WHERE ${s}", ps)
        };
        let returningSql = if (List.isEmpty(r#returning))
            ""
        else
            " RETURNING " + String.intercalate(", ", r#returning);
        ("UPDATE ${r#table} SET ${setSql}${whereSql}${returningSql}", List.append(setParams, whereParams))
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

    pub def fetchAllWith(decode: Row -> a \ ef, u: Update): List[a] \ {Db, DbError} + ef = {
        let (sql, params) = toSql(u);
        Db.queryMap(sql, params, decode)
    }

    pub def fetchOneWith(decode: Row -> a \ ef, u: Update): Option[a] \ {Db, DbError} + ef = {
        let (sql, params) = toSql(u);
        Db.queryOneMap(sql, params, decode)
    }

    pub def fetchAll(u: Update): List[a] \ {Db, DbError} with FromRow[a] =
        fetchAllWith(FromRow.fromRow, u)

    pub def fetchOne(u: Update): Option[a] \ {Db, DbError} with FromRow[a] =
        fetchOneWith(FromRow.fromRow, u)

}
