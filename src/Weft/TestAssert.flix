pub mod Weft.TestAssert {
    use Util.Json
    use Util.Json.FromJson
    use Util.Json.Json.{JArray, JNull, JObject, JString}
    use Weft.Behavior
    use Weft.Response
    use Weft.Status
    use Weft.TestClient

    ///
    /// Ergonomic HTTP response assertion helpers using Flix's standard `Assert` effect.
    /// Every failure includes the actual HTTP status and a truncated body preview for
    /// fast debugging without manual `println` calls.
    ///

    // --- Status Assertions ---

    ///
    /// Asserts that `res` has the exact HTTP status code `expectedCode`.
    ///
    pub def status(expectedCode: Int32, res: Response): Unit \ Assert = {
        let actualCode = Response.statusCode(res);
        if (actualCode == expectedCode)
            Behavior.noteAssertion("Status is ${expectedCode} ${Status.reason(Response.status(res))}")
        else Assert.fail(
            "Expected HTTP ${expectedCode}, got ${actualCode} (${Status.reason(Response.status(res))}). Body: ${bodyPreview(res)}"
        )
    }

    pub def ok(res: Response): Unit \ Assert              = status(200, res)
    pub def created(res: Response): Unit \ Assert         = status(201, res)
    pub def noContent(res: Response): Unit \ Assert       = status(204, res)
    pub def badRequest(res: Response): Unit \ Assert      = status(400, res)
    pub def unauthorized(res: Response): Unit \ Assert    = status(401, res)
    pub def forbidden(res: Response): Unit \ Assert       = status(403, res)
    pub def notFound(res: Response): Unit \ Assert        = status(404, res)
    pub def conflict(res: Response): Unit \ Assert        = status(409, res)
    pub def unprocessable(res: Response): Unit \ Assert   = status(422, res)
    pub def tooManyRequests(res: Response): Unit \ Assert = status(429, res)

    // --- Redirect Assertions ---

    ///
    /// Asserts that `res` is an HTTP redirect (`301`/`302`/`303`/`307`/`308`) with
    /// `Location` equal to `expectedLocation`.
    ///
    pub def redirectsTo(expectedLocation: String, res: Response): Unit \ Assert = {
        let loc = requireRedirectLocation(res);
        if (loc == expectedLocation)
            Behavior.noteAssertion("Redirects to ${expectedLocation}")
        else Assert.fail(
            "Expected redirect Location '${expectedLocation}', got '${loc}' (HTTP ${Response.statusCode(res)})"
        )
    }

    ///
    /// Asserts that `res` is an HTTP redirect (`301`/`302`/`303`/`307`/`308`) whose
    /// `Location` starts with `prefix`, returning the full `Location` value.
    ///
    pub def redirectsPrefix(prefix: String, res: Response): String \ Assert = {
        let loc = requireRedirectLocation(res);
        if (String.startsWith({prefix = prefix}, loc)) {
            Behavior.noteAssertion("Redirects to ${loc}");
            loc
        }
        else {
            Assert.fail(
                "Expected redirect Location starting with '${prefix}', got '${loc}' (HTTP ${Response.statusCode(res)})"
            );
            loc
        }
    }

    ///
    /// Asserts that `res` is an HTTP redirect (`301`/`302`/`303`/`307`/`308`) and returns
    /// its `Location` header value (recording it as a verified behavior assertion).
    ///
    pub def redirectLocation(res: Response): String \ Assert = {
        let loc = requireRedirectLocation(res);
        Behavior.noteAssertion("Redirects to ${loc}");
        loc
    }

    ///
    /// Behavior-aware equality assertion that both verifies `actual == expected` and records
    /// a plain-English assertion for `Weft.BehaviorUi` (`/_behaviors`).
    ///
    pub def eq(label: String, expected: a, actual: a): Unit \ Assert with Eq[a], ToString[a] =
        if (actual == expected)
            Behavior.noteAssertion("${label} equals ${expected}")
        else
            Assert.fail("Expected ${label} to equal '${expected}', got '${actual}'")

    ///
    /// Asserts that `res` carries an HTMX `HX-Redirect` header equal to `expectedLocation`.
    ///
    pub def hxRedirectsTo(expectedLocation: String, res: Response): Unit \ Assert =
        header("HX-Redirect", expectedLocation, res)

    // --- Body Assertions ---

    ///
    /// Asserts that the text body of `res` contains `substr`.
    ///
    pub def bodyContains(substr: String, res: Response): Unit \ Assert = {
        let b = Response.body(res);
        if (String.contains({substr = substr}, b))
            Behavior.noteAssertion("Response contains \"${substr}\"")
        else Assert.fail(
            "Expected body to contain '${substr}' (HTTP ${Response.statusCode(res)}). Body: ${bodyPreview(res)}"
        )
    }

    ///
    /// Asserts that the HTML-unescaped text of `res` contains `plainText`
    /// (decodes `&amp;`, `&lt;`, `&gt;`, `&quot;`, `&#39;`, `&#x27;`, and `&nbsp;` so plain-English
    /// checks like `"Subscribe & Save"` or `"'archived'"` match rendered HTML naturally).
    ///
    pub def bodyContainsText(plainText: String, res: Response): Unit \ Assert = {
        let b = unescapeHtmlEntities(Response.body(res));
        if (String.contains({substr = plainText}, b))
            Behavior.noteAssertion("Response text contains \"${plainText}\"")
        else Assert.fail(
            "Expected unescaped body text to contain '${plainText}' (HTTP ${Response.statusCode(res)}). Body: ${bodyPreview(res)}"
        )
    }

    ///
    /// Asserts that the text body of `res` does NOT contain `substr`.
    ///
    pub def bodyNotContains(substr: String, res: Response): Unit \ Assert = {
        let b = Response.body(res);
        if (not String.contains({substr = substr}, b))
            Behavior.noteAssertion("Response does not contain \"${substr}\"")
        else Assert.fail(
            "Expected body NOT to contain '${substr}' (HTTP ${Response.statusCode(res)}). Body: ${bodyPreview(res)}"
        )
    }

    ///
    /// Asserts exact equality on the text body of `res`.
    ///
    pub def bodyEq(expected: String, res: Response): Unit \ Assert = {
        Assert.assertEq(expected = expected, Response.body(res));
        Behavior.noteAssertion("Response equals \"${expected}\"")
    }

    // --- Header Assertions ---

    ///
    /// Asserts that header `name` (case-insensitive) equals `expectedValue`.
    ///
    pub def header(name: String, expectedValue: String, res: Response): Unit \ Assert =
        match Response.header(name, res) {
            case Some(actual) if actual == expectedValue =>
                Behavior.noteAssertion("Header ${name} = \"${expectedValue}\"")
            case Some(actual) =>
                Assert.fail("Expected header '${name}' = '${expectedValue}', got '${actual}' (HTTP ${Response.statusCode(res)})")
            case None =>
                Assert.fail("Expected header '${name}' = '${expectedValue}', but header was absent (HTTP ${Response.statusCode(res)})")
        }

    ///
    /// Asserts that header `name` is present and contains `substr`.
    ///
    pub def headerContains(name: String, substr: String, res: Response): Unit \ Assert =
        match Response.header(name, res) {
            case Some(actual) if String.contains({substr = substr}, actual) =>
                Behavior.noteAssertion("Header ${name} contains \"${substr}\"")
            case Some(actual) =>
                Assert.fail("Expected header '${name}' to contain '${substr}', got '${actual}' (HTTP ${Response.statusCode(res)})")
            case None =>
                Assert.fail("Expected header '${name}' containing '${substr}', but header was absent (HTTP ${Response.statusCode(res)})")
        }

    ///
    /// Asserts that header `name` is present and returns its value.
    ///
    pub def headerPresent(name: String, res: Response): String \ Assert =
        match Response.header(name, res) {
            case Some(v) =>
                Behavior.noteAssertion("Header ${name} is present");
                v
            case None =>
                Assert.fail("Expected header '${name}' to be present (HTTP ${Response.statusCode(res)})");
                ""
        }

    ///
    /// Asserts that header `name` is absent.
    ///
    pub def headerAbsent(name: String, res: Response): Unit \ Assert =
        match Response.header(name, res) {
            case None => Behavior.noteAssertion("Header ${name} is absent")
            case Some(v) =>
                Assert.fail("Expected header '${name}' to be absent, but got '${v}' (HTTP ${Response.statusCode(res)})")
        }

    ///
    /// Asserts that `Content-Type` contains `substr` (e.g. `"application/json"` or `"text/html"`).
    ///
    pub def contentTypeContains(substr: String, res: Response): Unit \ Assert =
        headerContains("Content-Type", substr, res)

    // --- JSON Assertions ---

    ///
    /// Parses the response body as JSON, failing with a diagnostic preview on invalid JSON.
    ///
    pub def json(res: Response): Json \ Assert =
        match Response.json(res) {
            case Ok(j) => j
            case Err(err) =>
                Assert.fail("Expected valid JSON response (HTTP ${Response.statusCode(res)}): ${err}. Body: ${bodyPreview(res)}");
                JNull
        }

    ///
    /// Parses and decodes the response body via `Util.Json.FromJson`, failing with a diagnostic message on error.
    ///
    pub def decodeJson(res: Response): a \ Assert with FromJson[a] =
        match Response.decodeJson(res) {
            case Ok(v) => v
            case Err(err) =>
                Assert.fail("Failed to decode JSON response (HTTP ${Response.statusCode(res)}): ${err}. Body: ${bodyPreview(res)}");
                unreachable!()
        }

    ///
    /// Asserts that the JSON object response has top-level `field` equal to `expected`.
    ///
    pub def jsonField(field: String, expected: Json, res: Response): Unit \ Assert = {
        let j = json(res);
        match FromJson.getAtKey(field, j) {
            case Ok(actual) if actual == expected =>
                Behavior.noteAssertion("JSON field '${field}' = ${Json.toCompactString(expected)}")
            case Ok(actual) =>
                Assert.fail(
                    "Expected JSON field '${field}' = ${Json.toCompactString(expected)}, got ${Json.toCompactString(actual)} (HTTP ${Response.statusCode(res)})"
                )
            case Err(_) =>
                Assert.fail(
                    "Expected JSON field '${field}' = ${Json.toCompactString(expected)}, but field was missing. Body: ${bodyPreview(res)}"
                )
        }
    }

    enum PathStep {
        case Field(String)
        case Index(Int32)
    }

    def parseJsonPath(dottedPath: String): Result[String, List[PathStep]] = {
        let len = String.length(dottedPath);
        if (len == 0) Err("path must not be empty")
        else {
            def charsToStr(revChars: List[Char]): String =
                List.reverse(revChars) |> List.map(Char.toString) |> String.intercalate("");
            def findClose(k: Int32): Option[Int32] =
                if (k >= len) None
                else if (String.charAt(k, dottedPath) == ']') Some(k)
                else findClose(k + 1);
            def loop(i: Int32, acc: List[PathStep], cur: List[Char], expectSegment: Bool, afterBracket: Bool): Result[String, List[PathStep]] =
                if (i >= len) {
                    if (not List.isEmpty(cur))
                        Ok(List.reverse(PathStep.Field(charsToStr(cur)) :: acc))
                    else if (expectSegment)
                        Err("empty path segment")
                    else
                        Ok(List.reverse(acc))
                } else {
                    let c = String.charAt(i, dottedPath);
                    if (afterBracket) {
                        if (c == '.') {
                            if (i + 1 >= len) Err("trailing '.' in path")
                            else loop(i + 1, acc, Nil, true, false)
                        } else if (c == '[') {
                            match findClose(i + 1) {
                                case None => Err("unterminated '[' in path")
                                case Some(closeIdx) =>
                                    let numStr = String.slice({start = i + 1}, {end = closeIdx}, dottedPath);
                                    match Int32.fromString(numStr) {
                                        case Some(idx) if idx >= 0 and String.forAll(ch -> ch >= '0' and ch <= '9', numStr) =>
                                            loop(closeIdx + 1, PathStep.Index(idx) :: acc, Nil, false, true)
                                        case _ => Err("invalid array index '[${numStr}]'")
                                    }
                            }
                        } else {
                            Err("expected '.' or '[' after ']'")
                        }
                    } else if (c == '\\') {
                        if (i + 1 >= len) Err("trailing escape '\\' in path")
                        else loop(i + 2, acc, String.charAt(i + 1, dottedPath) :: cur, false, false)
                    } else if (c == '.') {
                        if (List.isEmpty(cur)) Err("empty path segment")
                        else if (i + 1 >= len) Err("trailing '.' in path")
                        else loop(i + 1, PathStep.Field(charsToStr(cur)) :: acc, Nil, true, false)
                    } else if (c == '[') {
                        let baseAcc =
                            if (List.isEmpty(cur)) acc
                            else PathStep.Field(charsToStr(cur)) :: acc;
                        match findClose(i + 1) {
                            case None => Err("unterminated '[' in path")
                            case Some(closeIdx) =>
                                let numStr = String.slice({start = i + 1}, {end = closeIdx}, dottedPath);
                                match Int32.fromString(numStr) {
                                    case Some(idx) if idx >= 0 and String.forAll(ch -> ch >= '0' and ch <= '9', numStr) =>
                                        loop(closeIdx + 1, PathStep.Index(idx) :: baseAcc, Nil, false, true)
                                    case _ => Err("invalid array index '[${numStr}]'")
                                }
                        }
                    } else if (c == ']') {
                        Err("unexpected ']' in path")
                    } else {
                        loop(i + 1, acc, c :: cur, false, false)
                    }
                };
            loop(0, Nil, Nil, true, false)
        }
    }

    def lookupArrayIndex(idx: Int32, xs: Vector[Json]): Option[Json] =
        if (idx < 0 or idx >= Vector.length(xs)) None
        else Some(Vector.get(idx, xs))

    ///
    /// Traverses a path (e.g. `"data.product.slug"`, `"items[0].id"`, `"items.0.id"`,
    /// or escaped dots `"meta.a\\.b"`) inside a JSON response, failing with a diagnostic
    /// message if the path syntax is invalid or any segment/index is missing.
    ///
    pub def jsonPath(dottedPath: String, res: Response): Json \ Assert = {
        let root = json(res);
        match parseJsonPath(dottedPath) {
            case Err(reason) =>
                Assert.fail("Invalid JSON path '${dottedPath}': ${reason}");
                JNull
            case Ok(steps) =>
                def walk(cur: Json, rem: List[PathStep]): Option[Json] =
                    match rem {
                        case Nil => Some(cur)
                        case PathStep.Index(idx) :: rest =>
                            match cur {
                                case JArray(xs) =>
                                    match lookupArrayIndex(idx, xs) {
                                        case Some(next) => walk(next, rest)
                                        case None       => None
                                    }
                                case _ => None
                            }
                        case PathStep.Field(k) :: rest =>
                            match cur {
                                case JObject(m) =>
                                    match Map.get(k, m) {
                                        case Some(next) => walk(next, rest)
                                        case None       => None
                                    }
                                case JArray(xs) =>
                                    match Int32.fromString(k) {
                                        case Some(idx) if idx >= 0 and String.forAll(c -> c >= '0' and c <= '9', k) =>
                                            match lookupArrayIndex(idx, xs) {
                                                case Some(next) => walk(next, rest)
                                                case None       => None
                                            }
                                        case _ => None
                                    }
                                case _ => None
                            }
                    };
                match walk(root, steps) {
                    case Some(v) => v
                    case None =>
                        Assert.fail("Expected JSON path '${dottedPath}' to exist (HTTP ${Response.statusCode(res)}). Body: ${bodyPreview(res)}");
                        JNull
                }
        }
    }

    ///
    /// Asserts that the nested JSON value at `dottedPath` equals `expected`.
    ///
    pub def jsonPathEq(dottedPath: String, expected: Json, res: Response): Unit \ Assert = {
        let actual = jsonPath(dottedPath, res);
        if (actual == expected)
            Behavior.noteAssertion("JSON '${dottedPath}' = ${Json.toCompactString(expected)}")
        else
            Assert.fail("Expected JSON '${dottedPath}' = ${Json.toCompactString(expected)}, got ${Json.toCompactString(actual)} (HTTP ${Response.statusCode(res)})")
    }

    ///
    /// Extracts a JSON string at `dottedPath`, failing with a diagnostic message if missing or non-string.
    ///
    pub def jsonPathString(dottedPath: String, res: Response): String \ Assert =
        match jsonPath(dottedPath, res) {
            case JString(s) => s
            case other =>
                Assert.fail("Expected JSON string at '${dottedPath}', got ${Json.toCompactString(other)}");
                ""
        }

    ///
    /// Extracts a JSON integer (`Int64`) at `dottedPath`, failing with a diagnostic message if missing or non-integer.
    ///
    pub def jsonPathInt64(dottedPath: String, res: Response): Int64 \ Assert = {
        let v = jsonPath(dottedPath, res);
        match (FromJson.fromJson(v): Result[_, Int64]) {
            case Ok(n) => n
            case Err(_) =>
                Assert.fail("Expected JSON integer at '${dottedPath}', got ${Json.toCompactString(v)}");
                0i64
        }
    }

    // --- HTML / Form Assertions ---

    ///
    /// Extracts the CSRF token (`<meta name="csrf-token">` or `_csrf` input) from `res`,
    /// failing with a diagnostic body preview if absent.
    ///
    pub def csrfToken(res: Response): String \ Assert =
        match TestClient.extractCsrfToken(res) {
            case Some(tok) => tok
            case None =>
                Assert.fail("Expected CSRF token in HTML response (HTTP ${Response.statusCode(res)}). Body: ${bodyPreview(res)}");
                ""
        }

    ///
    /// Asserts that an HTML `<input ... name="<fieldName>" ... value="...">` tag in `res`
    /// has value equal to `expected`.
    ///
    pub def inputValue(fieldName: String, expected: String, res: Response): Unit \ Assert =
        match TestClient.extractInputValue(fieldName, res) {
            case Some(actual) if actual == expected =>
                Behavior.noteAssertion("Form input '${fieldName}' = \"${expected}\"")
            case Some(actual) =>
                Assert.fail("Expected input '${fieldName}' value '${expected}', got '${actual}'")
            case None =>
                Assert.fail("Expected input '${fieldName}' with value '${expected}', but input was not found. Body: ${bodyPreview(res)}")
        }

    // --- Internal Helpers ---

    def requireRedirectLocation(res: Response): String \ Assert = {
        let code = Response.statusCode(res);
        let isRedir = code == 301 or code == 302 or code == 303 or code == 307 or code == 308;
        if (not isRedir) {
            Assert.fail("Expected 3xx redirect status, got HTTP ${code} (${Status.reason(Response.status(res))}). Body: ${bodyPreview(res)}");
            ""
        } else {
            match Response.location(res) {
                case Some(loc) => loc
                case None =>
                    Assert.fail("Expected Location header on HTTP ${code} redirect, but it was absent");
                    ""
            }
        }
    }

    def unescapeHtmlEntities(raw: String): String =
        TestClient.decodeHtmlEntities(raw)

    def bodyPreview(res: Response): String = {
        let raw = Response.body(res);
        let maxLen = 240;
        if (String.length(raw) <= maxLen) raw
        else String.sliceLeft({end = maxLen}, raw) + "..."
    }

}
