pub mod Shared.GraphQl {
    use Util.Json
    use Util.Json.FromJson
    use Util.Json.Json.{JObject, JString}

    ///
    /// Pure, zero-dependency Storefront GraphQL parser & field projector for Enterprise
    /// headless queries (`POST /graphql`).
    ///
    /// Supports root fields with string/int arguments and nested selection sets:
    /// - `products(search: "...", category: "...", pageSize: 10) { items { ... } total_count }`
    /// - `product(slug: "...") { ... }`
    /// - `categories { ... }`
    /// - `collections { ... }`
    /// - `storeConfig { ... }`
    /// - `storeViews { ... }`
    /// - `cmsBlocks(identifiers: "...") { ... }`
    /// - `cmsPage(handle: "...") { ... }`
    /// - `searchTerms { ... }`
    ///

    pub type alias GqlField = {
        name       = String,
        args       = Map[String, String],
        selections = List[String]
    }

    pub type alias GqlDocument = {
        operation = String, // "query" | "mutation"
        fields    = List[GqlField]
    }

    pub def parseRequest(bodyStr: String): Result[String, GqlDocument] =
        match Json.parse(bodyStr) {
            case Err(e) => Err("Invalid GraphQL JSON request: ${e}")
            case Ok(j) =>
                match FromJson.getAtKey("query", j) {
                    case Ok(JString(q)) => parseQuery(q)
                    case _              => Err("Missing 'query' string in GraphQL payload")
                }
        }

    ///
    /// Parses a GraphQL query/mutation string into top-level `GqlField` requests with arguments & sub-selections.
    ///
    pub def parseQuery(raw: String): Result[String, GqlDocument] = {
        let trimmed = String.trim(raw);
        if (String.isEmpty(trimmed)) Err("Empty GraphQL query")
        else {
            let op = if (String.startsWith({prefix = "mutation"}, trimmed)) "mutation" else "query";
            match String.indexOf({substr = "{"}, trimmed) {
                case None => Err("Expected '{' in GraphQL query")
                case Some(startIdx) =>
                    match String.indexOfRight({substr = "}"}, trimmed) {
                        case None => Err("Expected closing '}' in GraphQL query")
                        case Some(endIdx) if endIdx <= startIdx => Err("Malformed GraphQL braces")
                        case Some(endIdx) =>
                            let inner = String.slice({start = startIdx + 1}, {end = endIdx}, trimmed);
                            let fields = parseTopFields(inner);
                            if (List.isEmpty(fields)) Err("No fields requested in GraphQL selection set")
                            else Ok({ operation = op, fields = fields })
                    }
            }
        }
    }

    ///
    /// Projects a `Json.JObject` to keep only the requested field names (if `selections` is non-empty).
    ///
    pub def projectObject(selections: List[String], obj: Json): Json =
        if (List.isEmpty(selections)) obj
        else match obj {
            case JObject(m) =>
                let kept = List.filterMap(k ->
                    Map.get(k, m) |> Option.map(v -> (k, v))
                , selections);
                JObject(List.toMap(kept))
            case other => other
        }

    def parseTopFields(src: String): List[GqlField] = region rc {
        let len = String.length(src);
        let out = MutList.empty(rc);

        def skipWs(i: Int32): Int32 =
            if (i >= len) i
            else {
                let c = String.charAt(i, src);
                if (c == ' ' or c == '\n' or c == '\r' or c == '\t' or c == ',') skipWs(i + 1)
                else i
            };

        def readIdent(i: Int32): (String, Int32) = {
            def go(j: Int32): Int32 =
                if (j >= len) j
                else {
                    let c = String.charAt(j, src);
                    if ((c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z') or (c >= '0' and c <= '9') or c == '_')
                        go(j + 1)
                    else j
                };
            let endI = go(i);
            (String.slice({start = i}, {end = endI}, src), endI)
        };

        def findMatching(i: Int32, openCh: Char, closeCh: Char): Int32 = {
            def go(j: Int32, depth: Int32, inStr: Bool): Int32 =
                if (j >= len) len
                else {
                    let c = String.charAt(j, src);
                    if (inStr) {
                        if (c == '"' and (j == 0 or String.charAt(j - 1, src) != '\\')) go(j + 1, depth, false)
                        else go(j + 1, depth, true)
                    } else if (c == '"') {
                        go(j + 1, depth, true)
                    } else if (c == openCh) {
                        go(j + 1, depth + 1, false)
                    } else if (c == closeCh) {
                        if (depth <= 1) j else go(j + 1, depth - 1, false)
                    } else go(j + 1, depth, false)
                };
            go(i, 0, false)
        };

        def loop(pos: Int32): Unit \ {Read[rc], Write[rc]} = {
            let p0 = skipWs(pos);
            if (p0 >= len) ()
            else {
                let (name, p1) = readIdent(p0);
                if (String.isEmpty(name)) ()
                else {
                    let p2 = skipWs(p1);
                    let (args, p3) =
                        if (p2 < len and String.charAt(p2, src) == '(') {
                            let closeP = findMatching(p2, '(', ')');
                            let argSlice = if (closeP > p2) String.slice({start = p2 + 1}, {end = closeP}, src) else "";
                            (parseArgs(argSlice), if (closeP < len) closeP + 1 else len)
                        } else (Map.empty(), p2);
                    let p4 = skipWs(p3);
                    let (sels, p5) =
                        if (p4 < len and String.charAt(p4, src) == '{') {
                            let closeB = findMatching(p4, '{', '}');
                            let selSlice = if (closeB > p4) String.slice({start = p4 + 1}, {end = closeB}, src) else "";
                            (extractSelectionNames(selSlice), if (closeB < len) closeB + 1 else len)
                        } else (Nil, p4);
                    MutList.push({ name = name, args = args, selections = sels }, out);
                    loop(p5)
                }
            }
        };
        loop(0);
        MutList.toList(out)
    }

    def splitArgsRespectingQuotes(src: String): List[String] = region rc {
        let len = String.length(src);
        let out = MutList.empty(rc);
        def loop(i: Int32, start: Int32, inStr: Bool): Unit \ {Read[rc], Write[rc]} =
            if (i >= len) {
                if (start < len) MutList.push(String.slice({start = start}, {end = len}, src), out) else ()
            } else {
                let c = String.charAt(i, src);
                if (c == '"' and (i == 0 or String.charAt(i - 1, src) != '\\'))
                    loop(i + 1, start, not inStr)
                else if (c == ',' and not inStr) {
                    MutList.push(String.slice({start = start}, {end = i}, src), out);
                    loop(i + 1, i + 1, false)
                } else
                    loop(i + 1, start, inStr)
            };
        loop(0, 0, false);
        MutList.toList(out)
    }

    def parseArgs(src: String): Map[String, String] = {
        let parts = splitArgsRespectingQuotes(src);
        List.foldLeft((acc, part) -> {
            match String.indexOf({substr = ":"}, part) {
                case None => acc
                case Some(ci) =>
                    let k = String.trim(String.slice({start = 0}, {end = ci}, part));
                    let rawV = String.trim(String.slice({start = ci + 1}, {end = String.length(part)}, part));
                    let v = rawV
                        |> (s -> match String.stripPrefix({substr = "\""}, s) { case Some(x) => x case None => s })
                        |> (s -> match String.stripSuffix({substr = "\""}, s) { case Some(x) => x case None => s });
                    if (String.isEmpty(k)) acc else Map.insert(k, v, acc)
            }
        }, Map.empty(), parts)
    }

    def extractSelectionNames(src: String): List[String] = region rc {
        let len = String.length(src);
        let out = MutList.empty(rc);
        def loop(i: Int32, depth: Int32): Unit \ {Read[rc], Write[rc]} =
            if (i >= len) ()
            else {
                let c = String.charAt(i, src);
                if (c == '{') loop(i + 1, depth + 1)
                else if (c == '}') loop(i + 1, Int32.max(0, depth - 1))
                else if (depth > 0) loop(i + 1, depth)
                else if ((c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z') or c == '_') {
                    def readEnd(j: Int32): Int32 =
                        if (j >= len) j
                        else {
                            let ch = String.charAt(j, src);
                            if ((ch >= 'a' and ch <= 'z') or (ch >= 'A' and ch <= 'Z') or (ch >= '0' and ch <= '9') or ch == '_')
                                readEnd(j + 1)
                            else j
                        };
                    let e = readEnd(i);
                    MutList.push(String.slice({start = i}, {end = e}, src), out);
                    loop(e, depth)
                } else loop(i + 1, depth)
            };
        loop(0, 0);
        MutList.toList(out)
    }

}
