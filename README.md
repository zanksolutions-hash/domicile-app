# Domicile – appli Android et iPhone (Capacitor 8)

Coque native autour de la bêta web `site/demo/tournee-beta/` (seule source du code : ne jamais modifier `www/` à la main). `www/` est commité exprès : le Mac de GitHub n'a pas la bêta, toujours lancer `npm run sync` avant de commiter.

- Identifiant : `be.zanksolutions.domicile`, nom « Domicile ».
- `npm run sync` : recopie la bêta dans `www/` (sans service worker, sans connexion Google) puis met à jour Android et iOS.
- `npm run apk` : APK de test (`android/app/build/outputs/apk/debug/app-debug.apk`). Exige Java 21 (posé dans `C:/Users/zanca/outils/jdk-21…`, ou variable `JAVA_HOME_21`) ; le Java 25 d'Android Studio est refusé.
- `npm run android` : ouvre le projet dans Android Studio.
- Icônes : `node scripts/images.mjs` puis `npx capacitor-assets generate --android --ios --iconBackgroundColor "#1a1a1a" --splashBackgroundColor "#f4f4f2" --splashBackgroundColorDark "#f4f4f2"`.
- Plugins natifs : RevenueCat (achats), Filesystem et Share (export du carnet).
- iOS : dépôt privé github.com/zanksolutions-hash/domicile-app (gh portable dans C:/Users/zanca/outils/gh). Compilé sur un Mac de GitHub puis envoyé dans TestFlight par `.github/workflows/ios-testflight.yml` (lancement à la main dans l'onglet Actions). Secrets du dépôt : `APPLE_TEAM_ID`, `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_P8` (clé API App Store Connect, rôle Admin), posés par Nicolas uniquement. Numéro de version repris de `package.json`, numéro de build = numéro du lancement.

Limites connues : connexion Google absente de l'appli (Google refuse les vues web intégrées), clés RevenueCat vides (`RC_CLE` dans la bêta).
