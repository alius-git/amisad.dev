# AmisAd actions and data

Use the Actions window for the steps and the Data window for the results.
The 10 scenarios take 30 minutes.

## Prerequisites

Make sure that [the lab test](../../../test/amisad.end-to-end.yml) completed without an error.
Make sure that the cluster VM and the 2 edge VMs are in operation.
If a VM restarted, use the [restart procedure](../../demo.md#driving-the-demo).
Use only one demonstration at a time in the lab.

## Start

The console can change lab data and give Maya permission to participate and contribute again.
By default, the server uses all network interfaces and can change the firewall.
Do not use `-share_persona_passwords` on an untrusted network.
Remote users can then read the passwords.

1. From the repository root, run this command for access on this host only.

   ```powershell
   pwsh poc/demo/data-view/Start-AmisAdDataViewDemo.ps1 -bind_address localhost
   ```

2. Open [Actions](http://localhost:8092/), [Data](http://localhost:8092/data) and the [slides](http://localhost:8092/slides.html).
3. To stop the server, press **Ctrl+C**, **End** or **Q**.

If the server cannot find a VM, use `-core_ip`, `-edge_aip` or `-edge_bip`.
See [server options](../read.more.md#server-options) and [presentation and troubleshooting](read.more.md).

---

LICENSEURI https://yuruna.link/license

Copyright (c) 2026-2027 by Alisson Sol et al.
