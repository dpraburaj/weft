pub mod Weft.Sql {
    use Weft.Sql.Case
    use Weft.Sql.Cte
    use Weft.Sql.Delete
    use Weft.Sql.Expr
    use Weft.Sql.Func
    use Weft.Sql.Insert
    use Weft.Sql.Query
    use Weft.Sql.Schema
    use Weft.Sql.Schema.IndexDef
    use Weft.Sql.Schema.TableDef
    use Weft.Sql.Update
    use Weft.Sql.Window
    use Weft.Sql.Window.WindowSpec
    use Weft.SqlValue
    use Weft.ToSql

    ///
    /// SQLAlchemy-Core-grade, pure, composable SQL expression, query, DML & DDL builder (`Weft.Sql.*`):
    ///
    /// - Expression & Function Layer:
    ///   - `Weft.Sql.Expr` (scalar/column/literal/arithmetic/string/JSON/CAST/tuple-IN/subquery/EXISTS/logical expressions)
    ///   - `Weft.Sql.Case` (searched & simple `CASE WHEN ... THEN ... ELSE ... END`)
    ///   - `Weft.Sql.Func` (`COUNT`/`SUM`/`AVG`/`MIN`/`MAX`, `FILTER (WHERE ...)`, `COALESCE`, string/math/date/JSON funcs)
    ///   - `Weft.Sql.Window` (`ROW_NUMBER`, `RANK`, `DENSE_RANK`, `LAG`, `LEAD`, `FIRST_VALUE`, `OVER (PARTITION BY ... ORDER BY ... ROWS/RANGE BETWEEN ...)`)
    ///   - `Weft.Sql.Cte` (`WITH` & `WITH RECURSIVE` CTEs with optional materialization hints)
    /// - Query & DML Layer:
    ///   - `Weft.Sql.Query` (CTEs, derived tables, expression projections, `DISTINCT ON`, parameterized/subquery/LATERAL joins, `GROUP BY`/`ROLLUP`/`CUBE`, `WINDOW`, `UNION`/`INTERSECT`/`EXCEPT`, `NULLS FIRST`/`LAST`, row locking, scalar fetches, offset & keyset pagination)
    ///   - `Weft.Sql.Insert` (single/batch/`INSERT ... SELECT`, CTEs, full `ON CONFLICT` upserts with expressions & partial-index predicates, `RETURNING`)
    ///   - `Weft.Sql.Update` (CTEs, `Expr` assignments, `UPDATE ... FROM ...`, subquery predicates, `RETURNING`, `executeSafe`)
    ///   - `Weft.Sql.Delete` (CTEs, `DELETE ... USING ...`, subquery predicates, `RETURNING`, `executeSafe`)
    /// - Typed Schema, Dialect & DDL Layer:
    ///   - `Weft.Sql.Col[t]` & `Weft.Sql.Table[a]` (compile-time typed column/table descriptors)
    ///   - `Weft.Sql.Dialect` (`Standard`, `Sqlite`, `Postgres` `$1` placeholders, `quoteIdent`, `toDebugSql`, `SqlType`)
    ///   - `Weft.Sql.Schema` (dialect-aware `CREATE TABLE`, `ALTER TABLE`, `CREATE [UNIQUE] INDEX` + reversible `Weft.Migration` bridge)
    ///
    /// Security note: Values are always bound via parameterized `?` / `$N` placeholders,
    /// while table, column, and alias strings are treated as trusted static SQL identifiers
    /// (allowing qualified names and expressions such as `p.id` or `COUNT(*)`). Never pass
    /// untrusted user input as a table, column, or alias name; use `Query.orderByWhitelisted`
    /// for dynamic sort keys and `Dialect.quoteIdent` / `Expr.quotedCol` when quoting reserved
    /// or mixed-case identifiers.
    ///

    pub def selectFrom(tableName: String): Query    = Query.table(tableName)
    pub def selectExprs(exprs: List[Expr]): Query   = Query.selectExprs(exprs)
    pub def insertInto(tableName: String): Insert   = Insert.table(tableName)
    pub def insertFromSelect(tableName: String, cols: List[String], q: Query): Insert =
        Insert.fromSelect(tableName, cols, q)
    pub def updateTable(tableName: String): Update  = Update.table(tableName)
    pub def deleteFrom(tableName: String): Delete   = Delete.table(tableName)

    pub def col(name: String): Expr                 = Expr.col(name)
    pub def lit(v: a): Expr with ToSql[a]           = Expr.lit(v)
    pub def raw(sql: String, params: List[SqlValue]): Expr = Expr.raw(sql, params)
    pub def countAll(): Expr                        = Func.countAll()
    pub def case_(): Case                           = Case.searched()
    pub def caseOf(subject: Expr): Case             = Case.of_(subject)
    pub def windowSpec(): WindowSpec                = Window.spec()
    pub def cte(name: String, q: Query): Cte        = Cte.make(name, q)
    pub def recursiveCte(name: String, cols: List[String], baseQ: Query, recQ: Query): Cte =
        Cte.recursive(name, cols, baseQ, recQ)

    pub def createTable(name: String): TableDef     = Schema.createTable(name)
    pub def createIndex(name: String, table: String, cols: List[String]): IndexDef =
        Schema.createIndex(name, table, cols)

}
