pub mod Weft.Codec.Form {
    use Util.Json
    use Util.Json.Json.{JArray, JBool, JNull, JNumber, JObject, JString}
    use Util.Json.ToJson
    use Weft.Codec
    use Weft.Codec.FieldMeta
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
            case None    => Json.toCompactString(j)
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
        let multi = Map.map(v -> v :: Nil, formMap);
        decodeFormMultiMap(codec, multi)
    }

    ///
    /// Decodes and validates a multi-value HTML form or query `Map[String, List[String]]`
    /// against `codec`, supporting repeated keys for `Codec.list(...)` fields and last-value-wins
    /// for scalar fields (compatible with checkbox hidden-input fallback pairs).
    ///
    pub def decodeFormMultiMap(codec: Codec[a], formMap: Map[String, List[String]]): Result[ValidationErrors, a] = {
        let j = formMultiMapToJson(Codec.fields(codec), formMap);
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

    pub def decodeFormMultiMapOrFail(codec: Codec[a], formMap: Map[String, List[String]]): a \ ValidationError =
        match decodeFormMultiMap(codec, formMap) {
            case Ok(v)     => v
            case Err(errs) => ValidationError.fail(errs)
        }

    ///
    /// Parses a raw `application/x-www-form-urlencoded` body (preserving repeated keys for list fields)
    /// and validates it against `codec` (`422 Unprocessable Entity` via `ValidationError` on failure).
    ///
    pub def decodeFormStringOrFail(codec: Codec[a], rawFormBody: String): a \ ValidationError =
        decodeFormMultiMapOrFail(codec, Url.parseQueryAll(rawFormBody))

    ///
    /// Synthesizes invalid `application/x-www-form-urlencoded` payloads from `codec`'s
    /// negative boundary cases, verifying each synthesized form payload is genuinely
    /// rejected by `decodeFormMultiMap` (preventing false positives such as `agree=yes`
    /// for booleans or empty strings on optional fields) and adding explicit invalid
    /// boolean form tokens where applicable.
    ///
    pub def invalidFormExamples(codec: Codec[a]): List[(String, String)] = {
        let fieldMetas = Codec.fields(codec);
        let fMap = fieldMetas
            |> List.map(fm -> (Codec.fieldName(fm), fm))
            |> List.toMap;
        let fromJsonInvalids = Codec.invalidExamples(codec)
            |> List.filterMap(match (label, badJson) ->
                if (String.contains({substr = "expected string,"}, label))
                    None
                else
                    match jsonToFormPairsWithMeta(fMap, badJson) {
                        case Some(pairs) =>
                            let encoded = Url.encodeQuery(pairs);
                            match decodeFormMultiMap(codec, Url.parseQueryAll(encoded)) {
                                case Err(_) => Some((label, encoded))
                                case Ok(_)  => None
                            }
                        case None => None
                    }
            );
        // Boolean fields' JSON invalid example ("yes") coerces to true in HTML forms,
        // so add a genuinely invalid form boolean token ("not-a-boolean") per boolean field.
        let basePairsOpt = jsonToFormPairs(Codec.example(codec));
        let boolFormInvalids = match basePairsOpt {
            case None => Nil
            case Some(basePairs) =>
                fieldMetas |> List.filterMap(fm -> {
                    let FieldMeta.FieldMeta(f) = fm;
                    match unwrapSchema(f#schema) {
                        case Schema.Prim("boolean", _) =>
                            let patched = List.filter(match (k, _) -> k != f#name, basePairs);
                            let encoded = Url.encodeQuery(List.append(patched, (f#name, "not-a-boolean") :: Nil));
                            match decodeFormMultiMap(codec, Url.parseQueryAll(encoded)) {
                                case Err(_) => Some(("field '${f#name}': invalid form boolean", encoded))
                                case Ok(_)  => None
                            }
                        case _ => None
                    }
                })
        };
        List.append(fromJsonInvalids, boolFormInvalids)
    }

    // --- Internal Form <-> JSON Coercion Helpers ---

    def unwrapSchema(sc: Schema): Schema = match sc {
        case Schema.Annotated(inner, _) => unwrapSchema(inner)
        case Schema.Nullable(inner)     => unwrapSchema(inner)
        case other                      => other
    }

    def unwrapAnnotated(sc: Schema): Schema = match sc {
        case Schema.Annotated(inner, _) => unwrapAnnotated(inner)
        case other                      => other
    }

    def formMultiMapToJson(fieldsMeta: List[FieldMeta], formMap: Map[String, List[String]]): Json = {
        let pairs = List.filterMap(fm -> {
            let FieldMeta.FieldMeta(f) = fm;
            match Map.get(f#name, formMap) {
                case None      => None
                case Some(Nil) => None
                case Some(rawVals) =>
                    match unwrapAnnotated(f#schema) {
                        case Schema.ArrayOf(itemSc) =>
                            let coercedElems = List.map(v -> coerceFormField(itemSc, true, v), rawVals);
                            Some((f#name, JArray(List.toVector(coercedElems))))
                        case Schema.Nullable(innerSc) =>
                            match unwrapAnnotated(innerSc) {
                                case Schema.ArrayOf(itemSc) =>
                                    let coercedElems = List.map(v -> coerceFormField(itemSc, true, v), rawVals);
                                    Some((f#name, JArray(List.toVector(coercedElems))))
                                case _ =>
                                    let lastVal = Option.getWithDefault("", List.last(rawVals));
                                    Some((f#name, coerceFormField(f#schema, f#required, lastVal)))
                            }
                        case _ =>
                            let lastVal = Option.getWithDefault("", List.last(rawVals));
                            Some((f#name, coerceFormField(f#schema, f#required, lastVal)))
                    }
            }
        }, fieldsMeta);
        JObject(List.toMap(pairs))
    }

    def coerceFormField(sc: Schema, isRequired: Bool, rawVal: String): Json = {
        let trimmed = String.trim(rawVal);
        match unwrapAnnotated(sc) {
            case Schema.Nullable(inner) =>
                if (String.isEmpty(trimmed)) JNull
                else coerceFormField(inner, false, rawVal)
            case Schema.Prim("integer", _) =>
                if ((not isRequired) and String.isEmpty(trimmed)) JNull
                else match Int64.fromString(trimmed) {
                    case Some(n) => ToJson.toJson(n)
                    case None    => JString(rawVal)
                }
            case Schema.Prim("number", _) =>
                if ((not isRequired) and String.isEmpty(trimmed)) JNull
                else match Float64.fromString(trimmed) {
                    case Some(d) if not Float64.isNan(d) and not Float64.isInfinite(d) => ToJson.toJson(d)
                    case _ => JString(rawVal)
                }
            case Schema.Prim("boolean", _) =>
                let lower = String.toLowerCase(trimmed);
                if (lower == "true" or lower == "on" or lower == "1" or lower == "yes") JBool(true)
                else if (lower == "false" or lower == "off" or lower == "0" or lower == "no") JBool(false)
                else if ((not isRequired) and String.isEmpty(trimmed)) JNull
                else JString(rawVal)
            case _ =>
                if ((not isRequired) and String.isEmpty(rawVal)) JNull
                else JString(rawVal)
        }
    }

    def jsonValueToFormPairs(k: String, v: Json): List[(String, String)] = match v {
        case JArray(elems) =>
            List.filterMap(elem -> jsonScalarToString(elem) |> Option.map(s -> (k, s)), Vector.toList(elems))
        case _ =>
            match jsonScalarToString(v) {
                case Some(s) => (k, s) :: Nil
                case None    => Nil
            }
    }

    def jsonToFormPairs(j: Json): Option[List[(String, String)]] = match j {
        case JObject(m) =>
            let pairs = Map.toList(m) |> List.flatMap(match (k, v) -> jsonValueToFormPairs(k, v));
            Some(pairs)
        case _ => None
    }

    def jsonToFormPairsWithMeta(fMap: Map[String, FieldMeta], j: Json): Option[List[(String, String)]] = match j {
        case JObject(m) =>
            let pairs = Map.toList(m) |> List.flatMap(match (k, v) ->
                match (Map.get(k, fMap), v) {
                    case (Some(fm), JNull) if Codec.fieldRequired(fm) => Nil
                    case _ => jsonValueToFormPairs(k, v)
                }
            );
            Some(pairs)
        case _ => None
    }

    def jsonScalarToString(j: Json): Option[String] = match j {
        case JString(s) => Some(s)
        case JNumber(n) => Some(BigDecimal.toPlainString(n))
        case JBool(b)   => Some(if (b) "true" else "false")
        case JNull      => None
        case _          => None
    }

}
