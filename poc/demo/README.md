# AmisAd demonstrations

Each demonstration takes 30 minutes.
Use one console at a time.
Both consoles can change the data in the same lab.

1. Make sure that [the lab test](../../test/amisad.end-to-end.yml) completed without an error.
2. Make sure that `amisad-core` and both edge VMs still run.
   If a VM restarted, use the [restart procedure](../demo.md#driving-the-demo).
3. Select a demonstration.
   From the repository root, run the applicable command.

| Demonstration | Command for this host only |
| --- | --- |
| [Show one scenario at a time](by-act/README.md) | `pwsh poc/demo/by-act/Start-AmisAdByActDemo.ps1 -bind_address localhost` |
| [Show actions and data together](data-view/README.md) | `pwsh poc/demo/data-view/Start-AmisAdDataViewDemo.ps1 -bind_address localhost` |

The default setting without `-bind_address localhost` permits network access.
The server can change the firewall.
Do not use `-share_persona_passwords` on an untrusted network.
Remote users can then read the passwords.

At startup, the console can give Maya permission to participate and contribute again.
To stop the server, press **Ctrl+C**, **End** or **Q**.

See [server options and reset instructions](read.more.md) and the [data counters](data-view/read.more.md#the-privacy-strip).

---

LICENSEURI https://yuruna.link/license

Copyright (c) 2026-2027 by Alisson Sol et al.
