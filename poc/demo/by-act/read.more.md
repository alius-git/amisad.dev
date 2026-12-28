# Presentation by scenario

[Start the demonstration](README.md)

Open `http://<host-ip>:8091/` for the console.
Select a user role and run the steps in sequence.
Open `http://<host-ip>:8091/slides.html` for the slides.

Use **N**, **P**, the arrow keys, the space bar or the sides of the slide to change slides.
Use **Home** or **End** for the first or last slide.
Press **S** for the presenter notes.
The **Back** button in the browser also goes to the previous slide.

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
pwsh poc/demo/by-act/Start-AmisAdByActDemo.ps1
pwsh poc/demo/by-act/Start-AmisAdByActDemo.ps1 -bind_address 10.0.0.5
```

The server shows the URLs for the selected interfaces.
If the firewall already permits access or changes are prohibited, use `-skip_firewall`.
If Windows cannot reserve the URL automatically, run this command as an administrator.

```powershell
netsh http add urlacl url=http://+:8091/ user=<domain>\<user>
```

## How it works

`Start-AmisAdByActDemo.ps1` supplies the windows and slides.
It reads the vault through `/api/personas` and supplies VM addresses at `/api/topology`.
The [Yuruna checkout](../read.more.md#requirements) supplies the host driver and the vault.
The server uses the IP address files from the host service if the driver gives no address.

The services do not send CORS headers.
The browser sends all requests to the same origin through the proxy.
The proxy accepts `/api/core/<nodeport>/...` for ports 30080 to 30089.
A different port gives HTTP 404.
For the edges, the paths start with `/api/edge-a/` or `/api/edge-b/`.

The file `ui/app.js` reads the [scenario script](../common/scenario-script.js).
Each step shows its user role.
The console enables the buttons for the selected role.

The browser saves IDs in a notebook in `localStorage`.
Later steps use the IDs for matches, handles, campaigns, cases and credentials.
For example, `s008` uses the order from `s001` and `s010` examines the complete session.
Use the same browser for all steps.

The buyer steps use the same HTTP requests as `buyer-client`.
The console gets a token from `identity-mock`.
It sends a need envelope to the coordinator without SSH or a local copy of the CLI.
The JSON string includes the request and budget.
The prototype does not encrypt the envelope.
The seller receives the context with the order.

At startup, the console examines the participation and contribution grants for Maya.
If the state of a grant is `revoked`, the console sends that grant again.
A previous run of `s003.silence` or `s010.certification` can set this state in PostgreSQL.
If the participation state is `revoked`, the coordinator rejects `POST /v1/needs` with HTTP 403 and `participation revoked`.

The console uses IDs with the prefix `demo-`.
The categories are `giftware`, `glassware`, `tableware`, `homegoods`, `lighting`, `ceramics` and `picnicware`.
Thus, you can repeat the demonstration without a snapshot restore.
**Reset demo state** clears the browser notebook.
The lab keeps its records.

## The 30 minutes

| Segment | Scenes | Budget |
|---------|--------|--------|
| Intro (slides 1-4) | Data from the buyer, topology and roles | 3 min |
| Act I -- The Buyer Loop | s001 full - s002 brisk - s003 full | 9 min |
| Act II -- The Economy | s005 full - s006, s007, s009 brisk | 8 min |
| Act III -- Trust & Operations | s004 full - s008 full - s010 finale | 8 min |
| Close (slide 19) | Data for the audit | 2 min |

If necessary, omit the optional steps for refusals and secondary views.

## Troubleshooting

- **"amisad-core unresolved"**. On the VM, run `hostname -I`.
  Start the server again with `-core_ip <ip>`.
- **HTTP 502 or 503**. Examine `/api/topology`.
  Make sure that the VM runs and has the specified address.
- **No connection to `http://<host-ip>:8091/`**. Make sure that the server shows the host IP address.
  If necessary, start the server again without `-skip_firewall` or permit inbound TCP traffic on port 8091.
- **Incorrect placement in `s004`**. A restart of the cluster VM clears the edge registry.
  Run the first step of `s004` to register both regions again.
- **`<unavailable>` or `<vault error: ...>`**. Use `-yuruna_root` to specify the checkout.
  Examine the path that the server shows at startup.
  If the server cannot load the vault, the API steps still operate without the password display.
- **HTTP 403 (`participation revoked`)**. Examine the consent result in the header.
  If the result is `bad`, examine `/api/topology` and the state of `amisad-core`.

---

LICENSEURI https://yuruna.link/license

Copyright (c) 2026-2027 by Alisson Sol et al.
