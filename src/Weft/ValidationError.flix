pub mod Weft.ValidationError {
    use Util.Json
    use Util.Json.Json.{JObject, JString}
    use Util.Json.ToJson
    use Weft.Response
    use Weft.Status
    use Weft.ValidationError
    use Weft.ValidationError.ValidationErrors
    use Weft.View

    ///
    /// Zero-shot algebraic effect for short-circuiting with structured multi-field
    /// `ValidationErrors` (typically rendered as a `422 Unprocessable Entity` response).
    ///
    pub eff ValidationError {
        def fail(errors: ValidationErrors): Void
    }

    ///
    /// Immutable collection of field-keyed validation errors (`field -> List[message]`).
    ///
    pub enum ValidationErrors {
        case ValidationErrors(Map[String, List[String]])
    }

    instance Eq[ValidationErrors] {
        pub def eq(a: ValidationErrors, b: ValidationErrors): Bool =
            let ValidationErrors.ValidationErrors(x) = a;
            let ValidationErrors.ValidationErrors(y) = b;
            x == y
    }

    instance ToString[ValidationErrors] {
        pub def toString(e: ValidationErrors): String =
            Json.toCompactString(toJson(e))
    }

    // --- ValidationErrors Constructors, Accessors & Renderers ---

    pub def empty(): ValidationErrors =
        ValidationErrors.ValidationErrors(Map.empty())

    pub def fromMap(m: Map[String, List[String]]): ValidationErrors =
        ValidationErrors.ValidationErrors(Map.filter(xs -> not List.isEmpty(xs), m))

    pub def toMap(e: ValidationErrors): Map[String, List[String]] =
        let ValidationErrors.ValidationErrors(m) = e;
        m

    pub def isEmpty(e: ValidationErrors): Bool =
        Map.isEmpty(toMap(e))

    pub def nonEmpty(e: ValidationErrors): Bool =
        not isEmpty(e)

    ///
    /// Total number of error messages across all fields.
    ///
    pub def count(e: ValidationErrors): Int32 =
        Map.foldLeft((acc, xs) -> acc + List.length(xs), 0, toMap(e))

    ///
    /// Appends an error message for `field`.
    ///
    pub def add(field: String, message: String, e: ValidationErrors): ValidationErrors = {
        let m = toMap(e);
        let existing = Map.getWithDefault(field, Nil, m);
        ValidationErrors.ValidationErrors(Map.insert(field, List.append(existing, message :: Nil), m))
    }

    ///
    /// Merges two `ValidationErrors` collections, preserving all error messages per field.
    ///
    pub def merge(a: ValidationErrors, b: ValidationErrors): ValidationErrors =
        ValidationErrors.ValidationErrors(Map.unionWith(List.append, toMap(a), toMap(b)))

    pub def forField(field: String, e: ValidationErrors): List[String] =
        Map.getWithDefault(field, Nil, toMap(e))

    pub def firstForField(field: String, e: ValidationErrors): Option[String] =
        List.head(forField(field, e))

    pub def hasField(field: String, e: ValidationErrors): Bool =
        Map.memberOf(field, toMap(e))

    ///
    /// Returns a human-readable summary string (e.g. `"email: Invalid email; qty: Must be >= 1"`).
    ///
    pub def summary(e: ValidationErrors): String =
        Map.toList(toMap(e))
            |> List.flatMap(match (f, msgs) -> List.map(m -> "${f}: ${m}", msgs))
            |> String.intercalate("; ")

    ///
    /// Encodes the field error map as a JSON object (`{"field": ["msg1", ...]}`).
    ///
    pub def toJson(e: ValidationErrors): Json =
        JObject(Map.map(ToJson.toJson, toMap(e)))

    ///
    /// Renders a structured `422 Unprocessable Entity` JSON response:
    /// `{"status": 422, "reason": "Unprocessable Entity", "error": "Validation failed", "errors": {...}}`.
    ///
    pub def toJsonResponse(e: ValidationErrors): Response = {
        let payload = JObject(Map#{
            "status" => ToJson.toJson(422),
            "reason" => JString("Unprocessable Entity"),
            "error"  => JString("Validation failed"),
            "errors" => toJson(e)
        });
        Response.encodeJsonWithStatus(Status.unprocessableEntity(), payload)
    }

    ///
    /// Returns a pure `Weft.View` node for the first error on `field`
    /// (`<p class="field-error" role="alert">...</p>`) or `View.Empty` when absent.
    ///
    pub def fieldError(field: String, e: ValidationErrors): View =
        View.whenSome(firstForField(field, e), msg ->
            View.p(Vector#{
                View.cls("field-error"),
                View.role("alert"),
                View.text(msg)
            })
        )

    ///
    /// Alias for `fieldError`.
    ///
    pub def fieldErrorView(field: String, e: ValidationErrors): View =
        fieldError(field, e)

    // --- Handlers ---

    ///
    /// Discharges `ValidationError` by rendering structured `422` JSON error payloads
    /// containing the full `"errors": { "<field>": [...] }` map.
    ///
    pub def runAsJson(f: Unit -> Response \ ef): Response \ (ef - ValidationError) =
        run {
            f()
        } with handler ValidationError {
            def fail(errs, _k) = toJsonResponse(errs)
        }

    ///
    /// Discharges `ValidationError` using a custom `ValidationErrors -> Response` renderer.
    ///
    pub def runWith(
        render: ValidationErrors -> Response \ ef2,
        f: Unit -> Response \ ef1
    ): Response \ (ef1 - ValidationError) + ef2 =
        run {
            f()
        } with handler ValidationError {
            def fail(errs, _k) = render(errs)
        }

}
