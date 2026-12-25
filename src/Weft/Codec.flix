pub mod Weft.Codec {
    use Util.Json
    use Util.Json.FromJson
    use Util.Json.Json.{JArray, JBool, JNull, JObject, JString}
    use Util.Json.ToJson
    use Weft.Codec
    use Weft.Codec.Constraint
    use Weft.Codec.FieldMeta
    use Weft.Codec.Form
    use Weft.Codec.Gen
    use Weft.Codec.ObjCodec
    use Weft.Codec.SchemaMeta
    use Weft.HttpError
    use Weft.OpenApi
    use Weft.OpenApi.Schema
    use Weft.Validate
    use Weft.ValidationError
    use Weft.ValidationError.ValidationErrors

    ///
    /// Bidirectional JSON & HTML-form codec unifying:
    /// - JSON & `application/x-www-form-urlencoded` serialization (`Codec.encode`, `Codec.encodeFormString`)
    /// - Accumulating multi-field validation & decoding (`Codec.decode`, `Codec.decodeFormMap`)
    /// - OpenAPI 3.1 `Schema` derivation (`Codec.schema`)
    /// - Deterministic constraint-aware generative sampling (`Codec.generate`, `Codec.samples`)
    /// - Auto-generated valid & invalid boundary payloads (`Codec.example`, `Codec.invalidExamples`)
    ///
    pub enum Codec[a] {
        case Codec({
            name            = Option[String],
            description     = Option[String],
            schema          = Schema,
            fields          = List[FieldMeta],
            constraints     = List[Constraint],
            example         = Json,
            invalidExamples = List[(String, Json)],
            generate        = Int64 -> a,
            encode          = a -> Json,
            decode          = String -> Json -> Option[a] \ Validate
        })
    }

    ///
    /// Declarative validation constraint attached to a `Codec[a]`.
    /// Enforced during decoding, honored during generative sampling, and rendered in OpenAPI & Spec UI.
    ///
    pub enum Constraint with Eq {
        case NonEmpty
        case MinLength(Int32)
        case MaxLength(Int32)
        case MinInt(Int32)
        case MaxInt(Int32)
        case MinInt64(Int64)
        case MaxInt64(Int64)
        case Format(String)
        case OneOf(List[String])
        case NonEmptyList
        case Custom(String)
    }

    instance ToString[Constraint] {
        pub def toString(c: Constraint): String = match c {
            case Constraint.NonEmpty     => "non-empty"
            case Constraint.MinLength(n) => "minLength >= ${n}"
            case Constraint.MaxLength(n) => "maxLength <= ${n}"
            case Constraint.MinInt(n)    => "min >= ${n}"
            case Constraint.MaxInt(n)    => "max <= ${n}"
            case Constraint.MinInt64(n)  => "min >= ${n}"
            case Constraint.MaxInt64(n)  => "max <= ${n}"
            case Constraint.Format(fmt)  => "format: ${fmt}"
            case Constraint.OneOf(vals)  => "one of: " + String.intercalate(", ", vals)
            case Constraint.NonEmptyList => "minItems >= 1"
            case Constraint.Custom(desc) => desc
        }
    }

    ///
    /// Metadata for a single object field derived automatically from `Codec.reqField` / `Codec.optField`.
    ///
    pub enum FieldMeta {
        case FieldMeta({
            name        = String,
            required    = Bool,
            description = Option[String],
            schema      = Schema,
            constraints = List[Constraint],
            example     = Json
        })
    }

    ///
    /// Type-erased schema specification derived from a `Codec[a]`, suitable for
    /// OpenAPI component registration, Spec UI rendering, and documentation export.
    ///
    pub enum SchemaMeta {
        case SchemaMeta({
            name        = String,
            description = Option[String],
            schema      = Schema,
            fields      = List[FieldMeta],
            constraints = List[Constraint],
            example     = Json
        })
    }

    ///
    /// Curried applicative object codec builder supporting arbitrary field counts with
    /// full static type safety, multi-field error accumulation, and per-field generative sampling.
    ///
    pub enum ObjCodec[whole, ctor] {
        case ObjCodec({
            name             = String,
            description      = Option[String],
            fieldCount       = Int32,
            revFields        = List[FieldMeta],
            revExampleFields = List[(String, Json)],
            revFieldInvalids = List[(String, Bool, List[(String, Json)])],
            generateCtor     = Int64 -> ctor,
            encodeFieldsRev  = whole -> List[(String, Json)],
            decodeCtor       = Json -> Option[ctor] \ Validate
        })
    }

    // --- Primitive Codecs ---

    pub def unit(): Codec[Unit] =
        Codec.Codec({
            name            = None,
            description     = None,
            schema          = OpenApi.objectSchema(Nil),
            fields          = Nil,
            constraints     = Nil,
            example         = JObject(Map.empty()),
            invalidExamples = Nil,
            generate        = _ -> (),
            encode          = _ -> JObject(Map.empty()),
            decode          = (_, _) -> Some(())
        })

    pub def string(): Codec[String] =
        Codec.Codec({
            name            = None,
            description     = None,
            schema          = OpenApi.stringSchema(),
            fields          = Nil,
            constraints     = Nil,
            example         = JString("example"),
            invalidExamples = ("expected string, got integer", ToJson.toJson(123)) :: Nil,
            generate        = seed -> Gen.genStringForConstraints(seed, Nil),
            encode          = JString,
            decode          = (field, j) -> match j {
                case JString(s) => Some(s)
                case _ =>
                    Validate.addError(field, "Must be a string");
                    None
            }
        })

    pub def nonEmptyString(): Codec[String] = {
        let Codec.Codec(base) = string();
        let nextConstraints = List.append(base#constraints, Constraint.NonEmpty :: Nil);
        Codec.Codec({
            schema          = OpenApi.withSchemaKeywords(("minLength", ToJson.toJson(1)) :: Nil, base#schema),
            constraints     = nextConstraints,
            example         = JString("sample"),
            invalidExamples = List.append(base#invalidExamples,
                ("empty string", JString("")) ::
                ("whitespace-only string", JString("   ")) :: Nil
            ),
            generate        = seed -> Gen.genStringForConstraints(seed, nextConstraints),
            decode          = (field, j) -> match (base#decode)(field, j) {
                case None => None
                case Some(raw) =>
                    let trimmed = String.trim(raw);
                    if (String.isEmpty(trimmed)) {
                        Validate.addError(field, "Must not be empty");
                        None
                    } else {
                        Some(trimmed)
                    }
            }
            | base
        })
    }

    pub def email(): Codec[String] = {
        let Codec.Codec(base) = nonEmptyString();
        let nextConstraints = List.append(base#constraints, Constraint.Format("email") :: Nil);
        Codec.Codec({
            schema          = OpenApi.emailSchema(),
            constraints     = nextConstraints,
            example         = JString("ada@example.com"),
            invalidExamples = List.append(base#invalidExamples,
                ("invalid email format", JString("not-an-email")) :: Nil
            ),
            generate        = seed -> Gen.genStringForConstraints(seed, nextConstraints),
            decode          = (field, j) -> match (base#decode)(field, j) {
                case None => None
                case Some(s) =>
                    if (isValidEmail(s)) Some(s)
                    else {
                        Validate.addError(field, "Must be a valid email address");
                        None
                    }
            }
            | base
        })
    }

    pub def httpUrl(): Codec[String] = {
        let Codec.Codec(base) = nonEmptyString();
        let nextConstraints = List.append(base#constraints, Constraint.Format("uri") :: Nil);
        Codec.Codec({
            schema          = OpenApi.rawSchema(JObject(Map#{"type" => JString("string"), "format" => JString("uri")})),
            constraints     = nextConstraints,
            example         = JString("https://example.com"),
            invalidExamples = List.append(base#invalidExamples,
                ("invalid http(s) URL", JString("ftp://invalid")) :: Nil
            ),
            generate        = seed -> Gen.genStringForConstraints(seed, nextConstraints),
            decode          = (field, j) -> match (base#decode)(field, j) {
                case None => None
                case Some(s) =>
                    let lower = String.toLowerCase(s);
                    let ok = String.startsWith({prefix = "https://"}, lower) or String.startsWith({prefix = "http://"}, lower);
                    if (ok) Some(s)
                    else {
                        Validate.addError(field, "Must be a valid http:// or https:// URL");
                        None
                    }
            }
            | base
        })
    }

    pub def uuid(): Codec[String] = {
        let Codec.Codec(base) = nonEmptyString();
        let nextConstraints = List.append(base#constraints, Constraint.Format("uuid") :: Nil);
        Codec.Codec({
            schema          = OpenApi.uuidSchema(),
            constraints     = nextConstraints,
            example         = JString("550e8400-e29b-41d4-a716-446655440000"),
            invalidExamples = List.append(base#invalidExamples,
                ("invalid uuid length", JString("not-a-uuid")) ::
                ("invalid uuid characters", JString("zzzzzzzz-zzzz-zzzz-zzzz-zzzzzzzzzzzz")) :: Nil
            ),
            generate        = Gen.genUuid,
            decode          = (field, j) -> match (base#decode)(field, j) {
                case None => None
                case Some(s) =>
                    if (isValidUuid(s)) Some(s)
                    else {
                        Validate.addError(field, "Must be a valid UUID");
                        None
                    }
            }
            | base
        })
    }

    pub def dateTime(): Codec[String] = {
        let Codec.Codec(base) = nonEmptyString();
        let nextConstraints = List.append(base#constraints, Constraint.Format("date-time") :: Nil);
        Codec.Codec({
            schema          = OpenApi.dateTimeSchema(),
            constraints     = nextConstraints,
            example         = JString("2026-01-15T10:30:00Z"),
            invalidExamples = List.append(base#invalidExamples,
                ("invalid date-time format", JString("not-a-datetime")) ::
                ("invalid calendar date", JString("2026-02-30T10:00:00Z")) :: Nil
            ),
            generate        = Gen.genDateTime,
            decode          = (field, j) -> match (base#decode)(field, j) {
                case None => None
                case Some(s) =>
                    if (isValidIsoDateTime(s)) Some(s)
                    else {
                        Validate.addError(field, "Must be a valid ISO-8601 date-time (e.g. 2026-01-15T10:30:00Z)");
                        None
                    }
            }
            | base
        })
    }

    pub def int32(): Codec[Int32] =
        Codec.Codec({
            name            = None,
            description     = None,
            schema          = OpenApi.integerSchema(),
            fields          = Nil,
            constraints     = Nil,
            example         = ToJson.toJson(42),
            invalidExamples = ("expected integer, got string", JString("abc")) :: Nil,
            generate        = seed -> Gen.genInt32ForConstraints(seed, Nil),
            encode          = ToJson.toJson,
            decode          = (field, j) -> match (FromJson.fromJson(j): Result[_, Int32]) {
                case Ok(n) => Some(n)
                case Err(_) =>
                    Validate.addError(field, "Must be an integer");
                    None
            }
        })

    pub def int64(): Codec[Int64] =
        Codec.Codec({
            name            = None,
            description     = None,
            schema          = OpenApi.int64Schema(),
            fields          = Nil,
            constraints     = Nil,
            example         = ToJson.toJson(1000i64),
            invalidExamples = ("expected 64-bit integer, got string", JString("abc")) :: Nil,
            generate        = seed -> Gen.genInt64ForConstraints(seed, Nil),
            encode          = ToJson.toJson,
            decode          = (field, j) -> match (FromJson.fromJson(j): Result[_, Int64]) {
                case Ok(n) => Some(n)
                case Err(_) =>
                    Validate.addError(field, "Must be a 64-bit integer");
                    None
            }
        })

    pub def float64(): Codec[Float64] =
        Codec.Codec({
            name            = None,
            description     = None,
            schema          = OpenApi.numberSchema(),
            fields          = Nil,
            constraints     = Nil,
            example         = ToJson.toJson(3.14f64),
            invalidExamples = ("expected number, got string", JString("not-a-number")) :: Nil,
            generate        = Gen.genFloat64,
            encode          = ToJson.toJson,
            decode          = (field, j) -> match (FromJson.fromJson(j): Result[_, Float64]) {
                case Ok(f) => Some(f)
                case Err(_) =>
                    Validate.addError(field, "Must be a number");
                    None
            }
        })

    pub def bool(): Codec[Bool] =
        Codec.Codec({
            name            = None,
            description     = None,
            schema          = OpenApi.booleanSchema(),
            fields          = Nil,
            constraints     = Nil,
            example         = JBool(true),
            invalidExamples = ("expected boolean, got string", JString("yes")) :: Nil,
            generate        = Gen.genBool,
            encode          = JBool,
            decode          = (field, j) -> match j {
                case JBool(b) => Some(b)
                case _ =>
                    Validate.addError(field, "Must be a boolean");
                    None
            }
        })

    pub def json(): Codec[Json] =
        Codec.Codec({
            name            = None,
            description     = None,
            schema          = OpenApi.rawSchema(JObject(Map.empty())),
            fields          = Nil,
            constraints     = Nil,
            example         = JObject(Map#{"key" => JString("value")}),
            invalidExamples = Nil,
            generate        = Gen.genJson,
            encode          = j -> j,
            decode          = (_, j) -> Some(j)
        })

    pub def oneOf(allowed: List[String]): Codec[String] = {
        let Codec.Codec(base) = string();
        let ex = match List.head(allowed) {
            case Some(first) => JString(first)
            case None        => JString("")
        };
        let choices = String.intercalate(", ", allowed);
        let allowedVec = List.toVector(allowed);
        Codec.Codec({
            schema          = OpenApi.enumSchema(allowed),
            constraints     = List.append(base#constraints, Constraint.OneOf(allowed) :: Nil),
            example         = ex,
            invalidExamples = List.append(base#invalidExamples,
                ("value not in allowed enum", JString("__invalid_enum_value__")) :: Nil
            ),
            generate        = seed -> Gen.genOneOf(seed, allowedVec),
            decode          = (field, j) -> match (base#decode)(field, j) {
                case None => None
                case Some(s) =>
                    if (List.memberOf(s, allowed)) Some(s)
                    else {
                        Validate.addError(field, "Must be one of: ${choices}");
                        None
                    }
            }
            | base
        })
    }

    // --- Collection & Combinator Codecs ---

    pub def list(itemCodec: Codec[a]): Codec[List[a]] = {
        let Codec.Codec(ic) = itemCodec;
        Codec.Codec({
            name            = None,
            description     = None,
            schema          = OpenApi.arraySchema(ic#schema),
            fields          = Nil,
            constraints     = Nil,
            example         = JArray(Vector#{ic#example}),
            invalidExamples = ("expected array, got string", JString("not-an-array")) :: Nil,
            generate        = seed -> Gen.genList(seed, ic#generate),
            encode          = xs -> JArray(List.toVector(List.map(ic#encode, xs))),
            decode          = (field, j) -> match j {
                case JArray(elems) =>
                    def loop(idx: Int32, rem: List[Json], acc: List[a], ok: Bool): Option[List[a]] \ Validate =
                        match rem {
                            case Nil => if (ok) Some(List.reverse(acc)) else None
                            case item :: rest =>
                                match (ic#decode)("${field}[${idx}]", item) {
                                    case Some(v) => loop(idx + 1, rest, v :: acc, ok)
                                    case None    => loop(idx + 1, rest, acc, false)
                                }
                        };
                    loop(0, Vector.toList(elems), Nil, true)
                case _ =>
                    Validate.addError(field, "Must be an array");
                    None
            }
        })
    }

    pub def nullable(inner: Codec[a]): Codec[Option[a]] = {
        let Codec.Codec(c) = inner;
        Codec.Codec({
            name            = Option.map(n -> "${n}OrNull", c#name),
            description     = c#description,
            schema          = OpenApi.nullableSchema(c#schema),
            fields          = c#fields,
            constraints     = c#constraints,
            example         = c#example,
            invalidExamples = c#invalidExamples,
            generate        = seed -> Gen.genNullable(seed, c#generate),
            encode          = opt -> match opt {
                case None    => JNull
                case Some(v) => (c#encode)(v)
            },
            decode          = (field, j) -> match j {
                case JNull => Some(None)
                case _     => Option.map(Some, (c#decode)(field, j))
            }
        })
    }

    ///
    /// Transforms a `Codec[a]` into a `Codec[b]` via a bijective pair `(toTarget, fromTarget)`.
    ///
    pub def map(toTarget: a -> b, fromTarget: b -> a, inner: Codec[a]): Codec[b] = {
        let Codec.Codec(c) = inner;
        Codec.Codec({
            name            = c#name,
            description     = c#description,
            schema          = c#schema,
            fields          = c#fields,
            constraints     = c#constraints,
            example         = c#example,
            invalidExamples = c#invalidExamples,
            generate        = seed -> toTarget((c#generate)(seed)),
            encode          = b -> (c#encode)(fromTarget(b)),
            decode          = (field, j) -> Option.map(toTarget, (c#decode)(field, j))
        })
    }

    ///
    /// Attaches a custom domain predicate refinement to any `Codec[a]`.
    /// Generative sampling automatically searches up to 32 derived seeds to satisfy `pred`.
    ///
    pub def refine(label: String, pred: a -> Bool, errMsg: String, inner: Codec[a]): Codec[a] = {
        let Codec.Codec(c) = inner;
        Codec.Codec({
            constraints = List.append(c#constraints, Constraint.Custom(label) :: Nil),
            generate    = seed -> Gen.genRefined(seed, pred, c#generate),
            decode      = (field, j) -> match (c#decode)(field, j) {
                case None => None
                case Some(v) =>
                    if (pred(v)) Some(v)
                    else {
                        Validate.addError(field, errMsg);
                        None
                    }
            }
            | c
        })
    }

    // --- Constraint Refinements (Pipe-Friendly) ---

    pub def minLength(min: Int32, codec: Codec[String]): Codec[String] = {
        let Codec.Codec(c) = codec;
        let badStr = if (min <= 1) "" else String.repeat(min - 1, "a");
        let nextConstraints = List.append(c#constraints, Constraint.MinLength(min) :: Nil);
        let goodExample = match c#example {
            case JString(s) if String.length(s) >= min => c#example
            case _                                     => JString(Gen.genStringForConstraints(1i64, nextConstraints))
        };
        let nextInvalids = if (min <= 0)
            c#invalidExamples
        else
            List.append(c#invalidExamples, ("shorter than minLength ${min}", JString(badStr)) :: Nil);
        Codec.Codec({
            schema          = OpenApi.withSchemaKeywords(("minLength", ToJson.toJson(min)) :: Nil, c#schema),
            constraints     = nextConstraints,
            example         = goodExample,
            invalidExamples = nextInvalids,
            generate        = seed -> {
                let cand = (c#generate)(seed);
                if (String.length(cand) >= min) cand
                else Gen.genStringForConstraints(seed, nextConstraints)
            },
            decode          = (field, j) -> match (c#decode)(field, j) {
                case None => None
                case Some(s) =>
                    if (String.length(s) < min) {
                        Validate.addError(field, "Must be at least ${min} characters");
                        None
                    } else Some(s)
            }
            | c
        })
    }

    pub def maxLength(max: Int32, codec: Codec[String]): Codec[String] = {
        let Codec.Codec(c) = codec;
        let nextConstraints = List.append(c#constraints, Constraint.MaxLength(max) :: Nil);
        let goodExample = match c#example {
            case JString(s) if String.length(s) <= max => c#example
            case _                                     => JString(Gen.genStringForConstraints(1i64, nextConstraints))
        };
        let nextInvalids = if (max >= 0 and max <= 65536)
            List.append(c#invalidExamples, ("longer than maxLength ${max}", JString(String.repeat(max + 1, "x"))) :: Nil)
        else
            c#invalidExamples;
        Codec.Codec({
            schema          = OpenApi.withSchemaKeywords(("maxLength", ToJson.toJson(max)) :: Nil, c#schema),
            constraints     = nextConstraints,
            example         = goodExample,
            invalidExamples = nextInvalids,
            generate        = seed -> {
                let cand = (c#generate)(seed);
                if (String.length(cand) <= max) cand
                else Gen.genStringForConstraints(seed, nextConstraints)
            },
            decode          = (field, j) -> match (c#decode)(field, j) {
                case None => None
                case Some(s) =>
                    if (String.length(s) > max) {
                        Validate.addError(field, "Must be at most ${max} characters");
                        None
                    } else Some(s)
            }
            | c
        })
    }

    pub def minInt(min: Int32, codec: Codec[Int32]): Codec[Int32] = {
        let Codec.Codec(c) = codec;
        let nextConstraints = List.append(c#constraints, Constraint.MinInt(min) :: Nil);
        let goodEx = match (FromJson.fromJson(c#example): Result[_, Int32]) {
            case Ok(n) if n >= min => c#example
            case _                 => ToJson.toJson(min)
        };
        let nextInvalids = if (min > Int32.minValue())
            List.append(c#invalidExamples, ("below minimum ${min}", ToJson.toJson(min - 1)) :: Nil)
        else
            c#invalidExamples;
        Codec.Codec({
            schema          = OpenApi.withSchemaKeywords(("minimum", ToJson.toJson(min)) :: Nil, c#schema),
            constraints     = nextConstraints,
            example         = goodEx,
            invalidExamples = nextInvalids,
            generate        = seed -> {
                let cand = (c#generate)(seed);
                if (cand >= min) cand
                else Gen.genInt32ForConstraints(seed, nextConstraints)
            },
            decode          = (field, j) -> match (c#decode)(field, j) {
                case None => None
                case Some(n) =>
                    if (n < min) {
                        Validate.addError(field, "Must be at least ${min}");
                        None
                    } else Some(n)
            }
            | c
        })
    }

    pub def maxInt(max: Int32, codec: Codec[Int32]): Codec[Int32] = {
        let Codec.Codec(c) = codec;
        let nextConstraints = List.append(c#constraints, Constraint.MaxInt(max) :: Nil);
        let goodEx = match (FromJson.fromJson(c#example): Result[_, Int32]) {
            case Ok(n) if n <= max => c#example
            case _                 => ToJson.toJson(max)
        };
        let nextInvalids = if (max < Int32.maxValue())
            List.append(c#invalidExamples, ("above maximum ${max}", ToJson.toJson(max + 1)) :: Nil)
        else
            c#invalidExamples;
        Codec.Codec({
            schema          = OpenApi.withSchemaKeywords(("maximum", ToJson.toJson(max)) :: Nil, c#schema),
            constraints     = nextConstraints,
            example         = goodEx,
            invalidExamples = nextInvalids,
            generate        = seed -> {
                let cand = (c#generate)(seed);
                if (cand <= max) cand
                else Gen.genInt32ForConstraints(seed, nextConstraints)
            },
            decode          = (field, j) -> match (c#decode)(field, j) {
                case None => None
                case Some(n) =>
                    if (n > max) {
                        Validate.addError(field, "Must be at most ${max}");
                        None
                    } else Some(n)
            }
            | c
        })
    }

    pub def positiveInt(codec: Codec[Int32]): Codec[Int32] =
        minInt(1, codec)

    pub def minInt64(min: Int64, codec: Codec[Int64]): Codec[Int64] = {
        let Codec.Codec(c) = codec;
        let nextConstraints = List.append(c#constraints, Constraint.MinInt64(min) :: Nil);
        let goodEx = match (FromJson.fromJson(c#example): Result[_, Int64]) {
            case Ok(n) if n >= min => c#example
            case _                 => ToJson.toJson(min)
        };
        let nextInvalids = if (min > Int64.minValue())
            List.append(c#invalidExamples, ("below minimum ${min}", ToJson.toJson(min - 1i64)) :: Nil)
        else
            c#invalidExamples;
        Codec.Codec({
            schema          = OpenApi.withSchemaKeywords(("minimum", ToJson.toJson(min)) :: Nil, c#schema),
            constraints     = nextConstraints,
            example         = goodEx,
            invalidExamples = nextInvalids,
            generate        = seed -> {
                let cand = (c#generate)(seed);
                if (cand >= min) cand
                else Gen.genInt64ForConstraints(seed, nextConstraints)
            },
            decode          = (field, j) -> match (c#decode)(field, j) {
                case None => None
                case Some(n) =>
                    if (n < min) {
                        Validate.addError(field, "Must be at least ${min}");
                        None
                    } else Some(n)
            }
            | c
        })
    }

    pub def maxInt64(max: Int64, codec: Codec[Int64]): Codec[Int64] = {
        let Codec.Codec(c) = codec;
        let nextConstraints = List.append(c#constraints, Constraint.MaxInt64(max) :: Nil);
        let goodEx = match (FromJson.fromJson(c#example): Result[_, Int64]) {
            case Ok(n) if n <= max => c#example
            case _                 => ToJson.toJson(max)
        };
        let nextInvalids = if (max < Int64.maxValue())
            List.append(c#invalidExamples, ("above maximum ${max}", ToJson.toJson(max + 1i64)) :: Nil)
        else
            c#invalidExamples;
        Codec.Codec({
            schema          = OpenApi.withSchemaKeywords(("maximum", ToJson.toJson(max)) :: Nil, c#schema),
            constraints     = nextConstraints,
            example         = goodEx,
            invalidExamples = nextInvalids,
            generate        = seed -> {
                let cand = (c#generate)(seed);
                if (cand <= max) cand
                else Gen.genInt64ForConstraints(seed, nextConstraints)
            },
            decode          = (field, j) -> match (c#decode)(field, j) {
                case None => None
                case Some(n) =>
                    if (n > max) {
                        Validate.addError(field, "Must be at most ${max}");
                        None
                    } else Some(n)
            }
            | c
        })
    }

    pub def positiveInt64(codec: Codec[Int64]): Codec[Int64] =
        minInt64(1i64, codec)

    pub def nonEmptyList(codec: Codec[List[a]]): Codec[List[a]] = {
        let Codec.Codec(c) = codec;
        Codec.Codec({
            schema          = OpenApi.withSchemaKeywords(("minItems", ToJson.toJson(1)) :: Nil, c#schema),
            constraints     = List.append(c#constraints, Constraint.NonEmptyList :: Nil),
            invalidExamples = List.append(c#invalidExamples,
                ("empty array", JArray(Vector.empty())) :: Nil
            ),
            generate        = seed -> Gen.genNonEmptyList(seed, codec),
            decode          = (field, j) -> match (c#decode)(field, j) {
                case None => None
                case Some(xs) =>
                    if (List.isEmpty(xs)) {
                        Validate.addError(field, "Must contain at least one item");
                        None
                    } else Some(xs)
            }
            | c
        })
    }

    // --- Metadata & Generator Customization ---

    pub def withName(name: String, codec: Codec[a]): Codec[a] = {
        let Codec.Codec(c) = codec;
        Codec.Codec({ name = Some(name) | c })
    }

    pub def withDescription(desc: String, codec: Codec[a]): Codec[a] = {
        let Codec.Codec(c) = codec;
        Codec.Codec({
            description = Some(desc),
            schema      = OpenApi.withSchemaDescription(desc, c#schema)
            | c
        })
    }

    pub def withExample(sample: a, codec: Codec[a]): Codec[a] = {
        let Codec.Codec(c) = codec;
        Codec.Codec({ example = (c#encode)(sample) | c })
    }

    pub def withInvalidExample(label: String, bad: Json, codec: Codec[a]): Codec[a] = {
        let Codec.Codec(c) = codec;
        Codec.Codec({ invalidExamples = List.append(c#invalidExamples, (label, bad) :: Nil) | c })
    }

    ///
    /// Overrides the deterministic random value generator for `codec`.
    ///
    pub def withGenerator(gen: Int64 -> a, codec: Codec[a]): Codec[a] = {
        let Codec.Codec(c) = codec;
        Codec.Codec({ generate = gen | c })
    }

    // --- Curried Object Codec Builder ---

    pub def obj(name: String, ctor: ctor): ObjCodec[whole, ctor] =
        ObjCodec.ObjCodec({
            name             = name,
            description      = None,
            fieldCount       = 0,
            revFields        = Nil,
            revExampleFields = Nil,
            revFieldInvalids = Nil,
            generateCtor     = _ -> ctor,
            encodeFieldsRev  = _ -> Nil,
            decodeCtor       = j -> match j {
                case JObject(_) => Some(ctor)
                case _ =>
                    Validate.addError("$", "Expected a JSON object");
                    None
            }
        })

    pub def objDescription(desc: String, acc: ObjCodec[whole, ctor]): ObjCodec[whole, ctor] = {
        let ObjCodec.ObjCodec(r) = acc;
        ObjCodec.ObjCodec({ description = Some(desc) | r })
    }

    pub def reqField(
        fieldName: String,
        getter: whole -> f,
        fieldCodec: Codec[f],
        acc: ObjCodec[whole, f -> rest]
    ): ObjCodec[whole, rest] =
        reqFieldInternal(fieldName, None, getter, fieldCodec, acc)

    pub def reqFieldDoc(
        fieldName: String,
        desc: String,
        getter: whole -> f,
        fieldCodec: Codec[f],
        acc: ObjCodec[whole, f -> rest]
    ): ObjCodec[whole, rest] =
        reqFieldInternal(fieldName, Some(desc), getter, fieldCodec, acc)

    def reqFieldInternal(
        fieldName: String,
        descOpt: Option[String],
        getter: whole -> f,
        fieldCodec: Codec[f],
        acc: ObjCodec[whole, f -> rest]
    ): ObjCodec[whole, rest] = {
        let ObjCodec.ObjCodec(r) = acc;
        let Codec.Codec(fc) = fieldCodec;
        let idx = r#fieldCount + 1;
        let effDesc = match descOpt {
            case Some(d) => Some(d)
            case None    => fc#description
        };
        let effSchema = match descOpt {
            case Some(d) => OpenApi.withSchemaDescription(d, fc#schema)
            case None    => fc#schema
        };
        let fm = FieldMeta.FieldMeta({
            name        = fieldName,
            required    = true,
            description = effDesc,
            schema      = effSchema,
            constraints = fc#constraints,
            example     = fc#example
        });
        let allowsNull = schemaAllowsNull(fc#schema);
        ObjCodec.ObjCodec({
            name             = r#name,
            description      = r#description,
            fieldCount       = idx,
            revFields        = fm :: r#revFields,
            revExampleFields = (fieldName, fc#example) :: r#revExampleFields,
            revFieldInvalids = (fieldName, true, fc#invalidExamples) :: r#revFieldInvalids,
            generateCtor     = seed -> {
                let fn = (r#generateCtor)(seed);
                let fieldSeed = Gen.mixSeed(seed, Int32.toInt64(idx * 131));
                fn((fc#generate)(fieldSeed))
            },
            encodeFieldsRev  = w -> {
                let prev = (r#encodeFieldsRev)(w);
                (fieldName, (fc#encode)(getter(w))) :: prev
            },
            decodeCtor       = j -> {
                let fnOpt = (r#decodeCtor)(j);
                match j {
                    case JObject(m) =>
                        let valOpt = match Map.get(fieldName, m) {
                            case None =>
                                Validate.addError(fieldName, "This field is required");
                                None
                            case Some(JNull) if not allowsNull =>
                                Validate.addError(fieldName, "This field is required");
                                None
                            case Some(vJson) =>
                                (fc#decode)(fieldName, vJson)
                        };
                        match (fnOpt, valOpt) {
                            case (Some(fn), Some(v)) => Some(fn(v))
                            case _                   => None
                        }
                    case _ => None
                }
            }
        })
    }

    pub def optField(
        fieldName: String,
        getter: whole -> Option[f],
        fieldCodec: Codec[f],
        acc: ObjCodec[whole, Option[f] -> rest]
    ): ObjCodec[whole, rest] =
        optFieldInternal(fieldName, None, getter, fieldCodec, acc)

    pub def optFieldDoc(
        fieldName: String,
        desc: String,
        getter: whole -> Option[f],
        fieldCodec: Codec[f],
        acc: ObjCodec[whole, Option[f] -> rest]
    ): ObjCodec[whole, rest] =
        optFieldInternal(fieldName, Some(desc), getter, fieldCodec, acc)

    def optFieldInternal(
        fieldName: String,
        descOpt: Option[String],
        getter: whole -> Option[f],
        fieldCodec: Codec[f],
        acc: ObjCodec[whole, Option[f] -> rest]
    ): ObjCodec[whole, rest] = {
        let ObjCodec.ObjCodec(r) = acc;
        let Codec.Codec(fc) = fieldCodec;
        let idx = r#fieldCount + 1;
        let effDesc = match descOpt {
            case Some(d) => Some(d)
            case None    => fc#description
        };
        let effSchema = match descOpt {
            case Some(d) => OpenApi.withSchemaDescription(d, fc#schema)
            case None    => fc#schema
        };
        let fm = FieldMeta.FieldMeta({
            name        = fieldName,
            required    = false,
            description = effDesc,
            schema      = effSchema,
            constraints = fc#constraints,
            example     = fc#example
        });
        ObjCodec.ObjCodec({
            name             = r#name,
            description      = r#description,
            fieldCount       = idx,
            revFields        = fm :: r#revFields,
            revExampleFields = (fieldName, fc#example) :: r#revExampleFields,
            revFieldInvalids = (fieldName, false, fc#invalidExamples) :: r#revFieldInvalids,
            generateCtor     = seed -> {
                let fn = (r#generateCtor)(seed);
                let fieldSeed = Gen.mixSeed(seed, Int32.toInt64(idx * 131));
                let optVal = Gen.genOptionalField(fieldSeed, fc#generate);
                fn(optVal)
            },
            encodeFieldsRev  = w -> {
                let prev = (r#encodeFieldsRev)(w);
                match getter(w) {
                    case None    => prev
                    case Some(v) => (fieldName, (fc#encode)(v)) :: prev
                }
            },
            decodeCtor       = j -> {
                let fnOpt = (r#decodeCtor)(j);
                match j {
                    case JObject(m) =>
                        let valOpt = match Map.get(fieldName, m) {
                            case None        => Some(None)
                            case Some(JNull) => Some(None)
                            case Some(vJson) => Option.map(Some, (fc#decode)(fieldName, vJson))
                        };
                        match (fnOpt, valOpt) {
                            case (Some(fn), Some(v)) => Some(fn(v))
                            case _                   => None
                        }
                    case _ => None
                }
            }
        })
    }

    pub def finish(acc: ObjCodec[whole, whole]): Codec[whole] = {
        let ObjCodec.ObjCodec(r) = acc;
        let orderedFields = List.reverse(r#revFields);
        let baseExample = List.reverse(r#revExampleFields);
        let orderedFieldInvalids = List.reverse(r#revFieldInvalids);
        let schemaFields = List.map(fm -> {
            let FieldMeta.FieldMeta(f) = fm;
            (f#name, f#schema, f#required)
        }, orderedFields);
        let baseObjSchema = OpenApi.objectSchema(schemaFields);
        let objSchema = match r#description {
            case Some(d) => OpenApi.withSchemaDescription(d, baseObjSchema)
            case None    => baseObjSchema
        };
        let encodeFieldsRev = r#encodeFieldsRev;

        Codec.Codec({
            name            = Some(r#name),
            description     = r#description,
            schema          = objSchema,
            fields          = orderedFields,
            constraints     = Nil,
            example         = JObject(List.toMap(baseExample)),
            invalidExamples = Gen.synthesizeObjectInvalids(baseExample, orderedFieldInvalids),
            generate        = r#generateCtor,
            encode          = w -> JObject(List.toMap(List.reverse(encodeFieldsRev(w)))),
            decode          = (_, j) -> (r#decodeCtor)(j)
        })
    }

    // --- JSON Execution ---

    pub def encode(codec: Codec[a], value: a): Json = {
        let Codec.Codec(c) = codec;
        (c#encode)(value)
    }

    pub def encodeString(codec: Codec[a], value: a): String =
        Json.toCompactString(encode(codec, value))

    pub def decode(codec: Codec[a], j: Json): Result[ValidationErrors, a] = {
        let Codec.Codec(c) = codec;
        let (valOpt, errs) = Validate.collect(() -> (c#decode)("$", j));
        if (ValidationError.nonEmpty(errs))
            Err(errs)
        else
            match valOpt {
                case Some(v) => Ok(v)
                case None    => Err(ValidationError.add("$", "Invalid value", errs))
            }
    }

    pub def decodeOrFail(codec: Codec[a], j: Json): a \ ValidationError =
        match decode(codec, j) {
            case Ok(v)     => v
            case Err(errs) => ValidationError.fail(errs)
        }

    pub def decodeJsonStringOrFail(codec: Codec[a], raw: String): a \ {HttpError, ValidationError} = {
        let j = match Json.parse(raw) {
            case Ok(v)    => v
            case Err(err) => HttpError.badRequest("Invalid JSON: ${err}")
        };
        decodeOrFail(codec, j)
    }

    // --- HTML Form & Scalar Path/Query (`application/x-www-form-urlencoded`) Execution ---

    ///
    /// Encodes a domain value into a `Map[String, String]` of field names to string values.
    ///
    pub def encodeFormMap(codec: Codec[a], value: a): Map[String, String] =
        Form.encodeFormMap(codec, value)

    ///
    /// Encodes a domain value into an `application/x-www-form-urlencoded` string using
    /// the object fields declared on `codec`.
    ///
    pub def encodeFormString(codec: Codec[a], value: a): String =
        Form.encodeFormString(codec, value)

    ///
    /// Encodes a scalar domain value (`Int64`, `Int32`, `String`, `Bool`, etc.) into a plain
    /// text segment suitable for URL path parameters, query parameters, or HTML attributes.
    ///
    pub def encodeText(codec: Codec[a], value: a): String =
        Form.encodeText(codec, value)

    ///
    /// Decodes and validates a single raw text segment (such as a URL `:param` or query parameter)
    /// against a scalar `codec`, coercing integers/numbers/booleans and checking all constraints.
    ///
    pub def decodeText(fieldName: String, codec: Codec[a], rawVal: String): Result[ValidationErrors, a] =
        Form.decodeText(fieldName, codec, rawVal)

    ///
    /// Decodes and validates a parsed HTML form or query `Map[String, String]` against `codec`,
    /// coercing integer, number, and boolean fields according to `codec`'s declared field schemas
    /// and accumulating all field errors via `Weft.Validate`.
    ///
    pub def decodeFormMap(codec: Codec[a], formMap: Map[String, String]): Result[ValidationErrors, a] =
        Form.decodeFormMap(codec, formMap)

    ///
    /// Validates a `Map[String, String]` (such as `Req.formParams()` or `Req.queryParams()`)
    /// against `codec`, raising `ValidationError` (`422`) on failure.
    ///
    pub def decodeFormMapOrFail(codec: Codec[a], formMap: Map[String, String]): a \ ValidationError =
        Form.decodeFormMapOrFail(codec, formMap)

    ///
    /// Decodes and validates a multi-value HTML form or query `Map[String, List[String]]`
    /// (supporting repeated keys for `Codec.list(...)` fields) against `codec`.
    ///
    pub def decodeFormMultiMap(codec: Codec[a], formMap: Map[String, List[String]]): Result[ValidationErrors, a] =
        Form.decodeFormMultiMap(codec, formMap)

    pub def decodeFormMultiMapOrFail(codec: Codec[a], formMap: Map[String, List[String]]): a \ ValidationError =
        Form.decodeFormMultiMapOrFail(codec, formMap)

    ///
    /// Parses a raw `application/x-www-form-urlencoded` body and validates it against `codec`
    /// (`422 Unprocessable Entity` via `ValidationError` on failure).
    ///
    pub def decodeFormStringOrFail(codec: Codec[a], rawFormBody: String): a \ ValidationError =
        Form.decodeFormStringOrFail(codec, rawFormBody)

    ///
    /// Synthesizes invalid `application/x-www-form-urlencoded` payloads from `codec`'s
    /// negative boundary cases (skipping structural JSON-only cases such as non-object root arrays
    /// or type mismatches on `String` fields where form values are always strings).
    ///
    pub def invalidFormExamples(codec: Codec[a]): List[(String, String)] =
        Form.invalidFormExamples(codec)

    // --- Generative Sampling & Deterministic PRNG ---

    ///
    /// Deterministically generates a valid domain value satisfying `codec` from `seed`.
    ///
    pub def generate(seed: Int64, codec: Codec[a]): a =
        Gen.generate(seed, codec)

    ///
    /// Deterministically generates a valid `Json` payload satisfying `codec` from `seed`.
    ///
    pub def generateJson(seed: Int64, codec: Codec[a]): Json =
        Gen.generateJson(seed, codec)

    ///
    /// Deterministically generates `count` diverse valid domain values from `seed`.
    ///
    pub def samples(seed: Int64, count: Int32, codec: Codec[a]): List[a] =
        Gen.samples(seed, count, codec)

    ///
    /// Deterministically generates `count` diverse valid `Json` payloads from `seed`.
    ///
    pub def sampleJsons(seed: Int64, count: Int32, codec: Codec[a]): List[Json] =
        Gen.sampleJsons(seed, count, codec)

    pub def mixSeed(seed: Int64, salt: Int64): Int64 =
        Gen.mixSeed(seed, salt)

    ///
    /// Deterministic uniform index in `[0, bound - 1]` for `bound > 0`.
    ///
    pub def randIndex(seed: Int64, bound: Int32): Int32 =
        Gen.randIndex(seed, bound)

    // --- Introspection ---

    pub def name(codec: Codec[a]): Option[String] =
        let Codec.Codec(c) = codec;
        c#name

    pub def description(codec: Codec[a]): Option[String] =
        let Codec.Codec(c) = codec;
        c#description

    pub def schema(codec: Codec[a]): Schema =
        let Codec.Codec(c) = codec;
        c#schema

    pub def fields(codec: Codec[a]): List[FieldMeta] =
        let Codec.Codec(c) = codec;
        c#fields

    pub def constraints(codec: Codec[a]): List[Constraint] =
        let Codec.Codec(c) = codec;
        c#constraints

    pub def example(codec: Codec[a]): Json =
        Gen.example(codec)

    pub def invalidExamples(codec: Codec[a]): List[(String, Json)] =
        Gen.invalidExamples(codec)

    pub def schemaMeta(codec: Codec[a]): SchemaMeta = {
        let Codec.Codec(c) = codec;
        SchemaMeta.SchemaMeta({
            name        = Option.getWithDefault("Anonymous", c#name),
            description = c#description,
            schema      = c#schema,
            fields      = c#fields,
            constraints = c#constraints,
            example     = c#example
        })
    }

    // --- FieldMeta & SchemaMeta Accessors ---

    pub def fieldName(fm: FieldMeta): String                  = let FieldMeta.FieldMeta(r) = fm; r#name
    pub def fieldRequired(fm: FieldMeta): Bool                = let FieldMeta.FieldMeta(r) = fm; r#required
    pub def fieldDescription(fm: FieldMeta): Option[String]   = let FieldMeta.FieldMeta(r) = fm; r#description
    pub def fieldSchema(fm: FieldMeta): Schema                = let FieldMeta.FieldMeta(r) = fm; r#schema
    pub def fieldConstraints(fm: FieldMeta): List[Constraint] = let FieldMeta.FieldMeta(r) = fm; r#constraints
    pub def fieldExample(fm: FieldMeta): Json                 = let FieldMeta.FieldMeta(r) = fm; r#example

    pub def metaName(sm: SchemaMeta): String                  = let SchemaMeta.SchemaMeta(r) = sm; r#name
    pub def metaDescription(sm: SchemaMeta): Option[String]   = let SchemaMeta.SchemaMeta(r) = sm; r#description
    pub def metaSchema(sm: SchemaMeta): Schema                = let SchemaMeta.SchemaMeta(r) = sm; r#schema
    pub def metaFields(sm: SchemaMeta): List[FieldMeta]       = let SchemaMeta.SchemaMeta(r) = sm; r#fields
    pub def metaConstraints(sm: SchemaMeta): List[Constraint] = let SchemaMeta.SchemaMeta(r) = sm; r#constraints
    pub def metaExample(sm: SchemaMeta): Json                 = let SchemaMeta.SchemaMeta(r) = sm; r#example

    // --- Internal Validation Helpers ---

    def schemaAllowsNull(s: Schema): Bool = match s {
        case Schema.Nullable(_)         => true
        case Schema.Annotated(inner, _) => schemaAllowsNull(inner)
        case Schema.Raw(JObject(m)) if Map.isEmpty(m) => true
        case _                          => false
    }

    def isHexChar(c: Char): Bool =
        (c >= '0' and c <= '9') or (c >= 'a' and c <= 'f') or (c >= 'A' and c <= 'F')

    def isValidUuid(s: String): Bool =
        if (String.length(s) != 36) false
        else {
            def check(i: Int32): Bool =
                if (i >= 36) true
                else {
                    let c = String.charAt(i, s);
                    if (i == 8 or i == 13 or i == 18 or i == 23)
                        if (c == '-') check(i + 1) else false
                    else
                        if (isHexChar(c)) check(i + 1) else false
                };
            check(0)
        }

    def parseFixedDigits(s: String, start: Int32, count: Int32): Option[Int32] = {
        let len = String.length(s);
        if (start < 0 or start + count > len) None
        else {
            def loop(i: Int32, acc: Int32): Option[Int32] =
                if (i >= start + count) Some(acc)
                else {
                    let c = String.charAt(i, s);
                    if (c >= '0' and c <= '9')
                        loop(i + 1, acc * 10 + (Char.toBmpCodePoint(c) - 48))
                    else None
                };
            loop(start, 0)
        }
    }

    def isLeapYear(y: Int32): Bool =
        (Int32.modulo(y, 4) == 0 and Int32.modulo(y, 100) != 0) or Int32.modulo(y, 400) == 0

    def daysInMonth(year: Int32, month: Int32): Int32 = match month {
        case 1  => 31
        case 2  => if (isLeapYear(year)) 29 else 28
        case 3  => 31
        case 4  => 30
        case 5  => 31
        case 6  => 30
        case 7  => 31
        case 8  => 31
        case 9  => 30
        case 10 => 31
        case 11 => 30
        case 12 => 31
        case _  => 0
    }

    ///
    /// Validates RFC 3339 / ISO-8601 date-time strings:
    /// `YYYY-MM-DD[T|t]HH:MM:SS(.fraction)?(Z|z|[+-]HH:MM)`.
    ///
    def isValidIsoDateTime(s: String): Bool = {
        let len = String.length(s);
        if (len < 20) false
        else if (String.charAt(4, s) != '-' or String.charAt(7, s) != '-' or
                 (String.charAt(10, s) != 'T' and String.charAt(10, s) != 't') or
                 String.charAt(13, s) != ':' or String.charAt(16, s) != ':')
            false
        else {
            match (
                parseFixedDigits(s, 0, 4),
                parseFixedDigits(s, 5, 2),
                parseFixedDigits(s, 8, 2),
                parseFixedDigits(s, 11, 2),
                parseFixedDigits(s, 14, 2),
                parseFixedDigits(s, 17, 2)
            ) {
                case (Some(yr), Some(mo), Some(dy), Some(hr), Some(mn), Some(sc)) =>
                    let dateOk = mo >= 1 and mo <= 12 and dy >= 1 and dy <= daysInMonth(yr, mo);
                    let timeOk = hr >= 0 and hr <= 23 and mn >= 0 and mn <= 59 and sc >= 0 and sc <= 60;
                    if (not (dateOk and timeOk)) false
                    else {
                        // Optional fractional seconds (.d+)
                        def skipFrac(i: Int32): Int32 =
                            if (i < len and String.charAt(i, s) >= '0' and String.charAt(i, s) <= '9')
                                skipFrac(i + 1)
                            else i;
                        let tzStart =
                            if (19 < len and String.charAt(19, s) == '.') {
                                let afterDigits = skipFrac(20);
                                if (afterDigits == 20) -1 else afterDigits
                            } else 19;
                        if (tzStart < 0 or tzStart >= len) false
                        else {
                            let tzCh = String.charAt(tzStart, s);
                            if ((tzCh == 'Z' or tzCh == 'z') and tzStart + 1 == len) true
                            else if ((tzCh == '+' or tzCh == '-') and tzStart + 6 == len and String.charAt(tzStart + 3, s) == ':') {
                                match (parseFixedDigits(s, tzStart + 1, 2), parseFixedDigits(s, tzStart + 4, 2)) {
                                    case (Some(oh), Some(om)) => oh >= 0 and oh <= 23 and om >= 0 and om <= 59
                                    case _                    => false
                                }
                            } else false
                        }
                    }
                case _ => false
            }
        }
    }

    def isValidEmail(s: String): Bool = {
        let hasSpace = String.exists(Char.isWhitespace, s);
        if (hasSpace)
            false
        else
            match String.indexOfLeft({substr = "@"}, s) {
                case None => false
                case Some(atIdx) =>
                    let local = String.sliceLeft({end = atIdx}, s);
                    let domain = String.sliceRight({start = atIdx + 1}, s);
                    let extraAt = String.contains({substr = "@"}, domain);
                    if (String.isEmpty(local) or String.isEmpty(domain) or extraAt)
                        false
                    else
                        match String.indexOfRight({substr = "."}, domain) {
                            case Some(dotIdx) => dotIdx > 0 and dotIdx + 1 < String.length(domain)
                            case None         => false
                        }
            }
    }

}
