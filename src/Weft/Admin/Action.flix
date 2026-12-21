pub mod Weft.Admin.Action {
    use Weft.Admin.Action.BulkAction
    use Weft.Admin.Action.RowAction
    use Weft.Admin.Field
    use Weft.Admin.Field.Widget
    use Weft.Admin.Types.ActionOutcome
    use Weft.Admin.Types.Perm
    use Weft.Admin.Types.Tone
    use Weft.Codec
    use Weft.FormView
    use Weft.ValidationError
    use Weft.ValidationError.ValidationErrors
    use Weft.View

    ///
    /// Type-erased per-record action (supports both instant/confirm actions and rich
    /// typed `Codec[input]` form modals/pages via `FormView`).
    ///
    pub enum RowAction[row: Type, ef: Eff] {
        case RowAction({
            slug           = String,
            label          = String,
            description    = Option[String],
            tone           = Tone,
            confirmMessage = Option[String],
            permission     = Option[Perm],
            visibleWhen    = row -> Bool,
            hasForm        = Bool,
            renderForm     = (Map[String, String], ValidationErrors, String) -> View,
            runRaw         = (row, Map[String, String]) -> Result[ValidationErrors, ActionOutcome] \ ef
        })
    }

    ///
    /// Bulk action operating on a list of selected record IDs from the list view.
    ///
    pub enum BulkAction[id: Type, ef: Eff] {
        case BulkAction({
            slug           = String,
            label          = String,
            tone           = Tone,
            confirmMessage = Option[String],
            permission     = Option[Perm],
            execFn         = List[id] -> ActionOutcome \ ef
        })
    }

    // =========================================================================
    // Row Action Builders
    // =========================================================================

    ///
    /// Creates a zero-input row action (e.g., "Capture Payment", "Publish", "Retry Job").
    ///
    pub def make(
        slug: String,
        label: String,
        execFn: row -> ActionOutcome \ ef
    ): RowAction[row, ef] =
        RowAction.RowAction({
            slug           = slug,
            label          = label,
            description    = None,
            tone           = Tone.Neutral,
            confirmMessage = None,
            permission     = Some(Perm.RunAction(slug)),
            visibleWhen    = _ -> true,
            hasForm        = false,
            renderForm     = (_, _, _) -> View.empty(),
            runRaw         = (r, _) -> Ok(execFn(r))
        })

    ///
    /// Creates a zero-input row action with a confirmation prompt.
    ///
    pub def confirm(
        slug: String,
        label: String,
        confirmMsg: String,
        execFn: row -> ActionOutcome \ ef
    ): RowAction[row, ef] =
        make(slug, label, execFn) |> withConfirm(confirmMsg)

    ///
    /// Creates a typed-input row action backed by a `Codec[input]` (rendered automatically
    /// via `FormView` with full multi-field validation, CSRF protection, and `422` re-render).
    ///
    pub def withForm(
        slug: String,
        label: String,
        inputCodec: Codec[inp],
        execFn: (row, inp) -> ActionOutcome \ ef
    ): RowAction[row, ef] =
        withFormWidgets(slug, label, inputCodec, Map.empty(), execFn)

    ///
    /// Like `withForm`, with custom widget overrides for action form fields.
    ///
    pub def withFormWidgets(
        slug: String,
        label: String,
        inputCodec: Codec[inp],
        widgets: Map[String, Widget],
        execFn: (row, inp) -> ActionOutcome \ ef
    ): RowAction[row, ef] =
        RowAction.RowAction({
            slug           = slug,
            label          = label,
            description    = None,
            tone           = Tone.Primary,
            confirmMessage = None,
            permission     = Some(Perm.RunAction(slug)),
            visibleWhen    = _ -> true,
            hasForm        = true,
            renderForm     = (vals, errs, csrfTok) -> {
                let fv = FormView.fromMap(inputCodec, vals, errs)
                    |> FormView.withCsrf(csrfTok)
                    |> FormView.withIdPrefix("act-${slug}-");
                View.frag(Vector#{
                    FormView.csrfInput(fv),
                    FormView.errorSummary(fv),
                    Field.renderFormBody(inputCodec, Nil, widgets, fv)
                })
            },
            runRaw         = (r, rawForm) -> {
                match Codec.decodeFormMap(inputCodec, rawForm) {
                    case Err(errs) => Err(errs)
                    case Ok(inp)   => Ok(execFn(r, inp))
                }
            }
        })

    pub def withTone(t: Tone, a: RowAction[row, ef]): RowAction[row, ef] = {
        let RowAction.RowAction(r) = a;
        RowAction.RowAction({ tone = t | r })
    }

    pub def withDescription(desc: String, a: RowAction[row, ef]): RowAction[row, ef] = {
        let RowAction.RowAction(r) = a;
        RowAction.RowAction({ description = Some(desc) | r })
    }

    pub def withConfirm(msg: String, a: RowAction[row, ef]): RowAction[row, ef] = {
        let RowAction.RowAction(r) = a;
        RowAction.RowAction({ confirmMessage = Some(msg) | r })
    }

    pub def visibleWhen(pred: row -> Bool, a: RowAction[row, ef]): RowAction[row, ef] = {
        let RowAction.RowAction(r) = a;
        RowAction.RowAction({ visibleWhen = pred | r })
    }

    pub def requirePermission(perm: Perm, a: RowAction[row, ef]): RowAction[row, ef] = {
        let RowAction.RowAction(r) = a;
        RowAction.RowAction({ permission = Some(perm) | r })
    }

    pub def allowAll(a: RowAction[row, ef]): RowAction[row, ef] = {
        let RowAction.RowAction(r) = a;
        RowAction.RowAction({ permission = None | r })
    }

    pub def actionSlug(a: RowAction[row, ef]): String           = let RowAction.RowAction(r) = a; r#slug
    pub def actionLabel(a: RowAction[row, ef]): String          = let RowAction.RowAction(r) = a; r#label
    pub def actionDescription(a: RowAction[row, ef]): Option[String] = let RowAction.RowAction(r) = a; r#description
    pub def actionTone(a: RowAction[row, ef]): Tone             = let RowAction.RowAction(r) = a; r#tone
    pub def actionConfirm(a: RowAction[row, ef]): Option[String] = let RowAction.RowAction(r) = a; r#confirmMessage
    pub def actionPerm(a: RowAction[row, ef]): Option[Perm]     = let RowAction.RowAction(r) = a; r#permission
    pub def actionVisible(row: row, a: RowAction[row, ef]): Bool = let RowAction.RowAction(r) = a; (r#visibleWhen)(row)
    pub def actionHasForm(a: RowAction[row, ef]): Bool          = let RowAction.RowAction(r) = a; r#hasForm

    pub def renderActionForm(
        vals: Map[String, String],
        errs: ValidationErrors,
        csrfTok: String,
        a: RowAction[row, ef]
    ): View = {
        let RowAction.RowAction(r) = a;
        (r#renderForm)(vals, errs, csrfTok)
    }

    pub def runRowAction(
        row: row,
        rawForm: Map[String, String],
        a: RowAction[row, ef]
    ): Result[ValidationErrors, ActionOutcome] \ ef = {
        let RowAction.RowAction(r) = a;
        (r#runRaw)(row, rawForm)
    }

    // =========================================================================
    // Bulk Action Builders
    // =========================================================================

    pub def bulk(
        slug: String,
        label: String,
        execFn: List[id] -> ActionOutcome \ ef
    ): BulkAction[id, ef] =
        BulkAction.BulkAction({
            slug           = slug,
            label          = label,
            tone           = Tone.Neutral,
            confirmMessage = None,
            permission     = Some(Perm.RunAction(slug)),
            execFn         = execFn
        })

    pub def bulkWithTone(t: Tone, b: BulkAction[id, ef]): BulkAction[id, ef] = {
        let BulkAction.BulkAction(r) = b;
        BulkAction.BulkAction({ tone = t | r })
    }

    pub def bulkWithConfirm(msg: String, b: BulkAction[id, ef]): BulkAction[id, ef] = {
        let BulkAction.BulkAction(r) = b;
        BulkAction.BulkAction({ confirmMessage = Some(msg) | r })
    }

    pub def bulkRequirePermission(perm: Perm, b: BulkAction[id, ef]): BulkAction[id, ef] = {
        let BulkAction.BulkAction(r) = b;
        BulkAction.BulkAction({ permission = Some(perm) | r })
    }

    pub def bulkSlug(b: BulkAction[id, ef]): String            = let BulkAction.BulkAction(r) = b; r#slug
    pub def bulkLabel(b: BulkAction[id, ef]): String           = let BulkAction.BulkAction(r) = b; r#label
    pub def bulkTone(b: BulkAction[id, ef]): Tone              = let BulkAction.BulkAction(r) = b; r#tone
    pub def bulkConfirm(b: BulkAction[id, ef]): Option[String] = let BulkAction.BulkAction(r) = b; r#confirmMessage
    pub def bulkPerm(b: BulkAction[id, ef]): Option[Perm]      = let BulkAction.BulkAction(r) = b; r#permission

    pub def runBulk(ids: List[id], b: BulkAction[id, ef]): ActionOutcome \ ef = {
        let BulkAction.BulkAction(r) = b;
        (r#execFn)(ids)
    }

}
