pub mod Weft.JobContract {
    use Util.Json
    use Weft.Codec
    use Weft.Codec.SchemaMeta
    use Weft.FormView
    use Weft.Job
    use Weft.Job.Spec
    use Weft.JobContract
    use Weft.JobContract.JobContractMeta
    use Weft.ValidationError
    use Weft.ValidationError.ValidationErrors
    use Weft.View

    ///
    /// First-class typed background job contract backed by a single `Weft.Codec[p]`.
    ///
    /// Mirrors `Weft.Endpoint[inp, out]` for asynchronous work: one contract value drives
    /// - Type-safe producer dispatch (`JobQueue.dispatchTyped`)
    /// - Type-safe worker implementation (`JobWorker.implement`)
    /// - Startup coverage verification (`JobWorker.verifyCoverage`)
    /// - Generative round-trip & negative boundary fuzzing (`ContractFuzz.assertJobContract`)
    /// - Validated operator enqueue & replay forms in `Weft.Admin.Ops`
    ///
    pub enum JobContract[p] {
        case JobContract({
            meta         = JobContractMeta,
            codec        = Codec[p],
            defaultQueue = String,
            maxAttempts  = Int32,
            delayMs      = Int64
        })
    }

    ///
    /// Type-erased metadata & contract-verification snapshot embedded in every `JobContract[p]`.
    /// Stored on `JobWorker.Registry` so `ContractFuzz` and `Weft.Admin.Ops` can inspect,
    /// fuzz, and render validated forms for heterogeneous job contracts.
    ///
    pub enum JobContractMeta {
        case JobContractMeta({
            kind             = String,
            queue            = String,
            summary          = String,
            maxAttempts      = Int32,
            delayMs          = Int64,
            payloadSchema    = SchemaMeta,
            examplePayload   = Json,
            samplePayload    = Int64 -> Json,
            invalidPayloads  = List[(String, Json)],
            verifyPayload    = Json -> Result[String, Unit],
            decodeFormToJson = Map[String, String] -> Result[ValidationErrors, Json],
            payloadToFormMap = Json -> Result[String, Map[String, String]],
            renderForm       = (Map[String, String], ValidationErrors, String) -> View
        })
    }

    // =========================================================================
    // Constructors & Builders
    // =========================================================================

    ///
    /// Creates a `JobContract[p]` for job `kind` backed by `codec` on the `"default"` queue
    /// with `maxAttempts = 3` and `delayMs = 0`.
    ///
    pub def make(kind: String, payloadCodec: Codec[p]): JobContract[p] = {
        let verifyFn = j -> match Codec.decode(payloadCodec, j) {
            case Ok(_)     => Ok(())
            case Err(errs) => Err(ValidationError.summary(errs))
        };
        let sampleFn = seed ->
            match Codec.samples(seed, 1, payloadCodec) {
                case v :: _ => Codec.encode(payloadCodec, v)
                case Nil    => Codec.example(payloadCodec)
            };
        let decodeFormFn = rawMap ->
            Codec.decodeFormMap(payloadCodec, rawMap)
                |> Result.map(v -> Codec.encode(payloadCodec, v));
        let payloadToFormFn = j ->
            match Codec.decode(payloadCodec, j) {
                case Ok(v)     => Ok(Codec.encodeFormMap(payloadCodec, v))
                case Err(errs) => Err(ValidationError.summary(errs))
            };
        let renderFormFn = (vals, errs, csrfTok) -> {
            let fv = FormView.fromMap(payloadCodec, vals, errs)
                |> FormView.withCsrf(csrfTok)
                |> FormView.withIdPrefix("job-${kind}-");
            View.frag(Vector#{
                FormView.errorSummary(fv),
                FormView.autoFields(fv)
            })
        };
        let m = JobContractMeta.JobContractMeta({
            kind             = kind,
            queue            = "default",
            summary          = "Background job '${kind}'",
            maxAttempts      = 3,
            delayMs          = 0i64,
            payloadSchema    = Codec.schemaMeta(payloadCodec),
            examplePayload   = Codec.example(payloadCodec),
            samplePayload    = sampleFn,
            invalidPayloads  = Codec.invalidExamples(payloadCodec),
            verifyPayload    = verifyFn,
            decodeFormToJson = decodeFormFn,
            payloadToFormMap = payloadToFormFn,
            renderForm       = renderFormFn
        });
        JobContract.JobContract({
            meta         = m,
            codec        = payloadCodec,
            defaultQueue = "default",
            maxAttempts  = 3,
            delayMs      = 0i64
        })
    }

    pub def withQueue(q: String, c: JobContract[p]): JobContract[p] = {
        let JobContract.JobContract(r) = c;
        let JobContractMeta.JobContractMeta(m) = r#meta;
        JobContract.JobContract({
            meta         = JobContractMeta.JobContractMeta({ queue = q | m }),
            defaultQueue = q
            | r
        })
    }

    pub def withMaxAttempts(n: Int32, c: JobContract[p]): JobContract[p] = {
        let clamped = Int32.max(1, n);
        let JobContract.JobContract(r) = c;
        let JobContractMeta.JobContractMeta(m) = r#meta;
        JobContract.JobContract({
            meta        = JobContractMeta.JobContractMeta({ maxAttempts = clamped | m }),
            maxAttempts = clamped
            | r
        })
    }

    pub def withDelayMs(ms: Int64, c: JobContract[p]): JobContract[p] = {
        let clamped = Int64.max(0i64, ms);
        let JobContract.JobContract(r) = c;
        let JobContractMeta.JobContractMeta(m) = r#meta;
        JobContract.JobContract({
            meta    = JobContractMeta.JobContractMeta({ delayMs = clamped | m }),
            delayMs = clamped
            | r
        })
    }

    pub def withSummary(text: String, c: JobContract[p]): JobContract[p] = {
        let JobContract.JobContract(r) = c;
        let JobContractMeta.JobContractMeta(m) = r#meta;
        JobContract.JobContract({
            meta = JobContractMeta.JobContractMeta({ summary = text | m })
            | r
        })
    }

    // =========================================================================
    // Accessors & Runtime Bridges
    // =========================================================================

    pub def meta(c: JobContract[p]): JobContractMeta = let JobContract.JobContract(r) = c; r#meta
    pub def codec(c: JobContract[p]): Codec[p]       = let JobContract.JobContract(r) = c; r#codec
    pub def kind(c: JobContract[p]): String          = metaKind(meta(c))
    pub def queue(c: JobContract[p]): String         = let JobContract.JobContract(r) = c; r#defaultQueue
    pub def maxAttempts(c: JobContract[p]): Int32    = let JobContract.JobContract(r) = c; r#maxAttempts
    pub def delayMs(c: JobContract[p]): Int64        = let JobContract.JobContract(r) = c; r#delayMs
    pub def summary(c: JobContract[p]): String       = metaSummary(meta(c))

    pub def encodePayload(c: JobContract[p], payload: p): Json =
        Codec.encode(codec(c), payload)

    pub def decodePayload(c: JobContract[p], raw: Json): Result[ValidationErrors, p] =
        Codec.decode(codec(c), raw)

    pub def decodeJob(c: JobContract[p], job: Job): Result[ValidationErrors, p] =
        decodePayload(c, Job.payload(job))

    ///
    /// Builds a `Job.Spec` from a typed `payload` using the contract's `kind`, `queue`,
    /// `maxAttempts`, and default `delayMs`.
    ///
    pub def toSpec(payload: p, c: JobContract[p]): Spec =
        Job.spec(kind(c), encodePayload(c, payload))
            |> Job.withQueue(queue(c))
            |> Job.withMaxAttempts(maxAttempts(c))
            |> Job.withDelayMs(delayMs(c))

    pub def toSpecIn(delay: Int64, payload: p, c: JobContract[p]): Spec =
        toSpec(payload, c) |> Job.withDelayMs(delay)

    pub def toSpecUnique(uniqueKey: String, payload: p, c: JobContract[p]): Spec =
        toSpec(payload, c) |> Job.withUniqueKey(uniqueKey)

    // =========================================================================
    // Type-Erased JobContractMeta Accessors
    // =========================================================================

    pub def metaKind(m: JobContractMeta): String                           = let JobContractMeta.JobContractMeta(r) = m; r#kind
    pub def metaQueue(m: JobContractMeta): String                          = let JobContractMeta.JobContractMeta(r) = m; r#queue
    pub def metaSummary(m: JobContractMeta): String                        = let JobContractMeta.JobContractMeta(r) = m; r#summary
    pub def metaMaxAttempts(m: JobContractMeta): Int32                     = let JobContractMeta.JobContractMeta(r) = m; r#maxAttempts
    pub def metaDelayMs(m: JobContractMeta): Int64                         = let JobContractMeta.JobContractMeta(r) = m; r#delayMs
    pub def metaPayloadSchema(m: JobContractMeta): SchemaMeta              = let JobContractMeta.JobContractMeta(r) = m; r#payloadSchema
    pub def metaExamplePayload(m: JobContractMeta): Json                   = let JobContractMeta.JobContractMeta(r) = m; r#examplePayload
    pub def metaInvalidPayloads(m: JobContractMeta): List[(String, Json)]  = let JobContractMeta.JobContractMeta(r) = m; r#invalidPayloads

    pub def metaSamplePayload(seed: Int64, m: JobContractMeta): Json = {
        let JobContractMeta.JobContractMeta(r) = m;
        (r#samplePayload)(seed)
    }

    pub def metaVerifyPayload(j: Json, m: JobContractMeta): Result[String, Unit] = {
        let JobContractMeta.JobContractMeta(r) = m;
        (r#verifyPayload)(j)
    }

    pub def metaDecodeFormToJson(rawForm: Map[String, String], m: JobContractMeta): Result[ValidationErrors, Json] = {
        let JobContractMeta.JobContractMeta(r) = m;
        (r#decodeFormToJson)(rawForm)
    }

    pub def metaPayloadToFormMap(j: Json, m: JobContractMeta): Result[String, Map[String, String]] = {
        let JobContractMeta.JobContractMeta(r) = m;
        (r#payloadToFormMap)(j)
    }

    pub def metaRenderForm(vals: Map[String, String], errs: ValidationErrors, csrfTok: String, m: JobContractMeta): View = {
        let JobContractMeta.JobContractMeta(r) = m;
        (r#renderForm)(vals, errs, csrfTok)
    }

    pub def metaToSpecFromJson(payloadJson: Json, m: JobContractMeta): Spec =
        Job.spec(metaKind(m), payloadJson)
            |> Job.withQueue(metaQueue(m))
            |> Job.withMaxAttempts(metaMaxAttempts(m))
            |> Job.withDelayMs(metaDelayMs(m))

}
