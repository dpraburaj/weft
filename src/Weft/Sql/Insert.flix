pub mod Weft.Sql.Insert {
    use Weft.Db
    use Weft.DbError
    use Weft.FromRow
    use Weft.Row
    use Weft.Sql.Cte
    use Weft.Sql.Dialect
    use Weft.Sql.Expr
    use Weft.Sql.Insert
    use Weft.Sql.Query
    use Weft.SqlValue
    use Weft.ToSql

    ///
    /// Immutable parameterized `INSERT`, batch `INSERT`, `INSERT ... SELECT`, CTE `WITH ... INSERT`,
    /// and full `ON CONFLICT` (`UPSERT` with expression assignments & partial-index predicates) builder.
    ///
    pub enum Insert {
        case Insert({
            ctes       = List[Cte],
            table      = String,
            singleCols = List[(String, Expr)],
            batchCols  = List[String],
            batchRows  = List[List[SqlValue]],
            selectSrc  = Option[(List[String], String, List[SqlValue])],
            conflict   = Option[ConflictAction],
            returning  = List[Expr]
        })
    }

    enum ConflictAction {
        case DoNothing(List[String], Option[Expr])
        case DoUpdate(List[String], Option[Expr], List[(String, Expr)], Option[Expr])
    }

    ///
    /// Starts a single-row key-value `INSERT INTO <tableName>`.
    ///
    pub def table(tableName: String): Insert =
        Insert.Insert({
            ctes       = Nil,
            table      = tableName,
            singleCols = Nil,
            batchCols  = Nil,
            batchRows  = Nil,
            selectSrc  = None,
            conflict   = None,
            returning  = Nil
        })

    ///
    /// Starts a multi-row batch `INSERT INTO <tableName> (<cols>) VALUES ...`.
    /// Add rows with `Insert.addRow`.
    ///
    pub def batch(tableName: String, cols: List[String]): Insert = {
        let Insert.Insert(r) = table(tableName);
        Insert.Insert({ batchCols = cols | r })
    }

    ///
    /// Starts an `INSERT INTO <tableName> [(<cols>)] SELECT ...` statement from a `Query`.
    /// Pass `Nil` for `cols` to omit the column list.
    ///
    pub def fromSelect(tableName: String, cols: List[String], srcQuery: Query): Insert = {
        let (sql, params) = Query.toSql(srcQuery);
        let Insert.Insert(r) = table(tableName);
        Insert.Insert({ selectSrc = Some((cols, sql, params)) | r })
    }

    // --- CTEs (`WITH ... INSERT ...`) ---

    pub def withCteDef(cte: Cte, ins: Insert): Insert = {
        let Insert.Insert(r) = ins;
        Insert.Insert({ ctes = cte :: r#ctes | r })
    }

    pub def withCte(name: String, subq: Query, ins: Insert): Insert =
        withCteDef(Cte.make(name, subq), ins)

    // --- Values & Expressions ---

    ///
    /// Sets column `col` to `ToSql.toSql(v)` on a single-row insert.
    ///
    pub def set(col: String, v: a, ins: Insert): Insert with ToSql[a] =
        setExpr(col, Expr.lit(v), ins)

    ///
    /// Sets column `col` to a composable `Weft.Sql.Expr` (preserving all bind parameters).
    ///
    pub def setExpr(col: String, expr: Expr, ins: Insert): Insert = {
        let Insert.Insert(r) = ins;
        Insert.Insert({ singleCols = (col, expr) :: r#singleCols | r })
    }

    ///
    /// Sets column `col` to a raw SQL expression (e.g. `"CURRENT_TIMESTAMP"` or `"'paid'"`).
    ///
    pub def setRaw(col: String, sqlExpr: String, ins: Insert): Insert =
        setExpr(col, Expr.raw(sqlExpr, Nil), ins)

    pub def when(cond: Bool, f: Insert -> Insert \ ef, ins: Insert): Insert \ ef =
        if (cond) f(ins) else ins

    pub def whenSome(opt: Option[a], f: (a, Insert) -> Insert \ ef, ins: Insert): Insert \ ef =
        match opt {
            case Some(v) => f(v, ins)
            case None    => ins
        }

    ///
    /// Appends a row of values to a batch insert created with `Insert.batch`.
    ///
    pub def addRow(values: List[SqlValue], ins: Insert): Insert = {
        let Insert.Insert(r) = ins;
        Insert.Insert({ batchRows = values :: r#batchRows | r })
    }

    // --- ON CONFLICT (UPSERT) ---

    ///
    /// Appends `ON CONFLICT (<conflictCols>) DO NOTHING` (or `ON CONFLICT DO NOTHING` if empty).
    ///
    pub def onConflictDoNothing(conflictCols: List[String], ins: Insert): Insert = {
        let Insert.Insert(r) = ins;
        Insert.Insert({ conflict = Some(ConflictAction.DoNothing(conflictCols, None)) | r })
    }

    ///
    /// Appends `ON CONFLICT (<conflictCols>) WHERE <targetWhere> DO NOTHING` (partial unique index).
    ///
    pub def onConflictDoNothingWhere(conflictCols: List[String], targetWhere: Expr, ins: Insert): Insert = {
        let Insert.Insert(r) = ins;
        Insert.Insert({ conflict = Some(ConflictAction.DoNothing(conflictCols, Some(targetWhere))) | r })
    }

    ///
    /// Appends `ON CONFLICT (<conflictCols>) DO UPDATE SET col = excluded.col, ...`.
    ///
    pub def onConflictDoUpdate(
        conflictCols: List[String],
        updateCols: List[String],
        ins: Insert
    ): Insert = {
        let assigns = List.map(c -> (c, Expr.excluded(c)), updateCols);
        onConflictDoUpdateExprs(conflictCols, assigns, ins)
    }

    ///
    /// Appends `ON CONFLICT (<conflictCols>) DO UPDATE SET ... WHERE <whereExpr>`.
    ///
    pub def onConflictDoUpdateWhere(
        conflictCols: List[String],
        updateCols: List[String],
        whereExpr: Expr,
        ins: Insert
    ): Insert = {
        let assigns = List.map(c -> (c, Expr.excluded(c)), updateCols);
        onConflictDoUpdateWhereExprs(conflictCols, None, assigns, Some(whereExpr), ins)
    }

    ///
    /// Appends `ON CONFLICT (<conflictCols>) DO UPDATE SET col1 = <expr1>, ...`
    /// supporting arbitrary SQL expressions (e.g. `Expr.add(Expr.col("stock"), Expr.excluded("stock"))`).
    ///
    pub def onConflictDoUpdateExprs(
        conflictCols: List[String],
        assignments: List[(String, Expr)],
        ins: Insert
    ): Insert =
        onConflictDoUpdateWhereExprs(conflictCols, None, assignments, None, ins)

    ///
    /// Full SQLAlchemy-grade upsert supporting both partial-index `targetWhere`
    /// (`ON CONFLICT (...) WHERE <targetWhere>`) and conditional `updateWhere`
    /// (`DO UPDATE SET ... WHERE <updateWhere>`) with custom `Expr` assignments.
    ///
    pub def onConflictDoUpdateWhereExprs(
        conflictCols: List[String],
        targetWhere: Option[Expr],
        assignments: List[(String, Expr)],
        updateWhere: Option[Expr],
        ins: Insert
    ): Insert = {
        let Insert.Insert(r) = ins;
        Insert.Insert({
            conflict = Some(ConflictAction.DoUpdate(conflictCols, targetWhere, assignments, updateWhere))
            | r
        })
    }

    // --- RETURNING ---

    ///
    /// Appends a `RETURNING <cols>` clause (supported by SQLite 3.35+ and PostgreSQL).
    ///
    pub def returning(cols: List[String], ins: Insert): Insert =
        returningExprs(List.map(Expr.col, cols), ins)

    ///
    /// Appends a `RETURNING <exprs>` clause with composable `Expr` projections.
    ///
    pub def returningExprs(exprs: List[Expr], ins: Insert): Insert = {
        let Insert.Insert(r) = ins;
        Insert.Insert({ returning = exprs | r })
    }

    // --- Pure SQL Compilation ---

    ///
    /// Compiles `ins` into `(sqlString, orderedParams)`.
    ///
    pub def toSql(ins: Insert): (String, List[SqlValue]) = {
        let Insert.Insert(r) = ins;
        let (withSql, withParams) = Cte.renderWithClause(List.reverse(r#ctes));

        let (baseSql, baseParams) = match r#selectSrc {
            case Some((cols, selSql, selParams)) =>
                let colsClause = if (List.isEmpty(cols))
                    ""
                else
                    " (" + String.intercalate(", ", cols) + ")";
                ("INSERT INTO ${r#table}${colsClause} ${selSql}", selParams)
            case None =>
                if (not List.isEmpty(r#batchCols)) {
                    let colsStr = String.intercalate(", ", r#batchCols);
                    let rows = List.reverse(r#batchRows);
                    let placeholders = List.repeat(List.length(r#batchCols), "?") |> String.intercalate(", ");
                    let rowTuple = "(${placeholders})";
                    let valuesSql = List.repeat(List.length(rows), rowTuple) |> String.intercalate(", ");
                    let flatParams = List.flatten(rows);
                    ("INSERT INTO ${r#table} (${colsStr}) VALUES ${valuesSql}", flatParams)
                } else {
                    let entries = List.reverse(r#singleCols);
                    if (List.isEmpty(entries)) {
                        ("INSERT INTO ${r#table} DEFAULT VALUES", Nil)
                    } else {
                        let colsStr = entries |> List.map(fst) |> String.intercalate(", ");
                        let valsStr = entries |> List.map(match (_, e) -> fst(Expr.toSql(e))) |> String.intercalate(", ");
                        let params = List.flatMap(match (_, e) -> snd(Expr.toSql(e)), entries);
                        ("INSERT INTO ${r#table} (${colsStr}) VALUES (${valsStr})", params)
                    }
                }
        };

        let (conflictSql, conflictParams) = match r#conflict {
            case None => ("", Nil)
            case Some(ConflictAction.DoNothing(cols, targetWhereOpt)) =>
                let targetSql = if (List.isEmpty(cols))
                    ""
                else
                    " (" + String.intercalate(", ", cols) + ")";
                let (twSql, twParams) = match targetWhereOpt {
                    case None => ("", Nil)
                    case Some(we) =>
                        let (s, p) = Expr.toSql(we);
                        (" WHERE ${s}", p)
                };
                (" ON CONFLICT${targetSql}${twSql} DO NOTHING", twParams)
            case Some(ConflictAction.DoUpdate(conflictCols, targetWhereOpt, assigns, updateWhereOpt)) =>
                let target = String.intercalate(", ", conflictCols);
                let (twSql, twParams) = match targetWhereOpt {
                    case None => ("", Nil)
                    case Some(we) =>
                        let (s, p) = Expr.toSql(we);
                        (" WHERE ${s}", p)
                };
                let sets = assigns
                    |> List.map(match (c, e) -> "${c} = ${fst(Expr.toSql(e))}")
                    |> String.intercalate(", ");
                let setParams = List.flatMap(match (_, e) -> snd(Expr.toSql(e)), assigns);
                let (uwSql, uwParams) = match updateWhereOpt {
                    case None => ("", Nil)
                    case Some(wExpr) =>
                        let (wSql, wParams) = Expr.toSql(wExpr);
                        (" WHERE ${wSql}", wParams)
                };
                (
                    " ON CONFLICT (${target})${twSql} DO UPDATE SET ${sets}${uwSql}",
                    List.flatten(twParams :: setParams :: uwParams :: Nil)
                )
        };

        let (returningSql, returningParams) = if (List.isEmpty(r#returning)) {
            ("", Nil)
        } else {
            let s = r#returning |> List.map(e -> fst(Expr.toSql(e))) |> String.intercalate(", ");
            let ps = List.flatMap(e -> snd(Expr.toSql(e)), r#returning);
            (" RETURNING ${s}", ps)
        };

        (
            "${withSql}${baseSql}${conflictSql}${returningSql}",
            List.flatten(withParams :: baseParams :: conflictParams :: returningParams :: Nil)
        )
    }

    pub def toSqlWith(dialect: Dialect, ins: Insert): (String, List[SqlValue]) = {
        let (sql, params) = toSql(ins);
        (Dialect.formatPlaceholders(dialect, sql), params)
    }

    pub def toDebugSql(ins: Insert): String = {
        let (sql, params) = toSql(ins);
        Dialect.toDebugSql(sql, params)
    }

    // --- Execution Helpers (`Weft.Db`) ---

    pub def execute(ins: Insert): Int32 \ {Db, DbError} = {
        let Insert.Insert(r) = ins;
        if (not List.isEmpty(r#batchCols) and List.isEmpty(r#batchRows))
            0
        else {
            let (sql, params) = toSql(ins);
            Db.execute(sql, params)
        }
    }

    pub def insertAndGetId(ins: Insert): Int64 \ {Db, DbError} = {
        let (sql, params) = toSql(ins);
        Db.insertAndGetId(sql, params)
    }

    pub def fetchAllWith(decode: Row -> a \ ef, ins: Insert): List[a] \ {Db, DbError} + ef = {
        let (sql, params) = toSql(ins);
        Db.queryMap(sql, params, decode)
    }

    pub def fetchOneWith(decode: Row -> a \ ef, ins: Insert): Option[a] \ {Db, DbError} + ef = {
        let (sql, params) = toSql(ins);
        Db.queryOneMap(sql, params, decode)
    }

    pub def fetchOne(ins: Insert): Option[a] \ {Db, DbError} with FromRow[a] =
        fetchOneWith(FromRow.fromRow, ins)

    pub def fetchAll(ins: Insert): List[a] \ {Db, DbError} with FromRow[a] =
        fetchAllWith(FromRow.fromRow, ins)

}
