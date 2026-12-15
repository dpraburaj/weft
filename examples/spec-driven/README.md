# Spec-Driven API Example

Demonstrates Weft's **Specifications in Code** stack end to end:

1. **`Weft.Codec`** — Bidirectional JSON codecs (`CreateTicket`, `TicketView`) unifying encoding, accumulating `Validate` decoding, OpenAPI 3.1 schemas, valid example JSON, and auto-generated negative contract payloads.
2. **`Weft.Endpoint` + `Weft.ContractRouter`** — Single-source-of-truth typed HTTP endpoints with auth specs, path params, invariants, and zero-drift OpenAPI 3.1 derivation.
3. **`Weft.Spec` + `Weft.SpecTrace`** — Pure, isolated Given/When/Then behavioral specifications asserting on HTTP responses, contract schemas, synthesized invalid payloads, and algebraic effect traces (`JobQueue.enqueue`, `TicketStore`).
4. **`Weft.SpecUi`** — Minimal, scenario-first Spec Dev UI mounted at `/_specs` with a **live pure spec runner**, paired with Swagger UI for OpenAPI endpoints & schemas.

## Run Tests

```bash
flix test
```

## Run Server & Open the Spec Portal

```bash
flix run
```

Then visit:

- **Scenarios UI**: `http://127.0.0.1:8080/_specs`
- **OpenAPI / Swagger UI**: `http://127.0.0.1:8080/_specs/swagger`
- **OpenAPI 3.1 JSON**: `http://127.0.0.1:8080/_specs/openapi.json`
- **Living Markdown Spec**: `http://127.0.0.1:8080/_specs/spec.md`
- **SpecReport JSON**: `http://127.0.0.1:8080/_specs/report.json`
