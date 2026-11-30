import { defineConfig } from 'vite'
import vue from '@vitejs/plugin-vue'

export default defineConfig({
  plugins: [vue()],
  build: {
    target: 'es2022',
    cssCodeSplit: true,
    assetsInlineLimit: 0,
    chunkSizeWarningLimit: 400,
    rollupOptions: {
      output: {
        manualChunks(id) {
          if (id.includes('qrcode')) return 'qrcode'
          if (id.includes('intl-messageformat') || id.includes('@formatjs')) return 'intl'
        }
      }
    }
  },
  server: {
    proxy: { '/api': { target: 'https://localhost:7778', secure: false, ws: true }, '/ws': { target: 'wss://localhost:7778', secure: false, ws: true } }
  }
})
