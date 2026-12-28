<a id="42bc1378-0001"></a>

<a id="software-bill-of-materials"></a>

# SBOM

The software inventories have 3 scopes.
The scopes are repository dependencies, host software and guest software.
[Yuruna SBOM maintenance](https://yuruna.link/427fb0be-0001) gives the formats and maintenance rules.

| Scope | SPDX 2.2.1 JSON | CycloneDX 1.7 JSON | SWID 2015 XML |
|---|---|---|---|
| Repository | [repository.spdx.json](repository.spdx.json) | [repository.cdx.json](repository.cdx.json) | [repository.swidtag](repository.swidtag) |
| Hosts | [hosts.spdx.json](hosts.spdx.json) | [hosts.cdx.json](hosts.cdx.json) | [hosts.swidtag](hosts.swidtag) |
| Guests | [guests.spdx.json](guests.spdx.json) | [guests.cdx.json](guests.cdx.json) | [guests.swidtag](guests.swidtag) |

<a id="42bc1378-0003"></a>

## Update and compare

Use Git and Python 3.11 or later.
If necessary, use `python3` in place of `python`.
From the repository root, run these commands.

```sh
python tools/Sync-Sbom.py --update
python tools/Sync-Sbom.py --check
```


<a id="42bc1378-0002"></a>
<a id="42bc1378-0004"></a>

See [inventory limits, comparisons and Git hooks](read.more.md).

---

LICENSEURI https://yuruna.link/license

Copyright (c) 2026-2027 by Alisson Sol et al.

Last review: 2026.11.08

Back to [amisad.dev](../../README.md).
