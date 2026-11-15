# Activer le partage مقاول ↔ عامل (Firebase)

Sans ces étapes l'application fonctionne **en local** (un seul téléphone).
Avec Firebase : le مقاول saisit, chaque عامل voit son compte sur son propre téléphone,
et tout marche aussi sans internet (les modifications partent quand le réseau revient).

**Aucun e-mail à gérer** : le مقاول entre avec un simple **code secret** (6 caractères au
minimum) et chaque عامل avec son **code personnel** de 8 caractères.

## 1. Application Android
Console Firebase → *Paramètres du projet* → **Ajouter une application → Android**
- Nom du package : `com.pointage.pointage`
- Téléchargez **`google-services.json`** et mettez-le dans `android/app/`
  (ce fichier est ignoré par git : il faut le copier à la main sur chaque machine)

## 2. Authentification (*Authentication → Méthode de connexion*)
- **Adresse e-mail/Mot de passe** : activé (utilisé en interne pour le code secret du مقاول).
- **Anonyme** : à activer (utilisé par les عامل).
- Rien à créer dans l'onglet *Utilisateurs* : le compte du مقاول est créé par l'application
  la première fois qu'il saisit son code secret.

## 3. Base de données (*Firestore Database*)
**Créer une base de données** (mode production), puis onglet **Règles** → collez et **Publiez** :

```
rules_version = '2';
service cloud.firestore {
  match /databases/{database}/documents {

    // Sauvegarde complète du مقاول : lui seul peut lire/écrire.
    match /owners/{uid} {
      allow read, write: if request.auth != null && request.auth.uid == uid;
    }

    // Compte d'un عامل : lisible seulement si on connaît son code (get),
    // jamais listable, et modifiable uniquement par le مقاول.
    match /accounts/{code} {
      allow get: if request.auth != null;
      allow list: if false;
      allow create, update, delete: if request.auth != null
        && request.auth.token.email == 'moqawil@pointage-app.com';
    }
  }
}
```

## 4. Lancer
```
cd pointage_mobile
flutter run
```

## Utilisation
- **مقاول** : choisit « مقاول », écrit son code secret (le premier code saisi devient son code).
  Dans l'onglet *العمال*, chaque عامل a un code (appui = copier, à envoyer par WhatsApp).
- **عامل** : choisit « عامل », écrit son code → voit seulement **son** compte et le calendrier.
- **Code secret du مقاول oublié** : Firebase → *Authentication → Utilisateurs* → supprimer
  `moqawil@pointage-app.com`, puis le مقاول choisit un nouveau code à la prochaine entrée.
