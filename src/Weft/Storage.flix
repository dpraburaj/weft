pub mod Weft.Storage {
    use Time.Clock
    use Weft.Body
    use Weft.InMemoryStorage
    use Weft.Mime
    use Weft.StaticFile
    use Weft.StaticStore
    use Weft.Storage
    use Weft.StorageError
    use Weft.StorageErrorKind
    use Weft.StoredFile
    use Weft.StreamWriter
    use Weft.UploadedFile

    import java.util.Objects
    import java.io.{File => JFile}
    import java.io.FileInputStream
    import java.io.FileOutputStream
    import java.io.InputStream
    import java.lang.Exception
    import java.lang.Throwable
    import java.nio.ByteBuffer
    import java.nio.channels.FileChannel
    import java.nio.file.Files
    import java.nio.file.LinkOption
    import java.nio.file.OpenOption
    import java.nio.file.Path
    import java.nio.file.Paths
    import java.nio.file.StandardCopyOption
    import java.nio.file.StandardOpenOption
    import java.util.concurrent.locks.ReentrantLock

    ///
    /// Algebraic effect for writable object/file storage (inspired by Laravel's `Storage`).
    ///
    /// Backends:
    /// - `Storage.runPure` / `Storage.runPureRecording` (100% pure region-scoped fake disk for tests)
    /// - `Storage.runInMemory` (thread-safe concurrent store for virtual-thread servers)
    /// - `Storage.runLocalDir` (path-traversal-safe local filesystem driver)
    ///
    pub eff Storage {
        def rawPut(path: String, data: Vector[Int8], nowMs: Int64): Result[(StorageErrorKind, String), Unit]
        def rawGet(path: String): Result[(StorageErrorKind, String), Vector[Int8]]
        def rawGetInfo(path: String): Result[(StorageErrorKind, String), StoredFile]
        def rawDelete(path: String): Result[(StorageErrorKind, String), Bool]
        def rawExists(path: String): Bool
        def rawList(prefix: String): Result[(StorageErrorKind, String), List[StoredFile]]
    }

    def unwrapStorage(res: Result[(StorageErrorKind, String), a]): a \ StorageError = match res {
        case Ok(v)            => v
        case Err((kind, msg)) => StorageError.raise(kind, msg)
    }

    // --- Ergonomic Helpers ---

    ///
    /// Stores raw bytes at relative `path`, creating parent directories as needed.
    ///
    pub def put(path: String, data: Vector[Int8]): Unit \ {Storage, StorageError, Clock} =
        unwrapStorage(Storage.rawPut(path, data, Clock.now()))

    ///
    /// Stores a UTF-8 string at relative `path`.
    ///
    pub def putText(path: String, text: String): Unit \ {Storage, StorageError, Clock} =
        put(path, Body.utf8Bytes(text))

    ///
    /// Stores a multipart `UploadedFile` at relative `path`.
    ///
    pub def putUploaded(path: String, file: UploadedFile): Unit \ {Storage, StorageError, Clock} =
        put(path, UploadedFile.data(file))

    ///
    /// Reads raw bytes from `path`, raising `StorageError` (`NotFound` / `InvalidPath`) on failure.
    ///
    pub def get(path: String): Vector[Int8] \ {Storage, StorageError} =
        unwrapStorage(Storage.rawGet(path))

    ///
    /// Reads raw bytes from `path`, returning `None` if missing or invalid.
    ///
    pub def getOpt(path: String): Option[Vector[Int8]] \ Storage =
        match Storage.rawGet(path) {
            case Ok(bs) => Some(bs)
            case Err(_) => None
        }

    ///
    /// Reads UTF-8 text from `path`.
    ///
    pub def getText(path: String): String \ {Storage, StorageError} =
        Body.utf8String(get(path))

    ///
    /// Reads UTF-8 text from `path`, returning `None` if missing or invalid.
    ///
    pub def getTextOpt(path: String): Option[String] \ Storage =
        Option.map(Body.utf8String, getOpt(path))

    ///
    /// Returns metadata (`StoredFile`) for `path`.
    ///
    pub def stat(path: String): StoredFile \ {Storage, StorageError} =
        unwrapStorage(Storage.rawGetInfo(path))

    ///
    /// Deletes `path`, returning `true` if a file existed and was deleted, `false` otherwise.
    ///
    pub def delete(path: String): Bool \ {Storage, StorageError} =
        unwrapStorage(Storage.rawDelete(path))

    ///
    /// Returns `true` if a file exists at `path`.
    ///
    pub def exists(path: String): Bool \ Storage =
        Storage.rawExists(path)

    ///
    /// Lists all stored files whose relative path starts with `prefix` (use `""` for all files),
    /// sorted ascending by path.
    ///
    pub def list(prefix: String): List[StoredFile] \ {Storage, StorageError} =
        unwrapStorage(Storage.rawList(prefix))

    ///
    /// Bridges `Storage` into `StaticStore` so uploaded files can be served directly
    /// through `StaticFiles.routes` with MIME detection and `ETag`/`304` support!
    ///
    pub def runStaticStore(f: Unit -> a \ ef): a \ (ef - StaticStore) + Storage =
        run {
            f()
        } with handler StaticStore {
            def readFile(relPath, k) = {
                let fileOpt = match (Storage.rawGet(relPath), Storage.rawGetInfo(relPath)) {
                    case (Ok(bytes), Ok(info)) =>
                        Some(StaticFile.fromBytes(StoredFile.path(info), bytes, StoredFile.lastModifiedMs(info)))
                    case _ =>
                        None
                };
                k(fileOpt)
            }
        }

    // --- Path Sanitization ---

    ///
    /// Normalizes and validates a relative object path, rejecting empty paths, backslashes,
    /// null bytes, empty segments (`//`), and dot segments (`.` or `..`).
    ///
    pub def sanitizePath(raw: String): Result[String, String] = {
        let stripped = stripLeadingSlashes(raw);
        if (String.isEmpty(stripped))
            Err("Storage path must not be empty")
        else if (String.contains({substr = "\\"}, stripped) or String.contains({substr = "\u0000"}, stripped))
            Err("Storage path contains forbidden characters: '${raw}'")
        else {
            let segs = String.splitOn({substr = "/"}, stripped);
            let bad = List.exists(s -> String.isEmpty(s) or s == "." or s == "..", segs);
            if (bad)
                Err("Storage path contains invalid traversal or empty segment: '${raw}'")
            else
                Ok(String.intercalate("/", segs))
        }
    }

    ///
    /// Validates a prefix for `Storage.list` (`""` is allowed to list everything).
    ///
    pub def sanitizePrefix(raw: String): Result[String, String] = {
        let stripped = stripLeadingSlashes(raw);
        let cleaned = stripTrailingSlashes(stripped);
        if (String.isEmpty(cleaned))
            Ok("")
        else
            sanitizePath(cleaned)
    }

    def stripLeadingSlashes(s: String): String =
        match String.stripPrefix({substr = "/"}, s) {
            case Some(rest) => stripLeadingSlashes(rest)
            case None       => s
        }

    def stripTrailingSlashes(s: String): String =
        match String.stripSuffix({substr = "/"}, s) {
            case Some(rest) => stripTrailingSlashes(rest)
            case None       => s
        }

    def matchesPrefix(prefix: String, path: String): Bool =
        if (String.isEmpty(prefix))
            true
        else
            path == prefix or String.startsWith({prefix = "${prefix}/"}, path)

    def makeStoredFile(path: String, data: Vector[Int8], mtime: Int64): StoredFile =
        StoredFile.make(path, Int32.toInt64(Vector.length(data)), Mime.fromPath(path), mtime)

    // --- 1. Pure Region-Scoped Backend (Zero IO, Laravel's `Storage::fake()`) ---

    ///
    /// 100% pure region-scoped `Storage` handler seeded with `initial` files.
    ///
    pub def runPure(initial: Map[String, Vector[Int8]], f: Unit -> a \ ef): a \ (ef - Storage) =
        let (res, _) = runPureRecording(initial, f);
        res

    ///
    /// 100% pure region-scoped `Storage` handler returning `(result, finalFilesMap)`.
    /// Ideal for asserting uploaded/deleted files in zero-IO tests!
    ///
    pub def runPureRecording(
        initial: Map[String, Vector[Int8]],
        f: Unit -> a \ ef
    ): (a, Map[String, Vector[Int8]]) \ (ef - Storage) = {
        let seeded = Map.foldLeftWithKey((acc, k, v) ->
            match sanitizePath(k) {
                case Ok(clean) => Map.insert(clean, (v, 0i64), acc)
                case Err(_)    => acc
            }
        , Map.empty(), initial);
        region rc {
            let filesRef = Ref.fresh(rc, seeded);
            let res = run {
                f()
            } with handler Storage {
                def rawPut(path, data, nowMs, k) =
                    match sanitizePath(path) {
                        case Err(msg) => k(Err((StorageErrorKind.InvalidPath, msg)))
                        case Ok(clean) =>
                            Ref.transform(m -> Map.insert(clean, (data, nowMs), m), filesRef);
                            k(Ok(()))
                    }
                def rawGet(path, k) =
                    match sanitizePath(path) {
                        case Err(msg) => k(Err((StorageErrorKind.InvalidPath, msg)))
                        case Ok(clean) =>
                            match Map.get(clean, Ref.get(filesRef)) {
                                case Some((bs, _)) => k(Ok(bs))
                                case None          => k(Err((StorageErrorKind.NotFound, "File not found: ${clean}")))
                            }
                    }
                def rawGetInfo(path, k) =
                    match sanitizePath(path) {
                        case Err(msg) => k(Err((StorageErrorKind.InvalidPath, msg)))
                        case Ok(clean) =>
                            match Map.get(clean, Ref.get(filesRef)) {
                                case Some((bs, mtime)) => k(Ok(makeStoredFile(clean, bs, mtime)))
                                case None             => k(Err((StorageErrorKind.NotFound, "File not found: ${clean}")))
                            }
                    }
                def rawDelete(path, k) =
                    match sanitizePath(path) {
                        case Err(msg) => k(Err((StorageErrorKind.InvalidPath, msg)))
                        case Ok(clean) =>
                            let existed = Map.memberOf(clean, Ref.get(filesRef));
                            if (existed) Ref.transform(m -> Map.remove(clean, m), filesRef) else ();
                            k(Ok(existed))
                    }
                def rawExists(path, k) =
                    match sanitizePath(path) {
                        case Err(_)    => k(false)
                        case Ok(clean) => k(Map.memberOf(clean, Ref.get(filesRef)))
                    }
                def rawList(prefix, k) =
                    match sanitizePrefix(prefix) {
                        case Err(msg) => k(Err((StorageErrorKind.InvalidPath, msg)))
                        case Ok(cleanPrefix) =>
                            let items = Map.foldLeftWithKey((acc, p, entry) -> {
                                let (bs, mtime) = entry;
                                if (matchesPrefix(cleanPrefix, p))
                                    makeStoredFile(p, bs, mtime) :: acc
                                else
                                    acc
                            }, Nil, Ref.get(filesRef)) |> List.sortBy(StoredFile.path);
                            k(Ok(items))
                    }
            };
            let finalMap = Map.map(match (bs, _) -> bs, Ref.get(filesRef));
            (res, finalMap)
        }
    }

    // --- 2. Thread-Safe Concurrent In-Memory Backend ---

    ///
    /// Creates a thread-safe concurrent in-memory storage handle.
    ///
    pub def makeInMemory(): InMemoryStorage \ IO =
        InMemoryStorage.InMemoryStorage(
            new ReentrantLock(),
            unsafe Write[Global] as IO { Ref.fresh(Global, Map.empty()) }
        )

    def withLock(lock: ReentrantLock, action: Unit -> b \ IO): b \ IO = {
        lock.lock();
        try {
            let r = action();
            lock.unlock();
            r
        } catch {
            case ex: Throwable =>
                lock.unlock();
                throw ex
        }
    }

    ///
    /// Handles `Storage` against a shared thread-safe `InMemoryStorage`.
    ///
    pub def runInMemory(store: InMemoryStorage, f: Unit -> a \ ef): a \ (ef - Storage) + IO = {
        let InMemoryStorage.InMemoryStorage(lock, mapRef) = store;
        run {
            f()
        } with handler Storage {
            def rawPut(path, data, nowMs, k) =
                match sanitizePath(path) {
                    case Err(msg) => k(Err((StorageErrorKind.InvalidPath, msg)))
                    case Ok(clean) =>
                        withLock(lock, () -> unsafe { Read[Global], Write[Global] } as IO { Ref.transform(m -> Map.insert(clean, (data, nowMs), m), mapRef) });
                        k(Ok(()))
                }
            def rawGet(path, k) =
                match sanitizePath(path) {
                    case Err(msg) => k(Err((StorageErrorKind.InvalidPath, msg)))
                    case Ok(clean) =>
                        let res = withLock(lock, () -> {
                            let m = unsafe Read[Global] as IO { Ref.get(mapRef) };
                            match Map.get(clean, m) {
                                case Some((bs, _)) => Ok(bs)
                                case None          => Err((StorageErrorKind.NotFound, "File not found: ${clean}"))
                            }
                        });
                        k(res)
                }
            def rawGetInfo(path, k) =
                match sanitizePath(path) {
                    case Err(msg) => k(Err((StorageErrorKind.InvalidPath, msg)))
                    case Ok(clean) =>
                        let res = withLock(lock, () -> {
                            let m = unsafe Read[Global] as IO { Ref.get(mapRef) };
                            match Map.get(clean, m) {
                                case Some((bs, mtime)) => Ok(makeStoredFile(clean, bs, mtime))
                                case None             => Err((StorageErrorKind.NotFound, "File not found: ${clean}"))
                            }
                        });
                        k(res)
                }
            def rawDelete(path, k) =
                match sanitizePath(path) {
                    case Err(msg) => k(Err((StorageErrorKind.InvalidPath, msg)))
                    case Ok(clean) =>
                        let existed = withLock(lock, () -> {
                            let m = unsafe Read[Global] as IO { Ref.get(mapRef) };
                            let present = Map.memberOf(clean, m);
                            if (present) unsafe { Read[Global], Write[Global] } as IO { Ref.transform(cur -> Map.remove(clean, cur), mapRef) } else ();
                            present
                        });
                        k(Ok(existed))
                }
            def rawExists(path, k) =
                match sanitizePath(path) {
                    case Err(_)    => k(false)
                    case Ok(clean) =>
                        let present = withLock(lock, () -> {
                            let m = unsafe Read[Global] as IO { Ref.get(mapRef) };
                            Map.memberOf(clean, m)
                        });
                        k(present)
                }
            def rawList(prefix, k) =
                match sanitizePrefix(prefix) {
                    case Err(msg) => k(Err((StorageErrorKind.InvalidPath, msg)))
                    case Ok(cleanPrefix) =>
                        let items = withLock(lock, () -> {
                            let m = unsafe Read[Global] as IO { Ref.get(mapRef) };
                            Map.foldLeftWithKey((acc, p, entry) -> {
                                let (bs, mtime) = entry;
                                if (matchesPrefix(cleanPrefix, p))
                                    makeStoredFile(p, bs, mtime) :: acc
                                else
                                    acc
                            }, Nil, m) |> List.sortBy(StoredFile.path)
                        });
                        k(Ok(items))
                }
        }
    }

    // --- 3. Local Filesystem Backend ---

    ///
    /// Filesystem-backed `Storage` handler rooted at `rootDir` (creating `rootDir` if needed).
    /// Defends against path traversal (`../`), backslashes, null bytes, and symlink escapes.
    ///
    pub def runLocalDir(rootDir: String, f: Unit -> a \ ef): a \ (ef - Storage) + IO = {
        let rootRes = ensureCanonicalDir(rootDir);
        run {
            f()
        } with handler Storage {
            def rawPut(path, data, _nowMs, k) =
                match (rootRes, sanitizePath(path)) {
                    case (Err(msg), _)    => k(Err((StorageErrorKind.IoError, msg)))
                    case (_, Err(msg))    => k(Err((StorageErrorKind.InvalidPath, msg)))
                    case (Ok(root), Ok(clean)) => k(writeLocalFile(root, clean, data))
                }
            def rawGet(path, k) =
                match (rootRes, sanitizePath(path)) {
                    case (Err(msg), _)    => k(Err((StorageErrorKind.IoError, msg)))
                    case (_, Err(msg))    => k(Err((StorageErrorKind.InvalidPath, msg)))
                    case (Ok(root), Ok(clean)) => k(readLocalFile(root, clean))
                }
            def rawGetInfo(path, k) =
                match (rootRes, sanitizePath(path)) {
                    case (Err(msg), _)    => k(Err((StorageErrorKind.IoError, msg)))
                    case (_, Err(msg))    => k(Err((StorageErrorKind.InvalidPath, msg)))
                    case (Ok(root), Ok(clean)) => k(statLocalFile(root, clean))
                }
            def rawDelete(path, k) =
                match (rootRes, sanitizePath(path)) {
                    case (Err(msg), _)    => k(Err((StorageErrorKind.IoError, msg)))
                    case (_, Err(msg))    => k(Err((StorageErrorKind.InvalidPath, msg)))
                    case (Ok(root), Ok(clean)) => k(deleteLocalFile(root, clean))
                }
            def rawExists(path, k) =
                match (rootRes, sanitizePath(path)) {
                    case (Ok(root), Ok(clean)) => k(localFileExists(root, clean))
                    case _                     => k(false)
                }
            def rawList(prefix, k) =
                match (rootRes, sanitizePrefix(prefix)) {
                    case (Err(msg), _)    => k(Err((StorageErrorKind.IoError, msg)))
                    case (_, Err(msg))    => k(Err((StorageErrorKind.InvalidPath, msg)))
                    case (Ok(root), Ok(cleanPrefix)) => k(listLocalFiles(root, cleanPrefix))
                }
        }
    }

    def ensureCanonicalDir(dir: String): Result[String, Path] \ IO =
        try {
            region rc {
                let emptyParts: Array[String, rc] = Array#{} @ rc;
                let p = Paths.get(dir, emptyParts).toAbsolutePath().normalize();
                let dirFile = p.toFile();
                if (not dirFile.exists()) {
                    let _ = dirFile.mkdirs();
                    ()
                } else ();
                let linkOpts: Array[LinkOption, rc] = Array#{} @ rc;
                if (Files.isDirectory(p, linkOpts))
                    Ok(p.toRealPath(linkOpts))
                else
                    Err("Storage root is not a directory: ${dir}")
            }
        } catch {
            case ex: Exception =>
                let rawMsg = ex.getMessage();
                Err(if (Objects.isNull(rawMsg)) "Failed to initialize storage directory" else rawMsg)
        }

    def writeLocalFile(root: Path, cleanRel: String, data: Vector[Int8]): Result[(StorageErrorKind, String), Unit] \ IO =
        try {
            region rc {
                let candidate = root.resolve(cleanRel).normalize();
                if (not candidate.startsWith(root) or candidate.equals(root))
                    Err((StorageErrorKind.InvalidPath, "Resolved path escapes storage root: ${cleanRel}"))
                else {
                    let targetFile = candidate.toFile();
                    let parentFile = targetFile.getParentFile();
                    if (not Objects.isNull(parentFile) and not parentFile.exists()) {
                        let _ = parentFile.mkdirs();
                        ()
                    } else ();
                    let linkOpts: Array[LinkOption, rc] = Array#{} @ rc;
                    let parentReal = candidate.getParent().toRealPath(linkOpts);
                    if (not parentReal.startsWith(root))
                        Err((StorageErrorKind.PermissionDenied, "Target parent escapes storage root via symlink"))
                    else {
                        let fos = new FileOutputStream(targetFile);
                        try {
                            fos.write(Vector.toArray(rc, data));
                            fos.close();
                            Ok(())
                        } catch {
                            case ex: Throwable =>
                                try { fos.close() } catch { case _: Throwable => () };
                                throw ex
                        }
                    }
                }
            }
        } catch {
            case ex: Exception =>
                let rawMsg = ex.getMessage();
                Err((StorageErrorKind.IoError, if (Objects.isNull(rawMsg)) "Failed to write file" else rawMsg))
        }

    def readLocalFile(root: Path, cleanRel: String): Result[(StorageErrorKind, String), Vector[Int8]] \ IO =
        try {
            region rc {
                let candidate = root.resolve(cleanRel).normalize();
                let linkOpts: Array[LinkOption, rc] = Array#{} @ rc;
                if (not candidate.startsWith(root))
                    Err((StorageErrorKind.InvalidPath, "Path escapes storage root: ${cleanRel}"))
                else if (not Files.isRegularFile(candidate, linkOpts))
                    Err((StorageErrorKind.NotFound, "File not found: ${cleanRel}"))
                else {
                    let real = candidate.toRealPath(linkOpts);
                    if (not real.startsWith(root))
                        Err((StorageErrorKind.PermissionDenied, "Symlink escapes storage root: ${cleanRel}"))
                    else {
                        let bytes = Files.readAllBytes(real);
                        Ok(unsafe Read[Global] as IO { Array.toVector(bytes) })
                    }
                }
            }
        } catch {
            case ex: Exception =>
                let rawMsg = ex.getMessage();
                Err((StorageErrorKind.IoError, if (Objects.isNull(rawMsg)) "Failed to read file" else rawMsg))
        }

    def statLocalFile(root: Path, cleanRel: String): Result[(StorageErrorKind, String), StoredFile] \ IO =
        try {
            region rc {
                let candidate = root.resolve(cleanRel).normalize();
                let linkOpts: Array[LinkOption, rc] = Array#{} @ rc;
                if (not candidate.startsWith(root))
                    Err((StorageErrorKind.InvalidPath, "Path escapes storage root: ${cleanRel}"))
                else if (not Files.isRegularFile(candidate, linkOpts))
                    Err((StorageErrorKind.NotFound, "File not found: ${cleanRel}"))
                else {
                    let real = candidate.toRealPath(linkOpts);
                    if (not real.startsWith(root))
                        Err((StorageErrorKind.PermissionDenied, "Symlink escapes storage root: ${cleanRel}"))
                    else {
                        let size = Files.size(real);
                        let mtime = Files.getLastModifiedTime(real, linkOpts).toMillis();
                        Ok(StoredFile.make(cleanRel, size, Mime.fromPath(cleanRel), mtime))
                    }
                }
            }
        } catch {
            case ex: Exception =>
                let rawMsg = ex.getMessage();
                Err((StorageErrorKind.IoError, if (Objects.isNull(rawMsg)) "Failed to stat file" else rawMsg))
        }

    def deleteLocalFile(root: Path, cleanRel: String): Result[(StorageErrorKind, String), Bool] \ IO =
        try {
            region rc {
                let candidate = root.resolve(cleanRel).normalize();
                let linkOpts: Array[LinkOption, rc] = Array#{} @ rc;
                if (not candidate.startsWith(root))
                    Err((StorageErrorKind.InvalidPath, "Path escapes storage root: ${cleanRel}"))
                else if (not Files.isRegularFile(candidate, linkOpts))
                    Ok(false)
                else {
                    let real = candidate.toRealPath(linkOpts);
                    if (not real.startsWith(root))
                        Err((StorageErrorKind.PermissionDenied, "Symlink escapes storage root: ${cleanRel}"))
                    else
                        Ok(Files.deleteIfExists(real))
                }
            }
        } catch {
            case ex: Exception =>
                let rawMsg = ex.getMessage();
                Err((StorageErrorKind.IoError, if (Objects.isNull(rawMsg)) "Failed to delete file" else rawMsg))
        }

    def localFileExists(root: Path, cleanRel: String): Bool \ IO =
        try {
            region rc {
                let candidate = root.resolve(cleanRel).normalize();
                let linkOpts: Array[LinkOption, rc] = Array#{} @ rc;
                if (not candidate.startsWith(root) or not Files.isRegularFile(candidate, linkOpts))
                    false
                else
                    candidate.toRealPath(linkOpts).startsWith(root)
            }
        } catch {
            case _: Exception => false
        }

    def listLocalFiles(root: Path, cleanPrefix: String): Result[(StorageErrorKind, String), List[StoredFile]] \ IO =
        try {
            let collected = walkLocal(root, root.toFile(), "", cleanPrefix, Nil);
            Ok(List.sortBy(StoredFile.path, collected))
        } catch {
            case ex: Exception =>
                let rawMsg = ex.getMessage();
                Err((StorageErrorKind.IoError, if (Objects.isNull(rawMsg)) "Failed to list files" else rawMsg))
        }

    ///
    /// Streams a file from local storage `rootDir` at `relPath` directly into `writer` in
    /// 16 KiB `FileChannel` chunks with O(1) heap usage and full path-traversal/symlink checks.
    /// Returns the total number of bytes streamed.
    ///
    pub def streamLocalFile(rootDir: String, relPath: String, writer: StreamWriter): Int64 \ {StorageError, IO} = {
        let realPath = resolveReadableLocalPath(rootDir, relPath);
        try {
            region rc {
                let opts: Array[OpenOption, rc] = Array#{checked_cast(StandardOpenOption.READ)} @ rc;
                let ch = FileChannel.open(realPath, opts);
                try {
                    let buf: Array[Int8, rc] = Array.repeat(rc, 16384, 0i8);
                    let bb = ByteBuffer.wrap(buf);
                    def loop(total: Int64): Int64 \ {Read[rc], IO} = {
                        let _ = bb.clear();
                        let n = ch.read(bb);
                        if (n <= 0)
                            total
                        else {
                            let slice = Vector.slice({start = 0}, {end = n}, Array.toVector(buf));
                            StreamWriter.writeBytes(slice, writer);
                            loop(total + Int32.toInt64(n))
                        }
                    };
                    let streamed = loop(0i64);
                    ch.close();
                    streamed
                } catch {
                    case ex: Throwable =>
                        try { ch.close() } catch { case _: Throwable => () };
                        throw ex
                }
            }
        } catch {
            case ex: Exception =>
                let raw = ex.getMessage();
                StorageError.raise(StorageErrorKind.IoError, if (Objects.isNull(raw)) "Failed to stream file" else raw)
        }
    }

    ///
    /// Opens a streaming `java.io.InputStream` for `relPath` inside `rootDir` with full
    /// path-traversal and symlink-escape protection (caller is responsible for closing it).
    ///
    pub def openLocalStream(rootDir: String, relPath: String): InputStream \ {StorageError, IO} = {
        let realPath = resolveReadableLocalPath(rootDir, relPath);
        try {
            checked_cast(new FileInputStream(realPath.toFile()))
        } catch {
            case ex: Exception =>
                let raw = ex.getMessage();
                StorageError.raise(StorageErrorKind.IoError, if (Objects.isNull(raw)) "Failed to open file stream" else raw)
        }
    }

    ///
    /// Streams bytes from `input` into `rootDir`/`relPath` in 16 KiB chunks via an atomic
    /// temp-file write + rename, enforcing `maxBytes` (`<= 0` disables the limit).
    /// Returns the total number of bytes written.
    ///
    pub def writeLocalStream(
        rootDir: String,
        relPath: String,
        input: InputStream,
        maxBytes: Int64
    ): Int64 \ {StorageError, IO} =
        region rc {
            let cleanRel = match sanitizePath(relPath) {
                case Ok(p)    => p
                case Err(msg) => StorageError.raise(StorageErrorKind.InvalidPath, msg)
            };
            let emptyParts: Array[String, rc] = Array#{} @ rc;
            let linkOpts: Array[LinkOption, rc] = Array#{} @ rc;
            let rootReal = try {
                let rootPath = Paths.get(rootDir, emptyParts).toAbsolutePath().normalize();
                let _ = Files.createDirectories(rootPath);
                rootPath.toRealPath(linkOpts)
            } catch {
                case ex: Exception =>
                    let raw = ex.getMessage();
                    StorageError.raise(StorageErrorKind.IoError, if (Objects.isNull(raw)) "Failed to prepare root dir" else raw)
            };
            let target = rootReal.resolve(cleanRel).normalize();
            if (not target.startsWith(rootReal))
                StorageError.raise(StorageErrorKind.InvalidPath, "Storage path escapes root directory: '${relPath}'")
            else {
                let parent = target.getParent();
                let _ = try {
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
                        StorageError.raise(StorageErrorKind.IoError, if (Objects.isNull(raw)) "Failed to create parent dir" else raw)
                };
                let tmpPath = try {
                    Files.createTempFile(parent, ".weft-store-", ".tmp")
                } catch {
                    case ex: Exception =>
                        let raw = ex.getMessage();
                        StorageError.raise(StorageErrorKind.IoError, if (Objects.isNull(raw)) "Failed to create temp file" else raw)
                };
                let out = try {
                    new FileOutputStream(tmpPath.toFile())
                } catch {
                    case ex: Exception =>
                        try { let _ = Files.deleteIfExists(tmpPath); () } catch { case _: Throwable => () };
                        let raw = ex.getMessage();
                        StorageError.raise(StorageErrorKind.IoError, if (Objects.isNull(raw)) "Failed to open temp file" else raw)
                    case ex: Throwable =>
                        try { let _ = Files.deleteIfExists(tmpPath); () } catch { case _: Throwable => () };
                        throw ex
                };
                def cleanupTmp(): Unit \ IO = {
                    try { out.close() } catch { case _: Throwable => () };
                    try { let _ = Files.deleteIfExists(tmpPath); () } catch { case _: Throwable => () }
                };
                let buf: Array[Int8, rc] = Array.repeat(rc, 16384, 0i8);
                def copyLoop(total: Int64): Result[String, Int64] \ IO = {
                    let nRes = try {
                        Ok(input.read(buf, 0, 16384))
                    } catch {
                        case ex: Exception =>
                            let raw = ex.getMessage();
                            Err(if (Objects.isNull(raw)) "Read error" else raw)
                    };
                    match nRes {
                        case Err(msg) => Err(msg)
                        case Ok(n) if n < 0 => Ok(total)
                        case Ok(n) =>
                            let nextTotal = total + Int32.toInt64(n);
                            if (maxBytes > 0i64 and nextTotal > maxBytes)
                                Err("Stream exceeds maximum allowed size of ${maxBytes} bytes")
                            else {
                                try {
                                    out.write(buf, 0, n);
                                    copyLoop(nextTotal)
                                } catch {
                                    case ex: Exception =>
                                        let raw = ex.getMessage();
                                        Err(if (Objects.isNull(raw)) "Write error" else raw)
                                }
                            }
                    }
                };
                try {
                    match copyLoop(0i64) {
                        case Err(errMsg) =>
                            cleanupTmp();
                            StorageError.raise(StorageErrorKind.IoError, errMsg)
                        case Ok(totalBytes) =>
                            try {
                                out.flush();
                                out.close();
                                let moveOpts: Array[StandardCopyOption, rc] = Array#{StandardCopyOption.REPLACE_EXISTING} @ rc;
                                let _ = Files.move(tmpPath, target, moveOpts);
                                totalBytes
                            } catch {
                                case ex: Exception =>
                                    cleanupTmp();
                                    let raw = ex.getMessage();
                                    StorageError.raise(StorageErrorKind.IoError, if (Objects.isNull(raw)) "Failed to move file" else raw)
                            }
                    }
                } catch {
                    case ex: Throwable =>
                        cleanupTmp();
                        throw ex
                }
            }
        }

    def resolveReadableLocalPath(rootDir: String, relPath: String): Path \ {StorageError, IO} =
        region rc {
            let cleanRel = match sanitizePath(relPath) {
                case Ok(p)    => p
                case Err(msg) => StorageError.raise(StorageErrorKind.InvalidPath, msg)
            };
            let emptyParts: Array[String, rc] = Array#{} @ rc;
            let linkOpts: Array[LinkOption, rc] = Array#{} @ rc;
            let rootReal = try {
                let p = Paths.get(rootDir, emptyParts).toAbsolutePath().normalize();
                if (Files.isDirectory(p, linkOpts)) p.toRealPath(linkOpts)
                else StorageError.raise(StorageErrorKind.NotFound, "Storage root directory not found")
            } catch {
                case ex: Exception =>
                    let raw = ex.getMessage();
                    StorageError.raise(StorageErrorKind.IoError, if (Objects.isNull(raw)) "Failed to resolve root dir" else raw)
            };
            let candidate = rootReal.resolve(cleanRel).normalize();
            if (not candidate.startsWith(rootReal))
                StorageError.raise(StorageErrorKind.InvalidPath, "Storage path escapes root directory: '${relPath}'")
            else if (not Files.isRegularFile(candidate, linkOpts))
                StorageError.raise(StorageErrorKind.NotFound, "File not found: ${cleanRel}")
            else {
                let real = try {
                    candidate.toRealPath(linkOpts)
                } catch {
                    case ex: Exception =>
                        let raw = ex.getMessage();
                        StorageError.raise(StorageErrorKind.IoError, if (Objects.isNull(raw)) "Failed to resolve file" else raw)
                };
                if (not real.startsWith(rootReal))
                    StorageError.raise(StorageErrorKind.InvalidPath, "Symlink escapes storage root: '${relPath}'")
                else if (not Files.isReadable(real))
                    StorageError.raise(StorageErrorKind.PermissionDenied, "File not readable: ${cleanRel}")
                else
                    real
            }
        }

    def walkLocal(root: Path, dir: JFile, relDir: String, cleanPrefix: String, acc: List[StoredFile]): List[StoredFile] \ IO = {
        let children: Array[JFile, Global] = dir.listFiles();
        if (Objects.isNull(children))
            acc
        else {
            let len = Array.length(children);
            def loop(i: Int32, curAcc: List[StoredFile]): List[StoredFile] \ IO = {
                if (i >= len)
                    curAcc
                else {
                    let child = unsafe Read[Global] as IO { Array.get(i, children) };
                    let childName = child.getName();
                    let relPath = if (String.isEmpty(relDir)) childName else "${relDir}/${childName}";
                    let nextAcc = if (child.isDirectory()) {
                        walkLocal(root, child, relPath, cleanPrefix, curAcc)
                    } else if (child.isFile() and matchesPrefix(cleanPrefix, relPath)) {
                        region rc {
                            let linkOpts: Array[LinkOption, rc] = Array#{} @ rc;
                            let real = child.toPath().toRealPath(linkOpts);
                            if (real.startsWith(root)) {
                                let info = StoredFile.make(
                                    relPath,
                                    child.length(),
                                    Mime.fromPath(relPath),
                                    child.lastModified()
                                );
                                info :: curAcc
                            } else {
                                curAcc
                            }
                        }
                    } else {
                        curAcc
                    };
                    loop(i + 1, nextAcc)
                }
            };
            loop(0, acc)
        }
    }

}
