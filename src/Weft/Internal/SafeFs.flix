pub mod Weft.Internal.SafeFs {
    use Weft.StreamWriter

    import java.util.Objects
    import java.io.FileOutputStream
    import java.io.IOException
    import java.lang.Exception
    import java.lang.{Object => JObject}
    import java.lang.System
    import java.lang.Throwable
    import java.nio.ByteBuffer
    import java.nio.channels.FileChannel
    import java.nio.file.CopyOption
    import java.nio.file.Files
    import java.nio.file.LinkOption
    import java.nio.file.OpenOption
    import java.nio.file.Path
    import java.nio.file.Paths
    import java.nio.file.StandardCopyOption
    import java.nio.file.StandardOpenOption
    import java.nio.file.attribute.FileAttribute

    ///
    /// Sanitizes a relative path by rejecting null bytes, backslashes, `.` / `..` traversal
    /// segments, and (unless `enableDotfiles` is true) dotfiles.
    ///
    pub def sanitizeRelPath(enableDotfiles: Bool, rawPath: String): Option[String] =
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
            if (valid) Some(String.intercalate("/", segs)) else None
        }

    ///
    /// Resolves `rootDir` to its canonical `toRealPath` directory if it exists and is a directory.
    ///
    pub def canonicalDir(rootDir: String): Option[Path] \ IO =
        region rc {
            let emptyParts: Array[String, rc] = Array#{} @ rc;
            let linkOpts: Array[LinkOption, rc] = Array#{} @ rc;
            try {
                let p = Paths.get(rootDir, emptyParts).toAbsolutePath().normalize();
                if (Files.isDirectory(p, linkOpts)) Some(p.toRealPath(linkOpts)) else None
            } catch {
                case _: Exception => None
            }
        }

    ///
    /// Ensures `rootDir` exists (creating it if needed) and returns its canonical `toRealPath`.
    ///
    pub def ensureCanonicalRoot(rootDir: String): Result[String, Path] \ IO =
        region rc {
            let emptyParts: Array[String, rc] = Array#{} @ rc;
            let linkOpts: Array[LinkOption, rc] = Array#{} @ rc;
            try {
                let p = Paths.get(rootDir, emptyParts).toAbsolutePath().normalize();
                let _ = Files.createDirectories(p);
                Ok(p.toRealPath(linkOpts))
            } catch {
                case ex: Exception =>
                    let raw = ex.getMessage();
                    Err("Failed to initialize directory '${rootDir}': ${if (Objects.isNull(raw)) "IO error" else raw}")
            }
        }

    ///
    /// Resolves an existing regular readable file `cleanRel` inside canonical `root`,
    /// rejecting symlink escapes outside `root`.
    ///
    pub def resolveReadableUnder(root: Path, cleanRel: String): Option[Path] \ IO =
        if (String.isEmpty(cleanRel))
            None
        else
            region rc {
                let linkOpts: Array[LinkOption, rc] = Array#{} @ rc;
                try {
                    let cand = root.resolve(cleanRel).normalize();
                    if (not cand.startsWith(root) or not Files.isRegularFile(cand, linkOpts))
                        None
                    else {
                        let real = cand.toRealPath(linkOpts);
                        if (real.startsWith(root) and Files.isReadable(real)) Some(real) else None
                    }
                } catch {
                    case _: Exception => None
                }
            }

    ///
    /// Resolves a deletable file (or symlink itself, WITHOUT following the final symlink!)
    /// inside canonical `root`, verifying that parent directories resolve inside `root`
    /// and refusing to delete directories.
    ///
    pub def resolveDeletableUnder(root: Path, cleanRel: String): Option[Path] \ IO =
        if (String.isEmpty(cleanRel))
            None
        else
            region rc {
                let linkOpts: Array[LinkOption, rc] = Array#{} @ rc;
                let noFollow: Array[LinkOption, rc] = Array#{LinkOption.NOFOLLOW_LINKS} @ rc;
                try {
                    let cand = root.resolve(cleanRel).normalize();
                    if (not cand.startsWith(root))
                        None
                    else {
                        let parent = cand.getParent();
                        let parentOk = if (Objects.isNull(parent)) {
                            true
                        } else if (Files.exists(parent, linkOpts)) {
                            parent.toRealPath(linkOpts).startsWith(root)
                        } else {
                            false
                        };
                        if (not parentOk)
                            None
                        else if (Files.isSymbolicLink(cand))
                            Some(cand)
                        else if (Files.isRegularFile(cand, noFollow))
                            Some(cand)
                        else
                            None
                    }
                } catch {
                    case _: Exception => None
                }
            }

    ///
    /// Resolves an existing readable file `cleanRel` inside `rootDir`.
    ///
    pub def resolveReadable(rootDir: String, cleanRel: String): Option[Path] \ IO =
        match canonicalDir(rootDir) {
            case None       => None
            case Some(root) => resolveReadableUnder(root, cleanRel)
        }

    ///
    /// Resolves a writable target `(canonicalRoot, targetPath)` for `cleanRel` inside `rootDir`,
    /// verifying that neither existing parent directories nor an existing target symlink escape `root`.
    ///
    pub def prepareWriteTarget(rootDir: String, cleanRel: String): Result[String, (Path, Path)] \ IO =
        if (String.isEmpty(cleanRel))
            Err("Target path cannot be empty")
        else
            match ensureCanonicalRoot(rootDir) {
                case Err(e) => Err(e)
                case Ok(root) =>
                    region rc {
                        let linkOpts: Array[LinkOption, rc] = Array#{} @ rc;
                        let noFollow: Array[LinkOption, rc] = Array#{LinkOption.NOFOLLOW_LINKS} @ rc;
                        try {
                            let target = root.resolve(cleanRel).normalize();
                            if (not target.startsWith(root))
                                Err("Path escapes storage root: '${cleanRel}'")
                            else {
                                // Walk up to the deepest existing ancestor BEFORE creating any directories
                                // so an intermediate symlink inside `root` cannot cause `createDirectories`
                                // to create directories outside `root`.
                                def existingAncestorOk(p: Path): Bool \ IO =
                                    if (Objects.isNull(p))
                                        true
                                    else if (Files.exists(p, noFollow) or Files.isSymbolicLink(p))
                                        if (Files.isSymbolicLink(p))
                                            Files.exists(p, linkOpts) and p.toRealPath(linkOpts).startsWith(root)
                                        else
                                            p.toRealPath(linkOpts).startsWith(root)
                                    else
                                        existingAncestorOk(p.getParent());

                                let parent = target.getParent();
                                if (not existingAncestorOk(parent))
                                    Err("Parent directory symlink escapes storage root: '${cleanRel}'")
                                else if (Files.isSymbolicLink(target) and (not Files.exists(target, linkOpts) or not target.toRealPath(linkOpts).startsWith(root)))
                                    Err("Target symlink escapes storage root: '${cleanRel}'")
                                else {
                                    let parentOk = if (Objects.isNull(parent)) {
                                        true
                                    } else {
                                        let _ = Files.createDirectories(parent);
                                        let realParent = parent.toRealPath(linkOpts);
                                        realParent.startsWith(root)
                                    };
                                    if (not parentOk)
                                        Err("Parent directory symlink escapes storage root: '${cleanRel}'")
                                    else if (Files.exists(target, linkOpts) and not target.toRealPath(linkOpts).startsWith(root))
                                        Err("Target symlink escapes storage root: '${cleanRel}'")
                                    else
                                        Ok((root, target))
                                }
                            }
                        } catch {
                            case ex: Exception =>
                                let raw = ex.getMessage();
                                Err(if (Objects.isNull(raw)) "Filesystem path error" else raw)
                        }
                    }
            }

    ///
    /// Atomically moves `tmpPath` onto `targetPath` (falling back to non-atomic `REPLACE_EXISTING`
    /// on filesystems that reject `ATOMIC_MOVE`), deleting `tmpPath` on failure.
    ///
    pub def atomicReplace(tmpPath: Path, targetPath: Path): Result[String, Unit] \ IO =
        region rc {
            let atomicOpts: Array[CopyOption, rc] =
                Array#{checked_cast(StandardCopyOption.ATOMIC_MOVE), checked_cast(StandardCopyOption.REPLACE_EXISTING)} @ rc;
            let replaceOpts: Array[CopyOption, rc] =
                Array#{checked_cast(StandardCopyOption.REPLACE_EXISTING)} @ rc;
            try {
                let _ = Files.move(tmpPath, targetPath, atomicOpts);
                Ok(())
            } catch {
                case _: Exception =>
                    try {
                        let _ = Files.move(tmpPath, targetPath, replaceOpts);
                        Ok(())
                    } catch {
                        case ex: Exception =>
                            safeDelete(tmpPath);
                            let raw = ex.getMessage();
                            Err("Failed to commit temp file: ${if (Objects.isNull(raw)) "IO error" else raw}")
                    }
            }
        }

    ///
    /// Best-effort deletion of a temp file (swallows exceptions).
    ///
    pub def safeDelete(p: Path): Unit \ IO =
        try {
            let _ = Files.deleteIfExists(p);
            ()
        } catch {
            case _: Throwable => ()
        }

    ///
    /// Atomically creates a unique sibling temp file in `parentDir` (`O_CREAT | O_EXCL` with
    /// OS/CSPRNG randomness) so concurrent uploads never collide on the same temp filename.
    ///
    pub def makeTempSibling(parentDir: Path, prefix: String): Path \ IO = region rc {
        let attrs: Array[FileAttribute[JObject], rc] = Array#{} @ rc;
        Files.createTempFile(parentDir, ".${prefix}-", ".tmp", attrs)
    }

    ///
    /// Writes `chunk: Vector[Int8]` to `fos` without allocating intermediate `ByteArrayOutputStream`s.
    ///
    pub def writeVectorToStream(chunk: Vector[Int8], fos: FileOutputStream): Unit \ IO =
        if (Vector.isEmpty(chunk)) ()
        else region rc {
            let arr = Vector.toArray(rc, chunk);
            fos.write(arr)
        }

    ///
    /// Streams `length` bytes starting at `startOffset` from `filePath` directly into `writer`
    /// in 16 KiB `FileChannel` chunks with bounded heap usage.
    ///
    pub def streamFileSlice(filePath: Path, startOffset: Int64, length: Int64, writer: StreamWriter): Unit \ IO = {
        if (length <= 0i64)
            ()
        else {
            region rc {
                let opts: Array[OpenOption, rc] = Array#{checked_cast(StandardOpenOption.READ)} @ rc;
                let ch = FileChannel.open(filePath, opts);
                try {
                    let actualSize = ch.size();
                    if (startOffset < 0i64 or startOffset + length > actualSize) {
                        throw new IOException("File truncated before streaming (expected ${startOffset + length} bytes, found ${actualSize})")
                    } else ();
                    let _ = ch.position(startOffset);
                    let chunkBuf: Array[Int8, rc] = Array.repeat(rc, 16384, 0i8);
                    let bb = ByteBuffer.wrap(chunkBuf);
                    def loop(remaining: Int64): Unit \ {Read[rc], Write[rc], IO} =
                        if (remaining <= 0i64)
                            ()
                        else {
                            let toRead = if (remaining > 16384i64) 16384 else Int64.clampToInt32(min = 1, max = 16384, remaining);
                            let _ = bb.clear();
                            let _ = bb.limit(toRead);
                            let n = ch.read(bb);
                            if (n <= 0)
                                throw new IOException("Unexpected EOF while streaming file slice (${remaining} bytes remaining)")
                            else {
                                let slice = if (n == 16384) Array.toVector(chunkBuf)
                                            else Array.toVector(Array.slice(rc, start = 0, end = n, chunkBuf));
                                StreamWriter.writeBytes(slice, writer);
                                loop(remaining - Int32.toInt64(n))
                            }
                        };
                    loop(length);
                    ch.close()
                } catch {
                    case ex: Throwable =>
                        try { ch.close() } catch { case _: Throwable => () };
                        throw ex
                }
            }
        }
    }

}
