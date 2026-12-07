pub mod Weft.Sql.NullsOrder {
    use Weft.Sql.NullsOrder

    ///
    /// SQL `ORDER BY ... NULLS FIRST | NULLS LAST` modifier (supported by SQLite 3.30+ and PostgreSQL).
    ///
    pub enum NullsOrder with Eq {
        case NullsFirst
        case NullsLast
    }

    instance ToString[NullsOrder] {
        pub def toString(n: NullsOrder): String = match n {
            case NullsOrder.NullsFirst => "NULLS FIRST"
            case NullsOrder.NullsLast  => "NULLS LAST"
        }
    }

    pub def first(): NullsOrder = NullsOrder.NullsFirst
    pub def last(): NullsOrder  = NullsOrder.NullsLast

}
