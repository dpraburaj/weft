pub mod Features.Accounts {
    use Features.Catalog
    use Shared.Domain
    use Shared.Domain.User
    use Shared.Schema
    use weft::Weft.Auth
    use weft::Weft.Auth.Principal
    use weft::Weft.Crypto
    use weft::Weft.Csrf
    use weft::Weft.Db
    use weft::Weft.DbError
    use weft::Weft.FormView
    use weft::Weft.HttpError
    use weft::Weft.Random
    use weft::Weft.Req
    use weft::Weft.Response
    use weft::Weft.Router
    use weft::Weft.Session
    use weft::Weft.Sql.Insert
    use weft::Weft.Sql.Query
    use weft::Weft.Sql.TableCodec
    use weft::Weft.SqlValue
    use weft::Weft.Status
    use weft::Weft.ValidationError
    use weft::Weft.View
    use weft::Weft.View.{
        action, button, form, h1Text, input, label, method, name, pText,
        section, text, type_
    }

    // ANCHOR: user_store_effect
    pub eff UserStore {
        def hasOwner(): Bool
        def createUser(email: String, displayName: String, passwordHash: String, role: String): Result[String, User]
        def findByEmail(email: String): Option[User]
        def findById(userId: Int64): Option[User]
    }
    // ANCHOR_END: user_store_effect

    pub def runPure(seedUsers: List[User], f: Unit -> a \ ef): a \ (ef - UserStore) =
        region rc {
            let seqRef = Ref.fresh(rc, Int32.toInt64(List.length(seedUsers)) + 1i64);
            let usersRef = Ref.fresh(rc, seedUsers);
            run {
                f()
            } with handler UserStore {
                def hasOwner(k) =
                    k(Ref.get(usersRef) |> List.exists(u -> u#role == "admin"))
                def createUser(emRaw, nm, pwHash, role, k) = {
                    let em = String.toLowerCase(String.trim(emRaw));
                    let cur = Ref.get(usersRef);
                    if (List.exists(u -> u#email == em, cur))
                        k(Err("Email already registered"))
                    else {
                        let uid = Ref.get(seqRef);
                        Ref.put(uid + 1i64, seqRef);
                        let u: User = { id = uid, email = em, name = nm, passwordHash = pwHash, role = role };
                        Ref.put(List.append(cur, u :: Nil), usersRef);
                        k(Ok(u))
                    }
                }
                def findByEmail(emRaw, k) = {
                    let em = String.toLowerCase(String.trim(emRaw));
                    k(Ref.get(usersRef) |> List.find(u -> u#email == em))
                }
                def findById(uid, k) =
                    k(Ref.get(usersRef) |> List.find(u -> u#id == uid))
            }
        }

    pub def runWithDb(f: Unit -> a \ ef): a \ (ef - UserStore) + {Db, DbError} =
        run {
            f()
        } with handler UserStore {
            def hasOwner(k) = {
                let tc = Schema.usersTable();
                let q = TableCodec.read(tc) |> Query.whereEq("role", SqlValue.text("admin"));
                k(not Option.isEmpty(TableCodec.fetchOne(tc, q)))
            }
            def createUser(emRaw, nm, pwHash, role, k) = {
                let em = String.toLowerCase(String.trim(emRaw));
                let tc = Schema.usersTable();
                match TableCodec.read(tc) |> Query.whereEq("email", SqlValue.text(em)) |> TableCodec.fetchOne(tc) {
                    case Some(_) => k(Err("Email already registered"))
                    case None =>
                        let row: User = { id = 0i64, email = em, name = nm, passwordHash = pwHash, role = role };
                        let uid = TableCodec.insertRow(tc, row) |> Insert.insertAndGetId;
                        k(Ok({ id = uid | row }))
                }
            }
            def findByEmail(emRaw, k) = {
                let em = String.toLowerCase(String.trim(emRaw));
                let tc = Schema.usersTable();
                let q = TableCodec.read(tc) |> Query.whereEq("email", SqlValue.text(em));
                k(TableCodec.fetchOne(tc, q))
            }
            def findById(uid, k) = {
                let tc = Schema.usersTable();
                let q = TableCodec.read(tc) |> Query.whereEq("id", SqlValue.int64(uid));
                k(TableCodec.fetchOne(tc, q))
            }
        }

    pub def loadPrincipal(idStr: String): Option[Principal] \ UserStore =
        Int64.fromString(idStr)
            |> Option.flatMap(UserStore.findById)
            |> Option.map(u -> Auth.makePrincipal("${u#id}", u#email, u#role :: Nil))

    // =========================================================================
    // First-Run Setup Wizard (/setup) & Session Sign-In (/login)
    // =========================================================================

    // ANCHOR: setup_and_login
    def setupGetHandler(): Response \ {Session, Random, UserStore} =
        if (UserStore.hasOwner())
            Response.seeOther("/")
        else {
            let fv = FormView.empty(Domain.setupCodec()) |> FormView.withSessionCsrf;
            View.toResponse(Catalog.shell("First-Run Store Setup", None, section(Vector#{
                h1Text("Initialize Your Store"),
                form(Vector#{
                    method("post"),
                    action("/setup"),
                    FormView.csrfInput(fv),
                    FormView.textField("storeName", "Store Name", fv),
                    FormView.emailField("email", "Owner Admin Email", fv),
                    FormView.passwordField("password", "Owner Password (8+ chars)", fv),
                    button(Vector#{ type_("submit"), text("Launch Store") })
                })
            })))
        }

    def setupPostHandler(pbkdf2Iterations: Int32): Response \ {Req, HttpError, Session, Random, UserStore} = {
        HttpError.ensure(not UserStore.hasOwner(), Status.forbidden(), "Store is already initialized");
        let fv = FormView.fromMap(Domain.setupCodec(), Req.formParams(), ValidationError.empty()) |> FormView.withSessionCsrf;
        match FormView.decode(fv) {
            case Err(errs) =>
                let errFv = FormView.withErrors(errs, fv);
                View.toResponse(Catalog.shell("First-Run Store Setup", None, section(Vector#{
                    h1Text("Initialize Your Store"),
                    FormView.errorSummary(errFv)
                }))) |> Response.withStatus(Status.unprocessableEntity())
            case Ok(inp) =>
                let pwHash = Crypto.hashPasswordWithIterations(pbkdf2Iterations, inp#password);
                match UserStore.createUser(inp#email, inp#storeName, pwHash, "admin") {
                    case Err(msg) => HttpError.conflict(msg)
                    case Ok(owner) =>
                        Session.put("store_name", inp#storeName);
                        Auth.loginSessionWithCsrfRotation("${owner#id}");
                        Response.seeOther("/admin/console")
                }
        }
    }

    def loginPage(): View \ {Session, Random} =
        Catalog.shell("Sign In", None, section(Vector#{
            h1Text("Sign In"),
            form(Vector#{
                method("post"),
                action("/login"),
                Csrf.hiddenInput(),
                label(Vector#{ text("Email"), input(Vector#{ type_("email"), name("email") }) }),
                label(Vector#{ text("Password"), input(Vector#{ type_("password"), name("password") }) }),
                button(Vector#{ type_("submit"), text("Sign In") })
            })
        }))

    def loginPostHandler(): Response \ {Req, HttpError, Session, Random, UserStore} = {
        let fm = Req.formParams();
        let email = Map.getWithDefault("email", "", fm);
        let password = Map.getWithDefault("password", "", fm);
        match UserStore.findByEmail(email) {
            case Some(u) if Crypto.verifyPassword(password, u#passwordHash) =>
                Auth.loginSessionWithCsrfRotation("${u#id}");
                Response.seeOther(if (u#role == "admin") "/admin/console" else "/")
            case _ =>
                View.toResponse(Catalog.shell("Sign In", None, section(Vector#{
                    h1Text("Sign In"),
                    pText("Invalid email or password.")
                }))) |> Response.withStatus(Status.unprocessableEntity())
        }
    }
    // ANCHOR_END: setup_and_login

    pub def readRoutes(): Router[{Session, Random, UserStore}] =
        Router.empty()
            |> Router.get("/setup", setupGetHandler)
            |> Router.get("/login", loginPage)

    pub def mutationRoutes(pbkdf2Iterations: Int32): Router[{Req, HttpError, Session, Random, UserStore}] =
        Router.empty()
            |> Router.post("/setup", () -> setupPostHandler(pbkdf2Iterations))
            |> Router.post("/login", loginPostHandler)
            |> Router.post("/logout", () -> {
                Auth.logoutSession();
                Response.seeOther("/")
            })
}
