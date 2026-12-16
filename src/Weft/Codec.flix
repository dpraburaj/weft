pub mod Weft.Codec {
    use Weft.Codec
    use Weft.Codec.Constraint
    use Weft.Codec.FieldMeta
    use Weft.Codec.ObjCodec
    use Weft.Codec.SchemaMeta
    use Weft.HttpError
    use Weft.Json
    use Weft.OpenApi
    use Weft.OpenApi.Schema
    use Weft.Url
    use Weft.Validate
    use Weft.ValidationError
    use Weft.ValidationErrors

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
            name          = String,
            description   = Option[String],
            fieldCount    = Int32,
            fields        = List[FieldMeta],
            exampleFields = List[(String, Json)],
            fieldInvalids = List[(String, Bool, List[(String, Json)])],
            generateCtor  = Int64 -> ctor,
            encodeFields  = whole -> List[(String, Json)],
            decodeCtor    = Json -> Option[ctor] \ Validate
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
            example         = Json.obj(Nil),
            invalidExamples = Nil,
            generate        = _ -> (),
            encode          = _ -> Json.obj(Nil),
            decode          = (_, _) -> Some(())
        })

    pub def string(): Codec[String] =
        Codec.Codec({
            name            = None,
            description     = None,
            schema          = OpenApi.stringSchema(),
            fields          = Nil,
            constraints     = Nil,
            example         = Json.str("example"),
            invalidExamples = ("expected string, got integer", Json.int(123)) :: Nil,
            generate        = seed -> genStringForConstraints(seed, Nil),
            encode          = Json.str,
            decode          = (field, j) -> match Json.asString(j) {
                case Some(s) => Some(s)
                case None =>
                    Validate.addError(field, "Must be a string");
                    None
            }
        })

    pub def nonEmptyString(): Codec[String] = {
        let Codec.Codec(base) = string();
        let nextConstraints = List.append(base#constraints, Constraint.NonEmpty :: Nil);
        Codec.Codec({
            constraints     = nextConstraints,
            example         = Json.str("sample"),
            invalidExamples = List.append(base#invalidExamples,
                ("empty string", Json.str("")) ::
                ("whitespace-only string", Json.str("   ")) :: Nil
            ),
            generate        = seed -> genStringForConstraints(seed, nextConstraints),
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
            example         = Json.str("ada@example.com"),
            invalidExamples = List.append(base#invalidExamples,
                ("invalid email format", Json.str("not-an-email")) :: Nil
            ),
            generate        = seed -> genStringForConstraints(seed, nextConstraints),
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
            schema          = OpenApi.rawSchema(Json.obj(("type", Json.str("string")) :: ("format", Json.str("uri")) :: Nil)),
            constraints     = nextConstraints,
            example         = Json.str("https://example.com"),
            invalidExamples = List.append(base#invalidExamples,
                ("invalid http(s) URL", Json.str("ftp://invalid")) :: Nil
            ),
            generate        = seed -> genStringForConstraints(seed, nextConstraints),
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
            example         = Json.str("550e8400-e29b-41d4-a716-446655440000"),
            invalidExamples = List.append(base#invalidExamples,
                ("invalid uuid length", Json.str("not-a-uuid")) :: Nil
            ),
            generate        = seed -> genUuid(seed),
            decode          = (field, j) -> match (base#decode)(field, j) {
                case None => None
                case Some(s) =>
                    if (String.length(s) == 36 and String.contains({substr = "-"}, s)) Some(s)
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
            example         = Json.str("2026-01-15T10:30:00Z"),
            generate        = seed -> {
                let day = 1 + randIndex(mixSeed(seed, 1i64), 28);
                let hour = 10 + randIndex(mixSeed(seed, 2i64), 13);
                let dayStr = if (day < 10) "0${day}" else "${day}";
                "2026-03-${dayStr}T${hour}:15:00Z"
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
            example         = Json.int(42),
            invalidExamples = ("expected integer, got string", Json.str("abc")) :: Nil,
            generate        = seed -> genInt32ForConstraints(seed, Nil),
            encode          = Json.int,
            decode          = (field, j) -> match Json.asInt(j) {
                case Some(n) => Some(n)
                case None =>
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
            example         = Json.int64(1000i64),
            invalidExamples = ("expected 64-bit integer, got string", Json.str("abc")) :: Nil,
            generate        = seed -> genInt64ForConstraints(seed, Nil),
            encode          = Json.int64,
            decode          = (field, j) -> match Json.asInt64(j) {
                case Some(n) => Some(n)
                case None =>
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
            example         = Json.float(3.14f64),
            invalidExamples = ("expected number, got string", Json.str("not-a-number")) :: Nil,
            generate        = seed -> {
                let whole = randIndex(seed, 1000);
                Int32.toFloat64(whole) / 10.0f64
            },
            encode          = Json.float,
            decode          = (field, j) -> match Json.asFloat(j) {
                case Some(f) => Some(f)
                case None =>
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
            example         = Json.bool(true),
            invalidExamples = ("expected boolean, got string", Json.str("yes")) :: Nil,
            generate        = seed -> randIndex(seed, 2) == 0,
            encode          = Json.bool,
            decode          = (field, j) -> match Json.asBool(j) {
                case Some(b) => Some(b)
                case None =>
                    Validate.addError(field, "Must be a boolean");
                    None
            }
        })

    pub def json(): Codec[Json] =
        Codec.Codec({
            name            = None,
            description     = None,
            schema          = OpenApi.rawSchema(Json.obj(Nil)),
            fields          = Nil,
            constraints     = Nil,
            example         = Json.obj(("key", Json.str("value")) :: Nil),
            invalidExamples = Nil,
            generate        = seed -> Json.obj(("seed", Json.int(randIndex(seed, 1000))) :: Nil),
            encode          = j -> j,
            decode          = (_, j) -> Some(j)
        })

    pub def oneOf(allowed: List[String]): Codec[String] = {
        let Codec.Codec(base) = string();
        let ex = match List.head(allowed) {
            case Some(first) => Json.str(first)
            case None        => Json.str("")
        };
        let choices = String.intercalate(", ", allowed);
        let allowedVec = List.toVector(allowed);
        let count = Vector.length(allowedVec);
        Codec.Codec({
            schema          = OpenApi.enumSchema(allowed),
            constraints     = List.append(base#constraints, Constraint.OneOf(allowed) :: Nil),
            example         = ex,
            invalidExamples = List.append(base#invalidExamples,
                ("value not in allowed enum", Json.str("__invalid_enum_value__")) :: Nil
            ),
            generate        = seed ->
                if (count <= 0) ""
                else Vector.get(randIndex(seed, count), allowedVec),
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
            example         = Json.arr(ic#example :: Nil),
            invalidExamples = ("expected array, got string", Json.str("not-an-array")) :: Nil,
            generate        = seed -> {
                let len = randIndex(seed, 4);
                List.range(0, len) |> List.map(i -> (ic#generate)(mixSeed(seed, Int32.toInt64(i + 1))))
            },
            encode          = xs -> Json.arr(List.map(ic#encode, xs)),
            decode          = (field, j) -> match Json.asArray(j) {
                case None =>
                    Validate.addError(field, "Must be an array");
                    None
                case Some(elems) =>
                    def loop(idx: Int32, rem: List[Json], acc: List[a], ok: Bool): Option[List[a]] \ Validate =
                        match rem {
                            case Nil => if (ok) Some(List.reverse(acc)) else None
                            case item :: rest =>
                                match (ic#decode)("${field}[${idx}]", item) {
                                    case Some(v) => loop(idx + 1, rest, v :: acc, ok)
                                    case None    => loop(idx + 1, rest, acc, false)
                                }
                        };
                    loop(0, elems, Nil, true)
            }
        })
    }

    pub def nullable(inner: Codec[a]): Codec[Option[a]] = {
        let Codec.Codec(c) = inner;
        Codec.Codec({
            name            = c#name,
            description     = c#description,
            schema          = OpenApi.nullableSchema(c#schema),
            fields          = c#fields,
            constraints     = c#constraints,
            example         = c#example,
            invalidExamples = c#invalidExamples,
            generate        = seed ->
                if (randIndex(seed, 4) == 0) None
                else Some((c#generate)(mixSeed(seed, 17i64))),
            encode          = opt -> match opt {
                case None    => Json.nullValue()
                case Some(v) => (c#encode)(v)
            },
            decode          = (field, j) -> match j {
                case Json.JNull => Some(None)
                case _          => Option.map(Some, (c#decode)(field, j))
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
            generate    = seed -> {
                def findValid(attempt: Int32): a = {
                    let candidate = (c#generate)(mixSeed(seed, Int32.toInt64(attempt)));
                    if (pred(candidate) or attempt >= 32) candidate
                    else findValid(attempt + 1)
                };
                findValid(0)
            },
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
        let goodExample = match Json.asString(c#example) {
            case Some(s) if String.length(s) >= min => c#example
            case _                                  => Json.str(genStringForConstraints(1i64, nextConstraints))
        };
        Codec.Codec({
            constraints     = nextConstraints,
            example         = goodExample,
            invalidExamples = List.append(c#invalidExamples,
                ("shorter than minLength ${min}", Json.str(badStr)) :: Nil
            ),
            generate        = seed -> genStringForConstraints(seed, nextConstraints),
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
        let badStr = String.repeat(max + 1, "x");
        let nextConstraints = List.append(c#constraints, Constraint.MaxLength(max) :: Nil);
        let goodExample = match Json.asString(c#example) {
            case Some(s) if String.length(s) <= max => c#example
            case _                                  => Json.str(genStringForConstraints(1i64, nextConstraints))
        };
        Codec.Codec({
            constraints     = nextConstraints,
            example         = goodExample,
            invalidExamples = List.append(c#invalidExamples,
                ("longer than maxLength ${max}", Json.str(badStr)) :: Nil
            ),
            generate        = seed -> genStringForConstraints(seed, nextConstraints),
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
        let goodEx = match Json.asInt(c#example) {
            case Some(n) if n >= min => c#example
            case _                   => Json.int(min)
        };
        Codec.Codec({
            constraints     = nextConstraints,
            example         = goodEx,
            invalidExamples = List.append(c#invalidExamples,
                ("below minimum ${min}", Json.int(min - 1)) :: Nil
            ),
            generate        = seed -> genInt32ForConstraints(seed, nextConstraints),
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
        let goodEx = match Json.asInt(c#example) {
            case Some(n) if n <= max => c#example
            case _                   => Json.int(max)
        };
        Codec.Codec({
            constraints     = nextConstraints,
            example         = goodEx,
            invalidExamples = List.append(c#invalidExamples,
                ("above maximum ${max}", Json.int(max + 1)) :: Nil
            ),
            generate        = seed -> genInt32ForConstraints(seed, nextConstraints),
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
        let goodEx = match Json.asInt64(c#example) {
            case Some(n) if n >= min => c#example
            case _                   => Json.int64(min)
        };
        Codec.Codec({
            constraints     = nextConstraints,
            example         = goodEx,
            invalidExamples = List.append(c#invalidExamples,
                ("below minimum ${min}", Json.int64(min - 1i64)) :: Nil
            ),
            generate        = seed -> genInt64ForConstraints(seed, nextConstraints),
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
        let goodEx = match Json.asInt64(c#example) {
            case Some(n) if n <= max => c#example
            case _                   => Json.int64(max)
        };
        Codec.Codec({
            constraints     = nextConstraints,
            example         = goodEx,
            invalidExamples = List.append(c#invalidExamples,
                ("above maximum ${max}", Json.int64(max + 1i64)) :: Nil
            ),
            generate        = seed -> genInt64ForConstraints(seed, nextConstraints),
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
            constraints     = List.append(c#constraints, Constraint.NonEmptyList :: Nil),
            invalidExamples = List.append(c#invalidExamples,
                ("empty array", Json.arr(Nil)) :: Nil
            ),
            generate        = seed -> {
                def findNonEmpty(attempt: Int32): List[a] = {
                    let xs = (c#generate)(mixSeed(seed, Int32.toInt64(attempt)));
                    if (not List.isEmpty(xs)) xs
                    else if (attempt >= 16)
                        match decode(codec, c#example) {
                            case Ok(exList) => exList
                            case Err(_)     => xs
                        }
                    else findNonEmpty(attempt + 1)
                };
                findNonEmpty(0)
            },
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
        Codec.Codec({ description = Some(desc) | c })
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
            name          = name,
            description   = None,
            fieldCount    = 0,
            fields        = Nil,
            exampleFields = Nil,
            fieldInvalids = Nil,
            generateCtor  = _ -> ctor,
            encodeFields  = _ -> Nil,
            decodeCtor    = j -> match Json.asObject(j) {
                case Some(_) => Some(ctor)
                case None =>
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
        let fm = FieldMeta.FieldMeta({
            name        = fieldName,
            required    = true,
            description = match descOpt {
                case Some(d) => Some(d)
                case None    => fc#description
            },
            schema      = fc#schema,
            constraints = fc#constraints,
            example     = fc#example
        });
        ObjCodec.ObjCodec({
            name          = r#name,
            description   = r#description,
            fieldCount    = idx,
            fields        = List.append(r#fields, fm :: Nil),
            exampleFields = List.append(r#exampleFields, (fieldName, fc#example) :: Nil),
            fieldInvalids = List.append(r#fieldInvalids, (fieldName, true, fc#invalidExamples) :: Nil),
            generateCtor  = seed -> {
                let fn = (r#generateCtor)(seed);
                let fieldSeed = mixSeed(seed, Int32.toInt64(idx * 131));
                fn((fc#generate)(fieldSeed))
            },
            encodeFields  = w -> List.append((r#encodeFields)(w), (fieldName, (fc#encode)(getter(w))) :: Nil),
            decodeCtor    = j -> {
                let fnOpt = (r#decodeCtor)(j);
                match Json.asObject(j) {
                    case None => None
                    case Some(_) =>
                        let valOpt = match Json.getField(fieldName, j) {
                            case None =>
                                Validate.addError(fieldName, "This field is required");
                                None
                            case Some(Json.JNull) =>
                                Validate.addError(fieldName, "This field is required");
                                None
                            case Some(vJson) =>
                                (fc#decode)(fieldName, vJson)
                        };
                        match (fnOpt, valOpt) {
                            case (Some(fn), Some(v)) => Some(fn(v))
                            case _                   => None
                        }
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
        let fm = FieldMeta.FieldMeta({
            name        = fieldName,
            required    = false,
            description = match descOpt {
                case Some(d) => Some(d)
                case None    => fc#description
            },
            schema      = fc#schema,
            constraints = fc#constraints,
            example     = fc#example
        });
        ObjCodec.ObjCodec({
            name          = r#name,
            description   = r#description,
            fieldCount    = idx,
            fields        = List.append(r#fields, fm :: Nil),
            exampleFields = List.append(r#exampleFields, (fieldName, fc#example) :: Nil),
            fieldInvalids = List.append(r#fieldInvalids, (fieldName, false, fc#invalidExamples) :: Nil),
            generateCtor  = seed -> {
                let fn = (r#generateCtor)(seed);
                let fieldSeed = mixSeed(seed, Int32.toInt64(idx * 131));
                let optVal = if (randIndex(fieldSeed, 3) == 0) None
                             else Some((fc#generate)(mixSeed(fieldSeed, 97i64)));
                fn(optVal)
            },
            encodeFields  = w -> match getter(w) {
                case None    => (r#encodeFields)(w)
                case Some(v) => List.append((r#encodeFields)(w), (fieldName, (fc#encode)(v)) :: Nil)
            },
            decodeCtor    = j -> {
                let fnOpt = (r#decodeCtor)(j);
                match Json.asObject(j) {
                    case None => None
                    case Some(_) =>
                        let valOpt = match Json.getField(fieldName, j) {
                            case None             => Some(None)
                            case Some(Json.JNull) => Some(None)
                            case Some(vJson)      => Option.map(Some, (fc#decode)(fieldName, vJson))
                        };
                        match (fnOpt, valOpt) {
                            case (Some(fn), Some(v)) => Some(fn(v))
                            case _                   => None
                        }
                }
            }
        })
    }

    pub def finish(acc: ObjCodec[whole, whole]): Codec[whole] = {
        let ObjCodec.ObjCodec(r) = acc;
        let schemaFields = List.map(fm -> {
            let FieldMeta.FieldMeta(f) = fm;
            (f#name, f#schema, f#required)
        }, r#fields);
        let objSchema = OpenApi.objectSchema(schemaFields);
        let baseExample = r#exampleFields;
        let baseMap = List.toMap(baseExample);

        let invalidObjs = List.flatMap(match (fname, isReq, badVals) -> {
            let missingCase = if (isReq)
                ("missing required field '${fname}'", Json.JObject(Map.remove(fname, baseMap))) :: Nil
            else
                Nil;
            let badFieldCases = List.map(match (reason, badJ) ->
                ("field '${fname}': ${reason}", Json.JObject(Map.insert(fname, badJ, baseMap))),
                badVals
            );
            List.append(missingCase, badFieldCases)
        }, r#fieldInvalids);

        Codec.Codec({
            name            = Some(r#name),
            description     = r#description,
            schema          = objSchema,
            fields          = r#fields,
            constraints     = Nil,
            example         = Json.obj(baseExample),
            invalidExamples = ("expected object, got array", Json.arr(Nil)) :: invalidObjs,
            generate        = r#generateCtor,
            encode          = w -> Json.obj((r#encodeFields)(w)),
            decode          = (_, j) -> (r#decodeCtor)(j)
        })
    }

    // --- JSON Execution ---

    pub def encode(codec: Codec[a], value: a): Json = {
        let Codec.Codec(c) = codec;
        (c#encode)(value)
    }

    pub def encodeString(codec: Codec[a], value: a): String =
        Json.encode(encode(codec, value))

    pub def decode(codec: Codec[a], j: Json): Result[ValidationErrors, a] = {
        let Codec.Codec(c) = codec;
        let (valOpt, errs) = Validate.collect(() -> (c#decode)("$", j));
        if (ValidationErrors.nonEmpty(errs))
            Err(errs)
        else
            match valOpt {
                case Some(v) => Ok(v)
                case None    => Err(ValidationErrors.add("$", "Invalid value", errs))
            }
    }

    pub def decodeOrFail(codec: Codec[a], j: Json): a \ ValidationError =
        match decode(codec, j) {
            case Ok(v)     => v
            case Err(errs) => ValidationError.fail(errs)
        }

    pub def decodeJsonStringOrFail(codec: Codec[a], raw: String): a \ {HttpError, ValidationError} = {
        let j = Json.parseOrBadRequest(raw);
        decodeOrFail(codec, j)
    }

    // --- HTML Form & Scalar Path/Query (`application/x-www-form-urlencoded`) Execution ---

    ///
    /// Encodes a domain value into a `Map[String, String]` of field names to string values.
    ///
    pub def encodeFormMap(codec: Codec[a], value: a): Map[String, String] =
        match jsonToFormPairs(encode(codec, value)) {
            case Some(pairs) => List.toMap(pairs)
            case None        => Map.empty()
        }

    ///
    /// Encodes a domain value into an `application/x-www-form-urlencoded` string using
    /// the object fields declared on `codec`.
    ///
    pub def encodeFormString(codec: Codec[a], value: a): String =
        match jsonToFormPairs(encode(codec, value)) {
            case Some(pairs) => Url.encodeQuery(pairs)
            case None        => ""
        }

    ///
    /// Encodes a scalar domain value (`Int64`, `Int32`, `String`, `Bool`, etc.) into a plain
    /// text segment suitable for URL path parameters, query parameters, or HTML attributes.
    ///
    pub def encodeText(codec: Codec[a], value: a): String = {
        let j = encode(codec, value);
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
            case Some(v) if ValidationErrors.isEmpty(errs) => Ok(v)
            case _ =>
                if (ValidationErrors.isEmpty(errs))
                    Err(ValidationErrors.add(fieldName, "Invalid value '${rawVal}'", ValidationErrors.empty()))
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
        let j = formMapToJson(fields(codec), formMap);
        decode(codec, j)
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
        let fMap = fields(codec)
            |> List.map(fm -> (fieldName(fm), fm))
            |> List.toMap;
        invalidExamples(codec)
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

    // --- Generative Sampling & Codec Law Verification ---

    ///
    /// Deterministically generates a valid domain value satisfying `codec` from `seed`.
    ///
    pub def generate(seed: Int64, codec: Codec[a]): a = {
        let Codec.Codec(c) = codec;
        (c#generate)(seed)
    }

    ///
    /// Deterministically generates a valid `Json` payload satisfying `codec` from `seed`.
    ///
    pub def generateJson(seed: Int64, codec: Codec[a]): Json =
        encode(codec, generate(seed, codec))

    ///
    /// Deterministically generates `count` diverse valid domain values from `seed`.
    ///
    pub def samples(seed: Int64, count: Int32, codec: Codec[a]): List[a] =
        if (count <= 0) Nil
        else List.range(0, count) |> List.map(i -> generate(mixSeed(seed, Int32.toInt64(i + 1)), codec))

    ///
    /// Deterministically generates `count` diverse valid `Json` payloads from `seed`.
    ///
    pub def sampleJsons(seed: Int64, count: Int32, codec: Codec[a]): List[Json] =
        List.map(encode(codec), samples(seed, count, codec))

    ///
    /// Property-tests `codec` across `count` generated samples and all synthesized invalid examples:
    /// 1. `example(codec)` decodes without validation errors.
    /// 2. Every generated sample round-trips cleanly (`decode(codec, encode(codec, x))` is `Ok`).
    /// 3. Every `invalidExamples(codec)` payload is rejected (`Err`).
    ///
    pub def assertLawful(seed: Int64, count: Int32, codec: Codec[a]): Unit \ Assert = {
        let label = Option.getWithDefault("Anonymous", name(codec));
        match decode(codec, example(codec)) {
            case Ok(_)     => ()
            case Err(errs) => Assert.fail("Codec '${label}' example failed validation: ${ValidationErrors.summary(errs)}")
        };
        List.forEach(match (idx, v) -> {
            let encoded = encode(codec, v);
            match decode(codec, encoded) {
                case Ok(_)     => ()
                case Err(errs) =>
                    Assert.fail("Codec '${label}' generated sample #${idx} (${Json.encode(encoded)}) failed round-trip decode: ${ValidationErrors.summary(errs)}")
            }
        }, List.zipWithIndex(samples(seed, Int32.max(1, count), codec)));
        List.forEach(match (badLabel, badJson) -> {
            match decode(codec, badJson) {
                case Err(_) => ()
                case Ok(_)  =>
                    Assert.fail("Codec '${label}' unexpectedly accepted invalid example [${badLabel}]: ${Json.encode(badJson)}")
            }
        }, invalidExamples(codec))
    }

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
        let Codec.Codec(c) = codec;
        c#example

    pub def invalidExamples(codec: Codec[a]): List[(String, Json)] =
        let Codec.Codec(c) = codec;
        c#invalidExamples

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

    pub def fieldName(fm: FieldMeta): String              = let FieldMeta.FieldMeta(r) = fm; r#name
    pub def fieldRequired(fm: FieldMeta): Bool            = let FieldMeta.FieldMeta(r) = fm; r#required
    pub def fieldDescription(fm: FieldMeta): Option[String] = let FieldMeta.FieldMeta(r) = fm; r#description
    pub def fieldSchema(fm: FieldMeta): Schema            = let FieldMeta.FieldMeta(r) = fm; r#schema
    pub def fieldConstraints(fm: FieldMeta): List[Constraint] = let FieldMeta.FieldMeta(r) = fm; r#constraints
    pub def fieldExample(fm: FieldMeta): Json             = let FieldMeta.FieldMeta(r) = fm; r#example

    pub def metaName(sm: SchemaMeta): String              = let SchemaMeta.SchemaMeta(r) = sm; r#name
    pub def metaDescription(sm: SchemaMeta): Option[String] = let SchemaMeta.SchemaMeta(r) = sm; r#description
    pub def metaSchema(sm: SchemaMeta): Schema            = let SchemaMeta.SchemaMeta(r) = sm; r#schema
    pub def metaFields(sm: SchemaMeta): List[FieldMeta]   = let SchemaMeta.SchemaMeta(r) = sm; r#fields
    pub def metaConstraints(sm: SchemaMeta): List[Constraint] = let SchemaMeta.SchemaMeta(r) = sm; r#constraints
    pub def metaExample(sm: SchemaMeta): Json             = let SchemaMeta.SchemaMeta(r) = sm; r#example

    // --- Internal Deterministic SplitMix64 Generators ---

    pub def mixSeed(seed: Int64, salt: Int64): Int64 = {
        let s = seed + (salt * -7046029254386353131i64) + -7046029254386353131i64;
        let z1 = Int64.bitwiseXor(s, Int64.logicalRightShift({ dist = 30 }, s)) * -4658895280553007687i64;
        let z2 = Int64.bitwiseXor(z1, Int64.logicalRightShift({ dist = 27 }, z1)) * -7723592293110705685i64;
        Int64.bitwiseXor(z2, Int64.logicalRightShift({ dist = 31 }, z2))
    }

    ///
    /// Deterministic uniform index in `[0, bound - 1]` for `bound > 0`.
    ///
    pub def randIndex(seed: Int64, bound: Int32): Int32 =
        if (bound <= 1) 0
        else {
            let positive = Int64.logicalRightShift({ dist = 33 }, mixSeed(seed, 1i64));
            let m = Int64.modulo(positive, Int32.toInt64(bound));
            Option.getWithDefault(0, Int64.tryToInt32(m))
        }

    def genInt32ForConstraints(seed: Int64, cs: List[Constraint]): Int32 = {
        let (minOpt, maxOpt) = List.foldLeft((acc, c) -> {
            let (lo, hi) = acc;
            match c {
                case Constraint.MinInt(m) => (Some(match lo { case Some(prev) => Int32.max(prev, m) case None => m }), hi)
                case Constraint.MaxInt(m) => (lo, Some(match hi { case Some(prev) => Int32.min(prev, m) case None => m }))
                case _                    => acc
            }
        }, (None, None), cs);
        let lo = Option.getWithDefault(-500, minOpt);
        let hiDefault = if (lo > 1000) lo + 1000 else 1000;
        let hi = Int32.max(lo, Option.getWithDefault(hiDefault, maxOpt));
        if (lo == hi) lo
        else {
            let pick = randIndex(seed, 8);
            if (pick == 0) lo
            else if (pick == 1) hi
            else {
                let span64 = Int32.toInt64(hi) - Int32.toInt64(lo) + 1i64;
                let cappedSpan = if (span64 <= 0i64 or span64 > 100000i64) 100000i64 else span64;
                let offset = Int64.modulo(Int64.logicalRightShift({ dist = 17 }, mixSeed(seed, 3i64)), cappedSpan);
                lo + Option.getWithDefault(0, Int64.tryToInt32(offset))
            }
        }
    }

    def genInt64ForConstraints(seed: Int64, cs: List[Constraint]): Int64 = {
        let (minOpt, maxOpt) = List.foldLeft((acc, c) -> {
            let (lo, hi) = acc;
            match c {
                case Constraint.MinInt64(m) => (Some(match lo { case Some(prev) => Int64.max(prev, m) case None => m }), hi)
                case Constraint.MaxInt64(m) => (lo, Some(match hi { case Some(prev) => Int64.min(prev, m) case None => m }))
                case _                      => acc
            }
        }, (None, None), cs);
        let lo = Option.getWithDefault(-5000i64, minOpt);
        let hiDefault = if (lo > 50000i64) lo + 50000i64 else 50000i64;
        let hi = Int64.max(lo, Option.getWithDefault(hiDefault, maxOpt));
        if (lo == hi) lo
        else {
            let pick = randIndex(seed, 8);
            if (pick == 0) lo
            else if (pick == 1) hi
            else {
                let span = hi - lo + 1i64;
                let capped = if (span <= 0i64 or span > 1000000i64) 1000000i64 else span;
                let offset = Int64.modulo(Int64.logicalRightShift({ dist = 17 }, mixSeed(seed, 5i64)), capped);
                lo + offset
            }
        }
    }

    def genStringForConstraints(seed: Int64, cs: List[Constraint]): String = {
        let isNonEmpty = List.exists(c -> c == Constraint.NonEmpty, cs);
        let minOpt = List.foldLeft((acc, c) -> match c {
            case Constraint.MinLength(m) => Some(match acc { case Some(p) => Int32.max(p, m) case None => m })
            case _                       => acc
        }, None, cs);
        let maxOpt = List.foldLeft((acc, c) -> match c {
            case Constraint.MaxLength(m) => Some(match acc { case Some(p) => Int32.min(p, m) case None => m })
            case _                       => acc
        }, None, cs);
        let fmtOpt = List.foldLeft((acc, c) -> match c {
            case Constraint.Format(f) => Some(f)
            case _                    => acc
        }, None, cs);

        match fmtOpt {
            case Some("email") =>
                let names = Vector#{"ada", "grace", "alan", "barbara", "robin", "dana"};
                let domains = Vector#{"example.com", "weft.dev", "acme.org", "mail.test"};
                let u = Vector.get(randIndex(seed, Vector.length(names)), names);
                let n = 1 + randIndex(mixSeed(seed, 2i64), 999);
                let d = Vector.get(randIndex(mixSeed(seed, 3i64), Vector.length(domains)), domains);
                "${u}${n}@${d}"
            case Some("uri") =>
                let hosts = Vector#{"example.com", "weft.dev", "docs.flix.dev", "api.acme.org"};
                let h = Vector.get(randIndex(seed, Vector.length(hosts)), hosts);
                let slug = genAlphaNum(mixSeed(seed, 7i64), 6);
                "https://${h}/${slug}"
            case Some("uuid") =>
                genUuid(seed)
            case _ =>
                let baseMin = match minOpt {
                    case Some(m) => Int32.max(if (isNonEmpty) 1 else 0, m)
                    case None    => if (isNonEmpty) 4 else 0
                };
                let defaultMax = Int32.max(baseMin, Int32.min(24, baseMin + 16));
                let effMax = match maxOpt {
                    case Some(mx) => Int32.max(baseMin, mx)
                    case None     => defaultMax
                };
                let span = Int32.min(24, effMax - baseMin) + 1;
                let targetLen = baseMin + randIndex(seed, span);
                if (targetLen <= 0) ""
                else genAlphaNum(mixSeed(seed, 11i64), targetLen)
        }
    }

    def genAlphaNum(seed: Int64, len: Int32): String = region rc {
        let alphabet = Vector#{
            'a', 'b', 'c', 'd', 'e', 'f', 'g', 'h', 'i', 'j', 'k', 'l', 'm',
            'n', 'o', 'p', 'q', 'r', 's', 't', 'u', 'v', 'w', 'x', 'y', 'z',
            '0', '1', '2', '3', '4', '5', '6', '7', '8', '9'
        };
        let nChars = Vector.length(alphabet);
        let sb = StringBuilder.empty(rc);
        List.forEach(i -> {
            let idx = if (i == 0) randIndex(mixSeed(seed, 1i64), 26)
                      else randIndex(mixSeed(seed, Int32.toInt64(i + 1)), nChars);
            StringBuilder.append(Vector.get(idx, alphabet), sb)
        }, List.range(0, len));
        StringBuilder.toString(sb)
    }

    def genHex(seed: Int64, len: Int32): String = region rc {
        let hex = Vector#{'0', '1', '2', '3', '4', '5', '6', '7', '8', '9', 'a', 'b', 'c', 'd', 'e', 'f'};
        let sb = StringBuilder.empty(rc);
        List.forEach(i -> {
            let idx = randIndex(mixSeed(seed, Int32.toInt64(i + 1)), 16);
            StringBuilder.append(Vector.get(idx, hex), sb)
        }, List.range(0, len));
        StringBuilder.toString(sb)
    }

    def genUuid(seed: Int64): String = {
        let p1 = genHex(mixSeed(seed, 1i64), 8);
        let p2 = genHex(mixSeed(seed, 2i64), 4);
        let p3 = "4" + genHex(mixSeed(seed, 3i64), 3);
        let p4 = "a" + genHex(mixSeed(seed, 4i64), 3);
        let p5 = genHex(mixSeed(seed, 5i64), 12);
        "${p1}-${p2}-${p3}-${p4}-${p5}"
    }

    // --- Internal Form <-> JSON Helpers ---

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
                if (lower == "true" or lower == "on" or lower == "1") Json.bool(true)
                else if (lower == "false" or lower == "off" or lower == "0") Json.bool(false)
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
                    case (Some(fm), Json.JNull) if fieldRequired(fm) => None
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
