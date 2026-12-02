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
// 4. Localisation native : la vue web d'iOS redemande l'autorisation « localhost » à chaque usage.
//    On remplace navigator.geolocation par le module natif (une seule autorisation, celle de l'appli).
remplace('<head>', `<head>
<script>
(function(){
  var C=window.Capacitor,G=C&&C.isNativePlatform&&C.isNativePlatform()&&C.Plugins&&C.Plugins.Geolocation;if(!G)return;
  var ids={},n=0;
  function pos(p){var c=p.coords||{};return{timestamp:p.timestamp||Date.now(),coords:{latitude:c.latitude,longitude:c.longitude,accuracy:c.accuracy,altitude:c.altitude==null?null:c.altitude,altitudeAccuracy:c.altitudeAccuracy==null?null:c.altitudeAccuracy,heading:c.heading==null?null:c.heading,speed:c.speed==null?null:c.speed}}}
  function err(e){var m=e&&e.message||'';return{code:/denied|permission|refus/i.test(m)?1:/timeout/i.test(m)?3:2,message:m,PERMISSION_DENIED:1,POSITION_UNAVAILABLE:2,TIMEOUT:3}}
  var geo={
    getCurrentPosition:function(ok,ko,o){G.getCurrentPosition(o||{}).then(function(p){ok(pos(p))},function(e){if(ko)ko(err(e))})},
    watchPosition:function(ok,ko,o){var k=++n;ids[k]=null;
      G.watchPosition(o||{},function(p,e){if(e){if(ko)ko(err(e));return}if(p&&ids[k]!==false)ok(pos(p))}).then(function(id){if(ids[k]===false)G.clearWatch({id:id});else ids[k]=id});
      return k},
    clearWatch:function(k){var id=ids[k];if(id)G.clearWatch({id:id});ids[k]=false}
  };
  try{Object.defineProperty(navigator,'geolocation',{value:geo,configurable:true})}catch(e){}
})();
</script>`, 'localisation native');
// 5. Titre de l'appli
remplace('<title>Domicile bêta</title>', '<title>Domicile</title>', 'titre');

writeFileSync(join(www, 'index.html'), h);
const v = (h.match(/version (\d+\.\d+\.\d+)/) || [])[1] || '?';
console.log('www/ prêt depuis la bêta ' + v);
