// LICENSEURI https://yuruna.link/license
// Copyright (c) 2026-2027 by Alisson Sol et al.
// GUID: 42fe1f6a-faf3-4fbd-9bac-b4639be06472
// Each route has a workspace even while its scenarios are under development.

import { Link } from "react-router-dom";

export default function RoleModule({ title }: { title: string }) {
  return (
    <div className="amisad-module">
      <header>
        <Link to="/">AmisAd</Link>
        <h1>{title}</h1>
      </header>
      <p>The {title.toLowerCase()} workspace is under development.</p>
    </div>
  );
}
