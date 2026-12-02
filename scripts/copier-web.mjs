// Copie la bêta web (site/demo/tournee-beta) dans www/ et l'adapte à l'appli native.
// La bêta reste la seule source : ne jamais modifier www/ à la main.
import { cpSync, rmSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const ici = dirname(dirname(fileURLToPath(import.meta.url)));
const src = join(ici, '..', 'site', 'demo', 'tournee-beta');
const www = join(ici, 'www');

rmSync(www, { recursive: true, force: true });
mkdirSync(www);
for (const f of ['index.html', 'voix.js', 'icon.svg', 'icon-192.png', 'icon-512.png', 'icon-180.png', 'manifest.webmanifest']) {
  cpSync(join(src, f), join(www, f));
}

let h = readFileSync(join(www, 'index.html'), 'utf8');
const remplace = (av, ap, nom) => {
  if (!h.includes(av)) throw new Error('Repère introuvable dans index.html : ' + nom);
  h = h.split(av).join(ap);
};
// 1. Pas de service worker dans l'appli : les fichiers sont déjà dans le paquet.
remplace("'serviceWorker' in navigator&&location.protocol==='https:'", "'serviceWorker' in navigator&&location.protocol==='https:'&&!window.Capacitor", 'service worker');
// 2. Connexion Google masquée : Google refuse les vues web intégrées (à brancher plus tard en natif).
h = h.replace(/var GCID='[^']*';/, "var GCID='';");
// 3. Pas de réglage « plein écran » : l'appli l'est déjà, et le plein écran web d'iOS masque la carte de guidage.
remplace('<label class="sw">Plein écran au lancement <input type="checkbox" data-g="plein"></label>', '', 'plein écran');
// 4. Titre de l'appli
remplace('<title>Domicile bêta</title>', '<title>Domicile</title>', 'titre');

writeFileSync(join(www, 'index.html'), h);
const v = (h.match(/version (\d+\.\d+\.\d+)/) || [])[1] || '?';
console.log('www/ prêt depuis la bêta ' + v);
