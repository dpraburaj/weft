pub mod Weft.S3Storage {
    use Time.Clock
    use Weft.Body
    use Weft.Crypto
    use Weft.Headers
    use Weft.HttpClient
    use Weft.HttpClient.ClientRequest
    use Weft.HttpClient.ClientResponse
    use Weft.Method
    use Weft.Mime
    use Weft.S3Storage
    use Weft.S3Storage.S3Config
    use Weft.Storage
    use Weft.Storage.StoredFile
    use Weft.StorageError.Kind
    use Weft.Url

    import java.util.Objects
    import java.net.URI
    import java.time.Instant
    import java.time.ZoneOffset
    import java.time.format.DateTimeFormatter

    ///
    /// Configuration for S3-compatible object storage (AWS S3, Cloudflare R2, MinIO, GCS S3).
    ///
    pub enum S3Config {
        case S3Config({
            endpoint        = String,
            regionName      = String,
            bucket          = String,
            accessKeyId     = String,
            secretAccessKey = String,
            sessionToken    = Option[String],
            pathStyle       = Bool
        })
    }

    // --- Config Constructors & Provider Presets ---

    pub def make(
        endpoint: String,
        regionName: String,
        bucket: String,
        accessKeyId: String,
        secretAccessKey: String
    ): S3Config =
        S3Config.S3Config({
            endpoint        = stripTrailingSlash(String.trim(endpoint)),
            regionName      = String.trim(regionName),
            bucket          = String.trim(bucket),
            accessKeyId     = accessKeyId,
            secretAccessKey = secretAccessKey,
            sessionToken    = None,
            pathStyle       = true
        })

    pub def aws(regionName: String, bucket: String, accessKeyId: String, secretAccessKey: String): S3Config = {
        let safeRegion = sanitizeHostLabel(regionName);
        make("https://s3.${safeRegion}.amazonaws.com", safeRegion, bucket, accessKeyId, secretAccessKey)
    }

    pub def r2(accountId: String, bucket: String, accessKeyId: String, secretAccessKey: String): S3Config = {
        let safeAcct = sanitizeHostLabel(accountId);
        make("https://${safeAcct}.r2.cloudflarestorage.com", "auto", bucket, accessKeyId, secretAccessKey)
    }

    pub def minio(endpoint: String, bucket: String, accessKeyId: String, secretAccessKey: String): S3Config =
        make(endpoint, "us-east-1", bucket, accessKeyId, secretAccessKey)

    pub def withSessionToken(token: String, cfg: S3Config): S3Config =
        let S3Config.S3Config(r) = cfg;
        S3Config.S3Config({ sessionToken = Some(token) | r })

    pub def withPathStyle(flag: Bool, cfg: S3Config): S3Config =
        let S3Config.S3Config(r) = cfg;
        S3Config.S3Config({ pathStyle = flag | r })

    // --- Storage Effect Handler (over `Weft.HttpClient` + `Clock`) ---

    ///
    /// Discharges `Weft.Storage` against any S3-compatible object store using AWS Signature
    /// Version 4 over `Weft.HttpClient`.
    ///
    /// 100% pure-testable with `HttpClient.runRecording` + `TestEffects.runFixedClock`, and
    /// production-ready with `HttpClient.runWithJdkClient`.
    ///
    pub def runWithS3(cfg: S3Config, f: Unit -> a \ ef): a \ (ef - Storage) + {HttpClient, Clock} =
        run {
            f()
        } with handler Storage {
            def rawPut(path, data, nowMs, k) =
                match Storage.sanitizePath(path) {
                    case Err(msg) => k(Err((Kind.InvalidPath, msg)))
                    case Ok(clean) =>
                        let ct = Mime.fromPath(clean);
                        let req = signRequest(cfg, Method.Put, Some(clean), Nil, ("Content-Type", ct) :: Nil, data, nowMs);
                        let res = match HttpClient.send(req) {
                            case Err(e) => Err((Kind.IoError, "S3 PUT failed: ${e}"))
                            case Ok(resp) =>
                                if (HttpClient.resIsSuccess(resp)) Ok(())
                                else Err(classifyS3Status("PUT", clean, resp))
                        };
                        k(res)
                }

            def rawGet(path, k) =
                match Storage.sanitizePath(path) {
                    case Err(msg) => k(Err((Kind.InvalidPath, msg)))
                    case Ok(clean) =>
                        let req = signRequest(cfg, Method.Get, Some(clean), Nil, Nil, Vector.empty(), Clock.now());
                        let res = match HttpClient.send(req) {
                            case Err(e) => Err((Kind.IoError, "S3 GET failed: ${e}"))
                            case Ok(resp) =>
                                if (HttpClient.resIsSuccess(resp)) Ok(HttpClient.resBodyBytes(resp))
                                else Err(classifyS3Status("GET", clean, resp))
                        };
                        k(res)
                }

            def rawGetInfo(path, k) =
                match Storage.sanitizePath(path) {
                    case Err(msg) => k(Err((Kind.InvalidPath, msg)))
                    case Ok(clean) =>
                        let req = signRequest(cfg, Method.Head, Some(clean), Nil, Nil, Vector.empty(), Clock.now());
                        let res = match HttpClient.send(req) {
                            case Err(e) => Err((Kind.IoError, "S3 HEAD failed: ${e}"))
                            case Ok(resp) =>
                                if (HttpClient.resIsSuccess(resp)) {
                                    let hdrs = HttpClient.resHeaders(resp);
                                    let sz = Option.flatMap(Int64.fromString, Headers.get("Content-Length", hdrs))
                                        |> Option.getWithDefault(0i64);
                                    let ct = Option.getWithDefault(Mime.fromPath(clean), Headers.get("Content-Type", hdrs));
                                    Ok(Storage.makeStoredFile(clean, sz, ct, 0i64))
                                } else {
                                    Err(classifyS3Status("HEAD", clean, resp))
                                }
                        };
                        k(res)
                }

            def rawDelete(path, k) =
                match Storage.sanitizePath(path) {
                    case Err(msg) => k(Err((Kind.InvalidPath, msg)))
                    case Ok(clean) =>
                        let req = signRequest(cfg, Method.Delete, Some(clean), Nil, Nil, Vector.empty(), Clock.now());
                        let res = match HttpClient.send(req) {
                            case Err(e) => Err((Kind.IoError, "S3 DELETE failed: ${e}"))
                            case Ok(resp) =>
                                let code = HttpClient.resStatus(resp);
                                if (HttpClient.resIsSuccess(resp)) Ok(true)
                                else if (code == 404) Ok(false)
                                else Err(classifyS3Status("DELETE", clean, resp))
                        };
                        k(res)
                }

            def rawExists(path, k) =
                match Storage.sanitizePath(path) {
                    case Err(_) => k(false)
                    case Ok(clean) =>
                        let req = signRequest(cfg, Method.Head, Some(clean), Nil, Nil, Vector.empty(), Clock.now());
                        let found = match HttpClient.send(req) {
                            case Ok(resp) => HttpClient.resIsSuccess(resp)
                            case Err(_)   => false
                        };
                        k(found)
                }

            def rawList(prefix, k) =
                match Storage.sanitizePrefix(prefix) {
                    case Err(msg) => k(Err((Kind.InvalidPath, msg)))
                    case Ok(cleanPrefix) =>
                        def fetchPages(tokenOpt: Option[String], remainingPages: Int32, acc: List[StoredFile]): Result[(Kind, String), List[StoredFile]] \ {HttpClient, Clock} =
                            if (remainingPages <= 0)
                                Ok(List.sortBy(Storage.filePath, acc))
                            else {
                                let q0 = ("list-type", "2") :: Nil;
                                let q1 = if (String.isEmpty(cleanPrefix)) q0 else ("prefix", cleanPrefix) :: q0;
                                let qParams = match tokenOpt {
                                    case Some(tok) => ("continuation-token", tok) :: q1
                                    case None      => q1
                                };
                                let req = signRequest(cfg, Method.Get, None, qParams, Nil, Vector.empty(), Clock.now());
                                match HttpClient.send(req) {
                                    case Err(e) => Err((Kind.IoError, "S3 ListObjectsV2 failed: ${e}"))
                                    case Ok(resp) =>
                                        if (HttpClient.resIsSuccess(resp)) {
                                            let body = HttpClient.resBody(resp);
                                            let (pageItems, nextTokOpt) = parseListObjectsV2PageXml(body);
                                            let nextAcc = List.append(pageItems, acc);
                                            match nextTokOpt {
                                                case Some(nextTok) if not String.isEmpty(nextTok) =>
                                                    fetchPages(Some(nextTok), remainingPages - 1, nextAcc)
                                                case _ =>
                                                    Ok(List.sortBy(Storage.filePath, nextAcc))
                                            }
                                        } else {
                                            Err(classifyS3Status("LIST", cleanPrefix, resp))
                                        }
                                }
                            };
                        k(fetchPages(None, 1000, Nil))
                }
        }

    // --- Presigned URLs (SigV4 Query String Auth) ---

    ///
    /// Generates an AWS SigV4 presigned `GET` download URL valid for `expiresInSeconds`
    /// (clamped to `[1, 604800]` per AWS S3 specification).
    ///
    pub def presignGetUrl(cfg: S3Config, objectKey: String, expiresInSeconds: Int64): String \ Clock =
        presignUrl(cfg, Method.Get, objectKey, expiresInSeconds, Clock.now())

    ///
    /// Generates an AWS SigV4 presigned `PUT` direct-upload URL valid for `expiresInSeconds`.
    ///
    pub def presignPutUrl(cfg: S3Config, objectKey: String, expiresInSeconds: Int64): String \ Clock =
        presignUrl(cfg, Method.Put, objectKey, expiresInSeconds, Clock.now())

    ///
    /// Pure deterministic SigV4 presigned URL generator taking explicit `nowMs`.
    /// Validates `objectKey` via `Storage.sanitizePath` to prevent bucket/key traversal;
    /// returns `""` on invalid keys (prefer `presignUrlResult` when explicit `Result` handling is desired).
    ///
    pub def presignUrl(
        cfg: S3Config,
        method: Method,
        objectKey: String,
        expiresInSeconds: Int64,
        nowMs: Int64
    ): String =
        match presignUrlResult(cfg, method, objectKey, expiresInSeconds, nowMs) {
            case Ok(url) => url
            case Err(_)  => ""
        }

    ///
    /// Validated SigV4 presigned URL generator that returns `Err` for invalid/traversal `objectKey`s.
    ///
    pub def presignUrlResult(
        cfg: S3Config,
        method: Method,
        objectKey: String,
        expiresInSeconds: Int64,
        nowMs: Int64
    ): Result[String, String] = {
        let S3Config.S3Config(c) = cfg;
        let safeExp = Int64.min(604800i64, Int64.max(1i64, expiresInSeconds));
        match Storage.sanitizePath(objectKey) {
            case Err(msg) => Err(msg)
            case Ok(cleanKey) =>
                let (baseOrigin, hostHeader, canonicalUri) = resolveEndpointAndPath(cfg, Some(cleanKey));
                let (amzDate, scope, signingKey) = buildSigV4Context(cfg, nowMs);
                let baseParams =
                    ("X-Amz-Algorithm",     "AWS4-HMAC-SHA256") ::
                    ("X-Amz-Credential",    "${c#accessKeyId}/${scope}") ::
                    ("X-Amz-Date",          amzDate) ::
                    ("X-Amz-Expires",       "${safeExp}") ::
                    ("X-Amz-SignedHeaders", "host") ::
                    Nil;
                let allParams = match c#sessionToken {
                    case Some(tok) => ("X-Amz-Security-Token", tok) :: baseParams
                    case None      => baseParams
                };
                let canonicalQs = buildCanonicalQuery(allParams);
                let signature = computeSigV4Signature(
                    amzDate, scope, signingKey, method, canonicalUri, canonicalQs,
                    "host:${hostHeader}\n", "host", "UNSIGNED-PAYLOAD"
                );
                Ok("${baseOrigin}${canonicalUri}?${canonicalQs}&X-Amz-Signature=${signature}")
        }
    }

    // --- AWS SigV4 Request Signer ---

    pub def signRequest(
        cfg: S3Config,
        method: Method,
        objectKeyOpt: Option[String],
        queryParams: List[(String, String)],
        extraHeaders: List[(String, String)],
        payload: Vector[Int8],
        nowMs: Int64
    ): ClientRequest = {
        let S3Config.S3Config(c) = cfg;
        let (baseOrigin, hostHeader, canonicalUri) = resolveEndpointAndPath(cfg, objectKeyOpt);
        let (amzDate, scope, signingKey) = buildSigV4Context(cfg, nowMs);
        let payloadHash = Crypto.hexEncode(Crypto.sha256(payload));

        let baseSignHeaders =
            ("host", hostHeader) ::
            ("x-amz-content-sha256", payloadHash) ::
            ("x-amz-date", amzDate) ::
            Nil;
        let withToken = match c#sessionToken {
            case Some(tok) => ("x-amz-security-token", tok) :: baseSignHeaders
            case None      => baseSignHeaders
        };
        let normalizedExtra = List.map(
            match (k, v) -> (String.toLowerCase(String.trim(k)), canonicalizeHeaderValue(v)),
            extraHeaders
        );
        let mergedHeaders = mergeSignHeaders(List.append(withToken, normalizedExtra));
        let canonicalHeaders = mergedHeaders
            |> List.map(match (k, v) -> "${k}:${v}\n")
            |> String.intercalate("");
        let signedHeaders = mergedHeaders
            |> List.map(fst)
            |> String.intercalate(";");
        let canonicalQs = buildCanonicalQuery(queryParams);
        let signature = computeSigV4Signature(
            amzDate, scope, signingKey, method, canonicalUri, canonicalQs,
            canonicalHeaders, signedHeaders, payloadHash
        );
        let authHeader =
            "AWS4-HMAC-SHA256 Credential=${c#accessKeyId}/${scope}, SignedHeaders=${signedHeaders}, Signature=${signature}";

        let fullUrl = if (String.isEmpty(canonicalQs))
            "${baseOrigin}${canonicalUri}"
        else
            "${baseOrigin}${canonicalUri}?${canonicalQs}";

        let r0 = HttpClient.makeReq(method, fullUrl)
            |> HttpClient.withHeader("x-amz-date", amzDate)
            |> HttpClient.withHeader("x-amz-content-sha256", payloadHash)
            |> HttpClient.withHeader("Authorization", authHeader);
        let r1 = match c#sessionToken {
            case Some(tok) => HttpClient.withHeader("x-amz-security-token", tok, r0)
            case None      => r0
        };
        let r2 = List.foldLeft((acc, pair) -> {
            let (k, v) = pair;
            HttpClient.withHeader(k, v, acc)
        }, r1, extraHeaders);
        if (Vector.isEmpty(payload)) r2 else HttpClient.withBytes(payload, r2)
    }

    // --- Internal SigV4 & XML Helpers ---

    def buildSigV4Context(cfg: S3Config, nowMs: Int64): (String, String, Vector[Int8]) = {
        let S3Config.S3Config(c) = cfg;
        let (amzDate, dateStamp) = formatSigV4Timestamps(nowMs);
        let scope = "${dateStamp}/${c#regionName}/s3/aws4_request";
        let signingKey = deriveSigningKey(c#secretAccessKey, dateStamp, c#regionName, "s3");
        (amzDate, scope, signingKey)
    }

    def computeSigV4Signature(
        amzDate: String,
        scope: String,
        signingKey: Vector[Int8],
        method: Method,
        canonicalUri: String,
        canonicalQs: String,
        canonicalHeaders: String,
        signedHeaders: String,
        payloadHash: String
    ): String = {
        let canonicalRequest =
            "${method}\n${canonicalUri}\n${canonicalQs}\n${canonicalHeaders}\n${signedHeaders}\n${payloadHash}";
        let stringToSign =
            "AWS4-HMAC-SHA256\n${amzDate}\n${scope}\n${Crypto.sha256Hex(canonicalRequest)}";
        Crypto.hexEncode(hmacSha256Raw(signingKey, stringToSign))
    }

    def deriveSigningKey(secretKey: String, dateStamp: String, regionName: String, service: String): Vector[Int8] = {
        let kSecret = Body.utf8Bytes("AWS4${secretKey}");
        let kDate = hmacSha256Raw(kSecret, dateStamp);
        let kRegion = hmacSha256Raw(kDate, regionName);
        let kService = hmacSha256Raw(kRegion, service);
        hmacSha256Raw(kService, "aws4_request")
    }

    def hmacSha256Raw(keyBytes: Vector[Int8], message: String): Vector[Int8] =
        Crypto.hmacSha256Bytes(keyBytes, Body.utf8Bytes(message))

    def sanitizeHostLabel(raw: String): String = region rc {
        let sb = StringBuilder.empty(rc);
        let len = String.length(raw);
        def loop(i: Int32): Unit \ {Read[rc], Write[rc]} =
            if (i >= len) ()
            else {
                let c = String.charAt(i, raw);
                let ok = (c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z') or
                         (c >= '0' and c <= '9') or c == '-';
                if (ok) StringBuilder.append(c, sb) else ();
                loop(i + 1)
            };
        loop(0);
        StringBuilder.toString(sb)
    }

    def canonicalizeHeaderValue(raw: String): String = region rc {
        let trimmed = String.trim(raw);
        let sb = StringBuilder.empty(rc);
        let len = String.length(trimmed);
        def loop(i: Int32, prevSpace: Bool): Unit \ {Read[rc], Write[rc]} =
            if (i >= len) ()
            else {
                let c = String.charAt(i, trimmed);
                if (c == '\r' or c == '\n' or c == '\u0000') {
                    loop(i + 1, prevSpace)
                } else if (c == ' ' or c == '\t') {
                    if (prevSpace) loop(i + 1, true)
                    else { StringBuilder.append(' ', sb); loop(i + 1, true) }
                } else {
                    StringBuilder.append(c, sb);
                    loop(i + 1, false)
                }
            };
        loop(0, false);
        StringBuilder.toString(sb)
    }

    def mergeSignHeaders(hdrs: List[(String, String)]): List[(String, String)] = {
        let grouped = List.foldLeft((acc, pair) -> {
            let (k, v) = pair;
            let prev = Map.getWithDefault(k, Nil, acc);
            Map.insert(k, List.append(prev, v :: Nil), acc)
        }, Map.empty(), hdrs);
        Map.toList(grouped)
            |> List.map(match (k, vs) -> (k, String.intercalate(",", vs)))
            |> List.sortBy(fst)
    }

    def resolveEndpointAndPath(cfg: S3Config, objectKeyOpt: Option[String]): (String, String, String) = {
        let S3Config.S3Config(c) = cfg;
        let (scheme, rawHost, port, basePath) = unsafe IO {
            let u = URI.create(c#endpoint);
            let sObj = u.getScheme();
            let hObj = u.getHost();
            let p = u.getPort();
            let pathObj = u.getRawPath();
            let s = if (Objects.isNull(sObj)) "https" else String.toLowerCase(sObj);
            let safeScheme = if (s == "http" or s == "https") s else "https";
            let h = if (Objects.isNull(hObj)) "localhost" else hObj;
            let bp = if (Objects.isNull(pathObj)) "" else stripTrailingSlash(pathObj);
            (safeScheme, h, p, bp)
        };
        let effectiveHost = if (c#pathStyle) rawHost else "${c#bucket}.${rawHost}";
        let isDefaultPort = (scheme == "https" and port == 443) or (scheme == "http" and port == 80);
        let hostHeader = if (port > 0 and not isDefaultPort) "${effectiveHost}:${port}" else effectiveHost;
        let baseOrigin = "${scheme}://${hostHeader}";
        let encodedKey = match objectKeyOpt {
            case None      => ""
            case Some(key) => encodeS3Path(key)
        };
        let rawUri = if (c#pathStyle) {
            let bEnc = uriEncodeSegment(c#bucket);
            if (String.isEmpty(encodedKey)) "/${bEnc}" else "/${bEnc}/${encodedKey}"
        } else {
            if (String.isEmpty(encodedKey)) "/" else "/${encodedKey}"
        };
        let canonicalUri = if (String.isEmpty(basePath)) rawUri else "${basePath}${rawUri}";
        (baseOrigin, hostHeader, canonicalUri)
    }

    def buildCanonicalQuery(params: List[(String, String)]): String =
        params
            |> List.map(match (k, v) -> (uriEncodeSegment(k), uriEncodeSegment(v)))
            |> List.sortBy(pair -> pair)
            |> List.map(match (k, v) -> "${k}=${v}")
            |> String.intercalate("&")

    def encodeS3Path(path: String): String =
        String.splitOn({substr = "/"}, path)
            |> List.map(uriEncodeSegment)
            |> String.intercalate("/")

    ///
    /// RFC 3986 unreserved percent-encoding required by AWS Signature Version 4.
    ///
    def uriEncodeSegment(s: String): String =
        Url.encode(s)
            |> String.replace({src = "+"}, {dst = "%20"})
            |> String.replace({src = "*"}, {dst = "%2A"})
            |> String.replace({src = "%7E"}, {dst = "~"})

    def formatSigV4Timestamps(epochMs: Int64): (String, String) =
        unsafe IO {
            let zdt = Instant.ofEpochMilli(epochMs).atOffset(ZoneOffset.UTC);
            let amzDate = DateTimeFormatter.ofPattern("yyyyMMdd'T'HHmmss'Z'").format(zdt);
            let dateStamp = DateTimeFormatter.ofPattern("yyyyMMdd").format(zdt);
            (amzDate, dateStamp)
        }

    def classifyS3Status(op: String, key: String, resp: ClientResponse): (Kind, String) = {
        let code = HttpClient.resStatus(resp);
        if (code == 404)
            (Kind.NotFound, "S3 object not found: ${key}")
        else if (code == 401 or code == 403)
            (Kind.PermissionDenied, "S3 ${op} forbidden (${code}) for '${key}'")
        else
            (Kind.IoError, "S3 ${op} returned HTTP ${code}: ${HttpClient.resBody(resp)}")
    }

    ///
    /// Parses `<Contents><Key>...</Key><Size>...</Size></Contents>` items from an S3
    /// `ListObjectsV2` XML response.
    ///
    pub def parseListObjectsV2Xml(xml: String): List[StoredFile] =
        fst(parseListObjectsV2PageXml(xml))

    def parseListObjectsV2PageXml(xml: String): (List[StoredFile], Option[String]) = {
        def extractTag(tag: String, chunk: String): Option[String] = {
            let open = "<${tag}>";
            let close = "</${tag}>";
            match String.indexOfLeft({substr = open}, chunk) {
                case None => None
                case Some(s) =>
                    let after = String.sliceRight({start = s + String.length(open)}, chunk);
                    match String.indexOfLeft({substr = close}, after) {
                        case None    => None
                        case Some(e) => Some(unescapeXml(String.sliceLeft({end = e}, after)))
                    }
            }
        };
        def loop(rest: String, acc: List[StoredFile]): List[StoredFile] =
            match String.indexOfLeft({substr = "<Contents>"}, rest) {
                case None => List.sortBy(Storage.filePath, acc)
                case Some(startIdx) =>
                    let afterStart = String.sliceRight({start = startIdx + 10}, rest);
                    match String.indexOfLeft({substr = "</Contents>"}, afterStart) {
                        case None => List.sortBy(Storage.filePath, acc)
                        case Some(endIdx) =>
                            let block = String.sliceLeft({end = endIdx}, afterStart);
                            let tail = String.sliceRight({start = endIdx + 11}, afterStart);
                            let nextAcc = match extractTag("Key", block) {
                                case None => acc
                                case Some(k) =>
                                    let sz = Option.flatMap(Int64.fromString, extractTag("Size", block))
                                        |> Option.getWithDefault(0i64);
                                    Storage.makeStoredFile(k, sz, Mime.fromPath(k), 0i64) :: acc
                            };
                            loop(tail, nextAcc)
                    }
            };
        let items = loop(xml, Nil);
        let isTruncated = match extractTag("IsTruncated", xml) {
            case Some(v) => String.toLowerCase(String.trim(v)) == "true"
            case None    => false
        };
        let nextTokOpt = if (isTruncated) extractTag("NextContinuationToken", xml) else None;
        (items, nextTokOpt)
    }

    def unescapeXml(s: String): String =
        unescapeNumericXmlEntities(s)
            |> String.replace({src = "&lt;"}, {dst = "<"})
            |> String.replace({src = "&gt;"}, {dst = ">"})
            |> String.replace({src = "&quot;"}, {dst = "\""})
            |> String.replace({src = "&apos;"}, {dst = "'"})
            |> String.replace({src = "&amp;"}, {dst = "&"})

    def unescapeNumericXmlEntities(s: String): String =
        if (not String.contains({substr = "&#"}, s)) s
        else region rc {
            let sb = StringBuilder.empty(rc);
            let len = String.length(s);
            def parseDec(str: String): Option[Int32] = Int32.fromString(str);
            def parseHex(str: String): Option[Int32] = {
                let n = String.length(str);
                if (n <= 0 or n > 6) None
                else {
                    def lp(i: Int32, acc: Int32): Option[Int32] =
                        if (i >= n) Some(acc)
                        else {
                            let c = String.charAt(i, str);
                            let cp = Char.toBmpCodePoint(c);
                            let dOpt =
                                if (cp >= 48 and cp <= 57) Some(cp - 48)
                                else if (cp >= 97 and cp <= 102) Some(10 + cp - 97)
                                else if (cp >= 65 and cp <= 70) Some(10 + cp - 65)
                                else None;
                            match dOpt {
                                case Some(d) => lp(i + 1, acc * 16 + d)
                                case None    => None
                            }
                        };
                    lp(0, 0)
                }
            };
            def loop(i: Int32): Unit \ {Read[rc], Write[rc]} =
                if (i >= len) ()
                else if (i + 2 < len and String.charAt(i, s) == '&' and String.charAt(i + 1, s) == '#') {
                    let rest = String.sliceRight({start = i + 2}, s);
                    match String.indexOfLeft({substr = ";"}, rest) {
                        case Some(semi) if semi > 0 and semi <= 8 =>
                            let numStr = String.sliceLeft({end = semi}, rest);
                            let cpOpt =
                                if (String.startsWith({prefix = "x"}, numStr) or String.startsWith({prefix = "X"}, numStr))
                                    parseHex(String.sliceRight({start = 1}, numStr))
                                else
                                    parseDec(numStr);
                            match cpOpt {
                                case Some(cp) if cp > 0 and cp <= 0x10FFFF =>
                                    StringBuilder.appendCodePoint(cp, sb);
                                    loop(i + 2 + semi + 1)
                                case _ =>
                                    StringBuilder.append('&', sb);
                                    loop(i + 1)
                            }
                        case _ =>
                            StringBuilder.append('&', sb);
                            loop(i + 1)
                    }
                } else {
                    StringBuilder.append(String.charAt(i, s), sb);
                    loop(i + 1)
                };
            loop(0);
            StringBuilder.toString(sb)
        }

    def stripTrailingSlash(s: String): String =
        match String.stripSuffix({substr = "/"}, s) {
            case Some(rest) => stripTrailingSlash(rest)
            case None       => s
        }

}
