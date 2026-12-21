pub mod Weft.Storage {
    use Time.Clock
    use Weft.Body
    use Weft.Internal.SafeFs
    use Weft.Internal.SyncCell
    use Weft.Mime
    use Weft.Multipart
    use Weft.Multipart.UploadedFile
    use Weft.StaticFiles
    use Weft.StaticStore
    use Weft.Storage
    use Weft.Storage.Memory
    use Weft.Storage.StoredFile
    use Weft.StorageError
    use Weft.StorageError.Kind
    use Weft.StreamWriter

    import java.util.Objects
    import java.io.{File => JFile}
    import java.io.FileInputStream
    import java.io.FileOutputStream
    import java.io.InputStream
    import java.lang.Exception
    import java.lang.Throwable
    import java.nio.file.Files
    import java.nio.file.LinkOption
    import java.nio.file.Path

    ///
    /// Algebraic effect for writable object/file storage (inspired by Laravel's `Storage`).
    ///
    /// Backends:
    /// - `Storage.runPure` / `Storage.runPureRecording` (100% pure region-scoped fake disk for tests)
    /// - `Storage.runInMemory` (thread-safe concurrent store for virtual-thread servers)
    /// - `Storage.runLocalDir` (path-traversal-safe local filesystem driver)
    ///
    pub eff Storage {
        def rawPut(path: String, data: Vector[Int8], nowMs: Int64): Result[(Kind, String), Unit]
        def rawGet(path: String): Result[(Kind, String), Vector[Int8]]
        def rawGetInfo(path: String): Result[(Kind, String), StoredFile]
        def rawDelete(path: String): Result[(Kind, String), Bool]
        def rawExists(path: String): Bool
        def rawList(prefix: String): Result[(Kind, String), List[StoredFile]]
    }

    ///
    /// Thread-safe concurrent in-memory file storage store for virtual-thread servers.
    /// Stores `(bytes, lastModifiedMs)` per normalized relative path.
    ///
    pub enum Memory {
        case Memory(SyncCell[Map[String, (Vector[Int8], Int64)]])
    }

    ///
    /// Metadata for an object stored in `Weft.Storage`.
    ///
    pub enum StoredFile {
        case StoredFile({
            path           = String,
            sizeBytes      = Int64,
            contentType    = String,
            lastModifiedMs = Int64
        })
    }

    instance Eq[StoredFile] {
        pub def eq(a: StoredFile, b: StoredFile): Bool =
            let StoredFile.StoredFile(x) = a;
            let StoredFile.StoredFile(y) = b;
            x#path == y#path and
            x#sizeBytes == y#sizeBytes and
            x#contentType == y#contentType and
            x#lastModifiedMs == y#lastModifiedMs
    }

    pub def makeStoredFile(path: String, sizeBytes: Int64, contentType: String, lastModifiedMs: Int64): StoredFile =
        StoredFile.StoredFile({
            path           = path,
            sizeBytes      = Int64.max(0i64, sizeBytes),
            contentType    = contentType,
            lastModifiedMs = lastModifiedMs
        })

    pub def filePath(f: StoredFile): String          = let StoredFile.StoredFile(r) = f; r#path
    pub def fileSizeBytes(f: StoredFile): Int64      = let StoredFile.StoredFile(r) = f; r#sizeBytes
    pub def fileContentType(f: StoredFile): String   = let StoredFile.StoredFile(r) = f; r#contentType
    pub def fileLastModifiedMs(f: StoredFile): Int64 = let StoredFile.StoredFile(r) = f; r#lastModifiedMs

    def unwrapStorage(res: Result[(Kind, String), a]): a \ StorageError = match res {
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
        put(path, Multipart.fileData(file))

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
                        Some(StaticFiles.fileFromBytes(filePath(info), bytes, fileLastModifiedMs(info)))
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
        else if (String.contains({substr = "//"}, stripped) or String.endsWith({suffix = "/"}, stripped))
            Err("Storage path contains invalid traversal or empty segment: '${raw}'")
        else
            match SafeFs.sanitizeRelPath(true, stripped) {
                case Some(clean) if not String.isEmpty(clean) => Ok(clean)
                case _                                        => Err("Storage path is invalid: '${raw}'")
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

    def storedFileFromBytes(path: String, data: Vector[Int8], mtime: Int64): StoredFile =
        makeStoredFile(path, Int32.toInt64(Vector.length(data)), Mime.fromPath(path), mtime)

    // --- Shared Pure In-Memory State Machine ---

    type alias FileMap = Map[String, (Vector[Int8], Int64)]

    def stepPut(path: String, data: Vector[Int8], nowMs: Int64, m: FileMap): (Result[(Kind, String), Unit], FileMap) =
        match sanitizePath(path) {
            case Err(msg)  => (Err((Kind.InvalidPath, msg)), m)
            case Ok(clean) => (Ok(()), Map.insert(clean, (data, nowMs), m))
        }

    def stepGet(path: String, m: FileMap): Result[(Kind, String), Vector[Int8]] =
        match sanitizePath(path) {
            case Err(msg) => Err((Kind.InvalidPath, msg))
            case Ok(clean) =>
                match Map.get(clean, m) {
                    case Some((bs, _)) => Ok(bs)
                    case None          => Err((Kind.NotFound, "File not found: ${clean}"))
                }
        }

    def stepGetInfo(path: String, m: FileMap): Result[(Kind, String), StoredFile] =
        match sanitizePath(path) {
            case Err(msg) => Err((Kind.InvalidPath, msg))
            case Ok(clean) =>
                match Map.get(clean, m) {
                    case Some((bs, mtime)) => Ok(storedFileFromBytes(clean, bs, mtime))
                    case None             => Err((Kind.NotFound, "File not found: ${clean}"))
                }
        }

    def stepDelete(path: String, m: FileMap): (Result[(Kind, String), Bool], FileMap) =
        match sanitizePath(path) {
            case Err(msg) => (Err((Kind.InvalidPath, msg)), m)
            case Ok(clean) =>
                if (Map.memberOf(clean, m)) (Ok(true), Map.remove(clean, m))
                else (Ok(false), m)
        }

    def stepExists(path: String, m: FileMap): Bool =
        match sanitizePath(path) {
            case Err(_)    => false
            case Ok(clean) => Map.memberOf(clean, m)
        }

    def stepList(prefix: String, m: FileMap): Result[(Kind, String), List[StoredFile]] =
        match sanitizePrefix(prefix) {
            case Err(msg) => Err((Kind.InvalidPath, msg))
            case Ok(cleanPrefix) =>
                let items = Map.foldLeftWithKey((acc, p, entry) -> {
                    let (bs, mtime) = entry;
                    if (matchesPrefix(cleanPrefix, p)) storedFileFromBytes(p, bs, mtime) :: acc else acc
                }, Nil, m) |> List.sortBy(filePath);
                Ok(items)
        }

    def modifyRef(stateRef: Ref[s, rc], step: s -> (b, s)): b \ {Read[rc], Write[rc]} = {
        let (res, next) = step(Ref.get(stateRef));
        Ref.put(next, stateRef);
        res
    }

    // --- 1. Pure Region-Scoped Backend (Zero IO, Laravel's `Storage::fake()`) ---

    ///
    /// 100% pure region-scoped `Storage` handler starting with an empty store.
    ///
    pub def runPure(f: Unit -> a \ ef): a \ (ef - Storage) =
        runPureWith(Map.empty(), f)

    ///
    /// 100% pure region-scoped `Storage` handler seeded with `initial` files.
    ///
    pub def runPureWith(initial: Map[String, Vector[Int8]], f: Unit -> a \ ef): a \ (ef - Storage) =
        let (res, _) = runRecording(initial, f);
        res

    ///
    /// 100% pure region-scoped `Storage` handler returning `(result, finalFilesMap)`.
    /// Ideal for asserting uploaded/deleted files in zero-IO tests!
    ///
    pub def runRecording(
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
                def rawPut(path, data, nowMs, k) = k(modifyRef(filesRef, m -> stepPut(path, data, nowMs, m)))
                def rawGet(path, k)              = k(stepGet(path, Ref.get(filesRef)))
                def rawGetInfo(path, k)          = k(stepGetInfo(path, Ref.get(filesRef)))
                def rawDelete(path, k)           = k(modifyRef(filesRef, m -> stepDelete(path, m)))
                def rawExists(path, k)           = k(stepExists(path, Ref.get(filesRef)))
                def rawList(prefix, k)           = k(stepList(prefix, Ref.get(filesRef)))
            };
            let finalMap = Map.map(match (bs, _) -> bs, Ref.get(filesRef));
            (res, finalMap)
        }
    }

    // --- 2. Thread-Safe Concurrent In-Memory Backend ---

    ///
    /// Creates a thread-safe concurrent in-memory storage handle.
    ///
    pub def makeInMemory(): Memory \ IO =
        Memory.Memory(SyncCell.make(Map.empty()))

    ///
    /// Handles `Storage` against a shared thread-safe `Memory`.
    ///
    pub def runInMemory(store: Memory, f: Unit -> a \ ef): a \ (ef - Storage) + IO = {
        let Memory.Memory(cell) = store;
        run {
            f()
        } with handler Storage {
            def rawPut(path, data, nowMs, k) = k(SyncCell.modify(cell, m -> stepPut(path, data, nowMs, m)))
            def rawGet(path, k)              = k(SyncCell.read(cell, m -> stepGet(path, m)))
            def rawGetInfo(path, k)          = k(SyncCell.read(cell, m -> stepGetInfo(path, m)))
            def rawDelete(path, k)           = k(SyncCell.modify(cell, m -> stepDelete(path, m)))
            def rawExists(path, k)           = k(SyncCell.read(cell, m -> stepExists(path, m)))
            def rawList(prefix, k)           = k(SyncCell.read(cell, m -> stepList(prefix, m)))
        }
    }

    // --- 3. Local Filesystem Backend ---

    def exMessage(fallback: String, ex: Exception): String = {
        let raw = ex.getMessage();
        if (Objects.isNull(raw)) fallback else raw
    }

    def classifySafeFsError(msg: String): Kind =
        if (String.contains({substr = "symlink"}, msg)) Kind.PermissionDenied
        else if (String.contains({substr = "escapes"}, msg)) Kind.InvalidPath
        else Kind.IoError

    def withRootAndPath(
        rootRes: Result[String, Path],
        path: String,
        op: (Path, String) -> Result[(Kind, String), b] \ IO
    ): Result[(Kind, String), b] \ IO =
        match (rootRes, sanitizePath(path)) {
            case (Err(msg), _)         => Err((Kind.IoError, msg))
            case (_, Err(msg))         => Err((Kind.InvalidPath, msg))
            case (Ok(root), Ok(clean)) => op(root, clean)
        }

    ///
    /// Filesystem-backed `Storage` handler rooted at `rootDir` (creating `rootDir` if needed).
    /// Defends against path traversal (`../`), backslashes, null bytes, and symlink escapes.
    ///
    pub def runWithDir(rootDir: String, f: Unit -> a \ ef): a \ (ef - Storage) + IO = {
        let rootRes = SafeFs.ensureCanonicalRoot(rootDir);
        run {
            f()
        } with handler Storage {
            def rawPut(path, data, _nowMs, k) = k(withRootAndPath(rootRes, path, (_, clean) -> writeLocalFile(rootDir, clean, data)))
            def rawGet(path, k)               = k(withRootAndPath(rootRes, path, readLocalFile))
            def rawGetInfo(path, k)           = k(withRootAndPath(rootRes, path, statLocalFile))
            def rawDelete(path, k)            = k(withRootAndPath(rootRes, path, deleteLocalFile))
            def rawExists(path, k) =
                match (rootRes, sanitizePath(path)) {
                    case (Ok(root), Ok(clean)) => k(localFileExists(root, clean))
                    case _                     => k(false)
                }
            def rawList(prefix, k) =
                match (rootRes, sanitizePrefix(prefix)) {
                    case (Err(msg), _)               => k(Err((Kind.IoError, msg)))
                    case (_, Err(msg))               => k(Err((Kind.InvalidPath, msg)))
                    case (Ok(root), Ok(cleanPrefix)) => k(listLocalFiles(root, cleanPrefix))
                }
        }
    }

    def writeLocalFile(rootDir: String, cleanRel: String, data: Vector[Int8]): Result[(Kind, String), Unit] \ IO =
        match SafeFs.prepareWriteTarget(rootDir, cleanRel) {
            case Err(msg) => Err((classifySafeFsError(msg), msg))
            case Ok((root, target)) =>
                let parent = target.getParent();
                let parentDir = if (Objects.isNull(parent)) root else parent;
                let tmpPath = SafeFs.makeTempSibling(parentDir, "weft-put");
                try {
                    let fos = new FileOutputStream(tmpPath.toFile());
                    try {
                        SafeFs.writeVectorToStream(data, fos);
                        fos.flush();
                        fos.close()
                    } catch {
                        case ex: Throwable =>
                            try { fos.close() } catch { case _: Throwable => () };
                            SafeFs.safeDelete(tmpPath);
                            throw ex
                    };
                    match SafeFs.atomicReplace(tmpPath, target) {
                        case Ok(())   => Ok(())
                        case Err(msg) => Err((Kind.IoError, msg))
                    }
                } catch {
                    case ex: Exception =>
                        SafeFs.safeDelete(tmpPath);
                        Err((Kind.IoError, exMessage("Failed to write file", ex)))
                }
        }

    def readLocalFile(root: Path, cleanRel: String): Result[(Kind, String), Vector[Int8]] \ IO =
        match SafeFs.resolveReadableUnder(root, cleanRel) {
            case None => Err((Kind.NotFound, "File not found: ${cleanRel}"))
            case Some(real) =>
                try {
                    let bytes = Files.readAllBytes(real);
                    Ok(unsafe Read[Global] as IO { Array.toVector(bytes) })
                } catch {
                    case ex: Exception =>
                        Err((Kind.IoError, exMessage("Failed to read file", ex)))
                }
        }

    def statLocalFile(root: Path, cleanRel: String): Result[(Kind, String), StoredFile] \ IO =
        match SafeFs.resolveReadableUnder(root, cleanRel) {
            case None => Err((Kind.NotFound, "File not found: ${cleanRel}"))
            case Some(real) =>
                try {
                    region rc {
                        let linkOpts: Array[LinkOption, rc] = Array#{} @ rc;
                        let size = Files.size(real);
                        let mtime = Files.getLastModifiedTime(real, linkOpts).toMillis();
                        Ok(makeStoredFile(cleanRel, size, Mime.fromPath(cleanRel), mtime))
                    }
                } catch {
                    case ex: Exception =>
                        Err((Kind.IoError, exMessage("Failed to stat file", ex)))
                }
        }

    def deleteLocalFile(root: Path, cleanRel: String): Result[(Kind, String), Bool] \ IO =
        match SafeFs.resolveDeletableUnder(root, cleanRel) {
            case None => Ok(false)
            case Some(target) =>
                try {
                    Ok(Files.deleteIfExists(target))
                } catch {
                    case ex: Exception =>
                        Err((Kind.IoError, exMessage("Failed to delete file", ex)))
                }
        }

    def localFileExists(root: Path, cleanRel: String): Bool \ IO =
        Option.nonEmpty(SafeFs.resolveReadableUnder(root, cleanRel))

    def listLocalFiles(root: Path, cleanPrefix: String): Result[(Kind, String), List[StoredFile]] \ IO =
        try {
            let collected = walkLocal(root, root.toFile(), "", cleanPrefix, Nil);
            Ok(List.sortBy(filePath, collected))
        } catch {
            case ex: Exception =>
                Err((Kind.IoError, exMessage("Failed to list files", ex)))
        }

    ///
    /// Streams a file from local storage `rootDir` at `relPath` directly into `writer` in
    /// 16 KiB `FileChannel` chunks with O(1) heap usage and full path-traversal/symlink checks.
    /// Returns the total number of bytes streamed.
    ///
    pub def streamLocalFile(rootDir: String, relPath: String, writer: StreamWriter): Int64 \ {StorageError, IO} = {
        let realPath = resolveReadableLocalPath(rootDir, relPath);
        try {
            let fileSize = Files.size(realPath);
            SafeFs.streamFileSlice(realPath, 0i64, fileSize, writer);
            fileSize
        } catch {
            case ex: Exception =>
                StorageError.raise(Kind.IoError, exMessage("Failed to stream file", ex))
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
                StorageError.raise(Kind.IoError, exMessage("Failed to open file stream", ex))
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
    ): Int64 \ {StorageError, IO} = {
        let cleanRel = match sanitizePath(relPath) {
            case Ok(p)    => p
            case Err(msg) => StorageError.raise(Kind.InvalidPath, msg)
        };
        let (rootReal, target) = match SafeFs.prepareWriteTarget(rootDir, cleanRel) {
            case Ok(pair) => pair
            case Err(msg) => StorageError.raise(classifySafeFsError(msg), msg)
        };
        let parent = target.getParent();
        let parentDir = if (Objects.isNull(parent)) rootReal else parent;
        let tmpPath = SafeFs.makeTempSibling(parentDir, "weft-store");
        let out = try {
            new FileOutputStream(tmpPath.toFile())
        } catch {
            case ex: Exception =>
                SafeFs.safeDelete(tmpPath);
                StorageError.raise(Kind.IoError, exMessage("Failed to open temp file", ex))
            case ex: Throwable =>
                SafeFs.safeDelete(tmpPath);
                throw ex
        };
        def cleanupTmp(): Unit \ IO = {
            try { out.close() } catch { case _: Throwable => () };
            SafeFs.safeDelete(tmpPath)
        };
        region rc {
            let buf: Array[Int8, rc] = Array.repeat(rc, 16384, 0i8);
            def copyLoop(total: Int64): Result[String, Int64] \ IO = {
                let nRes = try {
                    Ok(input.read(buf, 0, 16384))
                } catch {
                    case ex: Exception => Err(exMessage("Read error", ex))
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
                                case ex: Exception => Err(exMessage("Write error", ex))
                            }
                        }
                }
            };
            try {
                match copyLoop(0i64) {
                    case Err(errMsg) =>
                        cleanupTmp();
                        StorageError.raise(Kind.IoError, errMsg)
                    case Ok(totalBytes) =>
                        try {
                            out.flush();
                            out.close()
                        } catch {
                            case ex: Exception =>
                                cleanupTmp();
                                StorageError.raise(Kind.IoError, exMessage("Failed to flush temp file", ex))
                        };
                        match SafeFs.atomicReplace(tmpPath, target) {
                            case Ok(())   => totalBytes
                            case Err(msg) => StorageError.raise(Kind.IoError, msg)
                        }
                }
            } catch {
                case ex: Throwable =>
                    cleanupTmp();
                    throw ex
            }
        }
    }

    def resolveReadableLocalPath(rootDir: String, relPath: String): Path \ {StorageError, IO} = {
        let cleanRel = match sanitizePath(relPath) {
            case Ok(p)    => p
            case Err(msg) => StorageError.raise(Kind.InvalidPath, msg)
        };
        match SafeFs.canonicalDir(rootDir) {
            case None =>
                StorageError.raise(Kind.NotFound, "Storage root directory not found")
            case Some(rootReal) =>
                match SafeFs.resolveReadableUnder(rootReal, cleanRel) {
                    case Some(real) => real
                    case None       => StorageError.raise(Kind.NotFound, "File not found: ${cleanRel}")
                }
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
                    let childPath = child.toPath();
                    let childName = child.getName();
                    let relPath = if (String.isEmpty(relDir)) childName else "${relDir}/${childName}";
                    let isSymlink = Files.isSymbolicLink(childPath);
                    let nextAcc = if (isSymlink) {
                        // Never follow symlinked directories (prevents cycles & root escapes);
                        // skip broken or external symlinks safely without aborting list().
                        try {
                            region rc {
                                let linkOpts: Array[LinkOption, rc] = Array#{} @ rc;
                                if (Files.isRegularFile(childPath, linkOpts) and matchesPrefix(cleanPrefix, relPath)) {
                                    let real = childPath.toRealPath(linkOpts);
                                    if (real.startsWith(root)) {
                                        let info = makeStoredFile(
                                            relPath,
                                            Files.size(real),
                                            Mime.fromPath(relPath),
                                            Files.getLastModifiedTime(real, linkOpts).toMillis()
                                        );
                                        info :: curAcc
                                    } else {
                                        curAcc
                                    }
                                } else {
                                    curAcc
                                }
                            }
                        } catch {
                            case _: Exception => curAcc
                        }
                    } else if (child.isDirectory()) {
                        walkLocal(root, child, relPath, cleanPrefix, curAcc)
                    } else if (child.isFile() and matchesPrefix(cleanPrefix, relPath)) {
                        try {
                            region rc {
                                let linkOpts: Array[LinkOption, rc] = Array#{} @ rc;
                                let real = childPath.toRealPath(linkOpts);
                                if (real.startsWith(root)) {
                                    let info = makeStoredFile(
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
                        } catch {
                            case _: Exception => curAcc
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
