import { defineConfig } from 'vitest/config';
import path from 'node:path';

export default defineConfig({
  resolve: { alias: { '@': path.resolve(import.meta.dirname, './src') } },
  test: {
    environment: 'jsdom',
    // Use jsdom storage even when Node exposes its own localStorage global.
    execArgv: process.allowedNodeEnvironmentFlags.has('--no-experimental-webstorage') ? ['--no-experimental-webstorage'] : [],
    env: { VITE_GOOGLE_FONTS_API_KEY: '' },
    exclude: ['e2e/**', 'node_modules/**', '.claude/**'],
    setupFiles: ['./src/test/setup.ts'],
    coverage: { reporter: ['text', 'html'], include: ['src/core/**/*.ts', 'src/editor/**/*.ts'] },
  },
});
