pub mod Weft.ToJson {
    use Weft.Json
    use Weft.Response
    use Weft.Status
    use Weft.ToJson

    ///
    /// Type-safe JSON serialization trait.
    ///
    pub trait ToJson[a] {
        pub def toJson(x: a): Json
    }

    instance ToJson[Json] {
        pub def toJson(x: Json): Json = x
    }

    instance ToJson[String] {
        pub def toJson(x: String): Json = Json.str(x)
    }

    instance ToJson[Int32] {
        pub def toJson(x: Int32): Json = Json.int(x)
    }

    instance ToJson[Int64] {
        pub def toJson(x: Int64): Json = Json.int64(x)
    }

    instance ToJson[Float64] {
        pub def toJson(x: Float64): Json = Json.float(x)
    }

    instance ToJson[Bool] {
        pub def toJson(x: Bool): Json = Json.bool(x)
    }

    instance ToJson[Option[a]] with ToJson[a] {
        pub def toJson(x: Option[a]): Json = match x {
            case Some(v) => ToJson.toJson(v)
            case None    => Json.nullValue()
        }
    }

    instance ToJson[List[a]] with ToJson[a] {
        pub def toJson(xs: List[a]): Json =
            Json.arr(List.map(ToJson.toJson, xs))
    }

    instance ToJson[Vector[a]] with ToJson[a] {
        pub def toJson(xs: Vector[a]): Json =
            Json.arr(List.map(ToJson.toJson, Vector.toList(xs)))
    }

    ///
    /// Serializes a `Map[String, a]` into a JSON object.
    ///
    pub def mapToJson(m: Map[String, a]): Json with ToJson[a] =
        Map.toList(m)
            |> List.map(match (k, v) -> (k, ToJson.toJson(v)))
            |> Json.obj

    ///
    /// Encodes any `ToJson` value directly to a compact RFC 8259 JSON string.
    ///
    pub def encode(x: a): String with ToJson[a] =
        Json.encode(ToJson.toJson(x))

    ///
    /// Converts any `ToJson` value into a `200 OK` `application/json` `Response`.
    ///
    pub def toResponse(x: a): Response with ToJson[a] =
        Json.toResponse(ToJson.toJson(x))

    ///
    /// Converts any `ToJson` value into an `application/json` `Response` with custom `Status`.
    ///
    pub def toResponseWithStatus(st: Status, x: a): Response with ToJson[a] =
        Json.toResponseWithStatus(st, ToJson.toJson(x))

}
