pub mod Weft.Sql.Insert {
    use Weft.Db
    use Weft.DbError
    use Weft.FromRow
    use Weft.Row
    use Weft.Sql.Expr
    use Weft.Sql.Insert
    use Weft.SqlValue
    use Weft.ToSql

    ///
    /// Immutable parameterized `INSERT` / batch `INSERT` / `UPSERT` (`ON CONFLICT`) builder.
    /// Keeps column names and values paired so positional `?` placeholders can never drift.
    ///
    pub enum Insert {
        case Insert({
            table      = String,
            singleCols = List[(String, Option[SqlValue], Option[String])],
            batchCols  = List[String],
            batchRows  = List[List[SqlValue]],
            conflict   = Option[ConflictAction],
            returning  = List[String]
        })
    }

    enum ConflictAction {
        case DoNothing(List[String])
        case DoUpdate(List[String], List[String], Option[Expr])
    }

    ///
    /// Starts a single-row key-value `INSERT INTO <tableName>`.
    ///
    pub def table(tableName: String): Insert =
        Insert.Insert({
            table      = tableName,
            singleCols = Nil,
            batchCols  = Nil,
            batchRows  = Nil,
            conflict   = None,
            returning  = Nil
        })

    ///
    /// Starts a multi-row batch `INSERT INTO <tableName> (<cols>) VALUES ...`.
    /// Add rows with `Insert.addRow`.
    ///
    pub def batch(tableName: String, cols: List[String]): Insert =
        Insert.Insert({
            table      = tableName,
            singleCols = Nil,
            batchCols  = cols,
            batchRows  = Nil,
            conflict   = None,
            returning  = Nil
        })

    ///
    /// Sets column `col` to `ToSql.toSql(v)` on a single-row insert.
    ///
    pub def set(col: String, v: a, ins: Insert): Insert with ToSql[a] =
        let Insert.Insert(r) = ins;
        Insert.Insert({ singleCols = (col, Some(ToSql.toSql(v)), None) :: r#singleCols | r })

    ///
    /// Sets column `col` to a raw SQL expression (e.g. `"CURRENT_TIMESTAMP"` or `"'paid'"`).
    ///
    pub def setRaw(col: String, sqlExpr: String, ins: Insert): Insert =
        let Insert.Insert(r) = ins;
        Insert.Insert({ singleCols = (col, None, Some(sqlExpr)) :: r#singleCols | r })

    ///
    /// Conditionally applies `f` to `ins` when `cond` is `true`.
    ///
    pub def when(cond: Bool, f: Insert -> Insert \ ef, ins: Insert): Insert \ ef =
        if (cond) f(ins) else ins

    ///
    /// Conditionally applies `f(v, ins)` when `opt` is `Some(v)`.
    ///
    pub def whenSome(opt: Option[a], f: (a, Insert) -> Insert \ ef, ins: Insert): Insert \ ef =
        match opt {
            case Some(v) => f(v, ins)
            case None    => ins
        }

    ///
    /// Appends a row of values to a batch insert created with `Insert.intoColumns`.
    ///
    pub def addRow(values: List[SqlValue], ins: Insert): Insert =
        let Insert.Insert(r) = ins;
        Insert.Insert({ batchRows = values :: r#batchRows | r })

    ///
    /// Appends `ON CONFLICT (<conflictCols>) DO NOTHING` (or `ON CONFLICT DO NOTHING` if empty).
    ///
    pub def onConflictDoNothing(conflictCols: List[String], ins: Insert): Insert =
        let Insert.Insert(r) = ins;
        Insert.Insert({ conflict = Some(ConflictAction.DoNothing(conflictCols)) | r })

    ///
    /// Appends `ON CONFLICT (<conflictCols>) DO UPDATE SET col = excluded.col, ...`.
    ///
    pub def onConflictDoUpdate(
        conflictCols: List[String],
        updateCols: List[String],
        ins: Insert
    ): Insert =
        let Insert.Insert(r) = ins;
        Insert.Insert({ conflict = Some(ConflictAction.DoUpdate(conflictCols, updateCols, None)) | r })

    ///
    /// Appends `ON CONFLICT (<conflictCols>) DO UPDATE SET ... WHERE <whereExpr>`.
    ///
    pub def onConflictDoUpdateWhere(
        conflictCols: List[String],
        updateCols: List[String],
        whereExpr: Expr,
        ins: Insert
    ): Insert =
        let Insert.Insert(r) = ins;
        Insert.Insert({ conflict = Some(ConflictAction.DoUpdate(conflictCols, updateCols, Some(whereExpr))) | r })

    ///
    /// Appends a `RETURNING <cols>` clause (supported by SQLite 3.35+ and PostgreSQL).
    ///
    pub def returning(cols: List[String], ins: Insert): Insert =
        let Insert.Insert(r) = ins;
        Insert.Insert({ returning = cols | r })

    ///
    /// Compiles `ins` into `(sqlString, orderedParams)`.
    ///
    pub def toSql(ins: Insert): (String, List[SqlValue]) = {
        let Insert.Insert(r) = ins;
        let (baseSql, baseParams) = if (not List.isEmpty(r#batchCols)) {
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
                let colsStr = entries |> List.map(match (c, _, _) -> c) |> String.intercalate(", ");
                let valsStr = entries |> List.map(match (_, vOpt, rawOpt) -> match (vOpt, rawOpt) {
                    case (_, Some(raw)) => raw
                    case (Some(_), _)   => "?"
                    case _              => "NULL"
                }) |> String.intercalate(", ");
                let params = entries |> List.filterMap(match (_, vOpt, _) -> vOpt);
                ("INSERT INTO ${r#table} (${colsStr}) VALUES (${valsStr})", params)
            }
        };

        let (conflictSql, conflictParams) = match r#conflict {
            case None => ("", Nil)
            case Some(ConflictAction.DoNothing(cols)) =>
                if (List.isEmpty(cols))
                    (" ON CONFLICT DO NOTHING", Nil)
                else
                    (" ON CONFLICT (${String.intercalate(", ", cols)}) DO NOTHING", Nil)
            case Some(ConflictAction.DoUpdate(conflictCols, updateCols, whereOpt)) =>
                let target = String.intercalate(", ", conflictCols);
                let sets = updateCols
                    |> List.map(c -> "${c} = excluded.${c}")
                    |> String.intercalate(", ");
                match whereOpt {
                    case None =>
                        (" ON CONFLICT (${target}) DO UPDATE SET ${sets}", Nil)
                    case Some(wExpr) =>
                        let (wSql, wParams) = Expr.toSql(wExpr);
                        (" ON CONFLICT (${target}) DO UPDATE SET ${sets} WHERE ${wSql}", wParams)
                }
        };

        let returningSql = if (List.isEmpty(r#returning))
            ""
        else
            " RETURNING " + String.intercalate(", ", r#returning);

        ("${baseSql}${conflictSql}${returningSql}", List.append(baseParams, conflictParams))
    }

    // --- Execution Helpers (`Weft.Db`) ---

    ///
    /// Executes the `INSERT` and returns the number of affected rows.
    ///
    pub def execute(ins: Insert): Int32 \ {Db, DbError} = {
        let Insert.Insert(r) = ins;
        if (not List.isEmpty(r#batchCols) and List.isEmpty(r#batchRows))
            0
        else {
            let (sql, params) = toSql(ins);
            Db.execute(sql, params)
        }
    }

    ///
    /// Executes the `INSERT` and returns the generated primary-key ID (`Int64`).
    ///
    pub def insertAndGetId(ins: Insert): Int64 \ {Db, DbError} = {
        let (sql, params) = toSql(ins);
        Db.insertAndGetId(sql, params)
    }

    ///
    /// Executes an `INSERT ... RETURNING ...` and decodes all returned rows.
    ///
    pub def fetchAllWith(decode: Row -> a \ ef, ins: Insert): List[a] \ {Db, DbError} + ef = {
        let (sql, params) = toSql(ins);
        Db.queryMap(sql, params, decode)
    }

    ///
    /// Executes an `INSERT ... RETURNING ...` and decodes the first returned row, if any.
    ///
    pub def fetchOneWith(decode: Row -> a \ ef, ins: Insert): Option[a] \ {Db, DbError} + ef = {
        let (sql, params) = toSql(ins);
        Db.queryOneMap(sql, params, decode)
    }

    pub def fetchOne(ins: Insert): Option[a] \ {Db, DbError} with FromRow[a] =
        fetchOneWith(FromRow.fromRow, ins)

    pub def fetchAll(ins: Insert): List[a] \ {Db, DbError} with FromRow[a] =
        fetchAllWith(FromRow.fromRow, ins)

}
