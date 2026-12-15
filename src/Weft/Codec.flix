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
    use Weft.Validate
    use Weft.ValidationError
    use Weft.ValidationErrors

    ///
    /// Bidirectional JSON codec & specification unifying:
    /// - JSON serialization (`Codec.encode`)
    /// - Accumulating multi-field validation & decoding (`Codec.decode`, `Codec.decodeOrFail`)
    /// - OpenAPI 3.1 `Schema` derivation (`Codec.schema`)
    /// - Auto-generated valid example JSON (`Codec.example`)
    /// - Auto-generated invalid boundary payloads (`Codec.invalidExamples`) for contract tests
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
            encode          = a -> Json,
            decode          = String -> Json -> Option[a] \ Validate
        })
    }

    ///
    /// Declarative validation constraint attached to a `Codec[a]`.
    /// Enforced during decoding AND rendered in OpenAPI schemas and Spec UI docs.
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
    /// full static type safety and multi-field error accumulation.
    ///
    /// Example:
    /// ```flix
    /// let noteCodec: Codec[CreateNote] =
    ///     Codec.obj("CreateNote", title -> body -> { title = title, body = body })
    ///         |> Codec.reqField("title", n -> n#title, Codec.nonEmptyString() |> Codec.maxLength(120))
    ///         |> Codec.optField("body",  n -> n#body,  Codec.string())
    ///         |> Codec.finish;
    /// ```
    ///
    pub enum ObjCodec[whole, ctor] {
        case ObjCodec({
            name             = String,
            description      = Option[String],
            fields           = List[FieldMeta],
            exampleFields    = List[(String, Json)],
            fieldInvalids    = List[(String, Bool, List[(String, Json)])],
            encodeFields     = whole -> List[(String, Json)],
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
            example         = Json.obj(Nil),
            invalidExamples = Nil,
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
        Codec.Codec({
            constraints     = List.append(base#constraints, Constraint.NonEmpty :: Nil),
            example         = Json.str("sample"),
            invalidExamples = List.append(base#invalidExamples,
                ("empty string", Json.str("")) ::
                ("whitespace-only string", Json.str("   ")) :: Nil
            ),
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
        Codec.Codec({
            schema          = OpenApi.emailSchema(),
            constraints     = List.append(base#constraints, Constraint.Format("email") :: Nil),
            example         = Json.str("ada@example.com"),
            invalidExamples = List.append(base#invalidExamples,
                ("invalid email format", Json.str("not-an-email")) :: Nil
            ),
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
        Codec.Codec({
            schema          = OpenApi.rawSchema(Json.obj(("type", Json.str("string")) :: ("format", Json.str("uri")) :: Nil)),
            constraints     = List.append(base#constraints, Constraint.Format("uri") :: Nil),
            example         = Json.str("https://example.com"),
            invalidExamples = List.append(base#invalidExamples,
                ("invalid http(s) URL", Json.str("ftp://invalid")) :: Nil
            ),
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
        Codec.Codec({
            schema          = OpenApi.uuidSchema(),
            constraints     = List.append(base#constraints, Constraint.Format("uuid") :: Nil),
            example         = Json.str("550e8400-e29b-41d4-a716-446655440000"),
            invalidExamples = List.append(base#invalidExamples,
                ("invalid uuid length", Json.str("not-a-uuid")) :: Nil
            ),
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
        Codec.Codec({
            schema          = OpenApi.dateTimeSchema(),
            constraints     = List.append(base#constraints, Constraint.Format("date-time") :: Nil),
            example         = Json.str("2026-01-15T10:30:00Z")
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
        Codec.Codec({
            schema          = OpenApi.enumSchema(allowed),
            constraints     = List.append(base#constraints, Constraint.OneOf(allowed) :: Nil),
            example         = ex,
            invalidExamples = List.append(base#invalidExamples,
                ("value not in allowed enum", Json.str("__invalid_enum_value__")) :: Nil
            ),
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
    /// Ideal for wrapping domain newtypes / single-case enums while preserving schema & validation.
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
            encode          = b -> (c#encode)(fromTarget(b)),
            decode          = (field, j) -> Option.map(toTarget, (c#decode)(field, j))
        })
    }

    ///
    /// Attaches a custom domain predicate refinement to any `Codec[a]`.
    ///
    pub def refine(label: String, pred: a -> Bool, errMsg: String, inner: Codec[a]): Codec[a] = {
        let Codec.Codec(c) = inner;
        Codec.Codec({
            constraints = List.append(c#constraints, Constraint.Custom(label) :: Nil),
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
        let goodExample = match Json.asString(c#example) {
            case Some(s) if String.length(s) >= min => c#example
            case _                                  => Json.str(String.repeat(Int32.max(min, 1), "a"))
        };
        Codec.Codec({
            constraints     = List.append(c#constraints, Constraint.MinLength(min) :: Nil),
            example         = goodExample,
            invalidExamples = List.append(c#invalidExamples,
                ("shorter than minLength ${min}", Json.str(badStr)) :: Nil
            ),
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
        let goodExample = match Json.asString(c#example) {
            case Some(s) if String.length(s) <= max => c#example
            case Some(s)                            => Json.str(String.sliceLeft({end = max}, s))
            case None                               => c#example
        };
        Codec.Codec({
            constraints     = List.append(c#constraints, Constraint.MaxLength(max) :: Nil),
            example         = goodExample,
            invalidExamples = List.append(c#invalidExamples,
                ("longer than maxLength ${max}", Json.str(badStr)) :: Nil
            ),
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
        let goodEx = match Json.asInt(c#example) {
            case Some(n) if n >= min => c#example
            case _                   => Json.int(min)
        };
        Codec.Codec({
            constraints     = List.append(c#constraints, Constraint.MinInt(min) :: Nil),
            example         = goodEx,
            invalidExamples = List.append(c#invalidExamples,
                ("below minimum ${min}", Json.int(min - 1)) :: Nil
            ),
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
        let goodEx = match Json.asInt(c#example) {
            case Some(n) if n <= max => c#example
            case _                   => Json.int(max)
        };
        Codec.Codec({
            constraints     = List.append(c#constraints, Constraint.MaxInt(max) :: Nil),
            example         = goodEx,
            invalidExamples = List.append(c#invalidExamples,
                ("above maximum ${max}", Json.int(max + 1)) :: Nil
            ),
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
        let goodEx = match Json.asInt64(c#example) {
            case Some(n) if n >= min => c#example
            case _                   => Json.int64(min)
        };
        Codec.Codec({
            constraints     = List.append(c#constraints, Constraint.MinInt64(min) :: Nil),
            example         = goodEx,
            invalidExamples = List.append(c#invalidExamples,
                ("below minimum ${min}", Json.int64(min - 1i64)) :: Nil
            ),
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
        let goodEx = match Json.asInt64(c#example) {
            case Some(n) if n <= max => c#example
            case _                   => Json.int64(max)
        };
        Codec.Codec({
            constraints     = List.append(c#constraints, Constraint.MaxInt64(max) :: Nil),
            example         = goodEx,
            invalidExamples = List.append(c#invalidExamples,
                ("above maximum ${max}", Json.int64(max + 1i64)) :: Nil
            ),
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

    // --- Metadata Helpers ---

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

    // --- Curried Object Codec Builder ---

    ///
    /// Starts building a named JSON object `Codec[whole]` using a curried constructor `ctor`.
    /// Chain `reqField` / `optField` calls in constructor parameter order and finish with `Codec.finish`.
    ///
    pub def obj(name: String, ctor: ctor): ObjCodec[whole, ctor] =
        ObjCodec.ObjCodec({
            name          = name,
            description   = None,
            fields        = Nil,
            exampleFields = Nil,
            fieldInvalids = Nil,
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

    ///
    /// Adds a required field to an `ObjCodec`. Accumulates validation errors across all fields
    /// even when earlier fields fail.
    ///
    pub def reqField(
        fieldName: String,
        getter: whole -> f,
        fieldCodec: Codec[f],
        acc: ObjCodec[whole, f -> rest]
    ): ObjCodec[whole, rest] =
        reqFieldInternal(fieldName, None, getter, fieldCodec, acc)

    ///
    /// Adds a documented required field to an `ObjCodec`.
    ///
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
            fields        = List.append(r#fields, fm :: Nil),
            exampleFields = List.append(r#exampleFields, (fieldName, fc#example) :: Nil),
            fieldInvalids = List.append(r#fieldInvalids, (fieldName, true, fc#invalidExamples) :: Nil),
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

    ///
    /// Adds an optional (absent or `null`) field to an `ObjCodec`.
    ///
    pub def optField(
        fieldName: String,
        getter: whole -> Option[f],
        fieldCodec: Codec[f],
        acc: ObjCodec[whole, Option[f] -> rest]
    ): ObjCodec[whole, rest] =
        optFieldInternal(fieldName, None, getter, fieldCodec, acc)

    ///
    /// Adds a documented optional field to an `ObjCodec`.
    ///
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
            fields        = List.append(r#fields, fm :: Nil),
            exampleFields = List.append(r#exampleFields, (fieldName, fc#example) :: Nil),
            fieldInvalids = List.append(r#fieldInvalids, (fieldName, false, fc#invalidExamples) :: Nil),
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

    ///
    /// Finalizes an `ObjCodec[whole, whole]` into a complete bidirectional `Codec[whole]`,
    /// automatically synthesizing its OpenAPI object schema, valid JSON example, and
    /// negative contract test payloads (missing required fields + invalid field boundaries).
    ///
    pub def finish(acc: ObjCodec[whole, whole]): Codec[whole] = {
        let ObjCodec.ObjCodec(r) = acc;
        let schemaFields = List.map(fm -> {
            let FieldMeta.FieldMeta(f) = fm;
            (f#name, f#schema, f#required)
        }, r#fields);
        let objSchema = OpenApi.objectSchema(schemaFields);
        let baseExample = r#exampleFields;
        let baseMap = List.toMap(baseExample);

        // Synthesize invalid object payloads automatically from required fields and field constraints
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
            encode          = w -> Json.obj((r#encodeFields)(w)),
            decode          = (_, j) -> (r#decodeCtor)(j)
        })
    }

    // --- Execution ---

    pub def encode(codec: Codec[a], value: a): Json = {
        let Codec.Codec(c) = codec;
        (c#encode)(value)
    }

    pub def encodeString(codec: Codec[a], value: a): String =
        Json.encode(encode(codec, value))

    ///
    /// Decodes and validates a `Json` value, accumulating all field/constraint errors.
    ///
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

    ///
    /// Decodes a `Json` value or raises `ValidationError` (rendered as `422 Unprocessable Entity`).
    ///
    pub def decodeOrFail(codec: Codec[a], j: Json): a \ ValidationError =
        match decode(codec, j) {
            case Ok(v)     => v
            case Err(errs) => ValidationError.fail(errs)
        }

    ///
    /// Parses a raw JSON string (`400 Bad Request` on malformed JSON) and validates it
    /// against `codec` (`422 Unprocessable Entity` via `ValidationError` on schema/constraint failure).
    ///
    pub def decodeJsonStringOrFail(codec: Codec[a], raw: String): a \ {HttpError, ValidationError} = {
        let j = Json.parseOrBadRequest(raw);
        decodeOrFail(codec, j)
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

    ///
    /// Produces a type-erased `SchemaMeta` snapshot of `codec` for OpenAPI component registration
    /// and Spec UI documentation.
    ///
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

    // --- Internal Helpers ---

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
