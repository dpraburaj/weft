pub mod Weft.Codec.Form {
    use Weft.Codec
    use Weft.Codec.FieldMeta
    use Weft.Json
    use Weft.OpenApi.Schema
    use Weft.Url
    use Weft.Validate
    use Weft.ValidationError
    use Weft.ValidationError.ValidationErrors

    ///
    /// HTML form (`application/x-www-form-urlencoded`), query-map, and scalar path/query text
    /// encoding, decoding, and schema-driven coercion for `Weft.Codec`.
    ///

    ///
    /// Encodes a domain value into a `Map[String, String]` of field names to string values.
    ///
    pub def encodeFormMap(codec: Codec[a], value: a): Map[String, String] =
        match jsonToFormPairs(Codec.encode(codec, value)) {
            case Some(pairs) => List.toMap(pairs)
            case None        => Map.empty()
        }

    ///
    /// Encodes a domain value into an `application/x-www-form-urlencoded` string using
    /// the object fields declared on `codec`.
    ///
    pub def encodeFormString(codec: Codec[a], value: a): String =
        match jsonToFormPairs(Codec.encode(codec, value)) {
            case Some(pairs) => Url.encodeQuery(pairs)
            case None        => ""
        }

    ///
    /// Encodes a scalar domain value (`Int64`, `Int32`, `String`, `Bool`, etc.) into a plain
    /// text segment suitable for URL path parameters, query parameters, or HTML attributes.
    ///
    pub def encodeText(codec: Codec[a], value: a): String = {
        let j = Codec.encode(codec, value);
        match jsonScalarToString(j) {
            case Some(s) => s
            case None    => Json.encode(j)
        }
    }

    ///
    /// Decodes and validates a single raw text segment (such as a URL `:param` or query parameter)
    /// against a scalar `codec`, coercing integers/numbers/booleans and checking all constraints.
    ///
    pub def decodeText(fieldName: String, codec: Codec[a], rawVal: String): Result[ValidationErrors, a] = {
        let Codec.Codec(c) = codec;
        let coerced = coerceFormField(c#schema, true, rawVal);
        let (optVal, errs) = Validate.collect(() -> (c#decode)(fieldName, coerced));
        match optVal {
            case Some(v) if ValidationError.isEmpty(errs) => Ok(v)
            case _ =>
                if (ValidationError.isEmpty(errs))
                    Err(ValidationError.add(fieldName, "Invalid value '${rawVal}'", ValidationError.empty()))
                else
                    Err(errs)
        }
    }

    ///
    /// Decodes and validates a parsed HTML form or query `Map[String, String]` against `codec`,
    /// coercing integer, number, and boolean fields according to `codec`'s declared field schemas
    /// and accumulating all field errors via `Weft.Validate`.
    ///
    pub def decodeFormMap(codec: Codec[a], formMap: Map[String, String]): Result[ValidationErrors, a] = {
        let j = formMapToJson(Codec.fields(codec), formMap);
        Codec.decode(codec, j)
    }

    ///
    /// Validates a `Map[String, String]` (such as `Req.formParams()` or `Req.queryParams()`)
    /// against `codec`, raising `ValidationError` (`422`) on failure.
    ///
    pub def decodeFormMapOrFail(codec: Codec[a], formMap: Map[String, String]): a \ ValidationError =
        match decodeFormMap(codec, formMap) {
            case Ok(v)     => v
            case Err(errs) => ValidationError.fail(errs)
        }

    ///
    /// Parses a raw `application/x-www-form-urlencoded` body and validates it against `codec`
    /// (`422 Unprocessable Entity` via `ValidationError` on failure).
    ///
    pub def decodeFormStringOrFail(codec: Codec[a], rawFormBody: String): a \ ValidationError =
        match decodeFormMap(codec, Url.parseQuery(rawFormBody)) {
            case Ok(v)     => v
            case Err(errs) => ValidationError.fail(errs)
        }

    ///
    /// Synthesizes invalid `application/x-www-form-urlencoded` payloads from `codec`'s
    /// negative boundary cases (skipping structural JSON-only cases such as non-object root arrays
    /// or type mismatches on `String` fields where form values are always strings).
    ///
    pub def invalidFormExamples(codec: Codec[a]): List[(String, String)] = {
        let fMap = Codec.fields(codec)
            |> List.map(fm -> (Codec.fieldName(fm), fm))
            |> List.toMap;
        Codec.invalidExamples(codec)
            |> List.filterMap(match (label, badJson) ->
                if (String.contains({substr = "expected string,"}, label))
                    None
                else
                    match jsonToFormPairsWithMeta(fMap, badJson) {
                        case Some(pairs) => Some((label, Url.encodeQuery(pairs)))
                        case None        => None
                    }
            )
    }

    // --- Internal Form <-> JSON Coercion Helpers ---

    def formMapToJson(fieldsMeta: List[FieldMeta], formMap: Map[String, String]): Json = {
        let pairs = List.filterMap(fm -> {
            let FieldMeta.FieldMeta(f) = fm;
            match Map.get(f#name, formMap) {
                case None => None
                case Some(rawVal) =>
                    let coerced = coerceFormField(f#schema, f#required, rawVal);
                    Some((f#name, coerced))
            }
        }, fieldsMeta);
        Json.obj(pairs)
    }

    def coerceFormField(sc: Schema, isRequired: Bool, rawVal: String): Json = {
        let trimmed = String.trim(rawVal);
        match sc {
            case Schema.Nullable(inner) =>
                if (String.isEmpty(trimmed)) Json.nullValue()
                else coerceFormField(inner, false, rawVal)
            case Schema.Prim("integer", _) =>
                if ((not isRequired) and String.isEmpty(trimmed)) Json.nullValue()
                else match Int64.fromString(trimmed) {
                    case Some(n) => Json.int64(n)
                    case None    => Json.str(rawVal)
                }
            case Schema.Prim("number", _) =>
                if ((not isRequired) and String.isEmpty(trimmed)) Json.nullValue()
                else match Float64.fromString(trimmed) {
                    case Some(d) => Json.float(d)
                    case None    => Json.str(rawVal)
                }
            case Schema.Prim("boolean", _) =>
                let lower = String.toLowerCase(trimmed);
                if (lower == "true" or lower == "on" or lower == "1" or lower == "yes") Json.bool(true)
                else if (lower == "false" or lower == "off" or lower == "0" or lower == "no") Json.bool(false)
                else if ((not isRequired) and String.isEmpty(trimmed)) Json.nullValue()
                else Json.str(rawVal)
            case _ =>
                if ((not isRequired) and String.isEmpty(rawVal)) Json.nullValue()
                else Json.str(rawVal)
        }
    }

    def jsonToFormPairs(j: Json): Option[List[(String, String)]] = match j {
        case Json.JObject(m) =>
            let pairs = Map.toList(m) |> List.filterMap(match (k, v) ->
                jsonScalarToString(v) |> Option.map(s -> (k, s))
            );
            Some(pairs)
        case _ => None
    }

    def jsonToFormPairsWithMeta(fMap: Map[String, FieldMeta], j: Json): Option[List[(String, String)]] = match j {
        case Json.JObject(m) =>
            let pairs = Map.toList(m) |> List.filterMap(match (k, v) ->
                match (Map.get(k, fMap), v) {
                    case (Some(fm), Json.JNull) if Codec.fieldRequired(fm) => None
                    case _ => jsonScalarToString(v) |> Option.map(s -> (k, s))
                }
            );
            Some(pairs)
        case _ => None
    }

    def jsonScalarToString(j: Json): Option[String] = match j {
        case Json.JString(s) => Some(s)
        case Json.JInt(n)    => Some("${n}")
        case Json.JFloat(d)  => Some("${d}")
        case Json.JBool(b)   => Some(if (b) "true" else "false")
        case Json.JNull      => None
        case _               => None
    }

}
