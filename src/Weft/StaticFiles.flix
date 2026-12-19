pub mod Weft.StaticFiles {
    use Weft.ByteRange
    use Weft.Handler
    use Weft.HttpError
    use Weft.Mime
    use Weft.Req
    use Weft.Response
    use Weft.Router
    use Weft.StaticConfig
    use Weft.StaticFile
    use Weft.StaticStore
    use Weft.Status
    use Weft.StreamWriter
    use Weft.Url

    import java.lang.Exception
    import java.nio.ByteBuffer
    import java.nio.channels.FileChannel
    import java.nio.file.Files
    import java.nio.file.LinkOption
    import java.nio.file.OpenOption
    import java.nio.file.Path
    import java.nio.file.Paths
    import java.nio.file.StandardOpenOption
    import java.time.Instant
    import java.time.ZoneOffset
    import java.time.format.DateTimeFormatter

    ///
    /// Mounts streaming filesystem static asset serving under `urlPrefix` backed by `rootDir`.
    ///
    /// Unlike `StaticFiles.routes` (which materializes `StaticFile` bytes via `StaticStore`),
    /// `routesFromDir` uses `FileChannel` to stream files and HTTP `Range` byte slices directly
    /// to the socket in 16 KiB chunks with O(1) heap usage—safe for large media/downloads.
    ///
    pub def routesFromDir(urlPrefix: String, rootDir: String, cfg: StaticConfig): Router[{Req, HttpError, IO}] = {
        let base = Url.normalizePath(urlPrefix);
        let wild = Url.joinPaths(base, "*path");
        Router.empty()
            |> Router.get(base, () -> serveFileStream(cfg, rootDir, ""))
            |> Router.get(wild, serveFromDir(rootDir, cfg))
    }

    ///
    /// Route handler streaming the matched `*path` wildcard file directly from `rootDir`.
    ///
    pub def serveFromDir(rootDir: String, cfg: StaticConfig): Handler[{Req, HttpError, IO}] = () -> {
        let rawRel = Option.getWithDefault("", Req.param("path"));
        serveFileStream(cfg, rootDir, rawRel)
    }

    ///
    /// Streams a file from `rootDir` at `rawRelPath` with traversal/symlink/dotfile protection,
    /// metadata-only weak `ETag` (`304 Not Modified` reads 0 bytes), `Last-Modified`,
    /// `Cache-Control`, and true seek-based `FileChannel` `Range` (`206` / `416`) streaming.
    ///
    pub def serveFileStream(cfg: StaticConfig, rootDir: String, rawRelPath: String): Response \ {Req, HttpError, IO} = {
        let cleanRel = sanitizePath(StaticConfig.enableDotfiles(cfg), rawRelPath)
            |> HttpError.orNotFound("Global file not found");
        let (realPath, matchedRel) = resolveSafeDiskFile(rootDir, cfg, cleanRel)
            |> HttpError.orNotFound("Global file not found");
        let (fileSize, mtimeMs) = try {
            region rc {
                let linkOpts: Array[LinkOption, rc] = Array#{} @ rc;
                (Files.size(realPath), Files.getLastModifiedTime(realPath, linkOpts).toMillis())
            }
        } catch {
            case _: Exception => HttpError.notFound("Global file not found")
        };

        let etagEnabled = StaticConfig.enableEtag(cfg);
        let etagVal = "W/\"${fileSize}-${mtimeMs}\"";
        let isNotModified = if (etagEnabled) {
            match Req.header("If-None-Match") {
                case Some(inm) => etagMatches(inm, etagVal)
                case None      => false
            }
        } else {
            false
        };

        let baseRes = if (isNotModified) {
            Response.notModified()
        } else {
            let ct = Mime.fromPath(matchedRel);
            let totalLenInt = if (fileSize > Int32.toInt64(2147483647)) 2147483647 else Int64.clampToInt32(min = 0, max = 2147483647, fileSize);
            let r0 = match Req.header("Range") {
                case Some(rangeHdr) =>
                    match ByteRange.parse(rangeHdr, totalLenInt) {
                        case ByteRange.Satisfiable(startIdx, endIdx) =>
                            let startPos = Int32.toInt64(startIdx);
                            let sliceLen = Int32.toInt64(endIdx - startIdx + 1);
                            Response.stream(ct, w -> streamFileSlice(realPath, startPos, sliceLen, w))
                                |> Response.withStatus(Status.partialContent())
                                |> Response.withHeader("Content-Length", "${sliceLen}")
                                |> Response.withHeader("Content-Range", "bytes ${startPos}-${Int32.toInt64(endIdx)}/${fileSize}")
                                |> Response.withHeader("Accept-Ranges", "bytes")
                        case ByteRange.Unsatisfiable =>
                            Response.makeBody(Status.rangeNotSatisfiable(), Weft.Headers.empty(), Weft.Body.empty())
                                |> Response.withHeader("Content-Range", "bytes */${fileSize}")
                                |> Response.withHeader("Accept-Ranges", "bytes")
                        case ByteRange.Ignored =>
                            Response.stream(ct, w -> streamFileSlice(realPath, 0i64, fileSize, w))
                                |> Response.withHeader("Content-Length", "${fileSize}")
                                |> Response.withHeader("Accept-Ranges", "bytes")
                    }
                case None =>
                    Response.stream(ct, w -> streamFileSlice(realPath, 0i64, fileSize, w))
                        |> Response.withHeader("Content-Length", "${fileSize}")
                        |> Response.withHeader("Accept-Ranges", "bytes")
            };
            if (mtimeMs > 0i64 and Response.status(r0) != Status.rangeNotSatisfiable())
                Response.withHeader("Last-Modified", formatHttpDate(mtimeMs), r0)
            else
                r0
        };

        let r1 = if (etagEnabled) Response.withHeader("ETag", etagVal, baseRes) else baseRes;
        match StaticConfig.cacheControl(cfg) {
            case Some(cc) => Response.withHeader("Cache-Control", cc, r1)
            case None     => r1
        }
    }

    def resolveSafeDiskFile(rootDir: String, cfg: StaticConfig, cleanRel: String): Option[(Path, String)] \ IO =
        region rc {
            let emptyParts: Array[String, rc] = Array#{} @ rc;
            let linkOpts: Array[LinkOption, rc] = Array#{} @ rc;
            let rootOpt = try {
                let p = Paths.get(rootDir, emptyParts).toAbsolutePath().normalize();
                if (Files.isDirectory(p, linkOpts)) Some(p.toRealPath(linkOpts)) else None
            } catch {
                case _: Exception => None
            };
            def tryRel(root: Path, rel: String): Option[(Path, String)] \ IO =
                if (String.isEmpty(rel))
                    None
                else
                    try {
                        let cand = root.resolve(rel).normalize();
                        if (not cand.startsWith(root) or not Files.isRegularFile(cand, linkOpts))
                            None
                        else {
                            let real = cand.toRealPath(linkOpts);
                            if (real.startsWith(root) and Files.isReadable(real))
                                Some((real, rel))
                            else
                                None
                        }
                    } catch {
                        case _: Exception => None
                    };
            match rootOpt {
                case None => None
                case Some(root) =>
                    if (String.isEmpty(cleanRel)) {
                        match StaticConfig.indexFile(cfg) {
                            case Some(idx) => tryRel(root, idx)
                            case None      => None
                        }
                    } else {
                        match tryRel(root, cleanRel) {
                            case Some(hit) => Some(hit)
                            case None =>
                                match StaticConfig.indexFile(cfg) {
                                    case Some(idx) => tryRel(root, "${cleanRel}/${idx}")
                                    case None      => None
                                }
                        }
                    }
            }
        }

    def streamFileSlice(filePath: Path, startOffset: Int64, length: Int64, writer: StreamWriter): Unit \ IO = {
        if (length <= 0i64)
            ()
        else {
            region rc {
                let opts: Array[OpenOption, rc] = Array#{checked_cast(StandardOpenOption.READ)} @ rc;
                let ch = FileChannel.open(filePath, opts);
                try {
                    let _ = ch.position(startOffset);
                    let chunkBuf: Array[Int8, rc] = Array.repeat(rc, 16384, 0i8);
                    let bb = ByteBuffer.wrap(chunkBuf);
                    def loop(remaining: Int64): Unit \ {Read[rc], IO} =
                        if (remaining <= 0i64)
                            ()
                        else {
                            let toRead = if (remaining > 16384i64) 16384 else Int64.clampToInt32(min = 1, max = 16384, remaining);
                            let _ = bb.clear();
                            let _ = bb.limit(toRead);
                            let n = ch.read(bb);
                            if (n <= 0)
                                ()
                            else {
                                let slice = Vector.slice({start = 0}, {end = n}, Array.toVector(chunkBuf));
                                StreamWriter.writeBytes(slice, writer);
                                loop(remaining - Int32.toInt64(n))
                            }
                        };
                    loop(length);
                    ch.close()
                } catch {
                    case ex: Exception =>
                        try { ch.close() } catch { case _: Exception => () };
                        throw ex
                }
            }
        }
    }

    ///
    /// Mounts static asset serving under `urlPrefix` (e.g. `"/static"` or `"/"`).
    ///
    /// Registers `GET <urlPrefix>` and `GET <urlPrefix>/*path` (with automatic `HEAD`
    /// fallback from `Weft.Router`).
    ///
    pub def routes(urlPrefix: String, cfg: StaticConfig): Router[{Req, HttpError, StaticStore}] = {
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
    pub def serve(cfg: StaticConfig): Handler[{Req, HttpError, StaticStore}] = () -> {
        let rawRel = Option.getWithDefault("", Req.param("path"));
        servePath(cfg, rawRel)
    }

    ///
    /// Serves a relative static asset path with traversal protection, MIME detection,
    /// `Cache-Control`, `Last-Modified`, and `ETag` / `If-None-Match` (`304 Not Modified`) support.
    ///
    pub def servePath(cfg: StaticConfig, rawRelPath: String): Response \ {Req, HttpError, StaticStore} = {
        let cleanRel = sanitizePath(StaticConfig.enableDotfiles(cfg), rawRelPath)
            |> HttpError.orNotFound("Global file not found");
        let fileOpt = resolveFile(cfg, cleanRel);
        let file = fileOpt |> HttpError.orNotFound("Global file not found");

        let etagEnabled = StaticConfig.enableEtag(cfg);
        let etagVal = StaticFile.etag(file);

        let isNotModified = if (etagEnabled) {
            match Req.header("If-None-Match") {
                case Some(inm) => etagMatches(inm, etagVal)
                case None      => false
            }
        } else {
            false
        };

        let baseRes = if (isNotModified) {
            Response.notModified()
        } else {
            let fullData = StaticFile.data(file);
            let totalLen = Vector.length(fullData);
            let ct = StaticFile.contentType(file);
            let r0 = match Req.header("Range") {
                case Some(rangeHdr) =>
                    match ByteRange.parse(rangeHdr, totalLen) {
                        case ByteRange.Satisfiable(startIdx, endIdx) =>
                            Response.bytes(ct, ByteRange.slice(startIdx, endIdx, fullData))
                                |> Response.withStatus(Status.partialContent())
                                |> Response.withHeader("Content-Range", ByteRange.contentRange(startIdx, endIdx, totalLen))
                                |> Response.withHeader("Accept-Ranges", "bytes")
                        case ByteRange.Unsatisfiable =>
                            Response.makeBody(Status.rangeNotSatisfiable(), Weft.Headers.empty(), Weft.Body.empty())
                                |> Response.withHeader("Content-Range", ByteRange.unsatisfiableRange(totalLen))
                                |> Response.withHeader("Accept-Ranges", "bytes")
                        case ByteRange.Ignored =>
                            Response.bytes(ct, fullData)
                                |> Response.withHeader("Accept-Ranges", "bytes")
                    }
                case None =>
                    Response.bytes(ct, fullData)
                        |> Response.withHeader("Accept-Ranges", "bytes")
            };
            let mtime = StaticFile.lastModifiedMs(file);
            if (mtime > 0i64 and Response.status(r0) != Status.rangeNotSatisfiable())
                Response.withHeader("Last-Modified", formatHttpDate(mtime), r0)
            else
                r0
        };

        let r1 = if (etagEnabled) Response.withHeader("ETag", etagVal, baseRes) else baseRes;
        match StaticConfig.cacheControl(cfg) {
            case Some(cc) => Response.withHeader("Cache-Control", cc, r1)
            case None     => r1
        }
    }

    ///
    /// Sanitizes a relative request path. Rejects null bytes, backslashes, `.` / `..` segments,
    /// and dotfiles (segments beginning with `.`) unless `enableDotfiles` is `true`.
    ///
    pub def sanitizePath(enableDotfiles: Bool, rawPath: String): Option[String] = {
        if (String.contains({substr = "\\"}, rawPath) or String.contains({substr = "\u0000"}, rawPath))
            None
        else {
            let segs = String.splitOn({substr = "/"}, rawPath)
                |> List.filter(s -> not String.isEmpty(s));
            let valid = List.forAll(seg ->
                seg != "." and
                seg != ".." and
                (enableDotfiles or not String.startsWith({prefix = "."}, seg)),
                segs
            );
            if (valid)
                Some(String.intercalate("/", segs))
            else
                None
        }
    }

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

    def resolveFile(cfg: StaticConfig, cleanRel: String): Option[StaticFile] \ StaticStore =
        if (String.isEmpty(cleanRel)) {
            match StaticConfig.indexFile(cfg) {
                case Some(idx) => StaticStore.readFile(idx)
                case None      => None
            }
        } else {
            match StaticStore.readFile(cleanRel) {
                case Some(f) => Some(f)
                case None =>
                    match StaticConfig.indexFile(cfg) {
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
