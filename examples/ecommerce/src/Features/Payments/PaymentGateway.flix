pub mod Features.Payments.PaymentGateway {
    use Features.Payments.PaymentGateway
    use weft::Weft.Body
    use weft::Weft.Crypto
    use weft::Weft.Json

    ///
    /// Payment-gateway-agnostic algebraic effect.
    ///
    /// The commerce core (`OrderStore`, `CheckoutFeature`, `PaymentWebhookFeature`) depends ONLY
    /// on this effect and normalized types — never on any specific PSP (Stripe, Razorpay, PayPal,
    /// Adyen, Square, or custom gateway). Swap providers by changing the handler at the composition edge.
    ///
    pub eff PaymentGateway {
        def providerName(): String
        def charge(
            amountCents: Int64,
            currencyCode: String,
            paymentMethod: String,
            paymentToken: String,
            idempotencyKey: Option[String],
            description: String
        ): Result[String, PaymentChargeResult]
        def capture(gatewayRef: String, amountCents: Int64): Result[String, PaymentChargeResult]
        def refund(gatewayRef: String, amountCents: Int64, reason: String): Result[String, PaymentChargeResult]
        def verifyAndParseWebhook(
            provider: String,
            rawPayload: String,
            headers: List[(String, String)]
        ): Result[PaymentWebhookError, NormalizedPaymentEvent]
    }

    pub type alias PaymentChargeResult = {
        gateway    = String,
        gatewayRef = String,
        kind       = String,
        status     = String
    }

    ///
    /// Canonical, provider-independent payment lifecycle event kinds.
    /// Each gateway driver maps its native webhook event names into one of these variants.
    ///
    pub enum PaymentWebhookEventKind with Eq, ToString {
        case PaymentSucceeded
        case PaymentAuthorized
        case PaymentFailed
        case PaymentRefunded
        case UnknownEvent(String)
    }

    ///
    /// Provider-agnostic normalized webhook event returned by `PaymentGateway.verifyAndParseWebhook`.
    ///
    pub type alias NormalizedPaymentEvent = {
        provider    = String,
        eventType   = String,
        kind        = PaymentWebhookEventKind,
        gatewayRef  = String,
        orderId     = Option[Int64],
        amountCents = Int64
    }

    pub enum PaymentWebhookError with Eq, ToString {
        case InvalidSignature(String)
        case InvalidPayload(String)
    }

    pub type alias PaymentWebhookReceipt = {
        provider  = String,
        eventType = String,
        applied   = Bool
    }

    // =========================================================================
    // Shared Provider-Agnostic HMAC & Header Helpers
    // =========================================================================

    ///
    /// Case-insensitive header lookup over `(name, value)` pairs.
    ///
    pub def headerLookup(target: String, headers: List[(String, String)]): Option[String] = {
        let lower = String.toLowerCase(target);
        List.findMap(match (k, v) ->
            if (String.toLowerCase(k) == lower) Some(v) else None
        , headers)
    }

    ///
    /// Signs a payload using timestamped HMAC-SHA256 (`t=<ts>,v1=<hex>`), compatible with
    /// standard payment webhook schemes (including Stripe and Generic HTTP gateways).
    ///
    pub def signTimestampedHmac(webhookSecret: String, timestampSec: Int64, rawPayload: String): String = {
        let sig = Crypto.hmacSha256Hex(webhookSecret, "${timestampSec}.${rawPayload}");
        "t=${timestampSec},v1=${sig}"
    }

    ///
    /// Constant-time verification of timestamped HMAC-SHA256 headers (`t=<ts>,v1=<hex>`).
    ///
    pub def verifyTimestampedHmac(webhookSecret: String, rawPayload: String, sigHeader: String): Bool = {
        let parts = String.splitOn({substr = ","}, sigHeader) |> List.map(String.trim);
        let tsOpt = List.findMap(p -> String.stripPrefix({substr = "t="}, p), parts);
        let v1Sigs = List.filterMap(p -> String.stripPrefix({substr = "v1="}, p), parts);
        match (tsOpt, v1Sigs) {
            case (Some(ts), sigs) if not List.isEmpty(sigs) =>
                let signedPayload = "${ts}.${rawPayload}";
                List.exists(sigHex ->
                    Crypto.verifyHmacHex(webhookSecret, Body.utf8Bytes(signedPayload), sigHex)
                , sigs)
            case _ => false
        }
    }

    ///
    /// Signs a raw payload with plain hex HMAC-SHA256 (used by Razorpay and simple webhook adapters).
    ///
    pub def signRawHmac(webhookSecret: String, rawPayload: String): String =
        Crypto.hmacSha256Hex(webhookSecret, rawPayload)

    ///
    /// Constant-time verification of plain hex HMAC-SHA256 headers.
    ///
    pub def verifyRawHmac(webhookSecret: String, rawPayload: String, sigHex: String): Bool =
        if (String.isEmpty(String.trim(sigHex))) false
        else Crypto.verifyHmacHex(webhookSecret, Body.utf8Bytes(rawPayload), String.trim(sigHex))

    ///
    /// Verifies either timestamped (`t=...,v1=...`) or raw hex HMAC-SHA256 signatures.
    ///
    pub def verifyFlexibleHmac(webhookSecret: String, rawPayload: String, sigHeader: String): Bool =
        if (String.contains({substr = "v1="}, sigHeader))
            verifyTimestampedHmac(webhookSecret, rawPayload, sigHeader)
        else
            verifyRawHmac(webhookSecret, rawPayload, sigHeader)

    ///
    /// Parses the canonical gateway-agnostic JSON webhook schema:
    /// `{"event": "payment.succeeded", "gatewayRef": "...", "orderId": 123, "amountCents": 2200}`
    ///
    pub def parseGenericWebhookJson(
        provider: String,
        rawPayload: String
    ): Result[PaymentWebhookError, NormalizedPaymentEvent] =
        match Json.parse(rawPayload) {
            case Err(e) => Err(PaymentWebhookError.InvalidPayload("Invalid JSON payload: ${e}"))
            case Ok(j) =>
                let evType = jsonStr("event", j);
                let gwRef = jsonStr("gatewayRef", j);
                let oidOpt = Json.getField("orderId", j) |> Option.flatMap(v -> match v {
                    case Json.JString(s) => Int64.fromString(s)
                    case _               => Json.asInt64(v)
                });
                let amtCents = Json.getField("amountCents", j)
                    |> Option.flatMap(Json.asInt64)
                    |> Option.getWithDefault(0i64);
                let kind = match evType {
                    case "payment.succeeded"  => PaymentWebhookEventKind.PaymentSucceeded
                    case "payment.captured"   => PaymentWebhookEventKind.PaymentSucceeded
                    case "payment.authorized" => PaymentWebhookEventKind.PaymentAuthorized
                    case "payment.failed"     => PaymentWebhookEventKind.PaymentFailed
                    case "payment.refunded"   => PaymentWebhookEventKind.PaymentRefunded
                    case other                => PaymentWebhookEventKind.UnknownEvent(other)
                };
                Ok({
                    provider    = provider,
                    eventType   = evType,
                    kind        = kind,
                    gatewayRef  = gwRef,
                    orderId     = oidOpt,
                    amountCents = amtCents
                })
        }

    pub def verifyAndParseGenericWebhook(
        webhookSecret: String,
        provider: String,
        rawPayload: String,
        headers: List[(String, String)]
    ): Result[PaymentWebhookError, NormalizedPaymentEvent] = {
        let sigHeader = match headerLookup("X-Payment-Signature", headers) {
            case Some(v) => v
            case None    => headerLookup("X-Webhook-Signature", headers) |> Option.getWithDefault("")
        };
        if (not verifyFlexibleHmac(webhookSecret, rawPayload, sigHeader))
            Err(PaymentWebhookError.InvalidSignature("Invalid X-Payment-Signature HMAC for provider '${provider}'"))
        else
            parseGenericWebhookJson(provider, rawPayload)
    }

    pub def jsonStr(k: String, j: Json): String =
        match Json.getField(k, j) {
            case Some(Json.JString(s)) => s
            case _                     => ""
        }

    // =========================================================================
    // Manual / Offline / COD / Bank Transfer Handler
    // =========================================================================

    pub def runManual(webhookSecret: String, f: Unit -> a \ ef): a \ (ef - PaymentGateway) =
        region rc {
            let seqRef = Ref.fresh(rc, 2000i64);
            run {
                f()
            } with handler PaymentGateway {
                def providerName(k) = k("manual")
                def charge(amountCents, _currency, _pm, _tok, _idem, _desc, k) = {
                    let n = Ref.get(seqRef);
                    Ref.put(n + 1i64, seqRef);
                    if (amountCents <= 0i64)
                        k(Ok({ gateway = "gift_card", gatewayRef = "gc_${n}", kind = "sale", status = "succeeded" }))
                    else
                        k(Ok({ gateway = "manual", gatewayRef = "manual_${n}", kind = "authorization", status = "pending" }))
                }
                def capture(gatewayRef, _amountCents, k) = {
                    let n = Ref.get(seqRef);
                    Ref.put(n + 1i64, seqRef);
                    k(Ok({ gateway = "manual", gatewayRef = "${gatewayRef}_paid_${n}", kind = "capture", status = "succeeded" }))
                }
                def refund(gatewayRef, _amountCents, _reason, k) = {
                    let n = Ref.get(seqRef);
                    Ref.put(n + 1i64, seqRef);
                    k(Ok({ gateway = "manual", gatewayRef = "manual_ref_${n}_${gatewayRef}", kind = "refund", status = "succeeded" }))
                }
                def verifyAndParseWebhook(provider, rawPayload, headers, k) =
                    k(verifyAndParseGenericWebhook(webhookSecret, provider, rawPayload, headers))
            }
        }

}
