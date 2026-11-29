pub mod Weft.Sql.Delete {
    use Weft.Db
    use Weft.DbError
    use Weft.FromRow
    use Weft.Row
    use Weft.Sql.Delete
    use Weft.Sql.Expr
    use Weft.SqlValue
    use Weft.ToSql

    ///
    /// Immutable parameterized `DELETE` builder with composable `WHERE` predicates
    /// and optional `RETURNING` projections.
    ///
    pub enum Delete {
        case Delete({
            table     = String,
            wheres    = List[Expr],
            returning = List[String]
        })
    }

    pub def table(tableName: String): Delete =
        Delete.Delete({
            table     = tableName,
            wheres    = Nil,
            returning = Nil
        })

    pub def filter(expr: Expr, d: Delete): Delete =
        let Delete.Delete(r) = d;
        Delete.Delete({ wheres = expr :: r#wheres | r })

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

    pub def whereIn(col: String, vals: List[a], d: Delete): Delete with ToSql[a] =
        filter(Expr.isIn(col, vals), d)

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

    pub def returning(cols: List[String], d: Delete): Delete =
        let Delete.Delete(r) = d;
        Delete.Delete({ returning = cols | r })

    // --- Pure SQL Compilation ---

    pub def toSql(d: Delete): (String, List[SqlValue]) = {
        let Delete.Delete(r) = d;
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
        ("DELETE FROM ${r#table}${whereSql}${returningSql}", whereParams)
    }

    // --- Execution Helpers (`Weft.Db`) ---

    pub def execute(d: Delete): Int32 \ {Db, DbError} = {
        let (sql, params) = toSql(d);
        Db.execute(sql, params)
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
