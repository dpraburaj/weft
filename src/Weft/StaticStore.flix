pub mod Weft.StaticStore {
    use Weft.Internal.SafeFs
    use Weft.StaticFiles
    use Weft.StaticFiles.File
    use Weft.StaticStore

    import java.lang.Exception
    import java.nio.file.Files
    import java.nio.file.LinkOption
    import java.nio.file.Path

    ///
    /// Algebraic effect abstracting static asset storage so static file routes
    /// can be tested 100% purely with `runPure` and backed by the filesystem
    /// with `runFromDir` in production.
    ///
    pub eff StaticStore {
        def readFile(relativePath: String): Option[File]
    }

    pub def runPure(f: Unit -> a \ ef): a \ (ef - StaticStore) =
        runPureFiles(Map.empty(), f)

    pub def runPureWith(files: Map[String, Vector[Int8]], f: Unit -> a \ ef): a \ (ef - StaticStore) = {
        let normalized = Map.foldLeftWithKey((acc, k, v) -> {
            let cleanKey = normalizeKey(k);
            Map.insert(cleanKey, StaticFiles.fileFromBytes(cleanKey, v, 0i64), acc)
        }, Map.empty(), files);
        runPureFiles(normalized, f)
    }

    pub def runPureFiles(files: Map[String, File], f: Unit -> a \ ef): a \ (ef - StaticStore) = {
        let normalized = Map.foldLeftWithKey((acc, k, v) ->
            Map.insert(normalizeKey(k), v, acc)
        , Map.empty(), files);
        run {
            f()
        } with handler StaticStore {
            def readFile(relPath, k) =
                k(Map.get(normalizeKey(relPath), normalized))
        }
    }

    pub def runWithDir(rootDir: String, f: Unit -> a \ ef): a \ (ef - StaticStore) + IO = {
        let rootOpt = SafeFs.canonicalDir(rootDir);
        run {
            f()
        } with handler StaticStore {
            def readFile(relPath, k) =
                let fileOpt = match rootOpt {
                    case None       => None
                    case Some(root) => readSafeFromDir(root, relPath)
                };
                k(fileOpt)
        }
    }

    def normalizeKey(k: String): String =
        match String.stripPrefix({substr = "/"}, k) {
            case Some(rest) => normalizeKey(rest)
            case None       => k
        }

    def readSafeFromDir(root: Path, relPath: String): Option[File] \ IO =
        match SafeFs.sanitizeRelPath(true, relPath) {
            case None => None
            case Some(clean) =>
                match SafeFs.resolveReadableUnder(root, clean) {
                    case None => None
                    case Some(real) =>
                        try {
                            region rc {
                                let linkOpts: Array[LinkOption, rc] = Array#{} @ rc;
                                let bytes = Files.readAllBytes(real);
                                let mtime = Files.getLastModifiedTime(real, linkOpts).toMillis();
                                let vec = unsafe Read[Global] as IO { Array.toVector(bytes) };
                                Some(StaticFiles.fileFromBytes(relPath, vec, mtime))
                            }
                        } catch {
                            case _: Exception => None
                        }
                }
        }

}
