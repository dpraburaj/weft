pub mod Weft.TestClient {
    use Util.Json
    use Weft.App
    use Weft.Multipart
    use Weft.Multipart.UploadedFile
    use Weft.Request
    use Weft.Response
    use Weft.Url

    import java.lang.Character

    ///
    /// Executes an `App[ef]` directly in memory — zero sockets, zero ports, zero `IO`!
    ///
    pub def send(req: Request, app: App[ef]): Response \ ef =
        app(req)

    pub def get(path: String, app: App[ef]): Response \ ef =
        app(Request.get(path))

    pub def head(path: String, app: App[ef]): Response \ ef =
        app(Request.head(path))

    pub def options(path: String, app: App[ef]): Response \ ef =
        app(Request.options(path))

    pub def delete(path: String, app: App[ef]): Response \ ef =
        app(Request.delete(path))

    pub def postText(path: String, body: String, app: App[ef]): Response \ ef =
        app(Request.post(path) |> Request.withHeader("Content-Type", "text/plain") |> Request.withBody(body))

    pub def postBytes(path: String, contentType: String, data: Vector[Int8], app: App[ef]): Response \ ef =
        app(Request.post(path)
            |> Request.withHeader("Content-Type", contentType)
            |> Request.withBytes(data))

    pub def postForm(path: String, fields: List[(String, String)], app: App[ef]): Response \ ef =
        app(Request.post(path)
            |> Request.withHeader("Content-Type", "application/x-www-form-urlencoded")
            |> Request.withBody(Url.encodeQuery(fields)))

    pub def postMultipart(
        path: String,
        fields: List[(String, String)],
        files: List[UploadedFile],
        app: App[ef]
    ): Response \ ef = {
        let boundary = "WeftTestBoundary7MA4YWxkTrZu0gW";
        let payload = Multipart.encode(boundary, fields, files);
        app(Request.post(path)
            |> Request.withHeader("Content-Type", "multipart/form-data; boundary=${boundary}")
            |> Request.withBytes(payload))
    }

    pub def postJson(path: String, payload: Json, app: App[ef]): Response \ ef =
        app(Request.post(path)
            |> Request.withHeader("Content-Type", "application/json")
            |> Request.withBody(Json.toCompactString(payload)))

    pub def putJson(path: String, payload: Json, app: App[ef]): Response \ ef =
        app(Request.put(path)
            |> Request.withHeader("Content-Type", "application/json")
            |> Request.withBody(Json.toCompactString(payload)))

    pub def patchJson(path: String, payload: Json, app: App[ef]): Response \ ef =
        app(Request.patch(path)
            |> Request.withHeader("Content-Type", "application/json")
            |> Request.withBody(Json.toCompactString(payload)))

    // --- HTML / CSRF Extraction Helpers for Tests ---

    ///
    /// Decodes standard HTML entities (`&amp;`, `&lt;`, `&gt;`, `&quot;`, `&apos;`, `&#39;`,
    /// `&#x27;`, `&nbsp;`, and decimal/hex numeric character references) in a single pass so
    /// sequences like `&amp;lt;` decode to `&lt;` and are never double-unescaped.
    ///
    pub def decodeHtmlEntities(raw: String): String =
        if (not String.contains({substr = "&"}, raw)) raw
        else region rc {
            let sb = StringBuilder.empty(rc);
            let len = String.length(raw);
            def findSemi(i: Int32, limit: Int32): Option[Int32] =
                if (i >= limit) None
                else {
                    let c = String.charAt(i, raw);
                    if (c == ';') Some(i)
                    else if (c == '&' or c == '<' or c == ' ' or c == '\n' or c == '\r' or c == '\t') None
                    else findSemi(i + 1, limit)
                };
            def decodeEntity(ent: String): Option[String] = match ent {
                case "amp"  => Some("&")
                case "lt"   => Some("<")
                case "gt"   => Some(">")
                case "quot" => Some("\"")
                case "apos" => Some("'")
                case "nbsp" => Some(" ")
                case _ =>
                    if (String.startsWith({prefix = "#x"}, ent) or String.startsWith({prefix = "#X"}, ent)) {
                        match Int32.parse(16, String.drop(2, ent)) {
                            case Ok(cp) if cp > 0 and cp <= 0x10FFFF and not (cp >= 0xD800 and cp <= 0xDFFF) =>
                                Some(Character.toString(cp))
                            case _ => None
                        }
                    } else if (String.startsWith({prefix = "#"}, ent)) {
                        match Int32.fromString(String.drop(1, ent)) {
                            case Some(cp) if cp > 0 and cp <= 0x10FFFF and not (cp >= 0xD800 and cp <= 0xDFFF) =>
                                Some(Character.toString(cp))
                            case _ => None
                        }
                    } else None
            };
            def loop(i: Int32): Unit \ {Read[rc], Write[rc]} =
                if (i >= len) ()
                else {
                    let c = String.charAt(i, raw);
                    if (c == '&') {
                        let limit = Int32.min(len, i + 14);
                        match findSemi(i + 1, limit) {
                            case Some(semi) =>
                                let ent = String.slice({start = i + 1}, {end = semi}, raw);
                                match decodeEntity(ent) {
                                    case Some(decoded) =>
                                        StringBuilder.appendString(decoded, sb);
                                        loop(semi + 1)
                                    case None =>
                                        StringBuilder.append(c, sb);
                                        loop(i + 1)
                                }
                            case None =>
                                StringBuilder.append(c, sb);
                                loop(i + 1)
                        }
                    } else {
                        StringBuilder.append(c, sb);
                        loop(i + 1)
                    }
                };
            loop(0);
            StringBuilder.toString(sb)
        }

    ///
    /// Extracts a non-empty CSRF token from an HTML response body, checking
    /// `<meta name="csrf-token" content="...">` first and falling back to
    /// `<input ... name="_csrf" ... value="...">` if absent or empty.
    ///
    pub def extractCsrfToken(res: Response): Option[String] = {
        let html = Response.body(res);
        match findTagAttr(Some("meta"), Some(("name", "csrf-token")), "content", None, true, html) {
            case Some(tok) => Some(tok)
            case None      => findTagAttr(Some("input"), Some(("name", "_csrf")), "value", None, true, html)
        }
    }

    ///
    /// Extracts the `value` attribute from an `<input ... name="<fieldName>" ...>` tag
    /// in an HTML response body, properly respecting tag boundaries, exact attribute names,
    /// single/double quotes, whitespace, case-insensitivity, and HTML entity decoding.
    ///
    pub def extractInputValue(fieldName: String, res: Response): Option[String] =
        findTagAttr(Some("input"), Some(("name", fieldName)), "value", None, false, Response.body(res))

    ///
    /// Extracts the first exact attribute `attrName` whose HTML-decoded value starts with `prefix`,
    /// optionally restricted to elements with tag name `tagNameOpt` (lowercase).
    ///
    pub def extractAttrWithPrefix(
        tagNameOpt: Option[String],
        attrName: String,
        prefix: String,
        html: String
    ): Option[String] =
        findTagAttr(tagNameOpt, None, String.toLowerCase(attrName), Some(prefix), false, html)

    def isHtmlWs(c: Char): Bool =
        c == ' ' or c == '\t' or c == '\n' or c == '\r' or c == '\u000c'

    def isTagNameChar(c: Char): Bool =
        (c >= 'a' and c <= 'z') or
        (c >= 'A' and c <= 'Z') or
        (c >= '0' and c <= '9') or
        c == '-' or c == '_' or c == ':'

    def isAttrNameChar(c: Char): Bool =
        not isHtmlWs(c) and c != '=' and c != '>' and c != '/' and c != '"' and c != '\'' and c != '<'

    def skipWs(i: Int32, len: Int32, s: String): Int32 =
        if (i < len and isHtmlWs(String.charAt(i, s))) skipWs(i + 1, len, s) else i

    def findCloseTagEnd(closeMarker: String, startIdx: Int32, lowerHtml: String, len: Int32): Int32 = {
        let tail = String.sliceRight({start = startIdx}, lowerHtml);
        match String.indexOfLeft({substr = closeMarker}, tail) {
            case None => len
            case Some(rel) =>
                let afterOpen = startIdx + rel + String.length(closeMarker);
                let tail2 = String.sliceRight({start = afterOpen}, lowerHtml);
                match String.indexOfLeft({substr = ">"}, tail2) {
                    case None    => len
                    case Some(g) => afterOpen + g + 1
                }
        }
    }

    def parseTagAttributes(startIdx: Int32, len: Int32, html: String): (List[(String, String)], Int32) = {
        def loop(i: Int32, acc: List[(String, String)]): (List[(String, String)], Int32) = {
            let j = skipWs(i, len, html);
            if (j >= len) (List.reverse(acc), len)
            else {
                let c = String.charAt(j, html);
                if (c == '>') (List.reverse(acc), j + 1)
                else if (c == '/') {
                    if (j + 1 < len and String.charAt(j + 1, html) == '>')
                        (List.reverse(acc), j + 2)
                    else
                        loop(j + 1, acc)
                } else {
                    def readName(k: Int32): Int32 =
                        if (k < len and isAttrNameChar(String.charAt(k, html))) readName(k + 1) else k;
                    let nameEnd = readName(j);
                    if (nameEnd == j) {
                        loop(j + 1, acc)
                    } else {
                        let attrName = String.toLowerCase(String.slice({start = j}, {end = nameEnd}, html));
                        let afterName = skipWs(nameEnd, len, html);
                        if (afterName < len and String.charAt(afterName, html) == '=') {
                            let valStart = skipWs(afterName + 1, len, html);
                            if (valStart >= len) (List.reverse(acc), len)
                            else {
                                let q = String.charAt(valStart, html);
                                if (q == '"' or q == '\'') {
                                    def findQuote(k: Int32): Int32 =
                                        if (k >= len or String.charAt(k, html) == q) k else findQuote(k + 1);
                                    let valEnd = findQuote(valStart + 1);
                                    let rawVal = String.slice({start = valStart + 1}, {end = valEnd}, html);
                                    let nextIdx = if (valEnd < len) valEnd + 1 else len;
                                    loop(nextIdx, (attrName, decodeHtmlEntities(rawVal)) :: acc)
                                } else {
                                    def readUnquoted(k: Int32): Int32 =
                                        if (k >= len) k
                                        else {
                                            let ch = String.charAt(k, html);
                                            if (isHtmlWs(ch) or ch == '>') k else readUnquoted(k + 1)
                                        };
                                    let valEnd = readUnquoted(valStart);
                                    let rawVal = String.slice({start = valStart}, {end = valEnd}, html);
                                    loop(valEnd, (attrName, decodeHtmlEntities(rawVal)) :: acc)
                                }
                            }
                        } else {
                            // Boolean attribute without `=value`
                            loop(afterName, (attrName, "") :: acc)
                        }
                    }
                }
            }
        };
        loop(startIdx, Nil)
    }

    def lookupAttr(attrName: String, attrs: List[(String, String)]): Option[String] =
        List.findMap(match (k, v) -> if (k == attrName) Some(v) else None, attrs)

    def findTagAttr(
        targetTagOpt: Option[String],
        matchAttrOpt: Option[(String, String)],
        valueAttr: String,
        valuePrefixOpt: Option[String],
        requireNonEmpty: Bool,
        html: String
    ): Option[String] = {
        let len = String.length(html);
        let lowerHtml = String.toLowerCase(html);
        def scan(pos: Int32): Option[String] =
            if (pos >= len) None
            else {
                let tail = String.sliceRight({start = pos}, html);
                match String.indexOfLeft({substr = "<"}, tail) {
                    case None => None
                    case Some(relLt) =>
                        let lt = pos + relLt;
                        if (lt + 1 >= len) None
                        else {
                            let nextC = String.charAt(lt + 1, html);
                            // Skip HTML comments <!-- ... -->
                            if (lt + 3 < len and String.slice({start = lt}, {end = lt + 4}, html) == "<!--") {
                                let afterCommentStart = lt + 4;
                                let cTail = String.sliceRight({start = afterCommentStart}, html);
                                match String.indexOfLeft({substr = "-->"}, cTail) {
                                    case None    => None
                                    case Some(e) => scan(afterCommentStart + e + 3)
                                }
                            } else if (nextC == '/' or nextC == '!' or nextC == '?') {
                                let dTail = String.sliceRight({start = lt + 1}, html);
                                match String.indexOfLeft({substr = ">"}, dTail) {
                                    case None    => None
                                    case Some(g) => scan(lt + 1 + g + 1)
                                }
                            } else if (isTagNameChar(nextC)) {
                                def readTagName(k: Int32): Int32 =
                                    if (k < len and isTagNameChar(String.charAt(k, html))) readTagName(k + 1) else k;
                                let nameEnd = readTagName(lt + 1);
                                let tagName = String.toLowerCase(String.slice({start = lt + 1}, {end = nameEnd}, html));
                                let (attrs, afterTag) = parseTagAttributes(nameEnd, len, html);
                                let tagOk = match targetTagOpt {
                                    case None    => true
                                    case Some(t) => tagName == t
                                };
                                let condOk = match matchAttrOpt {
                                    case None => true
                                    case Some((mk, mv)) =>
                                        match lookupAttr(mk, attrs) {
                                            case Some(actual) => actual == mv
                                            case None         => false
                                        }
                                };
                                let matchedVal = if (tagOk and condOk) {
                                    match lookupAttr(valueAttr, attrs) {
                                        case Some(v) =>
                                            let nonEmptyOk = not requireNonEmpty or not String.isEmpty(v);
                                            let prefixOk = match valuePrefixOpt {
                                                case None      => true
                                                case Some(pfx) => String.startsWith({prefix = pfx}, v)
                                            };
                                            if (nonEmptyOk and prefixOk) Some(v) else None
                                        case None => None
                                    }
                                } else None;
                                match matchedVal {
                                    case Some(v) => Some(v)
                                    case None =>
                                        let nextScanPos =
                                            if (tagName == "script") findCloseTagEnd("</script", afterTag, lowerHtml, len)
                                            else if (tagName == "style") findCloseTagEnd("</style", afterTag, lowerHtml, len)
                                            else if (tagName == "textarea") findCloseTagEnd("</textarea", afterTag, lowerHtml, len)
                                            else afterTag;
                                        scan(nextScanPos)
                                }
                            } else {
                                scan(lt + 1)
                            }
                        }
                }
            };
        scan(0)
    }

}
