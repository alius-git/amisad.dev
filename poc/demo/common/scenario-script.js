// LICENSEURI https://yuruna.link/license
// Copyright (c) 2026-2027 by Alisson Sol et al.
// GUID: 42a5e2c2-183a-4d9b-8831-48f64d177816
// The AmisAd demo script of the two consoles. It has the persona cast, the
// acts and scenarios, the notebook of IDs that a run captures, and each step
// with its API calls. by-act/ui/app.js and data-view/ui/shared.js load it
// from /common/scenario-script.js and render it. It is a plain script (no
// modules) for the data-view's Safari 13.1 / iPadOS 13 baseline. Optional
// chaining and ?? are permitted, but replaceAll / Array.at / structuredClone
// are not.
//
// Requests have demo- prefixed IDs and demo-only categories. Thus a run is
// deterministic with the durable state of the automated end-to-end run, and
// no snapshot restore is necessary mid-demo.

"use strict";

var amis_ad_script = (function () {

  // --- REGION: Cast
  var PERSONAS = {
    maya:   { name: "Maya",   role: "The Buyer",                   app: "AmisAd/buyer",
              blurb: "Maya sends a need envelope. The seller receives the context that Maya gives with the order." },
    elena:  { name: "Elena",  role: "The Seller",                  app: "AmisAd/seller",
              blurb: "Elena supplies offers. The orders include the context from the buyer." },
    tom:    { name: "Tom",    role: "Carrier administrator",       app: "AmisAd/resource",
              blurb: "Tom operates the match environments near the buyer, obeys the law, and records the carrier share." },
    marcel: { name: "Marcel", role: "Ad agency administrator",     app: "AmisAd/ads",
              blurb: "Marcel runs campaigns for real needs. Only one number is important: did it fit?" },
    kai:    { name: "Kai",    role: "Creator",                     app: "AmisAd/ads (creative studio)",
              blurb: "Kai sells creative work: the briefs come in, the assets go out, and the attribution shows the results." },
    priya:  { name: "Priya",  role: "The Platform Operator",       app: "AmisAd/platform",
              blurb: "Priya is the steward of the marketplace. A steward is necessary because no person can see into the marketplace." },
    ingrid: { name: "Ingrid", role: "The Trust Auditor",           app: "AmisAd/audit",
              blurb: "Ingrid examines the ledger and the attestations for each match." },
    dana:   { name: "Dana",   role: "The Demand Analyst",          app: "AmisAd/insights",
              blurb: "Dana uses the only available view: aggregate demand above the anonymity threshold." },
    alex:   { name: "Alex",   role: "The Integration Partner",     app: "AmisAd/connect",
              blurb: "Alex connects the ERP system of the seller. Data from this external system controls the matches, and the scopes set a hard limit." },
    sam:    { name: "Sam",    role: "The Support Agent",           app: "AmisAd/platform (support desk)",
              blurb: "Sam examines each dispute with only the metadata. Support and surveillance are always different functions." },
    pat:    { name: "Pat",    role: "Delegate",                    app: "AmisAd/buyer (delegate mode)",
              blurb: "Pat acts for Maya under a mandate with a per-item limit, a monthly budget and an expiration date. Maya's trail shows each action." }
  };
  var PERSONA_ORDER = ["maya", "elena", "tom", "marcel", "kai", "priya", "ingrid", "dana", "alex", "sam", "pat"];

  var ACTS = {
    I: "Act I -- The Buyer Loop",
    II: "Act II -- The Economy",
    III: "Act III -- Trust & Operations"
  };

  var SCENARIOS = [
    { id: "s001", act: "I", name: "s001.fulfillment -- The gift",
      tagline: "Maya uses automatic closing. The match environment finds a gift and the ledger records a four-way split." },
    { id: "s002", act: "I", name: "s002.fitting -- The dress",
      tagline: "Manual approval lets Maya choose from a shortlist and book a fitting." },
    { id: "s003", act: "I", name: "s003.silence -- The kill switch",
      tagline: "Pause stops new matches. Previous commitments continue." },
    { id: "s005", act: "II", name: "s005.attribution -- The campaign",
      tagline: "Advertising without surveillance: the boost occurs in the match environment, and credit is possible without tracking." },
    { id: "s006", act: "II", name: "s006.mandate -- The delegate",
      tagline: "Pat acts for Maya under a mandate. Maya must approve purchases above the per-item limit or the available budget." },
    { id: "s007", act: "II", name: "s007.inventory -- The stockroom",
      tagline: "The connector sends the stock from the ERP system. A lamp with no stock cannot be a match." },
    { id: "s009", act: "II", name: "s009.suppression -- The forecast",
      tagline: "Dana publishes demand. A total below the anonymity threshold looks the same as missing data." },
    { id: "s004", act: "III", name: "s004.failover -- The sovereign slice",
      tagline: "The allocation policy selects the region. An isolation fault stops the match environment before it reads the need envelope." },
    { id: "s008", act: "III", name: "s008.mediation -- The dispute",
      tagline: "Sam refunds Maya's gift without the identity of the buyer. Access to the evidence expires." },
    { id: "s010", act: "III", name: "s010.certification -- The audit",
      tagline: "Ingrid certifies the demo that you watched and finds the change that we make to one record." }
  ];

  // --- REGION: Notebook
  // The IDs a run captures, under the labels the notebook shows them with.
  var NOTEBOOK = {
    s001_handle: "s001 handle", s001_match: "s001 match",
    s002_handle: "s002 handle", s002_match: "s002 match",
    s003_handle: "s003 handle",
    s005_campaign: "campaign", s005_asset: "asset", s005_handle: "s005 handle", s005_match: "s005 match",
    s006_held: "pending approval handle",
    s007_partner: "partner", s007_cred: "credential", s007_match: "s007 match",
    s009_version: "demand outlook",
    s004_match: "s004 match", s004_envs: "aborted envs", s004_case: "operations case",
    s008_case: "support case", s008_expiry: "disclosure expiry"
  };

  // --- REGION: Plumbing
  function deepFind(node, key) {
    if (node === null || typeof node !== "object") return undefined;
    if (!Array.isArray(node) && key in node && typeof node[key] !== "object") return node[key];
    var vals = Object.values(node);
    for (var i = 0; i < vals.length; i++) {
      var hit = deepFind(vals[i], key);
      if (hit !== undefined) return hit;
    }
    return undefined;
  }
  function deepFindAll(node, key, out) {
    out = out || [];
    function visit(value) {
      if (value === null || typeof value !== "object") return;
      if (!Array.isArray(value) && key in value && typeof value[key] !== "object") out.push(value[key]);
      var vals = Object.values(value);
      for (var i = 0; i < vals.length; i++) visit(vals[i]);
    }
    visit(node);
    var seen = new Set();
    return out.filter(function (value) {
      // NaN is not equal to NaN. Thus keep each occurrence.
      if (value !== value) return true;
      if (seen.has(value)) return false;
      seen.add(value);
      return true;
    });
  }

  // One result row per API call a step makes.
  function mk(label, r) {
    if (r.data && r.data.status === "held-for-approval") label += " (pending approval)";
    return { label: label, status: r.status, data: r.data };
  }

  function offer(id, title, category, price, extra) {
    return Object.assign({
      offer_id: id, tenant: "elena-atelier", title: title, category: category,
      region: "region-a", price_cents: price, deliver_by_days: 10, auto_close: true
    }, extra || {});
  }

  // --- REGION: The script
  // The array order is the presentation order. api is the calling console's
  // state, topology and transport. See poc/demo/read.more.md, "The scenario
  // script".
  function steps(api) {
    var state = api.state, post = api.post, get = api.get, token = api.token, topo = api.topo;
    var STEPS = [
      // --- REGION: s001.fulfillment
      { scenario: "s001", persona: "elena", label: "Publish the standing offer",
        explain: "Ceramic serving set, standing terms, closes automatically -- Elena's catalog, her words.",
        touches: ["seller.catalog.a"],
        run: async function () {
          return [mk("publish offer", await post("core/30083/v1/offers",
            offer("demo-serving-set-01", "Ceramic serving set", "giftware", 11000)))];
        } },
      { scenario: "s001", persona: "maya", label: "Submit",
        explain: "The need envelope includes the budget, time limit and context. This example includes no name or address.",
        touches: ["seller.orders", "ledger.verify", "resource.telemetry", "edge-a.egress", "ledger.settlement.last"],
        run: async function () {
          return [mk("submit need", await post("core/30080/v1/needs", {
            token: await token("maya"), jurisdiction: "region-a",
            envelope: JSON.stringify({ category: "giftware", budget_cents: 12000, region: "region-a",
              deadline_days: 14, auto_close: true,
              context: "Wedding gift from the couple's wish list, deliver to their city" })
          }))];
        },
        capture: function (rs) { state.s001_handle = deepFind(rs, "handle"); state.s001_match = deepFind(rs, "match_id"); } },
      { scenario: "s001", persona: "elena", label: "Send the order (provisioning)", needs: ["s001_match"],
        explain: "The order includes the context from Maya. An appointment is not necessary for this order.",
        touches: ["seller.orders"],
        run: async function () {
          return [mk("advance", await post("core/30083/v1/orders/advance",
            { match_id: state.s001_match, state: "provisioning" }))];
        } },
      { scenario: "s001", persona: "elena", label: "Confirm fulfilled -> settled", needs: ["s001_match"],
        explain: "Fulfillment triggers a four-way split among the seller, carrier, platform and ad partners.",
        touches: ["seller.orders", "ledger.verify", "ledger.settlement.last"],
        run: async function () {
          return [mk("advance", await post("core/30083/v1/orders/advance",
            { match_id: state.s001_match, state: "fulfilled" }))];
        } },
      { scenario: "s001", persona: "maya", label: "Check delivery", needs: ["s001_handle"],
        explain: "Maya's only surface: her handle. Status: delivered.",
        touches: [],
        run: async function () {
          return [mk("order status", await get("core/30080/v1/orders/" + state.s001_handle))];
        } },
      { scenario: "s001", persona: "maya", label: "Proof: the receipt is a hash chain",
        explain: "The service examines the full ledgers. The receipt stays after restarts, and no person can hide an edit.",
        touches: [],
        run: async function () { return [mk("ledger verify", await get("core/30081/v1/verify"))]; } },

      // --- REGION: s002.fitting
      { scenario: "s002", persona: "elena", label: "Publish the dress rack",
        explain: "Five dresses across two sellers -- one dusty blue, one missing attributes, one past deadline, one out of region.",
        touches: ["seller.catalog.a", "seller.catalog.b"],
        run: async function () {
          var dress = function (id, tenant, title, price, days, attrs, slots, region) {
            return { offer_id: id, tenant: tenant, title: title, category: "dresses",
              region: region || "region-a", price_cents: price, deliver_by_days: days,
              auto_close: false, attributes: attrs, fitting_slots: slots };
          };
          var bodies = [
            dress("demo-linen-midi-04", "elena-atelier", "Linen midi dress", 18000, 3,
              ["midi", "sleeves", "warm-fabric"],
              [{ slot_id: "thu-1", day: "thursday", day_ordinal: 4 }, { slot_id: "sat-1", day: "saturday", day_ordinal: 6 }]),
            dress("demo-dusty-blue-02", "elena-atelier", "Dusty blue midi dress", 16000, 3,
              ["midi", "sleeves", "warm-fabric", "dusty-blue"], [{ slot_id: "thu-2", day: "thursday", day_ordinal: 4 }]),
            dress("demo-silk-slip-03", "elena-atelier", "Silk slip dress", 15000, 3,
              ["midi", "sleeveless"], [{ slot_id: "thu-3", day: "thursday", day_ordinal: 4 }]),
            dress("demo-wool-midi-07", "brisa-outlet", "Wool midi dress", 14000, 30,
              ["midi", "sleeves", "warm-fabric"], [{ slot_id: "wed-7", day: "wednesday", day_ordinal: 3 }]),
            dress("demo-linen-wrap-08", "brisa-outlet", "Linen wrap dress", 13000, 2,
              ["midi", "sleeves", "warm-fabric"], [{ slot_id: "thu-8", day: "thursday", day_ordinal: 4 }], "region-b")
          ];
          var out = [];
          for (var i = 0; i < bodies.length; i++) {
            out.push(mk(bodies[i].offer_id, await post("core/30083/v1/offers", bodies[i])));
          }
          return out;
        } },
      { scenario: "s002", persona: "maya", label: "Request the shortlist",
        explain: "Manual approval. The conditions are sleeves, warm fabric, no dusty blue and a fitting before Friday. The shortlist has only the one dress that agrees with all conditions.",
        touches: ["ledger.verify", "resource.telemetry", "edge-a.egress"],
        run: async function () {
          return [mk("submit manual need", await post("core/30080/v1/needs", {
            token: await token("maya"), jurisdiction: "region-a",
            envelope: JSON.stringify({ category: "dresses", budget_cents: 20000, region: "region-a",
              deadline_days: 4, auto_close: false,
              attributes: ["midi", "sleeves", "warm-fabric"], exclusions: ["dusty-blue"],
              fitting_before_ordinal: 5,
              context: "Midi dress with sleeves in a warm-weather fabric; fitting near the office before Friday" })
          }))];
        },
        capture: function (rs) { state.s002_handle = deepFind(rs, "handle"); } },
      { scenario: "s002", persona: "maya", label: "Book the Thursday fitting", needs: ["s002_handle"],
        explain: "Maya's selection is the commitment. The appointment has a slot ID and a day, and does not identify a person.",
        touches: ["seller.orders"],
        run: async function () {
          return [mk("book", await post("core/30080/v1/bookings",
            { handle: state.s002_handle, offer_id: "demo-linen-midi-04", slot_id: "thu-1" }))];
        },
        capture: function (rs) { state.s002_match = deepFind(rs, "match_id"); } },
      { scenario: "s002", persona: "maya", label: "Notifications: exactly two", needs: ["s002_handle"],
        explain: "Quiet by default. Maya receives the shortlist and the booking confirmation, and no other notification.",
        touches: [],
        run: async function () {
          return [mk("notifications", await get("core/30080/v1/notifications/" + state.s002_handle))];
        } },
      { scenario: "s002", persona: "elena", label: "Fulfill the fitting order", needs: ["s002_match"], optional: true,
        explain: "Advancing to fulfilled settles the split exactly as in s001.",
        touches: ["seller.orders", "ledger.verify", "ledger.settlement.last"],
        run: async function () {
          return [
            mk("provisioning", await post("core/30083/v1/orders/advance", { match_id: state.s002_match, state: "provisioning" })),
            mk("fulfilled", await post("core/30083/v1/orders/advance", { match_id: state.s002_match, state: "fulfilled" }))
          ];
        } },

      // --- REGION: s003.silence
      { scenario: "s003", persona: "maya", label: "Sign up (consent grants)",
        explain: "Participation and contribution, granted on the consent ledger under a buyer pseudonym.",
        touches: ["ledger.consent.maya", "ledger.verify"],
        run: async function () {
          return [
            mk("grant contribution", await post("core/30080/v1/consents",
              { token: await token("maya"), grant_type: "contribution", action: "grant" })),
            mk("grant participation", await post("core/30080/v1/consents",
              { token: await token("maya"), grant_type: "participation", action: "grant" }))
          ];
        } },
      { scenario: "s003", persona: "maya", label: "Open a need that no offer fits",
        explain: "A crystal decanter with a small budget. No offer fits, thus the need stays open on the coordinator.",
        touches: ["coordinator.contributions", "ledger.verify", "resource.telemetry", "edge-a.egress"],
        run: async function () {
          return [mk("open need", await post("core/30080/v1/needs", {
            token: await token("maya"), jurisdiction: "region-a",
            envelope: JSON.stringify({ category: "glassware", budget_cents: 9000, region: "region-a",
              deadline_days: 21, auto_close: true,
              context: "Crystal decanter for an anniversary, modest budget" })
          }))];
        },
        capture: function (rs) { state.s003_handle = deepFind(rs, "handle"); } },
      { scenario: "s003", persona: "maya", label: "Pause",
        explain: "Revoke participation to stop new matches. Contribution stays active, and previous orders continue.",
        touches: ["ledger.consent.maya", "ledger.verify"],
        run: async function () {
          return [mk("revoke participation", await post("core/30080/v1/consents",
            { token: await token("maya"), grant_type: "participation", action: "revoke" }))];
        } },
      { scenario: "s003", persona: "elena", label: "Publish a PERFECT decanter offer",
        explain: "This offer agrees with all conditions of the open need. A new offer starts the matching for open needs again. Watch: no match occurs.",
        touches: ["seller.catalog.a"],
        run: async function () {
          return [mk("publish offer", await post("core/30083/v1/offers",
            offer("demo-crystal-decanter-09", "Crystal decanter", "glassware", 8500, { deliver_by_days: 5 })))];
        } },
      { scenario: "s003", persona: "maya", label: "...silence", needs: ["s003_handle"],
        explain: "No environment, no match, no notification. The consent gate is in the matching cycle.",
        touches: [],
        run: async function () {
          return [mk("notifications", await get("core/30080/v1/notifications/" + state.s003_handle))];
        },
        check: function (rs) {
          var d = rs[0].data;
          var list = d && d.notifications ? d.notifications : d;
          return (Array.isArray(list) && list.length === 0)
            ? { ok: true, note: "The list is empty. The offer agrees with all conditions, but no match occurred." }
            : { ok: false, note: "Expected an empty notification list." };
        } },
      { scenario: "s003", persona: "maya", label: "Resume",
        explain: "Grant contribution and participation. Matching starts again for the open needs, which include the decanter.",
        touches: ["ledger.consent.maya", "ledger.verify", "seller.orders", "coordinator.contributions", "resource.telemetry", "edge-a.egress"],
        run: async function () {
          return [
            mk("grant contribution", await post("core/30080/v1/consents",
              { token: await token("maya"), grant_type: "contribution", action: "grant" })),
            mk("grant participation", await post("core/30080/v1/consents",
              { token: await token("maya"), grant_type: "participation", action: "grant" }))
          ];
        } },
      { scenario: "s003", persona: "maya", label: "Consent history: grant -> revoke -> re-grant",
        explain: "The full history on the verifying consent chain -- revocation is recorded, honored, and auditable.",
        touches: [],
        run: async function () {
          return [mk("consent state", await post("core/30080/v1/consents/state",
            { token: await token("maya") }))];
        } },

      // --- REGION: s005.attribution
      { scenario: "s005", persona: "marcel", label: "Create the campaign",
        explain: "Only aggregate targeting: a region, a need category and a time period of 30 days. The campaign commits 2000 cents for each match in addition to the price.",
        touches: ["ads.campaign"],
        run: async function () {
          // The clock of this computer can be ahead of the lab clock. Thus the
          // campaign starts one hour before the present time.
          var now = Math.floor(Date.now() / 1000);
          return [mk("create campaign", await post("core/30087/v1/campaigns",
            { tenant: "elena-atelier", region: "region-a", category: "tableware",
              ad_cents_per_match: 2000, budget_cents: 10000,
              start_ts: now - 3600, end_ts: now + 30 * 86400 }))];
        },
        capture: function (rs) { state.s005_campaign = deepFind(rs, "campaign_id"); } },
      { scenario: "s005", persona: "marcel", label: "Send the creative brief", needs: ["s005_campaign"],
        explain: "The brief goes out to creators with scope and terms.",
        touches: ["ads.briefs"],
        run: async function () {
          return [mk("brief", await post("core/30087/v1/briefs", { campaign_id: state.s005_campaign }))];
        } },
      { scenario: "s005", persona: "kai", label: "Briefs",
        explain: "Kai's inventory is talent and fast delivery. The brief is a real order, not a sales pitch.",
        touches: [],
        run: async function () { return [mk("briefs", await get("core/30087/v1/briefs"))]; } },
      { scenario: "s005", persona: "kai", label: "Deliver the asset", needs: ["s005_campaign"],
        explain: "Kai delivers \"summer-hero-01\". It is approved and ready for placement. The asset stays private until the campaign places it.",
        touches: [],
        run: async function () {
          return [mk("asset", await post("core/30087/v1/assets",
            { campaign_id: state.s005_campaign, creator: "kai", creative: "summer-hero-01" }))];
        },
        capture: function (rs) { state.s005_asset = deepFind(rs, "asset_id"); } },
      { scenario: "s005", persona: "marcel", label: "Activate the campaign", needs: ["s005_campaign", "s005_asset"],
        explain: "The campaign is active in region-a for tableware needs. At no time can it target one person.",
        touches: ["ads.campaign"],
        run: async function () {
          return [mk("activate", await post("core/30087/v1/campaigns/activate",
            { campaign_id: state.s005_campaign, asset_id: state.s005_asset }))];
        } },
      { scenario: "s005", persona: "elena", label: "Publish the summer offer",
        explain: "The campaign boosts this offer. The ad cost does not change Elena's price.",
        touches: ["seller.catalog.a"],
        run: async function () {
          return [mk("publish offer", await post("core/30083/v1/offers",
            offer("demo-summer-set-02", "Summer entertaining set", "tableware", 11000,
              { deliver_by_days: 14, auto_close: false })))];
        } },
      { scenario: "s005", persona: "maya", label: "State the summer need",
        explain: "The boost occurs only in the match environment. The creative shows in the shortlist and in no other location.",
        touches: ["ledger.verify", "resource.telemetry", "edge-a.ingress", "edge-a.egress"],
        run: async function () {
          return [mk("submit manual need", await post("core/30080/v1/needs", {
            token: await token("maya"), jurisdiction: "region-a",
            envelope: JSON.stringify({ category: "tableware", budget_cents: 20000, region: "region-a",
              deadline_days: 14, auto_close: false,
              context: "Summer entertaining set for the season" })
          }))];
        },
        capture: function (rs) { state.s005_handle = deepFind(rs, "handle"); } },
      { scenario: "s005", persona: "maya", label: "Accept", needs: ["s005_handle"],
        explain: "Look for \"boosted\": true. At no time did the campaign see Maya.",
        touches: ["seller.orders"],
        run: async function () {
          return [mk("accept", await post("core/30080/v1/bookings",
            { handle: state.s005_handle, offer_id: "demo-summer-set-02" }))];
        },
        capture: function (rs) { state.s005_match = deepFind(rs, "match_id"); } },
      { scenario: "s005", persona: "elena", label: "Fulfill the order", needs: ["s005_match"],
        explain: "Provisioning, then fulfilled -- the settlement fires on completion.",
        touches: ["seller.orders", "ledger.verify", "ledger.settlement.last", "ads.attributions", "ads.campaign"],
        run: async function () {
          return [
            mk("provisioning", await post("core/30083/v1/orders/advance", { match_id: state.s005_match, state: "provisioning" })),
            mk("fulfilled", await post("core/30083/v1/orders/advance", { match_id: state.s005_match, state: "fulfilled" }))
          ];
        } },
      { scenario: "s005", persona: "marcel", label: "The five-way split", needs: ["s005_match"],
        explain: "The price funds the seller, carrier and platform shares. The campaign funds ad partner credit for the agency and creator.",
        touches: [],
        run: async function () {
          return [mk("settlement", await get("core/30081/v1/settlements/match/" + state.s005_match))];
        } },
      { scenario: "s005", persona: "kai", label: "Attribution",
        explain: "Aggregate attribution referencing campaign and asset IDs -- zero buyer signal on the campaign side.",
        touches: [],
        run: async function () { return [mk("attributions", await get("core/30087/v1/attributions"))]; } },

      // --- REGION: s006.mandate
      { scenario: "s006", persona: "elena", label: "Publish the household offers",
        explain: "A stock pot within Pat's per-item limit, and a premium vase over it.",
        touches: ["seller.catalog.a"],
        run: async function () {
          return [
            mk("stock pot", await post("core/30083/v1/offers",
              offer("demo-stock-pot-05", "Enameled stock pot", "homegoods", 12000, { auto_close: false }))),
            mk("premium vase", await post("core/30083/v1/offers",
              offer("demo-crystal-vase-06", "Premium crystal vase", "homegoods", 18000,
                { auto_close: false, attributes: ["premium"] })))
          ];
        } },
      { scenario: "s006", persona: "maya", label: "Grant Pat a mandate",
        explain: "Category: homegoods. Per-item limit: 140.00. Monthly budget: 400.00. Recorded on the consent ledger as a mandate grant -- the scope itself stays private.",
        touches: ["ledger.consent.maya", "ledger.verify"],
        run: async function () {
          return [mk("grant mandate", await post("core/30080/v1/mandates",
            { token: await token("maya"), delegate: "pat", category: "homegoods", per_item_cents: 14000,
              monthly_budget_cents: 40000 }))];
        } },
      { scenario: "s006", persona: "pat", label: "Open delegate mode",
        explain: "One view per principal, strictly separated -- Pat sees Maya, the scope, the per-item limit and the available budget.",
        touches: [],
        run: async function () {
          return [mk("workspace", await post("core/30080/v1/delegate/workspace",
            { token: await token("pat") }))];
        } },
      { scenario: "s006", persona: "pat", label: "Buy within the per-item limit",
        explain: "In scope, within the per-item limit -- closes on Pat's authority with dual attribution: actor Pat, principal Maya.",
        touches: ["seller.orders", "ledger.verify", "resource.telemetry", "edge-a.egress"],
        run: async function () {
          return [mk("delegated need", await post("core/30080/v1/delegate/needs", {
            token: await token("pat"), principal: "maya", category: "homegoods", jurisdiction: "region-a",
            envelope: JSON.stringify({ category: "homegoods", budget_cents: 12000, region: "region-a",
              deadline_days: 30, auto_close: false, context: "Delegated household purchase" })
          }))];
        } },
      { scenario: "s006", persona: "pat", label: "Try the premium vase (above the per-item limit)",
        explain: "Above the per-item limit, the match stays pending approval until Maya makes a decision.",
        touches: ["ledger.verify", "resource.telemetry", "edge-a.egress"],
        run: async function () {
          return [mk("delegated need (premium)", await post("core/30080/v1/delegate/needs", {
            token: await token("pat"), principal: "maya", category: "homegoods", jurisdiction: "region-a",
            envelope: JSON.stringify({ category: "homegoods", budget_cents: 20000, region: "region-a",
              deadline_days: 30, auto_close: false, attributes: ["premium"],
              context: "Delegated household purchase" })
          }))];
        },
        capture: function (rs) { state.s006_held = deepFind(rs, "handle"); } },
      { scenario: "s006", persona: "maya", label: "Approve the pending match", needs: ["s006_held"],
        explain: "The principal gives the confirmation. The commitment starts at this step and not before.",
        touches: ["seller.orders"],
        run: async function () {
          return [mk("approve", await post("core/30080/v1/mandates/approve",
            { token: await token("maya"), handle: state.s006_held }))];
        } },
      { scenario: "s006", persona: "maya", label: "Her activity trail",
        explain: "All actions in Maya's name. The trail shows Pat as the delegate under the recorded grant.",
        touches: [],
        run: async function () {
          return [mk("activity", await post("core/30080/v1/activity", { token: await token("maya") }))];
        } },
      { scenario: "s006", persona: "pat", label: "Try out of scope (dresses)", optional: true, refusal: true,
        explain: "The fabric applies the scope. It rejects the request before an environment starts. The refusal IS the pass.",
        touches: [],
        run: async function () {
          return [mk("out-of-scope need", await post("core/30080/v1/delegate/needs", {
            token: await token("pat"), principal: "maya", category: "dresses", jurisdiction: "region-a",
            envelope: JSON.stringify({ category: "dresses", budget_cents: 20000, region: "region-a",
              deadline_days: 30, auto_close: false, context: "Delegated household purchase" })
          }))];
        } },
      { scenario: "s006", persona: "pat", label: "Buy above the available budget", optional: true,
        explain: "The stock pot is within the per-item limit. But the two purchases of this mandate used 300.00 of the monthly budget. Thus the match stays pending approval.",
        touches: ["ledger.verify", "resource.telemetry", "edge-a.egress"],
        run: async function () {
          return [mk("delegated need (budget)", await post("core/30080/v1/delegate/needs", {
            token: await token("pat"), principal: "maya", category: "homegoods", jurisdiction: "region-a",
            envelope: JSON.stringify({ category: "homegoods", budget_cents: 12000, region: "region-a",
              deadline_days: 30, auto_close: false, context: "Delegated household purchase" })
          }))];
        } },
      { scenario: "s006", persona: "maya", label: "Revoke the mandate", optional: true,
        explain: "The effect is immediate. The workspace becomes empty, and the system rejects each new attempt by the delegate.",
        touches: ["ledger.consent.maya", "ledger.verify"],
        run: async function () {
          return [mk("revoke", await post("core/30080/v1/mandates/revoke",
            { token: await token("maya"), delegate: "pat" }))];
        } },

      // --- REGION: s007.inventory
      { scenario: "s007", persona: "alex", label: "Register + certify the connector",
        explain: "The connector starts in the sandbox. No endpoint gives a list of partners.",
        touches: [],
        run: async function () {
          var reg = await post("core/30088/v1/partners", { name: "alex-erp" });
          state.s007_partner = deepFind(reg.data, "partner_id");
          var cert = await post("core/30088/v1/partners/certify", { partner_id: state.s007_partner });
          return [mk("register", reg), mk("certify", cert)];
        } },
      { scenario: "s007", persona: "elena", label: "Grant scoped credentials", needs: ["s007_partner"],
        explain: "Elena gives access only to the offer catalog, inventory and orders.",
        touches: [],
        run: async function () {
          return [mk("grant", await post("core/30088/v1/grants",
            { tenant: "elena-atelier", partner_id: state.s007_partner,
              scopes: ["catalog", "inventory", "orders"] }))];
        },
        capture: function (rs) { state.s007_cred = deepFind(rs, "credential"); } },
      { scenario: "s007", persona: "alex", label: "Send the offer catalog", needs: ["s007_cred"],
        explain: "The connector sends the offers for a lamp and a clock from the ERP system to the tenant for Elena.",
        touches: ["seller.catalog.a"],
        run: async function () {
          return [mk("sync catalog", await post("core/30088/v1/sync/catalog", {
            credential: state.s007_cred,
            offers: [
              offer("demo-erp-lamp-01", "ERP table lamp", "lighting", 8000, { deliver_by_days: 5 }),
              offer("demo-erp-clock-02", "ERP wall clock", "lighting", 9000, { deliver_by_days: 5 })
            ] }))];
        } },
      { scenario: "s007", persona: "alex", label: "Stockroom sells the last lamp", needs: ["s007_cred"],
        explain: "The connector sends a stock of 0 for the lamp. The field delta_ts gives the inventory source version.",
        touches: ["seller.catalog.a", "connect.deltas"],
        run: async function () {
          return [mk("sync inventory", await post("core/30088/v1/sync/inventory",
            { credential: state.s007_cred, offer_id: "demo-erp-lamp-01", stock: 0,
              delta_ts: Math.floor(Date.now() / 1000) }))];
        } },
      { scenario: "s007", persona: "maya", label: "Need a lamp",
        explain: "Only the clock has stock. The match environment selects the clock.",
        touches: ["seller.orders", "ledger.verify", "resource.telemetry", "edge-a.egress", "connect.erp"],
        run: async function () {
          return [mk("submit need", await post("core/30080/v1/needs", {
            token: await token("maya"), jurisdiction: "region-a",
            envelope: JSON.stringify({ category: "lighting", budget_cents: 10000, region: "region-a",
              deadline_days: 7, auto_close: true, context: "A reading lamp for the study" })
          }))];
        },
        capture: function (rs) { state.s007_match = deepFind(rs, "match_id"); } },
      { scenario: "s007", persona: "alex", label: "The ERP order replica agrees", needs: ["s007_match"],
        explain: "The ERP system and the seller service show the same order state. A duplicate event does not change the state.",
        touches: [],
        run: async function () {
          return [mk("erp order", await get("core/30088/v1/erp/orders/" + state.s007_match))];
        } },
      { scenario: "s007", persona: "alex", label: "Try an out-of-scope query", needs: ["s007_cred"],
        optional: true, refusal: true,
        explain: "The grant does not include settlement data. The gateway records the request and rejects it.",
        touches: ["connect.audit"],
        run: async function () {
          return [mk("query settlement", await post("core/30088/v1/query",
            { credential: state.s007_cred, resource: "settlement" }))];
        } },

      // --- REGION: s009.suppression
      { scenario: "s009", persona: "dana", label: "Record the week's demand",
        explain: "Six picnicware needs in region-a and one in region-b. The data has counts and no content.",
        touches: ["insights.workbench", "insights.unmet"],
        run: async function () {
          var out = [];
          for (var i = 0; i < 6; i++) {
            out.push(mk("record region-a #" + (i + 1),
              await post("core/30085/v1/insights/record", { category: "picnicware", region: "region-a", kind: "need" })));
          }
          out.push(mk("record region-b", await post("core/30085/v1/insights/record",
            { category: "picnicware", region: "region-b", kind: "need" })));
          return out;
        } },
      { scenario: "s009", persona: "dana", label: "The workbench suppresses",
        explain: "region-a shows. region-b, below the anonymity threshold, is ABSENT -- not zeroed, absent.",
        touches: [],
        run: async function () { return [mk("workbench", await get("core/30085/v1/workbench"))]; } },
      { scenario: "s009", persona: "dana", label: "Publish the outlook",
        explain: "This publication has a version and cannot change. Each view that uses it reads the same version.",
        touches: [],
        run: async function () {
          state.s009_version = "demo-" + new Date().toISOString().slice(0, 16).replace(/[-:T]/g, "");
          return [mk("publish " + state.s009_version,
            await post("core/30085/v1/outlooks", { version: state.s009_version }))];
        } },
      { scenario: "s009", persona: "elena", label: "Elena's demand outlook", needs: ["s009_version"], optional: true,
        explain: "What to stock, where to expand -- identical by construction to what agencies see.",
        touches: [],
        run: async function () {
          return [mk("seller outlook", await get("core/30083/v1/demand-outlook/" + state.s009_version))];
        } },
      { scenario: "s009", persona: "marcel", label: "Marcel's demand view", needs: ["s009_version"], optional: true,
        explain: "The version and the values are the same. Thus campaigns go to the regions that have the need.",
        touches: [],
        run: async function () {
          return [mk("ads view", await get("core/30087/v1/demand-view/" + state.s009_version))];
        } },

      // --- REGION: s004.failover
      { scenario: "s004", persona: "tom", label: "Register the two regions",
        explain: "The edge in region-a has a capacity of 2. The edge in region-b has a capacity of 10. Each attestation includes the region.",
        touches: ["resource.edges"],
        run: async function () {
          return [
            mk("region-a", await post("core/30082/v1/edges",
              { region: "region-a", endpoint: "http://" + topo.edge_a + ":8080", capacity: 2 })),
            mk("region-b", await post("core/30082/v1/edges",
              { region: "region-b", endpoint: "http://" + topo.edge_b + ":8080", capacity: 10 }))
          ];
        } },
      { scenario: "s004", persona: "tom", label: "Unrestricted placement -> region-b",
        explain: "Without an allocation policy, the service selects the edge with more capacity in region-b.",
        touches: [],
        run: async function () {
          return [mk("placement (anywhere)", await post("core/30082/v1/placements",
            { jurisdiction: "anywhere" }))];
        } },
      { scenario: "s004", persona: "tom", label: "Pin sovereignty -> region-a",
        explain: "The allocation policy includes only region-a. The service selects the edge in region-a.",
        touches: [],
        run: async function () {
          return [
            mk("set policy", await post("core/30082/v1/policies",
              { jurisdiction: "region-a", regions: ["region-a"] })),
            mk("placement (region-a)", await post("core/30082/v1/placements",
              { jurisdiction: "region-a" }))
          ];
        } },
      { scenario: "s004", persona: "elena", label: "Publish the ceramics offer",
        explain: "The offer is for a ceramic set in region-a.",
        touches: ["seller.catalog.a"],
        run: async function () {
          return [mk("publish offer", await post("core/30083/v1/offers",
            offer("demo-glaze-set-03", "Hand-glazed ceramic set", "ceramics", 11000)))];
        } },
      { scenario: "s004", persona: "tom", label: "Arm two isolation faults (harness hat)",
        explain: "The next 2 match environments in region-a will stop before they read the need envelope.",
        touches: [],
        run: async function () {
          return [mk("arm faults", await post("edge-a/v1/faults", { mode: "isolation", count: 2 }))];
        } },
      { scenario: "s004", persona: "maya", label: "Submit the ceramics need",
        explain: "The coordinator uses the same edge for all 3 attempts. Only the third attempt gives a match and a settlement.",
        touches: ["resource.incidents", "resource.telemetry", "ledger.verify", "seller.orders", "edge-a.egress"],
        run: async function () {
          return [mk("submit need", await post("core/30080/v1/needs", {
            token: await token("maya"), jurisdiction: "region-a",
            envelope: JSON.stringify({ category: "ceramics", budget_cents: 12000, region: "region-a",
              deadline_days: 10, auto_close: true, context: "Hand-glazed ceramic set for the new kitchen" })
          }))];
        },
        capture: function (rs) { state.s004_match = deepFind(rs, "match_id"); } },
      { scenario: "s004", persona: "tom", label: "The incident queue",
        explain: "The telemetry shows 2 isolation faults. The attestations give the cause without data from the need envelope.",
        touches: [],
        run: async function () { return [mk("incidents", await get("core/30082/v1/incidents"))]; },
        capture: function (rs) { state.s004_envs = deepFindAll(rs, "environment_id").slice(-2); } },
      { scenario: "s004", persona: "tom", label: "An aborted environment's attestation", needs: ["s004_envs"],
        explain: "created -> attested -> aborted -> destroyed. There is no match record, and the abort trail contains no data from the need.",
        touches: [],
        run: async function () {
          return [mk("attestation trail", await get("core/30081/v1/attestations/env/" + state.s004_envs[0]))];
        } },
      { scenario: "s004", persona: "tom", label: "Escalate the systemic pattern", needs: ["s004_envs"],
        explain: "Tom sends Priya an operations case. It links the two aborted life cycles only by environment ID.",
        touches: ["platform.incidents"],
        run: async function () {
          return [mk("escalate", await post("core/30086/v1/incidents",
            { summary: "systemic isolation faults in region-a", from: "resource-ops",
              environment_ids: state.s004_envs }))];
        },
        capture: function (rs) { state.s004_case = deepFind(rs, "case_id"); } },
      { scenario: "s004", persona: "priya", label: "The operations case", needs: ["s004_case"],
        explain: "Priya is responsible for the full problem: two aborted life cycles in one case. One participant alone cannot correct it.",
        touches: [],
        run: async function () {
          return [mk("case", await get("core/30086/v1/incidents/" + state.s004_case))];
        } },

      // --- REGION: s008.mediation
      { scenario: "s008", persona: "sam", label: "Open the case (metadata only)", needs: ["s001_match"],
        explain: "Maya reports that the gift from Act I did not arrive. The case contains the order state and the settlement, but no identity.",
        touches: ["platform.disclosure"],
        run: async function () {
          return [mk("open case", await post("core/30086/v1/support/cases",
            { token: await token("sam"), match_id: state.s001_match, metadata: { order_state: "settled" } }))];
        },
        capture: function (rs) { state.s008_case = deepFind(rs, "case_id"); } },
      { scenario: "s008", persona: "sam", label: "Request a consented disclosure", needs: ["s008_case"],
        explain: "The metadata is not sufficient. Sam sends a request, and only the owner of the data can answer.",
        touches: ["platform.disclosure"],
        run: async function () {
          return [mk("request disclosure", await post("core/30086/v1/support/cases/disclosure/request",
            { token: await token("sam"), case_id: state.s008_case }))];
        } },
      { scenario: "s008", persona: "maya", label: "Grant it -- minimal and time-boxed", needs: ["s008_case"],
        explain: "One artifact, 20 seconds, logged immutably on the consent ledger under her pseudonym. The countdown starts now.",
        touches: ["ledger.consent.maya", "ledger.verify", "platform.disclosure"],
        run: async function () {
          var r = await post("core/30080/v1/disclosures",
            { token: await token("maya"), case_id: state.s008_case,
              artifact: "delivery-photo-ref-77", ttl_secs: 20 });
          state.s008_expiry = Date.now() + 20000;
          return [mk("grant disclosure", r)];
        } },
      { scenario: "s008", persona: "sam", label: "Read exactly what was granted", needs: ["s008_case"],
        explain: "Sam can read the artifact in the case only until the grant expires.",
        touches: [],
        run: async function () {
          return [mk("disclosure", await get("core/30086/v1/support/cases/" + state.s008_case + "/disclosure"))];
        } },
      { scenario: "s008", persona: "sam", label: "Post the refund", needs: ["s001_match", "s008_case"],
        explain: "The compensating entries refer to the case. The history does not change, the chains stay correct, and the net includes the refund.",
        touches: ["ledger.verify", "ledger.settlement.last"],
        run: async function () {
          return [
            mk("refund", await post("core/30086/v1/support/cases/refund",
              { token: await token("sam"), case_id: state.s008_case })),
            mk("settlement after", await get("core/30081/v1/settlements/match/" + state.s001_match))
          ];
        } },
      { scenario: "s008", persona: "sam", label: "After expiry: 410", needs: ["s008_case"], refusal: true,
        explain: "Wait for the notebook countdown to hit zero, then click -- the access path itself is gone.",
        touches: ["platform.disclosure"],
        run: async function () {
          return [mk("disclosure after expiry",
            await get("core/30086/v1/support/cases/" + state.s008_case + "/disclosure"))];
        } },

      // --- REGION: s010.certification
      { scenario: "s010", persona: "ingrid", label: "Certify the evidence trail",
        explain: "The certification examines four parts of this demo: attestation continuity, residency, consent and settlement evidence. It calculates the chains again from raw dumps and trusts no self-report.",
        touches: ["audit.accesslog"],
        run: async function () { return [mk("certify", await post("core/30089/v1/certify"))]; } },
      { scenario: "s010", persona: "ingrid", label: "Tamper with one record -- get caught",
        explain: "We fetch the attestation dump, flip one lifecycle field, and resubmit. Certification localizes the exact modified record.",
        touches: [],
        run: async function () {
          var dump = await get("core/30081/v1/attestations");
          var tampered = JSON.parse(JSON.stringify(dump.data));
          var flip = function (node) {
            if (node === null || typeof node !== "object") return false;
            if (!Array.isArray(node) && typeof node.lifecycle === "string") {
              node.lifecycle += "-TAMPERED";
              return true;
            }
            var vals = Object.values(node);
            for (var i = 0; i < vals.length; i++) { if (flip(vals[i])) return true; }
            return false;
          };
          if (!flip(tampered)) throw new Error("no lifecycle field found in the attestation dump");
          var verdict = await post("core/30089/v1/certify/tamper", tampered);
          return [mk("fetch dump", dump), mk("certify tampered dump", verdict)];
        } },
      { scenario: "s010", persona: "ingrid", label: "The auditor's own access log",
        explain: "Each certification access was a read. There was no write and no scope for personal data. This is the evidence about the auditor.",
        touches: [],
        run: async function () { return [mk("access log", await get("core/30089/v1/access-log"))]; } }
    ];

    // IDs are scenario + ordinal WITHIN the scenario. Thus a new step in one
    // scenario does not renumber the others, and saved check-marks stay correct
    // after edits.
    var seen = {};
    for (var i = 0; i < STEPS.length; i++) {
      var s = STEPS[i];
      seen[s.scenario] = (seen[s.scenario] || 0) + 1;
      s.ord = seen[s.scenario];
      s.id = s.scenario + "-" + (s.ord < 10 ? "0" : "") + s.ord;
      s.index = i;
      if (!s.touches) s.touches = [];
    }
    return STEPS;
  }

  return {
    PERSONAS: PERSONAS, PERSONA_ORDER: PERSONA_ORDER, ACTS: ACTS, SCENARIOS: SCENARIOS,
    NOTEBOOK: NOTEBOOK, deepFind: deepFind, deepFindAll: deepFindAll, mk: mk, offer: offer,
    steps: steps
  };
})();
