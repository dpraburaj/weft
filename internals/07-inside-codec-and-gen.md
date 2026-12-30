[← Previous: Chapter 06](06-effect-accumulating-radix-router.md) · [Table of Contents](README.md) · [Next: Chapter 08 →](08-endpoints-form-pivot-formview-and-openapi.md)

*Part II · Request Flow, Unified Wire Contracts & Hypermedia · Chapter 07*

# Ten Projections from One Value: Inside `Weft.Codec` & `Codec.Gen`

> *Derive macros generate hidden code you have to debug blind. Typeclasses scatter one boundary across four traits that quietly drift out of sync. A first-class reified value carries every projection inside one record—and composes by ordinary function application.*

Open [`src/Weft/Codec.flix`](../src/Weft/Codec.flix) (`1,315` lines), [`src/Weft/Codec/Gen.flix`](../src/Weft/Codec/Gen.flix) (`320` lines), [`src/Weft/Validate.flix`](../src/Weft/Validate.flix) (`388` lines), and [`src/Weft/ValidationError.flix`](../src/Weft/ValidationError.flix) (`159` lines).

In almost every statically typed web ecosystem, defining an input boundary—say, `CreateCoupon { code, discountBps, maxUses }`—requires stitching together four separate compile-time mechanisms:
- **Serialization traits/macros** (`#[derive(Serialize, Deserialize)]` in Rust, `@JsonProperty` in Jackson, `FromJSON`/`ToJSON` in Haskell).
- **Post-parse validators** (`#[validate(range(min = 1, max = 5000))]`, Jakarta `@Min`/`@Max`)—which speak a completely different error structure from JSON type mismatches (`"expected integer, got string"`).
- **Schema macros/annotations** (`#[derive(ToSchema)]`, `@Schema(minimum = "1")`, or hand-maintained OpenAPI YAML).
- **Fuzz / property generators** (`Arbitrary`, `proptest::Strategy`) so generative tests actually pass input validation instead of throwing away 99.99% of random draws at the front door.

Flix `0.82.3` has **no procedural macros** and **no runtime struct reflection**. That apparent limitation pushed Weft toward a cleaner architecture than macro-heavy stacks usually achieve: **representing a wire contract as a single first-class record value `Codec[a]` whose combinators transform all ten fields—and ten downstream runtime projections—in lockstep.**

---

## 1. Reified Values vs. Typeclasses—and Wire `Codec` vs. SQL `TableCodec`

Before diving into the 2,182 lines across these four modules, settle two foundational design choices:

### 1. Why isn't `Codec[a]` a Typeclass (`trait Codec[a]`)?

Flix *already* provides `ToJson[a]` and `FromJson[a]` typeclasses in `Util.Json` (and Weft happily supports returning raw `Json` or calling `Req.requireTypedJson()`!). Why build `Codec[a]` as an ordinary value (`pub def couponCodec(): Codec[CouponInput] = ...`) instead of a typeclass?

1. **One Flix type often has multiple wire contracts.** A `String` can be an unrestricted `Codec.string()`, a trimmed `Codec.nonEmptyString()`, a `Codec.httpUrl()`, a `Codec.email()`, a `Codec.uuid()`, a `Codec.dateTime()`, or a `Codec.oneOf("draft" :: "published" :: Nil)`. Under typeclasses, you must wrap every field in a distinct `newtype` wrapper (`enum Email(String)`, `enum CouponCode(String)`, `enum DiscountBps(Int32)`) just to hang separate instances on them! With value codecs, `Codec.int32() |> Codec.minInt(1) |> Codec.maxInt(5000)` is a plain expression with zero wrapper ceremony.
2. **Values can be inspected structurally without reflection.** A typeclass `FromJson[a]` is an opaque function `Json -> Result[JsonError, a]`: you cannot ask a function *"what fields do you expect, what are their HTML5 `min`/`max` attributes, and can you synthesize seven negative boundary payloads?"* A `Codec[a]` value carries `fields: List[FieldMeta]`, `schema: Schema`, `constraints: List[Constraint]`, `example: Json`, and `invalidExamples: List[(String, Json)]` right alongside `encode` and `decode`!

### 2. Why Keep Wire `Codec[a]` Separate from SQL `TableCodec[row]`?

Frameworks like Ruby on Rails (`ActiveRecord`), Hibernate + Jackson entities, or SQLModel try to use **one struct** for both the database table row and the HTTP JSON/form body. Experience teaches that collapsing *those* two boundaries goes one subtraction too far:
- A database row (`CouponRow`) carries `id: Int64`, `createdAtMs: Int64`, `usedCount: Int32`, and internal `createdByStaffId: Int64`.
- A public creation payload (`CouponInput`) carries `code: String`, `discountBps: Int32`, and `maxUses: Option[Int32]`.

Binding HTTP requests directly onto database row schemas creates **mass-assignment vulnerabilities** (`usedCount=0`, `isAdmin=true`) and breaks external API clients whenever you refactor an internal SQL column. Keeping **wire contracts (`Weft.Codec`)** and **relational table contracts (`Weft.Sql.TableCodec`)** distinct—while making each the sole source of truth for its own boundary—is the exact clean cut.

---

## 2. The Accumulating Error Bedrock: `ValidationError.flix` & `Validate.flix`

Before reading `Codec.flix`, open [`src/Weft/ValidationError.flix`](../src/Weft/ValidationError.flix) (`159` lines) and [`src/Weft/Validate.flix`](../src/Weft/Validate.flix) (`388` lines).

### `ValidationErrors` & The `422 Unprocessable Entity` Wire Format

`ValidationErrors` (`ValidationError.flix:22-24`) wraps a field-keyed map `Map[String, List[String]]` where each key is a field path (`"email"`, `"items[2].qty"`, or `"$"` for root payload errors) and each value is the chronological list of human-readable failure messages on that field:
- `ValidationError.add(field, message, e)` (`lines 65-69`) appends `message` onto `field`'s error list.
- `ValidationError.forField(field, e)` and `firstForField(field, e)` (`lines 77-81`) look up errors for inline `FormView` rendering (and `ValidationError.fieldError(field, e)` at `lines 118-125` renders `<p class="field-error" role="alert">...</p>` directly).
- `ValidationError.toJsonResponse(e)` (`lines 104-112`) defines Weft's standard `422 Unprocessable Entity` JSON envelope discharged by `ValidationError.runAsJson` and `Middleware.validationErrorJson`:

```json
{
  "status": 422,
  "reason": "Unprocessable Entity",
  "error": "Validation failed",
  "errors": {
    "code": ["Must not be empty"],
    "discountBps": ["Must be at least 1"]
  }
}
```

### `eff Validate`: Non-Aborting Error Accumulation & Cascading-Error Suppression

Now look at `eff Validate` and its four handlers in [`src/Weft/Validate.flix:26-78`](../src/Weft/Validate.flix):

```flix
pub eff Validate {
    def addError(field: String, message: String): Unit
    def hasFieldError(field: String): Bool
}

pub def collect(f: Unit -> a \ ef): (a, ValidationErrors) \ (ef - Validate) =
    region rc {
        let errsRef = Ref.fresh(rc, ValidationError.empty());
        let value = run {
            f()
        } with handler Validate {
            def addError(field, msg, k) = {
                Ref.transform(e -> ValidationError.add(field, msg, e), errsRef);
                k()
            }
            def hasFieldError(field, k) =
                k(ValidationError.hasField(field, Ref.get(errsRef)))
        };
        (value, Ref.get(errsRef))
    }
```

Four handlers sit atop `collect`:
1. **`Validate.collect`:** Returns `(value, errs)` purely (`\ (ef - Validate)`), ideal when an SSR form handler wants both accumulated errors and partial state.
2. **`Validate.toResult` (`lines 56-59`):** Returns `Ok(v)` when `ValidationError.isEmpty(errs)` or `Err(errs)` otherwise.
3. **`Validate.orFail` (`lines 65-69`):** Raises zero-shot `ValidationError.fail(errs)` (`+ ValidationError`).
4. **`Validate.orHttpError` (`lines 74-78`):** Raises `HttpError.unprocessable(ValidationError.summary(errs))` (`+ HttpError`).

Why does `eff Validate` have a *second* operation `hasFieldError(field: String): Bool`? Look at standalone imperative validation pipelines in `Validate.flix:156-169, 201-206`:

```flix
// Standalone imperative pipeline:
let qty = Validate.requireInt("qty", Map.get("qty", form))
    |> Validate.minInt("qty", 1);
```

When the user submits `qty=abc`, `Validate.requireInt` calls `Validate.addError("qty", "Must be a valid integer")` and—because `addError` **resumes `k()`** so subsequent fields still run!—returns a dummy `0` value to `Validate.minInt("qty", 1)`. Without `hasFieldError`, `0 < 1` would immediately fire a *second*, nonsensical error on `"qty"`: `"Must be a valid integer; Must be at least 1"`! Look at `Validate.minInt` (`lines 201-206`):

```flix
pub def minInt(field: String, min: Int32, n: Int32): Int32 \ Validate = {
    if (n < min and not (n == 0 and Validate.hasFieldError(field)))
        Validate.addError(field, "Must be at least ${min}")
    else ();
    n
}
```

Checking `not (n == 0 and Validate.hasFieldError(field))` (and likewise in `maxInt`, `minInt64`, `maxInt64`, and `not String.isEmpty(s)` in `Validate.minLength`/`email`/`httpUrl`/`oneOf`) suppresses duplicate cascading errors on already-failed fields while still catching genuine `qty=0` submissions (where `hasFieldError("qty")` is `false`!).

---

## 3. Inside `Codec[a]`: Primitives, Calendar-Accurate Formats & Synchronized Combinators

Now open [`src/Weft/Codec.flix:28-59`](../src/Weft/Codec.flix) and inspect all ten fields of `Codec[a]` alongside `Constraint`:

```flix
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
```

### Tour of the Primitive Codecs (`Codec.flix:126-403, 1189-1313`)

Every primitive constructor populates all ten record slots simultaneously:
- **`Codec.string()` (`lines 140-157`) & `Codec.nonEmptyString()` (`lines 159-184`):** `nonEmptyString` adds `Constraint.NonEmpty`, annotates `minLength: 1` on `schema`, adds both `""` and whitespace-only `"   "` to `invalidExamples`, and trims surrounding whitespace in `decode` (`let trimmed = String.trim(raw)`), rejecting empty post-trim strings with `"Must not be empty"`.
- **`Codec.int32()`, `Codec.int64()`, `Codec.float64()`, `Codec.bool()`, `Codec.json()`, `Codec.unit()` (`lines 126-138, 286-374`):** Map cleanly onto `OpenApi.integerSchema()` (`int32`), `int64Schema()`, `numberSchema()` (`double`), `booleanSchema()`, and unrestricted `rawSchema(JObject(Map.empty()))`, seeding type-mismatch `invalidExamples` (`JString("abc")`, `JString("not-a-number")`, `JString("yes")`). (And remember from `Codec/Form.flix:213-218` that form/text coercion explicitly guards `not Float64.isNan(d) and not Float64.isInfinite(d)` so `"NaN"` and `"Infinity"` never sneak into `float64`!).
- **`Codec.email()`, `Codec.httpUrl()`, `Codec.uuid()`, `Codec.dateTime()`, `Codec.oneOf(allowed)` (`lines 186-284, 376-403`):**
  Look at the zero-regex validation parsers at the bottom of `Codec.flix:1189-1313`:
  - `isValidEmail` (`lines 1294-1313`) rejects any whitespace, requires a single `@` splitting non-empty `local` and `domain`, and verifies a non-leading, non-trailing `.` in `domain`.
  - `isValidUuid` (`lines 1192-1205`) checks exact 36-character `8-4-4-4-12` hex-and-hyphen layout without regex backtracking.
  - `isValidIsoDateTime` (`lines 1246-1292`) parses `YYYY-MM-DD[T|t]HH:MM:SS(.fraction)?(Z|z|[+-]HH:MM)` with **real Gregorian leap-year calendar checking** (`isLeapYear` and `daysInMonth` at `lines 1223-1240`)! Notice `Codec.dateTime()` includes `("invalid calendar date", JString("2026-02-30T10:00:00Z"))` in its `invalidExamples` (`line 269`)—a date that naive `\d{4}-\d{2}-\d{2}` regex validators silently accept and crash Postgres `TIMESTAMPTZ` inserts with!

### How Every Constraint Combinator Updates All Projections in Lockstep

Look verbatim at `Codec.minInt` (`Codec.flix:570-601`) to see the discipline shared by `minLength`, `maxLength`, `minInt`, `maxInt`, `minInt64`, `maxInt64`, and `nonEmptyList` (`lines 503-727`):

```flix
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
```

Watch all six field updates happen in unison:
1. **`schema`:** Wraps `c#schema` via `OpenApi.withSchemaKeywords(("minimum", ToJson.toJson(min)) :: Nil, c#schema)` (`Schema.Annotated`), so `/_docs/openapi.json` advertises `"minimum": 100`.
2. **`constraints`:** Appends `Constraint.MinInt(min)` so `FormView` renders `<input type="number" min="100">` *and* `Gen` knows the exact lower bound.
3. **`example`:** Auto-heals `c#example`! `Codec.int32()` defaults to `example = 42`; when you pipe `|> Codec.minInt(100)`, `42 < 100`, so `goodEx` automatically upgrades `example` to `100` (and in `minLength(12)`, upgrades `"example"` via `Gen.genStringForConstraints(1i64, nextConstraints)`!) so Swagger examples and object `baseExample`s never become self-contradictory!
4. **`invalidExamples`:** Guards against `Int32.minValue()` underflow (`if (min > Int32.minValue())`) and appends the exact off-by-one boundary payload `min - 1` (and in `maxLength`, guards `max <= 65536` so `maxLength(10_000_000)` doesn't allocate a 10 MB negative test string!).
5. **`generate`:** Preserves any custom user generator (`c#generate`) when its draw already satisfies `cand >= min`, falling back to constraint-intersecting `Gen.genInt32ForConstraints(seed, nextConstraints)` otherwise.
6. **`decode`:** Runs `(c#decode)(field, j)` first, and if `Some(n)` violates `n < min`, records `Validate.addError(field, "Must be at least ${min}")`.

### Indexed Element Path Accumulation in `Codec.list` & `Codec.nullable` (`Codec.flix:407-458`)

Look verbatim at `Codec.list`'s `decode` loop (`lines 419-434`):

```flix
decode = (field, j) -> match j {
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
```

Notice what happens when element `0` fails `(ic#decode)("items[0]", item)` (`case None`): `loop` flips `ok` to `false` **and keeps iterating `idx + 1` through the rest of the array!** If items `0`, `2`, and `4` of a bulk order payload have negative quantities or invalid SKUs, a single `422` response reports `"items[0].qty"`, `"items[2].sku"`, and `"items[4].qty"` together. Meanwhile, `Codec.nullable(inner)` (`lines 438-458`) maps `JNull -> Some(None)`, delegates non-null JSON to `inner`, emits OpenAPI 3.1 `Schema.Nullable(c#schema)`, and samples `None` 25% of the time via `Gen.genNullable`.

---

## 4. Verbatim Dissection of `ObjCodec[whole, ctor]` (`Codec.flix:765-982`)

How does Weft decode, encode, introspect, and fuzz an arbitrary *N*-field record or ADT with full static type safety—without procedural macros, without `HList` type-level machinery, and without `map2`..`map22` boilerplate?

Study `ObjCodec[whole, ctor]` (`Codec.flix:110-121, 765-781`):

```flix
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
```

Watch the two type parameters `whole` and `ctor` move in opposite directions across a pipeline:

```mermaid
flowchart TD
    S0["Codec.obj('Coupon', code -> bps -> maxUses -> { code = code, bps = bps, maxUses = maxUses }) : ObjCodec[Coupon, String -> Int32 -> Option[Int32] -> Coupon]"] -->|"reqField('code', c -> c#code, Codec.nonEmptyString())"| S1["ObjCodec[Coupon, Int32 -> Option[Int32] -> Coupon]"]
    S1 -->|"reqField('bps', c -> c#bps, Codec.int32() |> Codec.minInt(1) |> Codec.maxInt(5000))"| S2["ObjCodec[Coupon, Option[Int32] -> Coupon]"]
    S2 -->|"optField('maxUses', c -> c#maxUses, Codec.int32() |> Codec.positiveInt)"| S3["ObjCodec[Coupon, Coupon]  (whole == ctor!)"]
    S3 -->|"Codec.finish : ObjCodec[whole, whole] -> Codec[whole]"| Out["Codec[Coupon]"]
```

Now compare `reqFieldInternal` (`Codec.flix:805-870`) and `optFieldInternal` (`Codec.flix:889-952`) side by side:

```flix
// Inside reqFieldInternal (Codec.flix:830-870):
let allowsNull = schemaAllowsNull(fc#schema);
ObjCodec.ObjCodec({
    ...
    generateCtor = seed -> {
        let fn = (r#generateCtor)(seed);
        let fieldSeed = Gen.mixSeed(seed, Int32.toInt64(idx * 131));
        fn((fc#generate)(fieldSeed))
    },
    encodeFieldsRev = w -> {
        let prev = (r#encodeFieldsRev)(w);
        (fieldName, (fc#encode)(getter(w))) :: prev
    },
    decodeCtor = j -> {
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
```

```flix
// Inside optFieldInternal (Codec.flix:913-952):
ObjCodec.ObjCodec({
    ...
    generateCtor = seed -> {
        let fn = (r#generateCtor)(seed);
        let fieldSeed = Gen.mixSeed(seed, Int32.toInt64(idx * 131));
        let optVal = Gen.genOptionalField(fieldSeed, fc#generate);
        fn(optVal)
    },
    encodeFieldsRev = w -> {
        let prev = (r#encodeFieldsRev)(w);
        match getter(w) {
            case None    => prev
            case Some(v) => (fieldName, (fc#encode)(v)) :: prev
        }
    },
    decodeCtor = j -> {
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
```

### Subtle Semantics: `reqField` vs. `reqField(..., nullable)` vs. `optField`

Look closely at how those two blocks treat **missing keys**, **explicit `null` (`JNull`)**, **invalid values**, and **encoding**:

| Field Declaration | Missing Key `{}` | Explicit `{"x": null}` | Invalid `{"x": 999}` | `encode` When Value Is `None` |
|---|---|---|---|---|
| `reqField("x", g, Codec.string())` | Error: `"This field is required"` | Error: `"This field is required"` (`allowsNull == false`) | Error: `"Must be a string"` | N/A (type is `String`) |
| `reqField("x", g, Codec.nullable(Codec.string()))` | Error: `"This field is required"` (key must be present!) | **`Ok(None)`** (`schemaAllowsNull` is `true`, delegates `JNull` to `nullable`!) | Error: `"Must be a string"` | Emits `"x": null` (`JNull`) |
| `optField("x", g, Codec.string())` | **`Ok(None)`** | **`Ok(None)`** | Error: `"Must be a string"` | **Omits `"x"` key from JSON object** |

That table captures JSON PATCH / REST API nuances cleanly: `optField` accepts omitted or `null` inputs and omits `None` keys on output, whereas `reqField` with `Codec.nullable` demands that the key `"x"` be explicitly sent while allowing its value to be `null` (and always serializes `"x": null` on output)!

> [!WARNING]
> **Never Refactor `decodeCtor` Into `Option.flatMap`!**
> Look at `let fnOpt = (r#decodeCtor)(j)` followed by `let valOpt = ...` *before* `match (fnOpt, valOpt)`. If you ever rewrite that into `Option.flatMap(fn -> ..., (r#decodeCtor)(j))`, a validation error on field #1 makes `fnOpt == None` and **skips validating fields #2 through #N**! Evaluating `fnOpt` and `valOpt` eagerly before matching is the applicative engine that makes `Codec` report every broken field on a 15-field form in one pass.

Finally, `Codec.finish(acc: ObjCodec[whole, whole])` (`Codec.flix:954-982`) reverses `revFields`, `revExampleFields`, and `revFieldInvalids` back into declaration order, builds `OpenApi.objectSchema(schemaFields)`, calls `Gen.synthesizeObjectInvalids`, and seals the finished `Codec[whole]`.

---

## 5. Verbatim Walkthrough of `Codec/Gen.flix`: SplitMix64, Boundary Bias & Fault Splicing

Open [`src/Weft/Codec/Gen.flix`](../src/Weft/Codec/Gen.flix) (`320` lines). Standard property-based testing tools struggle with real web schemas because uniform 32-bit integers and random Unicode strings reject 99.99% of draws on `email`/`uuid`/`100..500000` rules—and even when bounded to `[100, 500000]`, hit exact off-by-one boundaries (`100` or `500000`) less than `0.0004%` of the time.

Read the four core algorithms in `Codec/Gen.flix` verbatim:

### 1. Stateless SplitMix64 Avalanche (`mixSeed` & `randIndex`, `Codec/Gen.flix:61-77`)

```flix
pub def mixSeed(seed: Int64, salt: Int64): Int64 = {
    let s = seed + (salt * -7046029254386353131i64) + -7046029254386353131i64;
    let z1 = Int64.bitwiseXor(s, Int64.logicalRightShift({ dist = 30 }, s)) * -4658895280553007687i64;
    let z2 = Int64.bitwiseXor(z1, Int64.logicalRightShift({ dist = 27 }, z1)) * -7723592293110705685i64;
    Int64.bitwiseXor(z2, Int64.logicalRightShift({ dist = 31 }, z2))
}

pub def randIndex(seed: Int64, bound: Int32): Int32 =
    if (bound <= 1) 0
    else {
        let positive = Int64.logicalRightShift({ dist = 33 }, mixSeed(seed, 1i64));
        let m = Int64.modulo(positive, Int32.toInt64(bound));
        Option.getWithDefault(0, Int64.tryToInt32(m))
    }
```

Those three signed 64-bit decimal literals are the exact unsigned Stafford Mix13 / SplitMix64 constants (`0x9e3779b97f4a7c15`, `0xbf58476d1ce4e5b9`, `0x94d049bb133111eb`) in two's-complement `Int64`. Notice `Int64.logicalRightShift({ dist = 33 }, ...)` in `randIndex`: shifting right logically by 33 bits extracts the highest-entropy top 31 bits as a guaranteed non-negative `Int64` (avoiding `Math.abs(Long.MIN_VALUE) < 0` overflow!). And inside `ObjCodec`, field `#idx` salts `Gen.mixSeed(seed, Int32.toInt64(idx * 131))` so two sibling fields of the same type (`billingEmail` and `shippingEmail`) never collide onto identical values.

### 2. Overflow-Safe 25% Boundary Bias (`genInt32ForConstraints`, `Codec/Gen.flix:144-173`)

```flix
pub def genInt32ForConstraints(seed: Int64, cs: List[Constraint]): Int32 = {
    let (minOpt, maxOpt) = List.foldLeft((acc, c) -> {
        let (lo, hi) = acc;
        match c {
            case Constraint.MinInt(m) => (Some(match lo { case Some(prev) => Int32.max(prev, m) case None => m }), hi)
            case Constraint.MaxInt(m) => (lo, Some(match hi { case Some(prev) => Int32.min(prev, m) case None => m }))
            case _                    => acc
        }
    }, (None, None), cs);
    let loDefault = match maxOpt {
        case Some(mx) if mx < -500 =>
            if (mx > Int32.minValue() + 1000) mx - 1000 else Int32.minValue()
        case _ => -500
    };
    let lo = Option.getWithDefault(loDefault, minOpt);
    let hiDefault = if (lo > 1000) (if (lo <= Int32.maxValue() - 1000) lo + 1000 else Int32.maxValue()) else 1000;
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
```

Trace every arithmetic guard in those 30 lines:
- Multiple chained bounds (`|> minInt(10) |> minInt(50) |> maxInt(500)`) intersect cleanly via `Int32.max` on `lo` and `Int32.min` on `hi`.
- If only `maxInt(-1000)` was specified without `minInt`, `loDefault` shifts down to `-2000` (guarding `Int32.minValue() + 1000` against underflow!) instead of clamping `lo = -500 > hi = -1000`.
- `pick = randIndex(seed, 8)` returns exact `lo` 12.5% of the time (`pick == 0`), exact `hi` 12.5% of the time (`pick == 1`), and computes `span64` in **64-bit `Int64` arithmetic** so `hi = 2_000_000_000, lo = -2_000_000_000` never overflows 32-bit subtraction!

### 3. Format- & Length-Aware Strings (`genStringForConstraints`) and Bounded Refinement (`genRefined`)

In `genStringForConstraints` (`Codec/Gen.flix:206-257`), `Gen` inspects `Constraint.Format(f)`, `Constraint.NonEmpty`, `Constraint.MinLength`, and `Constraint.MaxLength`:
- `"email"` synthesizes `"${u}${n}@${d}"` (`"ada412@weft.dev"`), `"uri"` synthesizes `"https://${h}/${slug}"`, and `"uuid"` calls RFC 4122 v4 `genUuid(seed)` (`"${p1}-${p2}-4...a...-${p5}"`, `lines 285-293`).
- General strings compute `[baseMin, effMax]` (capping random length span to `+24` characters so `maxLength(100_000)` doesn't generate 80 KB strings on every fuzz iteration!) and call `genAlphaNum` (`lines 259-273`), which forces character index `0` to be an ASCII lowercase letter (`randIndex(..., 26)`) so generated strings work cleanly as slugs, identifiers, and non-numeric tokens.
- When `Codec.refine(label, pred, errMsg, inner)` attaches a custom predicate (`Codec.flix:483-499`), `Gen.genRefined` (`Codec/Gen.flix:118-125`) searches up to **32 derived seeds** (`attempt = 0..32`):

```flix
pub def genRefined(seed: Int64, pred: a -> Bool, genInner: Int64 -> a): a = {
    def findValid(attempt: Int32): a = {
        let candidate = genInner(mixSeed(seed, Int32.toInt64(attempt)));
        if (pred(candidate) or attempt >= 32) candidate
        else findValid(attempt + 1)
    };
    findValid(0)
}
```

(Similarly, `genNonEmptyList` at `lines 127-140` searches 16 seeds for a non-empty list before falling back to decoding `c#example`.)

### 4. One-Fault-At-A-Time Negative Splicing (`synthesizeObjectInvalids`, `Codec/Gen.flix:301-318`)

```flix
pub def synthesizeObjectInvalids(
    baseExample: List[(String, Json)],
    fieldInvalids: List[(String, Bool, List[(String, Json)])]
): List[(String, Json)] = {
    let baseMap = List.toMap(baseExample);
    let invalidObjs = List.flatMap(match (fname, isReq, badVals) -> {
        let missingCase = if (isReq)
            ("missing required field '${fname}'", JObject(Map.remove(fname, baseMap))) :: Nil
        else
            Nil;
        let badFieldCases = List.map(match (reason, badJ) ->
            ("field '${fname}': ${reason}", JObject(Map.insert(fname, badJ, baseMap))),
            badVals
        );
        List.append(missingCase, badFieldCases)
    }, fieldInvalids);
    ("expected object, got array", JArray(Vector.empty())) :: invalidObjs
}
```

Why splice *only one* invalid field at a time into the otherwise-valid `baseMap`? Because if you mutated *all* fields simultaneously, a buggy handwritten handler that validated `code` and completely forgot to validate `bps` would still return `422` (due to `code`) and pass negative fuzzing by accident! Mutating one field at a time proves that **every single required-field check and every single field constraint** is enforced independently at the wire gate.

---

## 6. Wire Execution (`400` vs. `422`), `SchemaMeta` Erasure & Multi-Error Trace

Look at the JSON execution entry points and type-erased metadata projection in [`src/Weft/Codec.flix:994-1018, 1152-1162`](../src/Weft/Codec.flix):

```flix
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

pub def decodeJsonStringOrFail(codec: Codec[a], raw: String): a \ {HttpError, ValidationError} = {
    let j = match Json.parse(raw) {
        case Ok(v)    => v
        case Err(err) => HttpError.badRequest("Invalid JSON: ${err}")
    };
    decodeOrFail(codec, j)
}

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
```

Three architectural invariants connect `Codec.flix` to the rest of Weft here:
1. **RFC 9110 Separation of `400 Bad Request` vs. `422 Unprocessable Entity`:**
   Look at the two distinct effects on `decodeJsonStringOrFail`: `{HttpError, ValidationError}`. When a client sends truncated syntactic garbage (`"{malformed:"`), `Json.parse(raw)` fails and raises `HttpError.badRequest` (`400 Bad Request`). When a client sends syntactically well-formed JSON (`{"code": "   ", "bps": 9000, "maxUses": "ten"}`) that violates schema types or domain constraints, `decodeOrFail` raises `ValidationError.fail(errs)` (`422 Unprocessable Entity` with structured field-keyed `"errors"`).
2. **Root Path `"$"` & Non-Empty Error Guarantee:**
   `Codec.decode` seeds root validation at field path `"$"`. If a scalar codec (`Codec.int32()`) or object codec (`Codec.obj(...)`) fails at the top level (e.g., receiving `JArray` instead of `JObject`), the error lands cleanly under `"$": ["Expected a JSON object"]`—and even if a custom decoder ever returned `None` without calling `Validate.addError`, `Codec.decode` adds `("$", "Invalid value")` so `Err(errs)` is **never** an empty `ValidationErrors` map!
3. **Concrete Multi-Field Accumulation Trace:**
   Trace `Codec.decode(couponCodec(), json)` on `{"code": "   ", "bps": 9000, "maxUses": "ten"}` where `couponCodec` declares `reqField("code", ..., nonEmptyString())`, `reqField("bps", ..., int32() |> minInt(1) |> maxInt(5000))`, and `optField("maxUses", ..., int32() |> positiveInt)`:
   - `obj`'s root `decodeCtor` sees `JObject(_)` → returns `Some(ctor)`.
   - `reqField("code")` runs `nonEmptyString`: `String.trim("   ")` is `""` → calls `Validate.addError("code", "Must not be empty")`, returns `valOpt = None`. `match (Some(ctor), None)` returns `fnOpt = None` to the next stage.
   - `reqField("bps")` **still runs** `(r#decodeCtor)(j)` (`None`) *and* runs `(fc#decode)("bps", 9000)`: `int32` succeeds (`Some(9000)`), `minInt(1)` succeeds (`9000 >= 1`), `maxInt(5000)` fails (`9000 > 5000`) → calls `Validate.addError("bps", "Must be at most 5000")`, returns `None`.
   - `optField("maxUses")` **still runs** `(fc#decode)("maxUses", JString("ten"))`: `int32` fails `FromJson` → calls `Validate.addError("maxUses", "Must be an integer")` (note that `minInt(1)` sees `None` from `int32` and does *not* add a duplicate range error!).
   - `Validate.collect` finishes with all three field errors in exact declaration order: `code`, `bps`, and `maxUses`.
4. **Type-Erased `SchemaMeta` Projection:**
   Because `SchemaMeta` (`lines 95-104, 1152-1162`) drops `a -> Json`, `Json -> Option[a]`, and `Int64 -> a` while retaining `name`, `description`, `schema`, `fields`, `constraints`, and `example`, heterogeneous endpoints and admin resources can store `SchemaMeta` in plain `List[SchemaMeta]` collections (`Router.schemas(router)`) to power `/_docs/openapi.json` and `/_specs` without existential type wrappers.

---

## 7. `Codec.map` vs. `Codec.refine`—and `Codec`'s Four Honest Boundaries

- **`Codec.map(toTarget: a -> b, fromTarget: b -> a, inner: Codec[a]): Codec[b]` (`Codec.flix:463-476`):**
  For total bijections (wrapping `String` into `enum Slug(String)` or mapping `Codec.oneOf("draft" :: "live" :: Nil)` onto a domain enum). Updates `generate`, `encode`, and `decode` cleanly while preserving `schema`, `fields`, `constraints`, `example`, and `invalidExamples`.
- **`Codec.refine(label, pred: a -> Bool, errMsg, inner: Codec[a]): Codec[a]` (`Codec.flix:483-499`):**
  For subset invariants—including **cross-field object invariants** piped right after `Codec.finish` (`|> Codec.refine("endAfterStart", r -> r#endMs >= r#startMs, "End time must not precede start time")`)!

Keep `Codec`'s **four deliberate boundaries** in mind whenever extending it:
1. **`genRefined`'s 32-attempt budget is for reasonable domain predicates** (like `even`, `endMs >= startMs`, or `discount < price`, which succeed ~50% of the time). Never pass a needle-in-a-haystack predicate (`x -> x == 918273` on unrestricted `Codec.int32()`) without attaching `|> Codec.withGenerator(seed -> ...)` and `|> Codec.withInvalidExample(...)`—and always run `ContractFuzz.assertCodecLawful` in tests to prove round-trip and generator validity!
2. **HTML Form & `FormView` projection is intentionally 1-level flat** (plus repeated-key scalar lists `?tag=a&tag=b`), avoiding nested `user[roles][0][admin]=true` parameter-pollution vulnerabilities.
3. **Wire sum types are string enumerations (`Codec.oneOf`), not polymorphic `oneOf`/`anyOf` object unions**, keeping `List[FieldMeta]` linear for forms, CSVs, and Admin modals.
4. **`Codec.obj("SchemaName", ...)` names must be globally unique per `Router`** so `#/components/schemas/SchemaName` hoisting in OpenAPI 3.1 never collides across modules.

In Chapter 08, we follow `Codec[a]` outward into the four subsystems it powers directly: `Codec.Form`'s JSON pivot, WCAG-accessible `FormView` HTML rendering, typed bidirectional `Endpoint[inp, out]` contracts, and `Weft.OpenApi` 3.1 generation.

---

[← Previous: Chapter 06](06-effect-accumulating-radix-router.md) · [Table of Contents](README.md) · [Next: Chapter 08 →](08-endpoints-form-pivot-formview-and-openapi.md)
