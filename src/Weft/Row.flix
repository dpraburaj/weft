pub mod Weft.Row {
    use Weft.DbError
    use Weft.DbError.Kind
    use Weft.Row
    use Weft.SqlValue

    ///
    /// An immutable, materialized database row (case-insensitive column lookup +
    /// preserved column projection order for positional accessors like `firstInt64`).
    ///
    pub enum Row {
        case Row(Map[String, SqlValue], List[SqlValue])
    }

    instance Eq[Row] {
        pub def eq(a: Row, b: Row): Bool =
            let Row.Row(m1, _) = a;
            let Row.Row(m2, _) = b;
            m1 == m2
    }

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

    pub def empty(): Row = Row.Row(Map.empty(), Nil)

    pub def fromList(pairs: List[(String, SqlValue)]): Row = {
        let m = List.foldLeft((acc, pair) -> {
            let (k, v) = pair;
            Map.insert(String.toLowerCase(k), v, acc)
        }, Map.empty(), pairs);
        let orderedVals = List.map(snd, pairs);
        Row.Row(m, orderedVals)
    }

    pub def get(col: String, row: Row): Option[SqlValue] =
        let Row.Row(m, _) = row;
        Map.get(String.toLowerCase(col), m)

    pub def isNull(col: String, row: Row): Bool = match get(col, row) {
        case Some(SqlValue.SqlNull) => true
        case None                   => true
        case _                      => false
    }

    ///
    /// Extracts the first column value (by SQL projection order, NOT alphabetical column name)
    /// as `Int64` (ideal for `SELECT COUNT(*)` / `SELECT MAX(id)`).
    ///
    pub def firstInt64(row: Row): Option[Int64] = {
        let Row.Row(_, orderedVals) = row;
        match orderedVals {
            case v :: _ => Result.toOption(decodeInt64(v))
            case Nil    => None
        }
    }

    // --- Single-Source Pure Decoders ---

    def decodeInt(v: SqlValue): Result[String, Int32] = match v {
        case SqlValue.SqlInt(i)   => Ok(i)
        case SqlValue.SqlInt64(i) => match Int64.tryToInt32(i) {
            case Some(n) => Ok(n)
            case None    => Err("Int64 overflow")
        }
        case _ => Err("Expected Int32")
    }

    def decodeInt64(v: SqlValue): Result[String, Int64] = match v {
        case SqlValue.SqlInt64(i) => Ok(i)
        case SqlValue.SqlInt(i)   => Ok(Int32.toInt64(i))
        case _                    => Err("Expected Int64")
    }

    def decodeFloat(v: SqlValue): Result[String, Float64] = match v {
        case SqlValue.SqlFloat(f) => Ok(f)
        case SqlValue.SqlInt(i)   => Ok(Int32.toFloat64(i))
        case SqlValue.SqlInt64(i) => Ok(Int64.toFloat64(i))
        case _                    => Err("Expected Float64")
    }

    def decodeString(v: SqlValue): Result[String, String] = match v {
        case SqlValue.SqlText(s) => Ok(s)
        case _                   => Err("Expected String")
    }

    def decodeBool(v: SqlValue): Result[String, Bool] = match v {
        case SqlValue.SqlBool(b)     => Ok(b)
        case SqlValue.SqlInt(0)      => Ok(false)
        case SqlValue.SqlInt(1)      => Ok(true)
        case SqlValue.SqlInt64(0i64) => Ok(false)
        case SqlValue.SqlInt64(1i64) => Ok(true)
        case _                       => Err("Expected Bool")
    }

    def decodeBlob(v: SqlValue): Result[String, Vector[Int8]] = match v {
        case SqlValue.SqlBlob(bs) => Ok(bs)
        case _                    => Err("Expected Blob")
    }

    def getWith(dec: SqlValue -> Result[String, a], col: String, row: Row): Option[a] =
        Option.flatMap(v -> Result.toOption(dec(v)), get(col, row))

    def requireWith(typeName: String, dec: SqlValue -> Result[String, a], col: String, row: Row): a \ DbError = {
        def step(d: Int32): a \ DbError =
            if (d < 0) step(d + 1)
            else match get(col, row) {
                case None =>
                    DbError.raise(Kind.ColumnDecodeError, "Expected ${typeName} in column '${col}'")
                case Some(SqlValue.SqlNull) =>
                    DbError.raise(Kind.ColumnDecodeError, "Expected ${typeName} in column '${col}'")
                case Some(v) => match dec(v) {
                    case Ok(res)  => res
                    case Err(err) => DbError.raise(Kind.ColumnDecodeError, "${err} in column '${col}'")
                }
            };
        step(0)
    }

    def optionalWith(typeName: String, dec: SqlValue -> Result[String, a], col: String, row: Row): Option[a] \ DbError = {
        def step(d: Int32): Option[a] \ DbError =
            if (d < 0) step(d + 1)
            else match get(col, row) {
                case None                   => None
                case Some(SqlValue.SqlNull) => None
                case Some(v) => match dec(v) {
                    case Ok(res)  => Some(res)
                    case Err(err) => DbError.raise(Kind.ColumnDecodeError, "${err} (nullable ${typeName}) in column '${col}'")
                }
            };
        step(0)
    }

    // --- Pure Accessors ---

    pub def getInt(col: String, row: Row): Option[Int32]              = getWith(decodeInt, col, row)
    pub def getInt64(col: String, row: Row): Option[Int64]            = getWith(decodeInt64, col, row)
    pub def getFloat(col: String, row: Row): Option[Float64]          = getWith(decodeFloat, col, row)
    pub def getString(col: String, row: Row): Option[String]          = getWith(decodeString, col, row)
    pub def getBool(col: String, row: Row): Option[Bool]              = getWith(decodeBool, col, row)
    pub def getBlob(col: String, row: Row): Option[Vector[Int8]]      = getWith(decodeBlob, col, row)

    // --- Effectful Extractors (`DbError`) ---

    pub def requireInt(col: String, row: Row): Int32 \ DbError              = requireWith("Int32", decodeInt, col, row)
    pub def requireInt64(col: String, row: Row): Int64 \ DbError            = requireWith("Int64", decodeInt64, col, row)
    pub def requireFloat(col: String, row: Row): Float64 \ DbError          = requireWith("Float64", decodeFloat, col, row)
    pub def requireString(col: String, row: Row): String \ DbError          = requireWith("String", decodeString, col, row)
    pub def requireBool(col: String, row: Row): Bool \ DbError              = requireWith("Bool", decodeBool, col, row)
    pub def requireBlob(col: String, row: Row): Vector[Int8] \ DbError      = requireWith("Blob", decodeBlob, col, row)

    pub def optionalString(col: String, row: Row): Option[String] \ DbError      = optionalWith("String", decodeString, col, row)
    pub def optionalInt(col: String, row: Row): Option[Int32] \ DbError          = optionalWith("Int32", decodeInt, col, row)
    pub def optionalInt64(col: String, row: Row): Option[Int64] \ DbError        = optionalWith("Int64", decodeInt64, col, row)
    pub def optionalFloat(col: String, row: Row): Option[Float64] \ DbError      = optionalWith("Float64", decodeFloat, col, row)
    pub def optionalBool(col: String, row: Row): Option[Bool] \ DbError          = optionalWith("Bool", decodeBool, col, row)
    pub def optionalBlob(col: String, row: Row): Option[Vector[Int8]] \ DbError  = optionalWith("Blob", decodeBlob, col, row)

}
