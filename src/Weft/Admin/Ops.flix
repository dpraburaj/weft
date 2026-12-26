pub mod Weft.Admin.Ops {
    use Time.Clock
    use Util.Json
    use Weft.Admin.Action
    use Weft.Admin.Audit
    use Weft.Admin.Field
    use Weft.Admin.Filter
    use Weft.Admin.Resource
    use Weft.Admin.Resource.AdminPanel
    use Weft.Admin.Types
    use Weft.Admin.Types.ActionOutcome
    use Weft.Admin.Types.DetailCard
    use Weft.Admin.Types.Perm
    use Weft.Admin.Types.SiteContext
    use Weft.Admin.Types.Tone
    use Weft.Admin.Ui
    use Weft.Db
    use Weft.DbError
    use Weft.Health
    use Weft.HttpError
    use Weft.Job
    use Weft.Job.{Status => JobStatus}
    use Weft.JobContract
    use Weft.JobContract.JobContractMeta
    use Weft.JobStore
    use Weft.Req
    use Weft.Response
    use Weft.Router
    use Weft.Schedule
    use Weft.Schedule.Task
    use Weft.ScheduleStore
    use Weft.Session
    use Weft.Status
    use Weft.Url
    use Weft.ValidationError
    use Weft.View

    // =========================================================================
    // 1. Background Jobs Queue Panel (`JobStore` + `Clock`)
    // =========================================================================

    def jobTone(st: JobStatus): Tone = match st {
        case JobStatus.Pending   => Tone.Info
        case JobStatus.Running   => Tone.Primary
        case JobStatus.Completed => Tone.Success
        case JobStatus.Dead      => Tone.Danger
    }

    def jobMatchesSearch(term: String, j: Job): Bool =
        if (String.isEmpty(term)) true
        else {
            let low = String.toLowerCase(term);
            String.contains({substr = low}, String.toLowerCase(Job.kind(j))) or
            String.contains({substr = low}, String.toLowerCase(Job.queue(j))) or
            String.contains({substr = low}, "${Job.id(j)}") or
            match Job.lastError(j) {
                case Some(err) => String.contains({substr = low}, String.toLowerCase(err))
                case None      => false
            }
        }

    ///
    /// Built-in operational panel for inspecting, filtering, retrying, and dead-lettering
    /// background jobs managed by `Weft.JobStore`.
    ///
    pub def jobsPanel(): AdminPanel[{JobStore, Clock}] =
        jobsPanelWithContracts(Nil)

    ///
    /// Built-in operational panel for `Weft.JobStore` enhanced with typed `JobContractMeta`
    /// verification: adds a `"Clone & Re-enqueue (Validated)"` action that verifies the job's
    /// payload against its registered `JobContract` `Codec` before creating a fresh pending job.
    ///
    pub def jobsPanelWithContracts(contracts: List[JobContractMeta]): AdminPanel[{JobStore, Clock}] = {
        let contractByKind = List.foldLeft((acc, cm) ->
            Map.insert(JobContract.metaKind(cm), cm, acc),
            Map.empty(),
            contracts
        );
        let listFn = (_actor, lq) -> {
            let statusOpt = Types.queryFilter("status", lq) |> Option.flatMap(Job.parseStatus);
            let queueOpt = Types.queryFilter("queue", lq);
            let allJobs = JobStore.listJobs(queueOpt, statusOpt);
            let searchTerm = Types.querySearch(lq);
            let filtered = List.filter(j -> jobMatchesSearch(searchTerm, j), allJobs);
            let total = Int32.toInt64(List.length(filtered));
            let lim = Types.queryPerPage(lq);
            let off = (Types.queryPage(lq) - 1) * lim;
            let slice = filtered |> List.drop(off) |> List.take(lim);

            // Live status facet counts across all jobs matching current queue + search
            let allForStatus = JobStore.listJobs(queueOpt, None)
                |> List.filter(j -> jobMatchesSearch(searchTerm, j));
            let stCounts = List.foldLeft((m, j) -> {
                let k = "${Job.status(j)}";
                Map.insert(k, Map.getWithDefault(k, 0i64, m) + 1i64, m)
            }, Map.empty(), allForStatus);
            let facets = Map.singleton("status", stCounts);
            Types.makeListResult(slice, total, Types.queryPage(lq), lim)
                |> Types.withFacetCounts(facets)
        };

        let getFn = (_actor, id) -> JobStore.findJob(id);

        let retryAction = Action.make("retry", "Retry Now", j -> {
            if (Job.status(j) == JobStatus.Dead or Job.status(j) == JobStatus.Pending) {
                let now = Clock.now();
                JobStore.markRetry(Job.id(j), now, "Manually requeued via Admin Console", now);
                ActionOutcome.OkMessage("Job #${Job.id(j)} (${Job.kind(j)}) requeued for immediate execution.")
            } else {
                ActionOutcome.ErrMessage("Only Pending or Dead jobs can be retried (current status: ${Job.status(j)}).")
            }
        })
            |> Action.withTone(Tone.Primary)
            |> Action.visibleWhen(j -> Job.status(j) == JobStatus.Dead or Job.status(j) == JobStatus.Pending);

        let replayValidatedAction = Action.make("replay_typed", "Clone & Re-enqueue", j -> {
            match Map.get(Job.kind(j), contractByKind) {
                case None =>
                    ActionOutcome.ErrMessage("No JobContract registered for kind '${Job.kind(j)}'.")
                case Some(cm) =>
                    match JobContract.metaVerifyPayload(Job.payload(j), cm) {
                        case Err(err) =>
                            ActionOutcome.ErrMessage("Payload failed '${Job.kind(j)}' contract validation: ${err}")
                        case Ok(()) =>
                            let spec0 = JobContract.metaToSpecFromJson(Job.payload(j), cm)
                                |> Job.withQueue(Job.queue(j));
                            let spec = match Job.traceparent(j) {
                                case Some(tp) => Job.withTraceparent(tp, spec0)
                                case None     => spec0
                            };
                            let created = JobStore.insertJob(spec, Clock.now());
                            ActionOutcome.OkMessage("Validated & cloned into Job #${Job.id(created)} (${Job.kind(created)}).")
                    }
            }
        })
            |> Action.withTone(Tone.Neutral)
            |> Action.visibleWhen(j -> Map.memberOf(Job.kind(j), contractByKind));

        let markDeadAction = Action.confirm("mark_dead", "Mark Dead", "Move this job to dead-letter?", j -> {
            if (Job.status(j) == JobStatus.Pending or Job.status(j) == JobStatus.Running) {
                let now = Clock.now();
                JobStore.markDead(Job.id(j), "Marked dead via Admin Console", now);
                ActionOutcome.OkMessage("Job #${Job.id(j)} moved to dead-letter.")
            } else {
                ActionOutcome.ErrMessage("Only Pending or Running jobs can be marked dead (current status: ${Job.status(j)}).")
            }
        })
            |> Action.withTone(Tone.Danger)
            |> Action.visibleWhen(j -> Job.status(j) == JobStatus.Pending or Job.status(j) == JobStatus.Running);

        let bulkRetry = Action.bulk("retry_selected", "Retry Selected", ids -> {
            let now = Clock.now();
            let count = List.foldLeft((acc, jid) -> {
                match JobStore.findJob(jid) {
                    case Some(j) if Job.status(j) == JobStatus.Dead or Job.status(j) == JobStatus.Pending =>
                        JobStore.markRetry(jid, now, "Bulk requeued via Admin Console", now);
                        acc + 1
                    case _ => acc
                }
            }, 0, ids);
            ActionOutcome.OkMessage("Requeued ${count} eligible job(s).")
        }) |> Action.bulkWithTone(Tone.Primary);

        let res: Resource[Int64, Job, Unit, {JobStore, Clock}] =
            Resource.make("_jobs", "Background Jobs", "Job", j -> "${Job.id(j)}", Int64.fromString, listFn, getFn)
                |> Resource.withDescription("Inspect queued, running, completed, and dead-letter jobs.")
                |> Resource.withBadge("Ops")
                |> Resource.withRowTitle(j -> "Job #${Job.id(j)} · ${Job.kind(j)}")
                |> Resource.withSearchable(true)
                |> Resource.withColumns(
                    Field.link("id", "ID", j -> "#${Job.id(j)}") ::
                    Field.code("queue", "Queue", Job.queue) ::
                    Field.text("kind", "Kind", Job.kind) ::
                    Field.badge("status", "Status", j -> jobTone(Job.status(j)), j -> "${Job.status(j)}") ::
                    Field.text("attempts", "Attempts", j -> "${Job.attempts(j)} / ${Job.maxAttempts(j)}") ::
                    Field.timestampMs("run_at", "Run At", Job.runAtMs) ::
                    Field.truncate("error", "Last Error", 48, j -> Option.getWithDefault("—", Job.lastError(j))) ::
                    Nil
                )
                |> Resource.withFilter(Filter.enumFacet("status", "Status", "pending" :: "running" :: "completed" :: "dead" :: Nil))
                |> Resource.withFilter(Filter.textContains("queue", "Queue"))
                |> Resource.withDetailHeader(j ->
                    Types.detailMetaWithBadge("Job #${Job.id(j)} · ${Job.kind(j)}", jobTone(Job.status(j)), "${Job.status(j)}")
                        |> Types.withDetailSubtitle("Queue: ${Job.queue(j)} · Attempts: ${Job.attempts(j)} / ${Job.maxAttempts(j)}")
                )
                |> Resource.withDetailCards(j ->
                    Types.detailCardKv("Metadata",
                        ("Queue", Job.queue(j)) ::
                        ("Kind", Job.kind(j)) ::
                        ("Unique Key", Option.getWithDefault("—", Job.uniqueKey(j))) ::
                        ("Traceparent", Option.getWithDefault("—", Job.traceparent(j))) ::
                        ("Scheduled Run", Types.formatUtcTimestampMs(Job.runAtMs(j))) ::
                        ("Created", Types.formatUtcTimestampMs(Job.createdAtMs(j))) ::
                        ("Updated", Types.formatUtcTimestampMs(Job.updatedAtMs(j))) ::
                        Nil
                    ) ::
                    DetailCard.DetailCard({
                        title = "Payload & Error",
                        rows  =
                            ("Payload", View.pre(Vector#{ View.code(Vector#{ View.text(Json.toCompactString(Job.payload(j))) }) })) ::
                            ("Last Error", View.text(Option.getWithDefault("None", Job.lastError(j)))) ::
                            Nil
                    }) ::
                    Nil
                )
                |> Resource.withRowAction(retryAction)
                |> Resource.withRowAction(replayValidatedAction)
                |> Resource.withRowAction(markDeadAction)
                |> Resource.withBulkAction(bulkRetry)
                |> Resource.withCsvExport;

        Resource.toPanel(res)
    }

    ///
    /// Built-in operational panel listing typed `JobContractMeta` definitions (e.g. from
    /// `JobWorker.contracts(reg)`) with `Codec`-validated HTML forms to enqueue jobs safely
    /// from the Admin Console (`422` inline field errors on invalid input).
    ///
    pub def jobContractsPanel(contracts: List[JobContractMeta]): AdminPanel[{JobStore, Clock}] = {
        let byKind = List.foldLeft((acc, cm) ->
            Map.insert(JobContract.metaKind(cm), cm, acc),
            Map.empty(),
            contracts
        );
        Resource.customPanel(
            "_job_contracts",
            "Job Contracts",
            Some("Inspect typed JobContracts and enqueue validated background jobs."),
            Some("Ops"),
            getCtx -> {
                let handleList = () -> {
                    let ctx = getCtx();
                    if (not Types.can("_job_contracts", Perm.View, ctx)) HttpError.forbidden("Forbidden") else ();
                    let SiteContext.SiteContext(c) = ctx;
                    let base = "${c#basePath}/_job_contracts";
                    let rowsView = List.map(cm -> {
                        let k = JobContract.metaKind(cm);
                        let enqUrl = "${base}/${Url.encodePathSegment(k)}/enqueue";
                        View.tr(Vector#{
                            View.td(Vector#{ View.code(Vector#{ View.cls("wa-code"), View.text(k) }) }),
                            View.td(Vector#{ View.code(Vector#{ View.cls("wa-code"), View.text(JobContract.metaQueue(cm)) }) }),
                            View.td(Vector#{ View.span(Vector#{ View.cls("wa-num"), View.text("${JobContract.metaMaxAttempts(cm)}") }) }),
                            View.td(Vector#{ View.text(JobContract.metaSummary(cm)) }),
                            View.td(Vector#{
                                View.cls("wa-right"),
                                View.a(Vector#{ View.cls("wa-btn wa-btn-primary wa-btn-xs"), View.href(enqUrl), View.text("Enqueue…") })
                            })
                        })
                    }, contracts);
                    let body = View.frag(Vector#{
                        View.div(Vector#{
                            View.cls("wa-page-head"),
                            View.div(Vector#{
                                View.h1Text("Job Contracts"),
                                View.p(Vector#{ View.cls("wa-muted"), View.text("${List.length(contracts)} typed JobContract(s) registered.") })
                            })
                        }),
                        View.section(Vector#{
                            View.cls("wa-card"),
                            View.div(Vector#{
                                View.cls("wa-table-scroll"),
                                View.table(Vector#{
                                    View.cls("wa-table"),
                                    View.thead(Vector#{
                                        View.tr(Vector#{
                                            View.thText("Kind"),
                                            View.thText("Queue"),
                                            View.thText("Max Attempts"),
                                            View.thText("Summary"),
                                            View.th(Vector#{ View.cls("wa-right"), View.text("Actions") })
                                        })
                                    }),
                                    View.tbody(Vector#{ View.fragList(rowsView) })
                                })
                            })
                        })
                    });
                    View.toResponse(Ui.layout(Types.withActiveSlug("_job_contracts", ctx), "Job Contracts", ("Job Contracts", None) :: Nil, body))
                };

                let renderEnqueuePage = (ctx: SiteContext, cm: JobContractMeta, vals: Map[String, String], errs: ValidationError.ValidationErrors, st: Status) -> {
                    let SiteContext.SiteContext(c) = ctx;
                    let k = JobContract.metaKind(cm);
                    let base = "${c#basePath}/_job_contracts";
                    let postUrl = "${base}/${Url.encodePathSegment(k)}/enqueue";
                    let body = View.frag(Vector#{
                        View.div(Vector#{
                            View.cls("wa-page-head"),
                            View.div(Vector#{
                                View.h1Text("Enqueue: ${k}"),
                                View.p(Vector#{ View.cls("wa-muted"), View.text("${JobContract.metaSummary(cm)} · Queue: ${JobContract.metaQueue(cm)}") })
                            })
                        }),
                        View.section(Vector#{
                            View.cls("wa-card"),
                            View.div(Vector#{
                                View.cls("wa-card-body"),
                                View.form(Vector#{
                                    View.method("post"),
                                    View.action(postUrl),
                                    View.input(Vector#{ View.type_("hidden"), View.name("_csrf"), View.value(c#csrfToken) }),
                                    JobContract.metaRenderForm(vals, errs, c#csrfToken, cm),
                                    View.div(Vector#{
                                        View.cls("wa-form-actions"),
                                        View.button(Vector#{ View.type_("submit"), View.cls("wa-btn wa-btn-primary"), View.text("Enqueue Job") }),
                                        View.a(Vector#{ View.cls("wa-btn wa-btn-ghost"), View.href(base), View.text("Cancel") })
                                    })
                                })
                            })
                        })
                    });
                    View.toResponseWithStatus(
                        st,
                        Ui.layout(
                            Types.withActiveSlug("_job_contracts", ctx),
                            "Enqueue ${k}",
                            ("Job Contracts", Some(base)) :: (k, None) :: Nil,
                            body
                        )
                    )
                };

                let handleEnqueueGet = () -> {
                    let ctx = getCtx();
                    if (not Types.can("_job_contracts", Perm.RunAction("enqueue"), ctx)) HttpError.forbidden("Forbidden") else ();
                    let k = Req.requireParam("kind");
                    match Map.get(k, byKind) {
                        case None => HttpError.notFound("Unknown JobContract '${k}'")
                        case Some(cm) =>
                            let initialVals = match JobContract.metaPayloadToFormMap(JobContract.metaExamplePayload(cm), cm) {
                                case Ok(m)  => m
                                case Err(_) => Map.empty()
                            };
                            renderEnqueuePage(ctx, cm, initialVals, ValidationError.empty(), Status.ok())
                    }
                };

                let handleEnqueuePost = () -> {
                    let ctx = getCtx();
                    if (not Types.can("_job_contracts", Perm.RunAction("enqueue"), ctx)) HttpError.forbidden("Forbidden") else ();
                    let SiteContext.SiteContext(c) = ctx;
                    let k = Req.requireParam("kind");
                    match Map.get(k, byKind) {
                        case None => HttpError.notFound("Unknown JobContract '${k}'")
                        case Some(cm) =>
                            let rawForm = Req.formParams();
                            match JobContract.metaDecodeFormToJson(rawForm, cm) {
                                case Err(errs) =>
                                    renderEnqueuePage(ctx, cm, rawForm, errs, Status.unprocessableEntity())
                                case Ok(payloadJson) =>
                                    let spec = JobContract.metaToSpecFromJson(payloadJson, cm);
                                    let created = JobStore.insertJob(spec, Clock.now());
                                    Session.putFlash(Types.flashOkKey(), "Enqueued Job #${Job.id(created)} (${k}).");
                                    Response.seeOther("${c#basePath}/_job_contracts")
                            }
                    }
                };

                Router.empty()
                    |> Router.get("/_job_contracts", handleList)
                    |> Router.get("/_job_contracts/:kind/enqueue", handleEnqueueGet)
                    |> Router.post("/_job_contracts/:kind/enqueue", handleEnqueuePost)
            }
        )
    }

    // =========================================================================
    // 2. Scheduled Tasks Panel (`ScheduleStore` + `Clock`)
    // =========================================================================

    ///
    /// Built-in operational panel showing registered recurring `Schedule.Task`s,
    /// their cron/interval expression, last-run timestamp, and a one-click Reset action.
    ///
    pub def schedulesPanel(tasks: List[Task[efTask]]): AdminPanel[{ScheduleStore, Clock}] = {
        let taskMeta = List.map(t -> (Schedule.taskName(t), "${Schedule.taskSchedule(t)}"), tasks);
        Resource.customPanel(
            "_schedules",
            "Scheduled Tasks",
            Some("Recurring interval & UTC cron tasks tracked by ScheduleStore."),
            Some("Ops"),
            getCtx -> {
                let handleView = () -> {
                    let ctx = getCtx();
                    if (not Types.can("_schedules", Perm.View, ctx)) HttpError.forbidden("Forbidden") else ();
                    let SiteContext.SiteContext(c) = ctx;
                    let base = "${c#basePath}/_schedules";
                    let nowMs = Clock.now();
                    let rowsView = List.map(match (tName, exprStr) -> {
                        let lastOpt = ScheduleStore.getLastRun(tName);
                        let lastText = match lastOpt {
                            case Some(ts) => Types.formatUtcTimestampMs(ts)
                            case None     => "Never run"
                        };
                        let resetUrl = "${base}/${Url.encodePathSegment(tName)}/reset";
                        View.tr(Vector#{
                            View.td(Vector#{ View.strongText(tName) }),
                            View.td(Vector#{ View.code(Vector#{ View.cls("wa-code"), View.text(exprStr) }) }),
                            View.td(Vector#{ View.span(Vector#{ View.cls("wa-num"), View.text(lastText) }) }),
                            View.td(Vector#{
                                View.cls("wa-right"),
                                View.form(Vector#{
                                    View.cls("wa-inline-del-form"),
                                    View.method("post"),
                                    View.action(resetUrl),
                                    View.input(Vector#{ View.type_("hidden"), View.name("_csrf"), View.value(c#csrfToken) }),
                                    View.button(Vector#{ View.type_("submit"), View.cls("wa-btn wa-btn-secondary wa-btn-xs"), View.text("Reset Last Run") })
                                })
                            })
                        })
                    }, taskMeta);
                    let body = View.frag(Vector#{
                        View.div(Vector#{
                            View.cls("wa-page-head"),
                            View.div(Vector#{
                                View.h1Text("Scheduled Tasks"),
                                View.p(Vector#{ View.cls("wa-muted"), View.text("Current UTC clock: ${Types.formatUtcTimestampMs(nowMs)}") })
                            })
                        }),
                        View.section(Vector#{
                            View.cls("wa-card"),
                            View.div(Vector#{
                                View.cls("wa-table-scroll"),
                                View.table(Vector#{
                                    View.cls("wa-table"),
                                    View.thead(Vector#{
                                        View.tr(Vector#{
                                            View.thText("Task"),
                                            View.thText("Schedule"),
                                            View.thText("Last Run"),
                                            View.th(Vector#{ View.cls("wa-right"), View.text("Actions") })
                                        })
                                    }),
                                    View.tbody(Vector#{ View.fragList(rowsView) })
                                })
                            })
                        })
                    });
                    View.toResponse(Ui.layout(Types.withActiveSlug("_schedules", ctx), "Scheduled Tasks", ("Scheduled Tasks", None) :: Nil, body))
                };

                let handleReset = () -> {
                    let ctx = getCtx();
                    if (not Types.can("_schedules", Perm.RunAction("reset"), ctx)) HttpError.forbidden("Forbidden") else ();
                    let SiteContext.SiteContext(c) = ctx;
                    let tName = Req.requireParam("name");
                    ScheduleStore.clearTask(tName);
                    Session.putFlash(Types.flashOkKey(), "Cleared last-run timestamp for '${tName}'.");
                    Response.seeOther("${c#basePath}/_schedules")
                };

                Router.empty()
                    |> Router.get("/_schedules", handleView)
                    |> Router.post("/_schedules/:name/reset", handleReset)
            }
        )
    }

    // =========================================================================
    // 3. Live Health & Readiness Probes Panel (`Health[ef]` + `Clock`)
    // =========================================================================

    ///
    /// Built-in operational panel evaluating a `Weft.Health[ef]` registry live and displaying
    /// every dependency check's status, latency, and error message.
    ///
    pub def healthPanel(health: Health[ef]): AdminPanel[(ef - Abort) + Clock] =
        Resource.customPanel(
            "_health",
            "System Health",
            Some("Live readiness and dependency health probes."),
            Some("Ops"),
            getCtx -> {
                let handleHealth = () -> {
                    let ctx = getCtx();
                    if (not Types.can("_health", Perm.View, ctx)) HttpError.forbidden("Forbidden") else ();
                    let report = Health.evaluate(health);
                    let overallHealthy = Health.reportHealthy(report);
                    let checks = Health.reportChecks(report);
                    let badgeTone = if (overallHealthy) Tone.Success else Tone.Danger;
                    let badgeText = if (overallHealthy) "All Systems Healthy" else "Degraded";
                    let body = View.frag(Vector#{
                        View.div(Vector#{
                            View.cls("wa-page-head"),
                            View.h1(Vector#{
                                View.text("System Health"),
                                View.span(Vector#{ View.cls("wa-badge ${Types.toneClass(badgeTone)}"), View.text(badgeText) })
                            })
                        }),
                        View.section(Vector#{
                            View.cls("wa-card"),
                            View.div(Vector#{
                                View.cls("wa-table-scroll"),
                                View.table(Vector#{
                                    View.cls("wa-table"),
                                    View.thead(Vector#{
                                        View.tr(Vector#{
                                            View.thText("Probe"),
                                            View.thText("Status"),
                                            View.th(Vector#{ View.cls("wa-right"), View.text("Latency") }),
                                            View.thText("Details")
                                        })
                                    }),
                                    View.tbody(Vector#{
                                        View.each(checks, chk -> {
                                            let ok = Health.outcomeHealthy(chk);
                                            let t = if (ok) Tone.Success else Tone.Danger;
                                            View.tr(Vector#{
                                                View.td(Vector#{ View.strongText(Health.outcomeName(chk)) }),
                                                View.td(Vector#{ View.span(Vector#{ View.cls("wa-badge ${Types.toneClass(t)}"), View.text(if (ok) "OK" else "FAIL") }) }),
                                                View.td(Vector#{ View.cls("wa-right wa-num"), View.text("${Health.outcomeDurationMs(chk)}ms") }),
                                                View.td(Vector#{ View.text(Option.getWithDefault("Healthy", Health.outcomeError(chk))) })
                                            })
                                        })
                                    })
                                })
                            })
                        })
                    });
                    View.toResponse(Ui.layout(Types.withActiveSlug("_health", ctx), "System Health", ("System Health", None) :: Nil, body))
                };
                Router.empty() |> Router.get("/_health", handleHealth)
            }
        )

    // =========================================================================
    // 4. Global Audit Log Panel (`Db` + `DbError`)
    // =========================================================================

    ///
    /// Built-in panel displaying the global `_weft_admin_audit` timeline with resource/action
    /// filters and field-level before → after JSON diffs.
    ///
    pub def auditPanel(): AdminPanel[{Db, DbError}] =
        Resource.customPanel(
            "_audit",
            "Audit Log",
            Some("Immutable history of administrative changes and before/after diffs."),
            Some("Audit"),
            getCtx -> {
                let handleAudit = () -> {
                    let ctx = getCtx();
                    if (not Types.can("_audit", Perm.View, ctx)) HttpError.forbidden("Forbidden") else ();
                    let SiteContext.SiteContext(c) = ctx;
                    let resFilter = Req.queryParam("resource") |> Option.filter(s -> not String.isEmpty(String.trim(s)));
                    let actFilter = Req.queryParam("action") |> Option.filter(s -> not String.isEmpty(String.trim(s)));
                    let entries = Audit.listRecent(resFilter, actFilter, 100);
                    let auditPath = "${c#basePath}/_audit";
                    let body = View.frag(Vector#{
                        View.div(Vector#{
                            View.cls("wa-page-head"),
                            View.div(Vector#{
                                View.h1Text("Audit Log"),
                                View.p(Vector#{ View.cls("wa-muted"), View.text("Showing latest ${List.length(entries)} administrative event(s).") })
                            })
                        }),
                        View.section(Vector#{
                            View.cls("wa-card"),
                            View.div(Vector#{
                                View.cls("wa-toolbar"),
                                View.form(Vector#{
                                    View.cls("wa-search-form"),
                                    View.method("get"),
                                    View.action(auditPath),
                                    View.input(Vector#{
                                        View.type_("text"),
                                        View.name("resource"),
                                        View.value(Option.getWithDefault("", resFilter)),
                                        View.cls("wa-search-input"),
                                        View.placeholder("Filter resource slug…")
                                    }),
                                    View.input(Vector#{
                                        View.type_("text"),
                                        View.name("action"),
                                        View.value(Option.getWithDefault("", actFilter)),
                                        View.cls("wa-search-input"),
                                        View.placeholder("Filter action (create/update/delete)…")
                                    }),
                                    View.button(Vector#{ View.type_("submit"), View.cls("wa-btn wa-btn-secondary wa-btn-sm"), View.text("Filter") }),
                                    View.a(Vector#{ View.cls("wa-btn wa-btn-ghost wa-btn-sm"), View.href(auditPath), View.text("Reset") })
                                })
                            }),
                            View.div(Vector#{
                                View.cls("wa-card-body"),
                                Audit.renderHistoryList(c#basePath, entries)
                            })
                        })
                    });
                    View.toResponse(Ui.layout(Types.withActiveSlug("_audit", ctx), "Audit Log", ("Audit Log", None) :: Nil, body))
                };
                Router.empty() |> Router.get("/_audit", handleAudit)
            }
        )

}
