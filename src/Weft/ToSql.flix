pub mod Weft.ToSql {
    use Weft.SqlValue

    ///
    /// Trait for converting Flix values into typed `Weft.SqlValue` bind parameters,
    /// eliminating repetitive `SqlValue.text(...)` / `SqlValue.int64(...)` boxing in queries.
    ///
    pub trait ToSql[a] {
        pub def toSql(x: a): SqlValue
    }

    instance ToSql[SqlValue] {
        pub def toSql(x: SqlValue): SqlValue = x
    }

    instance ToSql[String] {
        pub def toSql(x: String): SqlValue = SqlValue.SqlText(x)
    }

    instance ToSql[Int32] {
        pub def toSql(x: Int32): SqlValue = SqlValue.SqlInt(x)
    }

    instance ToSql[Int64] {
        pub def toSql(x: Int64): SqlValue = SqlValue.SqlInt64(x)
    }

    instance ToSql[Float64] {
        pub def toSql(x: Float64): SqlValue = SqlValue.SqlFloat(x)
    }

    instance ToSql[Bool] {
        pub def toSql(x: Bool): SqlValue = SqlValue.SqlBool(x)
    }

    instance ToSql[Option[a]] with ToSql[a] {
        pub def toSql(x: Option[a]): SqlValue = match x {
            case Some(v) => Weft.ToSql.toSql(v)
            case None    => SqlValue.SqlNull
        }
    }

}
