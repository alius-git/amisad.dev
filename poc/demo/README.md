# AmisAd -- the demos

Before a demonstration, make sure that [`test/amisad.end-to-end.yml`](../../test/amisad.end-to-end.yml) completed without an error.
The time for each demonstration is 30 minutes.
The browser sends requests to the NodePort APIs through the demonstration server.

At startup, each console examines the consent for Maya.
If the state for participation or contribution is `revoked`, the console sends a new grant for that operation.
The Data page reads the results.

| | [`by-act/`](by-act/) | [`data-view/`](data-view/) |
|---|---|---|
| **Shape** | One scenario at a time: pick a persona, run its steps in order | Two windows at once: every persona's steps on one swimlane diagram, the machine's live state on the other |
| **Answers** | *What can the system do?* | *What does the system know about me?* |
| **Windows** | Console + Slides | Actions + Data + Slides |
| **Port** | 8091 | 8092 |
| **Start** | `pwsh poc/demo/by-act/Start-AmisAdByActDemo.ps1` | `pwsh poc/demo/data-view/Start-AmisAdDataViewDemo.ps1` |

For a demonstration of the functions, select `by-act`.
To see the data from the services, select `data-view`.
The [counters](data-view/README.md#the-privacy-strip) show specified names and words in the responses that the Data page examines.

Use one console at a time.
The ports and browser storage are different, but the 2 consoles can change data in the same lab.

The consoles use the same [scenario script](common/scenario-script.js) for the user roles, acts, steps and API calls.
The 2 servers supply the file at `/common/scenario-script.js`.
Before a reset, the consoles ask a [numbered question](common/question.js).
To reset, select `1` and type `CONFIRM`.
To keep the data, select `2`.
Each console has a different proxy and uses different browser storage.

## The scenario script

The `STEPS` array is in presentation order. On each step, `persona` names who
acts; `needs` lists the notebook IDs the step consumes, so a console holds the
step until they are captured; and `refusal` marks a step whose pass is a 4xx
from the platform. `touches` names the data-view boxes the step can
change: the data window fast-polls exactly those and stamps them with who
caused the change, and a step that only reads touches nothing. The lists are
deliberately conservative, since a box that changes without a hint is still
caught by the regular sweep within a few seconds.

`AmisAdScript.steps(api)` takes the console's own side of a run: its notebook
state, its topology and its transport (`post`, `get`, `token`). Each console
calls it once and runs the steps through its own proxy and storage.

## Both servers, same host behavior

`AmisAd.DemoHost.psm1` holds the parts that are about the host rather than
either demo, so the two behave identically:

- **They serve the network by default.** The banner leads with
  `http://<host-ip>:<port>/` -- the address to type on a laptop, tablet or
  projector -- and also lists any other interface plus the local `localhost`
  URL. `-bind_address localhost` restricts a server to this machine;
  `-bind_address 10.0.0.5` binds one NIC (localhost stays bound too).
- **They open the port.** On Ubuntu that is `ufw allow <port>/tcp` or
  `firewall-cmd --add-port`, prompting for `sudo`; on Windows an inbound rule
  plus the http.sys reservation a non-loopback listener needs, asking for
  administrator approval; on macOS, allowing this PowerShell through the
  application firewall (which filters by app, not port), prompting for `sudo`.
  Each is announced before it runs, is idempotent, and downgrades to a warning
  if declined. `-skip_firewall` skips it entirely.
- **They stop from the keyboard.** Press **Ctrl+C**, **End** or **Q**. The
  request loop polls `GetContextAsync` instead of parking in the blocking
  `GetContext`, which would leave a server killable only by closing the
  terminal.
- **They gate the vault passwords per client, not per binding.** `/api/personas`
  serves real persona passwords to loopback requests that name the host by a
  loopback name -- the host's own browser -- and `<withheld: remote viewer>` to
  everyone else. `-share_persona_passwords` opts in for remote viewers, on a
  trusted network.
- **They answer only to this machine's names.** A request whose `Host` is not
  `localhost`, a loopback or local address, the machine name or the bind address
  is refused (421), so a page on another site that makes its own name resolve
  here (DNS rebinding) never reaches a route. A request that changes demo state
  (anything but a GET or HEAD) from a page of another origin is refused (403), and
  resetting the journal takes a POST.

Shared parameters: `-Port`, `-yuruna_root`, `-core_ip`, `-edge_aip`, `-edge_bip`,
`-bind_address`, `-share_persona_passwords`, `-skip_firewall`.

## Prerequisites

- The end-to-end run finished green and the machines are still up:
  `amisad-core` (services on NodePorts 30080-30089) and both edges running
  `slice-runtime`. If a VM rebooted since, re-arm per
  [demo.md](../demo.md#driving-the-demo) first.
- A Yuruna checkout directory, discovered automatically -- it supplies the persona vault
  passwords and the VM power states. Everything else works without it.

---

LICENSEURI https://yuruna.link/license

Copyright (c) 2026 by Alisson Sol et al.
