pub mod Weft.Env {
    use Weft.Validate

    ///
    /// Typed configuration and `.env` helpers built directly on Flix's standard `Sys.Env` effect.
    ///
    /// Production code uses `Sys.Env.runWithIO` (or `Env.runWithSystem` / `Env.runWithSystemAndDefaults`),
    /// while tests use `Env.runWithMap` (100% pure, zero `IO`).
    ///

    // --- Pure Readers ---

    ///
    /// Returns the raw environment variable value if present.
    ///
    pub def get(name: String): Option[String] \ Sys.Env =
        Sys.Env.getVar(name)

    ///
    /// Returns the trimmed environment variable value if present and non-empty.
    ///
    pub def getNonEmpty(name: String): Option[String] \ Sys.Env =
        match Sys.Env.getVar(name) {
            case Some(v) =>
                let t = String.trim(v);
                if (String.isEmpty(t)) None else Some(t)
            case None => None
        }

    pub def getOrDefault(name: String, defaultVal: String): String \ Sys.Env =
        Option.getWithDefault(defaultVal, getNonEmpty(name))

    pub def getIntOrDefault(name: String, defaultVal: Int32): Int32 \ Sys.Env =
        match getNonEmpty(name) |> Option.flatMap(Int32.fromString) {
            case Some(n) => n
            case None    => defaultVal
        }

    pub def getInt64OrDefault(name: String, defaultVal: Int64): Int64 \ Sys.Env =
        match getNonEmpty(name) |> Option.flatMap(Int64.fromString) {
            case Some(n) => n
            case None    => defaultVal
        }

    pub def getBoolOrDefault(name: String, defaultVal: Bool): Bool \ Sys.Env =
        match getNonEmpty(name) |> Option.map(String.toLowerCase) {
            case Some("true")  => true
            case Some("1")     => true
            case Some("yes")   => true
            case Some("on")    => true
            case Some("false") => false
            case Some("0")     => false
            case Some("no")    => false
            case Some("off")   => false
            case _             => defaultVal
        }

    // --- Startup Validation Helpers (compose with `Weft.Validate`) ---

    ///
    /// Reads a required non-empty environment variable, accumulating an error into `Validate`
    /// if missing or blank so all missing startup config keys are reported together!
    ///
    pub def require(name: String): String \ {Sys.Env, Validate} =
        match getNonEmpty(name) {
            case Some(v) => v
            case None =>
                Validate.addError(name, "Missing required environment variable '${name}'");
                ""
        }

    ///
    /// Reads a required 32-bit integer environment variable, accumulating into `Validate`.
    ///
    pub def requireInt(name: String): Int32 \ {Sys.Env, Validate} =
        match getNonEmpty(name) {
            case None =>
                Validate.addError(name, "Missing required environment variable '${name}'");
                0
            case Some(raw) => match Int32.fromString(raw) {
                case Some(n) => n
                case None =>
                    Validate.addError(name, "Environment variable '${name}' must be an integer, got '${raw}'");
                    0
            }
        }

    ///
    /// Pure `.env` file parser supporting `#` comments, optional `export ` prefixes,
    /// and single/double-quoted values.
    ///
    pub def parseDotEnv(content: String): Map[String, String] =
        String.splitOn({substr = "\n"}, content)
            |> List.foldLeft((acc, rawLine) -> {
                let trimmed = String.trim(rawLine);
                if (String.isEmpty(trimmed) or String.startsWith({prefix = "#"}, trimmed))
                    acc
                else {
                    let line = match String.stripPrefix({substr = "export "}, trimmed) {
                        case Some(rest) => String.trim(rest)
                        case None       => trimmed
                    };
                    match String.indexOfLeft({substr = "="}, line) {
                        case None => acc
                        case Some(idx) =>
                            let k = String.trim(String.sliceLeft({end = idx}, line));
                            let rawV = String.sliceRight({start = idx + 1}, line);
                            if (String.isEmpty(k))
                                acc
                            else
                                Map.insert(k, unquoteDotEnv(rawV), acc)
                    }
                }
            }, Map.empty())

    // --- Handlers (for Flix's `Sys.Env`) ---

    ///
    /// 100% pure handler for `Sys.Env` backed by an explicit `Map[String, String]`.
    ///
    pub def runWithMap(vars: Map[String, String], f: Unit -> a \ ef): a \ (ef - Sys.Env) =
        run {
            f()
        } with handler Sys.Env {
            def getArgs(k)                    = k(Nil)
            def getEnv(k)                     = k(vars)
            def getVar(name, k)               = k(Map.get(name, vars))
            def getProp(_, k)                 = k(None)
            def getOsName(k)                  = k(None)
            def getOsArch(k)                  = k(None)
            def getOsVersion(k)               = k(None)
            def getFileSeparator(k)           = k("/")
            def getPathSeparator(k)           = k(":")
            def getLineSeparator(k)           = k("\n")
            def getCurrentWorkingDirectory(k) = k(None)
            def getTemporaryDirectory(k)      = k(None)
            def getUserName(k)                = k(None)
            def getUserHomeDirectory(k)       = k(None)
            def getVirtualProcessors(k)       = k(1)
        }

    ///
    /// Production handler delegating directly to `Sys.Env.runWithIO`.
    ///
    pub def runWithSystem(f: Unit -> a \ ef): a \ (ef - Sys.Env) + IO =
        Sys.Env.runWithIO(f)

    ///
    /// Reads from `Sys.Env` first, falling back to `defaults` (e.g. parsed from `.env`).
    ///
    pub def runWithSystemAndDefaults(defaults: Map[String, String], f: Unit -> a \ ef): a \ (ef - Sys.Env) + IO =
        Sys.Env.runWithIO(() ->
            run {
                f()
            } with handler Sys.Env {
                def getArgs(k)                    = k(Sys.Env.getArgs())
                def getEnv(k)                     = k(Map.unionWithKey((_, _, sysV) -> sysV, defaults, Sys.Env.getEnv()))
                def getVar(name, k)               =
                    match Sys.Env.getVar(name) {
                        case Some(v) => k(Some(v))
                        case None    => k(Map.get(name, defaults))
                    }
                def getProp(name, k)              = k(Sys.Env.getProp(name))
                def getOsName(k)                  = k(Sys.Env.getOsName())
                def getOsArch(k)                  = k(Sys.Env.getOsArch())
                def getOsVersion(k)               = k(Sys.Env.getOsVersion())
                def getFileSeparator(k)           = k(Sys.Env.getFileSeparator())
                def getPathSeparator(k)           = k(Sys.Env.getPathSeparator())
                def getLineSeparator(k)           = k(Sys.Env.getLineSeparator())
                def getCurrentWorkingDirectory(k) = k(Sys.Env.getCurrentWorkingDirectory())
                def getTemporaryDirectory(k)      = k(Sys.Env.getTemporaryDirectory())
                def getUserName(k)                = k(Sys.Env.getUserName())
                def getUserHomeDirectory(k)       = k(Sys.Env.getUserHomeDirectory())
                def getVirtualProcessors(k)       = k(Sys.Env.getVirtualProcessors())
            }
        )

    // --- Internal Helpers ---

    def unquoteDotEnv(rawV: String): String = {
        let v = String.trim(rawV);
        let len = String.length(v);
        if (len == 0) ""
        else {
            let first = String.charAt(0, v);
            if (first == '"') {
                // Parse double-quoted value up to matching unescaped `"` (ignoring trailing inline `#` comment)
                region rc {
                    let sb = StringBuilder.empty(rc);
                    def scanDouble(i: Int32): Option[String] \ {Read[rc], Write[rc]} =
                        if (i >= len) None
                        else {
                            let c = String.charAt(i, v);
                            if (c == '"') Some(StringBuilder.toString(sb))
                            else if (c == '\\' and i + 1 < len) {
                                let nxt = String.charAt(i + 1, v);
                                let decoded = match nxt {
                                    case 'n'  => '\n'
                                    case 'r'  => '\r'
                                    case 't'  => '\t'
                                    case '"'  => '"'
                                    case '\\' => '\\'
                                    case _    => nxt
                                };
                                StringBuilder.append(decoded, sb);
                                scanDouble(i + 2)
                            } else {
                                StringBuilder.append(c, sb);
                                scanDouble(i + 1)
                            }
                        };
                    match scanDouble(1) {
                        case Some(parsed) => parsed
                        case None         => stripInlineComment(rawV)
                    }
                }
            } else if (first == '\'') {
                // Parse single-quoted literal up to matching `'` (ignoring trailing inline `#` comment)
                match String.indexOfLeft({substr = "'"}, String.drop(1, v)) {
                    case Some(relEnd) => String.slice({start = 1}, {end = 1 + relEnd}, v)
                    case None         => stripInlineComment(rawV)
                }
            } else {
                stripInlineComment(rawV)
            }
        }
    }

    def stripInlineComment(rawV: String): String = {
        let len = String.length(rawV);
        def findComment(i: Int32): Option[Int32] =
            if (i >= len) None
            else {
                let c = String.charAt(i, rawV);
                if (c == '#' and i > 0) {
                    let prev = String.charAt(i - 1, rawV);
                    if (prev == ' ' or prev == '\t') Some(i)
                    else findComment(i + 1)
                } else {
                    findComment(i + 1)
                }
            };
        match findComment(0) {
            case Some(idx) => String.trim(String.sliceLeft({end = idx}, rawV))
            case None      => String.trim(rawV)
        }
    }

}
