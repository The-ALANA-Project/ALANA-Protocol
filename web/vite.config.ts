import react from '@vitejs/plugin-react'
import { defineConfig } from 'vite'

// https://vite.dev/config/
export default defineConfig({
  plugins: [react()],
  server: {
    // Allow importing ../deployments/<chainId>.json (written by script/Deploy.s.sol),
    // which lives one level above this package's root.
    fs: { allow: ['..'] },
  },
})
