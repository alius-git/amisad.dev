# AmisAd POC -- the 30-minute guided demo (by act)

The console and the slides show 10 scenarios in 30 minutes.
Before the demonstration, make sure that [`test/amisad.end-to-end.yml`](../../../test/amisad.end-to-end.yml) completed without an error.
The browser uses the same NodePort APIs as the [manual procedure](../../demo.md).
The requests can change the lab data.

## Prerequisites

- The end-to-end run finished green and the machines are still up:
  `amisad-core` (services on NodePorts 30080-30089) and both edges running
  `slice-runtime`. If a VM rebooted since, re-arm per
  [demo.md](../../demo.md#driving-the-demo) first.
- A Yuruna checkout directory -- the persona passwords are read from its authentication
  vault, and VM IPs fall back to the host service's IP address files when the host driver
  reports none. The script finds the checkout from `-yuruna_root`, then `YURUNA_ROOT`,
  then the workspace. The workspace is the checkout that contains this project in
  `data/work/project` or `data.nosync/work/project`, or a `yuruna` checkout in the same
  folder as this project. Only one workspace checkout is permitted.

## Start

```powershell
pwsh poc/demo/by-act/Start-AmisAdByActDemo.ps1            # add -core_ip/-edge_aip/-edge_bip if auto-detect fails
```

The banner prints the exact URLs, led by this host's own address so they can
be typed on another machine:

| URL | What |
|-----|------|
| `http://<host-ip>:8091/` | The demo console (persona dropdown -> scenario step buttons) |
| `http://<host-ip>:8091/slides.html` | **Slides**. **N**/**P** (or arrows, space, the left/right edge strips) navigate, **Home**/**End** jump to first/last, **S** toggles presenter notes (the operator cues live there). Each slide is a history entry, so the browser's Back button steps back through the slides |

The server serves the network by default, so those URLs work from another
machine as they stand; `-bind_address localhost` restricts them to this host.

## Presenting from another machine

To let the lab host do the work while you drive from a laptop, bind the console
to the network:

```powershell
pwsh poc/demo/by-act/Start-AmisAdByActDemo.ps1                     # every interface (default)
pwsh poc/demo/by-act/Start-AmisAdByActDemo.ps1 -bind_address 10.0.0.5  # one NIC (localhost stays bound too)
pwsh poc/demo/by-act/Start-AmisAdByActDemo.ps1 -bind_address localhost  # this machine only
```

The server handles the host-side plumbing itself:

- **It opens inbound 8091** on whichever firewall the platform runs and, on
  Windows, adds the http.sys reservation a non-loopback listener needs. The
  change is announced before it happens, is idempotent, and downgrades to a
  warning if declined; `-skip_firewall` opts out when the port is already open
  or policy forbids the change.
- If that step was declined or the bind still fails on Windows, register the
  reservation once by hand from an elevated shell:
  `netsh http add urlacl url=http://+:8091/ user=<domain>\<user>`.

`/api/personas` returns the vault passwords in the clear for the identity
cards, so they are gated on the **client**, not the binding: loopback requests
that name the host by a loopback name (the host's own browser) always get them, and everyone else sees
`<withheld: remote viewer>`. Add `-share_persona_passwords` to serve them to
remote viewers too -- on a trusted network, since anything that can reach the
port then gets them.

Nothing else changes: the API steps, the proxy and the slides all work
identically for a remote browser. Note the **notebook is per browser**
(localStorage), so the machine you present from is the one that carries the
captured IDs -- driving one demo from two browsers splits the state.

## How it works

- `Start-AmisAdByActDemo.ps1` serves the static UI and Slides, answers `/api/personas`
  (vault via the Yuruna authentication module) and `/api/topology` (VM IPs
  from the framework's per-hypervisor host driver, so Hyper-V, KVM and UTM
  hosts all resolve), and proxies `/api/core/<nodeport>/...` and
  `/api/edge-a|b/...` to the lab -- the POC services send no CORS headers, so
  the browser goes same-origin through the proxy. `<nodeport>` is one of the
  ten service NodePorts (30080-30089); any other port answers 404.
- `ui/app.js` renders the demo script, which lives in
  [`../common/scenario-script.js`](../common/scenario-script.js) because the
  data-view demo runs the same one: each scenario panel lists its steps in
  order with the acting persona on every row; the dropdown enables that
  persona's buttons. IDs returned by the system (match, handle,
  campaign, case, credential...) are captured into the **notebook**
  (localStorage) and reused by later steps -- including across scenarios
  (s008 disputes the s001 order; s010 certifies the whole session).
- The buyer steps use the same HTTP requests as `buyer-client`.
  The console gets a token from `identity-mock`.
  It sends a need envelope to the coordinator without SSH or a local copy of the CLI.
  The JSON string includes the request and budget.
  The prototype does not encrypt the envelope.
  The seller receives the context with the order.
- At startup, the console examines the participation and contribution grants for Maya.
  If the state of a grant is `revoked`, the console sends that grant again.
  A previous run of `s003.silence` or `s010.certification` can set this state in PostgreSQL.
  If the participation state is `revoked`, the coordinator rejects `POST /v1/needs` with HTTP 403 and `participation revoked`.
- All demo writes use `demo-` prefixed IDs and demo-only categories
  (giftware, glassware, tableware, homegoods, lighting, ceramics,
  picnicware), so the walkthrough is deterministic on top of whatever durable
  state the automated run left, **without restoring snapshots mid-demo**.
  Re-running the demo on the same lab works the same way; "Reset demo state"
  clears only the browser notebook.

## The 30 minutes

| Segment | Scenes | Budget |
|---------|--------|--------|
| Intro (slides 1-4) | Data from the buyer, topology and roles | 3 min |
| Act I -- The Buyer Loop | s001 full - s002 brisk - s003 full | 9 min |
| Act II -- The Economy | s005 full - s006, s007, s009 brisk | 8 min |
| Act III -- Trust & Operations | s004 full - s008 full - s010 finale | 8 min |
| Close (slide 19) | Data for the audit | 2 min |

Steps marked *(optional)* in the UI are the schedule buffer -- refusal
demonstrations (out-of-scope 4xx) and secondary views. Skip them freely; the
narrative holds without them.

## Troubleshooting

- **"amisad-core unresolved" in the console header** -- restart with
  `-core_ip <ip>` (find it on the VM with `hostname -I`).
- **503/502 from a step** -- the proxy could not reach that VM; check it is
  running and the IP is right (`/api/topology`).
- **Persona card shows `<unavailable>` or a `<vault error: ...>`** -- the
  framework checkout was not located, or the vault module import failed; pass
  `-yuruna_root`. The startup banner prints the resolved path. The API steps
  still work; only the password display is lost.
- **The laptop cannot reach `http://<host ip>:8091/`** -- confirm the banner
  lists the host IP. If it does and the laptop still times out, it is the host
  firewall: re-run without `-skip_firewall`, or open inbound TCP 8091 manually.
- **Every buyer step returns 403 `participation revoked`** -- the console
  re-grants Maya's signup consents at load and reports it in the header; a
  `bad` note there means the coordinator refused, so check `/api/topology` and
  that `amisad-core` is up.
- **s004 placement answers oddly** -- a rebooted core lost the in-memory edge
  registry; the "Register both regions" step rebuilds it (that is why it is
  step 1 of the scene).

---

LICENSEURI https://yuruna.link/license

Copyright (c) 2026 by Alisson Sol et al.
