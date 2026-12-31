# AmisAd/audit — POC design

> audit-svc independently verifies the hash chains, residency, consent, and settlement evidence of everything the other services produced. It has read-only access and no personal-data scope, so its independence is architectural.

See [../design.md](../design.md#9-diagrams) - [../applications.md](../applications.md#amisadaudit). Dashed = designed, not built. The chain verifier, the dimension checks and the certification runner are part of audit-svc (amisad-core). The dimension checks box contains the attestation lifecycle check (created -> attested -> executed or aborted -> destroyed), the residency checker, the consent auditor (participation, mandates, disclosures) and the settlement evidence check (exact amounts, unique parties, complete refunds).

```mermaid
flowchart TD
    chains["Chain verifier<br/>attestation - consent - settlement"]
    checks["Dimension checks<br/>all four dimensions"]
    certify["Certification runner<br/>findings per dimension"]
    spa["SPA - audit module"]
    ledger["ledger-svc<br/>raw chains + instructions, read-only"]
    platform["platform-svc<br/>receives findings"]

    ledger -->|"every record, every chain"| chains
    chains --> checks
    checks --> certify
    certify -.-> spa
    certify -.->|"findings record, delivered by the auditor"| platform
```

**POC notes**

- **Envelope validation precedes certification:** every dump must contain an entries array and a 64-digit hexadecimal head. Rows require an object payload and hexadecimal prev/hash fields. A mismatched head or malformed envelope returns 502. An explicit empty array with the genesis head is valid.
- **Independent verification, not trusted summaries:** the verifier pulls the raw records and recomputes every chain itself -- genesis linkage and `sha256(prev_hash || payload)` per row. Thus, it trusts no self-report from the ledger, not even the ledger's own verify endpoint. s010.certification's tamper injection (a modified copy of the attestation records) is detected and localized to the exact row by that recomputation, not flagged by the platform.
- **A public chain, with authorship settled at write time:** the chains stay plain, unkeyed SHA-256. Thus, audit-svc recomputes them with read access alone and holds no ledger secret. The recomputation proves that no row changed after it was written, not who wrote it.

  Authorship comes from two credentials the deploy step makes for each build. One is the ledger write token that ledger-svc requires as a bearer on every append. It is held by fabric-coordinator, seller-svc, platform-svc and the edges' slice-runtime. The other is the password of the database role that stores the rows. Either one is enough to write rows that verify, which is why neither is ever given to the auditor.
- **Read-only by construction:** audit-svc reaches the ledger only through read endpoints, holds no database connection, and writes nothing anywhere. Findings are returned to the caller, not stored. The service records every read in an access log that is itself evidence (s010.certification step 8). The `amisad_audit_ro` PostgreSQL role -- USAGE plus SELECT on the ledger schema, nothing more -- is provisioned for the direct-SQL reads that come with the growth path.
- **The four certification dimensions** map one-to-one to s010.certification steps: attestation continuity (every environment reads created -> attested -> executed *or* aborted -> destroyed), residency (the attested region satisfies the jurisdiction), consent (the chain is intact across all four grant types, each use agrees with the grants and revocations before it, and each settlement has a use), and settlement evidence. Settlement checks compare every party and amount against its instruction, require complete confirmed payments and exact complete refunds, and reject orphan rows or conflicting cases. Lifecycle checks require the exact event order without duplicates or extras. Events are grouped in one pass.
- **Findings are returned per dimension** with a violation count and an overall verdict. Storing them with the run, as jurisdiction-scoped artifacts plus a public summary, is the growth-path step. This is also why the findings reach Priya's operations queue as a case the auditor files rather than a record this service pushes.
- **The corpus is self-seeded.** Every scenario resets to the same deployed snapshot, so nothing s001-s009 produced survives into this run. Thus, s010 builds a representative corpus spanning all four dimensions and certifies that. The corpus is a completed match plus an injected abort, consent grant and revocation, a mandate, a disclosure and its adjustment.

**Scenario coverage:** s010.certification (with its own corpus, not the evidence of s001-s009).

---

LICENSEURI https://yuruna.link/license

Copyright (c) 2026-2027 by Alisson Sol et al.

[Design](../design.md) | [Design overview](README.md)
