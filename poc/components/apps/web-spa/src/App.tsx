// LICENSEURI https://yuruna.link/license
// Copyright (c) 2026 by Alisson Sol et al.
// GUID: 42dec13a-adba-4dc1-98f4-9681eac22a10
// AmisAd web app.
// Seven workspaces (per plan/design.md): seller, resource,
// ads, insights, platform, audit, connect. Each workspace is an empty placeholder
// until its scenarios land.

import { BrowserRouter, Link, Route, Routes } from "react-router-dom";
import { notFoundMessages } from "./messages";
import RoleModule from "./modules/RoleModule";

const WORKSPACES = [
  { path: "seller", title: "Seller" },
  { path: "resource", title: "Carrier control plane" },
  { path: "ads", title: "Advertising" },
  { path: "insights", title: "Demand workbench" },
  { path: "platform", title: "Operations and support" },
  { path: "audit", title: "Audit" },
  { path: "connect", title: "Integration gateway" },
];

function Home() {
  return (
    <div className="amisad-home">
      <img src="/icon.svg" alt="" width={64} height={64} />
      <h1>AmisAd</h1>
      <p>Choose an AmisAd POC workspace.</p>
      <nav>
        {WORKSPACES.map((m) => (
          <Link key={m.path} to={`/${m.path}`}>
            {m.title}
          </Link>
        ))}
      </nav>
    </div>
  );
}

function NotFound() {
  const locale = (navigator.language || "en").split("-")[0];
  const text = notFoundMessages[locale] || notFoundMessages.en;
  return <main className="amisad-module" lang={locale in notFoundMessages ? locale : "en"} dir={locale === "he" ? "rtl" : "ltr"}>
    <h1>{text.title}</h1><p>{text.description}</p><Link to="/">{text.home}</Link>
  </main>;
}

export default function App() {
  return (
    <BrowserRouter>
      <Routes>
        <Route path="*" element={<NotFound />} />
        <Route path="/" element={<Home />} />
        {WORKSPACES.map((m) => (
          <Route
            key={m.path}
            path={`/${m.path}`}
            element={<RoleModule title={m.title} />}
          />
        ))}
      </Routes>
    </BrowserRouter>
  );
}
