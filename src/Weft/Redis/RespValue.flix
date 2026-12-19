pub mod Weft.Redis.RespValue {
    ///
    /// RESP2 protocol value used by `Weft.Redis` and `Weft.Redis.Protocol`.
    ///
    pub enum RespValue with Eq {
        case SimpleString(String)
        case Error(String)
        case Integer(Int64)
        case BulkString(String)
        case Null
        case Array(List[RespValue])
    }
}
