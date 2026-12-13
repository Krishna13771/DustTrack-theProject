import { defineConfig } from "vite";
import react from "@vitejs/plugin-react";

// Production build only: in the cluster Nginx serves dist/ and proxies /api to the backend.
export default defineConfig({
  plugins: [react()],
  build: { sourcemap: false, outDir: "dist" }
});
