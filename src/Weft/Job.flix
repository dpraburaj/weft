pub mod Weft.Job {
    use Util.Json
    use Util.Json.Json.{JObject, JString}
    use Util.Json.ToJson
    use Weft.Job
    use Weft.Job.Spec
    use Weft.Job.Status

    ///
    /// Persisted/queued background job record.
    ///
    pub enum Job {
        case Job({
            id          = Int64,
            queue       = String,
            kind        = String,
            payload     = Json,
            status      = Status,
            attempts    = Int32,
            maxAttempts = Int32,
            runAtMs     = Int64,
            lastError   = Option[String],
            uniqueKey   = Option[String],
            traceparent = Option[String],
            createdAtMs = Int64,
            updatedAtMs = Int64
        })
    }

    ///
    /// Lifecycle state of a background job.
    ///
    pub enum Status with Eq, Order {
        case Pending
        case Running
        case Completed
        case Dead
    }

    ///
    /// Specification for enqueueing a new background job.
    ///
    pub enum Spec {
        case Spec({
            queue       = String,
            kind        = String,
            payload     = Json,
            delayMs     = Int64,
            maxAttempts = Int32,
            uniqueKey   = Option[String],
            traceparent = Option[String]
        })
    }

    instance Eq[Job] {
        pub def eq(a: Job, b: Job): Bool =
            let Job.Job(x) = a;
            let Job.Job(y) = b;
            x#id == y#id and
            x#queue == y#queue and
            x#kind == y#kind and
            x#payload == y#payload and
            x#status == y#status and
            x#attempts == y#attempts and
            x#maxAttempts == y#maxAttempts and
            x#runAtMs == y#runAtMs and
            x#lastError == y#lastError and
            x#uniqueKey == y#uniqueKey and
            x#traceparent == y#traceparent and
            x#createdAtMs == y#createdAtMs and
            x#updatedAtMs == y#updatedAtMs
    }

    instance ToString[Status] {
        pub def toString(s: Status): String = match s {
            case Status.Pending   => "pending"
            case Status.Running   => "running"
            case Status.Completed => "completed"
            case Status.Dead      => "dead"
        }
    }

    // --- Job Accessors & Serialization ---

    pub def id(j: Job): Int64                 = let Job.Job(r) = j; r#id
    pub def queue(j: Job): String             = let Job.Job(r) = j; r#queue
    pub def kind(j: Job): String              = let Job.Job(r) = j; r#kind
    pub def payload(j: Job): Json             = let Job.Job(r) = j; r#payload
    pub def status(j: Job): Status            = let Job.Job(r) = j; r#status
    pub def attempts(j: Job): Int32           = let Job.Job(r) = j; r#attempts
    pub def maxAttempts(j: Job): Int32        = let Job.Job(r) = j; r#maxAttempts
    pub def runAtMs(j: Job): Int64            = let Job.Job(r) = j; r#runAtMs
    pub def lastError(j: Job): Option[String] = let Job.Job(r) = j; r#lastError
    pub def uniqueKey(j: Job): Option[String]   = let Job.Job(r) = j; r#uniqueKey
    pub def traceparent(j: Job): Option[String] = let Job.Job(r) = j; r#traceparent
    pub def createdAtMs(j: Job): Int64          = let Job.Job(r) = j; r#createdAtMs
    pub def updatedAtMs(j: Job): Int64          = let Job.Job(r) = j; r#updatedAtMs

    pub def toJson(j: Job): Json =
        JObject(Map#{
            "id"          => ToJson.toJson(id(j)),
            "queue"       => JString(queue(j)),
            "kind"        => JString(kind(j)),
            "payload"     => payload(j),
            "status"      => JString("${status(j)}"),
            "attempts"    => ToJson.toJson(attempts(j)),
            "maxAttempts" => ToJson.toJson(maxAttempts(j)),
            "runAtMs"     => ToJson.toJson(runAtMs(j)),
            "lastError"   => ToJson.toJson(lastError(j)),
            "uniqueKey"   => ToJson.toJson(uniqueKey(j)),
            "traceparent" => ToJson.toJson(traceparent(j)),
            "createdAtMs" => ToJson.toJson(createdAtMs(j)),
            "updatedAtMs" => ToJson.toJson(updatedAtMs(j))
        })

    // --- Status Helpers ---

    pub def parseStatus(s: String): Option[Status] = match String.toLowerCase(String.trim(s)) {
        case "pending"   => Some(Status.Pending)
        case "running"   => Some(Status.Running)
        case "completed" => Some(Status.Completed)
        case "dead"      => Some(Status.Dead)
        case _           => None
    }

    // --- Job Spec Constructors, Builders & Accessors ---

    ///
    /// Creates a `Job.Spec` on the `"default"` queue with 0ms delay and `maxAttempts = 3`.
    ///
    pub def spec(kind: String, payload: Json): Spec =
        Spec.Spec({
            queue       = "default",
            kind        = kind,
            payload     = payload,
            delayMs     = 0i64,
            maxAttempts = 3,
            uniqueKey   = None,
            traceparent = None
        })

    pub def withQueue(q: String, s: Spec): Spec =
        let Spec.Spec(r) = s;
        Spec.Spec({ queue = q | r })

    pub def withDelayMs(ms: Int64, s: Spec): Spec =
        let Spec.Spec(r) = s;
        Spec.Spec({ delayMs = Int64.max(0i64, ms) | r })

    pub def withMaxAttempts(n: Int32, s: Spec): Spec =
        let Spec.Spec(r) = s;
        Spec.Spec({ maxAttempts = Int32.max(1, n) | r })

    ///
    /// Attaches an idempotency/deduplication key. If a `Pending` or `Running` job
    /// with the same `uniqueKey` already exists, `JobStore.insertJob` returns the
    /// existing job instead of inserting a duplicate.
    ///
    pub def withUniqueKey(key: String, s: Spec): Spec =
        let Spec.Spec(r) = s;
        Spec.Spec({ uniqueKey = Some(key) | r })

    ///
    /// Attaches a W3C `traceparent` header string to `s` so async workers can link
    /// their consumer span directly to the originating HTTP / producer trace.
    ///
    pub def withTraceparent(tp: String, s: Spec): Spec =
        let Spec.Spec(r) = s;
        Spec.Spec({ traceparent = Some(tp) | r })

    pub def specQueue(s: Spec): String               = let Spec.Spec(r) = s; r#queue
    pub def specKind(s: Spec): String                = let Spec.Spec(r) = s; r#kind
    pub def specPayload(s: Spec): Json               = let Spec.Spec(r) = s; r#payload
    pub def specDelayMs(s: Spec): Int64              = let Spec.Spec(r) = s; r#delayMs
    pub def specMaxAttempts(s: Spec): Int32          = let Spec.Spec(r) = s; r#maxAttempts
    pub def specUniqueKey(s: Spec): Option[String]   = let Spec.Spec(r) = s; r#uniqueKey
    pub def specTraceparent(s: Spec): Option[String] = let Spec.Spec(r) = s; r#traceparent

}
