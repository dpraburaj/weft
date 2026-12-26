# Weft Desk — Companion Project for *Zero to Production with Flix & Weft*

Runnable multi-slice reference project built step-by-step across the [Weft Book](../README.md).

## Quick Start

From the repository root:

```bash
./tools/verify-book.sh
```

Or directly inside `book/app/` (once `weft` is installed or vendored into `lib/`):

```bash
flix test
mkdir -p data && flix run
```

Then visit:
- `http://127.0.0.1:8080/` — Storefront (redirects to `/setup` on an empty database)
- `http://127.0.0.1:8080/admin/console` — `Weft.Admin` backoffice console
- `http://127.0.0.1:8080/_behaviors` — Living E2E Behavior Portal (`01`–`05` product journey)
- `http://127.0.0.1:8080/_docs/swagger` — OpenAPI 3.1 / Swagger UI
