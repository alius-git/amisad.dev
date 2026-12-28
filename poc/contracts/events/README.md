# AmisAd event contracts

The [design](../../../plan/design.md) specifies these NATS JetStream subjects.
They are `orders.*`, `inventory.*`, `campaigns.*` and `cases.*`.
This folder has no schemas yet.
Each subject will get a schema with the first scenario that publishes an event for that subject.

Do not include the identity or request of the buyer in an event.
This restriction applies to each event contract.

---

LICENSEURI https://yuruna.link/license

Copyright (c) 2026-2027 by Alisson Sol et al.
