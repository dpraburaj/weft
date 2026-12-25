pub mod Weft.Internal.TlsLoader {
    use Weft.Body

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
    import java.security.PublicKey
    import java.security.SecureRandom
    import java.security.Signature
    import java.security.cert.Certificate
    import java.security.cert.CertificateFactory
    import java.security.cert.X509Certificate
    import java.security.spec.PKCS8EncodedKeySpec
    import java.util.Base64
    import java.util.Objects
    import java.util.concurrent.ConcurrentHashMap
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
    /// Builds an initialized `javax.net.ssl.SSLContext` backed by a PKCS12 or JKS keystore,
    /// optionally wrapped in a hot-reloading `X509ExtendedKeyManager`.
    ///
    pub def buildKeyStoreSslContext(
        path: String,
        storePassword: String,
        keyPassword: String,
        storeType: String,
        reloadCheckIntervalMs: Option[Int64],
        logReloadEvents: Bool
    ): Result[String, SSLContext] \ IO = {
        let loader = () -> loadKeyStoreX509KeyManager(
            path,
            storePassword,
            keyPassword,
            storeType
        );
        let stampFn = () -> filesStamp(path :: Nil);
        buildManagedSslContext(path, reloadCheckIntervalMs, logReloadEvents, stampFn, loader)
    }

    ///
    /// Builds a hot-reloading `X509ExtendedKeyManager` backed by PEM cert/key files.
    ///
    pub def buildPemKeyManager(
        certPath: String,
        keyPath: String,
        reloadCheckIntervalMs: Option[Int64],
        logReloadEvents: Bool
    ): Result[String, X509ExtendedKeyManager] \ IO = {
        let loader = () -> loadPemX509KeyManager(certPath, keyPath);
        let stampFn = () -> filesStamp(certPath :: keyPath :: Nil);
        match loader() {
            case Err(msg) => Err("TLS configuration error (${certPath}): ${msg}")
            case Ok(initialKm) =>
                match reloadCheckIntervalMs {
                    case None             => Ok(initialKm)
                    case Some(intervalMs) => Ok(makeReloadingKeyManager(certPath, intervalMs, logReloadEvents, initialKm, stampFn, loader))
                }
        }
    }

    ///
    /// Builds an initialized `javax.net.ssl.SSLContext` backed by a PEM certificate chain file
    /// and an unencrypted private key file, optionally wrapped in a hot-reloading
    /// `X509ExtendedKeyManager`.
    ///
    pub def buildPemSslContext(
        certPath: String,
        keyPath: String,
        reloadCheckIntervalMs: Option[Int64],
        logReloadEvents: Bool
    ): Result[String, SSLContext] \ IO = {
        let loader = () -> loadPemX509KeyManager(certPath, keyPath);
        let stampFn = () -> filesStamp(certPath :: keyPath :: Nil);
        buildManagedSslContext(certPath, reloadCheckIntervalMs, logReloadEvents, stampFn, loader)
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
                        let defaultTrust: Array[TrustManager, rc] = unchecked_cast(null as Array[TrustManager, rc]);
                        sslCtx.init(kms, defaultTrust, new SecureRandom())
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
        let genCounter = new AtomicLong(1i64);
        let kmByGen: ConcurrentHashMap[String, X509ExtendedKeyManager] = new ConcurrentHashMap();
        let _ = kmByGen.put("1", initialKm);
        let currentGenRef = new AtomicReference("1");
        let kmRef = new AtomicReference(initialKm);
        let stampRef = new AtomicReference(stampFn());
        let checkIntervalNanos = Int64.max(1i64, checkIntervalMs) * 1000000i64;
        let lastCheckNanosRef = new AtomicLong(System.nanoTime());
        let reloadLock = new ReentrantLock();

        def maybeReload(): Unit \ IO = {
            let nowNanos = System.nanoTime();
            let prevNanos = lastCheckNanosRef.get();
            if ((nowNanos - prevNanos) >= checkIntervalNanos) {
                if (reloadLock.tryLock()) {
                    try {
                        let now2 = System.nanoTime();
                        if ((now2 - lastCheckNanosRef.get()) >= checkIntervalNanos) {
                            lastCheckNanosRef.set(now2);
                            let nextStamp = stampFn();
                            let prevStamp: String = stampRef.get();
                            if (nextStamp != prevStamp) {
                                match loader() {
                                    case Ok(freshKm) =>
                                        let nextGen = genCounter.incrementAndGet();
                                        let nextGenKey = "${nextGen}";
                                        let _ = kmByGen.put(nextGenKey, freshKm);
                                        kmRef.set(freshKm);
                                        currentGenRef.set(nextGenKey);
                                        stampRef.set(nextStamp);
                                        // Retain recent generations so in-flight handshakes never lose their pinned KM
                                        let pruneBefore = nextGen - 4i64;
                                        if (pruneBefore > 0i64) {
                                            let _ = kmByGen.remove("${pruneBefore}");
                                            ()
                                        } else ();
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

        def snapshot(): (String, X509ExtendedKeyManager) \ IO = {
            maybeReload();
            let gen: String = currentGenRef.get();
            let km = kmByGen.get(gen);
            if (Objects.isNull(km)) (gen, kmRef.get()) else (gen, km)
        };

        def tagAlias(gen: String, rawAlias: String): String =
            if (Objects.isNull(rawAlias)) rawAlias
            else "__weft_gen_${gen}__:${rawAlias}";

        def resolveAlias(keyAlias: String): (X509ExtendedKeyManager, String) \ IO =
            if (Objects.isNull(keyAlias) or not String.startsWith({prefix = "__weft_gen_"}, keyAlias)) {
                (kmRef.get(), keyAlias)
            } else {
                match String.indexOfLeft({substr = "__:"}, keyAlias) {
                    case None => (kmRef.get(), keyAlias)
                    case Some(sepIdx) =>
                        let gen = String.slice({start = 11}, {end = sepIdx}, keyAlias);
                        let innerAlias = String.sliceRight({start = sepIdx + 3}, keyAlias);
                        let pinned = kmByGen.get(gen);
                        if (Objects.isNull(pinned)) (kmRef.get(), innerAlias) else (pinned, innerAlias)
                }
            };

        new X509ExtendedKeyManager {
            def getClientAliases(_this: X509ExtendedKeyManager, keyType: String, issuers: Array[JPrincipal, Global]): Array[String, Global] \ IO = {
                let (_, km) = snapshot();
                km.getClientAliases(keyType, issuers)
            }

            def chooseClientAlias(_this: X509ExtendedKeyManager, keyType: Array[String, Global], issuers: Array[JPrincipal, Global], socket: Socket): String \ IO = {
                let (gen, km) = snapshot();
                tagAlias(gen, km.chooseClientAlias(keyType, issuers, socket))
            }

            def chooseEngineClientAlias(_this: X509ExtendedKeyManager, keyType: Array[String, Global], issuers: Array[JPrincipal, Global], engine: SSLEngine): String \ IO = {
                let (gen, km) = snapshot();
                tagAlias(gen, km.chooseEngineClientAlias(keyType, issuers, engine))
            }

            def getServerAliases(_this: X509ExtendedKeyManager, keyType: String, issuers: Array[JPrincipal, Global]): Array[String, Global] \ IO = {
                let (_, km) = snapshot();
                km.getServerAliases(keyType, issuers)
            }

            def chooseServerAlias(_this: X509ExtendedKeyManager, keyType: String, issuers: Array[JPrincipal, Global], socket: Socket): String \ IO = {
                let (gen, km) = snapshot();
                tagAlias(gen, km.chooseServerAlias(keyType, issuers, socket))
            }

            def chooseEngineServerAlias(_this: X509ExtendedKeyManager, keyType: String, issuers: Array[JPrincipal, Global], engine: SSLEngine): String \ IO = {
                let (gen, km) = snapshot();
                tagAlias(gen, km.chooseEngineServerAlias(keyType, issuers, engine))
            }

            def getCertificateChain(_this: X509ExtendedKeyManager, keyAlias: String): Array[X509Certificate, Global] \ IO = {
                let (km, inner) = resolveAlias(keyAlias);
                km.getCertificateChain(inner)
            }

            def getPrivateKey(_this: X509ExtendedKeyManager, keyAlias: String): PrivateKey \ IO = {
                let (km, inner) = resolveAlias(keyAlias);
                km.getPrivateKey(inner)
            }
        }
    }

    def filesStamp(paths: List[String]): String \ IO =
        paths
            |> List.map(p -> {
                try {
                    region rc {
                        let emptyParts: Array[String, rc] = Array#{} @ rc;
                        let pathObj = Paths.get(p, emptyParts);
                        let bytes = Files.readAllBytes(pathObj);
                        let hex = Weft.Crypto.hexEncode(Weft.Crypto.sha256(unsafe Read[Global] as IO { Array.toVector(bytes) }));
                        "${Array.length(bytes)}:${hex}"
                    }
                } catch {
                    case _: Exception =>
                        let f = new JFile(p);
                        "${f.lastModified()}:${f.length()}"
                }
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

    def verifyCertificateMatchesKey(cert: Certificate, privKey: PrivateKey): Result[String, Unit] \ IO =
        try {
            let pubKey: PublicKey = cert.getPublicKey();
            let algUpper = String.toUpperCase(privKey.getAlgorithm());
            let sigAlgOpt =
                if (algUpper == "RSA") Some("SHA256withRSA")
                else if (algUpper == "EC" or algUpper == "ECDSA") Some("SHA256withECDSA")
                else if (algUpper == "ED25519") Some("Ed25519")
                else if (algUpper == "ED448") Some("Ed448")
                else if (algUpper == "EDDSA") Some("EdDSA")
                else None;
            match sigAlgOpt {
                case None => Ok(())
                case Some(sigAlg) =>
                    region rc {
                        let probe = Vector.toArray(rc, Body.utf8Bytes("weft-tls-keypair-check"));
                        let signer = Signature.getInstance(sigAlg);
                        signer.initSign(privKey);
                        signer.update(probe);
                        let sigBytes = signer.sign();
                        let verifier = Signature.getInstance(sigAlg);
                        verifier.initVerify(pubKey);
                        verifier.update(probe);
                        if (verifier.verify(sigBytes))
                            Ok(())
                        else
                            Err("PEM certificate public key does not match private key")
                    }
            }
        } catch {
            case _: Exception =>
                Err("PEM certificate public key does not match private key")
        }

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
                    let firstCert: Certificate = unsafe Read[Global] as IO { Array.get(0, certs) };
                    match verifyCertificateMatchesKey(firstCert, privKey) {
                        case Err(mismatchErr) => Err(mismatchErr)
                        case Ok(()) =>
                            let ks = KeyStore.getInstance("PKCS12");
                            let emptyChars = "".toCharArray();
                            let nullStream: FileInputStream = unchecked_cast(null as FileInputStream);
                            ks.load(nullStream, emptyChars);
                            ks.setKeyEntry("weft", privKey, emptyChars, certs);
                            extractX509KeyManager(ks, emptyChars)
                    }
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
