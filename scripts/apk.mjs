// Compile l'APK de test Android avec Java 21 (exigé par Capacitor 8).
// JAVA_HOME pris dans l'environnement, sinon le JDK 21 posé dans C:/Users/zanca/outils.
import { execSync } from 'node:child_process';
import { existsSync, readdirSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const ici = dirname(dirname(fileURLToPath(import.meta.url)));
const outils = 'C:/Users/zanca/outils';
let jdk = process.env.JAVA_HOME_21 || '';
if (!jdk && existsSync(outils)) {
  const d = readdirSync(outils).find((n) => n.startsWith('jdk-21'));
  if (d) jdk = join(outils, d);
}
if (!jdk) throw new Error('JDK 21 introuvable : poser JAVA_HOME_21.');
const env = { ...process.env, JAVA_HOME: jdk };
execSync('node scripts/copier-web.mjs', { cwd: ici, stdio: 'inherit' });
execSync('npx cap sync android', { cwd: ici, stdio: 'inherit', env });
execSync(process.platform === 'win32' ? 'gradlew.bat assembleDebug' : './gradlew assembleDebug', { cwd: join(ici, 'android'), stdio: 'inherit', env });
console.log('APK : android/app/build/outputs/apk/debug/app-debug.apk');
