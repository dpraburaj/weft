pub mod Weft.TlsConfig {
    use Weft.Body
    use Weft.TlsConfig

    import java.util.Objects
    import java.io.ByteArrayInputStream
    import java.io.{File => JFile}
    import java.io.FileInputStream
    import java.lang.Exception
    import java.lang.System
    import java.lang.Throwable
    import java.net.Socket
    import java.nio.file.Files
    import java.nio.file.Paths
    import java.security.KeyFactory
    import java.security.KeyStore
    import java.security.{Principal => JPrincipal}
    import java.security.PrivateKey
    import java.security.SecureRandom
    import java.security.cert.Certificate
    import java.security.cert.CertificateFactory
    import java.security.cert.X509Certificate
    import java.security.spec.PKCS8EncodedKeySpec
    import java.util.Base64
    import java.util.concurrent.atomic.AtomicLong
    import java.util.concurrent.atomic.AtomicReference
    import java.util.concurrent.locks.ReentrantLock
    import java.util.logging.{Logger => JulLogger}
    import javax.net.ssl.KeyManager
    import javax.net.ssl.KeyManagerFactory
    import javax.net.ssl.SSLContext
    import javax.net.ssl.SSLEngine
    import javax.net.ssl.TrustManager
    import javax.net.ssl.X509ExtendedKeyManager

    ///
    /// TLS / HTTPS configuration for `Weft.Server`.
    ///
    /// Supports:
    /// - Direct PEM certificate chain + private key files (`TlsConfig.pem`, supporting RSA PKCS#8,
    ///   RSA PKCS#1, EC, and EdDSA keys — no `keytool` conversion required)
    /// - PKCS12 (`.p12` / `.pfx`) and JKS keystores (`TlsConfig.pkcs12`, `TlsConfig.jks`)
    /// - Zero-downtime hot certificate reloading (`TlsConfig.withAutoReload`) that detects updated
    ///   files on disk and swaps key material atomically for new TLS handshakes while preserving
    ///   the last-known-good certificate on malformed/partial updates
    /// - Pre-built `javax.net.ssl.SSLContext` (`TlsConfig.fromSslContext`) for custom trust stores / mTLS
    ///
    pub enum TlsConfig {
        case KeyStore({
            path                  = String,
            storePassword         = String,
            keyPassword           = String,
            storeType             = String,
            reloadCheckIntervalMs = Option[Int64],
            logReloadEvents       = Bool
        })
        case Pem({
            certPath              = String,
            keyPath               = String,
            reloadCheckIntervalMs = Option[Int64],
            logReloadEvents       = Bool
        })
        case Context(SSLContext)
    }

    ///
    /// Configures TLS directly from PEM files: a certificate (or fullchain) `.pem`/`.crt` file
    /// and an unencrypted private key `.pem`/`.key` file (PKCS#8 RSA/EC/EdDSA or PKCS#1 RSA).
    ///
    pub def pem(certPath: String, keyPath: String): TlsConfig =
        TlsConfig.Pem({
            certPath              = certPath,
            keyPath               = keyPath,
            reloadCheckIntervalMs = None,
            logReloadEvents       = true
        })

    ///
    /// Configures TLS from a PKCS12 keystore (`.p12` / `.pfx`) with a single password.
    ///
    pub def pkcs12(path: String, password: String): TlsConfig =
        TlsConfig.KeyStore({
            path                  = path,
            storePassword         = password,
            keyPassword           = password,
            storeType             = "PKCS12",
            reloadCheckIntervalMs = None,
            logReloadEvents       = true
        })

    ///
    /// Configures TLS from a Java KeyStore (`.jks`) with separate store and key passwords.
    ///
    pub def jks(path: String, storePassword: String, keyPassword: String): TlsConfig =
        TlsConfig.KeyStore({
            path                  = path,
            storePassword         = storePassword,
            keyPassword           = keyPassword,
            storeType             = "JKS",
            reloadCheckIntervalMs = None,
            logReloadEvents       = true
        })

    ///
    /// Enables zero-downtime certificate hot reloading for file-backed `TlsConfig` values
    /// (`pem`, `pkcs12`, `jks`). Checks file timestamps/sizes at most once every
    /// `checkIntervalMs` milliseconds during incoming TLS handshakes and atomically swaps
    /// in renewed certificates without restarting the server.
    ///
    pub def withAutoReload(checkIntervalMs: Int64, cfg: TlsConfig): TlsConfig = {
        let safeMs = Int64.max(50i64, checkIntervalMs);
        match cfg {
            case TlsConfig.Pem(r)      => TlsConfig.Pem({ reloadCheckIntervalMs = Some(safeMs) | r })
            case TlsConfig.KeyStore(r) => TlsConfig.KeyStore({ reloadCheckIntervalMs = Some(safeMs) | r })
            case TlsConfig.Context(_)  => cfg
        }
    }

    ///
    /// Controls whether certificate hot-reload successes/warnings are logged to JUL (`weft.tls`).
    /// Enabled (`true`) by default; disable in tests that intentionally exercise corrupt cert reloads.
    ///
    pub def withLogReloadEvents(flag: Bool, cfg: TlsConfig): TlsConfig =
        match cfg {
            case TlsConfig.Pem(r)      => TlsConfig.Pem({ logReloadEvents = flag | r })
            case TlsConfig.KeyStore(r) => TlsConfig.KeyStore({ logReloadEvents = flag | r })
            case TlsConfig.Context(_)  => cfg
        }

    ///
    /// Configures TLS from a pre-initialized `javax.net.ssl.SSLContext`.
    ///
    pub def fromSslContext(ctx: SSLContext): TlsConfig =
        TlsConfig.Context(ctx)

    ///
    /// Builds an initialized `javax.net.ssl.SSLContext` from `cfg`.
    ///
    pub def buildSslContext(cfg: TlsConfig): Result[String, SSLContext] \ IO =
        match cfg {
            case TlsConfig.Context(ctx) =>
                Ok(ctx)
            case TlsConfig.KeyStore(ksCfg) =>
                let loader = () -> loadKeyStoreX509KeyManager(
                    ksCfg#path,
                    ksCfg#storePassword,
                    ksCfg#keyPassword,
                    ksCfg#storeType
                );
                let stampFn = () -> filesStamp(ksCfg#path :: Nil);
                buildManagedSslContext(ksCfg#path, ksCfg#reloadCheckIntervalMs, ksCfg#logReloadEvents, stampFn, loader)
            case TlsConfig.Pem(pemCfg) =>
                let loader = () -> loadPemX509KeyManager(pemCfg#certPath, pemCfg#keyPath);
                let stampFn = () -> filesStamp(pemCfg#certPath :: pemCfg#keyPath :: Nil);
                buildManagedSslContext(pemCfg#certPath, pemCfg#reloadCheckIntervalMs, pemCfg#logReloadEvents, stampFn, loader)
        }

    // --- Managed & Hot-Reloading SSLContext Construction ---

    def buildManagedSslContext(
        label: String,
        reloadIntervalOpt: Option[Int64],
        logReloadEvents: Bool,
        stampFn: Unit -> String \ IO,
        loader: Unit -> Result[String, X509ExtendedKeyManager] \ IO
    ): Result[String, SSLContext] \ IO =
        match loader() {
            case Err(msg) => Err("TLS configuration error (${label}): ${msg}")
            case Ok(initialKm) =>
                try {
                    let effectiveKm: KeyManager = match reloadIntervalOpt {
                        case None =>
                            checked_cast(initialKm)
                        case Some(intervalMs) =>
                            checked_cast(makeReloadingKeyManager(label, intervalMs, logReloadEvents, initialKm, stampFn, loader))
                    };
                    let sslCtx = SSLContext.getInstance("TLS");
                    region rc {
                        let kms: Array[KeyManager, rc] = Array#{effectiveKm} @ rc;
                        let emptyTrust: Array[TrustManager, rc] = Array#{} @ rc;
                        sslCtx.init(kms, emptyTrust, new SecureRandom())
                    };
                    Ok(sslCtx)
                } catch {
                    case ex: Exception =>
                        let rawMsg = ex.getMessage();
                        let msg = if (Objects.isNull(rawMsg)) "Failed to initialize TLS SSLContext" else rawMsg;
                        Err("TLS configuration error (${label}): ${msg}")
                }
        }

    def makeReloadingKeyManager(
        label: String,
        checkIntervalMs: Int64,
        logReloadEvents: Bool,
        initialKm: X509ExtendedKeyManager,
        stampFn: Unit -> String \ IO,
        loader: Unit -> Result[String, X509ExtendedKeyManager] \ IO
    ): X509ExtendedKeyManager \ IO = {
        let kmRef = new AtomicReference(initialKm);
        let stampRef = new AtomicReference(stampFn());
        let lastCheckRef = new AtomicLong(System.currentTimeMillis());
        let reloadLock = new ReentrantLock();

        def maybeReload(): Unit \ IO = {
            let now = System.currentTimeMillis();
            let prev = lastCheckRef.get();
            if ((now - prev) >= checkIntervalMs) {
                if (reloadLock.tryLock()) {
                    try {
                        let now2 = System.currentTimeMillis();
                        if ((now2 - lastCheckRef.get()) >= checkIntervalMs) {
                            lastCheckRef.set(now2);
                            let nextStamp = stampFn();
                            let prevStamp: String = stampRef.get();
                            if (nextStamp != prevStamp) {
                                match loader() {
                                    case Ok(freshKm) =>
                                        kmRef.set(freshKm);
                                        stampRef.set(nextStamp);
                                        if (logReloadEvents)
                                            JulLogger.getLogger("weft.tls").info("Reloaded TLS certificate from ${label}")
                                        else ()
                                    case Err(errMsg) =>
                                        if (logReloadEvents)
                                            JulLogger.getLogger("weft.tls").warning(
                                                "Failed to reload TLS certificate from ${label} (keeping previous cert): ${errMsg}"
                                            )
                                        else ()
                                }
                            } else ()
                        } else ();
                        reloadLock.unlock()
                    } catch {
                        case ex: Exception =>
                            reloadLock.unlock();
                            if (logReloadEvents) {
                                let rawMsg = ex.getMessage();
                                let m = if (Objects.isNull(rawMsg)) "Unexpected reload error" else rawMsg;
                                JulLogger.getLogger("weft.tls").warning(
                                    "Failed to reload TLS certificate from ${label} (keeping previous cert): ${m}"
                                )
                            } else ()
                        case ex: Throwable =>
                            reloadLock.unlock();
                            throw ex
                    }
                } else ()
            } else ()
        };

        def current(): X509ExtendedKeyManager \ IO = {
            maybeReload();
            kmRef.get()
        };

        new X509ExtendedKeyManager {
            def getClientAliases(_this: X509ExtendedKeyManager, keyType: String, issuers: Array[JPrincipal, Global]): Array[String, Global] \ IO =
                current().getClientAliases(keyType, issuers)

            def chooseClientAlias(_this: X509ExtendedKeyManager, keyType: Array[String, Global], issuers: Array[JPrincipal, Global], socket: Socket): String \ IO =
                current().chooseClientAlias(keyType, issuers, socket)

            def chooseEngineClientAlias(_this: X509ExtendedKeyManager, keyType: Array[String, Global], issuers: Array[JPrincipal, Global], engine: SSLEngine): String \ IO =
                current().chooseEngineClientAlias(keyType, issuers, engine)

            def getServerAliases(_this: X509ExtendedKeyManager, keyType: String, issuers: Array[JPrincipal, Global]): Array[String, Global] \ IO =
                current().getServerAliases(keyType, issuers)

            def chooseServerAlias(_this: X509ExtendedKeyManager, keyType: String, issuers: Array[JPrincipal, Global], socket: Socket): String \ IO =
                current().chooseServerAlias(keyType, issuers, socket)

            def chooseEngineServerAlias(_this: X509ExtendedKeyManager, keyType: String, issuers: Array[JPrincipal, Global], engine: SSLEngine): String \ IO =
                current().chooseEngineServerAlias(keyType, issuers, engine)

            def getCertificateChain(_this: X509ExtendedKeyManager, keyAlias: String): Array[X509Certificate, Global] \ IO =
                current().getCertificateChain(keyAlias)

            def getPrivateKey(_this: X509ExtendedKeyManager, keyAlias: String): PrivateKey \ IO =
                current().getPrivateKey(keyAlias)
        }
    }

    def filesStamp(paths: List[String]): String \ IO =
        paths
            |> List.map(p -> {
                let f = new JFile(p);
                "${f.lastModified()}:${f.length()}"
            })
            |> String.intercalate("|")

    // --- KeyStore (PKCS12 / JKS) Loader ---

    def loadKeyStoreX509KeyManager(
        path: String,
        storePassword: String,
        keyPassword: String,
        storeType: String
    ): Result[String, X509ExtendedKeyManager] \ IO =
        try {
            let ks = KeyStore.getInstance(storeType);
            let storeChars = storePassword.toCharArray();
            let keyChars = keyPassword.toCharArray();
            let fis = new FileInputStream(path);
            try {
                ks.load(fis, storeChars);
                fis.close()
            } catch {
                case ex: Exception =>
                    try { fis.close() } catch { case _: Exception => () };
                    throw ex
            };
            extractX509KeyManager(ks, keyChars)
        } catch {
            case ex: Exception =>
                let rawMsg = ex.getMessage();
                Err(if (Objects.isNull(rawMsg)) "Failed to load keystore" else rawMsg)
        }

    // --- PEM Certificate Chain + Private Key Loader ---

    def loadPemX509KeyManager(certPath: String, keyPath: String): Result[String, X509ExtendedKeyManager] \ IO =
        try {
            let (certPem, keyPem): (String, String) = region rc {
                let emptyParts: Array[String, rc] = Array#{} @ rc;
                let cb = Files.readAllBytes(Paths.get(certPath, emptyParts));
                let kb = Files.readAllBytes(Paths.get(keyPath, emptyParts));
                (
                    Body.utf8String(unsafe Read[Global] as IO { Array.toVector(cb) }),
                    Body.utf8String(unsafe Read[Global] as IO { Array.toVector(kb) })
                )
            };
            match (parsePemCertificates(certPem), parsePemPrivateKey(keyPem)) {
                case (Err(e), _) => Err(e)
                case (_, Err(e)) => Err(e)
                case (Ok(certs), Ok(privKey)) =>
                    let ks = KeyStore.getInstance("PKCS12");
                    let emptyChars = "".toCharArray();
                    let nullStream: FileInputStream = unchecked_cast(null as FileInputStream);
                    ks.load(nullStream, emptyChars);
                    ks.setKeyEntry("weft", privKey, emptyChars, certs);
                    extractX509KeyManager(ks, emptyChars)
            }
        } catch {
            case ex: Exception =>
                let rawMsg = ex.getMessage();
                Err(if (Objects.isNull(rawMsg)) "Failed to load PEM certificate/key" else rawMsg)
        }

    def extractX509KeyManager(ks: KeyStore, keyPassword: Array[Char, Global]): Result[String, X509ExtendedKeyManager] \ IO = {
        let kmf = KeyManagerFactory.getInstance(KeyManagerFactory.getDefaultAlgorithm());
        kmf.init(ks, keyPassword);
        let kms = kmf.getKeyManagers();
        let len = Array.length(kms);
        def findX509(i: Int32): Option[X509ExtendedKeyManager] \ IO =
            if (i >= len)
                None
            else {
                let km = unsafe Read[Global] as IO { Array.get(i, kms) };
                try {
                    let x509: X509ExtendedKeyManager = unchecked_cast(km as X509ExtendedKeyManager);
                    Some(x509)
                } catch {
                    case _: Exception => findX509(i + 1)
                }
            };
        match findX509(0) {
            case Some(x509) => Ok(x509)
            case None       => Err("No X509ExtendedKeyManager found in KeyManagerFactory")
        }
    }

    def parsePemCertificates(pem: String): Result[String, Array[Certificate, Global]] \ IO = {
        let blocks = extractPemBlocks("CERTIFICATE", pem);
        if (List.isEmpty(blocks))
            Err("No CERTIFICATE PEM blocks found")
        else
            try {
                let cf = CertificateFactory.getInstance("X.509");
                let decoder = Base64.getMimeDecoder();
                let certs = List.map(b64 -> {
                    let der = decoder.decode(b64);
                    cf.generateCertificate(new ByteArrayInputStream(der))
                }, blocks);
                Ok(unsafe Write[Global] as IO { List.toArray(Global, certs) })
            } catch {
                case ex: Exception =>
                    let rawMsg = ex.getMessage();
                    Err("Invalid X.509 PEM certificate: ${if (Objects.isNull(rawMsg)) "parse error" else rawMsg}")
            }
    }

    def parsePemPrivateKey(pem: String): Result[String, PrivateKey] \ IO = {
        let pkcs8Blocks = extractPemBlocks("PRIVATE KEY", pem);
        let rsaPkcs1Blocks = extractPemBlocks("RSA PRIVATE KEY", pem);
        let encryptedBlocks = extractPemBlocks("ENCRYPTED PRIVATE KEY", pem);
        if (not List.isEmpty(encryptedBlocks))
            Err("Encrypted PEM private keys are not supported; supply an unencrypted PKCS#8 or PKCS#1 PEM key or use PKCS12")
        else
            match (pkcs8Blocks, rsaPkcs1Blocks) {
                case (b64 :: _, _) =>
                    try {
                        let der = Base64.getMimeDecoder().decode(b64);
                        decodePkcs8PrivateKey(der)
                    } catch {
                        case ex: Exception =>
                            let rawMsg = ex.getMessage();
                            Err("Invalid PKCS#8 PEM private key: ${if (Objects.isNull(rawMsg)) "decode error" else rawMsg}")
                    }
                case (Nil, b64 :: _) =>
                    try {
                        let pkcs1Der = Base64.getMimeDecoder().decode(b64);
                        let pkcs8Der = wrapPkcs1RsaInPkcs8(pkcs1Der);
                        decodePkcs8PrivateKey(pkcs8Der)
                    } catch {
                        case ex: Exception =>
                            let rawMsg = ex.getMessage();
                            Err("Invalid PKCS#1 RSA PEM private key: ${if (Objects.isNull(rawMsg)) "decode error" else rawMsg}")
                    }
                case (Nil, Nil) =>
                    Err("No PRIVATE KEY or RSA PRIVATE KEY PEM block found")
            }
    }

    def decodePkcs8PrivateKey(der: Array[Int8, Global]): Result[String, PrivateKey] \ IO = {
        let spec = new PKCS8EncodedKeySpec(der);
        let algos = "RSA" :: "EC" :: "EdDSA" :: Nil;
        def tryAlgos(xs: List[String]): Result[String, PrivateKey] \ IO = match xs {
            case Nil => Err("Unsupported or malformed PKCS#8 private key (tried RSA, EC, EdDSA)")
            case alg :: rest =>
                try {
                    Ok(KeyFactory.getInstance(alg).generatePrivate(spec))
                } catch {
                    case _: Exception => tryAlgos(rest)
                }
        };
        tryAlgos(algos)
    }

    ///
    /// Wraps raw ASN.1 DER PKCS#1 RSA private key bytes inside a standard PKCS#8
    /// PrivateKeyInfo envelope so JDK `KeyFactory.getInstance("RSA")` can parse it directly.
    ///
    def wrapPkcs1RsaInPkcs8(pkcs1: Array[Int8, Global]): Array[Int8, Global] \ IO = {
        let pkcs1Vec = unsafe Read[Global] as IO { Array.toVector(pkcs1) };
        let pkcs1Len = Vector.length(pkcs1Vec);
        // OCTET STRING wrapping pkcs1
        let octHeader = Vector.append(Vector#{0x04i8}, derEncodeLength(pkcs1Len));
        let octBody = Vector.append(octHeader, pkcs1Vec);
        // Version (INTEGER 0) + AlgorithmIdentifier (rsaEncryption OID 1.2.840.113549.1.1.1 + NULL)
        let prefix = Vector#{
            0x02i8, 0x01i8, 0x00i8,
            0x30i8, 0x0di8,
            0x06i8, 0x09i8, 0x2ai8, -122i8, 0x48i8, -122i8, -9i8, 0x0di8, 0x01i8, 0x01i8, 0x01i8,
            0x05i8, 0x00i8
        };
        let inner = Vector.append(prefix, octBody);
        let outerHeader = Vector.append(Vector#{0x30i8}, derEncodeLength(Vector.length(inner)));
        unsafe Write[Global] as IO { Vector.toArray(Global, Vector.append(outerHeader, inner)) }
    }

    def derEncodeLength(len: Int32): Vector[Int8] =
        if (len < 128)
            Vector#{toSignedByte(len)}
        else if (len < 256)
            Vector#{-127i8, toSignedByte(len)}
        else if (len < 65536)
            Vector#{
                -126i8,
                toSignedByte(Int32.logicalRightShift({ dist = 8 }, len)),
                toSignedByte(Int32.bitwiseAnd(len, 255))
            }
        else
            Vector#{
                -125i8,
                toSignedByte(Int32.logicalRightShift({ dist = 16 }, len)),
                toSignedByte(Int32.bitwiseAnd(Int32.logicalRightShift({ dist = 8 }, len), 255)),
                toSignedByte(Int32.bitwiseAnd(len, 255))
            }

    def toSignedByte(n: Int32): Int8 =
        if (n >= 128)
            Int32.clampToInt8(min = -128i8, max = 127i8, n - 256)
        else
            Int32.clampToInt8(min = -128i8, max = 127i8, n)

    def extractPemBlocks(label: String, pem: String): List[String] = {
        let beginMarker = "-----BEGIN ${label}-----";
        let endMarker = "-----END ${label}-----";
        let beginLen = String.length(beginMarker);
        let endLen = String.length(endMarker);
        def loop(rest: String, acc: List[String]): List[String] =
            match String.indexOfLeft({substr = beginMarker}, rest) {
                case None => List.reverse(acc)
                case Some(startIdx) =>
                    let afterBegin = String.sliceRight({start = startIdx + beginLen}, rest);
                    match String.indexOfLeft({substr = endMarker}, afterBegin) {
                        case None => List.reverse(acc)
                        case Some(endIdx) =>
                            let body = String.trim(String.sliceLeft({end = endIdx}, afterBegin));
                            let tail = String.sliceRight({start = endIdx + endLen}, afterBegin);
                            let nextAcc = if (String.isEmpty(body)) acc else body :: acc;
                            loop(tail, nextAcc)
                    }
            };
        loop(pem, Nil)
    }

}
