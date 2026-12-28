// LICENSEURI https://yuruna.link/license
// Copyright (c) 2026-2027 by Alisson Sol et al.
// GUID: 42e45f79-f145-472a-9d7d-557a2528a24e
import { defineConfig } from "vite";
import react from "@vitejs/plugin-react";

export default defineConfig({
  plugins: [react()],
  // safari11: transpile ES2020+ syntax for iPhone X-era Safari and old
  // Android WebView without adding @vitejs/plugin-legacy.
  build: { target: "safari11" },
});
