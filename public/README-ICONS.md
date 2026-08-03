# Icons and logo are intentionally missing

This directory ships without branding so you can put your own in. Until you do,
the browser tab icon and the in-app logo will show as broken images. Nothing
else breaks.

Add these files here:

| File | Size | Used by |
|---|---|---|
| `favicon.png` | 32×32 | browser tab |
| `icon-192.png` | 192×192 | PWA install prompt, `manifest.json` |
| `icon-512.png` | 512×512 | PWA splash screen, `manifest.json` |
| `apple-touch-icon.png` | 180×180 | iOS home screen |
| `logo.png` | any | login screen |
| `vp-logo.png` | any | in-app header |

`node scripts/generate-icons.js` generates the sized PNGs from one source image
(uses `sharp`, already a dev dependency).

Then update `public/manifest.json` — `name`, `short_name`, `description`,
`theme_color` — and `APP_CONFIG.name` in `src/lib/config.ts`.

See `docs/SETUP.md` § 9 for the rest of the rebranding checklist.
