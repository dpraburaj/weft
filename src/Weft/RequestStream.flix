pub mod Weft.RequestStream {
    use Weft.HttpError
    use Weft.Internal.SafeFs
    use Weft.RequestStream
    use Weft.Status
    use Weft.Storage
    use Weft.StorageError
    use Weft.StorageError.Kind
    use Weft.StreamWriter

    import java.util.Objects
    import java.io.FileOutputStream
    import java.io.InputStream
    import java.lang.Exception
    import java.lang.Throwable

    ///
    /// Algebraic effect for streaming incoming HTTP request bodies in fixed-size chunks
    /// without buffering the entire payload into heap memory.
    ///
    /// Returns stream/limit errors as `Result[(Status, String), Option[Vector[Int8]]]` at
    /// the call site so callers (like `copyToLocalFile`) can run cleanup lexically before
    /// raising `HttpError`, and `runFromInputStream` stays completely free of `HttpError`.
    ///
    pub eff RequestStream {
        def readChunkResult(maxBytes: Int32): Result[(Status, String), Option[Vector[Int8]]]
    }

    ///
    /// Reads the next chunk of up to `maxBytes` bytes, raising `HttpError` on read/size errors.
    ///
    pub def readChunk(maxBytes: Int32): Option[Vector[Int8]] \ {RequestStream, HttpError} =
        match RequestStream.readChunkResult(maxBytes) {
            case Ok(opt)        => opt
            case Err((st, msg)) => HttpError.raise(st, msg)
        }

    // --- Ergonomic Streaming Consumers ---

    ///
    /// Consumes the entire request stream in chunks of at most `chunkSize` bytes, invoking
    /// `onChunk` for each non-empty chunk and returning the total number of bytes consumed.
    ///
    pub def forEachChunk(chunkSize: Int32, onChunk: Vector[Int8] -> Unit \ ef): Int64 \ ef + {RequestStream, HttpError} = {
        let safeSize = Int32.max(1, chunkSize);
        def loop(total: Int64): Int64 \ ef + {RequestStream, HttpError} =
            match readChunk(safeSize) {
                case None => total
                case Some(chunk) =>
                    let len = Vector.length(chunk);
                    if (len > 0) onChunk(chunk) else ();
                    loop(total + Int32.toInt64(len))
            };
        loop(0i64)
    }

    ///
    /// Copies the entire request stream directly into a `StreamWriter` in `chunkSize` chunks.
    ///
    pub def copyToWriter(chunkSize: Int32, writer: StreamWriter): Int64 \ {RequestStream, HttpError, IO} =
        forEachChunk(chunkSize, chunk -> StreamWriter.writeBytes(chunk, writer))

    ///
    /// Collects the request stream into memory up to `maxBytes` (raising `413 Payload Too Large`
    /// via `HttpError` if exceeded).
    ///
    pub def collectBytes(maxBytes: Int32): Vector[Int8] \ {RequestStream, HttpError} = {
        let safeMax = Int32.max(0, maxBytes);
        def loop(total: Int32, chunks: List[Vector[Int8]]): List[Vector[Int8]] \ {RequestStream, HttpError} =
            match readChunk(16384) {
                case None => List.reverse(chunks)
                case Some(chunk) =>
                    let nextTotal = total + Vector.length(chunk);
                    if (safeMax > 0 and nextTotal > safeMax)
                        HttpError.payloadTooLarge("Streaming request body exceeds limit of ${safeMax} bytes")
                    else
                        loop(nextTotal, chunk :: chunks)
            };
        Vector.flatten(List.toVector(loop(0, Nil)))
    }

    ///
    /// Streams the incoming HTTP request body directly to disk at `relPath` inside `rootDir`
    /// using bounded 16 KiB chunks and atomic temp-file replacement — guaranteeing temp file
    /// cleanup on size-limit breach, stream failure, or `Throwable`.
    ///
    pub def copyToLocalFile(
        rootDir: String,
        relPath: String,
        maxBytes: Int64
    ): Int64 \ {RequestStream, StorageError, HttpError, IO} = {
        let cleanRel = match Storage.sanitizePath(relPath) {
            case Ok(c)    => c
            case Err(msg) => StorageError.raise(Kind.InvalidPath, msg)
        };
        let (_, target) = match SafeFs.prepareWriteTarget(rootDir, cleanRel) {
            case Ok(pair) => pair
            case Err(msg) => StorageError.raise(Kind.InvalidPath, msg)
        };
        let parent = target.getParent();
        let tmpPath = SafeFs.makeTempSibling(parent, "weft-upload");
        let fos = try {
            new FileOutputStream(tmpPath.toFile())
        } catch {
            case ex: Exception =>
                let raw = ex.getMessage();
                StorageError.raise(Kind.IoError, "Failed opening upload temp file: ${if (Objects.isNull(raw)) "IO error" else raw}")
        };
        def closeAndCleanup(): Unit \ IO = {
            try { fos.close() } catch { case _: Throwable => () };
            SafeFs.safeDelete(tmpPath)
        };
        def streamLoop(written: Int64): Result[Result[String, (Status, String)], Int64] \ {RequestStream, IO} =
            match RequestStream.readChunkResult(16384) {
                case Err((st, msg)) => Err(Ok((st, msg)))
                case Ok(None)       => Ok(written)
                case Ok(Some(chunk)) =>
                    let nextWritten = written + Int32.toInt64(Vector.length(chunk));
                    if (maxBytes > 0i64 and nextWritten > maxBytes)
                        Err(Ok((Status.payloadTooLarge(), "Upload exceeds maximum allowed size of ${maxBytes} bytes")))
                    else {
                        let wRes = try {
                            SafeFs.writeVectorToStream(chunk, fos);
                            Ok(())
                        } catch {
                            case ex: Exception =>
                                let raw = ex.getMessage();
                                Err("Write error: ${if (Objects.isNull(raw)) "IO error" else raw}")
                        };
                        match wRes {
                            case Ok(())   => streamLoop(nextWritten)
                            case Err(msg) => Err(Err(msg))
                        }
                    }
            };
        let loopRes = try {
            streamLoop(0i64)
        } catch {
            case ex: Throwable =>
                closeAndCleanup();
                throw ex
        };
        match loopRes {
            case Err(Ok((st, msg))) =>
                closeAndCleanup();
                HttpError.raise(st, msg)
            case Err(Err(msg)) =>
                closeAndCleanup();
                StorageError.raise(Kind.IoError, msg)
            case Ok(totalBytes) =>
                let flushRes = try {
                    fos.flush();
                    fos.close();
                    SafeFs.atomicReplace(tmpPath, target)
                } catch {
                    case ex: Exception =>
                        closeAndCleanup();
                        let raw = ex.getMessage();
                        Err(if (Objects.isNull(raw)) "Failed to commit upload" else raw)
                };
                match flushRes {
                    case Ok(())   => totalBytes
                    case Err(msg) => StorageError.raise(Kind.IoError, msg)
                }
        }
    }

    // --- 1. Pure Region-Scoped Handlers (Zero IO!) ---

    pub def runFromBytes(data: Vector[Int8], f: Unit -> a \ ef): a \ (ef - RequestStream) =
        region rc {
            let offsetRef = Ref.fresh(rc, 0);
            let totalLen = Vector.length(data);
            run {
                f()
            } with handler RequestStream {
                def readChunkResult(maxBytes, k) = {
                    let pos = Ref.get(offsetRef);
                    if (pos >= totalLen)
                        k(Ok(None))
                    else {
                        let take = Int32.min(Int32.max(1, maxBytes), totalLen - pos);
                        let slice = Vector.slice({start = pos}, {end = pos + take}, data);
                        Ref.put(pos + take, offsetRef);
                        k(Ok(Some(slice)))
                    }
                }
            }
        }

    pub def runEmpty(f: Unit -> a \ ef): a \ (ef - RequestStream) =
        runFromBytes(Vector.empty(), f)

    // --- 2. Production `java.io.InputStream` Handler ---

    pub def runFromInputStream(
        stream: InputStream,
        maxBytes: Int64,
        f: Unit -> a \ ef
    ): a \ (ef - RequestStream) + IO =
        region rc {
            let totalReadRef = Ref.fresh(rc, 0i64);
            let eofRef = Ref.fresh(rc, false);
            run {
                f()
            } with handler RequestStream {
                def readChunkResult(reqSize, k) = {
                    let res = if (Ref.get(eofRef))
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
                                    let chunk = if (n == bufSize) Array.toVector(buf)
                                                else Array.toVector(Array.slice(rc, start = 0, end = n, buf));
                                    Ok(Some(chunk))
                                }
                        }
                    };
                    k(res)
                }
            }
        }

}
