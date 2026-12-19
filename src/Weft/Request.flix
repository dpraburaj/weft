pub mod Weft.Request {
    use Weft.Body
    use Weft.Cookie
    use Weft.Headers
    use Weft.Method
    use Weft.Request
    use Weft.Url

    ///
    /// Represents an immutable incoming HTTP request.
    ///
    pub enum Request {
        case Request({
            method     = Method,
            path       = String,
            rawQuery   = String,
            queryMap   = Map[String, String],
            queryAll   = Map[String, List[String]],
            params     = Map[String, String],
            headers    = Headers,
            cookies    = Map[String, String],
            body       = Body,
            remoteAddr = Option[String]
        })
    }

    instance Eq[Request] {
        pub def eq(a: Request, b: Request): Bool =
            let Request.Request(x) = a;
            let Request.Request(y) = b;
            x#method == y#method and
            x#path == y#path and
            x#rawQuery == y#rawQuery and
            x#queryMap == y#queryMap and
            x#queryAll == y#queryAll and
            x#params == y#params and
            x#headers == y#headers and
            x#cookies == y#cookies and
            x#body == y#body and
            x#remoteAddr == y#remoteAddr
    }

    ///
    /// Creates a new `Request` for `method` and `rawPath` (which may include a `?query` string).
    ///
    pub def make(m: Method, rawPath: String): Request =
        let (pathPart, rawQ) = match String.indexOfLeft({substr = "?"}, rawPath) {
            case Some(idx) =>
                (String.sliceLeft({end = idx}, rawPath), String.sliceRight({start = idx + 1}, rawPath))
            case None =>
                (rawPath, "")
        };
        let parsedAll = Url.parseQueryAll(rawQ);
        let parsedSingle = Map.map(vs -> Option.getWithDefault("", List.last(vs)), parsedAll);
        Request.Request({
            method     = m,
            path       = if (String.isEmpty(pathPart)) "/" else pathPart,
            rawQuery   = rawQ,
            queryMap   = parsedSingle,
            queryAll   = parsedAll,
            params     = Map.empty(),
            headers    = Headers.empty(),
            cookies    = Map.empty(),
            body       = Body.empty(),
            remoteAddr = None
        })

    pub def get(p: String): Request    = make(Method.Get, p)
    pub def post(p: String): Request   = make(Method.Post, p)
    pub def put(p: String): Request    = make(Method.Put, p)
    pub def patch(p: String): Request  = make(Method.Patch, p)
    pub def delete(p: String): Request = make(Method.Delete, p)
    pub def head(p: String): Request   = make(Method.Head, p)
    pub def options(p: String): Request = make(Method.Options, p)

    pub def method(req: Request): Method                          = let Request.Request(r) = req; r#method
    pub def path(req: Request): String                            = let Request.Request(r) = req; r#path
    pub def rawQuery(req: Request): String                        = let Request.Request(r) = req; r#rawQuery
    pub def queryParams(req: Request): Map[String, String]        = let Request.Request(r) = req; r#queryMap
    pub def queryParamsAll(req: Request): Map[String, List[String]] = let Request.Request(r) = req; r#queryAll
    pub def params(req: Request): Map[String, String]             = let Request.Request(r) = req; r#params
    pub def headers(req: Request): Headers                        = let Request.Request(r) = req; r#headers
    pub def cookies(req: Request): Map[String, String]            = let Request.Request(r) = req; r#cookies
    pub def bodyValue(req: Request): Body                         = let Request.Request(r) = req; r#body
    pub def body(req: Request): String                            = Body.asText(bodyValue(req))
    pub def bodyBytes(req: Request): Vector[Int8]                 = Body.asBytes(bodyValue(req))
    pub def bodyLength(req: Request): Int32                       = Body.byteLength(bodyValue(req))
    pub def remoteAddr(req: Request): Option[String]              = let Request.Request(r) = req; r#remoteAddr

    ///
    /// Resolves the client IP address safely using right-to-left proxy traversal and CIDR matching:
    /// - Returns `remoteAddr` directly unless `remoteAddr` matches an entry in `trustedProxies`
    ///   (exact IPv4/IPv6 address, CIDR range such as `"10.0.0.0/8"` or `"fc00::/7"`, or `"*"`).
    /// - When the direct peer is a trusted proxy, inspects all `X-Forwarded-For` headers from
    ///   **right to left**, skipping any intermediate hops that also match `trustedProxies`,
    ///   and returns the first untrusted client IP. This prevents clients from spoofing the
    ///   leftmost `X-Forwarded-For` entry.
    /// - If every hop in `X-Forwarded-For` is itself a trusted proxy, falls back to the leftmost
    ///   hop. If no `X-Forwarded-For` header is present, falls back to `X-Real-IP`, then `remoteAddr`.
    ///
    pub def clientIp(trustedProxies: List[String], req: Request): Option[String] = {
        let peerOpt = remoteAddr(req);
        let hasWildcard = List.exists(p -> String.trim(p) == "*", trustedProxies);
        let explicitRules = List.filter(p -> {
            let t = String.trim(p);
            not String.isEmpty(t) and t != "*"
        }, trustedProxies);
        let isPeerTrusted = match peerOpt {
            case Some(peer) => hasWildcard or ipMatchesAnyRule(explicitRules, peer)
            case None       => hasWildcard
        };
        if (isPeerTrusted) {
            match resolveForwardedIp(explicitRules, req) {
                case Some(ip) => Some(ip)
                case None     => peerOpt
            }
        } else {
            peerOpt
        }
    }

    ///
    /// Returns `true` if `ip` (IPv4 or IPv6, including IPv4-mapped IPv6 `::ffff:a.b.c.d`)
    /// matches `rule`, where `rule` is `"*"`, an exact IP address, or a CIDR prefix
    /// (e.g. `"10.0.0.0/8"`, `"172.16.0.0/12"`, `"192.168.1.0/24"`, `"::1/128"`, `"fc00::/7"`).
    /// Performs pure syntactic parsing without DNS lookups.
    ///
    pub def ipMatchesRule(rule: String, ip: String): Bool = {
        let cleanRule = String.trim(rule);
        let cleanIp = stripZoneId(String.trim(ip));
        if (cleanRule == "*")
            true
        else if (String.isEmpty(cleanRule) or String.isEmpty(cleanIp))
            false
        else
            match String.indexOfLeft({substr = "/"}, cleanRule) {
                case Some(slashIdx) =>
                    let netStr = stripZoneId(String.trim(String.sliceLeft({end = slashIdx}, cleanRule)));
                    let prefixStr = String.trim(String.sliceRight({start = slashIdx + 1}, cleanRule));
                    match (parseIpBytes(netStr), parseIpBytes(cleanIp), Int32.fromString(prefixStr)) {
                        case (Some(netBytes), Some(ipBytes), Some(prefixLen)) =>
                            matchAlignedCidr(netBytes, ipBytes, prefixLen)
                        case _ => false
                    }
                case None =>
                    let netStr = stripZoneId(cleanRule);
                    match (parseIpBytes(netStr), parseIpBytes(cleanIp)) {
                        case (Some(a), Some(b)) => ipBytesEqual(a, b)
                        case _                  => netStr == cleanIp
                    }
            }
    }

    def ipMatchesAnyRule(rules: List[String], ip: String): Bool =
        List.exists(r -> ipMatchesRule(r, ip), rules)

    def resolveForwardedIp(explicitRules: List[String], req: Request): Option[String] = {
        let xffHeaders = Headers.getAll("X-Forwarded-For", headers(req));
        let hops = xffHeaders
            |> List.flatMap(raw -> String.splitOn({substr = ","}, raw))
            |> List.map(String.trim)
            |> List.filter(s -> not String.isEmpty(s));
        match hops {
            case Nil =>
                match header("X-Real-IP", req) {
                    case Some(ip) =>
                        let trimmed = String.trim(ip);
                        if (String.isEmpty(trimmed)) None else Some(trimmed)
                    case None => None
                }
            case firstHop :: _ =>
                // Walk from right to left, skipping known trusted proxies so a client cannot
                // spoof the leftmost entry in X-Forwarded-For.
                let rightmostUntrusted = List.reverse(hops)
                    |> List.find(hop -> not ipMatchesAnyRule(explicitRules, hop));
                match rightmostUntrusted {
                    case Some(client) => Some(client)
                    case None         => Some(firstHop)
                }
        }
    }

    def stripZoneId(s: String): String =
        match String.indexOfLeft({substr = "%"}, s) {
            case Some(idx) => String.sliceLeft({end = idx}, s)
            case None      => s
        }

    def normalizeIpBytes(bs: Vector[Int8]): Vector[Int8] =
        // Unwrap IPv4-mapped IPv6 (::ffff:a.b.c.d) to 4-byte IPv4 so IPv4 rules match consistently
        if (Vector.length(bs) == 16 and
            Vector.get(0, bs) == 0i8 and Vector.get(1, bs) == 0i8 and
            Vector.get(2, bs) == 0i8 and Vector.get(3, bs) == 0i8 and
            Vector.get(4, bs) == 0i8 and Vector.get(5, bs) == 0i8 and
            Vector.get(6, bs) == 0i8 and Vector.get(7, bs) == 0i8 and
            Vector.get(8, bs) == 0i8 and Vector.get(9, bs) == 0i8 and
            Vector.get(10, bs) == -1i8 and Vector.get(11, bs) == -1i8)
            Vector#{Vector.get(12, bs), Vector.get(13, bs), Vector.get(14, bs), Vector.get(15, bs)}
        else
            bs

    def ipBytesEqual(a: Vector[Int8], b: Vector[Int8]): Bool =
        normalizeIpBytes(a) == normalizeIpBytes(b)

    def matchAlignedCidr(netRaw: Vector[Int8], ipRaw: Vector[Int8], prefixLen: Int32): Bool = {
        let net = normalizeIpBytes(netRaw);
        let ip = normalizeIpBytes(ipRaw);
        let len = Vector.length(net);
        let adjustedPrefix =
            if (Vector.length(netRaw) == 16 and len == 4 and prefixLen >= 96) prefixLen - 96
            else prefixLen;
        let maxBits = len * 8;
        if (Vector.length(ip) != len or adjustedPrefix < 0 or adjustedPrefix > maxBits)
            false
        else {
            let fullBytes = adjustedPrefix / 8;
            let remBits = Int32.modulo(adjustedPrefix, 8);
            def checkBytes(i: Int32): Bool =
                if (i >= fullBytes)
                    true
                else if (Vector.get(i, net) != Vector.get(i, ip))
                    false
                else
                    checkBytes(i + 1);
            if (not checkBytes(0))
                false
            else if (remBits == 0)
                true
            else {
                let mask = Int32.bitwiseAnd(Int32.leftShift(255, 8 - remBits), 255);
                let nb = Int32.bitwiseAnd(Int8.toInt32(Vector.get(fullBytes, net)), mask);
                let ib = Int32.bitwiseAnd(Int8.toInt32(Vector.get(fullBytes, ip)), mask);
                nb == ib
            }
        }
    }

    def parseIpBytes(s: String): Option[Vector[Int8]] =
        if (String.contains({substr = ":"}, s))
            parseIpv6Bytes(s)
        else
            parseIpv4Bytes(s)

    def parseIpv4Bytes(s: String): Option[Vector[Int8]] = {
        let parts = String.splitOn({substr = "."}, s);
        if (List.length(parts) != 4)
            None
        else {
            let parsed = List.map(parseOctet, parts);
            match parsed {
                case Some(a) :: Some(b) :: Some(c) :: Some(d) :: Nil =>
                    Some(Vector#{toSignedByte(a), toSignedByte(b), toSignedByte(c), toSignedByte(d)})
                case _ => None
            }
        }
    }

    def parseOctet(seg: String): Option[Int32] =
        if (String.isEmpty(seg) or String.length(seg) > 3)
            None
        else if (not isAllDigits(seg))
            None
        else
            match Int32.fromString(seg) {
                case Some(n) if n >= 0 and n <= 255 => Some(n)
                case _                              => None
            }

    def isAllDigits(s: String): Bool = {
        let len = String.length(s);
        def loop(i: Int32): Bool =
            if (i >= len) true
            else if (Char.isAsciiDigit(String.charAt(i, s))) loop(i + 1)
            else false;
        len > 0 and loop(0)
    }

    def parseIpv6Bytes(raw: String): Option[Vector[Int8]] = {
        // Strip optional surrounding brackets "[::1]"
        let s = if (String.startsWith({prefix = "["}, raw) and String.endsWith({suffix = "]"}, raw))
            String.slice({start = 1}, {end = String.length(raw) - 1}, raw)
        else
            raw;
        // Split on "::" — at most one zero-compression marker is valid in IPv6
        let halves = String.splitOn({substr = "::"}, s);
        match halves {
            case single :: Nil =>
                parseIpv6Groups(single) |> Option.flatMap(gs ->
                    if (List.length(gs) == 8) Some(groupsToBytes(gs)) else None
                )
            case leftStr :: rightStr :: Nil =>
                let leftOpt = if (String.isEmpty(leftStr)) Some(Nil) else parseIpv6Groups(leftStr);
                let rightOpt = if (String.isEmpty(rightStr)) Some(Nil) else parseIpv6Groups(rightStr);
                match (leftOpt, rightOpt) {
                    case (Some(ls), Some(rs)) =>
                        let missing = 8 - (List.length(ls) + List.length(rs));
                        if (missing < 1)
                            None
                        else {
                            let zeros = List.repeat(missing, 0);
                            Some(groupsToBytes(List.append(ls, List.append(zeros, rs))))
                        }
                    case _ => None
                }
            case _ => None
        }
    }

    def parseIpv6Groups(part: String): Option[List[Int32]] = {
        let segs = String.splitOn({substr = ":"}, part);
        def loop(xs: List[String], acc: List[Int32]): Option[List[Int32]] = match xs {
            case Nil => Some(List.reverse(acc))
            case seg :: Nil if String.contains({substr = "."}, seg) =>
                // Embedded IPv4 suffix (e.g. ::ffff:192.0.2.128) counts as 2 16-bit groups
                match parseIpv4Bytes(seg) {
                    case None => None
                    case Some(v4) =>
                        let hi = Int32.bitwiseOr(
                            Int32.leftShift(unsignedByte(Vector.get(0, v4)), 8),
                            unsignedByte(Vector.get(1, v4))
                        );
                        let lo = Int32.bitwiseOr(
                            Int32.leftShift(unsignedByte(Vector.get(2, v4)), 8),
                            unsignedByte(Vector.get(3, v4))
                        );
                        Some(List.reverse(lo :: hi :: acc))
                }
            case seg :: rest =>
                match parseHexGroup(seg) {
                    case Some(g) => loop(rest, g :: acc)
                    case None    => None
                }
        };
        loop(segs, Nil)
    }

    def parseHexGroup(seg: String): Option[Int32] = {
        let len = String.length(seg);
        if (len < 1 or len > 4)
            None
        else {
            def loop(i: Int32, acc: Int32): Option[Int32] =
                if (i >= len) Some(acc)
                else match hexVal(String.charAt(i, seg)) {
                    case Some(v) => loop(i + 1, acc * 16 + v)
                    case None    => None
                };
            loop(0, 0)
        }
    }

    def hexVal(c: Char): Option[Int32] = {
        let cp = Char.toBmpCodePoint(c);
        if (cp >= 48 and cp <= 57) Some(cp - 48)
        else if (cp >= 97 and cp <= 102) Some(10 + cp - 97)
        else if (cp >= 65 and cp <= 70) Some(10 + cp - 65)
        else None
    }

    def groupsToBytes(gs: List[Int32]): Vector[Int8] = region rc {
        let arr = Array.repeat(rc, 16, 0i8);
        def loop(i: Int32, xs: List[Int32]): Unit \ Write[rc] = match xs {
            case Nil => ()
            case g :: rest =>
                Array.put(toSignedByte(Int32.logicalRightShift({ dist = 8 }, g)), i * 2, arr);
                Array.put(toSignedByte(Int32.bitwiseAnd(g, 255)), i * 2 + 1, arr);
                loop(i + 1, rest)
        };
        loop(0, gs);
        Array.toVector(arr)
    }

    def unsignedByte(b: Int8): Int32 =
        Int32.bitwiseAnd(Int8.toInt32(b), 255)

    def toSignedByte(n: Int32): Int8 =
        if (n >= 128)
            Int32.clampToInt8(min = -128i8, max = 127i8, n - 256)
        else
            Int32.clampToInt8(min = -128i8, max = 127i8, n)

    pub def header(name: String, req: Request): Option[String] =
        Headers.get(name, headers(req))

    ///
    /// Returns the lowercased media type from the `Content-Type` header (without parameters
    /// such as `; charset=utf-8` or `; boundary=...`), if present.
    ///
    pub def contentType(req: Request): Option[String] =
        header("Content-Type", req) |> Option.map(ct -> {
            let media = match String.indexOfLeft({substr = ";"}, ct) {
                case Some(idx) => String.sliceLeft({end = idx}, ct)
                case None      => ct
            };
            String.toLowerCase(String.trim(media))
        })

    pub def queryParam(name: String, req: Request): Option[String] =
        Map.get(name, queryParams(req))

    ///
    /// Returns all values for query parameter `name` in order (empty list if absent).
    ///
    pub def queryParamAll(name: String, req: Request): List[String] =
        Map.getWithDefault(name, Nil, queryParamsAll(req))

    pub def param(name: String, req: Request): Option[String] =
        Map.get(name, params(req))

    pub def cookie(name: String, req: Request): Option[String] =
        Map.get(name, cookies(req))

    ///
    /// Parses the request body as `application/x-www-form-urlencoded` (last value wins).
    ///
    pub def formParams(req: Request): Map[String, String] =
        Url.parseQuery(body(req))

    ///
    /// Parses the request body as `application/x-www-form-urlencoded`, preserving all values per key.
    ///
    pub def formParamsAll(req: Request): Map[String, List[String]] =
        Url.parseQueryAll(body(req))

    ///
    /// Extracts a `Bearer <token>` credential from the `Authorization` header.
    ///
    pub def bearerToken(req: Request): Option[String] =
        match header("Authorization", req) {
            case Some(v) =>
                let trimmed = String.trim(v);
                if (String.startsWith({prefix = "Bearer "}, trimmed))
                    let tok = String.trim(String.sliceRight({start = 7}, trimmed));
                    if (String.isEmpty(tok)) None else Some(tok)
                else if (String.startsWith({prefix = "bearer "}, trimmed))
                    let tok = String.trim(String.sliceRight({start = 7}, trimmed));
                    if (String.isEmpty(tok)) None else Some(tok)
                else
                    None
            case None => None
        }

    pub def withHeader(name: String, value: String, req: Request): Request =
        let Request.Request(r) = req;
        let nextHeaders = Headers.set(name, value, r#headers);
        let nextCookies = if (String.toLowerCase(name) == "cookie")
            Map.unionWith((_, v2) -> v2, r#cookies, Cookie.parseHeader(value))
        else
            r#cookies;
        Request.Request({ headers = nextHeaders, cookies = nextCookies | r })

    pub def withHeaders(h: Headers, req: Request): Request =
        let Request.Request(r) = req;
        let cookieHeaders = Headers.getAll("Cookie", h);
        let parsedCookies = if (List.isEmpty(cookieHeaders))
            r#cookies
        else
            Map.unionWith((_, v2) -> v2, r#cookies, Cookie.parseHeaders(cookieHeaders));
        Request.Request({ headers = h, cookies = parsedCookies | r })

    pub def withRemoteAddr(addr: String, req: Request): Request =
        let Request.Request(r) = req;
        let trimmed = String.trim(addr);
        Request.Request({ remoteAddr = if (String.isEmpty(trimmed)) None else Some(trimmed) | r })

    pub def withBody(b: String, req: Request): Request =
        let Request.Request(r) = req;
        Request.Request({ body = Body.text(b) | r })

    pub def withBytes(bs: Vector[Int8], req: Request): Request =
        let Request.Request(r) = req;
        Request.Request({ body = Body.bytes(bs) | r })

    pub def withBodyValue(b: Body, req: Request): Request =
        let Request.Request(r) = req;
        Request.Request({ body = b | r })

    pub def withParams(ps: Map[String, String], req: Request): Request =
        let Request.Request(r) = req;
        Request.Request({ params = ps | r })

    pub def withQuery(k: String, v: String, req: Request): Request =
        let Request.Request(r) = req;
        Request.Request({
            queryMap = Map.insert(k, v, r#queryMap),
            queryAll = Map.insert(k, v :: Nil, r#queryAll)
            | r
        })

    pub def withQueryAll(k: String, vs: List[String], req: Request): Request =
        let Request.Request(r) = req;
        let nextSingle = match List.last(vs) {
            case Some(lastV) => Map.insert(k, lastV, r#queryMap)
            case None        => Map.remove(k, r#queryMap)
        };
        let nextAll = if (List.isEmpty(vs)) Map.remove(k, r#queryAll) else Map.insert(k, vs, r#queryAll);
        Request.Request({ queryMap = nextSingle, queryAll = nextAll | r })

    pub def addQuery(k: String, v: String, req: Request): Request =
        let existing = queryParamAll(k, req);
        withQueryAll(k, List.append(existing, v :: Nil), req)

    pub def withCookie(name: String, value: String, req: Request): Request =
        let Request.Request(r) = req;
        Request.Request({ cookies = Map.insert(name, value, r#cookies) | r })

    pub def withBearer(token: String, req: Request): Request =
        withHeader("Authorization", "Bearer ${token}", req)

}
