import { defineConfig } from 'vitest/config';
import react from '@vitejs/plugin-react';

// One config file for both Vite (build) and Vitest (tests).
export default defineConfig({
  plugins: [react()],
  test: {
    // jsdom gives the tests a fake browser (DOM) to render components into.
    environment: 'jsdom',
    globals: true,
    setupFiles: './src/setupTests.js',
    coverage: {
      // v8 is fast and built into Node.
      provider: 'v8',
      reporter: ['text', 'lcov'],
      reportsDirectory: './coverage',
      include: ['src/**/*.{js,jsx}'],
      exclude: ['src/main.jsx', 'src/setupTests.js'],
    },
  },
});
