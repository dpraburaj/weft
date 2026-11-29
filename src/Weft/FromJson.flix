pub mod Weft.FromJson {
    use Weft.FromJson
    use Weft.HttpError
    use Weft.Json

    ///
    /// Type-safe JSON deserialization trait.
    ///
    pub trait FromJson[a] {
        pub def fromJson(j: Json): Result[String, a]
    }

    instance FromJson[Json] {
        pub def fromJson(j: Json): Result[String, Json] = Ok(j)
    }

    instance FromJson[String] {
        pub def fromJson(j: Json): Result[String, String] = match Json.asString(j) {
            case Some(s) => Ok(s)
            case None    => Err("Expected JSON string")
        }
    }

    instance FromJson[Int32] {
        pub def fromJson(j: Json): Result[String, Int32] = match Json.asInt(j) {
            case Some(n) => Ok(n)
            case None    => Err("Expected JSON integer (Int32)")
        }
    }

    instance FromJson[Int64] {
        pub def fromJson(j: Json): Result[String, Int64] = match Json.asInt64(j) {
            case Some(n) => Ok(n)
            case None    => Err("Expected JSON integer (Int64)")
        }
    }

    instance FromJson[Float64] {
        pub def fromJson(j: Json): Result[String, Float64] = match Json.asFloat(j) {
            case Some(f) => Ok(f)
            case None    => Err("Expected JSON number (Float64)")
        }
    }

    instance FromJson[Bool] {
        pub def fromJson(j: Json): Result[String, Bool] = match Json.asBool(j) {
            case Some(b) => Ok(b)
            case None    => Err("Expected JSON boolean")
        }
    }

    instance FromJson[Option[a]] with FromJson[a] {
        pub def fromJson(j: Json): Result[String, Option[a]] = match j {
            case Json.JNull => Ok(None)
            case _          => Result.map(Some, FromJson.fromJson(j))
        }
    }

    instance FromJson[List[a]] with FromJson[a] {
        pub def fromJson(j: Json): Result[String, List[a]] = match Json.asArray(j) {
            case None => Err("Expected JSON array")
            case Some(xs) =>
                def loop(idx: Int32, rem: List[Json], acc: List[a]): Result[String, List[a]] = match rem {
                    case Nil => Ok(List.reverse(acc))
                    case item :: rest =>
                        match FromJson.fromJson(item) {
                            case Ok(v)    => loop(idx + 1, rest, v :: acc)
                            case Err(msg) => Err("Array element [${idx}]: ${msg}")
                        }
                };
                loop(0, xs, Nil)
        }
    }

    instance FromJson[Vector[a]] with FromJson[a] {
        pub def fromJson(j: Json): Result[String, Vector[a]] =
            Result.map(List.toVector, FromJson.fromJson(j))
    }

    ///
    /// Decodes a JSON object into a `Map[String, a]`.
    ///
    pub def mapFromJson(j: Json): Result[String, Map[String, a]] with FromJson[a] =
        match Json.asObject(j) {
            case None => Err("Expected JSON object")
            case Some(m) =>
                def loop(rem: List[(String, Json)], acc: Map[String, a]): Result[String, Map[String, a]] = match rem {
                    case Nil => Ok(acc)
                    case (k, vJson) :: rest =>
                        match FromJson.fromJson(vJson) {
                            case Ok(v)    => loop(rest, Map.insert(k, v, acc))
                            case Err(msg) => Err("Object key '${k}': ${msg}")
                        }
                };
                loop(Map.toList(m), Map.empty())
        }

    ///
    /// Parses a raw JSON string and decodes it via `FromJson[a]`.
    ///
    pub def decode(raw: String): Result[String, a] with FromJson[a] =
        match Json.parse(raw) {
            case Err(e) => Err(e)
            case Ok(j)  => FromJson.fromJson(j)
        }

    ///
    /// Parses a raw JSON string and decodes it via `FromJson[a]`, raising `400 Bad Request`
    /// via `HttpError` on syntax or schema mismatch.
    ///
    pub def decodeOrBadRequest(raw: String): a \ HttpError with FromJson[a] =
        match decode(raw) {
            case Ok(v)    => v
            case Err(msg) => HttpError.badRequest(msg)
        }

    ///
    /// Decodes a required field `name` from a JSON object `j` via `FromJson[a]`.
    ///
    pub def field(name: String, j: Json): Result[String, a] with FromJson[a] =
        match Json.getField(name, j) {
            case None => Err("Missing required field '${name}'")
            case Some(vJson) =>
                match FromJson.fromJson(vJson) {
                    case Ok(v)    => Ok(v)
                    case Err(msg) => Err("Field '${name}': ${msg}")
                }
        }

    ///
    /// Decodes an optional (absent or `null`) field `name` from a JSON object `j` via `FromJson[a]`.
    ///
    pub def optionalField(name: String, j: Json): Result[String, Option[a]] with FromJson[a] =
        match Json.getField(name, j) {
            case None             => Ok(None)
            case Some(Json.JNull) => Ok(None)
            case Some(vJson) =>
                match FromJson.fromJson(vJson) {
                    case Ok(v)    => Ok(Some(v))
                    case Err(msg) => Err("Field '${name}': ${msg}")
                }
        }

}
