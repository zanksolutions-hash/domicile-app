// Fabrique les images sources de @capacitor/assets depuis icon.svg de la bêta.
// Ensuite : npx capacitor-assets generate
import sharp from 'sharp';
import { readFileSync, mkdirSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const ici = dirname(dirname(fileURLToPath(import.meta.url)));
const svg = readFileSync(join(ici, '..', 'site', 'demo', 'tournee-beta', 'icon.svg'), 'utf8');
const dessin = svg.replace(/<rect[^>]*\/>/, ''); // le symbole seul, sans fond
const out = join(ici, 'assets');
mkdirSync(out, { recursive: true });

const png = (s, w, h = w) => sharp(Buffer.from(s), { density: 600 }).resize(w, h).png();
// Icône complète (iOS, ancien Android)
await png(svg, 1024).toFile(join(out, 'icon-only.png'));
// Icône adaptative Android : symbole réduit dans la zone sûre (66 %) sur fond transparent
const fg = dessin.replace('viewBox="0 0 100 100"', 'viewBox="-26 -26 152 152"');
await png(fg, 1024).toFile(join(out, 'icon-foreground.png'));
await sharp({ create: { width: 1024, height: 1024, channels: 4, background: '#1a1a1a' } }).png().toFile(join(out, 'icon-background.png'));
// Écran de démarrage natif : fond uni, l'animation du logo est jouée ensuite par la page
for (const n of ['splash.png', 'splash-dark.png']) {
  await sharp({ create: { width: 2732, height: 2732, channels: 4, background: '#f4f4f2' } }).png().toFile(join(out, n));
}
console.log('assets/ prêt');
