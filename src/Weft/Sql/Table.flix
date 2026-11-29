pub mod Weft.Sql.Table {
    use Weft.Db
    use Weft.DbError
    use Weft.Page
    use Weft.Row
    use Weft.Sql.Col
    use Weft.Sql.Delete
    use Weft.Sql.Expr
    use Weft.Sql.Insert
    use Weft.Sql.Query
    use Weft.Sql.Table
    use Weft.Sql.Update

    ///
    /// Lightweight typed table descriptor pairing a table name, default projection columns,
    /// and a `Row -> a \ DbError` decoder.
    ///
    /// Eliminates repeating table names, `SELECT` column lists, and decoders across queries
    /// while remaining a pure SQL builder with zero ORM state or hidden queries.
    ///
    pub enum Table[a] {
        case Table({
            name    = String,
            columns = List[String],
            decode  = Row -> a \ DbError
        })
    }

    ///
    /// Defines a `Table[a]` with explicit default `SELECT` columns and row decoder.
    /// Pass `Nil` for `columns` to default to `SELECT *`.
    ///
    pub def make(
        tableName: String,
        cols: List[String],
        decodeFn: Row -> a \ DbError
    ): Table[a] =
        Table.Table({
            name    = tableName,
            columns = cols,
            decode  = decodeFn
        })

    pub def name(t: Table[a]): String =
        let Table.Table(r) = t;
        r#name

    pub def columns(t: Table[a]): List[String] =
        let Table.Table(r) = t;
        r#columns

    pub def decode(t: Table[a], row: Row): a \ DbError =
        let Table.Table(r) = t;
        (r#decode)(row)

    // --- Query / DML Entry Points ---

    ///
    /// Starts a `Query` targeting `t` pre-populated with `t`'s default projection columns.
    ///
    pub def read(t: Table[a]): Query = {
        let Table.Table(r) = t;
        let q0 = Query.table(r#name);
        if (List.isEmpty(r#columns)) q0 else Query.columns(r#columns, q0)
    }

    ///
    /// Starts a `Query` targeting `t` with SQL alias `asName`, prefixing default columns
    /// with `<asName>.` when unqualified.
    ///
    pub def readAs(asName: String, t: Table[a]): Query = {
        let Table.Table(r) = t;
        let q0 = Query.tableAs(r#name, asName);
        if (List.isEmpty(r#columns)) {
            q0
        } else {
            let qualified = List.map(c ->
                if (String.contains({substr = "."}, c) or String.contains({substr = " "}, c))
                    c
                else
                    "${asName}.${c}",
                r#columns
            );
            Query.columns(qualified, q0)
        }
    }

    pub def insert(t: Table[a]): Insert = Insert.table(name(t))
    pub def update(t: Table[a]): Update = Update.table(name(t))
    pub def delete(t: Table[a]): Delete = Delete.table(name(t))

    // --- Typed Execution Shortcuts ---

    pub def fetchAll(t: Table[a], q: Query): List[a] \ {Db, DbError} = {
        let Table.Table(r) = t;
        Query.fetchAllWith(r#decode, q)
    }

    pub def fetchOne(t: Table[a], q: Query): Option[a] \ {Db, DbError} = {
        let Table.Table(r) = t;
        Query.fetchOneWith(r#decode, q)
    }

    pub def paginate(t: Table[a], page: Int32, perPage: Int32, q: Query): Page[a] \ {Db, DbError} = {
        let Table.Table(r) = t;
        Query.paginateWith(page, perPage, r#decode, q)
    }

    ///
    /// Fetches a single row matching `col = value` (type-checked against `Col[k]`).
    ///
    pub def findBy(t: Table[a], col: Col[k], value: k): Option[a] \ {Db, DbError} =
        read(t)
            |> Query.filter(Col.eq(col, value))
            |> fetchOne(t)

    ///
    /// Fetches all rows matching `col = value`.
    ///
    pub def findAllBy(t: Table[a], col: Col[k], value: k): List[a] \ {Db, DbError} =
        read(t)
            |> Query.filter(Col.eq(col, value))
            |> fetchAll(t)

    ///
    /// Returns all rows in `t`.
    ///
    pub def all(t: Table[a]): List[a] \ {Db, DbError} =
        read(t) |> fetchAll(t)

    ///
    /// Returns `true` if at least one row in `t` satisfies `expr`.
    ///
    pub def existsWhere(t: Table[a], expr: Expr): Bool \ {Db, DbError} =
        Query.table(name(t))
            |> Query.filter(expr)
            |> Query.exists

    ///
    /// Counts rows in `t` satisfying `expr`.
    ///
    pub def countWhere(t: Table[a], expr: Expr): Int64 \ {Db, DbError} =
        Query.table(name(t))
            |> Query.filter(expr)
            |> Query.count

    ///
    /// Deletes rows in `t` matching `col = value`, returning the affected row count.
    ///
    pub def deleteBy(t: Table[a], col: Col[k], value: k): Int32 \ {Db, DbError} =
        delete(t)
            |> Delete.filter(Col.eq(col, value))
            |> Delete.execute

}
