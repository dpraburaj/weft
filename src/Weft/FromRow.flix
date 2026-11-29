pub mod Weft.FromRow {
    use Weft.DbError
    use Weft.Row

    ///
    /// Trait for decoding a materialized database `Weft.Row` into a domain type `a`,
    /// raising `Weft.DbError` (`ColumnDecodeError`) on missing or mismatched columns.
    ///
    pub trait FromRow[a] {
        pub def fromRow(row: Row): a \ DbError
    }

    instance FromRow[Row] {
        pub def fromRow(row: Row): Row \ DbError = checked_ecast(row)
    }

}
