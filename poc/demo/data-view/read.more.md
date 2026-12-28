# Actions and Data windows

[Start the demonstration](README.md)

| Window | Network URL | Function |
| --- | --- | --- |
| Actions | `http://<host-ip>:8092/` | The swimlane diagram shows all steps from the start. Select a step to run it. |
| Data | `http://<host-ip>:8092/data` | The boxes show the states of the 3 VMs and the counters for each response. |
| Slides | `http://<host-ip>:8092/slides.html` | Press **S** for notes on the 18 slides. |

## Presenting from another machine

See the [server options](../read.more.md#server-options) for network and firewall settings.
Without `-bind_address`, the server uses all interfaces.
If you specify one interface, the server also accepts local requests.

**CAUTION**

Do not use `-share_persona_passwords` on an untrusted network.
Each client with access to the port can then read the vault passwords in plain text.
By default, [remote clients cannot read them](../read.more.md#access-to-passwords).

From the repository root, select one command.

```powershell
pwsh poc/demo/data-view/Start-AmisAdDataViewDemo.ps1
pwsh poc/demo/data-view/Start-AmisAdDataViewDemo.ps1 -bind_address 10.0.0.5
```

The server shows the URLs for the selected interfaces.
If the firewall already permits access or changes are prohibited, use `-skip_firewall`.
If Windows cannot reserve the URL automatically, run this command as an administrator.

```powershell
netsh http add urlacl url=http://+:8092/ user=<domain>\<user>
```

## How it works

`Start-AmisAdDataViewDemo.ps1` supplies the windows and slides.
It reads the vault through `/api/personas` and supplies VM addresses at `/api/topology`.
The [Yuruna checkout](../read.more.md#requirements) supplies the host driver and the vault.
The server uses the IP address files from the host service if the driver gives no address.

The services do not send CORS headers.
The browser sends all requests to the same origin through the proxy.
The proxy accepts `/api/core/<nodeport>/...` for ports 30080 to 30089.
A different port gives HTTP 404.
For the edges, the paths start with `/api/edge-a/` or `/api/edge-b/`.

The proxy sends the status and body of each response to the browser without a change.
HTTP 403 and 410 can be the expected results of a scenario.
The time limit for GET is 8 seconds.
For other methods, the limit is 30 seconds.

If the VM is unreachable or does not answer a connection request in 3 seconds, the proxy waits 30 seconds.
During this time, it gives HTTP 502 immediately for that VM.
If the VM refuses a connection or a service gives a slow response, the proxy continues to send requests.

The [scenario script](../common/scenario-script.js) supplies the steps for both demonstrations.
The file `ui/shared.js` adds the box registry, journal client and diagram.
The Actions window writes each step to `/api/journal`.
All windows read the journal.
Each window waits for a reply before it polls again.
This prevents duplicate events.

The server keeps the journal in memory.
After a restart, the sequence number `latest` can be less than the number in the browser.
Each window then builds the diagram again from the journal.

## Stage setup

With one projector, show `/data`.
The bottom of the window shows a small copy of the diagram.
On the control device, open `/` and the slides with the presenter notes.
With 2 displays, show `/data` and `/` side by side.

On a touchscreen, select a step to change to its user role.
Move a finger horizontally to change slides.
The windows support Safari 13.1 and iPadOS 13.
All viewers see the same diagram from the journal.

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

Each box reads one GET endpoint.
The Data window sends no POST requests to the lab.
An aggregation cycle writes a record, certification adds a log entry and a new token changes the state.
The Data window must not cause these changes.

The server processes one request at a time.
The Actions window uses the same queue.
Only the journal poll can run at the same time.
It runs each second without access to the lab.

The boxes identify data that the services do not supply.

- Contents and handles of open requests, except for a count with consent
- Shortlists and matches that need approval above a price limit
- Mandate conditions, except for the grant event on the consent chain
- Partners, credentials, stock quantities and identity tokens
- Totals below the anonymity limit.

The column for `amisad-edge-b` stays empty.
All requests specify `region-a` and `s004` restricts placement to that region.
Thus, no match environment runs on the second edge.
Slide 15 shows this result.

## The 30 minutes

| Segment | Scenes | Budget |
|---------|--------|--------|
| Intro (slides 1-4) | windows tour, cast | 3 min |
| Act I -- The Buyer Loop | s001 3' - s002 2.5' - s003 3' | 9 min |
| Act II -- The Economy | s005 3.5' - s006 2' - s007 1.5' - s009 1' | 8 min |
| Act III -- Trust & Operations | s004 3.5' - s008 2.5' - s010 2' | 8 min |
| Close (slide 18) | the strip, the swimlane diagram | 2 min |

If necessary, omit optional steps.
Keep the refusal in `s007` for slide 12.

## Rehearsing

The lab keeps records between demonstrations.
If you send the same offers again, the number of offers does not change.
The stock for the lamp stays at 0.
With PostgreSQL, `seller-svc` reads that value again after a restart.
Thus, the presenter notes give the result that you can see in the offer catalog.

You can use the same lab again.
To show how the number of offers decreases, first restore the lab snapshot.

## Troubleshooting

- **"amisad-core unresolved"**. On the VM, run `hostname -I`.
  Start the server again with `-core_ip <ip>`.
- **HTTP 502 or 503**. Examine `/api/topology`.
  Make sure that the VM runs and has the specified address.
- **No connection to `http://<host-ip>:8092/`**. Make sure that the server shows the host IP address.
  If necessary, start the server again without `-skip_firewall` or permit inbound TCP traffic on port 8092.
- **Incorrect placement in `s004`**. A restart of the cluster VM clears the edge registry.
  Run the first step of `s004` to register both regions again.
- **HTTP 403 (`participation revoked`)**. Use **Reset demo** in the Actions window to request permission again.
  This operation clears the journal and can add consent records.
  Examine the result in the header.
- **Old data in a box**. Examine the VM cards.
  A red dot on the cluster card identifies a NodePort that does not answer.
- **Empty diagram after a restart**. A restart clears the journal and keeps the lab data.
  Run the applicable steps again to get the IDs for the notebook.

---

LICENSEURI https://yuruna.link/license

Copyright (c) 2026-2027 by Alisson Sol et al.
