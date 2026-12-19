pub mod Weft.TlsConfig {
    use Weft.Internal.TlsLoader
    use Weft.TlsConfig

    import javax.net.ssl.SSLContext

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
                TlsLoader.buildKeyStoreSslContext(
                    ksCfg#path,
                    ksCfg#storePassword,
                    ksCfg#keyPassword,
                    ksCfg#storeType,
                    ksCfg#reloadCheckIntervalMs,
                    ksCfg#logReloadEvents
                )
            case TlsConfig.Pem(pemCfg) =>
                TlsLoader.buildPemSslContext(
                    pemCfg#certPath,
                    pemCfg#keyPath,
                    pemCfg#reloadCheckIntervalMs,
                    pemCfg#logReloadEvents
                )
        }

}
