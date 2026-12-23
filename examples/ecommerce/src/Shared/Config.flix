pub mod Shared.Config {
    use weft::Weft.Env
    use weft::Weft.S3Storage
    use weft::Weft.S3Storage.S3Config

    pub enum StorageBackend {
        case LocalDir(String)
        case S3(S3Config)
    }

    ///
    /// Gateway-agnostic payment provider selection.
    /// Swap payment processors purely via environment configuration without touching commerce code.
    ///
    pub enum PaymentProvider {
        case Sandbox(String)                         // webhookSecret (dev/test only)
        case Manual(String)                          // webhookSecret (COD / bank transfer / invoice)
        case Stripe(String, String)                  // secretKey, webhookSecret
        case Razorpay(String, String, String)        // keyId, keySecret, webhookSecret
        case GenericHttp(String, String, String, String) // providerSlug, baseUrl, apiKey, webhookSecret
    }

    pub enum MailerProvider {
        case Logging
        case Resend(String)
    }

    pub type alias StoreConfig = {
        appEnv            = String,
        port              = Int32,
        baseUrl           = String,
        databaseUrl       = String,
        databaseUrlExplicit = Bool,
        dbMaxConnections  = Int32,
        sessionSecret     = String,
        publicDir         = String,
        seedDemo          = Bool,
        storageBackend    = StorageBackend,
        paymentProvider   = PaymentProvider,
        mailerProvider    = MailerProvider,
        paymentWebhookSec = String
    }

    pub def defaultDevSecret(): String = "dev-only-change-me-in-production"

    pub def loadFromEnv(): StoreConfig \ Sys.Env = {
        let appEnv = Env.getOrDefault("APP_ENV", "development") |> String.toLowerCase |> String.trim;
        let port = Env.getIntOrDefault("PORT", 8080);
        let baseUrl = Env.getOrDefault("BASE_URL", "http://127.0.0.1:${port}");
        let nonEmpty = key -> Env.get(key) |> Option.filter(s -> not String.isEmpty(String.trim(s)));
        let (databaseUrl, databaseUrlExplicit) = match nonEmpty("DATABASE_URL") {
            case Some(u) => (u, true)
            case None =>
                let pgUser = match nonEmpty("PGUSER") {
                    case Some(u) => u
                    case None => match nonEmpty("USER") {
                        case Some(u) => u
                        case None    => "postgres"
                    }
                };
                ("postgres://${pgUser}@127.0.0.1:5432/weft_commerce", false)
        };
        let maxConns = Env.getIntOrDefault("DB_MAX_CONNECTIONS", 10);
        let sessionSecret = Env.getOrDefault("SESSION_SECRET", defaultDevSecret());
        let publicDir = Env.getOrDefault("PUBLIC_DIR", "public");
        let uploadsDir = Env.getOrDefault("UPLOADS_DIR", "uploads");
        let seedDemoDefault = appEnv != "production";
        let seedDemo = match Env.get("SEED_DEMO") {
            case Some(raw) =>
                let v = String.toLowerCase(String.trim(raw));
                v == "1" or v == "true" or v == "yes"
            case None => seedDemoDefault
        };

        let storageBackend =
            if (String.toLowerCase(Env.getOrDefault("STORAGE_BACKEND", "local")) == "s3") {
                let endpoint = Env.getOrDefault("S3_ENDPOINT", "https://s3.us-east-1.amazonaws.com");
                let regionName = Env.getOrDefault("S3_REGION", "us-east-1");
                let bucket = Env.getOrDefault("S3_BUCKET", "store-media");
                let accessKey = Env.getOrDefault("S3_ACCESS_KEY_ID", "");
                let secretKey = Env.getOrDefault("S3_SECRET_ACCESS_KEY", "");
                StorageBackend.S3(S3Storage.make(endpoint, regionName, bucket, accessKey, secretKey))
            } else {
                StorageBackend.LocalDir(uploadsDir)
            };

        let nonEmptyEnv = key -> Env.get(key) |> Option.filter(s -> not String.isEmpty(String.trim(s)));
        let firstSome = (a, b) -> match a { case Some(v) => Some(v) case None => b };
        let webhookSec = nonEmptyEnv("PAYMENT_WEBHOOK_SECRET")
            |> (o -> firstSome(o, nonEmptyEnv("STRIPE_WEBHOOK_SECRET")))
            |> (o -> firstSome(o, nonEmptyEnv("RAZORPAY_WEBHOOK_SECRET")))
            |> Option.getWithDefault("whsec_dev_local_payment_secret");

        let providerRaw = nonEmptyEnv("PAYMENT_PROVIDER")
            |> (o -> firstSome(o, nonEmptyEnv("PAYMENT_MODE")))
            |> Option.getWithDefault("auto")
            |> String.toLowerCase
            |> String.trim;

        let stripeKeyOpt = nonEmptyEnv("STRIPE_SECRET_KEY");
        let rzpKeyIdOpt = nonEmptyEnv("RAZORPAY_KEY_ID");
        let rzpKeySecOpt = nonEmptyEnv("RAZORPAY_KEY_SECRET");
        let customUrlOpt = nonEmptyEnv("PAYMENT_API_BASE_URL");
        let customKeyOpt = nonEmptyEnv("PAYMENT_API_KEY");
        let customName = Env.getOrDefault("PAYMENT_PROVIDER_NAME", "custom");

        let paymentProvider = match providerRaw {
            case "manual"   => PaymentProvider.Manual(webhookSec)
            case "sandbox"  => PaymentProvider.Sandbox(webhookSec)
            case "stripe"   => PaymentProvider.Stripe(Option.getWithDefault("", stripeKeyOpt), webhookSec)
            case "razorpay" => PaymentProvider.Razorpay(Option.getWithDefault("", rzpKeyIdOpt), Option.getWithDefault("", rzpKeySecOpt), webhookSec)
            case "custom"   => PaymentProvider.GenericHttp(customName, Option.getWithDefault("", customUrlOpt), Option.getWithDefault("", customKeyOpt), webhookSec)
            case "http"     => PaymentProvider.GenericHttp(customName, Option.getWithDefault("", customUrlOpt), Option.getWithDefault("", customKeyOpt), webhookSec)
            case _ =>
                match customUrlOpt {
                    case Some(u) => PaymentProvider.GenericHttp(customName, u, Option.getWithDefault("", customKeyOpt), webhookSec)
                    case None =>
                        match stripeKeyOpt {
                            case Some(sk) => PaymentProvider.Stripe(sk, webhookSec)
                            case None =>
                                match (rzpKeyIdOpt, rzpKeySecOpt) {
                                    case (Some(kid), Some(ksec)) => PaymentProvider.Razorpay(kid, ksec, webhookSec)
                                    case _                       => PaymentProvider.Sandbox(webhookSec)
                                }
                        }
                }
        };

        let mailerProvider = match nonEmptyEnv("RESEND_API_KEY") {
            case Some(k) => MailerProvider.Resend(k)
            case None    => MailerProvider.Logging
        };

        {
            appEnv              = appEnv,
            port                = port,
            baseUrl             = baseUrl,
            databaseUrl         = databaseUrl,
            databaseUrlExplicit = databaseUrlExplicit,
            dbMaxConnections    = maxConns,
            sessionSecret     = sessionSecret,
            publicDir         = publicDir,
            seedDemo          = seedDemo,
            storageBackend    = storageBackend,
            paymentProvider   = paymentProvider,
            mailerProvider    = mailerProvider,
            paymentWebhookSec = webhookSec
        }
    }

    pub def paymentProviderLabel(p: PaymentProvider): String = match p {
        case PaymentProvider.Sandbox(_)              => "sandbox"
        case PaymentProvider.Manual(_)               => "manual"
        case PaymentProvider.Stripe(_, _)            => "stripe"
        case PaymentProvider.Razorpay(_, _, _)       => "razorpay"
        case PaymentProvider.GenericHttp(slug, _, _, _) => "http:${slug}"
    }

    ///
    /// Production safety check:
    /// - Refuses insecure default/short `SESSION_SECRET` in `APP_ENV=production`.
    /// - Refuses `PaymentProvider.Sandbox` in `APP_ENV=production`.
    /// - Verifies required credentials for the selected payment gateway.
    ///
    pub def validateForStartup(cfg: StoreConfig): Result[String, Unit] =
        if (cfg#appEnv == "production" and (cfg#sessionSecret == defaultDevSecret() or String.length(cfg#sessionSecret) < 24))
            Err("APP_ENV=production requires SESSION_SECRET to be set to a random string of at least 24 characters.")
        else
            match cfg#paymentProvider {
                case PaymentProvider.Sandbox(_) if cfg#appEnv == "production" =>
                    Err("APP_ENV=production cannot use PAYMENT_PROVIDER=sandbox. Configure stripe, razorpay, custom, or manual.")
                case PaymentProvider.Stripe(sk, _) if String.isEmpty(String.trim(sk)) =>
                    Err("PAYMENT_PROVIDER=stripe requires STRIPE_SECRET_KEY.")
                case PaymentProvider.Razorpay(kid, ksec, _) if String.isEmpty(String.trim(kid)) or String.isEmpty(String.trim(ksec)) =>
                    Err("PAYMENT_PROVIDER=razorpay requires RAZORPAY_KEY_ID and RAZORPAY_KEY_SECRET.")
                case PaymentProvider.GenericHttp(_, baseUrl, _, _) if String.isEmpty(String.trim(baseUrl)) =>
                    Err("PAYMENT_PROVIDER=custom requires PAYMENT_API_BASE_URL.")
                case _ => Ok(())
            }

}
