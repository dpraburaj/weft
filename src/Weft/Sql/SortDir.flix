pub mod Weft.Sql.SortDir {
    use Weft.Sql.SortDir

    ///
    /// SQL `ORDER BY` direction.
    ///
    pub enum SortDir with Eq {
        case Asc
        case Desc
    }

    instance ToString[SortDir] {
        pub def toString(d: SortDir): String = match d {
            case SortDir.Asc  => "ASC"
            case SortDir.Desc => "DESC"
        }
    }

    pub def asc(): SortDir  = SortDir.Asc
    pub def desc(): SortDir = SortDir.Desc

}
