# Google Play build

Two Android flavors, same `applicationId` (`com.jazzproxy.kasita`) and signing key:

| | `github` (default) | `play` |
|---|---|---|
| Ships as | APK on the GitHub release | `.aab` workflow artifact `kasita-play-N`, uploaded to Play by hand |
| In-app updater (`lib/updates/`) | yes | **no** (Play rejects self-updating apps) |
| Near-a-store reminders, location, notifications | yes | **no** (deliberate for the first release) |
| ChatGPT features (receipt, bill, label and date reading; meal ideas; sharing a photo in) | yes | **no** |
| Securo (connect, link receipts, book bills, monthly groceries); bills are a hand-entered list | yes | **no** (`securoFeatures`) |
| Android sources | `src/main` + `src/github` | `src/main` + `src/play` |

The ID was `cw.jazzproxy.kasita` up to build 50 and changed on 2026-12-17, before the first Play
upload. Android treats it as a different app: a phone with an older APK gets the new one installed
next to it, and the old one has to be uninstalled by hand.

The Dart switch is `isPlayStore` in `lib/store.dart`. CI (`.github/workflows/android.yml`, job `play`)
fails if the bundle asks for install or location permissions or contains the updater.
To bring reminders back: move the location entries out of `src/github`, and file Play's background
location declaration (prominent disclosure screen + demo video) first.

Target API: Play requires 36 for new apps and updates since 2026-08-31 (checked 2026-12-14).

## Signing: give Play the existing key

So that a sideloaded install can update from Play, Play must sign with **the key we already use**
(RSA 4096, alias `kasita`, `~/.config/secrets/kasita-android/kasita-release.jks`; password in
`keystore.env` next to it). If Google's generated key is kept instead, sideloaded users must
uninstall first. **The choice is locked once a release reaches open testing or production.**
From Play Console help answer/9842756 (read 2026-12-16):

1. Create the app in Play Console. New apps start with a Google-generated key.
2. **Before uploading to open testing or production:** Protected with Play → Play Store distribution →
   Go to Play app signing → Play Store protection → Manage Play app signing → **Change key** →
   "Provide a copy of your app signing key".
3. Download `pepk.jar` and the encryption key from that page, and run the command the page shows,
   with `--keystore=kasita-release.jks --alias=kasita`. It writes an encrypted zip; upload it.
4. Check that the SHA-256 of the *app signing key certificate* in Console equals the APK's
   (`apksigner verify --print-certs kasita-N.apk`).
5. Upload key: CI signs the bundle with the same key, which works. Google recommends a separate
   upload key; that needs a second keystore secret in CI and can be done later.

Not verified: new apps default to "quantum-ready hybrid signing"; the help page does not say how a
supplied key combines with it. Stop and read the Console's wording at step 2 before confirming.

Other Play facts: a personal developer account created after 2023-11-13 needs a closed test with
12+ testers for 14 days before production (answer/14151465).

## Reviewer access

    ssh kasita-vps docker exec kasita python -m app.cli demo-seed --email <demo address> > <file readable only by you>

Creates or resets "Demo household" with made-up data and prints only the new password. No ChatGPT
connection. It refuses to touch an account that is not a demo account.

## Automated upload

The `play` CI job sends each bundle to the **internal testing** track once the repository secret
`PLAY_SERVICE_ACCOUNT_JSON` exists. The first upload of the app has to be done by hand. Setup:
Google Cloud project → enable "Google Play Android Developer API" → service account + JSON key →
Play Console → Users and permissions → invite its email with release-to-testing rights for Kasita.

## Open policy points (2026-12-17)

- **AI features are not in the Play build** (`aiFeatures` in `lib/store.dart`): Play wants in-app
  reporting for AI-generated content, and the ChatGPT sign-in uses the Codex CLI client id, which
  OpenAI does not offer to third-party apps. Bring them back only with both solved. So the Play app
  itself sends nothing to OpenAI ("Shared" in the table below applies to the other builds only).
- The privacy page does not yet mention ML Kit's diagnostics (developers.google.com/ml-kit/android-data-disclosure).

## Data safety form (from the code, 2026-12-16)

Everything is encrypted in transit (HTTPS) and, except crash logs, deleted with the account.
"Shared" below only happens when the user connects their own ChatGPT.

| Play data type | Collected | Shared | Required? | Purpose |
|---|---|---|---|---|
| Personal info: name | yes | no | required | account, app functionality |
| Personal info: email address | yes | no | required | account |
| Personal info: user IDs | yes | no | required | account |
| Personal info: address (home pin placed by hand on the map) | yes | no | optional | app functionality (travel stats) |
| Photos (receipts, products, bills) | yes | photos you have ChatGPT read (receipts, bills, products) go to OpenAI | optional | app functionality |
| Financial: purchase history | yes | OpenAI, ChatGPT only | optional | app functionality |
| Financial: other (bills, budget) | yes | no | optional | app functionality |
| App activity: app interactions (stock events) | yes | no | required | app functionality |
| App activity: other user content (lists, recipes, notes) | yes | OpenAI, ChatGPT only | optional | app functionality |
| App info: crash logs (no user ID; secrets and emails blanked) | yes | no | required | app functionality (bug fixing) |
| Device or other IDs (per-install ID from Google's ML Kit barcode scanner) | yes | no | required | analytics |
| App info: diagnostics (ML Kit: device model, OS, app version, performance) | yes | no | required | analytics |
| Location (approximate or precise) | **no** | | | the phone's location is never read in the Play build |
| Audio | **no** | | | speech is turned into text by the phone's recognizer |

Also leaving the server, without personal identity: barcodes to Open Food/Products/Beauty Facts and
UPCitemdb, store names and addresses to OpenStreetMap Nominatim. The phone itself loads map tiles
from OpenStreetMap (which sees its IP address).

## Who can reach the server (2026-12-17)

The Play app only calls `/api/`, so **`/api/` is open to every country**; the web app and `/mcp`
stay behind the country check. Since the move to the VPS (see 01-architecture-deploy.md) that check
is only the Cloudflare WAF rule "Curacao Geolocation" (exception for this host, path starting
`/api/`). No nginx or CrowdSec sits in front of the app any more; sign-in is protected by
invite-only sign-up, login throttling and a Cloudflare
rate limit on the sign-in endpoints (01-architecture-deploy.md).
