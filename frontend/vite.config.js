import { defineConfig } from 'vite';
import { svelte } from '@sveltejs/vite-plugin-svelte';
import { readFileSync, existsSync } from 'node:fs';
import { resolve, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';

// --- Application version -----------------------------------------------
// The single source of truth is the VERSION file at the repository root.
// Bump it (e.g. 1.1 -> 1.2) for every release; nothing else needs editing.
//
// Two locations are probed because the file sits at the repo root on a dev
// machine (../VERSION from here) but is copied next to the frontend sources
// inside the Docker build stage (./VERSION). See the frontend stage of the
// Dockerfile.
const here = dirname(fileURLToPath(import.meta.url));
const versionPath = [resolve(here, 'VERSION'), resolve(here, '..', 'VERSION')].find(existsSync);
if (!versionPath) {
  throw new Error('VERSION file not found (looked in frontend/ and the repo root)');
}
const appVersion = readFileSync(versionPath, 'utf8').trim();

// The SPA is served by Vapor from its Public/ directory in production, so the
// build output is plain static assets. During local development (npm run dev),
// the dev server proxies /api and the auth routes to a running Vapor instance
// so the same-origin assumption holds without CORS.
export default defineConfig({
  plugins: [svelte()],
  define: {
    __APP_VERSION__: JSON.stringify(appVersion)
  },
  build: {
    outDir: 'dist',
    emptyOutDir: true
  },
  server: {
    port: 5173,
    proxy: {
      '/api': 'http://localhost:9292',
      '/login': 'http://localhost:9292',
      '/logout': 'http://localhost:9292',
      '/health': 'http://localhost:9292'
    }
  }
});
