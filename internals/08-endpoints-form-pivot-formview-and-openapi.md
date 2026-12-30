[← Previous: Chapter 07](07-inside-codec-and-gen.md) · [Table of Contents](README.md) · [Next: Chapter 09 →](09-view-engine-and-progressive-htmx.md)

*Part II · Request Flow, Unified Wire Contracts & Hypermedia · Chapter 08*

# Typed `Endpoint`s, HTML Form Pivots, Accessible `FormView` & OpenAPI 3.1

> *Most frameworks treat JSON APIs and HTML forms as two rival kingdoms with separate parsers, separate validation rules, and separate test tools. Under the hood, an HTML form is just a flat map of strings waiting for a schema-guided nudge into the exact same contract.*

In Chapter 07, we saw how `Codec[a]` bundles encoding, accumulating validation, field metadata, and SplitMix64 generators into a single value. Now let's open [`src/Weft/Codec/Form.flix`](../src/Weft/Codec/Form.flix) (`269` lines), [`src/Weft/FormView.flix`](../src/Weft/FormView.flix) (`556` lines), [`src/Weft/Endpoint.flix`](../src/Weft/Endpoint.flix) (`911` lines), and [`src/Weft/OpenApi.flix`](../src/Weft/OpenApi.flix) (`451` lines) to see how Weft stretches that **exact same `Codec[a]`** across HTML `<form>` submissions, inline `422` hypermedia error recovery, compile-time reverse URLs, typed test calls, and `/_docs/swagger` OpenAPI 3.1 specifications—with zero duplicated field definitions.

---

## 1. `Json` as the Universal Pivot for URL-Encoded Forms & Query Strings (`Codec/Form.flix`)

Think about the brute-force way to support both JSON and `application/x-www-form-urlencoded` on `Codec[a]`: adding separate `encodeForm` and `decodeForm` closures onto every combinator in `Codec.flix` (`string`, `int32`, `bool`, `list`, `nullable`, `reqField`, `optField`, `refine`, `map`). Do that, and every combinator doubles in size while subtly diverging in validation behavior!

Open [`src/Weft/Codec/Form.flix`](../src/Weft/Codec/Form.flix) (`269` lines) to see the architectural insight that eliminated 800 lines of duplication: **`Codec.Form` uses `Json` as a bidirectional pivot: on encode, it runs `Codec.encode(codec, value)` to `Json` and flattens top-level fields to string pairs via `jsonToFormPairs`; on decode, it uses `Codec.fields(codec)` and each field's `OpenApi.Schema` to coerce raw multi-map form strings into a `Json` pivot object—passing that `Json` straight into `Codec.decode`!**

```mermaid
flowchart LR
    Wire["URL-Encoded Form or Query: title=Desk+Lamp&price=4500&notes=&tags=led&tags=usb&active=false&active=true"] --> Parse["Url.parseQueryAll -> Map[String, List[String]]"]
    Parse -->|"formMultiMapToJson + coerceFormField"| Pivot["Json Pivot Object: {title: 'Desk Lamp', price: 4500, notes: null, tags: ['led','usb'], active: true}"]
    Pivot -->|"Codec.decode (accumulating Validate)"| Typed["Ok(ProductInput) or Err(ValidationErrors)"]
```

### Outbound Form & Scalar Encoding (`encodeFormMap`, `encodeFormString`, `encodeText`)

Look first at `Codec/Form.flix:21-47, 232-267`:
- `encodeFormMap` and `encodeFormString` encode `value: a` to `Json` via `Codec.encode(codec, value)` and flatten top-level object fields through `jsonToFormPairs` (`lines 242-247`) and `jsonValueToFormPairs` (`lines 232-240`): scalar fields emit `(k, s) :: Nil`, `JArray` fields emit repeated `(k, elemStr)` pairs (preserved on the wire by `encodeFormString` via `Url.encodeQuery` for `<select multiple>` or query arrays `?tag=led&tag=usb`, while `encodeFormMap` collapses to `Map[String, String]`), and `JNull` (or nested non-scalar values) omits the pair cleanly.
- Look closely at `jsonScalarToString` (`lines 261-267`):

```flix
def jsonScalarToString(j: Json): Option[String] = match j {
    case JString(s) => Some(s)
    case JNumber(n) => Some(BigDecimal.toPlainString(n))
    case JBool(b)   => Some(if (b) "true" else "false")
    case JNull      => None
    case _          => None
}
```

Why `BigDecimal.toPlainString(n)` instead of `BigDecimal.toString(n)`? Because Java's `BigDecimal.toString()` formats numbers like `10000000` (`1e7`) in scientific notation `"1E+7"`, which breaks `Int64.fromString` in URL path segments and renders ugly scientific notation inside `<input type="number" value="...">`! `toPlainString` always emits plain decimal digits.

### Inbound Coercion: Verbatim Dissection of `formMultiMapToJson` & `coerceFormField` (`Codec/Form.flix:168-230`)

Read `unwrapAnnotated`, `formMultiMapToJson`, and `coerceFormField` (`Codec/Form.flix:168-230`) verbatim:

```flix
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
```

Every branch in those 63 lines solves a real browser HTML `<form>` edge case:
1. **Unwrapping `Schema.Annotated` First:** Whenever a field uses `Codec.minInt`, `Codec.maxLength`, or `Codec.withDescription`, its `Schema` is wrapped in `Schema.Annotated(inner, kws)`. Calling `unwrapAnnotated` before matching `Schema.ArrayOf`, `Schema.Nullable`, or `Schema.Prim` ensures metadata annotations never break form type coercion!
2. **Blank Optional Text Inputs (`notes=` → `JNull` → `None`, NOT `Some("")`):**
   When a user leaves an optional `<input type="text" name="notes">` blank, browsers submit `notes=` (`rawVal = ""`) rather than omitting `notes`. For `Schema.Nullable(inner)` and optional `"integer"`/`"number"`/`"boolean"` fields, empty or whitespace-only `trimmed` strings coerce to `JNull`, while optional non-nullable string fields (`case _`, `line 227`) coerce empty `rawVal == ""` to `JNull` (preserving intentional whitespace on unrestricted `optField(..., Codec.string())`!). Conversely, when `isRequired == true` on a non-nullable string field, `""` stays `JString("")` so `Codec.nonEmptyString()` reports `"Must not be empty"` rather than `"This field is required"`.
3. **Unparseable Numbers & Non-Finite `"NaN"`/`"Infinity"` Stay `JString(rawVal)`:**
   Notice `Float64.fromString("NaN")` returns `Some(NaN)` on the JVM—which is illegal in RFC 8259 JSON and corrupts arithmetic! Rejecting `isNan` / `isInfinite` (and invalid integers like `"forty"`) back to `JString(rawVal)` lets `Codec.decode` collect `"Must be an integer"` / `"Must be a number"` via `Validate` alongside every other field error.
4. **The Hidden-`false` + `List.last` HTML Checkbox Protocol:**
   In HTML, an unchecked `<input type="checkbox" name="active" value="true">` transmits **nothing at all**! Therefore `FormView.checkboxField` (`FormView.flix:305-333`) emits `<input type="hidden" name="active" value="false">` *immediately before* `<input type="checkbox" name="active" value="true">`. Unchecked submits `active=false`; checked submits `active=false&active=true`, where **`List.last(rawVals)`** picks `"true"` → `JBool(true)`!

> [!WARNING]
> **Never Change `List.last` to `List.head` in `Codec/Form.flix:190, 194`!**
> Placing the hidden `false` input *before* the checkbox keeps CSS sibling selectors (`input[type=checkbox]:checked + span`) working. Changing `List.last` to `List.head` silently causes every checked checkbox across `FormView` and `Weft.Admin` to decode as `false`!

### Self-Filtering Negative Form Examples (`invalidFormExamples`, `Codec/Form.flix:117-158`)

Read `invalidFormExamples` (`lines 117-158`) verbatim:

```flix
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
```

Look how smart that self-checking pipeline is:
- In JSON, `{"title": 123}` is a type error (`"expected string, got integer"`), and `{"agree": "yes"}` is a boolean type error (`"expected boolean, got string"`). In URL-encoded form syntax, however, `title=123` is a valid string and `agree=yes` legitimately coerces to `JBool(true)`!
- `invalidFormExamples` drops `"expected string,"` cases, projects each negative JSON object into URL-encoded form pairs via `jsonToFormPairsWithMeta`, **runs `decodeFormMultiMap(codec, Url.parseQueryAll(encoded))` on every candidate**, keeps *only* payloads confirmed to return `Err(_)`, and synthesizes `agree=not-a-boolean` for every boolean field—guaranteeing zero false-positive fuzz failures in `ContractFuzz`!

---

## 2. WCAG-Accessible `FormView` Auto-Rendering & Multi-Form `idPrefix` (`FormView.flix`)

Open [`src/Weft/FormView.flix`](../src/Weft/FormView.flix) (`556` lines). Look at the seven-field `FormView[a]` state record (`lines 25-35`):

```flix
pub enum FormView[a] {
    case FormView({
        codec      = Codec[a],
        fieldMetas = Map[String, FieldMeta],
        ordered    = List[FieldMeta],
        values     = Map[String, String],
        errors     = ValidationErrors,
        csrfToken  = Option[String],
        idPrefix   = String
    })
}
```

Three lifecycle constructors populate `FormView[a]` (`lines 44-81`):
- **`FormView.empty(codec)`:** Blank initial `GET /products/new` render (`values = Map.empty()`, `errors = ValidationError.empty()`).
- **`FormView.fromValue(codec, currentValue, errs)`:** Pre-populates `GET /products/42/edit` by encoding `currentValue: a` through `Codec.encodeFormMap(codec, currentValue)`.
- **`FormView.fromMap(codec, rawValues, errs)`:** Re-renders `422 Unprocessable Entity` form submissions from `Req.formParams()` + `ValidationErrors` so the user's raw typed text (even `"forty"` inside a numeric field!) stays intact while inline errors highlight what to fix.

And look at the three page-hygiene combinators (`lines 102-120`):
- **`FormView.withCsrf(tok, fv)` / `FormView.withSessionCsrf(fv)`:** Attaches the session's synchronizer token so `FormView.csrfInput(fv)` (and `FormView.autoFields(fv)`) automatically emits `<input type="hidden" name="_csrf" value="...">`.
- **`FormView.withIdPrefix(prefix, fv)` (`lines 117-120`):** By default `idPrefix` is `"field-"`, producing `<label for="field-email">` and `<input id="field-email">`. What happens when one HTML page renders **two forms sharing a field name**—for instance, a navbar `#login` modal with `email` and a footer `#newsletter` form with `email`, or two inline HTMX row-edit forms? Duplicate DOM `id="field-email"` attributes violate HTML5 and break screen-reader `<label for="...">` focus! Piping `|> FormView.withIdPrefix("newsletter-")` scopes every `id`, `for`, and `aria-describedby="newsletter-email-error"` cleanly via `domIdFor` (`lines 151-154`).

### Constraint Projection (`codecConstraintAttrs`) & `autoFieldLabeled` Dispatch

Read `a11yErrorAttrs` and `codecConstraintAttrs` (`FormView.flix:445-453, 463-481`) verbatim:

```flix
def a11yErrorAttrs(fieldName: String, domId: String, fv: FormView[a]): View =
    if (hasError(fieldName, fv))
        View.frag(Vector#{
            View.cls("is-invalid"),
            View.aria("invalid", "true"),
            View.aria("describedby", "${domId}-error")
        })
    else
        View.empty()

def codecConstraintAttrs(fieldName: String, fv: FormView[a]): View = {
    let FormView.FormView(r) = fv;
    match Map.get(fieldName, r#fieldMetas) {
        case None => View.empty()
        case Some(FieldMeta.FieldMeta(m)) =>
            let reqAttr = View.boolAttr("required", m#required);
            let cAttrs = m#constraints |> List.map(c -> match c {
                case Constraint.NonEmpty     => if (m#required) View.minlength(1) else View.empty()
                case Constraint.MinLength(n) => View.minlength(n)
                case Constraint.MaxLength(n) => View.maxlength(n)
                case Constraint.MinInt(n)    => View.minAttr("${n}")
                case Constraint.MaxInt(n)    => View.maxAttr("${n}")
                case Constraint.MinInt64(n)  => View.minAttr("${n}")
                case Constraint.MaxInt64(n)  => View.maxAttr("${n}")
                case _                       => View.empty()
            });
            View.frag(Vector#{ reqAttr, View.fragList(cAttrs) })
    }
}
```

Trace the exact dispatch tree inside `autoFieldLabeled(fieldName, labelText, fv)` (`lines 345-373`)—and note how explicit helpers (`textareaField`, `selectField`, `checkboxField`, `passwordField`, `errorSummary`) integrate seamlessly with it:
1. **`extractEnumChoices(m#schema, m#constraints)` (`lines 489-502`):** If the field carries `Constraint.OneOf(choices)` or unwraps to `Schema.EnumValues(choices)`, renders `selectField` (`lines 262-296`), emitting a leading `<option value="" selected>—</option>` placeholder (with `selected` active whenever `curVal` is empty) **if and only if `not isFieldRequired(fieldName, fv)`**!
2. **`unwrapNullable(m#schema)` (`lines 483-487`, peeling both `Schema.Nullable` and `Schema.Annotated`):**
   - `Schema.Prim("boolean", _)` → `checkboxField` (`lines 305-333`, hidden `"false"` + checkbox `"true"`).
   - `Schema.Prim("integer", _)` → `numberField` (`<input type="number">` with `min`/`max` from `codecConstraintAttrs`).
   - `Schema.Prim("number", _)` → `inputField(..., "number", Vector#{ View.stepAttr("any") }, fv)` (without `step="any"`, HTML5 browsers reject decimal inputs like `19.99` on `<input type="number">`!).
3. **String Heuristic Fallbacks (`lines 363-370`):**
   - `hasEmailFormat(m#constraints, m#schema)` → `emailField` (`<input type="email">`).
   - `isPasswordName(fieldName)` (`lines 513-516`, case-insensitive `"password"` or `"passwd"` substring) → `passwordField` (`<input type="password">`). Look at `inputField` line `210`: **`let curVal = if (inputType == "password") "" else valueOf(fieldName, fv);`**. Even when `FormView.fromMap` holds the raw submitted map on a `422` validation failure, password inputs **unconditionally clear `value=""`** so plaintext passwords never echo back into HTML responses, disk caches, or `/_behaviors` snapshots!
   - Everything else → `textField` (while `humanizeLabel` / `splitCamelWords` / `capitalizeWord` at `lines 518-554` turns `"discount_bps"` or `"discountBps"` into `"Discount Bps"` automatically, and `FormView.errorSummary` at `lines 176-191` renders a top-of-form `<div class="weft-form-errors" role="alert"><ul>...</ul></div>` summary banner whenever `errors` is non-empty).

---

## 3. Inside `Weft.Endpoint`: Input Composition Algebra, Reverse URLs & Erased Closures

Open [`src/Weft/Endpoint.flix`](../src/Weft/Endpoint.flix) (`911` lines). An `Endpoint[inp, out]` (`lines 34-44`) reifies an entire bidirectional HTTP contract—server decoder, reverse URL builder, test client encoder, SplitMix64 input sampler, server response encoder, client response verifier, and type-erased `EndpointMeta`—as a single immutable record:

```flix
pub enum Endpoint[inp, out] {
    case Endpoint({
        meta           = EndpointMeta,
        decodeRequest  = Unit -> inp \ {Req, HttpError, ValidationError},
        encodeUrl      = Option[inp -> String],
        encodeRequest  = Option[inp -> Request -> Request],
        sampleInput    = Option[Int64 -> inp],
        encodeResponse = out -> Response,
        decodeResponse = Response -> Result[String, out]
    })
}
```

### The Polymorphic Input & Output Composition Algebra (`withInput` & `withOutput`)

Instead of forcing users to wrap route inputs in clumsy boilerplate enums (`case PathAndBody(id, body)`), `Endpoint.flix` evolves the type parameters `inp` and `out` directly through `withInput` (`lines 150-168`) and `withOutput` (`lines 170-186`)!

Watch how piping combinators evolves `Endpoint[inp, out]` cleanly across every input combination:

| Pipeline Combinators Applied | Resulting Static Type | How `decodeRequest`, `encodeUrl`, `encodeRequest` & `sampleInput` Compose |
|---|---|---|
| `Endpoint.get("/health")` (`make`, `lines 101-135`; `get`..`delete`, `137-141`) | `Endpoint[Unit, Unit]` | `decodeRequest = () -> ()`, `sampleInput = Some(_ -> ())`, auto-extracts `:param` string placeholders into `meta#params` |
| `\|> Endpoint.jsonBody(bCodec)` (`190-217`) or `formBody(bCodec)` (`219-242`) | `Endpoint[b, out]` | Decodes JSON (`400`/`422`) or form (`422`); `encodeRequest` sets `Content-Type` + serialized body; attaches malformed-JSON & `Codec` negative payloads to `invalidRawPayloads` |
| `\|> Endpoint.pathCodec("id", Codec.int64(), desc)` (`246-272`) | `Endpoint[Int64, out]` | Replaces auto string `:id` param with typed schema; decodes `:id` via `Codec.decodeText` (`400` on mismatch); sets `encodeUrl = Some(id -> resolvePath(...))` |
| `\|> Endpoint.pathCodec2("org", c1, d1, "id", c2, d2)` (`274-308`) | `Endpoint[(p1, p2), out]` | Decodes `(p1, p2)` tuple; `encodeUrl` resolves both `:org` and `:id`; `sampleInput` decorrelates `c2` with `Codec.mixSeed(seed, 7i64)` |
| `\|> Endpoint.queryCodec(qCodec)` (`310-340`) | `Endpoint[q, out]` | Expands `Codec.fields(qCodec)` into OpenAPI `query` params; decodes `Req.queryParamsAll()` via `Codec.decodeFormMultiMapOrFail` (`422`); `encodeUrl` appends `?${qs}` when non-empty |
| `(pathCodec or queryCodec) \|> Endpoint.withJsonBody(bCodec)` (`342-369`) or `withFormBody(bCodec)` (`371-394`) | `Endpoint[(p, b), out]` | **Pairs existing `p` with body `b`!** `decodeRequest` decodes `(pVal, bVal)`; `encodeUrl` projects `fst(pair)`; `encodeRequest` serializes `snd(pair)`; `sampleInput` pairs `pGen(seed)` with `Codec.generate(mixSeed(seed, 13i64/17i64), bCodec)`! |

Look at `withJsonBody` (`Endpoint.flix:361-368`) to admire how four lines of tuple projection fuse URL parameters and request bodies seamlessly:

```flix
withInput(
    nextMeta,
    () -> { let pVal = (r#decodeRequest)(); let bVal = Codec.decodeJsonStringOrFail(bCodec, Req.body()); (pVal, bVal) },
    Option.map(uFn -> (pair: (p, b)) -> uFn(fst(pair)), r#encodeUrl),
    Some(pair -> req -> req |> Request.withHeader("Content-Type", "application/json") |> Request.withBody(Codec.encodeString(bCodec, snd(pair)))),
    Option.map(pGen -> (seed: Int64) -> (pGen(seed), Codec.generate(Codec.mixSeed(seed, 13i64), bCodec)), r#sampleInput),
    ep
)
```

On the output axis (`lines 408-505`), `jsonResponse(status, outCodec)`, `htmlResponse(status)` (`out = View`), `redirectResponse(status)` / `seeOtherResponse` (`out = String` `Location` header!), `noContentResponse` (`out = Unit`), `textResponse(status)`, and `rawResponse(status)` simultaneously wire `encodeResponse` for the server *and* `decodeResponse` + `verifyContractResponse` for tests and `ContractFuzz`!

### Server Mounting, Reverse Routing & Typed In-Process Test Calls (`Endpoint.flix:576-709`)

Once an `Endpoint[inp, out]` value is defined, four call sites consume it with compile-time type safety:
1. **Server Mounting (`Router.implement` at `Router.flix:88-93` / `Endpoint.mount` at `Endpoint.flix:576-588`):**
   `Router.implement(updateProductEp(), match (id, input) -> ..., router)` registers `(m#method, m#pattern, r#meta)` on the router and runs `let input = (r#decodeRequest)(); let output = h(input); (r#encodeResponse)(output)`, adding `{Req, HttpError, ValidationError}` to the router's effect row.
2. **Injection-Safe Reverse URLs (`Endpoint.url`, `url0`, `urlWithQuery`, `resolvePath`, `lines 590-624`):**
   Look at `resolvePath` (`lines 613-624`): every `:param` segment is substituted through **`Url.encodePathSegment`** (`"/"` → `"%2F"`, `"?"` → `"%3F"`), preventing path-traversal or query-injection bugs when generating `<a href="${Endpoint.url(showUserEp(), username)}">` links or `303 See Other` redirects!
3. **Zero-Boilerplate Typed Client Tests (`toRequest`, `testCall`, `testCallDecoded`, `lines 626-709`):**
   In integration tests, `Endpoint.testCallDecoded(updateProductEp(), (42i64, newProd), app)` builds the complete `PUT /products/42` `Request` with `Content-Type: application/json` and encoded JSON body, dispatches `app(req)` in memory, verifies `Response.statusCode(res) == 200`, and decodes the response body back into `Result[String, Product]`!
4. **Type-Erased `EndpointMeta` & Scope-Prefix Propagation (`lines 75-97, 759-766`):**
   Because `Router[ef]` holds heterogeneous routes (`Endpoint[Unit, List[Product]]` alongside `Endpoint[(Int64, CouponInput), Coupon]`), `EndpointMeta` stores **type-erased closures** (`sampleUrl: Option[Int64 -> String]`, `sampleRequestBody: Option[Int64 -> (String, String)]`, `verifyContractResponse: Response -> Result[String, Unit]`). And when `Router.scope("/api/v1", sub, root)` calls `Endpoint.prefixMeta("/api/v1", m)` (`lines 759-766`), it prefixes *both* `r#pattern` and `r#sampleUrl` (`Option.map(uGen -> seed -> Url.joinPaths(p, uGen(seed)), r#sampleUrl)`) so `ContractFuzz` always fuzzes the true mounted URL!

### Why Invalid `:param` Segments Return `400` While Invalid Queries/Forms Return `422`

Compare `Endpoint.decodePathSegment` (`Endpoint.flix:396-404`) + `Form.decodeText` (`Codec/Form.flix:53-65`) against `Endpoint.queryCodec` (`Endpoint.flix:334`):

```flix
// In src/Weft/Codec/Form.flix:53-65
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

// In src/Weft/Endpoint.flix:396-404
def decodePathSegment(paramNameStr: String, codec: Codec[p]): p \ {Req, HttpError} =
    match Req.param(paramNameStr) {
        case None => HttpError.badRequest("Missing path parameter '${paramNameStr}'")
        case Some(rawVal) =>
            match Codec.decodeText(paramNameStr, codec, rawVal) {
                case Ok(v)     => v
                case Err(errs) => HttpError.badRequest("Invalid path parameter '${paramNameStr}': ${ValidationError.summary(errs)}")
            }
    }
```

Notice the intentional HTTP semantics: a malformed URL path like `GET /products/not-an-id` fails URI resource identification (`400 Bad Request` via `HttpError.badRequest`, automatically documented by `Endpoint.pathCodec` via `addErrorIfAbsent(Status.badRequest(), ...)`), whereas a valid URI carrying invalid query filter fields (`GET /products?minPrice=-50`) or invalid form/JSON body fields fails entity validation (`422 Unprocessable Entity` via `ValidationError`, documented via `addErrorIfAbsent(Status.unprocessableEntity(), ...)`).

### End-to-End SSR Form Lifecycle Trace (`Codec` + `FormView` + `Endpoint`)

Put `Codec`, `Codec.Form`, `FormView`, and `Endpoint` together in a single SSR create-coupon flow to see how zero field definitions repeat across `GET`, invalid `POST 422`, and valid `POST 303`:

```flix
pub def renderCouponForm(fv: FormView[CouponInput]): View =
    View.form(Vector#{
        View.method("post"),
        View.action("/coupons"),
        FormView.errorSummary(fv),
        FormView.autoFields(fv),
        View.button(Vector#{ View.type_("submit"), View.text("Create Coupon") })
    })

pub def newCouponPage(): View \ {Session, Random} =
    let fv = FormView.empty(couponCodec()) |> FormView.withSessionCsrf;
    View.page("New Coupon", renderCouponForm(fv))

pub def createCouponAction(): Response \ {Req, Session, Random, HttpError, CouponStore} = {
    let rawForm = Req.formParams();
    match Codec.decodeFormMap(couponCodec(), rawForm) {
        case Err(errs) =>
            let fv = FormView.fromMap(couponCodec(), rawForm, errs) |> FormView.withSessionCsrf;
            View.toResponseWithStatus(Status.unprocessableEntity(), View.page("New Coupon", renderCouponForm(fv)))
        case Ok(input) =>
            let saved = CouponStore.create(input);
            Response.seeOther(Endpoint.url(showCouponEp(), saved#id))
    }
}
```

Trace what happens on the wire when a staff user submits `code=&bps=9999`:
1. `Codec.decodeFormMap` runs `formMultiMapToJson` → `{"code": "", "bps": 9999}` → `Codec.decode` collects `"code": ["Must not be empty"]` and `"bps": ["Must be at most 5000"]`.
2. `FormView.fromMap(couponCodec(), rawForm, errs) |> FormView.withSessionCsrf` retains `rawForm` (`"bps" -> "9999"`) and attaches the active `_csrf` hidden input.
3. `renderCouponForm(fv)` returns `422 Unprocessable Entity` HTML containing:
   - Top banner `<div class="weft-form-errors" role="alert"><ul><li>Bps: Must be at most 5000</li><li>Code: Must not be empty</li></ul></div>` (ordered lexicographically by field key via `Map.toList`).
   - `<input class="is-invalid" type="text" id="field-code" name="code" value="" required minlength="1" aria-invalid="true" aria-describedby="field-code-error">` + `<span class="weft-error" id="field-code-error" role="alert">Must not be empty</span>` (note `class="..."` is always emitted first by `View.writeAttrs` Pass 1).
   - `<input class="is-invalid" type="number" id="field-bps" name="bps" value="9999" required min="1" max="5000" aria-invalid="true" aria-describedby="field-bps-error">`—keeping `"9999"` right in the box for the user to edit!
4. When corrected to `code=SPRING20&bps=2000`, `Codec.decodeFormMap` returns `Ok(CouponInput)`, `CouponStore.create` persists it, and `Endpoint.url(showCouponEp(), saved#id)` generates a compile-time–checked `303 See Other` redirect to `"/coupons/42"`.

---

## 4. Inside `Weft.OpenApi`: AST, `$ref` Hoisting & OpenAPI 3.1 Serialization

Open [`src/Weft/OpenApi.flix`](../src/Weft/OpenApi.flix) (`451` lines) alongside `Endpoint.toOpenApi` (`Endpoint.flix:799-858`, with schema helpers at `716-797`).

### The Four-Type OpenAPI 3.1 AST (`OpenApi.flix:16-68`)

Alongside `Param` (`lines 45-53`) and `Operation` (`lines 58-68`), the document root `OpenApi` and JSON Schema sum type `Schema` look like this (`lines 16-40`):

```flix
pub enum OpenApi {
    case OpenApi({
        title           = String,
        version         = String,
        description     = Option[String],
        servers         = List[(String, String)],
        securitySchemes = Map[String, Json],
        schemas         = Map[String, Schema],
        paths           = Map[String, Map[String, Operation]]
    })
}

pub enum Schema {
    case Prim(String, Option[String])
    case EnumValues(List[String])
    case ArrayOf(Schema)
    case Obj(List[(String, Schema, Bool)])
    case Nullable(Schema)
    case Ref(String)
    case Raw(Json)
    case Annotated(Schema, List[(String, Json)])
}
```

Trace the four-stage transformation when `Router.toOpenApi("Store API", "1.0.0", router)` executes:

1. **Component Schema Hoisting (`registerNamedSchema` & `schemaRefOrInline`, `Endpoint.flix:788-797`):**
   For every endpoint's `requestSchema` and `responseSchema`, if `Codec.metaName(sm) != "Anonymous"` (any object built via `Codec.obj("Product", ...)` or scalar named via `Codec.withName`), `registerNamedSchema` hoists the full `Schema` once into `spec#schemas` (`#/components/schemas/Product`), while `schemaRefOrInline` replaces the inline request/response schema on the operation with `Schema.Ref("Product")` (`{"$ref": "#/components/schemas/Product"}`). Anonymous primitives or lists inline directly.
2. **Auto-Synthesizing Undeclared `:param`s & Security Schemes (`Endpoint.flix:803-856`):**
   - If a route used `Router.routeSpec` or a plain `Router.get("/orders/:orderId", ...)` without an explicit `Endpoint.pathCodec`, `Endpoint.toOpenApi` diffs `extractPatternParams(r#pattern)` against `declaredParamNames` (`lines 816-820`) and automatically injects `OpenApi.pathParam("orderId", OpenApi.stringSchema(), ...)` so OpenAPI validators never complain about undeclared `{orderId}` template variables!
   - `AuthSpec.Bearer` and `AuthSpec.Role(_)` automatically register `"bearerAuth"` (`type: "http", scheme: "bearer", bearerFormat: "JWT"`) in `components.securitySchemes` and attach `security: [{"bearerAuth": []}]` to the operation; `AuthSpec.Session` registers `"sessionAuth"` (`type: "apiKey", in: "cookie", name: "weft_session"`).
   - `OpenApi.emptyOperation` (`OpenApi.flix:134-143`) starts with `responses = Nil` so `201 Created` and `204 No Content` routes never emit phantom `200 OK` entries.
3. **Weft `:param` / `*wildcard` → OpenAPI `{param}` Conversion (`toOpenApiPath`, `OpenApi.flix:438-449`):**
   `OpenApi.withOperation` (`lines 241-248`) normalizes method names to lowercase (`"get"`, `"post"`) and runs `toOpenApiPath`, rewriting both `:id` and `*filepath` segments into `{id}` and `{filepath}` per the OpenAPI 3.1 Path Templating grammar.
4. **JSON Schema 2020-12 / OpenAPI 3.1.0 Serialization (`schemaToJson` & `swaggerUiHtml`, `OpenApi.flix:303-319, 342-381`):**
   Look at `Schema.Nullable`, `Schema.Ref`, `Schema.Raw`, and `Schema.Annotated` inside `schemaToJson` (`lines 363-380`):

```flix
case Schema.Nullable(inner) =>
    JObject(Map#{
        "anyOf" => JArray(Vector#{schemaToJson(inner), JObject(Map#{"type" => JString("null")})})
    })
case Schema.Ref(name) =>
    JObject(Map#{"$ref" => JString("#/components/schemas/${name}")})
case Schema.Raw(j) =>
    j
case Schema.Annotated(inner, kws) =>
    match schemaToJson(inner) {
        case JObject(m) =>
            let merged = List.foldLeft((acc, pair) -> {
                let (k, v) = pair;
                Map.insert(k, v, acc)
            }, m, kws);
            JObject(merged)
        case other => other
    }
```

   - In OpenAPI 3.0, combining `$ref` with `"nullable": true` was invalid JSON Schema. Emitting OpenAPI 3.1.0's `{"anyOf": [<inner>, {"type": "null"}]}` works uniformly whether `inner` is `Schema.Prim("string", None)` or `Schema.Ref("Address")`!
   - When `OpenApi.withSchemaKeywords` (`lines 92-97`) flattens chained `Schema.Annotated` layers, `schemaToJson` merges `"minLength"`, `"maximum"`, and `"description"` cleanly into the serialized `JObject`.
   - Even `OpenApi.swaggerUiHtml(title, specUrl)` (`lines 303-319`) models defense-in-depth: instead of interpolating `specUrl` inside `<script>SwaggerUIBundle({url: '${specUrl}'})</script>` (where a single quote in `specUrl` would inject arbitrary JS!), it renders `View.div(Vector#{ View.id("swagger-ui"), View.data("spec-url", specUrl) })` (HTML-attribute escaped!) and reads `el.getAttribute('data-spec-url')` from static JS!

---

## 5. Mainstream Ecosystem Comparison & Maintainer Checklist

| Ecosystem | Contract Mechanism | JSON API | HTML Form + Inline `422` SSR | OpenAPI 3.1 | Generative Boundary Fuzzing |
|---|---|---|---|---|---|
| **FastAPI + Pydantic (Python)** | Python type hints + Pydantic runtime metaclass | First-class | Weak (`Form(...)` requires separate template error plumbing) | First-class | Separate `schemathesis` / `hypothesis` setup |
| **Servant (Haskell)** | Type-level `:>` combinators (`ReqBody '[JSON] a :> Post '[JSON] b`) | First-class (+ reverse links!) | Separate `FromForm` + manual HTML views | Separate `ToSchema` typeclass instances | Separate `servant-quickcheck` + `Arbitrary` instances |
| **Phoenix + `Ecto.Changeset` (Elixir)** | `cast` + `validate_*` changeset pipeline | Good | Gold-standard `<.form for={@changeset}>` inline errors | Separate `open_api_spex` schemas | Manual `StreamData` generators |
| **Rails Strong Params + SimpleForm** | Imperative `params.require(:x).permit(...)` + model validations | Manual / Jbuilder | Great form UX, *coupled directly to DB ActiveRecord model* | Separate `rswag` DSL | Manual RSpec examples |
| **Weft (`Codec` + `Endpoint` + `FormView`)** | **One plain Flix value (`Codec[a]`)** | **First-class** | **First-class (`Codec.Form` + WCAG `FormView`)** | **Auto-derived (`Router.toOpenApi`)** | **Auto-derived (`ContractFuzz.assertContracts`)** |

### Maintainer Checklist When Extending `Endpoint`, `FormView`, or `OpenApi`

1. **Always update `Endpoint.prefixMeta` (`Endpoint.flix:759-766`) if you add any URL-bearing closure to `EndpointMeta`:** Because `Router.prefix` and `Router.scope` map `Endpoint.prefixMeta` over every route, keeping `pattern` and `sampleUrl` synchronized ensures nested sub-routers work transparently in `OpenApi` and `ContractFuzz`.
2. **Always peel `Schema.Annotated` before pattern-matching `OpenApi.Schema`:** Both `unwrapSchema` / `unwrapAnnotated` in `Codec/Form.flix:162-171` and `unwrapNullable` in `FormView.flix:483-487` recursively strip `Schema.Annotated`. Any new schema inspector must do the same so adding `Codec.withDescription` or `Codec.minInt` never masks a field's underlying `Prim`, `ArrayOf`, or `EnumValues` node.
3. **Nested Object `$ref` Hoisting Note:** Right now `Endpoint.collectSchemas` and `registerNamedSchema` (`Endpoint.flix:716-729, 792-797`) hoist top-level named request and response `SchemaMeta`s into `#/components/schemas/<Name>`, while nested child `Codec.obj` fields inside a parent object inline their `Schema.Obj` properties directly inside the parent component schema (valid OpenAPI 3.1.0 with zero dangling `$ref`s!). If you ever change `ObjCodec` to emit `Schema.Ref(childName)` for nested child objects, make sure `collectSchemas` also recursively traverses `FieldMeta` trees to register every referenced child schema in `spec#schemas`!

Next, Chapter 09 completes Part II by opening `src/Weft/View.flix` (`724` lines) and `src/Weft/Htmx.flix` (`281` lines) to dissect Weft's zero-allocation HTML serializer, four-layer XSS defense, and cache-safe HTMX hypermedia combinators.

---

[← Previous: Chapter 07](07-inside-codec-and-gen.md) · [Table of Contents](README.md) · [Next: Chapter 09 →](09-view-engine-and-progressive-htmx.md)
