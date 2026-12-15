# Spec-Driven API Example

Demonstrates Weft's **Specifications in Code** stack end to end without spy effects or duplicate test suites:

1. **`Weft.Codec`** — Bidirectional JSON codecs (`CreateTicket`, `TicketView`) unifying encoding, accumulating `Validate` decoding (`422`), OpenAPI 3.1 schemas, valid example JSON, and auto-generated negative contract payloads.
2. **`Weft.Endpoint` + `Weft.ContractRouter`** — Single-source-of-truth typed HTTP endpoints with auth specs, path params, invariants, and zero-drift OpenAPI 3.1 + Swagger UI at `/docs`.
3. **E2E Tests as Living Specs (`TestSession` + `Weft.Spec`)** — Real E2E tests in `test/TestSpecDriven.flix` wrap normal `TestSession` + `TestAssert` steps in `Spec.journeyUnder` / `Spec.whenStep` / `Spec.check`, asserting directly on real `TicketStore` and `JobStore` outcomes with 100% route coverage.
4. **`Weft.SpecUi`** — Generates a self-contained Editorial Monograph HTML report (`build/spec-report.html` via `SpecUi.writeHtml`) with Product / QA / Engineering views, native SVG HTTP sequence diagrams, and business guarantees.

## Run Tests & Generate `build/spec-report.html`

```bash
flix test
open build/spec-report.html
```

## Run Server

```bash
flix run
```

Then visit:

- **Swagger UI**: `http://127.0.0.1:8080/docs`
- **OpenAPI 3.1 JSON**: `http://127.0.0.1:8080/openapi.json`
- **Health**: `http://127.0.0.1:8080/health`
