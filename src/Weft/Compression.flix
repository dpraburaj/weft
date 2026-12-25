pub mod Weft.Compression {
    use Weft.App
    use Weft.Body
    use Weft.Compression.Config
    use Weft.Method
    use Weft.Request
    use Weft.Response
    use Weft.Status

    import java.util.Objects
    import java.io.ByteArrayInputStream
    import java.io.ByteArrayOutputStream
    import java.io.InputStream
    import java.lang.Exception
    import java.lang.Throwable
    import java.util.zip.DeflaterOutputStream
    import java.util.zip.GZIPInputStream
    import java.util.zip.GZIPOutputStream
    import java.util.zip.InflaterInputStream

    ///
    /// Configuration for `Middleware.compress` / `Middleware.compressWith` and `Compression.middlewareWith`.
    ///
    pub enum Config {
        case Config({
            minBytes      = Int32,
            enableGzip    = Bool,
            enableDeflate = Bool
        })
    }

    instance Eq[Config] {
        pub def eq(a: Config, b: Config): Bool =
            let Config.Config(x) = a;
            let Config.Config(y) = b;
            x#minBytes == y#minBytes and
            x#enableGzip == y#enableGzip and
            x#enableDeflate == y#enableDeflate
    }

    ///
    /// Default compression configuration: compress eligible responses >= 256 bytes using
    /// `gzip` (preferred) or `deflate`.
    ///
    pub def defaultConfig(): Config =
        Config.Config({
            minBytes      = 256,
            enableGzip    = true,
            enableDeflate = true
        })

    pub def minBytes(cfg: Config): Int32     = let Config.Config(r) = cfg; r#minBytes
    pub def enableGzip(cfg: Config): Bool    = let Config.Config(r) = cfg; r#enableGzip
    pub def enableDeflate(cfg: Config): Bool = let Config.Config(r) = cfg; r#enableDeflate

    pub def withMinBytes(n: Int32, cfg: Config): Config =
        let Config.Config(r) = cfg;
        Config.Config({ minBytes = Int32.max(0, n) | r })

    pub def withGzip(flag: Bool, cfg: Config): Config =
        let Config.Config(r) = cfg;
        Config.Config({ enableGzip = flag | r })

    pub def withDeflate(flag: Bool, cfg: Config): Config =
        let Config.Config(r) = cfg;
        Config.Config({ enableDeflate = flag | r })

    ///
    /// Compresses `data` using GZIP (`Content-Encoding: gzip`).
    ///
    pub def gzip(data: Vector[Int8]): Vector[Int8] =
        region rc {
            let dataArr = Vector.toArray(rc, data);
            unsafe { Read[Global], IO } {
                let baos = new ByteArrayOutputStream();
                let gos = new GZIPOutputStream(baos);
                try {
                    gos.write(dataArr);
                    gos.finish();
                    gos.close();
                    Array.toVector(baos.toByteArray())
                } catch {
                    case ex: Throwable =>
                        try { gos.close() } catch { case _: Throwable => () };
                        throw ex
                }
            }
        }

    ///
    /// Default decompression cap (`64 MiB`) protecting `gunzip` and `inflate` from
    /// zip/gzip decompression bombs.
    ///
    pub def defaultMaxDecompressedBytes(): Int32 = 64 * 1024 * 1024

    def readStreamBounded(maxBytes: Int32, inStream: InputStream): Result[String, Vector[Int8]] \ IO = {
        let cap = Int32.max(0, maxBytes);
        region rc {
            let buf: Array[Int8, rc] = Array.repeat(rc, 8192, 0i8);
            let baos = new ByteArrayOutputStream();
            def loop(total: Int32): Result[String, Vector[Int8]] \ {IO, Read[rc], Write[rc]} = {
                let n = inStream.read(buf);
                if (n < 0)
                    Ok(unsafe Read[Global] as IO { Array.toVector(baos.toByteArray()) })
                else if (n == 0)
                    loop(total)
                else if (n > cap - total)
                    Err("Decompressed payload exceeds maximum allowed size (${cap} bytes)")
                else {
                    baos.write(buf, 0, n);
                    loop(total + n)
                }
            };
            loop(0)
        }
    }

    ///
    /// Decompresses GZIP-encoded `data` up to `defaultMaxDecompressedBytes()` (`64 MiB`).
    ///
    pub def gunzip(data: Vector[Int8]): Result[String, Vector[Int8]] =
        gunzipBounded(defaultMaxDecompressedBytes(), data)

    ///
    /// Decompresses GZIP-encoded `data`, returning `Err` if the uncompressed output
    /// exceeds `maxBytes`.
    ///
    pub def gunzipBounded(maxBytes: Int32, data: Vector[Int8]): Result[String, Vector[Int8]] =
        try {
            region rc {
                let dataArr = Vector.toArray(rc, data);
                unsafe IO {
                    let bais = new ByteArrayInputStream(dataArr);
                    let gis = new GZIPInputStream(bais);
                    try {
                        let res = readStreamBounded(maxBytes, checked_cast(gis));
                        gis.close();
                        res
                    } catch {
                        case ex: Throwable =>
                            try { gis.close() } catch { case _: Throwable => () };
                            throw ex
                    }
                }
            }
        } catch {
            case ex: Exception =>
                let msg = ex.getMessage();
                Err(if (Objects.isNull(msg)) "Invalid GZIP payload" else msg)
        }

    ///
    /// Compresses `data` using zlib/deflate (`Content-Encoding: deflate`).
    ///
    pub def deflate(data: Vector[Int8]): Vector[Int8] =
        region rc {
            let dataArr = Vector.toArray(rc, data);
            unsafe { Read[Global], IO } {
                let baos = new ByteArrayOutputStream();
                let dos = new DeflaterOutputStream(baos);
                try {
                    dos.write(dataArr);
                    dos.finish();
                    dos.close();
                    Array.toVector(baos.toByteArray())
                } catch {
                    case ex: Throwable =>
                        try { dos.close() } catch { case _: Throwable => () };
                        throw ex
                }
            }
        }

    ///
    /// Decompresses zlib/deflate-encoded `data` up to `defaultMaxDecompressedBytes()` (`64 MiB`).
    ///
    pub def inflate(data: Vector[Int8]): Result[String, Vector[Int8]] =
        inflateBounded(defaultMaxDecompressedBytes(), data)

    ///
    /// Decompresses zlib/deflate-encoded `data`, returning `Err` if the uncompressed output
    /// exceeds `maxBytes`.
    ///
    pub def inflateBounded(maxBytes: Int32, data: Vector[Int8]): Result[String, Vector[Int8]] =
        try {
            region rc {
                let dataArr = Vector.toArray(rc, data);
                unsafe IO {
                    let bais = new ByteArrayInputStream(dataArr);
                    let iis = new InflaterInputStream(bais);
                    try {
                        let res = readStreamBounded(maxBytes, checked_cast(iis));
                        iis.close();
                        res
                    } catch {
                        case ex: Throwable =>
                            try { iis.close() } catch { case _: Throwable => () };
                            throw ex
                    }
                }
            }
        } catch {
            case ex: Exception =>
                let msg = ex.getMessage();
                Err(if (Objects.isNull(msg)) "Invalid deflate payload" else msg)
        }

    ///
    /// Negotiates the best supported encoding (`"gzip"` or `"deflate"`) from an HTTP
    /// `Accept-Encoding` header according to RFC 9110 q-values.
    ///
    pub def negotiateEncoding(cfg: Config, acceptEncoding: Option[String]): Option[String] =
        match acceptEncoding {
            case None => None
            case Some(raw) =>
                let parsed = parseAcceptEncoding(raw);
                let rawGzipQ = if (enableGzip(cfg)) encodingQuality("gzip", parsed) else 0.0f64;
                let rawDeflateQ = if (enableDeflate(cfg)) encodingQuality("deflate", parsed) else 0.0f64;
                let gzipQ = if (Float64.isNan(rawGzipQ) or Float64.isInfinite(rawGzipQ) or rawGzipQ <= 0.0f64) 0.0f64 else rawGzipQ;
                let deflateQ = if (Float64.isNan(rawDeflateQ) or Float64.isInfinite(rawDeflateQ) or rawDeflateQ <= 0.0f64) 0.0f64 else rawDeflateQ;
                if (gzipQ <= 0.0f64 and deflateQ <= 0.0f64)
                    None
                else if (gzipQ >= deflateQ)
                    Some("gzip")
                else
                    Some("deflate")
        }

    ///
    /// Returns `true` if the given `Content-Type` header is a compressible media type
    /// (HTML, CSS, JS, JSON, XML, SVG, plain text, WASM, etc.) and NOT already-compressed
    /// binary media (images, video, zip/gzip) or SSE (`text/event-stream`).
    ///
    pub def isCompressibleContentType(contentType: Option[String]): Bool =
        match contentType {
            case None => false
            case Some(raw) =>
                let media = match String.indexOfLeft({substr = ";"}, raw) {
                    case Some(idx) => String.sliceLeft({end = idx}, raw)
                    case None      => raw
                } |> String.trim |> String.toLowerCase;
                if (media == "text/event-stream")
                    false
                else if (String.startsWith({prefix = "text/"}, media))
                    true
                else
                    media == "application/json" or
                    media == "application/javascript" or
                    media == "application/xml" or
                    media == "application/xhtml+xml" or
                    media == "application/wasm" or
                    media == "image/svg+xml" or
                    String.endsWith({suffix = "+json"}, media) or
                    String.endsWith({suffix = "+xml"}, media)
        }

    ///
    /// Weakens a strong `ETag` (`"abc"` -> `W/"abc"`) per RFC 9110 §8.8.3 when applying
    /// content-coding transformation. Already-weak ETags are returned unchanged.
    ///
    pub def weakenEtag(etag: String): String = {
        let t = String.trim(etag);
        if (String.startsWith({prefix = "W/"}, t) or String.startsWith({prefix = "w/"}, t))
            t
        else
            "W/${t}"
    }

    ///
    /// Compresses eligible responses (`>= 256` bytes, compressible `Content-Type`,
    /// non-streaming) using `gzip` or `deflate` based on the request's `Accept-Encoding` header.
    ///
    pub def middleware(app: App[ef]): App[ef] =
        middlewareWith(defaultConfig(), app)

    ///
    /// Like `middleware`, using a custom `Compression.Config`.
    ///
    /// - Preserves/appends `Vary: Accept-Encoding`.
    /// - Skips `HEAD`, `204`, `304`, streaming responses (`Body.Stream`), already-encoded
    ///   responses, non-compressible media types (PNG/JPEG/ZIP/SSE), and bodies smaller
    ///   than `Compression.minBytes(cfg)`.
    /// - Weakens strong `ETag` headers (`"..."` -> `W/"..."`) per RFC 9110 when transforming the body.
    ///
    def hasNoTransform(res: Response): Bool =
        Weft.Headers.getAll("Cache-Control", Response.headers(res))
            |> List.exists(v ->
                String.splitOn({substr = ","}, v)
                    |> List.exists(dir -> String.toLowerCase(String.trim(dir)) == "no-transform")
            )

    pub def middlewareWith(cfg: Config, app: App[ef]): App[ef] = req -> {
        let res = app(req);
        let code = Status.code(Response.status(res));
        let skipStatus = Request.method(req) == Method.Head or code == 204 or code == 206 or code == 304;
        let hasContentRange = Option.nonEmpty(Response.header("Content-Range", res));
        let alreadyEncoded = Option.nonEmpty(Response.header("Content-Encoding", res));
        if (skipStatus or hasContentRange or alreadyEncoded or hasNoTransform(res) or Response.isStream(res))
            res
        else if (not isCompressibleContentType(Response.header("Content-Type", res)))
            res
        else {
            let minB = minBytes(cfg);
            if (not Body.meetsMinBytes(minB, Response.bodyValue(res)))
                res
            else {
                match negotiateEncoding(cfg, Request.header("Accept-Encoding", req)) {
                    case None =>
                        Response.appendVary("Accept-Encoding", res)
                    case Some(enc) =>
                        let rawBytes = Response.bodyBytes(res);
                        let rawLen = Vector.length(rawBytes);
                        let compressed = if (enc == "gzip") gzip(rawBytes) else deflate(rawBytes);
                        if (Vector.length(compressed) >= rawLen)
                            Response.appendVary("Accept-Encoding", res)
                        else {
                            let r1 = res
                                |> Response.withBytes(compressed)
                                |> Response.withHeader("Content-Encoding", enc)
                                |> Response.appendVary("Accept-Encoding");
                            match Response.header("ETag", r1) {
                                case Some(et) => Response.withHeader("ETag", weakenEtag(et), r1)
                                case None     => r1
                            }
                        }
                }
            }
        }
    }

    // --- Internal Accept-Encoding Parser ---

    def parseAcceptEncoding(raw: String): Map[String, Float64] =
        String.splitOn({substr = ","}, raw)
            |> List.foldLeft((acc, token) -> {
                let parts = String.splitOn({substr = ";"}, token);
                match parts {
                    case Nil => acc
                    case namePart :: params =>
                        let name = String.toLowerCase(String.trim(namePart));
                        if (String.isEmpty(name))
                            acc
                        else {
                            let q = extractQ(params);
                            Map.insert(name, q, acc)
                        }
                }
            }, Map.empty())

    def extractQ(params: List[String]): Float64 =
        List.foldLeft((cur, param) -> {
            let trimmed = String.trim(param);
            match String.splitOn({substr = "="}, trimmed) {
                case k :: v :: Nil if String.toLowerCase(String.trim(k)) == "q" =>
                    match Float64.fromString(String.trim(v)) {
                        case Some(q) if not Float64.isNan(q) and not Float64.isInfinite(q) and q >= 0.0f64 and q <= 1.0f64 => q
                        case _ => 0.0f64
                    }
                case _ => cur
            }
        }, 1.0f64, params)

    def encodingQuality(name: String, parsed: Map[String, Float64]): Float64 =
        match Map.get(name, parsed) {
            case Some(q) => q
            case None =>
                match Map.get("*", parsed) {
                    case Some(qStar) => qStar
                    case None        => 0.0f64
                }
        }

}
