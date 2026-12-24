# AmisAd -- the data-view demo

Two synchronized browser windows and Slides, served by one PowerShell
script, on the topology a green [`test/amisad.end-to-end.yml`](../../../test/amisad.end-to-end.yml)
run leaves live. Where [`by-act`](../by-act/) walks the ten scenarios through
persona buttons, this demo adds the thing the audience actually wonders about:
**what the machine knows, while it happens.**

| Window | URL | What |
|--------|-----|------|
| Actions | `http://<host-ip>:8092/` | All ten scenarios as a swimlane diagram -- the whole 30 minutes visible as ghost slots from the first second -- plus the runner that executes the selected step |
| Data | `http://<host-ip>:8092/data` | Live processes and data structures on `amisad-core`, `amisad-edge-a`, `amisad-edge-b`, flashing as steps change them, with the privacy strip on top |
| Slides | `http://<host-ip>:8092/slides.html` | 18 slides, at most three short bullets each; the narration lives in the presenter notes (**S**) |

Both demos can coexist -- they use different ports and different browser
storage -- but do not drive both against the same lab during a presentation, or
the swimlane diagram will show only half the story.

## Prerequisites

- The end-to-end run finished green and the machines are still up:
  `amisad-core` (services on NodePorts 30080-30089) and both edges running
  `slice-runtime`. If a VM rebooted since, re-arm per
  [demo.md](../../demo.md#driving-the-demo) first.
- A Yuruna checkout directory -- the persona passwords are read from its authentication
  vault, and VM power state and IPs come from its host driver. The script finds the
  checkout from `-yuruna_root`, then `YURUNA_ROOT`, then the workspace. The workspace
  is the checkout that contains this project in `data/work/project` or
  `data.nosync/work/project`, or a `yuruna` checkout in the same folder as this project.
  Only one workspace checkout is permitted.
  Without it the windows, the
  proxy and the slides all still work; only the passwords and the VM power states
  are lost.

## Start

```powershell
pwsh poc/demo/data-view/Start-AmisAdDataViewDemo.ps1              # add -core_ip/-edge_aip/-edge_bip if auto-detect fails
pwsh poc/demo/data-view/Start-AmisAdDataViewDemo.ps1 -bind_address localhost   # this machine only
```

The banner prints the exact URLs to type, including the host's own addresses
when bound to the network.

## Presenting from another machine

`-bind_address any` (the default) binds every interface; `-bind_address 10.0.0.5`
binds one NIC (localhost stays bound too, so the host's own browser keeps
working). The server handles the host-side plumbing itself:

- **It opens inbound 8092** on whichever firewall the platform runs and, on
  Windows, adds the http.sys reservation a non-loopback listener needs. The
  change is announced before it happens, is idempotent, and downgrades to a
  warning if declined; `-skip_firewall` opts out when the port is already open
  or policy forbids the change.
- If that step was declined or the bind still fails on Windows, register the
  reservation once by hand from an elevated shell:
  `netsh http add urlacl url=http://+:8092/ user=<domain>\<user>`.

`/api/personas` returns the vault passwords in the clear for the identity card,
so they are gated on the **client**, not the binding: loopback requests that
name the host by a loopback name (the host's own browser) always get them, everyone else sees
`<withheld: remote viewer>`. Add `-share_persona_passwords` to serve them to
remote viewers too -- on a trusted network, since anything that can reach the
port then gets them.

## How it works

- `Start-AmisAdDataViewDemo.ps1` serves both windows and the slides, answers
  `/api/personas` (vault via the Yuruna authentication module) and
  `/api/topology` (VM IPs from the framework's per-hypervisor host driver),
  and proxies `/api/core/<nodeport>/...` and `/api/edge-a|b/...` to the lab --
  the POC services send no CORS headers, so the browser goes same-origin
  through the proxy. `<nodeport>` is one of the ten service NodePorts
  (30080-30089); any other port answers 404. It changes nothing on the VMs
  beyond the API calls the Actions window makes.
- The proxy relays the upstream status and body verbatim, non-2xx included:
  refusal statuses such as 403 and 410 are demo evidence, not proxy errors.
  Each request has its own deadline, 8 seconds for a GET and 30 seconds
  otherwise, because the Data window polls continuously and the server answers
  one request at a time.
- A VM whose address cannot be reached, or that leaves a connection
  unanswered for 3 seconds, is not dialed again for 30 seconds: the proxy
  answers 502 for it at once, so a stopped VM does not hold up the ticker and
  the Actions window, and a VM that comes back shows within 30 seconds. A
  refused connection or a slow reply still goes to the VM every time, since
  the VM is up and a slow service (the coordinator during a failover) must not
  hide the others.
- The step script is shared with the by-act demo:
  [`../common/scenario-script.js`](../common/scenario-script.js) holds the cast
  and every step, and `ui/shared.js` adds what only this demo has -- the box
  registry, the journal client and the swimlane renderer.
- `/api/journal` is the journal: the Actions window appends step
  events, every window polls them, so any number of viewers on any machine
  reconstruct the same swimlane diagram. Each window keeps one poll in flight at a
  time, because the poll interval keeps ticking while the server is slow and a
  second request from the same cursor would hand the same events over twice,
  and it takes each event once, however late an answer arrives. The journal is
  in-memory only -- a restart clears it, and clients detect that from a
  `latest` sequence number below their cursor and rebuild every derived view
  rather than leave it frozen.

## Stage setup

Projector on **`/data`**; laptop or tablet on **`/`** with the slides beside it,
notes toggled on. The Data window carries a compact copy of the swimlane diagram at the
bottom, so a single projector still shows the parallel-persona picture the slides
point to. With two displays, project `/data` and `/` side by side.

Everything is touch-ready: the runner's targets are finger-sized, swimlane diagram slots
are tappable (tapping someone else's slot switches to that persona), and the
slides support horizontal swipes. Both windows are known-good back to Safari 13.1 /
iPadOS 13.

Any number of viewers can open either window; they all rebuild the same
swimlane diagram from the server's journal.

## Reset demo

The Actions and Data windows each have a **Reset demo** button in the header.
When you confirm the reset, the server resets the demo journal.
All open demo windows clear the swimlane diagram, saved IDs and check marks.
The lab keeps the offers, orders and previous ledger entries.

**CAUTION**

To keep the consent settings, use **Reset demo** in the Data window.
A reset in the Actions window can add consent records for Maya.

At startup and after a reset from the Actions window, that window examines
Maya's permissions for participation and contribution.
For each permission with the state `revoked`, it tries to give the permission again.
A new grant adds an entry to the consent ledger.
The header shows the result.

If participation stays revoked, the coordinator can reject the first request
with HTTP 403 (`participation revoked`).
A pause in a previous run of `s003` can cause this condition.

## The privacy strip

The Data page examines the responses from the lab that it receives for the boxes.
It does not examine the responses from `/api/personas` or `/api/journal`.
The 3 cells give these results.

1. **Buyer pseudonym** gives the first 16 characters of the hash for Maya.
   The consent ledger uses this value as the subject.
   The calculation is `sha256("maya|person|subject")[:16]`.
2. **Identity counter** counts responses that include a login name (`maya` or `pat`) or a specified field for personal data.
   The login name must be a full word.
   For example, the counter ignores `pat` in `participation`.
   It also ignores the public tenant ID `elena-atelier` and the creator name `kai`.
   If the counter is red, examine the first result and its URL.
   The counter stays red until a reset.
3. **Context counter** shows where the page found `wedding`, `anniversary`, `warm-weather`, or `office` in a response.
   The counter uses the first 3 parts of each URL to identify a location.
   The order and the egress log can include these words in the context from Maya.

A result of `0 hits` applies only to the names and fields in the identity check.
The buyer sends the need envelope to the coordinator.
The coordinator can keep an open request in memory.
The match environment reads the envelope, which includes the budget, time limit and context.
The ingress log for `slice-runtime` shows campaign data only.

## What the boxes can and cannot show

Every box reads exactly one **GET** endpoint. The Data window never issues a
POST to the lab -- not even the state-reporting ones, because several of those
write (an aggregation cycle records itself, certification appends to the
auditor's access log, minting a token accumulates one). A dashboard must not
change what it observes.

Requests are serialized through one pump: the demo server handles them one at
a time, and the Actions window's step POSTs share that same queue. The 1s
journal poll is the only concurrent request, and it never touches the lab.

Some state is deliberately unreachable, and the demo says so rather than faking
it: the coordinator's open-need contents and handles (only a consent-gated
*count* is exposed), shortlists, matches pending approval above the per-item limit, mandate scopes (the
consent chain shows the grant *event*, never its terms), connect partners and
credentials, seller stock numbers, issued identity tokens, and insights cells
below the anonymity threshold. **That invisibility is the product**, so those
boxes carry a caption saying what is not visible instead of a number.

`amisad-edge-b` stays empty for the whole demo, on purpose: every need is
region-a and `s004` pins placement there, so no match environment ever runs on
it. Slide 15 turns that empty column into the point.

## The 30 minutes

| Segment | Scenes | Budget |
|---------|--------|--------|
| Intro (slides 1-4) | windows tour, cast | 3 min |
| Act I -- The Buyer Loop | s001 3' - s002 2.5' - s003 3' | 9 min |
| Act II -- The Economy | s005 3.5' - s006 2' - s007 1.5' - s009 1' | 8 min |
| Act III -- Trust & Operations | s004 3.5' - s008 2.5' - s010 2' | 8 min |
| Close (slide 18) | the strip, the swimlane diagram | 2 min |

Steps marked *(optional)* are the schedule buffer -- skip them freely, except
`s007`'s out-of-scope refusal, which slide 12 points at.

## Rehearsing

The lab keeps records between demonstrations.
If you send the same offers again, the number of offers does not change.
The stock for the lamp stays at 0.
With PostgreSQL, `seller-svc` reads that value again after a restart.
Thus, the presenter notes give the result that you can see in the offer catalog.

You can use the same lab again.
To show how the number of offers decreases, first restore the lab snapshot.

## Troubleshooting

- **"amisad-core unresolved" in a header** -- restart with `-core_ip <ip>` (find
  it on the VM with `hostname -I`).
- **HTTP 403 (`participation revoked`).** To give permission again, use
  **Reset demo** in the Actions window.
  This reset clears the journal and can add consent records.
  Examine the result in the header.
- **502/503 from a step, or a box marked stale** -- the proxy could not reach
  that VM. Check `/api/topology` and the VM cards; a red service dot on the core
  card is that NodePort not answering.
- **The swimlane diagram is empty after a server restart** -- the journal is in-memory
  by design. Open windows detect the restart within a second and rebuild
  themselves; the lab's own state is unaffected, and the notebook IDs are
  recaptured by re-running the steps (or read from the still-live lab).
- **A laptop cannot reach `http://<host ip>:8092/`** -- confirm the banner lists
  the host IP; if it does, it is the host firewall (rerun without
  `-skip_firewall`, or open inbound TCP 8092 manually).
- **s004 placement answers oddly** -- a rebooted core lost the in-memory edge
  registry; `s004`'s first step rebuilds it (that is why it is step 1).

---

LICENSEURI https://yuruna.link/license

Copyright (c) 2026 by Alisson Sol et al.
