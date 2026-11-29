pub mod Weft.Sql {
    use Weft.Sql.Delete
    use Weft.Sql.Insert
    use Weft.Sql.Query
    use Weft.Sql.Update

    ///
    /// Layered, SQL-first query and DML builder namespace for Weft (`Weft.Sql.*`):
    ///
    /// - Layer 1 (Fluent clause-aware builders + `ToSql` / `FromRow` traits):
    ///   - `Weft.Sql.Expr` (`eq`, `neq`, `lt`, `lte`, `gt`, `gte`, `like`, `ilike`, `between`, `isIn`, `isNull`, `allOf`, `anyOf`, `not_`, `raw`)
    ///   - `Weft.Sql.Query` (`table`, `tableAs`, `columns`, `innerJoin`, `leftJoin`, `filter`, `whereEq`, `whenSome`, `whenNonBlank`, `orderByWhitelisted`, `paginate`, `fetchAll`, `fetchOne`, `count`, `exists`)
    ///   - `Weft.Sql.Insert` (`table`, `batch`, `set`, `addRow`, `onConflictDoNothing`, `onConflictDoUpdate`, `returning`, `insertAndGetId`)
    ///   - `Weft.Sql.Update` (`table`, `set`, `setExpr1`, `filter`, `whereEq`, `returning`, `execute`)
    ///   - `Weft.Sql.Delete` (`table`, `filter`, `whereEq`, `returning`, `execute`)
    ///
    /// - Layer 2 (Optional compile-time type-checked schema descriptors — zero macros, not an ORM):
    ///   - `Weft.Sql.Col[t]` (typed column encoder/decoder + type-checked predicates & `Col.joinEq`)
    ///   - `Weft.Sql.Table[a]` (table descriptor pairing name, default columns, and row decoder)
    ///

    pub def selectFrom(tableName: String): Query    = Query.table(tableName)
    pub def insertInto(tableName: String): Insert   = Insert.table(tableName)
    pub def updateTable(tableName: String): Update  = Update.table(tableName)
    pub def deleteFrom(tableName: String): Delete   = Delete.table(tableName)

}
