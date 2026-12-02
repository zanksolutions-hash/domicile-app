// Vérifie la clé API App Store Connect (aucune valeur secrète n'est affichée).
// Usage : node scripts/verif-cle-asc.mjs <chemin.p8> <keyId> <issuerId> <bundleId>
import { readFileSync } from 'node:fs';
import { createSign } from 'node:crypto';

const [p8, kid, iss, bundle] = process.argv.slice(2);
const b64 = (o) => Buffer.from(typeof o === 'string' ? o : JSON.stringify(o)).toString('base64url');
const now = Math.floor(Date.now() / 1000);
const tete = b64({ alg: 'ES256', kid, typ: 'JWT' });
const corps = b64({ iss, iat: now, exp: now + 600, aud: 'appstoreconnect-v1' });
const sig = createSign('SHA256').update(tete + '.' + corps).sign({ key: readFileSync(p8, 'utf8'), dsaEncoding: 'ieee-p1363' }).toString('base64url');
console.log('Longueurs : keyId', kid.length, '(attendu 10), issuerId', iss.length, '(attendu 36)');
const r = await fetch('https://api.appstoreconnect.apple.com/v1/apps?filter[bundleId]=' + encodeURIComponent(bundle), {
  headers: { Authorization: 'Bearer ' + tete + '.' + corps + '.' + sig },
});
const j = await r.json().catch(() => ({}));
console.log('Réponse Apple :', r.status, r.status === 200 ? 'clé valide' : (j.errors || []).map((e) => e.code + ' ' + e.title).join(' ; '));
if (r.status === 200) console.log('Fiche trouvée pour ' + bundle + ' :', (j.data || []).length ? 'oui' : 'NON');
process.exit(r.status === 200 ? 0 : 1);
