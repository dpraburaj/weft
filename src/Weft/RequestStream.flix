pub mod Weft.RequestStream {
    use Weft.HttpError
    use Weft.RequestStream
    use Weft.Status
    use Weft.Storage
    use Weft.StorageError
    use Weft.StorageErrorKind
    use Weft.StreamWriter

    import java.util.Objects
    import java.io.ByteArrayOutputStream
    import java.io.FileOutputStream
    import java.io.InputStream
    import java.lang.Exception
    import java.lang.Throwable
    import java.nio.file.Files
    import java.nio.file.LinkOption
    import java.nio.file.Path
    import java.nio.file.Paths
    import java.nio.file.StandardCopyOption

    ///
    /// Algebraic effect for streaming incoming HTTP request bodies in fixed-size chunks
    /// without buffering the entire payload into heap memory.
    ///
    /// - In tests: handle 100% purely with `RequestStream.runFromBytes` or `RequestStream.runEmpty`.
    /// - In production: wired by `Server.startStreaming` directly over Undertow's `InputStream`
    ///   (or manually with `RequestStream.runFromInputStream`).
    ///
    pub eff RequestStream {
        ///
        /// Reads the next chunk of up to `maxBytes` bytes, returning `None` at EOF.
        ///
        def readChunk(maxBytes: Int32): Option[Vector[Int8]]

        ///
        /// Reads the next chunk, returning stream/limit errors as `Result[(Status, String), ...]`
        /// directly to the call site so callers (like `copyToLocalFile`) can reliably run cleanup
        /// before raising `HttpError`.
        ///
        def readChunkResult(maxBytes: Int32): Result[(Status, String), Option[Vector[Int8]]]
    }

    // --- Ergonomic Streaming Consumers ---

    ///
    /// Consumes the entire request stream in chunks of at most `chunkSize` bytes, invoking
    /// `onChunk` for each non-empty chunk and returning the total number of bytes consumed.
    ///
    pub def forEachChunk(chunkSize: Int32, onChunk: Vector[Int8] -> Unit \ ef): Int64 \ ef + RequestStream = {
        let safeSize = Int32.max(1, chunkSize);
        def loop(total: Int64): Int64 \ ef + RequestStream =
            match RequestStream.readChunk(safeSize) {
                case None => total
                case Some(chunk) =>
                    let len = Vector.length(chunk);
                    if (len > 0) onChunk(chunk) else ();
                    loop(total + Int32.toInt64(len))
            };
        loop(0i64)
    }

    ///
    /// Copies the entire request stream directly into a `StreamWriter` in `chunkSize` chunks,
    /// returning the total number of bytes copied.
    ///
    pub def copyToWriter(chunkSize: Int32, writer: StreamWriter): Int64 \ {RequestStream, IO} =
        forEachChunk(chunkSize, chunk -> StreamWriter.writeBytes(chunk, writer))

    ///
    /// Collects the request stream into memory up to `maxBytes` (raising `413 Payload Too Large`
    /// via `HttpError` if exceeded). Useful for routes that occasionally need buffered bytes.
    ///
    pub def collectBytes(maxBytes: Int32): Vector[Int8] \ {RequestStream, HttpError} = {
        let safeMax = Int32.max(0, maxBytes);
        def loop(total: Int32, chunks: List[Vector[Int8]]): List[Vector[Int8]] \ {RequestStream, HttpError} =
            match RequestStream.readChunkResult(16384) {
                case Err((st, msg)) => HttpError.raise(st, msg)
                case Ok(None) => List.reverse(chunks)
                case Ok(Some(chunk)) =>
                    let nextTotal = total + Vector.length(chunk);
                    if (safeMax > 0 and nextTotal > safeMax)
                        HttpError.payloadTooLarge("Streaming request body exceeds limit of ${safeMax} bytes")
                    else
                        loop(nextTotal, chunk :: chunks)
            };
        let ordered = loop(0, Nil);
        let totalLen = List.foldLeft((acc, v) -> acc + Vector.length(v), 0, ordered);
        region rc {
            let arr = Array.repeat(rc, totalLen, 0i8);
            def copyAll(offset: Int32, xs: List[Vector[Int8]]): Unit \ Write[rc] = match xs {
                case Nil => ()
                case v :: rest =>
                    let vLen = Vector.length(v);
                    def copyVec(i: Int32): Unit \ Write[rc] =
                        if (i >= vLen) ()
                        else {
                            Array.put(Vector.get(i, v), offset + i, arr);
                            copyVec(i + 1)
                        };
                    copyVec(0);
                    copyAll(offset + vLen, rest)
            };
            copyAll(0, ordered);
            Array.toVector(arr)
        }
    }

    enum CopyFail {
        case Http(Status, String)
        case Io(String)
    }

    ///
    /// Streams an incoming request body directly to a local file inside `rootDir` at `relPath`
    /// with path-traversal protection, symlink-escape checks, a `maxBytes` cap (`<= 0` disables),
    /// and atomic temp-file rename on completion. Never buffers the full upload in heap RAM.
    ///
    pub def copyToLocalFile(
        rootDir: String,
        relPath: String,
        maxBytes: Int64
    ): Int64 \ {RequestStream, StorageError, HttpError, IO} = {
        let cleanRel = match Storage.sanitizePath(relPath) {
            case Ok(p)    => p
            case Err(msg) => StorageError.raise(StorageErrorKind.InvalidPath, msg)
        };
        let rootReal: Path = region rc {
            let emptyParts: Array[String, rc] = Array#{} @ rc;
            let linkOpts: Array[LinkOption, rc] = Array#{} @ rc;
            try {
                let rootPath = Paths.get(rootDir, emptyParts).toAbsolutePath().normalize();
                let _ = Files.createDirectories(rootPath);
                let rp: Path = rootPath.toRealPath(linkOpts);
                rp
            } catch {
                case ex: Exception =>
                    let raw = ex.getMessage();
                    StorageError.raise(StorageErrorKind.IoError, if (Objects.isNull(raw)) "Failed to prepare root dir" else raw)
            }
        };
        let target = rootReal.resolve(cleanRel).normalize();
        if (not target.startsWith(rootReal))
            StorageError.raise(StorageErrorKind.InvalidPath, "Storage path escapes root directory: '${relPath}'")
        else {
            let parent = target.getParent();
            let _: Unit = region rc {
                let linkOpts: Array[LinkOption, rc] = Array#{} @ rc;
                try {
                    if (not Objects.isNull(parent)) {
                        let _ = Files.createDirectories(parent);
                        let realParent = parent.toRealPath(linkOpts);
                        if (not realParent.startsWith(rootReal))
                            StorageError.raise(StorageErrorKind.InvalidPath, "Parent directory escapes storage root")
                        else ()
                    } else ()
                } catch {
                    case ex: Exception =>
                        let raw = ex.getMessage();
                        StorageError.raise(StorageErrorKind.IoError, if (Objects.isNull(raw)) "Failed to create parent dirs" else raw)
                }
            };
            let tmpPath = try {
                Files.createTempFile(parent, ".weft-upload-", ".tmp")
            } catch {
                case ex: Exception =>
                    let raw = ex.getMessage();
                    StorageError.raise(StorageErrorKind.IoError, if (Objects.isNull(raw)) "Failed to create temp upload file" else raw)
            };
            let out = try {
                new FileOutputStream(tmpPath.toFile())
            } catch {
                case ex: Exception =>
                    try { let _ = Files.deleteIfExists(tmpPath); () } catch { case _: Throwable => () };
                    let raw = ex.getMessage();
                    StorageError.raise(StorageErrorKind.IoError, if (Objects.isNull(raw)) "Failed to open temp upload file" else raw)
                case ex: Throwable =>
                    try { let _ = Files.deleteIfExists(tmpPath); () } catch { case _: Throwable => () };
                    throw ex
            };

            def cleanupTmp(): Unit \ IO = {
                try { out.close() } catch { case _: Throwable => () };
                try { let _ = Files.deleteIfExists(tmpPath); () } catch { case _: Throwable => () }
            };

            def writeLoop(written: Int64): Result[CopyFail, Int64] \ {RequestStream, IO} =
                match RequestStream.readChunkResult(16384) {
                    case Err((st, msg)) => Err(CopyFail.Http(st, msg))
                    case Ok(None) => Ok(written)
                    case Ok(Some(chunk)) =>
                        let n = Int32.toInt64(Vector.length(chunk));
                        let nextTotal = written + n;
                        if (maxBytes > 0i64 and nextTotal > maxBytes)
                            Err(CopyFail.Http(Status.payloadTooLarge(), "Streaming upload exceeds maximum allowed size of ${maxBytes} bytes"))
                        else {
                            try {
                                region rc {
                                    out.write(Vector.toArray(rc, chunk))
                                };
                                writeLoop(nextTotal)
                            } catch {
                                case ex: Exception =>
                                    let raw = ex.getMessage();
                                    Err(CopyFail.Io(if (Objects.isNull(raw)) "Write failed" else raw))
                            }
                        }
                };

            run {
                try {
                    match writeLoop(0i64) {
                        case Err(CopyFail.Http(st, msg)) =>
                            cleanupTmp();
                            HttpError.raise(st, msg)
                        case Err(CopyFail.Io(ioMsg)) =>
                            cleanupTmp();
                            StorageError.raise(StorageErrorKind.IoError, "Failed to write streamed upload: ${ioMsg}")
                        case Ok(totalBytes) =>
                            try {
                                out.flush();
                                out.close();
                                region rc {
                                    let moveOpts: Array[StandardCopyOption, rc] = Array#{StandardCopyOption.REPLACE_EXISTING} @ rc;
                                    let _ = Files.move(tmpPath, target, moveOpts);
                                    ()
                                };
                                totalBytes
                            } catch {
                                case ex: Exception =>
                                    cleanupTmp();
                                    let raw = ex.getMessage();
                                    StorageError.raise(StorageErrorKind.IoError, if (Objects.isNull(raw)) "Failed to finalize upload" else raw)
                            }
                    }
                } catch {
                    case ex: Throwable =>
                        cleanupTmp();
                        rethrow(ex)
                }
            } with handler HttpError {
                def raise(st, msg, _k) = {
                    cleanupTmp();
                    HttpError.raise(st, msg)
                }
            } with handler StorageError {
                def raise(kind, msg, _k) = {
                    cleanupTmp();
                    StorageError.raise(kind, msg)
                }
            }
        }
    }

    def rethrow(ex: Throwable): a =
        unsafe IO { throw ex }

    // --- 1. Pure Region-Scoped Handlers (Zero IO!) ---

    ///
    /// 100% pure `RequestStream` handler streaming chunks from an in-memory `Vector[Int8]`.
    /// Ideal for zero-IO unit tests of streaming upload handlers!
    ///
    pub def runFromBytes(data: Vector[Int8], f: Unit -> a \ ef): a \ (ef - RequestStream) =
        region rc {
            let offsetRef = Ref.fresh(rc, 0);
            let totalLen = Vector.length(data);
            def nextChunk(maxBytes: Int32): Option[Vector[Int8]] \ {Read[rc], Write[rc]} = {
                let pos = Ref.get(offsetRef);
                if (pos >= totalLen)
                    None
                else {
                    let take = Int32.min(Int32.max(1, maxBytes), totalLen - pos);
                    let slice = Vector.slice({start = pos}, {end = pos + take}, data);
                    Ref.put(pos + take, offsetRef);
                    Some(slice)
                }
            };
            run {
                f()
            } with handler RequestStream {
                def readChunk(maxBytes, k)       = k(nextChunk(maxBytes))
                def readChunkResult(maxBytes, k) = k(Ok(nextChunk(maxBytes)))
            }
        }

    ///
    /// 100% pure empty `RequestStream` handler (immediately returns EOF).
    ///
    pub def runEmpty(f: Unit -> a \ ef): a \ (ef - RequestStream) =
        runFromBytes(Vector.empty(), f)

    // --- 2. Production `java.io.InputStream` Handler ---

    ///
    /// Production `RequestStream` handler reading directly from a `java.io.InputStream`
    /// in bounded chunks, raising `413 Payload Too Large` via `HttpError` if the total
    /// bytes read exceeds `maxBytes` (`<= 0` disables the limit).
    ///
    pub def runFromInputStream(
        stream: InputStream,
        maxBytes: Int64,
        f: Unit -> a \ ef
    ): a \ (ef - RequestStream) + {HttpError, IO} =
        region rc {
            let totalReadRef = Ref.fresh(rc, 0i64);
            let eofRef = Ref.fresh(rc, false);
            def nextInputChunk(reqSize: Int32): Result[(Status, String), Option[Vector[Int8]]] \ {Read[rc], Write[rc], IO} = {
                if (Ref.get(eofRef))
                    Ok(None)
                else {
                    let bufSize = Int32.min(65536, Int32.max(1, reqSize));
                    let buf = Array.repeat(rc, bufSize, 0i8);
                    let readRes = try {
                        Ok(stream.read(buf, 0, bufSize))
                    } catch {
                        case ex: Exception =>
                            let raw = ex.getMessage();
                            Err(if (Objects.isNull(raw)) "Stream read error" else raw)
                    };
                    match readRes {
                        case Err(msg) =>
                            Ref.put(true, eofRef);
                            Err((Status.badRequest(), "Failed reading request body stream: ${msg}"))
                        case Ok(n) if n < 0 =>
                            Ref.put(true, eofRef);
                            Ok(None)
                        case Ok(n) =>
                            let nextTotal = Ref.get(totalReadRef) + Int32.toInt64(n);
                            if (maxBytes > 0i64 and nextTotal > maxBytes) {
                                Ref.put(true, eofRef);
                                Err((Status.payloadTooLarge(), "Request body stream exceeds maximum allowed size of ${maxBytes} bytes"))
                            } else {
                                Ref.put(nextTotal, totalReadRef);
                                let out = new ByteArrayOutputStream(n);
                                out.write(buf, 0, n);
                                let rawBytes = out.toByteArray();
                                Ok(Some(unsafe Read[Global] as IO { Array.toVector(rawBytes) }))
                            }
                    }
                }
            };
            run {
                f()
            } with handler RequestStream {
                def readChunkResult(reqSize, k) =
                    k(nextInputChunk(reqSize))
                def readChunk(reqSize, k) =
                    match nextInputChunk(reqSize) {
                        case Ok(opt)        => k(opt)
                        case Err((st, msg)) => HttpError.raise(st, msg)
                    }
            }
        }

}
