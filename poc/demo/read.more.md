# AmisAd demonstration servers

[Select a demonstration](README.md)

## Requirements

The cluster VM `amisad-core` runs the services on NodePorts 30080 to 30089.
Both edge VMs run `slice-runtime`.

The services do not send CORS headers.
Thus the browser sends all requests to the same origin through the proxy of the demonstration server.
The proxy accepts `/api/core/<nodeport>/...` for ports 30080 to 30089.
A different port gives HTTP 404.
For the edges, the paths start with `/api/edge-a/` or `/api/edge-b/`.

The server uses `-yuruna_root`, then `YURUNA_ROOT`, then the workspace to find the Yuruna checkout.
It can find this project in `data/work/project` or `data.nosync/work/project` in a Yuruna checkout.
It can also find `yuruna` in the same folder as this repository.
The workspace search permits only one applicable checkout.

The checkout supplies the vault passwords (`/api/personas`), VM addresses (`/api/topology`) and VM power states.
If the host driver gives no address, the server uses the IP address files from the host service.
Without the checkout, the browser windows, proxy and slides can operate.
If the server cannot find the VM addresses, supply them on the command line.

## Server options

Both servers use [AmisAd.DemoHost.psm1](AmisAd.DemoHost.psm1).

| Parameter | Function |
| --- | --- |
| `-port` | The default is 8091 for `by-act` and 8092 for `data-view`. |
| `-yuruna_root` | Path to the Yuruna checkout |
| `-core_ip`, `-edge_aip`, `-edge_bip` | Addresses for the cluster VM and the 2 edge VMs |
| `-bind_address` | `any` for all interfaces (default), `localhost` for this host or an address for one network interface and localhost |
| `-skip_firewall` | Prevent changes to the firewall and the Windows URL reservation. |
| `-share_persona_passwords` | Give remote browsers access to the passwords for the demonstration accounts. |

The server shows the URLs for this host and the network interfaces.
For network access, it changes the firewall without a confirmation.
The OS can request administrator permissions.
If you refuse, the server gives a warning and continues.
To prevent the change, use `-skip_firewall`.

- On Ubuntu, the server uses `ufw allow <port>/tcp` or `firewall-cmd --add-port` with `sudo`.
- On Windows, it requests administrator permissions for the inbound rule and the `http.sys` reservation.
- On macOS, it requests `sudo` for the application firewall.
  The rule applies to PowerShell.

The request loop polls `GetContextAsync`.
Thus, it can detect **Ctrl+C**, **End** or **Q** when there are no requests.

## Access to passwords

By default, `/api/personas` supplies passwords only for loopback requests with a loopback hostname.
Other clients see `<withheld: remote viewer>`.
The server uses the client address and the hostname for this decision.

**CAUTION**

Do not use `-share_persona_passwords` on an untrusted network.
With this option, each client with access to the port can read the passwords in plain text.

The server accepts `localhost`, local addresses, loopback addresses, the machine name and the specified bind address for `Host`.
Other names give HTTP 421.
For methods other than GET and HEAD, a request from another origin gives HTTP 403.
A reset of the journal uses POST.

## The scenario script

Both servers supply [scenario-script.js](common/scenario-script.js) at `/common/scenario-script.js`.
Each console calls `amis_ad_script.steps(api)` once.
It supplies the notebook, topology and functions `post`, `get` and `token`.
The consoles use separate proxies and browser storage.

The `STEPS` array gives the sequence of the presentation.

| Field | Function |
| --- | --- |
| `persona` | User role for the step |
| `needs` | IDs that the notebook must have before the step can start |
| `refusal` | A response in the HTTP 4xx range is the expected result. |
| `touches` | Data boxes that can change during the step |

The Data window examines the applicable boxes more frequently.
It adds the name of the user who caused a change.
The regular scan also finds changes in other boxes.
A step that only reads data has no applicable boxes.

## Reset

At startup, each console examines the participation and contribution grants for Maya.
If a grant has the state `revoked`, the console requests that grant again.
The Data window only reads the results.

To keep the data, select `2` in the [confirmation dialog](common/question.js).
To reset the demonstration, select `1`.
Then type `CONFIRM`.
See [the reset procedure](data-view/read.more.md#reset-demo) for the effects of each window on consent.

---

LICENSEURI https://yuruna.link/license

Copyright (c) 2026-2027 by Alisson Sol et al.
