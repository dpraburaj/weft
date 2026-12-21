pub mod Weft.Admin.Inline {
    use Weft.Admin.Field
    use Weft.Admin.Field.Column
    use Weft.Admin.Field.Widget
    use Weft.Admin.Inline.InlineBuilder
    use Weft.Admin.Inline.InlineSection
    use Weft.Admin.Types.ActionOutcome
    use Weft.Codec
    use Weft.FormView
    use Weft.Url
    use Weft.ValidationError
    use Weft.ValidationError.ValidationErrors
    use Weft.View

    ///
    /// Type-erased HTMX-native master-detail sub-resource section rendered inside a parent
    /// record's detail/edit page (e.g., Product -> Variants, Order -> Line Items).
    ///
    /// Works seamlessly both with HTMX (partial section swaps) and without JavaScript
    /// (standard POST -> 303 redirect fallback).
    ///
    pub enum InlineSection[parentId: Type, ef: Eff] {
        case InlineSection({
            slug         = String,
            title        = String,
            render       = (String, String, parentId, Option[(Map[String, String], ValidationErrors)], Option[String]) -> View \ ef,
            handleCreate = (parentId, Map[String, String]) -> Result[ValidationErrors, ActionOutcome] \ ef,
            handleUpdate = (parentId, String, Map[String, String]) -> Result[ValidationErrors, ActionOutcome] \ ef,
            handleDelete = (parentId, String) -> ActionOutcome \ ef
        })
    }

    ///
    /// Strongly typed builder for a `HasMany` inline child resource before existential erasure.
    ///
    pub enum InlineBuilder[parentId: Type, childId: Type, childRow: Type, childForm: Type, ef: Eff] {
        case InlineBuilder({
            slug          = String,
            title         = String,
            singularTitle = String,
            formCodec     = Codec[childForm],
            idToStr       = childRow -> String,
            parseChildId  = String -> Option[childId],
            toForm        = Option[childRow -> childForm],
            listFn        = parentId -> List[childRow] \ ef,
            columns       = List[Column[childRow]],
            widgets       = Map[String, Widget],
            createFn      = Option[(parentId, childForm) -> Result[String, String] \ ef],
            updateFn      = Option[(parentId, childId, childForm) -> Result[String, String] \ ef],
            deleteFn      = Option[(parentId, childId) -> Result[String, String] \ ef]
        })
    }

    ///
    /// Starts a typed `HasMany` inline section for a parent resource.
    ///
    pub def hasMany(
        slug: String,
        title: String,
        singularTitle: String,
        formCodec: Codec[childForm],
        idToStr: childRow -> String,
        parseChildId: String -> Option[childId],
        listFn: parentId -> List[childRow] \ ef
    ): InlineBuilder[parentId, childId, childRow, childForm, ef] =
        InlineBuilder.InlineBuilder({
            slug          = slug,
            title         = title,
            singularTitle = singularTitle,
            formCodec     = formCodec,
            idToStr       = idToStr,
            parseChildId  = parseChildId,
            toForm        = None,
            listFn        = listFn,
            columns       = Nil,
            widgets       = Map.empty(),
            createFn      = None,
            updateFn      = None,
            deleteFn      = None
        })

    pub def columns(
        cols: List[Column[childRow]],
        b: InlineBuilder[pId, cId, childRow, cForm, ef]
    ): InlineBuilder[pId, cId, childRow, cForm, ef] = {
        let InlineBuilder.InlineBuilder(r) = b;
        InlineBuilder.InlineBuilder({ columns = cols | r })
    }

    pub def widget(
        fieldName: String,
        w: Widget,
        b: InlineBuilder[pId, cId, cRow, cForm, ef]
    ): InlineBuilder[pId, cId, cRow, cForm, ef] = {
        let InlineBuilder.InlineBuilder(r) = b;
        InlineBuilder.InlineBuilder({ widgets = Map.insert(fieldName, w, r#widgets) | r })
    }

    pub def toForm(
        f: childRow -> childForm,
        b: InlineBuilder[pId, cId, childRow, childForm, ef]
    ): InlineBuilder[pId, cId, childRow, childForm, ef] = {
        let InlineBuilder.InlineBuilder(r) = b;
        InlineBuilder.InlineBuilder({ toForm = Some(f) | r })
    }

    pub def onCreate(
        f: (parentId, childForm) -> Result[String, String] \ ef,
        b: InlineBuilder[parentId, cId, cRow, childForm, ef]
    ): InlineBuilder[parentId, cId, cRow, childForm, ef] = {
        let InlineBuilder.InlineBuilder(r) = b;
        InlineBuilder.InlineBuilder({ createFn = Some(f) | r })
    }

    pub def onUpdate(
        f: (parentId, childId, childForm) -> Result[String, String] \ ef,
        b: InlineBuilder[parentId, childId, cRow, childForm, ef]
    ): InlineBuilder[parentId, childId, cRow, childForm, ef] = {
        let InlineBuilder.InlineBuilder(r) = b;
        InlineBuilder.InlineBuilder({ updateFn = Some(f) | r })
    }

    pub def onDelete(
        f: (parentId, childId) -> Result[String, String] \ ef,
        b: InlineBuilder[parentId, childId, cRow, cForm, ef]
    ): InlineBuilder[parentId, childId, cRow, cForm, ef] = {
        let InlineBuilder.InlineBuilder(r) = b;
        InlineBuilder.InlineBuilder({ deleteFn = Some(f) | r })
    }

    ///
    /// Finalizes and existentially erases the child types into `InlineSection[parentId, ef]`.
    ///
    pub def finish(
        b: InlineBuilder[parentId, childId, childRow, childForm, ef]
    ): InlineSection[parentId, ef] = {
        let InlineBuilder.InlineBuilder(r) = b;
        let sectionDomId = "wa-inline-${r#slug}";

        let renderFn = (parentDetailUrl, csrfTok, parentId, addErrOpt, bannerMsgOpt) -> {
            let rows = (r#listFn)(parentId);
            let addUrl = "${parentDetailUrl}/inlines/${Url.encodePathSegment(r#slug)}";
            let canCreate = Option.nonEmpty(r#createFn);
            let canUpdate = Option.nonEmpty(r#updateFn) and Option.nonEmpty(r#toForm);
            let canDelete = Option.nonEmpty(r#deleteFn);
            let hasRowControls = canUpdate or canDelete;

            let (addVals, addErrs, openAddForm) = match addErrOpt {
                case Some((vs, es)) => (vs, es, true)
                case None           => (Map.empty(), ValidationError.empty(), false)
            };

            let addFv = FormView.fromMap(r#formCodec, addVals, addErrs)
                |> FormView.withCsrf(csrfTok)
                |> FormView.withIdPrefix("inl-${r#slug}-new-");

            View.section(Vector#{
                View.id(sectionDomId),
                View.cls("wa-module wa-inline-section"),
                View.div(Vector#{
                    View.cls("wa-module-head"),
                    View.h3Text("${r#title} (${List.length(rows)})")
                }),
                View.whenSome(bannerMsgOpt, msg ->
                    View.div(Vector#{ View.cls("wa-inline-flash"), View.text(msg) })
                ),
                if (List.isEmpty(rows)) {
                    View.p(Vector#{ View.cls("wa-muted wa-empty-inline"), View.text("No ${r#title} yet.") })
                } else {
                    View.div(Vector#{
                        View.cls("wa-table-scroll"),
                        View.table(Vector#{
                            View.cls("wa-table wa-table-compact"),
                            View.thead(Vector#{
                                View.tr(Vector#{
                                    View.each(r#columns, c ->
                                        View.th(Vector#{
                                            View.clsIf(Field.colAlignRight(c), "wa-right"),
                                            View.text(Field.colLabel(c))
                                        })
                                    ),
                                    View.when(hasRowControls, View.th(Vector#{ View.cls("wa-right"), View.text("Actions") }))
                                })
                            }),
                            View.tbody(Vector#{
                                View.each(rows, row -> {
                                    let cidStr = (r#idToStr)(row);
                                    let rowBase = "${addUrl}/${Url.encodePathSegment(cidStr)}";
                                    let editDetails = match r#toForm {
                                        case Some(toF) if canUpdate =>
                                            let efv = FormView.fromValue(r#formCodec, toF(row), ValidationError.empty())
                                                |> FormView.withCsrf(csrfTok)
                                                |> FormView.withIdPrefix("inl-${r#slug}-${cidStr}-");
                                            View.details(Vector#{
                                                View.cls("wa-inline-edit-disclosure"),
                                                View.summary(Vector#{ View.cls("wa-btn wa-btn-ghost wa-btn-xs"), View.text("Edit") }),
                                                View.form(Vector#{
                                                    View.cls("wa-inline-edit-form"),
                                                    View.method("post"),
                                                    View.action(rowBase),
                                                    View.data("wa-inline-form", sectionDomId),
                                                    View.hxPost(rowBase),
                                                    View.hxTarget("#${sectionDomId}"),
                                                    View.hxSwap("outerHTML"),
                                                    FormView.csrfInput(efv),
                                                    Field.renderFormBody(r#formCodec, Nil, r#widgets, efv),
                                                    View.div(Vector#{
                                                        View.cls("wa-inline-form-actions"),
                                                        View.button(Vector#{ View.type_("submit"), View.cls("wa-btn wa-btn-primary wa-btn-xs"), View.text("Save ${r#singularTitle}") })
                                                    })
                                                })
                                            })
                                        case _ => View.empty()
                                    };
                                    let delBtn = if (canDelete) {
                                        let delUrl = "${rowBase}/delete";
                                        View.form(Vector#{
                                            View.cls("wa-inline-del-form"),
                                            View.method("post"),
                                            View.action(delUrl),
                                            View.data("wa-inline-form", sectionDomId),
                                            View.data("wa-confirm", "Delete this ${r#singularTitle}?"),
                                            View.hxPost(delUrl),
                                            View.hxTarget("#${sectionDomId}"),
                                            View.hxSwap("outerHTML"),
                                            View.hxConfirm("Delete this ${r#singularTitle}?"),
                                            View.input(Vector#{ View.type_("hidden"), View.name("_csrf"), View.value(csrfTok) }),
                                            View.button(Vector#{ View.type_("submit"), View.cls("wa-btn wa-btn-danger-outline wa-btn-xs"), View.text("Delete") })
                                        })
                                    } else {
                                        View.empty()
                                    };
                                    View.tr(Vector#{
                                        View.each(r#columns, c ->
                                            View.td(Vector#{
                                                View.clsIf(Field.colAlignRight(c), "wa-right"),
                                                Field.colRender("", rowBase, row, c)
                                            })
                                        ),
                                        View.when(hasRowControls,
                                            View.td(Vector#{
                                                View.cls("wa-right wa-inline-row-actions"),
                                                editDetails,
                                                delBtn
                                            })
                                        )
                                    })
                                })
                            })
                        })
                    })
                },
                View.when(canCreate,
                    View.details(Vector#{
                        View.cls("wa-inline-add"),
                        View.boolAttr("open", openAddForm),
                        View.summary(Vector#{ View.cls("wa-inline-add-trigger"), View.text("+ Add another ${r#singularTitle}") }),
                        View.form(Vector#{
                            View.cls("wa-inline-add-form"),
                            View.method("post"),
                            View.action(addUrl),
                            View.data("wa-inline-form", sectionDomId),
                            View.hxPost(addUrl),
                            View.hxTarget("#${sectionDomId}"),
                            View.hxSwap("outerHTML"),
                            FormView.csrfInput(addFv),
                            FormView.errorSummary(addFv),
                            Field.renderFormBody(r#formCodec, Nil, r#widgets, addFv),
                            View.div(Vector#{
                                View.cls("wa-inline-form-actions"),
                                View.button(Vector#{ View.type_("submit"), View.cls("wa-btn wa-btn-primary wa-btn-sm"), View.text("Add ${r#singularTitle}") })
                            })
                        })
                    })
                )
            })
        };

        let createHandler = (parentId, rawForm) -> match r#createFn {
            case None => Ok(ActionOutcome.ErrMessage("Adding ${r#title} is not enabled."))
            case Some(cf) =>
                match Codec.decodeFormMap(r#formCodec, rawForm) {
                    case Err(errs) => Err(errs)
                    case Ok(form) =>
                        match cf(parentId, form) {
                            case Ok(msg)  => Ok(ActionOutcome.OkMessage(msg))
                            case Err(msg) => Ok(ActionOutcome.ErrMessage(msg))
                        }
                }
        };

        let updateHandler = (parentId, rawCid, rawForm) -> match r#updateFn {
            case None => Ok(ActionOutcome.ErrMessage("Editing ${r#title} is not enabled."))
            case Some(uf) =>
                match (r#parseChildId)(rawCid) {
                    case None => Ok(ActionOutcome.ErrMessage("Invalid ${r#singularTitle} ID '${rawCid}'."))
                    case Some(cid) =>
                        match Codec.decodeFormMap(r#formCodec, rawForm) {
                            case Err(errs) => Err(errs)
                            case Ok(form) =>
                                match uf(parentId, cid, form) {
                                    case Ok(msg)  => Ok(ActionOutcome.OkMessage(msg))
                                    case Err(msg) => Ok(ActionOutcome.ErrMessage(msg))
                                }
                        }
                }
        };

        let deleteHandler = (parentId, rawCid) -> match r#deleteFn {
            case None => ActionOutcome.ErrMessage("Deleting ${r#title} is not enabled.")
            case Some(df) =>
                match (r#parseChildId)(rawCid) {
                    case None => ActionOutcome.ErrMessage("Invalid ${r#singularTitle} ID '${rawCid}'.")
                    case Some(cid) =>
                        match df(parentId, cid) {
                            case Ok(msg)  => ActionOutcome.OkMessage(msg)
                            case Err(msg) => ActionOutcome.ErrMessage(msg)
                        }
                }
        };

        InlineSection.InlineSection({
            slug         = r#slug,
            title        = r#title,
            render       = renderFn,
            handleCreate = createHandler,
            handleUpdate = updateHandler,
            handleDelete = deleteHandler
        })
    }

    pub def inlineSlug(s: InlineSection[pId, ef]): String  = let InlineSection.InlineSection(r) = s; r#slug
    pub def inlineTitle(s: InlineSection[pId, ef]): String = let InlineSection.InlineSection(r) = s; r#title

    pub def renderInline(
        parentDetailUrl: String,
        csrfTok: String,
        parentId: pId,
        addErrOpt: Option[(Map[String, String], ValidationErrors)],
        bannerMsgOpt: Option[String],
        s: InlineSection[pId, ef]
    ): View \ ef = {
        let InlineSection.InlineSection(r) = s;
        (r#render)(parentDetailUrl, csrfTok, parentId, addErrOpt, bannerMsgOpt)
    }

    pub def runCreate(
        parentId: pId,
        rawForm: Map[String, String],
        s: InlineSection[pId, ef]
    ): Result[ValidationErrors, ActionOutcome] \ ef = {
        let InlineSection.InlineSection(r) = s;
        (r#handleCreate)(parentId, rawForm)
    }

    pub def runUpdate(
        parentId: pId,
        childIdStr: String,
        rawForm: Map[String, String],
        s: InlineSection[pId, ef]
    ): Result[ValidationErrors, ActionOutcome] \ ef = {
        let InlineSection.InlineSection(r) = s;
        (r#handleUpdate)(parentId, childIdStr, rawForm)
    }

    pub def runDelete(
        parentId: pId,
        childIdStr: String,
        s: InlineSection[pId, ef]
    ): ActionOutcome \ ef = {
        let InlineSection.InlineSection(r) = s;
        (r#handleDelete)(parentId, childIdStr)
    }

}
