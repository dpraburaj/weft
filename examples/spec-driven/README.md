# Spec-Driven API Example

Demonstrates Weft's general, transport-agnostic **Specifications in Code** engine without effect spies, lying prose labels, or duplicate test suites:

1. **Self-Describing Expectations (`Spec.expectEq`, `Spec.expectDelta`, `Spec.expectStatus`, ...)** — Assertions themselves emit structured `Fact`s rendered directly into the specification sheet; `Spec.clause` / `Spec.captureClause` automatically fails if zero expectations are recorded.
2. **Declarative Decision Tables (`Spec.table` / `Spec.tableUnder`)** — Typed `Inputs -> Expected Outcome` truth tables usable on pure functions, domain effects, SQLite, or HTTP.
3. **Explicit State Lifecycles (`Spec.transitions` / `Spec.transitionsUnder`)** — `State × Command -> Transitioned(NextState) | Rejected(Reason)` verifying both legal and illegal transitions and rendering a formal transition matrix + native **Paper & Ink SVG state diagram** + Mermaid `stateDiagram-v2`.
4. **Boundary & Generative Contracts (`Weft.Codec` + `Weft.Endpoint` + `Spec.fuzzContracts`)** — Single-source-of-truth bidirectional codecs (JSON & HTML forms) with accumulating `422` validation, OpenAPI 3.1 derivation, `Codec.assertLawful`, and automated negative/auth-guard/generative fuzzing.
5. **Executable Domain Invariants & Stateful Property Specs (`Spec.withInvariants` + `Spec.stateMachine`)** — Domain invariants checked automatically after every step with zero extra effect-row bloat, paired with deterministic random sequences verified against a pure `Map` reference model.
6. **100% Route + HTTP Status-Branch Coverage (`Spec.assertFullOutcomeCoverage`)** — Verifies every declared success AND error HTTP status (`200`, `201`, `400`, `401`, `404`, `422`).

Running `flix test` exports both:
- `build/spec-report.html` (`SpecUi.writeHtml`) — Self-contained **Editorial Monograph** HTML report with Product / QA / Engineering views and native SVG diagrams.
- `build/SPEC.md` (`Spec.writeMarkdown`) — Deterministic, PR-diffable Markdown specification.

## Run Tests & Generate Specification Artifacts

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
