pub mod Weft.StaticFiles {
    use Weft.ByteRange
    use Weft.Handler
    use Weft.HttpError
    use Weft.Internal.SafeFs
    use Weft.Mime
    use Weft.Req
    use Weft.Response
    use Weft.Router
    use Weft.StaticFiles.Config
    use Weft.StaticFiles.File
    use Weft.StaticStore
    use Weft.Status
    use Weft.Url

    import java.lang.Class
    import java.lang.Exception
    import java.nio.file.Files
    import java.nio.file.LinkOption
    import java.nio.file.Path
    import java.nio.file.attribute.BasicFileAttributes
    import java.time.Instant
    import java.time.ZoneOffset
    import java.time.format.DateTimeFormatter

    // --- Static Serving Configuration ---

    ///
    /// Configuration for `Weft.StaticFiles`.
    ///
    pub enum Config {
        case Config({
            indexFile      = Option[String],
            cacheControl   = Option[String],
            enableEtag     = Bool,
            enableDotfiles = Bool
        })
    }

    ///
    /// Sensible defaults: serves `index.html`, caches for 1 hour, enables `ETag`,
    /// and blocks dotfiles (`.env`, `.git`, etc.).
    ///
    pub def defaultConfig(): Config =
        Config.Config({
            indexFile      = Some("index.html"),
            cacheControl   = Some("public, max-age=3600"),
            enableEtag     = true,
            enableDotfiles = false
        })

    pub def indexFile(cfg: Config): Option[String]    = let Config.Config(r) = cfg; r#indexFile
    pub def cacheControl(cfg: Config): Option[String] = let Config.Config(r) = cfg; r#cacheControl
    pub def enableEtag(cfg: Config): Bool             = let Config.Config(r) = cfg; r#enableEtag
    pub def enableDotfiles(cfg: Config): Bool         = let Config.Config(r) = cfg; r#enableDotfiles

    pub def withIndexFile(idx: Option[String], cfg: Config): Config =
        let Config.Config(r) = cfg;
        Config.Config({ indexFile = idx | r })

    pub def withCacheControl(cc: Option[String], cfg: Config): Config =
        let Config.Config(r) = cfg;
        Config.Config({ cacheControl = cc | r })

    pub def withEtag(enabled: Bool, cfg: Config): Config =
        let Config.Config(r) = cfg;
        Config.Config({ enableEtag = enabled | r })

    pub def withDotfiles(enabled: Bool, cfg: Config): Config =
        let Config.Config(r) = cfg;
        Config.Config({ enableDotfiles = enabled | r })

    // --- Resolved Static Asset ---

    ///
    /// A resolved static asset returned by `StaticStore`.
    ///
    pub enum File {
        case File({
            data           = Vector[Int8],
            contentType    = String,
            lastModifiedMs = Int64,
            etag           = String
        })
    }

    instance Eq[File] {
        pub def eq(a: File, b: File): Bool =
            let File.File(x) = a;
            let File.File(y) = b;
            x#data == y#data and
            x#contentType == y#contentType and
            x#lastModifiedMs == y#lastModifiedMs and
            x#etag == y#etag
    }

    ///
    /// Constructs a `StaticFiles.File` with explicit metadata.
    ///
    pub def makeFile(
        data: Vector[Int8],
        contentType: String,
        lastModifiedMs: Int64,
        etag: String
    ): File =
        File.File({
            data           = data,
            contentType    = contentType,
            lastModifiedMs = lastModifiedMs,
            etag           = etag
        })

    ///
    /// Constructs a `StaticFiles.File` from its path, bytes, and modification time, automatically
    /// inferring MIME type via `Weft.Mime.fromPath` and computing a deterministic strong ETag.
    ///
    pub def fileFromBytes(path: String, data: Vector[Int8], lastModifiedMs: Int64): File =
        File.File({
            data           = data,
            contentType    = Mime.fromPath(path),
            lastModifiedMs = lastModifiedMs,
            etag           = computeEtag(data)
        })

    pub def fileData(f: File): Vector[Int8]  = let File.File(r) = f; r#data
    pub def fileContentType(f: File): String = let File.File(r) = f; r#contentType
    pub def fileLastModifiedMs(f: File): Int64 = let File.File(r) = f; r#lastModifiedMs
    pub def fileEtag(f: File): String        = let File.File(r) = f; r#etag
    pub def fileSize(f: File): Int32         = Vector.length(fileData(f))

    ///
    /// Computes a deterministic quoted ETag (`"<byteLen>-<fnv1a64Hex>"`) purely over the file bytes.
    ///
    pub def computeEtag(bs: Vector[Int8]): String = {
        let len = Vector.length(bs);
        let hash = fnv1a64(bs);
        let hex = toHex64(hash);
        "\"${len}-${hex}\""
    }

    def fnv1a64(bs: Vector[Int8]): Int64 = {
        let offsetBasis = -3750763034362895579i64; // 0xcbf29ce484222325
        let prime = 1099511628211i64;             // 0x100000001b3
        let len = Vector.length(bs);
        def loop(i: Int32, h: Int64): Int64 =
            if (i >= len) h
            else {
                let b = Int64.bitwiseAnd(Int8.toInt64(Vector.get(i, bs)), 255i64);
                let next = Int64.bitwiseXor(h, b) * prime;
                loop(i + 1, next)
            };
        loop(0, offsetBasis)
    }

    def toHex64(v: Int64): String = region rc {
        let sb = StringBuilder.empty(rc);
        def hexDigit(n: Int32): Char = match n {
            case 0  => '0'
            case 1  => '1'
            case 2  => '2'
            case 3  => '3'
            case 4  => '4'
            case 5  => '5'
            case 6  => '6'
            case 7  => '7'
            case 8  => '8'
            case 9  => '9'
            case 10 => 'a'
            case 11 => 'b'
            case 12 => 'c'
            case 13 => 'd'
            case 14 => 'e'
            case _  => 'f'
        };
        def loop(shift: Int32): Unit \ Write[rc] =
            if (shift < 0) ()
            else {
                let shifted = Int64.logicalRightShift({ dist = shift }, v);
                let nibble = Int64.clampToInt32(min = 0, max = 15, Int64.bitwiseAnd(shifted, 15i64));
                StringBuilder.append(hexDigit(nibble), sb);
                loop(shift - 4)
            };
        loop(60);
        StringBuilder.toString(sb)
    }

    ///
    /// Mounts streaming filesystem static asset serving under `urlPrefix` backed by `rootDir`.
    ///
    /// Unlike `StaticFiles.routes` (which materializes `StaticFiles.File` bytes via `StaticStore`),
    /// `routesFromDir` uses `FileChannel` to stream files and HTTP `Range` byte slices directly
    /// to the socket in 16 KiB chunks with O(1) heap usage—safe for large media/downloads.
    ///
    pub def routesFromDir(urlPrefix: String, rootDir: String, cfg: Config): Router[{Req, HttpError, IO}] = {
        let base = Url.normalizePath(urlPrefix);
        let wild = Url.joinPaths(base, "*path");
        Router.empty()
            |> Router.get(base, () -> serveFileStream(cfg, rootDir, ""))
            |> Router.get(wild, serveFromDir(rootDir, cfg))
    }

    ///
    /// Route handler streaming the matched `*path` wildcard file directly from `rootDir`.
    ///
    pub def serveFromDir(rootDir: String, cfg: Config): Handler[{Req, HttpError, IO}] = () -> {
        let rawRel = Option.getWithDefault("", Req.param("path"));
        serveFileStream(cfg, rootDir, rawRel)
    }

    ///
    /// Streams a file from `rootDir` at `rawRelPath` with traversal/symlink/dotfile protection,
    /// metadata-only weak `ETag` (`304 Not Modified` reads 0 bytes), `Last-Modified`,
    /// `Cache-Control`, and true seek-based `FileChannel` `Range` (`206` / `416`) streaming.
    ///
    pub def serveFileStream(cfg: Config, rootDir: String, rawRelPath: String): Response \ {Req, HttpError, IO} = {
        let cleanRel = sanitizePath(enableDotfiles(cfg), rawRelPath)
            |> HttpError.orNotFound("Static file not found");
        let (realPath, matchedRel) = resolveSafeDiskFile(rootDir, cfg, cleanRel)
            |> HttpError.orNotFound("Static file not found");
        let (byteLen, mtimeMs) = try {
            region rc {
                let linkOpts: Array[LinkOption, rc] = Array#{} @ rc;
                let attrCls = Class.forName("java.nio.file.attribute.BasicFileAttributes");
                let attrs: BasicFileAttributes = unchecked_cast(Files.readAttributes(realPath, attrCls, linkOpts) as BasicFileAttributes);
                (attrs.size(), attrs.lastModifiedTime().toMillis())
            }
        } catch {
            case _: Exception => HttpError.notFound("Static file not found")
        };

        let etagVal = "W/\"${byteLen}-${mtimeMs}\"";
        let ct = Mime.fromPath(matchedRel);
        serveResolvedAsset(
            cfg,
            byteLen,
            mtimeMs,
            etagVal,
            () -> Response.stream(ct, w -> SafeFs.streamFileSlice(realPath, 0i64, byteLen, w))
                |> Response.withHeader("Content-Length", "${byteLen}"),
            (startPos, endPos) -> {
                let sliceLen = endPos - startPos + 1i64;
                Response.stream(ct, w -> SafeFs.streamFileSlice(realPath, startPos, sliceLen, w))
                    |> Response.withHeader("Content-Length", "${sliceLen}")
            }
        )
    }

    def serveResolvedAsset(
        cfg: Config,
        totalLen: Int64,
        mtimeMs: Int64,
        etagVal: String,
        makeFull: Unit -> Response,
        makeSlice: (Int64, Int64) -> Response
    ): Response \ Req = {
        let etagEnabled = enableEtag(cfg);
        let isNotModified = if (etagEnabled) {
            match Req.header("If-None-Match") {
                case Some(inm) => etagMatches(inm, etagVal)
                case None      => false
            }
        } else false;

        let baseRes = if (isNotModified) {
            Response.notModified()
        } else {
            let r0 = match Req.header("Range") {
                case Some(rangeHdr) =>
                    match ByteRange.parse(rangeHdr, totalLen) {
                        case ByteRange.Satisfiable(startPos, endPos) =>
                            makeSlice(startPos, endPos)
                                |> Response.withStatus(Status.partialContent())
                                |> Response.withHeader("Content-Range", ByteRange.contentRange(startPos, endPos, totalLen))
                                |> Response.withHeader("Accept-Ranges", "bytes")
                        case ByteRange.Unsatisfiable =>
                            Response.makeBody(Status.rangeNotSatisfiable(), Weft.Headers.empty(), Weft.Body.empty())
                                |> Response.withHeader("Content-Range", ByteRange.unsatisfiableRange(totalLen))
                                |> Response.withHeader("Accept-Ranges", "bytes")
                        case ByteRange.Ignored =>
                            makeFull() |> Response.withHeader("Accept-Ranges", "bytes")
                    }
                case None =>
                    makeFull() |> Response.withHeader("Accept-Ranges", "bytes")
            };
            if (mtimeMs > 0i64 and Response.status(r0) != Status.rangeNotSatisfiable())
                Response.withHeader("Last-Modified", formatHttpDate(mtimeMs), r0)
            else
                r0
        };

        let r1 = if (etagEnabled) Response.withHeader("ETag", etagVal, baseRes) else baseRes;
        match cacheControl(cfg) {
            case Some(cc) => Response.withHeader("Cache-Control", cc, r1)
            case None     => r1
        }
    }

    def resolveSafeDiskFile(rootDir: String, cfg: Config, cleanRel: String): Option[(Path, String)] \ IO =
        match SafeFs.canonicalDir(rootDir) {
            case None => None
            case Some(root) =>
                def tryRel(rel: String): Option[(Path, String)] \ IO =
                    SafeFs.resolveReadableUnder(root, rel) |> Option.map(real -> (real, rel));
                if (String.isEmpty(cleanRel)) {
                    Option.flatMap(tryRel, indexFile(cfg))
                } else {
                    match tryRel(cleanRel) {
                        case Some(hit) => Some(hit)
                        case None      => Option.flatMap(idx -> tryRel("${cleanRel}/${idx}"), indexFile(cfg))
                    }
                }
        }

    ///
    /// Mounts static asset serving under `urlPrefix` (e.g. `"/static"` or `"/"`).
    ///
    /// Registers `GET <urlPrefix>` and `GET <urlPrefix>/*path` (with automatic `HEAD`
    /// fallback from `Weft.Router`).
    ///
    pub def routes(urlPrefix: String, cfg: Config): Router[{Req, HttpError, StaticStore}] = {
        let base = Url.normalizePath(urlPrefix);
        let wild = Url.joinPaths(base, "*path");
        Router.empty()
            |> Router.get(base, () -> servePath(cfg, ""))
            |> Router.get(wild, serve(cfg))
    }

    ///
    /// Route handler reading the matched `*path` wildcard parameter (or `""`) and serving
    /// the corresponding static file from `StaticStore`.
    ///
    pub def serve(cfg: Config): Handler[{Req, HttpError, StaticStore}] = () -> {
        let rawRel = Option.getWithDefault("", Req.param("path"));
        servePath(cfg, rawRel)
    }

    ///
    /// Serves a relative static asset path with traversal protection, MIME detection,
    /// `Cache-Control`, `Last-Modified`, and `ETag` / `If-None-Match` (`304 Not Modified`) support.
    ///
    pub def servePath(cfg: Config, rawRelPath: String): Response \ {Req, HttpError, StaticStore} = {
        let cleanRel = sanitizePath(enableDotfiles(cfg), rawRelPath)
            |> HttpError.orNotFound("Static file not found");
        let fileOpt = resolveFile(cfg, cleanRel);
        let file = fileOpt |> HttpError.orNotFound("Static file not found");

        let fullData = fileData(file);
        let totalLen = Int32.toInt64(Vector.length(fullData));
        let ct = fileContentType(file);
        serveResolvedAsset(
            cfg,
            totalLen,
            fileLastModifiedMs(file),
            fileEtag(file),
            () -> Response.bytes(ct, fullData),
            (startIdx, endIdx) -> Response.bytes(ct, ByteRange.slice(startIdx, endIdx, fullData))
        )
    }

    ///
    /// Sanitizes a relative request path. Rejects null bytes, backslashes, `.` / `..` segments,
    /// and dotfiles (segments beginning with `.`) unless `allowDotfiles` is `true`.
    ///
    pub def sanitizePath(allowDotfiles: Bool, rawPath: String): Option[String] =
        SafeFs.sanitizeRelPath(allowDotfiles, rawPath)

    ///
    /// Checks whether an `If-None-Match` header matches `etag` (supports `*`, comma-separated
    /// lists, and weak `W/` validators).
    ///
    pub def etagMatches(ifNoneMatchHeader: String, etag: String): Bool = {
        let target = stripWeakPrefix(String.trim(etag));
        String.splitOn({substr = ","}, ifNoneMatchHeader)
            |> List.exists(raw -> {
                let candidate = String.trim(raw);
                candidate == "*" or stripWeakPrefix(candidate) == target
            })
    }

    // --- Internal Helpers ---

    def resolveFile(cfg: Config, cleanRel: String): Option[File] \ StaticStore =
        if (String.isEmpty(cleanRel)) {
            match indexFile(cfg) {
                case Some(idx) => StaticStore.readFile(idx)
                case None      => None
            }
        } else {
            match StaticStore.readFile(cleanRel) {
                case Some(f) => Some(f)
                case None =>
                    match indexFile(cfg) {
                        case Some(idx) => StaticStore.readFile("${cleanRel}/${idx}")
                        case None      => None
                    }
            }
        }

    def stripWeakPrefix(s: String): String =
        match String.stripPrefix({substr = "W/"}, s) {
            case Some(rest) => rest
            case None       => s
        }

    def formatHttpDate(epochMillis: Int64): String =
        unsafe IO {
            let instant = Instant.ofEpochMilli(epochMillis);
            let fmt = DateTimeFormatter.RFC_1123_DATE_TIME;
            fmt.format(instant.atOffset(ZoneOffset.UTC))
        }

}
