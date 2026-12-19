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

    pub def aws(regionName: String, bucket: String, accessKeyId: String, secretAccessKey: String): S3Config =
        make("https://s3.${regionName}.amazonaws.com", regionName, bucket, accessKeyId, secretAccessKey)

    pub def r2(accountId: String, bucket: String, accessKeyId: String, secretAccessKey: String): S3Config =
        make("https://${accountId}.r2.cloudflarestorage.com", "auto", bucket, accessKeyId, secretAccessKey)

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
                        let qParams = if (String.isEmpty(cleanPrefix))
                            ("list-type", "2") :: Nil
                        else
                            ("list-type", "2") :: ("prefix", cleanPrefix) :: Nil;
                        let req = signRequest(cfg, Method.Get, None, qParams, Nil, Vector.empty(), Clock.now());
                        let res = match HttpClient.send(req) {
                            case Err(e) => Err((Kind.IoError, "S3 ListObjectsV2 failed: ${e}"))
                            case Ok(resp) =>
                                if (HttpClient.resIsSuccess(resp))
                                    Ok(parseListObjectsV2Xml(HttpClient.resBody(resp)))
                                else
                                    Err(classifyS3Status("LIST", cleanPrefix, resp))
                        };
                        k(res)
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
    ///
    pub def presignUrl(
        cfg: S3Config,
        method: Method,
        objectKey: String,
        expiresInSeconds: Int64,
        nowMs: Int64
    ): String = {
        let S3Config.S3Config(c) = cfg;
        let safeExp = Int64.min(604800i64, Int64.max(1i64, expiresInSeconds));
        let cleanKey = match Storage.sanitizePath(objectKey) {
            case Ok(p)  => p
            case Err(_) => objectKey
        };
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
        "${baseOrigin}${canonicalUri}?${canonicalQs}&X-Amz-Signature=${signature}"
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
        let normalizedExtra = List.map(match (k, v) -> (String.toLowerCase(String.trim(k)), String.trim(v)), extraHeaders);
        let allSignHeaders = List.append(withToken, normalizedExtra) |> List.sortBy(fst);
        let canonicalHeaders = allSignHeaders
            |> List.map(match (k, v) -> "${k}:${v}\n")
            |> String.intercalate("");
        let signedHeaders = allSignHeaders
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

    def resolveEndpointAndPath(cfg: S3Config, objectKeyOpt: Option[String]): (String, String, String) = {
        let S3Config.S3Config(c) = cfg;
        let (scheme, rawHost, port) = unsafe IO {
            let u = URI.create(c#endpoint);
            let s = u.getScheme();
            let h = u.getHost();
            let p = u.getPort();
            (if (Objects.isNull(s)) "https" else s, if (Objects.isNull(h)) "localhost" else h, p)
        };
        let effectiveHost = if (c#pathStyle) rawHost else "${c#bucket}.${rawHost}";
        let hostHeader = if (port > 0) "${effectiveHost}:${port}" else effectiveHost;
        let baseOrigin = "${scheme}://${hostHeader}";
        let encodedKey = match objectKeyOpt {
            case None      => ""
            case Some(key) => encodeS3Path(key)
        };
        let canonicalUri = if (c#pathStyle) {
            let bEnc = uriEncodeSegment(c#bucket);
            if (String.isEmpty(encodedKey)) "/${bEnc}" else "/${bEnc}/${encodedKey}"
        } else {
            if (String.isEmpty(encodedKey)) "/" else "/${encodedKey}"
        };
        (baseOrigin, hostHeader, canonicalUri)
    }

    def buildCanonicalQuery(params: List[(String, String)]): String =
        params
            |> List.map(match (k, v) -> (uriEncodeSegment(k), uriEncodeSegment(v)))
            |> List.sortBy(match (k, v) -> "${k}=${v}")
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
    pub def parseListObjectsV2Xml(xml: String): List[StoredFile] = {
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
        loop(xml, Nil)
    }

    def unescapeXml(s: String): String =
        s
            |> String.replace({src = "&amp;"}, {dst = "&"})
            |> String.replace({src = "&lt;"}, {dst = "<"})
            |> String.replace({src = "&gt;"}, {dst = ">"})
            |> String.replace({src = "&quot;"}, {dst = "\""})
            |> String.replace({src = "&apos;"}, {dst = "'"})

    def stripTrailingSlash(s: String): String =
        match String.stripSuffix({substr = "/"}, s) {
            case Some(rest) => stripTrailingSlash(rest)
            case None       => s
        }

}
