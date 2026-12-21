pub mod Weft.Admin.Ui {
    use Weft.Admin.Action
    use Weft.Admin.Action.BulkAction
    use Weft.Admin.Action.RowAction
    use Weft.Admin.Audit
    use Weft.Admin.Audit.AuditEntry
    use Weft.Admin.Field
    use Weft.Admin.Field.Column
    use Weft.Admin.Filter
    use Weft.Admin.Filter.FilterKind
    use Weft.Admin.Filter.FilterOption
    use Weft.Admin.Filter.FilterSpec
    use Weft.Admin.Types
    use Weft.Admin.Types.CascadeImpact
    use Weft.Admin.Types.DetailCard
    use Weft.Admin.Types.DetailMeta
    use Weft.Admin.Types.KpiCard
    use Weft.Admin.Types.ListQuery
    use Weft.Admin.Types.ListResult
    use Weft.Admin.Types.LookupOption
    use Weft.Admin.Types.NavItem
    use Weft.Admin.Types.Perm
    use Weft.Admin.Types.SearchHit
    use Weft.Admin.Types.SiteContext
    use Weft.Admin.Types.Tone
    use Weft.Auth
    use Weft.Sql.Expr.SortDir
    use Weft.Url
    use Weft.View

    // =========================================================================
    // Inline SVG Micro-Icons (Zero External Font/Icon Dependencies)
    // =========================================================================

    def iconBrand(): View =
        View.raw("<svg class=\"wa-ico wa-brand-ico\" viewBox=\"0 0 20 20\" fill=\"none\" aria-hidden=\"true\"><rect x=\"2.5\" y=\"2.5\" width=\"6\" height=\"6\" rx=\"1.2\" stroke=\"currentColor\" stroke-width=\"1.7\"/><rect x=\"11.5\" y=\"2.5\" width=\"6\" height=\"6\" rx=\"1.2\" stroke=\"currentColor\" stroke-width=\"1.7\"/><rect x=\"2.5\" y=\"11.5\" width=\"6\" height=\"6\" rx=\"1.2\" stroke=\"currentColor\" stroke-width=\"1.7\"/><rect x=\"11.5\" y=\"11.5\" width=\"6\" height=\"6\" rx=\"1.2\" fill=\"currentColor\"/></svg>")

    def iconSearch(): View =
        View.raw("<svg class=\"wa-ico\" viewBox=\"0 0 16 16\" fill=\"none\" aria-hidden=\"true\"><circle cx=\"7\" cy=\"7\" r=\"4.8\" stroke=\"currentColor\" stroke-width=\"1.6\"/><path d=\"M10.7 10.7L14 14\" stroke=\"currentColor\" stroke-width=\"1.6\" stroke-linecap=\"round\"/></svg>")

    def iconPlus(): View =
        View.raw("<svg class=\"wa-ico\" viewBox=\"0 0 16 16\" fill=\"none\" aria-hidden=\"true\"><path d=\"M8 3.2v9.6M3.2 8h9.6\" stroke=\"currentColor\" stroke-width=\"1.8\" stroke-linecap=\"round\"/></svg>")

    def iconPencil(): View =
        View.raw("<svg class=\"wa-ico\" viewBox=\"0 0 16 16\" fill=\"none\" aria-hidden=\"true\"><path d=\"M11.3 2.5l2.2 2.2-7.8 7.8-2.8.6.6-2.8 7.8-7.8z\" stroke=\"currentColor\" stroke-width=\"1.4\" stroke-linejoin=\"round\"/></svg>")

    def iconHome(): View =
        View.raw("<svg class=\"wa-ico\" viewBox=\"0 0 16 16\" fill=\"none\" aria-hidden=\"true\"><path d=\"M2.5 7.2L8 2.6l5.5 4.6V13a.8.8 0 01-.8.8H9.8V9.6H6.2v4.2H3.3a.8.8 0 01-.8-.8V7.2z\" stroke=\"currentColor\" stroke-width=\"1.4\" stroke-linejoin=\"round\"/></svg>")

    def iconMenu(): View =
        View.raw("<svg class=\"wa-ico\" viewBox=\"0 0 16 16\" fill=\"none\" aria-hidden=\"true\"><path d=\"M2.5 4.2h11M2.5 8h11M2.5 11.8h11\" stroke=\"currentColor\" stroke-width=\"1.6\" stroke-linecap=\"round\"/></svg>")

    def iconTheme(): View =
        View.raw("<svg class=\"wa-ico\" viewBox=\"0 0 16 16\" fill=\"none\" aria-hidden=\"true\"><circle cx=\"8\" cy=\"8\" r=\"5.5\" stroke=\"currentColor\" stroke-width=\"1.5\"/><path d=\"M8 2.5a5.5 5.5 0 010 11V2.5z\" fill=\"currentColor\"/></svg>")

    def iconDownload(): View =
        View.raw("<svg class=\"wa-ico\" viewBox=\"0 0 16 16\" fill=\"none\" aria-hidden=\"true\"><path d=\"M8 2.5v7.8M5 7.6L8 10.6l3-3M2.8 13.2h10.4\" stroke=\"currentColor\" stroke-width=\"1.5\" stroke-linecap=\"round\" stroke-linejoin=\"round\"/></svg>")

    def iconExternal(): View =
        View.raw("<svg class=\"wa-ico\" viewBox=\"0 0 16 16\" fill=\"none\" aria-hidden=\"true\"><path d=\"M9.5 2.8h3.7v3.7M13.2 2.8L7.4 8.6M11.6 9.5v3.2a.8.8 0 01-.8.8H3.3a.8.8 0 01-.8-.8V5.2a.8.8 0 01.8-.8h3.2\" stroke=\"currentColor\" stroke-width=\"1.4\" stroke-linecap=\"round\" stroke-linejoin=\"round\"/></svg>")

    // =========================================================================
    // Embedded Django-Inspired Modernized Stylesheet (Light + Dark)
    // =========================================================================

    def themeInitScript(): String =
        "(function(){try{" +
        "var t=localStorage.getItem('wa-theme');" +
        "if(t==='dark'||t==='light'){document.documentElement.setAttribute('data-theme',t);}" +
        "if(localStorage.getItem('wa-nav-collapsed')==='1'){document.documentElement.classList.add('wa-nav-collapsed');}" +
        "}catch(e){}})();"

    def adminCss(): String =
        ":root{" +
        "--wa-header-bg:#1d3f52;--wa-header-border:#132c3a;--wa-brand:#f5df8c;--wa-header-ink:#e6f0f5;--wa-header-muted:#a9c5d4;" +
        "--wa-crumb-bg:#295770;--wa-crumb-border:#1f4458;--wa-crumb-link:#cce1ec;--wa-crumb-ink:#ffffff;" +
        "--wa-module-bg:#2a5b75;--wa-module-ink:#ffffff;" +
        "--wa-fieldset-bg:#ebf1f5;--wa-fieldset-ink:#1a3c4f;" +
        "--wa-bg:#f5f7f9;--wa-surface:#ffffff;--wa-surface-alt:#f8fafb;--wa-surface-tint:#ecf3f7;--wa-row-sel:#fffce6;" +
        "--wa-border:#d5dfe6;--wa-border-subtle:#e6edf2;--wa-border-strong:#b8c7d2;" +
        "--wa-ink:#1a232b;--wa-ink-secondary:#3e4f5d;--wa-muted:#617382;" +
        "--wa-link:#1e5d7f;--wa-link-hover:#133e56;" +
        "--wa-primary:#23546e;--wa-primary-hover:#193e52;" +
        "--wa-add:#1f7a4c;--wa-edit:#b46b14;" +
        "--wa-danger:#ba2121;--wa-danger-hover:#991b1b;--wa-danger-bg:#fef2f2;--wa-danger-border:#fecaca;" +
        "--wa-success:#166534;--wa-success-bg:#ecfdf3;--wa-success-border:#bbf7d0;" +
        "--wa-warn:#9a5508;--wa-warn-bg:#fffbeb;--wa-warn-border:#fde68a;" +
        "--wa-info:#0c5f8a;--wa-info-bg:#eff8ff;--wa-info-border:#bae6fd;" +
        "--wa-focus:rgba(38,102,136,0.22);--wa-radius:5px;--wa-shadow:0 1px 2px rgba(15,35,48,0.05);" +
        "}" +
        "[data-theme=dark]{" +
        "--wa-header-bg:#132834;--wa-header-border:#0c1a22;--wa-brand:#f5df8c;--wa-header-ink:#e2edf3;--wa-header-muted:#8eb0c2;" +
        "--wa-crumb-bg:#1b3849;--wa-crumb-border:#132834;--wa-crumb-link:#9ec8de;--wa-crumb-ink:#f2f7fa;" +
        "--wa-module-bg:#1e4357;--wa-module-ink:#f0f6fa;" +
        "--wa-fieldset-bg:#18242d;--wa-fieldset-ink:#c7dfec;" +
        "--wa-bg:#0e1419;--wa-surface:#141b22;--wa-surface-alt:#182129;--wa-surface-tint:#1b2a35;--wa-row-sel:#2c2814;" +
        "--wa-border:#263440;--wa-border-subtle:#1e2a34;--wa-border-strong:#354858;" +
        "--wa-ink:#e6eef4;--wa-ink-secondary:#bac9d6;--wa-muted:#869aa9;" +
        "--wa-link:#7cc1e6;--wa-link-hover:#a8d9f4;" +
        "--wa-primary:#2c6b8c;--wa-primary-hover:#377fa5;" +
        "--wa-add:#4ade80;--wa-edit:#fbbf24;" +
        "--wa-danger:#c93535;--wa-danger-hover:#df4141;--wa-danger-bg:rgba(201,53,53,0.16);--wa-danger-border:rgba(248,113,113,0.35);" +
        "--wa-success:#4ade80;--wa-success-bg:rgba(34,197,94,0.14);--wa-success-border:rgba(74,222,128,0.32);" +
        "--wa-warn:#fbbf24;--wa-warn-bg:rgba(245,158,11,0.14);--wa-warn-border:rgba(251,191,36,0.32);" +
        "--wa-info:#60bdf5;--wa-info-bg:rgba(56,189,248,0.14);--wa-info-border:rgba(96,189,245,0.32);" +
        "--wa-focus:rgba(124,193,230,0.28);--wa-shadow:0 1px 3px rgba(0,0,0,0.32);" +
        "}" +
        "*{box-sizing:border-box;}" +
        "body{margin:0;background:var(--wa-bg);color:var(--wa-ink);font:13.5px/1.5 -apple-system,BlinkMacSystemFont,'Inter','Segoe UI',Roboto,sans-serif;-webkit-font-smoothing:antialiased;}" +
        "a{color:var(--wa-link);text-decoration:none;}a:hover{color:var(--wa-link-hover);text-decoration:underline;}" +
        ".wa-ico{width:14px;height:14px;flex-shrink:0;display:inline-block;vertical-align:-2px;}" +
        ".wa-brand-ico{width:17px;height:17px;color:var(--wa-brand);}" +
        ".wa-muted{color:var(--wa-muted);}.wa-num{font-variant-numeric:tabular-nums;}.wa-right{text-align:right;}" +
        ".wa-code{font:12px/1.35 ui-monospace,SFMono-Regular,Menlo,Consolas,monospace;background:var(--wa-surface-alt);border:1px solid var(--wa-border);border-radius:4px;padding:1px 6px;color:var(--wa-ink);}" +
        /* Top Signature Header */
        ".wa-header{position:sticky;top:0;z-index:40;height:48px;background:var(--wa-header-bg);color:var(--wa-header-ink);border-bottom:1px solid var(--wa-header-border);padding:0 18px;display:flex;align-items:center;justify-content:space-between;gap:14px;}" +
        ".wa-header-left{display:flex;align-items:center;gap:10px;min-width:0;}" +
        ".wa-brand-link{display:inline-flex;align-items:center;gap:9px;color:var(--wa-brand);font-weight:700;font-size:15.5px;letter-spacing:-0.015em;text-decoration:none;white-space:nowrap;overflow:hidden;text-overflow:ellipsis;}" +
        ".wa-brand-link:hover{color:#fff3bf;text-decoration:none;}" +
        ".wa-header-right{display:flex;align-items:center;gap:10px;flex-shrink:0;}" +
        ".wa-cmdk-trigger{display:inline-flex;align-items:center;gap:8px;background:rgba(255,255,255,0.09);color:var(--wa-header-ink);border:1px solid rgba(255,255,255,0.18);border-radius:4px;padding:5px 10px;font-size:12.5px;cursor:pointer;min-width:190px;justify-content:space-between;transition:background .12s,border-color .12s;}" +
        ".wa-cmdk-trigger:hover{background:rgba(255,255,255,0.16);border-color:rgba(255,255,255,0.3);}" +
        ".wa-cmdk-label{display:inline-flex;align-items:center;gap:6px;color:var(--wa-header-muted);}" +
        ".wa-kbd{font:11px/1 ui-monospace,SFMono-Regular,Menlo,monospace;background:rgba(0,0,0,0.28);border:1px solid rgba(255,255,255,0.2);border-radius:3px;padding:2px 5px;color:#dceaf2;}" +
        ".wa-user-tools{display:flex;align-items:center;gap:8px;font-size:12px;letter-spacing:0.02em;color:var(--wa-header-muted);}" +
        ".wa-user-name{color:#ffffff;font-weight:600;}" +
        ".wa-user-sep{opacity:0.35;}" +
        ".wa-header-link{display:inline-flex;align-items:center;gap:4px;color:var(--wa-header-ink);text-transform:uppercase;font-size:11px;font-weight:600;letter-spacing:0.04em;padding:4px 7px;border-radius:4px;text-decoration:none;}" +
        ".wa-header-link:hover{background:rgba(255,255,255,0.12);color:#fff;text-decoration:none;}" +
        ".wa-icon-btn{display:inline-flex;align-items:center;justify-content:center;width:30px;height:30px;border-radius:4px;border:1px solid rgba(255,255,255,0.18);background:rgba(255,255,255,0.08);color:var(--wa-header-ink);cursor:pointer;padding:0;}" +
        ".wa-icon-btn:hover{background:rgba(255,255,255,0.18);color:#fff;}" +
        /* Signature Breadcrumb Ribbon */
        ".wa-crumb-bar{position:sticky;top:48px;z-index:35;min-height:34px;background:var(--wa-crumb-bg);color:var(--wa-crumb-ink);border-bottom:1px solid var(--wa-crumb-border);padding:5px 18px;display:flex;align-items:center;gap:10px;font-size:12.5px;}" +
        ".wa-nav-menu-btn{display:inline-flex;align-items:center;justify-content:center;width:24px;height:24px;border-radius:3px;border:1px solid rgba(255,255,255,0.2);background:rgba(255,255,255,0.08);color:#fff;cursor:pointer;padding:0;flex-shrink:0;}" +
        ".wa-nav-menu-btn:hover{background:rgba(255,255,255,0.18);}" +
        ".wa-breadcrumbs{display:flex;align-items:center;gap:7px;flex-wrap:wrap;}" +
        ".wa-breadcrumbs a{color:var(--wa-crumb-link);text-decoration:none;}.wa-breadcrumbs a:hover{color:#ffffff;text-decoration:underline;}" +
        ".wa-crumb-sep{opacity:0.55;font-size:13px;line-height:1;}" +
        ".wa-crumb-cur{color:#ffffff;font-weight:500;}" +
        /* Workspace Shell & Collapsible Django Left Nav */
        ".wa-body-shell{display:flex;min-height:calc(100vh - 82px);align-items:stretch;}" +
        ".wa-sidebar{width:262px;flex:0 0 262px;background:var(--wa-surface-alt);border-right:1px solid var(--wa-border);position:sticky;top:82px;height:calc(100vh - 82px);overflow-y:auto;padding:12px 12px 24px;display:flex;flex-direction:column;gap:10px;}" +
        ".wa-nav-rail{width:18px;flex:0 0 18px;background:var(--wa-surface-alt);border-right:1px solid var(--wa-border);border-left:none;border-top:none;border-bottom:none;color:var(--wa-muted);cursor:pointer;display:flex;align-items:flex-start;justify-content:center;padding-top:16px;font-size:12px;font-weight:700;position:sticky;top:82px;height:calc(100vh - 82px);}" +
        ".wa-nav-rail:hover{background:var(--wa-surface-tint);color:var(--wa-ink);}" +
        ".wa-nav-collapsed .wa-sidebar{display:none;}" +
        ".wa-nav-filter-wrap{position:relative;}" +
        ".wa-nav-filter{width:100%;padding:6px 9px;border:1px solid var(--wa-border-strong);border-radius:4px;font:12.5px/1.3 inherit;background:var(--wa-surface);color:var(--wa-ink);}" +
        ".wa-nav-filter:focus{outline:none;border-color:var(--wa-primary);box-shadow:0 0 0 3px var(--wa-focus);}" +
        ".wa-nav-home{display:flex;align-items:center;gap:7px;padding:7px 10px;border:1px solid var(--wa-border);border-radius:4px;background:var(--wa-surface);color:var(--wa-ink);font-weight:600;font-size:13px;text-decoration:none;}" +
        ".wa-nav-home:hover{background:var(--wa-surface-tint);text-decoration:none;}" +
        ".wa-nav-home.is-active{background:var(--wa-surface-tint);border-color:var(--wa-primary);color:var(--wa-link);box-shadow:inset 3px 0 0 var(--wa-primary);}" +
        ".wa-nav-module{border:1px solid var(--wa-border);border-radius:4px;background:var(--wa-surface);overflow:hidden;box-shadow:var(--wa-shadow);}" +
        ".wa-nav-module-head{background:var(--wa-module-bg);color:var(--wa-module-ink);font-size:10.5px;font-weight:700;text-transform:uppercase;letter-spacing:0.07em;padding:5px 10px;}" +
        ".wa-nav-row{display:flex;align-items:center;justify-content:space-between;gap:6px;border-bottom:1px solid var(--wa-border-subtle);padding:0 8px 0 0;}" +
        ".wa-nav-row:last-child{border-bottom:none;}" +
        ".wa-nav-row.is-active{background:var(--wa-surface-tint);box-shadow:inset 3px 0 0 var(--wa-primary);}" +
        ".wa-nav-link{flex:1;min-width:0;display:flex;align-items:center;gap:6px;padding:6px 10px;font-size:13px;color:var(--wa-link);font-weight:500;text-decoration:none;}" +
        ".wa-nav-link:hover{color:var(--wa-link-hover);text-decoration:none;}" +
        ".wa-nav-row.is-active .wa-nav-link{font-weight:700;color:var(--wa-ink);}" +
        ".wa-nav-add{display:inline-flex;align-items:center;gap:2px;font-size:11.5px;font-weight:600;color:var(--wa-add);padding:2px 5px;border-radius:3px;white-space:nowrap;text-decoration:none;}" +
        ".wa-nav-add:hover{background:var(--wa-success-bg);color:var(--wa-add);text-decoration:none;}" +
        ".wa-nav-badge{font-size:10.5px;font-weight:600;background:var(--wa-surface-alt);border:1px solid var(--wa-border);color:var(--wa-muted);border-radius:999px;padding:0 6px;line-height:1.5;}" +
        /* Main Content Area */
        ".wa-main{flex:1;min-width:0;padding:20px 28px 48px;max-width:1460px;}" +
        ".wa-page-head{display:flex;align-items:flex-start;justify-content:space-between;gap:16px;flex-wrap:wrap;margin-bottom:16px;padding-bottom:12px;border-bottom:1px solid var(--wa-border-subtle);}" +
        ".wa-page-head h1{margin:0;font-size:20px;font-weight:500;letter-spacing:-0.015em;color:var(--wa-ink);display:flex;align-items:center;gap:10px;flex-wrap:wrap;}" +
        ".wa-page-sub{margin:3px 0 0;font-size:13px;color:var(--wa-muted);}" +
        ".wa-object-tools{display:flex;align-items:center;gap:8px;flex-wrap:wrap;}" +
        /* Flash Messages */
        ".wa-flash{padding:10px 14px;border-radius:var(--wa-radius);margin-bottom:14px;border:1px solid;border-left-width:4px;font-size:13px;font-weight:500;}" +
        ".wa-flash-ok{background:var(--wa-success-bg);border-color:var(--wa-success-border);border-left-color:var(--wa-success);color:var(--wa-success);}" +
        ".wa-flash-err{background:var(--wa-danger-bg);border-color:var(--wa-danger-border);border-left-color:var(--wa-danger);color:var(--wa-danger);}" +
        ".wa-flash-warn{background:var(--wa-warn-bg);border-color:var(--wa-warn-border);border-left-color:var(--wa-warn);color:var(--wa-warn);}" +
        /* Buttons & Object-Tool Pills */
        ".wa-btn{display:inline-flex;align-items:center;justify-content:center;gap:5px;border-radius:4px;padding:6px 12px;font-size:12.5px;font-weight:600;border:1px solid var(--wa-border-strong);background:var(--wa-surface);color:var(--wa-ink);cursor:pointer;text-decoration:none;line-height:1.25;transition:background .1s,border-color .1s;}" +
        ".wa-btn:hover{background:var(--wa-surface-tint);color:var(--wa-ink);text-decoration:none;}" +
        ".wa-btn-pill{border-radius:999px;padding:6px 14px;font-size:12px;text-transform:uppercase;letter-spacing:0.04em;}" +
        ".wa-btn-primary,.wa-tone-primary.wa-btn{background:var(--wa-primary);border-color:var(--wa-primary);color:#fff;}" +
        ".wa-btn-primary:hover,.wa-tone-primary.wa-btn:hover{background:var(--wa-primary-hover);border-color:var(--wa-primary-hover);color:#fff;}" +
        ".wa-btn-danger,.wa-tone-danger.wa-btn{background:var(--wa-danger);border-color:var(--wa-danger);color:#fff;}" +
        ".wa-btn-danger:hover,.wa-tone-danger.wa-btn:hover{background:var(--wa-danger-hover);border-color:var(--wa-danger-hover);color:#fff;}" +
        ".wa-btn-danger-outline{background:var(--wa-surface);border-color:var(--wa-danger-border);color:var(--wa-danger);}" +
        ".wa-btn-danger-outline:hover{background:var(--wa-danger-bg);border-color:var(--wa-danger);color:var(--wa-danger);}" +
        ".wa-btn-secondary{background:var(--wa-surface-alt);border-color:var(--wa-border-strong);color:var(--wa-ink);}" +
        ".wa-btn-ghost{background:transparent;border-color:var(--wa-border);color:var(--wa-ink-secondary);}" +
        ".wa-btn-ghost:hover{background:var(--wa-surface-tint);color:var(--wa-ink);}" +
        ".wa-btn-sm{padding:5px 10px;font-size:12px;}.wa-btn-xs{padding:3px 8px;font-size:11.5px;}" +
        /* Semantic Badges */
        ".wa-badge{display:inline-flex;align-items:center;padding:2px 8px;border-radius:999px;font-size:11.5px;font-weight:600;border:1px solid transparent;line-height:1.35;}" +
        ".wa-tone-neutral{background:var(--wa-surface-alt);color:var(--wa-ink-secondary);border-color:var(--wa-border);}" +
        ".wa-tone-primary{background:var(--wa-info-bg);color:var(--wa-primary);border-color:var(--wa-info-border);}" +
        ".wa-tone-success{background:var(--wa-success-bg);color:var(--wa-success);border-color:var(--wa-success-border);}" +
        ".wa-tone-warning{background:var(--wa-warn-bg);color:var(--wa-warn);border-color:var(--wa-warn-border);}" +
        ".wa-tone-danger{background:var(--wa-danger-bg);color:var(--wa-danger);border-color:var(--wa-danger-border);}" +
        ".wa-tone-info{background:var(--wa-info-bg);color:var(--wa-info);border-color:var(--wa-info-border);}" +
        /* Modules & Cards (Django Signature Header Band) */
        ".wa-module,.wa-card{background:var(--wa-surface);border:1px solid var(--wa-border);border-radius:var(--wa-radius);margin-bottom:16px;overflow:hidden;box-shadow:var(--wa-shadow);}" +
        ".wa-module-head{display:flex;align-items:center;justify-content:space-between;gap:10px;padding:7px 14px;background:var(--wa-module-bg);color:var(--wa-module-ink);}" +
        ".wa-module-head h2,.wa-module-head h3{margin:0;font-size:11.5px;font-weight:700;text-transform:uppercase;letter-spacing:0.07em;color:var(--wa-module-ink);}" +
        ".wa-module-head a{color:#dceef8;font-size:11.5px;font-weight:500;}.wa-module-head a:hover{color:#fff;}" +
        ".wa-card-head{display:flex;align-items:center;justify-content:space-between;padding:9px 14px;border-bottom:1px solid var(--wa-border);background:var(--wa-fieldset-bg);color:var(--wa-fieldset-ink);}" +
        ".wa-card-head h2,.wa-card-head h3{margin:0;font-size:12.5px;font-weight:700;text-transform:uppercase;letter-spacing:0.05em;}" +
        ".wa-card-body{padding:14px 16px;}" +
        /* Dashboard: KPI Strip + Classic 2-Column App Index + Recent Actions */
        ".wa-kpi-grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(190px,1fr));gap:12px;margin-bottom:18px;}" +
        ".wa-kpi{background:var(--wa-surface);border:1px solid var(--wa-border);border-left:3px solid var(--wa-module-bg);border-radius:var(--wa-radius);padding:12px 14px;display:block;color:inherit;text-decoration:none;box-shadow:var(--wa-shadow);transition:border-color .12s,background .12s;}" +
        ".wa-kpi:hover{background:var(--wa-surface-alt);border-color:var(--wa-primary);text-decoration:none;}" +
        ".wa-kpi-label{font-size:11px;font-weight:700;color:var(--wa-muted);text-transform:uppercase;letter-spacing:0.06em;}" +
        ".wa-kpi-val{font-size:23px;font-weight:700;letter-spacing:-0.02em;margin:3px 0 2px;font-variant-numeric:tabular-nums;color:var(--wa-ink);}" +
        ".wa-kpi-hint{font-size:12px;color:var(--wa-muted);}" +
        ".wa-dash-grid{display:grid;grid-template-columns:minmax(0,1fr) 310px;gap:20px;align-items:start;}" +
        ".wa-app-table{width:100%;border-collapse:collapse;font-size:13.5px;}" +
        ".wa-app-table tr{border-bottom:1px solid var(--wa-border-subtle);}.wa-app-table tr:last-child{border-bottom:none;}" +
        ".wa-app-table tr:hover{background:var(--wa-surface-alt);}" +
        ".wa-app-table th{text-align:left;padding:9px 14px;font-weight:600;}" +
        ".wa-app-table td{padding:9px 12px;white-space:nowrap;width:1%;}" +
        ".wa-app-name{display:inline-flex;align-items:center;gap:8px;}" +
        ".wa-act-link{display:inline-flex;align-items:center;gap:4px;font-size:12.5px;font-weight:600;padding:2px 6px;border-radius:3px;}" +
        ".wa-act-link-add{color:var(--wa-add);}.wa-act-link-add:hover{background:var(--wa-success-bg);color:var(--wa-add);text-decoration:none;}" +
        ".wa-act-link-chg{color:var(--wa-edit);}.wa-act-link-chg:hover{background:var(--wa-warn-bg);color:var(--wa-edit);text-decoration:none;}" +
        /* Dashboard Recent Actions Rail */
        ".wa-recent-panel{background:var(--wa-surface-alt);border:1px solid var(--wa-border);border-radius:var(--wa-radius);overflow:hidden;box-shadow:var(--wa-shadow);}" +
        ".wa-recent-head{padding:9px 14px;border-bottom:1px solid var(--wa-border);background:var(--wa-fieldset-bg);}" +
        ".wa-recent-head h2{margin:0;font-size:12.5px;font-weight:700;text-transform:uppercase;letter-spacing:0.05em;color:var(--wa-fieldset-ink);}" +
        ".wa-recent-head p{margin:2px 0 0;font-size:11.5px;color:var(--wa-muted);}" +
        ".wa-recent-panel-body{padding:10px 14px 14px;}" +
        ".wa-recent-empty{margin:4px 0;font-size:12.5px;}" +
        ".wa-recent-list{list-style:none;margin:0;padding:0;display:flex;flex-direction:column;gap:9px;}" +
        ".wa-recent-item{display:flex;align-items:flex-start;gap:8px;padding-bottom:9px;border-bottom:1px solid var(--wa-border-subtle);}" +
        ".wa-recent-item:last-child{border-bottom:none;padding-bottom:0;}" +
        ".wa-recent-icon{width:18px;height:18px;border-radius:3px;display:inline-flex;align-items:center;justify-content:center;font-size:12px;font-weight:700;flex-shrink:0;margin-top:1px;}" +
        ".wa-act-add{background:var(--wa-success-bg);color:var(--wa-add);}" +
        ".wa-act-chg{background:var(--wa-warn-bg);color:var(--wa-edit);}" +
        ".wa-act-del{background:var(--wa-danger-bg);color:var(--wa-danger);}" +
        ".wa-act-run{background:var(--wa-info-bg);color:var(--wa-info);}" +
        ".wa-recent-body{min-width:0;flex:1;}.wa-recent-link,.wa-recent-title{font-size:12.5px;font-weight:600;display:block;overflow:hidden;text-overflow:ellipsis;}" +
        ".wa-recent-meta{font-size:11.5px;color:var(--wa-muted);margin-top:1px;}" +
        /* Change-List Layout: Main Table Module + Right Django FILTER Rail */
        ".wa-list-layout{display:grid;grid-template-columns:minmax(0,1fr) 244px;gap:18px;align-items:start;}" +
        ".wa-list-layout.no-filters{grid-template-columns:minmax(0,1fr);}" +
        ".wa-toolbar{display:flex;align-items:center;justify-content:space-between;gap:10px;flex-wrap:wrap;padding:10px 14px;border-bottom:1px solid var(--wa-border);background:var(--wa-surface-alt);}" +
        ".wa-search-form{display:flex;align-items:center;gap:6px;flex:1;max-width:460px;}" +
        ".wa-search-box{position:relative;flex:1;display:flex;align-items:center;}" +
        ".wa-search-box .wa-ico{position:absolute;left:9px;color:var(--wa-muted);pointer-events:none;}" +
        ".wa-search-input{flex:1;width:100%;padding:6px 10px;border:1px solid var(--wa-border-strong);border-radius:4px;font:13px/1.3 inherit;background:var(--wa-surface);color:var(--wa-ink);}" +
        ".wa-search-box .wa-search-input{padding-left:30px;}" +
        ".wa-search-input:focus{outline:none;border-color:var(--wa-primary);box-shadow:0 0 0 3px var(--wa-focus);}" +
        ".wa-toolbar-meta{display:flex;align-items:center;gap:10px;font-size:12.5px;color:var(--wa-muted);}" +
        ".wa-chips{display:flex;gap:6px;flex-wrap:wrap;padding:7px 14px;border-bottom:1px solid var(--wa-border);background:var(--wa-surface);align-items:center;font-size:12px;}" +
        ".wa-chip{display:inline-flex;align-items:center;gap:5px;background:var(--wa-surface-tint);color:var(--wa-link);border:1px solid var(--wa-border);border-radius:999px;padding:1px 9px;font-weight:500;text-decoration:none;}" +
        ".wa-chip:hover{background:var(--wa-danger-bg);color:var(--wa-danger);border-color:var(--wa-danger-border);text-decoration:none;}" +
        ".wa-bulk-bar{display:flex;align-items:center;gap:8px;flex-wrap:wrap;padding:8px 14px;border-bottom:1px solid var(--wa-border);background:var(--wa-surface-alt);font-size:12.5px;}" +
        ".wa-sel-count{margin-left:auto;font-size:12px;color:var(--wa-muted);font-variant-numeric:tabular-nums;}" +
        /* High-Density Zebra Data Table */
        ".wa-table-scroll{overflow-x:auto;}" +
        ".wa-table{width:100%;border-collapse:collapse;font-size:13px;}" +
        ".wa-table th{text-align:left;font-size:11px;font-weight:700;text-transform:uppercase;letter-spacing:0.05em;color:var(--wa-ink-secondary);padding:8px 12px;border-bottom:1px solid var(--wa-border);background:var(--wa-fieldset-bg);white-space:nowrap;}" +
        ".wa-table th.is-sorted{background:var(--wa-surface-tint);color:var(--wa-ink);}" +
        ".wa-table th a{color:inherit;text-decoration:none;display:inline-flex;align-items:center;gap:4px;}.wa-table th a:hover{color:var(--wa-link);}" +
        ".wa-sort-arrow{color:var(--wa-primary);font-size:10px;}" +
        ".wa-table td{padding:8px 12px;border-bottom:1px solid var(--wa-border-subtle);vertical-align:middle;}" +
        ".wa-table tbody tr:nth-child(even){background:var(--wa-surface-alt);}" +
        ".wa-table tbody tr:hover{background:var(--wa-surface-tint);}" +
        ".wa-table tbody tr.is-selected{background:var(--wa-row-sel);}" +
        ".wa-table-compact td,.wa-table-compact th{padding:6px 10px;}" +
        ".wa-row-link{font-weight:600;color:var(--wa-link);}.wa-row-link:hover{color:var(--wa-link-hover);}" +
        ".wa-thumb{width:32px;height:32px;border-radius:4px;object-fit:cover;border:1px solid var(--wa-border);display:block;}" +
        ".wa-thumb-empty{color:var(--wa-muted);}" +
        ".wa-pagination{display:flex;align-items:center;justify-content:space-between;gap:10px;flex-wrap:wrap;padding:9px 14px;font-size:12.5px;color:var(--wa-muted);background:var(--wa-surface-alt);border-top:1px solid var(--wa-border-subtle);}" +
        ".wa-page-links{display:flex;gap:6px;align-items:center;}" +
        /* Iconic Django FILTER Sidebar */
        ".wa-facet-panel{background:var(--wa-surface-alt);border:1px solid var(--wa-border);border-radius:var(--wa-radius);overflow:hidden;box-shadow:var(--wa-shadow);}" +
        ".wa-facet-body{padding:12px 0;display:flex;flex-direction:column;gap:14px;}" +
        ".wa-facet-group{padding:0 12px;}" +
        ".wa-facet-group h4{margin:0 0 6px;font-size:12px;font-weight:700;color:var(--wa-ink-secondary);padding-left:4px;}" +
        ".wa-facet-opt{display:flex;align-items:center;justify-content:space-between;padding:4px 8px 4px 10px;border-left:3px solid transparent;font-size:12.5px;color:var(--wa-muted);text-decoration:none;margin-bottom:1px;border-radius:0 3px 3px 0;}" +
        ".wa-facet-opt:hover{color:var(--wa-ink);background:var(--wa-surface-tint);text-decoration:none;}" +
        ".wa-facet-opt.is-active{border-left-color:var(--wa-primary);background:var(--wa-surface-tint);color:var(--wa-link);font-weight:700;}" +
        ".wa-facet-count{font-size:11px;color:var(--wa-muted);font-variant-numeric:tabular-nums;}" +
        ".wa-range-form{display:flex;flex-direction:column;gap:6px;padding-left:4px;}" +
        ".wa-range-form input{padding:5px 8px;border:1px solid var(--wa-border-strong);border-radius:4px;font:12px/1.3 inherit;width:100%;background:var(--wa-surface);color:var(--wa-ink);}" +
        /* Change-Form: Fieldset Bands + Horizontal Django Aligned Rows */
        ".wa-fieldset{background:var(--wa-surface);border:1px solid var(--wa-border);border-top:2px solid var(--wa-module-bg);border-radius:var(--wa-radius);margin-bottom:16px;overflow:hidden;box-shadow:var(--wa-shadow);}" +
        ".wa-fieldset-plain{border-top:1px solid var(--wa-border);}" +
        ".wa-fieldset-head,.wa-fieldset-summary{padding:8px 16px;background:var(--wa-fieldset-bg);border-bottom:1px solid var(--wa-border);display:flex;align-items:center;justify-content:space-between;gap:10px;}" +
        ".wa-fieldset-head h3,.wa-fieldset-title{margin:0;font-size:12px;font-weight:700;text-transform:uppercase;letter-spacing:0.06em;color:var(--wa-fieldset-ink);}" +
        ".wa-fieldset-desc{margin:0;font-size:12px;font-weight:400;text-transform:none;letter-spacing:0;color:var(--wa-muted);}" +
        ".wa-fieldset-summary{cursor:pointer;list-style:none;}.wa-fieldset-summary::-webkit-details-marker{display:none;}" +
        ".wa-collapse-hint::after{content:'(Show)';font-size:11.5px;font-weight:600;color:var(--wa-link);text-transform:none;letter-spacing:0;}" +
        "details[open]>.wa-fieldset-summary .wa-collapse-hint::after{content:'(Hide)';}" +
        ".wa-fieldset-body{padding:0;}" +
        ".wa-form-rows .weft-field{display:grid;grid-template-columns:185px minmax(0,1fr);column-gap:18px;row-gap:4px;align-items:start;padding:11px 16px;border-bottom:1px solid var(--wa-border-subtle);}" +
        ".wa-form-rows .weft-field:last-child{border-bottom:none;}" +
        ".wa-form-rows .weft-field>label{grid-column:1;padding-top:7px;font-size:13px;font-weight:600;color:var(--wa-ink-secondary);}" +
        ".wa-form-rows .weft-field>input,.wa-form-rows .weft-field>select,.wa-form-rows .weft-field>textarea,.wa-form-rows .weft-field>.wa-readonly-box,.wa-form-rows .weft-field>.wa-fk-row,.wa-form-rows .weft-field>.wa-fk-results,.wa-form-rows .weft-field>.wa-radio-group{grid-column:2;max-width:540px;}" +
        ".wa-form-rows .weft-field>textarea{max-width:680px;}" +
        ".wa-form-rows .weft-field>.weft-help,.wa-form-rows .weft-field>.weft-error,.wa-form-rows .weft-field>.weft-field-errors{grid-column:2;}" +
        ".wa-form-rows .weft-field.weft-field-checkbox>label{grid-column:2;display:inline-flex;align-items:center;gap:8px;padding-top:2px;cursor:pointer;font-weight:600;color:var(--wa-ink);}" +
        ".weft-field input[type=text],.weft-field input[type=email],.weft-field input[type=password],.weft-field input[type=number],.weft-field input[type=date],.weft-field input[type=datetime-local],.weft-field input[type=search],.weft-field select,.weft-field textarea{padding:7px 10px;border:1px solid var(--wa-border-strong);border-radius:4px;font:13.5px/1.4 inherit;background:var(--wa-surface);color:var(--wa-ink);width:100%;}" +
        ".weft-field input:focus,.weft-field select:focus,.weft-field textarea:focus{outline:none;border-color:var(--wa-primary);box-shadow:0 0 0 3px var(--wa-focus);}" +
        ".weft-field input[type=checkbox],.weft-field input[type=radio]{width:auto;accent-color:var(--wa-primary);}" +
        ".weft-field.has-error input,.weft-field.has-error select,.weft-field.has-error textarea{border-color:var(--wa-danger);}" +
        ".weft-help,.weft-field-help{color:var(--wa-muted);font-size:12px;display:block;}" +
        ".weft-error,.weft-field-errors{color:var(--wa-danger);font-size:12px;font-weight:500;display:flex;flex-direction:column;gap:2px;}" +
        ".weft-form-errors{background:var(--wa-danger-bg);border:1px solid var(--wa-danger-border);border-left:4px solid var(--wa-danger);color:var(--wa-danger);border-radius:var(--wa-radius);padding:10px 14px;margin-bottom:14px;font-size:13px;}" +
        ".weft-form-errors ul{margin:0;padding-left:18px;}" +
        ".wa-readonly-box{padding:7px 10px;border-radius:4px;background:var(--wa-surface-alt);border:1px solid var(--wa-border);color:var(--wa-muted);font-size:13px;}" +
        ".wa-radio-group{display:flex;gap:14px;flex-wrap:wrap;padding-top:6px;}.wa-radio-opt{display:inline-flex;align-items:center;gap:6px;font-weight:500;cursor:pointer;}" +
        ".wa-fk-row{display:flex;gap:6px;}.wa-fk-id{max-width:100px;font-family:ui-monospace,SFMono-Regular,Menlo,monospace;}.wa-fk-search{flex:1;}" +
        ".wa-fk-results{display:flex;flex-direction:column;gap:3px;margin-top:4px;}" +
        ".wa-fk-opt{display:flex;justify-content:space-between;padding:6px 9px;border:1px solid var(--wa-border);border-radius:4px;background:var(--wa-surface);color:var(--wa-ink);cursor:pointer;text-align:left;font-size:12.5px;}" +
        ".wa-fk-opt:hover{background:var(--wa-surface-tint);border-color:var(--wa-primary);}" +
        /* Classic Django Submit Row */
        ".wa-submit-row{display:flex;align-items:center;justify-content:space-between;gap:12px;flex-wrap:wrap;padding:11px 16px;margin:16px 0 20px;background:var(--wa-surface-alt);border:1px solid var(--wa-border);border-radius:var(--wa-radius);}" +
        ".wa-submit-left,.wa-submit-right{display:flex;align-items:center;gap:8px;flex-wrap:wrap;}" +
        /* Detail Summary Cards */
        ".wa-detail-cards{display:grid;grid-template-columns:repeat(auto-fit,minmax(290px,1fr));gap:14px;margin-bottom:16px;}" +
        ".wa-detail-cards .wa-module{margin-bottom:0;}" +
        ".wa-kv-list{margin:0;}" +
        ".wa-kv-row{display:grid;grid-template-columns:136px minmax(0,1fr);gap:10px;padding:8px 14px;border-bottom:1px solid var(--wa-border-subtle);font-size:13px;}" +
        ".wa-kv-row:last-child{border-bottom:none;}" +
        ".wa-kv-row dt{color:var(--wa-muted);font-weight:600;}.wa-kv-row dd{margin:0;color:var(--wa-ink);overflow-wrap:anywhere;}" +
        ".wa-kv-row pre{margin:0;padding:8px;background:var(--wa-surface-alt);border:1px solid var(--wa-border);border-radius:4px;overflow-x:auto;font-size:12px;}" +
        /* Tabular Inlines (Django TabularInline Inspired) */
        ".wa-inline-add{padding:9px 14px;border-top:1px solid var(--wa-border);background:var(--wa-surface-alt);}" +
        ".wa-inline-add-trigger{cursor:pointer;list-style:none;display:inline-flex;align-items:center;gap:5px;font-size:12.5px;font-weight:600;color:var(--wa-add);}" +
        ".wa-inline-add-trigger::-webkit-details-marker{display:none;}.wa-inline-add-trigger:hover{text-decoration:underline;}" +
        ".wa-inline-add-form,.wa-inline-edit-form{margin-top:10px;padding:12px 14px;background:var(--wa-surface);border:1px solid var(--wa-border);border-radius:4px;text-align:left;}" +
        ".wa-inline-add-form .wa-fieldset,.wa-inline-edit-form .wa-fieldset{border:none;box-shadow:none;margin:0;background:transparent;}" +
        ".wa-inline-add-form .wa-form-rows,.wa-inline-edit-form .wa-form-rows{display:grid;grid-template-columns:repeat(auto-fit,minmax(175px,1fr));gap:10px 12px;}" +
        ".wa-inline-add-form .wa-form-rows .weft-field,.wa-inline-edit-form .wa-form-rows .weft-field{display:flex;flex-direction:column;gap:4px;padding:0;border-bottom:none;}" +
        ".wa-inline-add-form .wa-form-rows .weft-field>label,.wa-inline-edit-form .wa-form-rows .weft-field>label{padding-top:0;font-size:11.5px;}" +
        ".wa-inline-edit-disclosure{position:relative;display:inline-block;}" +
        ".wa-inline-edit-disclosure>summary{list-style:none;}.wa-inline-edit-disclosure>summary::-webkit-details-marker{display:none;}" +
        ".wa-inline-edit-form{min-width:340px;max-width:480px;box-shadow:0 8px 24px rgba(15,35,48,0.14);}" +
        ".wa-inline-form-actions{margin-top:10px;display:flex;gap:8px;justify-content:flex-end;}" +
        ".wa-inline-row-actions{display:flex;justify-content:flex-end;gap:6px;align-items:flex-start;flex-wrap:wrap;}" +
        ".wa-inline-del-form{display:inline;}" +
        ".wa-inline-flash{padding:8px 14px;background:var(--wa-success-bg);color:var(--wa-success);font-size:12.5px;font-weight:500;border-bottom:1px solid var(--wa-success-border);}" +
        ".wa-empty-inline{padding:12px 14px;margin:0;font-size:13px;}" +
        /* Change History & Diff Table */
        ".wa-audit-list{display:flex;flex-direction:column;gap:10px;}" +
        ".wa-audit-item{border:1px solid var(--wa-border);border-radius:4px;padding:10px 12px;background:var(--wa-surface-alt);}" +
        ".wa-audit-head{display:flex;align-items:center;gap:8px;flex-wrap:wrap;margin-bottom:4px;font-size:13px;}" +
        ".wa-audit-time{margin-left:auto;font-size:12px;}" +
        ".wa-audit-meta{display:flex;align-items:center;gap:10px;font-size:12px;margin-bottom:6px;}" +
        ".wa-link-subtle{font-size:12px;font-weight:600;}" +
        ".wa-diff-table{width:100%;border-collapse:collapse;font-size:12px;margin-top:6px;border:1px solid var(--wa-border);background:var(--wa-surface);}" +
        ".wa-diff-table th,.wa-diff-table td{padding:5px 8px;border-bottom:1px solid var(--wa-border-subtle);text-align:left;}" +
        ".wa-diff-table th{background:var(--wa-fieldset-bg);font-size:11px;text-transform:uppercase;letter-spacing:0.04em;color:var(--wa-ink-secondary);}" +
        ".wa-diff-before{background:var(--wa-danger-bg);color:var(--wa-danger);font-family:ui-monospace,SFMono-Regular,Menlo,monospace;}" +
        ".wa-diff-after{background:var(--wa-success-bg);color:var(--wa-success);font-family:ui-monospace,SFMono-Regular,Menlo,monospace;}" +
        /* Cmd+K Quick Jump Modal */
        ".wa-dialog{border:1px solid var(--wa-border-strong);border-radius:6px;padding:0;max-width:580px;width:92%;background:var(--wa-surface);color:var(--wa-ink);box-shadow:0 22px 54px rgba(10,24,34,0.34);}" +
        ".wa-dialog::backdrop{background:rgba(12,26,36,0.52);backdrop-filter:blur(2px);}" +
        ".wa-dialog-head{display:flex;align-items:center;gap:8px;padding:10px 14px;border-bottom:1px solid var(--wa-border);background:var(--wa-surface-alt);}" +
        ".wa-dialog-body{padding:10px 14px 14px;max-height:60vh;overflow-y:auto;}" +
        ".wa-hit{display:flex;justify-content:space-between;align-items:center;gap:12px;padding:8px 10px;border-radius:4px;color:var(--wa-ink);text-decoration:none;border-bottom:1px solid var(--wa-border-subtle);}" +
        ".wa-hit:last-child{border-bottom:none;}.wa-hit:hover{background:var(--wa-surface-tint);text-decoration:none;}" +
        /* Responsive */
        "@media(max-width:980px){" +
        ".wa-sidebar{display:none;position:fixed;left:0;top:82px;z-index:50;box-shadow:4px 0 24px rgba(0,0,0,0.2);}" +
        ".wa-nav-open .wa-sidebar{display:flex;}.wa-nav-rail{display:none;}" +
        ".wa-dash-grid,.wa-list-layout{grid-template-columns:1fr;}" +
        ".wa-main{padding:16px 16px 40px;}" +
        ".wa-cmdk-trigger{min-width:auto;}.wa-user-welcome{display:none;}" +
        "}" +
        "@media(max-width:720px){" +
        ".wa-form-rows .weft-field{grid-template-columns:1fr;gap:5px;}" +
        ".wa-form-rows .weft-field>label,.wa-form-rows .weft-field>input,.wa-form-rows .weft-field>select,.wa-form-rows .weft-field>textarea,.wa-form-rows .weft-field>.wa-readonly-box,.wa-form-rows .weft-field>.wa-fk-row,.wa-form-rows .weft-field>.wa-fk-results,.wa-form-rows .weft-field>.wa-radio-group,.wa-form-rows .weft-field>.weft-help,.wa-form-rows .weft-field>.weft-error,.wa-form-rows .weft-field>.weft-field-errors,.wa-form-rows .weft-field.weft-field-checkbox>label{grid-column:1;max-width:100%;}" +
        "}"

    def adminScript(): String =
        "(function(){" +
        "function updateSelectionUi(){" +
        "var boxes=document.querySelectorAll('.wa-row-check');var sel=0;" +
        "for(var i=0;i<boxes.length;i++){var tr=boxes[i].closest('tr');if(boxes[i].checked){sel++;if(tr)tr.classList.add('is-selected');}else if(tr){tr.classList.remove('is-selected');}}" +
        "var counter=document.querySelector('[data-wa-sel-count]');if(counter){counter.textContent=sel+' of '+boxes.length+' selected';}" +
        "}" +
        "function syncNavRail(){" +
        "var rail=document.querySelector('[data-wa-nav-rail]');if(!rail)return;" +
        "rail.textContent=document.documentElement.classList.contains('wa-nav-collapsed')?'»':'«';" +
        "}" +
        "syncNavRail();updateSelectionUi();" +
        "document.addEventListener('keydown',function(e){" +
        "if((e.metaKey||e.ctrlKey)&&e.key.toLowerCase()==='k'){" +
        "var d=document.getElementById('wa-cmdk-dialog');if(d&&d.showModal){e.preventDefault();d.showModal();var inp=d.querySelector('input[type=search]');if(inp)inp.focus();}" +
        "}});" +
        "document.addEventListener('change',function(e){" +
        "if(e.target&&e.target.matches('[data-wa-select-all]')){" +
        "var boxes=document.querySelectorAll('.wa-row-check');for(var i=0;i<boxes.length;i++){boxes[i].checked=e.target.checked;}updateSelectionUi();" +
        "}else if(e.target&&e.target.matches('.wa-row-check')){updateSelectionUi();}" +
        "});" +
        "document.addEventListener('input',function(e){" +
        "if(e.target&&e.target.matches('[data-wa-nav-filter]')){" +
        "var term=e.target.value.trim().toLowerCase();" +
        "var mods=document.querySelectorAll('.wa-nav-module');" +
        "for(var i=0;i<mods.length;i++){var rows=mods[i].querySelectorAll('.wa-nav-row');var shown=0;" +
        "for(var j=0;j<rows.length;j++){var ok=!term||rows[j].textContent.toLowerCase().indexOf(term)!==-1;rows[j].style.display=ok?'':'none';if(ok)shown++;}" +
        "mods[i].style.display=shown>0?'':'none';}" +
        "}" +
        "});" +
        "document.addEventListener('click',function(e){" +
        "var tBtn=e.target.closest&&e.target.closest('[data-wa-theme-toggle]');" +
        "if(tBtn){var cur=document.documentElement.getAttribute('data-theme');var next=cur==='dark'?'light':'dark';document.documentElement.setAttribute('data-theme',next);try{localStorage.setItem('wa-theme',next);}catch(err){}}" +
        "var nBtn=e.target.closest&&e.target.closest('[data-wa-toggle-nav]');" +
        "if(nBtn){if(window.innerWidth<=980){document.documentElement.classList.toggle('wa-nav-open');}else{document.documentElement.classList.toggle('wa-nav-collapsed');try{localStorage.setItem('wa-nav-collapsed',document.documentElement.classList.contains('wa-nav-collapsed')?'1':'0');}catch(err){}syncNavRail();}}" +
        "var openBtn=e.target.closest&&e.target.closest('[data-wa-open-cmdk]');" +
        "if(openBtn){var d=document.getElementById('wa-cmdk-dialog');if(d&&d.showModal){d.showModal();var inp=d.querySelector('input[type=search]');if(inp)inp.focus();}}" +
        "var closeBtn=e.target.closest&&e.target.closest('[data-wa-close-cmdk]');" +
        "if(closeBtn){var d2=document.getElementById('wa-cmdk-dialog');if(d2&&d2.close)d2.close();}" +
        "if(e.target&&e.target.id==='wa-cmdk-dialog'&&e.target.close){e.target.close();}" +
        "var pick=e.target.closest&&e.target.closest('[data-wa-fk-pick]');" +
        "if(pick){var tid=pick.getAttribute('data-target');var rid=pick.getAttribute('data-results');var val=pick.getAttribute('data-value');var lbl=pick.getAttribute('data-label');" +
        "var el=document.getElementById(tid);if(el)el.value=val;var sel=document.getElementById(tid+'-search');if(sel)sel.value=lbl;var res=document.getElementById(rid);if(res)res.innerHTML='';}" +
        "});" +
        // Progressive fetch fallback when HTMX is not loaded (e.g. offline/zero-CDN configs)
        "var cmdkTimer=null;var fkTimer=null;" +
        "document.addEventListener('input',function(e){" +
        "if(window.htmx)return;" +
        "if(e.target&&e.target.id==='wa-cmdk-input'){clearTimeout(cmdkTimer);var url=e.target.getAttribute('data-wa-search-url');var q=e.target.value;" +
        "cmdkTimer=setTimeout(function(){fetch(url+'?q='+encodeURIComponent(q),{headers:{'HX-Request':'true'}}).then(function(r){return r.text();}).then(function(h){var box=document.getElementById('wa-cmdk-results');if(box)box.innerHTML=h;});},180);}" +
        "if(e.target&&e.target.hasAttribute('data-wa-fk-search')){clearTimeout(fkTimer);var base=e.target.getAttribute('data-wa-fk-search');var rid=e.target.getAttribute('data-wa-fk-results');var q2=e.target.value;" +
        "fkTimer=setTimeout(function(){fetch(base+'&q='+encodeURIComponent(q2),{headers:{'HX-Request':'true'}}).then(function(r){return r.text();}).then(function(h){var box=document.getElementById(rid);if(box)box.innerHTML=h;});},180);}" +
        "});" +
        "document.addEventListener('submit',function(e){" +
        "if(window.htmx)return;" +
        "var fm=e.target;if(!fm||!fm.hasAttribute('data-wa-inline-form'))return;" +
        "var cmsg=fm.getAttribute('data-wa-confirm');if(cmsg&&!window.confirm(cmsg)){e.preventDefault();return;}" +
        "e.preventDefault();var sid=fm.getAttribute('data-wa-inline-form');var body=new URLSearchParams(new FormData(fm));" +
        "fetch(fm.action,{method:'POST',headers:{'HX-Request':'true','Content-Type':'application/x-www-form-urlencoded'},body:body.toString()})" +
        ".then(function(r){return r.text();}).then(function(h){var sec=document.getElementById(sid);if(sec&&h)sec.outerHTML=h;});" +
        "});" +
        "})();"

    // =========================================================================
    // Page Shell: Top Header Bar, Breadcrumb Ribbon, Collapsible Nav & Cmd+K
    // =========================================================================

    pub def layout(
        ctx: SiteContext,
        pageTitle: String,
        breadcrumbs: List[(String, Option[String])],
        bodyContent: View
    ): View = {
        let SiteContext.SiteContext(c) = ctx;
        let fullTitle = "${pageTitle} | ${c#title}";
        let baseHref = if (String.isEmpty(c#basePath)) "/" else c#basePath;
        let searchUrl = "${c#basePath}/_search";
        let htmxScript = match c#htmxUrl {
            case Some(u) if not String.isEmpty(u) => View.scriptSrc(u)
            case _                                => View.empty()
        };
        let extraHead = View.frag(Vector#{
            View.inlineScript(themeInitScript()),
            View.inlineStyle(adminCss()),
            htmxScript
        });

        let topHeader = View.header(Vector#{
            View.cls("wa-header"),
            View.div(Vector#{
                View.cls("wa-header-left"),
                View.a(Vector#{
                    View.cls("wa-brand-link"),
                    View.href(baseHref),
                    iconBrand(),
                    View.spanText(c#title)
                })
            }),
            View.div(Vector#{
                View.cls("wa-header-right"),
                View.button(Vector#{
                    View.type_("button"),
                    View.cls("wa-cmdk-trigger"),
                    View.data("wa-open-cmdk", "1"),
                    View.span(Vector#{ View.cls("wa-cmdk-label"), iconSearch(), View.spanText("Jump to…") }),
                    View.span(Vector#{ View.cls("wa-kbd"), View.text("⌘K") })
                }),
                View.div(Vector#{
                    View.cls("wa-user-tools"),
                    View.span(Vector#{
                        View.cls("wa-user-welcome"),
                        View.text("Welcome, "),
                        View.span(Vector#{ View.cls("wa-user-name"), View.text(Auth.principalName(c#actor)) })
                    }),
                    View.whenSome(c#homeLink, match (lbl, url) ->
                        View.frag(Vector#{
                            View.span(Vector#{ View.cls("wa-user-sep"), View.text("/") }),
                            View.a(Vector#{
                                View.cls("wa-header-link"),
                                View.href(url),
                                View.spanText(lbl),
                                iconExternal()
                            })
                        })
                    ),
                    View.button(Vector#{
                        View.type_("button"),
                        View.cls("wa-icon-btn"),
                        View.data("wa-theme-toggle", "1"),
                        View.titleAttr("Toggle light/dark theme"),
                        View.aria("label", "Toggle theme"),
                        iconTheme()
                    })
                })
            })
        });

        let crumbBar = View.div(Vector#{
            View.cls("wa-crumb-bar"),
            View.button(Vector#{
                View.type_("button"),
                View.cls("wa-nav-menu-btn"),
                View.data("wa-toggle-nav", "1"),
                View.titleAttr("Toggle navigation sidebar"),
                View.aria("label", "Toggle navigation"),
                iconMenu()
            }),
            View.nav(Vector#{
                View.cls("wa-breadcrumbs"),
                View.aria("label", "Breadcrumb"),
                View.a(Vector#{ View.href(baseHref), View.text("Home") }),
                View.each(breadcrumbs, match (lbl, hrefOpt) ->
                    View.frag(Vector#{
                        View.span(Vector#{ View.cls("wa-crumb-sep"), View.aria("hidden", "true"), View.text("›") }),
                        match hrefOpt {
                            case Some(u) => View.a(Vector#{ View.href(u), View.text(lbl) })
                            case None    => View.span(Vector#{ View.cls("wa-crumb-cur"), View.text(lbl) })
                        }
                    })
                )
            })
        });

        let sidebar = View.aside(Vector#{
            View.cls("wa-sidebar"),
            View.aria("label", "Sidebar navigation"),
            View.div(Vector#{
                View.cls("wa-nav-filter-wrap"),
                View.input(Vector#{
                    View.type_("search"),
                    View.cls("wa-nav-filter"),
                    View.data("wa-nav-filter", "1"),
                    View.placeholder("Start typing to filter…"),
                    View.aria("label", "Filter navigation items")
                })
            }),
            View.a(Vector#{
                View.cls("wa-nav-home"),
                View.clsIf(c#activeSlug == "_dashboard", "is-active"),
                View.href(baseHref),
                iconHome(),
                View.spanText("Dashboard")
            }),
            View.each(c#navGroups, match (groupName, items) ->
                View.when(not List.isEmpty(items),
                    View.div(Vector#{
                        View.cls("wa-nav-module"),
                        View.div(Vector#{ View.cls("wa-nav-module-head"), View.text(groupName) }),
                        View.each(items, item -> {
                            let NavItem.NavItem(ni) = item;
                            let isAct = c#activeSlug == ni#slug;
                            View.div(Vector#{
                                View.cls("wa-nav-row"),
                                View.clsIf(isAct, "is-active"),
                                View.a(Vector#{
                                    View.cls("wa-nav-link"),
                                    View.href(ni#href),
                                    View.spanText(ni#title),
                                    View.whenSome(ni#badge, b -> View.span(Vector#{ View.cls("wa-nav-badge"), View.text(b) }))
                                }),
                                View.when(ni#canCreate,
                                    View.a(Vector#{
                                        View.cls("wa-nav-add"),
                                        View.href("${ni#href}/new"),
                                        View.titleAttr("Add ${ni#title}"),
                                        iconPlus(),
                                        View.spanText("Add")
                                    })
                                )
                            })
                        })
                    })
                )
            )
        });

        let navRail = View.button(Vector#{
            View.type_("button"),
            View.cls("wa-nav-rail"),
            View.data("wa-toggle-nav", "1"),
            View.data("wa-nav-rail", "1"),
            View.titleAttr("Collapse or expand navigation"),
            View.aria("label", "Toggle navigation sidebar"),
            View.text("«")
        });

        let flashes = View.frag(Vector#{
            View.whenSome(c#flashOk, msg ->
                View.div(Vector#{ View.cls("wa-flash wa-flash-ok"), View.role("status"), View.text(msg) })
            ),
            View.whenSome(c#flashErr, msg ->
                View.div(Vector#{ View.cls("wa-flash wa-flash-err"), View.role("alert"), View.text(msg) })
            )
        });

        let cmdkDialog = View.el("dialog", Vector#{
            View.id("wa-cmdk-dialog"),
            View.cls("wa-dialog"),
            View.form(Vector#{
                View.cls("wa-dialog-head"),
                View.method("get"),
                View.action(searchUrl),
                View.div(Vector#{
                    View.cls("wa-search-box"),
                    iconSearch(),
                    View.input(Vector#{
                        View.id("wa-cmdk-input"),
                        View.type_("search"),
                        View.name("q"),
                        View.cls("wa-search-input"),
                        View.placeholder("Jump to any record across resources…"),
                        View.autocomplete("off"),
                        View.data("wa-search-url", searchUrl),
                        View.hxGet(searchUrl),
                        View.hxTrigger("input changed delay:200ms"),
                        View.hxTarget("#wa-cmdk-results"),
                        View.hxSwap("innerHTML")
                    })
                }),
                View.button(Vector#{ View.type_("button"), View.cls("wa-btn wa-btn-ghost wa-btn-sm"), View.data("wa-close-cmdk", "1"), View.text("Esc") })
            }),
            View.div(Vector#{
                View.id("wa-cmdk-results"),
                View.cls("wa-dialog-body"),
                View.p(Vector#{ View.cls("wa-muted"), View.text("Type to search across all registered resources.") })
            })
        });

        View.pageWithHead(
            fullTitle,
            extraHead,
            View.frag(Vector#{
                topHeader,
                crumbBar,
                View.div(Vector#{
                    View.cls("wa-body-shell"),
                    sidebar,
                    navRail,
                    View.main_(Vector#{
                        View.cls("wa-main"),
                        flashes,
                        bodyContent
                    })
                }),
                cmdkDialog,
                View.inlineScript(adminScript())
            })
        )
    }

    // =========================================================================
    // Dashboard Page (Classic 2-Column App Index Modules + Recent Actions Rail)
    // =========================================================================

    pub def dashboardPage(
        ctx: SiteContext,
        kpis: List[KpiCard],
        recentAudit: List[AuditEntry]
    ): View = {
        let SiteContext.SiteContext(c) = ctx;
        let searchUrl = "${c#basePath}/_search";
        let body = View.frag(Vector#{
            View.div(Vector#{
                View.cls("wa-page-head"),
                View.div(Vector#{
                    View.h1Text("Site administration"),
                    View.p(Vector#{ View.cls("wa-page-sub"), View.text("Signed in as ${Auth.principalName(c#actor)}") })
                }),
                View.div(Vector#{
                    View.cls("wa-object-tools"),
                    View.a(Vector#{ View.cls("wa-btn wa-btn-ghost wa-btn-pill"), View.href(searchUrl), iconSearch(), View.spanText("Global search") })
                })
            }),
            View.when(not List.isEmpty(kpis),
                View.div(Vector#{
                    View.cls("wa-kpi-grid"),
                    View.each(kpis, k -> {
                        let KpiCard.KpiCard(r) = k;
                        let inner = Vector#{
                            View.cls("wa-kpi"),
                            View.div(Vector#{ View.cls("wa-kpi-label"), View.text(r#label) }),
                            View.div(Vector#{ View.cls("wa-kpi-val"), View.text(r#value) }),
                            View.div(Vector#{ View.cls("wa-kpi-hint"), View.text(r#hint) })
                        };
                        match r#href {
                            case Some(u) => View.a(Vector.append(Vector#{ View.href(u) }, inner))
                            case None    => View.div(inner)
                        }
                    })
                })
            ),
            View.div(Vector#{
                View.cls("wa-dash-grid"),
                View.div(Vector#{
                    View.each(c#navGroups, match (groupName, items) ->
                        View.when(not List.isEmpty(items),
                            View.section(Vector#{
                                View.cls("wa-module"),
                                View.div(Vector#{
                                    View.cls("wa-module-head"),
                                    View.h2Text(groupName)
                                }),
                                View.table(Vector#{
                                    View.cls("wa-app-table"),
                                    View.tbody(Vector#{
                                        View.each(items, item -> {
                                            let NavItem.NavItem(ni) = item;
                                            View.tr(Vector#{
                                                View.th(Vector#{
                                                    View.div(Vector#{
                                                        View.cls("wa-app-name"),
                                                        View.a(Vector#{ View.href(ni#href), View.text(ni#title) }),
                                                        View.whenSome(ni#badge, b -> View.span(Vector#{ View.cls("wa-nav-badge"), View.text(b) }))
                                                    })
                                                }),
                                                View.td(Vector#{
                                                    View.when(ni#canCreate,
                                                        View.a(Vector#{
                                                            View.cls("wa-act-link wa-act-link-add"),
                                                            View.href("${ni#href}/new"),
                                                            iconPlus(),
                                                            View.spanText("Add")
                                                        })
                                                    )
                                                }),
                                                View.td(Vector#{
                                                    View.a(Vector#{
                                                        View.cls("wa-act-link wa-act-link-chg"),
                                                        View.href(ni#href),
                                                        iconPencil(),
                                                        View.spanText(if (ni#canCreate) "Change" else "View")
                                                    })
                                                })
                                            })
                                        })
                                    })
                                })
                            })
                        )
                    )
                }),
                View.aside(Vector#{
                    View.cls("wa-recent-panel"),
                    View.div(Vector#{
                        View.cls("wa-recent-head"),
                        View.h2Text("Recent actions"),
                        View.pText("Latest administrative activity")
                    }),
                    View.div(Vector#{
                        View.cls("wa-recent-panel-body"),
                        Audit.renderRecentActions(c#basePath, recentAudit)
                    })
                })
            })
        });
        layout(Types.withActiveSlug("_dashboard", ctx), "Site administration", Nil, body)
    }

    // =========================================================================
    // List Page & HTMX Table Fragment (Django Change-List + FILTER Rail)
    // =========================================================================

    pub def tableFragment(
        ctx: SiteContext,
        _slug: String,
        title: String,
        listPath: String,
        idToStr: row -> String,
        cols: List[Column[row]],
        filters: List[FilterSpec],
        searchable: Bool,
        sortableCols: Set[String],
        bulkActions: List[BulkAction[id, ef]],
        lq: ListQuery,
        result: ListResult[row]
    ): View = {
        let SiteContext.SiteContext(c) = ctx;
        let items = Types.resultItems(result);
        let total = Types.resultTotal(result);
        let curPage = Types.resultPage(result);
        let totalPages = Types.resultTotalPages(result);
        let hasBulk = not List.isEmpty(bulkActions);
        let activeFilters = Map.toList(Types.queryFilters(lq));
        let hasActiveFilters = (not String.isEmpty(Types.querySearch(lq))) or (not List.isEmpty(activeFilters));
        let hiddenFilterInputs = View.each(activeFilters, match (k, v) ->
            View.input(Vector#{ View.type_("hidden"), View.name("f_${k}"), View.value(v) })
        );

        let searchBar = if (not searchable) View.empty() else
            View.form(Vector#{
                View.cls("wa-search-form"),
                View.method("get"),
                View.action(listPath),
                View.hxGet(listPath),
                View.hxTarget("#wa-table-wrap"),
                View.hxSwap("outerHTML"),
                View.hxPushUrl("true"),
                hiddenFilterInputs,
                View.div(Vector#{
                    View.cls("wa-search-box"),
                    iconSearch(),
                    View.input(Vector#{
                        View.type_("search"),
                        View.name("q"),
                        View.value(Types.querySearch(lq)),
                        View.cls("wa-search-input"),
                        View.placeholder("Search ${title}…"),
                        View.hxGet(listPath),
                        View.hxTrigger("search, input changed delay:300ms"),
                        View.hxTarget("#wa-table-wrap"),
                        View.hxSwap("outerHTML"),
                        View.hxInclude("closest form"),
                        View.hxPushUrl("true")
                    })
                }),
                View.button(Vector#{ View.type_("submit"), View.cls("wa-btn wa-btn-secondary wa-btn-sm"), View.text("Search") })
            });

        let chipsBar = if (not hasActiveFilters) View.empty() else
            View.div(Vector#{
                View.cls("wa-chips"),
                View.span(Vector#{ View.cls("wa-muted"), View.text("Active:") }),
                View.when(not String.isEmpty(Types.querySearch(lq)),
                    View.a(Vector#{
                        View.cls("wa-chip"),
                        View.href(Types.buildListUrl(listPath, Types.withSearch("", lq))),
                        View.text("q: ${Types.querySearch(lq)} ×")
                    })
                ),
                View.each(activeFilters, match (fk, fv) ->
                    View.a(Vector#{
                        View.cls("wa-chip"),
                        View.href(Types.buildListUrl(listPath, Types.withoutFilter(fk, lq))),
                        View.text("${fk}: ${fv} ×")
                    })
                ),
                View.a(Vector#{
                    View.cls("wa-link-subtle"),
                    View.href(listPath),
                    View.text("Clear all")
                })
            });

        let tableCore = View.div(Vector#{
            View.cls("wa-table-scroll"),
            View.table(Vector#{
                View.cls("wa-table"),
                View.thead(Vector#{
                    View.tr(Vector#{
                        View.when(hasBulk,
                            View.th(Vector#{
                                View.input(Vector#{ View.type_("checkbox"), View.data("wa-select-all", "1"), View.aria("label", "Select all") })
                            })
                        ),
                        View.each(cols, col -> {
                            let ck = Field.colKey(col);
                            let canSort = Field.colSortable(col) or Set.memberOf(ck, sortableCols);
                            let isCur = Types.querySortCol(lq) == Some(ck);
                            let nextDir = if (isCur and Types.querySortDir(lq) == SortDir.Asc) SortDir.Desc else SortDir.Asc;
                            let arrowNode = if (not isCur) View.empty()
                                            else View.span(Vector#{
                                                View.cls("wa-sort-arrow"),
                                                View.text(if (Types.querySortDir(lq) == SortDir.Asc) "▲" else "▼")
                                            });
                            let sortUrl = Types.buildListUrl(listPath, Types.withSort(ck, nextDir, lq));
                            View.th(Vector#{
                                View.clsIf(Field.colAlignRight(col), "wa-right"),
                                View.clsIf(isCur, "is-sorted"),
                                if (canSort)
                                    View.a(Vector#{
                                        View.href(sortUrl),
                                        View.hxGet(sortUrl),
                                        View.hxTarget("#wa-table-wrap"),
                                        View.hxSwap("outerHTML"),
                                        View.hxPushUrl("true"),
                                        View.spanText(Field.colLabel(col)),
                                        arrowNode
                                    })
                                else
                                    View.text(Field.colLabel(col))
                            })
                        }),
                        View.th(Vector#{ View.cls("wa-right"), View.text("") })
                    })
                }),
                View.tbody(Vector#{
                    if (List.isEmpty(items)) {
                        let spanN = List.length(cols) + (if (hasBulk) 2 else 1);
                        View.tr(Vector#{
                            View.td(Vector#{
                                View.attr("colspan", "${spanN}"),
                                View.cls("wa-muted"),
                                View.text("No ${title} matched the current criteria.")
                            })
                        })
                    } else {
                        View.each(items, row -> {
                            let rid = idToStr(row);
                            let detailUrl = "${listPath}/${Url.encodePathSegment(rid)}";
                            View.tr(Vector#{
                                View.when(hasBulk,
                                    View.td(Vector#{
                                        View.input(Vector#{
                                            View.type_("checkbox"),
                                            View.cls("wa-row-check"),
                                            View.name("ids"),
                                            View.value(rid),
                                            View.aria("label", "Select ${rid}")
                                        })
                                    })
                                ),
                                View.each(cols, col ->
                                    View.td(Vector#{
                                        View.clsIf(Field.colAlignRight(col), "wa-right"),
                                        Field.colRender(c#basePath, detailUrl, row, col)
                                    })
                                ),
                                View.td(Vector#{
                                    View.cls("wa-right"),
                                    View.a(Vector#{ View.cls("wa-btn wa-btn-ghost wa-btn-xs"), View.href(detailUrl), View.text("Open") })
                                })
                            })
                        })
                    }
                })
            })
        });

        let tableOrBulkForm = if (not hasBulk) tableCore else
            View.form(Vector#{
                View.method("post"),
                View.action("${listPath}/bulk/${Action.bulkSlug(Option.getWithDefault(List.head(bulkActions) |> Option.getWithDefault(Action.bulk("", "", _ -> Types.ActionOutcome.OkMessage(""))), List.head(bulkActions)))}"),
                View.input(Vector#{ View.type_("hidden"), View.name("_csrf"), View.value(c#csrfToken) }),
                View.div(Vector#{
                    View.cls("wa-bulk-bar"),
                    View.span(Vector#{ View.cls("wa-muted"), View.text("Action:") }),
                    View.each(bulkActions, ba -> {
                        let actUrl = "${listPath}/bulk/${Url.encodePathSegment(Action.bulkSlug(ba))}";
                        View.button(Vector#{
                            View.type_("submit"),
                            View.attr("formaction", actUrl),
                            View.cls("wa-btn wa-btn-xs ${Types.toneClass(Action.bulkTone(ba))}"),
                            View.text(Action.bulkLabel(ba))
                        })
                    }),
                    View.span(Vector#{
                        View.cls("wa-sel-count"),
                        View.data("wa-sel-count", "1"),
                        View.text("0 of ${List.length(items)} selected")
                    })
                }),
                tableCore
            });

        let prevUrl = Types.buildListUrl(listPath, Types.withPage(curPage - 1, lq));
        let nextUrl = Types.buildListUrl(listPath, Types.withPage(curPage + 1, lq));
        let pager = View.div(Vector#{
            View.cls("wa-pagination"),
            View.span(Vector#{ View.cls("wa-num"), View.text("${total} total · Page ${curPage} of ${totalPages}") }),
            View.div(Vector#{
                View.cls("wa-page-links"),
                View.when(curPage > 1,
                    View.a(Vector#{
                        View.cls("wa-btn wa-btn-ghost wa-btn-xs"),
                        View.href(prevUrl),
                        View.hxGet(prevUrl),
                        View.hxTarget("#wa-table-wrap"),
                        View.hxSwap("outerHTML"),
                        View.hxPushUrl("true"),
                        View.text("← Prev")
                    })
                ),
                View.when(curPage < totalPages,
                    View.a(Vector#{
                        View.cls("wa-btn wa-btn-ghost wa-btn-xs"),
                        View.href(nextUrl),
                        View.hxGet(nextUrl),
                        View.hxTarget("#wa-table-wrap"),
                        View.hxSwap("outerHTML"),
                        View.hxPushUrl("true"),
                        View.text("Next →")
                    })
                )
            })
        });

        let facetCounts = Types.resultFacetCounts(result);
        let facetSidebar = if (List.isEmpty(filters)) View.empty() else
            View.aside(Vector#{
                View.cls("wa-facet-panel"),
                View.div(Vector#{
                    View.cls("wa-module-head"),
                    View.h3Text("Filter"),
                    View.when(hasActiveFilters,
                        View.a(Vector#{ View.href(listPath), View.text("Clear all") })
                    )
                }),
                View.div(Vector#{
                    View.cls("wa-facet-body"),
                    View.each(filters, fs -> renderFacetGroup(listPath, fs, lq, Map.getWithDefault(Filter.filterKey(fs), Map.empty(), facetCounts)))
                })
            });

        View.div(Vector#{
            View.id("wa-table-wrap"),
            View.cls("wa-list-layout"),
            View.clsIf(List.isEmpty(filters), "no-filters"),
            View.div(Vector#{
                View.cls("wa-module"),
                View.div(Vector#{
                    View.cls("wa-toolbar"),
                    searchBar,
                    View.div(Vector#{
                        View.cls("wa-toolbar-meta"),
                        View.span(Vector#{ View.cls("wa-num"), View.text("${total} records") }),
                        View.when(hasActiveFilters,
                            View.a(Vector#{ View.href(listPath), View.text("Show all") })
                        )
                    })
                }),
                chipsBar,
                tableOrBulkForm,
                pager
            }),
            facetSidebar
        })
    }

    def renderFacetGroup(
        listPath: String,
        fs: FilterSpec,
        lq: ListQuery,
        counts: Map[String, Int64]
    ): View = {
        let fkey = Filter.filterKey(fs);
        let curOpt = Types.queryFilter(fkey, lq);
        let renderChoice = (valStr, lbl) -> {
            let isAct = curOpt == Some(valStr);
            let nextQ = if (isAct) Types.withoutFilter(fkey, lq) else Types.withFilter(fkey, valStr, lq);
            let u = Types.buildListUrl(listPath, nextQ);
            let cntOpt = Map.get(valStr, counts);
            View.a(Vector#{
                View.cls("wa-facet-opt"),
                View.clsIf(isAct, "is-active"),
                View.href(u),
                View.hxGet(u),
                View.hxTarget("#wa-table-wrap"),
                View.hxSwap("outerHTML"),
                View.hxPushUrl("true"),
                View.spanText(lbl),
                View.whenSome(cntOpt, n -> View.span(Vector#{ View.cls("wa-facet-count"), View.text("(${n})") }))
            })
        };
        let allChoice = if (Option.nonEmpty(curOpt))
            View.a(Vector#{
                View.cls("wa-facet-opt"),
                View.href(Types.buildListUrl(listPath, Types.withoutFilter(fkey, lq))),
                View.text("All")
            })
        else
            View.span(Vector#{ View.cls("wa-facet-opt is-active"), View.text("All") });

        let control = match Filter.filterKind(fs) {
            case FilterKind.Exact(opts) =>
                View.frag(Vector#{
                    allChoice,
                    View.each(opts, o -> {
                        let FilterOption.FilterOption(r) = o;
                        renderChoice(r#value, r#label)
                    })
                })
            case FilterKind.BoolFacet(trueLbl, falseLbl) =>
                View.frag(Vector#{
                    allChoice,
                    renderChoice("true", trueLbl),
                    renderChoice("false", falseLbl)
                })
            case FilterKind.DateRange =>
                renderRangeFacet(listPath, fkey, "date", lq)
            case FilterKind.NumRange =>
                renderRangeFacet(listPath, fkey, "number", lq)
            case FilterKind.TextContains =>
                let curVal = Option.getWithDefault("", curOpt);
                View.form(Vector#{
                    View.cls("wa-range-form"),
                    View.method("get"),
                    View.action(listPath),
                    preserveOtherParams(fkey :: Nil, lq),
                    View.input(Vector#{ View.type_("text"), View.name("f_${fkey}"), View.value(curVal), View.placeholder("Contains…") }),
                    View.button(Vector#{ View.type_("submit"), View.cls("wa-btn wa-btn-secondary wa-btn-xs"), View.text("Apply") })
                })
        };
        View.div(Vector#{
            View.cls("wa-facet-group"),
            View.h4Text("By ${Filter.filterLabel(fs)}"),
            control
        })
    }

    def preserveOtherParams(excludeKeys: List[String], lq: ListQuery): View = {
        let searchIn = if (String.isEmpty(Types.querySearch(lq))) View.empty()
                       else View.input(Vector#{ View.type_("hidden"), View.name("q"), View.value(Types.querySearch(lq)) });
        let otherFilters = Map.toList(Types.queryFilters(lq))
            |> List.filter(match (k, _) -> not List.memberOf(k, excludeKeys));
        View.frag(Vector#{
            searchIn,
            View.each(otherFilters, match (k, v) ->
                View.input(Vector#{ View.type_("hidden"), View.name("f_${k}"), View.value(v) })
            )
        })
    }

    def renderRangeFacet(listPath: String, fkey: String, inputType: String, lq: ListQuery): View = {
        let minKey = "${fkey}_min";
        let maxKey = "${fkey}_max";
        let curMin = Option.getWithDefault("", Types.queryFilter(minKey, lq));
        let curMax = Option.getWithDefault("", Types.queryFilter(maxKey, lq));
        View.form(Vector#{
            View.cls("wa-range-form"),
            View.method("get"),
            View.action(listPath),
            preserveOtherParams(minKey :: maxKey :: Nil, lq),
            View.input(Vector#{ View.type_(inputType), View.name("f_${minKey}"), View.value(curMin), View.placeholder("Min") }),
            View.input(Vector#{ View.type_(inputType), View.name("f_${maxKey}"), View.value(curMax), View.placeholder("Max") }),
            View.button(Vector#{ View.type_("submit"), View.cls("wa-btn wa-btn-secondary wa-btn-xs"), View.text("Apply") })
        })
    }

    pub def listPage(
        ctx: SiteContext,
        slug: String,
        title: String,
        singularTitle: String,
        description: Option[String],
        listPath: String,
        canCreate: Bool,
        canExportCsv: Bool,
        lq: ListQuery,
        tableView: View
    ): View = {
        let csvUrl = Types.buildListUrl("${listPath}/export.csv", lq);
        let body = View.frag(Vector#{
            View.div(Vector#{
                View.cls("wa-page-head"),
                View.div(Vector#{
                    View.h1Text(title),
                    View.whenSome(description, d -> View.p(Vector#{ View.cls("wa-page-sub"), View.text(d) }))
                }),
                View.div(Vector#{
                    View.cls("wa-object-tools"),
                    View.when(canExportCsv,
                        View.a(Vector#{ View.cls("wa-btn wa-btn-ghost wa-btn-pill"), View.href(csvUrl), iconDownload(), View.spanText("Export CSV") })
                    ),
                    View.when(canCreate,
                        View.a(Vector#{ View.cls("wa-btn wa-btn-primary wa-btn-pill"), View.href("${listPath}/new"), iconPlus(), View.spanText("Add ${singularTitle}") })
                    )
                })
            }),
            tableView
        });
        layout(Types.withActiveSlug(slug, ctx), title, (title, None) :: Nil, body)
    }

    // =========================================================================
    // Create / Detail / Edit / Delete / Action Form Pages
    // =========================================================================

    pub def createPage(
        ctx: SiteContext,
        slug: String,
        title: String,
        singularTitle: String,
        listPath: String,
        formInner: View
    ): View = {
        let body = View.frag(Vector#{
            View.div(Vector#{
                View.cls("wa-page-head"),
                View.h1Text("Add ${singularTitle}"),
                View.div(Vector#{
                    View.cls("wa-object-tools"),
                    View.a(Vector#{ View.cls("wa-btn wa-btn-ghost wa-btn-pill"), View.href(listPath), View.text("← Back to ${title}") })
                })
            }),
            View.form(Vector#{
                View.method("post"),
                View.action(listPath),
                formInner,
                View.div(Vector#{
                    View.cls("wa-submit-row"),
                    View.div(Vector#{ View.cls("wa-submit-left") }),
                    View.div(Vector#{
                        View.cls("wa-submit-right"),
                        View.a(Vector#{ View.cls("wa-btn wa-btn-ghost"), View.href(listPath), View.text("Cancel") }),
                        View.button(Vector#{ View.type_("submit"), View.cls("wa-btn wa-btn-primary"), View.text("Save ${singularTitle}") })
                    })
                })
            })
        });
        layout(
            Types.withActiveSlug(slug, ctx),
            "Add ${singularTitle}",
            (title, Some(listPath)) :: ("Add ${singularTitle}", None) :: Nil,
            body
        )
    }

    pub def detailPage(
        ctx: SiteContext,
        slug: String,
        title: String,
        _singularTitle: String,
        listPath: String,
        detailPath: String,
        meta: DetailMeta,
        detailCards: List[DetailCard],
        visibleActions: List[RowAction[row, ef]],
        canDelete: Bool,
        conflictMsg: Option[String],
        versionInputOpt: Option[View],
        editFormOpt: Option[View],
        inlineViews: List[View],
        historyEntries: List[AuditEntry],
        showHistory: Bool
    ): View = {
        let SiteContext.SiteContext(c) = ctx;
        let DetailMeta.DetailMeta(m) = meta;
        let hasEditForm = Option.nonEmpty(editFormOpt);

        let actionButtons = View.each(visibleActions, act -> {
            let actPath = "${detailPath}/actions/${Url.encodePathSegment(Action.actionSlug(act))}";
            let toneCls = Types.toneClass(Action.actionTone(act));
            if (Action.actionHasForm(act)) {
                View.a(Vector#{
                    View.cls("wa-btn wa-btn-pill ${toneCls}"),
                    View.href(actPath),
                    View.text(Action.actionLabel(act))
                })
            } else {
                View.form(Vector#{
                    View.cls("wa-inline-del-form"),
                    View.method("post"),
                    View.action(actPath),
                    View.input(Vector#{ View.type_("hidden"), View.name("_csrf"), View.value(c#csrfToken) }),
                    View.button(Vector#{
                        View.type_("submit"),
                        View.cls("wa-btn wa-btn-pill ${toneCls}"),
                        View.text(Action.actionLabel(act))
                    })
                })
            }
        });

        let cardsSection = if (List.isEmpty(detailCards)) View.empty() else
            View.div(Vector#{
                View.cls("wa-detail-cards"),
                View.each(detailCards, dc -> {
                    let DetailCard.DetailCard(d) = dc;
                    View.section(Vector#{
                        View.cls("wa-module"),
                        View.div(Vector#{ View.cls("wa-card-head"), View.h3Text(d#title) }),
                        View.dl(Vector#{
                            View.cls("wa-kv-list"),
                            View.each(d#rows, match (k, v) ->
                                View.div(Vector#{
                                    View.cls("wa-kv-row"),
                                    View.dt(Vector#{ View.text(k) }),
                                    View.dd(Vector#{ v })
                                })
                            )
                        })
                    })
                })
            });

        let editSection = match editFormOpt {
            case None => View.empty()
            case Some(formInner) =>
                View.form(Vector#{
                    View.method("post"),
                    View.action(detailPath),
                    Option.getWithDefault(View.empty(), versionInputOpt),
                    formInner,
                    View.div(Vector#{
                        View.cls("wa-submit-row"),
                        View.div(Vector#{
                            View.cls("wa-submit-left"),
                            View.when(canDelete,
                                View.a(Vector#{ View.cls("wa-btn wa-btn-danger"), View.href("${detailPath}/delete"), View.text("Delete") })
                            )
                        }),
                        View.div(Vector#{
                            View.cls("wa-submit-right"),
                            View.a(Vector#{ View.cls("wa-btn wa-btn-ghost"), View.href(listPath), View.text("Cancel") }),
                            View.button(Vector#{ View.type_("submit"), View.cls("wa-btn wa-btn-primary"), View.text("Save changes") })
                        })
                    })
                })
        };

        let historySection = if (not showHistory) View.empty() else
            View.section(Vector#{
                View.cls("wa-module"),
                View.div(Vector#{ View.cls("wa-module-head"), View.h3Text("Change History (${List.length(historyEntries)})") }),
                View.div(Vector#{
                    View.cls("wa-card-body"),
                    Audit.renderHistoryList(c#basePath, historyEntries)
                })
            });

        let body = View.frag(Vector#{
            View.div(Vector#{
                View.cls("wa-page-head"),
                View.div(Vector#{
                    View.h1(Vector#{
                        View.text(m#title),
                        View.whenSome(m#badgeText, bt -> {
                            let tone = Option.getWithDefault(Tone.Neutral, m#badgeTone);
                            View.span(Vector#{ View.cls("wa-badge ${Types.toneClass(tone)}"), View.text(bt) })
                        })
                    }),
                    View.whenSome(m#subtitle, sub -> View.p(Vector#{ View.cls("wa-page-sub"), View.text(sub) }))
                }),
                View.div(Vector#{
                    View.cls("wa-object-tools"),
                    actionButtons,
                    View.when(canDelete and not hasEditForm,
                        View.a(Vector#{ View.cls("wa-btn wa-btn-danger wa-btn-pill"), View.href("${detailPath}/delete"), View.text("Delete") })
                    )
                })
            }),
            View.whenSome(conflictMsg, cm ->
                View.div(Vector#{ View.cls("wa-flash wa-flash-warn"), View.role("alert"), View.text(cm) })
            ),
            cardsSection,
            editSection,
            View.fragList(inlineViews),
            historySection
        });

        layout(
            Types.withActiveSlug(slug, ctx),
            m#title,
            (title, Some(listPath)) :: (m#title, None) :: Nil,
            body
        )
    }

    pub def deleteConfirmPage(
        ctx: SiteContext,
        slug: String,
        title: String,
        singularTitle: String,
        listPath: String,
        detailPath: String,
        recordLabel: String,
        impacts: List[CascadeImpact]
    ): View = {
        let SiteContext.SiteContext(c) = ctx;
        let body = View.frag(Vector#{
            View.div(Vector#{
                View.cls("wa-page-head"),
                View.h1Text("Are you sure?")
            }),
            View.section(Vector#{
                View.cls("wa-module"),
                View.div(Vector#{ View.cls("wa-module-head"), View.h2Text("Delete ${singularTitle}: ${recordLabel}") }),
                View.div(Vector#{
                    View.cls("wa-card-body"),
                    View.pText("Are you sure you want to permanently delete the ${singularTitle} \"${recordLabel}\"? This action cannot be undone."),
                    View.when(not List.isEmpty(impacts),
                        View.div(Vector#{
                            View.cls("wa-flash wa-flash-warn"),
                            View.strongText("Dependent records that may be affected or block deletion:"),
                            View.ul(Vector#{
                                View.each(impacts, imp -> {
                                    let CascadeImpact.CascadeImpact(ir) = imp;
                                    View.liText("${ir#tableLabel}: ${ir#count} related row(s)")
                                })
                            })
                        })
                    ),
                    View.form(Vector#{
                        View.method("post"),
                        View.action("${detailPath}/delete"),
                        View.input(Vector#{ View.type_("hidden"), View.name("_csrf"), View.value(c#csrfToken) }),
                        View.div(Vector#{
                            View.cls("wa-submit-row"),
                            View.div(Vector#{
                                View.cls("wa-submit-left"),
                                View.button(Vector#{ View.type_("submit"), View.cls("wa-btn wa-btn-danger"), View.text("Yes, I'm sure") })
                            }),
                            View.div(Vector#{
                                View.cls("wa-submit-right"),
                                View.a(Vector#{ View.cls("wa-btn wa-btn-ghost"), View.href(detailPath), View.text("No, take me back") })
                            })
                        })
                    })
                })
            })
        });
        layout(
            Types.withActiveSlug(slug, ctx),
            "Delete ${recordLabel}",
            (title, Some(listPath)) :: (recordLabel, Some(detailPath)) :: ("Delete", None) :: Nil,
            body
        )
    }

    pub def actionFormPage(
        ctx: SiteContext,
        slug: String,
        title: String,
        listPath: String,
        detailPath: String,
        recordLabel: String,
        actionLabel: String,
        actionDesc: Option[String],
        actionTone: Tone,
        postUrl: String,
        formInner: View
    ): View = {
        let body = View.frag(Vector#{
            View.div(Vector#{
                View.cls("wa-page-head"),
                View.div(Vector#{
                    View.h1Text("${actionLabel} — ${recordLabel}"),
                    View.whenSome(actionDesc, d -> View.p(Vector#{ View.cls("wa-page-sub"), View.text(d) }))
                })
            }),
            View.form(Vector#{
                View.method("post"),
                View.action(postUrl),
                formInner,
                View.div(Vector#{
                    View.cls("wa-submit-row"),
                    View.div(Vector#{ View.cls("wa-submit-left") }),
                    View.div(Vector#{
                        View.cls("wa-submit-right"),
                        View.a(Vector#{ View.cls("wa-btn wa-btn-ghost"), View.href(detailPath), View.text("Cancel") }),
                        View.button(Vector#{
                            View.type_("submit"),
                            View.cls("wa-btn ${Types.toneClass(actionTone)}"),
                            View.text(actionLabel)
                        })
                    })
                })
            })
        });
        layout(
            Types.withActiveSlug(slug, ctx),
            actionLabel,
            (title, Some(listPath)) :: (recordLabel, Some(detailPath)) :: (actionLabel, None) :: Nil,
            body
        )
    }

    // =========================================================================
    // Global Search & FK Lookup Fragments
    // =========================================================================

    pub def globalSearchFragment(queryText: String, hits: List[SearchHit]): View =
        if (String.isEmpty(String.trim(queryText))) {
            View.p(Vector#{ View.cls("wa-muted"), View.text("Enter a query to search across resources.") })
        } else if (List.isEmpty(hits)) {
            View.p(Vector#{ View.cls("wa-muted"), View.text("No matches found for \"${queryText}\".") })
        } else {
            View.div(Vector#{
                View.each(hits, h -> {
                    let SearchHit.SearchHit(r) = h;
                    View.a(Vector#{
                        View.cls("wa-hit"),
                        View.href(r#href),
                        View.div(Vector#{
                            View.strongText(r#title),
                            View.when(not String.isEmpty(r#subtitle),
                                View.div(Vector#{ View.cls("wa-muted"), View.text(r#subtitle) })
                            )
                        }),
                        View.span(Vector#{ View.cls("wa-badge wa-tone-neutral"), View.text(r#resourceTitle) })
                    })
                })
            })
        }

    pub def globalSearchPage(ctx: SiteContext, queryText: String, hits: List[SearchHit]): View = {
        let SiteContext.SiteContext(c) = ctx;
        let searchUrl = "${c#basePath}/_search";
        let body = View.frag(Vector#{
            View.div(Vector#{
                View.cls("wa-page-head"),
                View.h1Text("Global search")
            }),
            View.section(Vector#{
                View.cls("wa-module"),
                View.div(Vector#{ View.cls("wa-module-head"), View.h2Text("Search across resources") }),
                View.div(Vector#{
                    View.cls("wa-toolbar"),
                    View.form(Vector#{
                        View.cls("wa-search-form"),
                        View.method("get"),
                        View.action(searchUrl),
                        View.div(Vector#{
                            View.cls("wa-search-box"),
                            iconSearch(),
                            View.input(Vector#{
                                View.type_("search"),
                                View.name("q"),
                                View.value(queryText),
                                View.cls("wa-search-input"),
                                View.placeholder("Search all admin resources…")
                            })
                        }),
                        View.button(Vector#{ View.type_("submit"), View.cls("wa-btn wa-btn-primary wa-btn-sm"), View.text("Search") })
                    })
                }),
                View.div(Vector#{
                    View.cls("wa-card-body"),
                    globalSearchFragment(queryText, hits)
                })
            })
        });
        layout(Types.withActiveSlug("_search", ctx), "Search", ("Search", None) :: Nil, body)
    }

    pub def lookupFragment(
        targetDomId: String,
        resultsDomId: String,
        options: List[LookupOption]
    ): View =
        if (List.isEmpty(options)) {
            View.div(Vector#{ View.cls("wa-muted"), View.text("No matching options.") })
        } else {
            View.frag(Vector#{
                View.each(options, o -> {
                    let LookupOption.LookupOption(r) = o;
                    View.button(Vector#{
                        View.type_("button"),
                        View.cls("wa-fk-opt"),
                        View.data("wa-fk-pick", "1"),
                        View.data("target", targetDomId),
                        View.data("results", resultsDomId),
                        View.data("value", r#value),
                        View.data("label", r#label),
                        View.spanText(r#label),
                        View.span(Vector#{
                            View.cls("wa-muted wa-num"),
                            View.text(Option.getWithDefault("#${r#value}", r#hint))
                        })
                    })
                })
            })
        }

}
